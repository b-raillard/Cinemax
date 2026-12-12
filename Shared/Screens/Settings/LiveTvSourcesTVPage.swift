#if os(tvOS)
import SwiftUI
import CinemaxKit

/// Réglages → « TV en direct » → Sources on Apple TV: the server's channel
/// sources (list, add an M3U list, remove one) and its programme guides
/// (list, add an XMLTV guide, remove one; the channels are linked to them
/// automatically, « Actualiser les programmes » reruns it) — the one administration page
/// tvOS has (owner, lot 6), for a Live TV manager only, never Pro-gated. Same
/// view model as iOS's `AdminLiveTvScreen`, held here as `@State` so the list
/// and its form (`Page`) share it: the page is ONE view whose `page` changes,
/// never two branches (a second identity would drop the drafts).
///
/// Drawn in place by `SettingsScreen.tvLiveTvDetail` (no nested
/// `NavigationStack`, Settings RULE); Menu closes the form, then the list,
/// through `.tvBackAction` registered there — `SettingsNavCoordinator
/// .liveTvSourcesPage` is the only navigation state. Every state keeps a
/// focusable: « Ajouter une source » sits above the loading / empty / error /
/// list content and keeps its identity through them; nothing that can hold
/// the focus is ever `.disabled` (an action in flight shows its progress in
/// its label and ignores a second press).
struct LiveTvSourcesTVPage: View {
    enum Page: Hashable {
        case list
        case add
        case addGuide
        /// The setup assistant (`LiveTvSetupTVPages`), offered while nothing
        /// is configured. Its own Menu entry walks its steps; `parent` is the
        /// fallback.
        case setup

        /// Where Menu (or the « ‹ TV en direct » row) goes from here: a form
        /// back to the list, the list back to the category's rows.
        var parent: Self? { self == .list ? nil : .list }
    }

    let page: Page

    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts
    /// Re-read after an add / a removal so the « TV » tab follows the change.
    @Environment(LiveTvStore.self) private var liveTv
    /// Whether the bar holds « TV » — the post-add note names it, or the menu.
    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(SettingsNavCoordinator.self) private var settingsNav

    @State private var viewModel = AdminLiveTvViewModel()
    /// The setup assistant's state: survives the switch between `.setup` and
    /// the list like the view model; a fresh one at each « Configurer la
    /// TV »; another account is another page (`.id`), so another model.
    @State private var setupModel = LiveTvSetupModel()
    /// The source being removed, for its row's progress (the view model's
    /// `pendingRemoval` is cleared as soon as the dialog closes).
    @State private var removingId: String?
    /// Same, for a guide.
    @State private var removingGuideId: String?
    /// The guide whose actions dialog is open.
    @State private var pendingGuideActions: LiveTvGuide?
    @FocusState private var focus: Field?
    /// The address field's focus, through `GlassTextField`'s own two-way
    /// mirror (its text field holds the focus, not this page's buttons).
    @State private var addressFocusRequest = false

    private enum Field: Hashable {
        case add
        case retry
        case source(String)
        case decrease
        case increase
        case submit
        case addGuide
        case guide(String)
        case guideSubmit
        case setup
    }

    var body: some View {
        Group {
            switch page {
            case .list: list
            case .add: form
            case .addGuide: guideForm
            case .setup:
                LiveTvSetupTVPages(viewModel: viewModel, model: setupModel) { [settingsNav, setupModel] in
                    setupModel.cancel()
                    settingsNav.liveTvSourcesPage = .list
                }
            }
        }
        // Wired and loaded once for the page, on the OUTER view: switching
        // to the form and back keeps the list (and the drafts) as they were.
        .task {
            // The status line under the guides reads the airing list too.
            viewModel.refreshChannels = { [liveTv, appState] in
                await liveTv.refresh(using: appState)
                await liveTv.refreshAiring(using: appState)
            }
            viewModel.invalidateChannels = { [appState] in appState.apiClient.invalidateLiveTvChannels() }
            viewModel.onGuideRefreshEnded = { [liveTv, appState, toasts, loc] outcome in
                await AdminLiveTvGuideRefreshEnd.apply(outcome, liveTv: liveTv, appState: appState, toasts: toasts, loc: loc)
            }
            // The process's watch: it outlives this page (no stop on
            // disappear), so leaving mid-refresh still drops the caches.
            viewModel.guideMonitor = liveTv.guideRefresh
            // The process's linking owner: a run started by an earlier visit
            // keeps the guide operations busy here too, and its note shows.
            viewModel.guideLinker = liveTv.guideLinker
            viewModel.currentSession = { [appState] in appState.activeAccountKey }
            focusPage(page)
            if viewModel.sources.isEmpty && viewModel.guides.isEmpty {
                await viewModel.load(using: appState.apiClient, loc: loc)
                // Nothing configured: « Configurer la TV » (drawn by the
                // load, above « Ajouter une source ») takes the first focus.
                if page == .list, viewModel.isEmpty, focus == .add || focus == nil { focus = .setup }
            } else if !viewModel.guideMonitor.isWatching {
                await viewModel.followGuideRefresh(.resume, using: appState.apiClient)
            }
            // The status line under the guides reads the store: brought up
            // to date once (two cheap cached reads, never the mapping options).
            await liveTv.refresh(using: appState)
            await liveTv.refreshAiring(using: appState)
        }
        .onChange(of: page) { left, now in
            // The focused control left with the page: a form opens on its
            // address, the list comes back on the row that opened the form.
            Task { @MainActor in focusPage(now, from: left) }
        }
        .confirmationDialog(
            loc.localized("admin.liveTv.remove.title"),
            isPresented: Binding(
                get: { viewModel.pendingRemoval != nil },
                set: { if !$0 { viewModel.pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: viewModel.pendingRemoval
        ) { source in
            Button(loc.localized("admin.liveTv.remove.confirm"), role: .destructive) { remove(source) }
            Button(loc.localized("action.cancel"), role: .cancel) {
                viewModel.pendingRemoval = nil
            }
        } message: { source in
            Text(AdminLiveTvViewModel.removalMessage(for: source, loc: loc))
        }
        // A guide row's press: « Actualiser les programmes » or « Retirer le guide »
        // (the message says what a removal does — this dialog IS its
        // confirmation), one dialog rather than two chained ones.
        .confirmationDialog(
            pendingGuideActions.map(AdminLiveTvViewModel.guideTitle) ?? "",
            isPresented: Binding(
                get: { pendingGuideActions != nil },
                set: { if !$0 { pendingGuideActions = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingGuideActions
        ) { guide in
            Button(loc.localized("admin.liveTv.guide.refreshProgrammes")) {
                pendingGuideActions = nil
                Task { await viewModel.relinkGuide(guide, using: appState.apiClient) }
            }
            Button(loc.localized("admin.liveTv.guide.remove.confirm"), role: .destructive) {
                pendingGuideActions = nil
                removeGuide(guide)
            }
            Button(loc.localized("action.cancel"), role: .cancel) {
                pendingGuideActions = nil
            }
        } message: { guide in
            Text(AdminLiveTvViewModel.guideRemovalMessage(guide, loc: loc))
        }
    }

    // MARK: - List

    private var list: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            if viewModel.didAddSource {
                addedNote
            }
            sectionLabel(loc.localized("admin.liveTv.sources"))
            if viewModel.isEmpty {
                emptyIntro
                // First in focus order: the guided path, then the short form.
                actionRow(field: .setup, icon: "wand.and.stars", label: loc.localized("admin.liveTv.setup.start")) {
                    // `beginSetup`'s guard, without its iOS sheet flag.
                    guard viewModel.isEmpty, !viewModel.isAdding, !viewModel.isGuideBusy else { return }
                    setupModel = LiveTvSetupModel()
                    settingsNav.liveTvSourcesPage = .setup
                }
            }
            // While an add runs (the form left with Menu), the row shows its
            // progress and ignores a press: a new form would reset the drafts
            // of the request in flight (`beginAdd` refuses too).
            actionRow(field: .add, icon: "plus", label: loc.localized("admin.liveTv.add"),
                      inFlight: viewModel.isAdding) {
                guard !viewModel.isAdding else { return }
                viewModel.beginAdd()
                settingsNav.liveTvSourcesPage = .add
            }
            listContent
        }
    }

    @ViewBuilder
    private var listContent: some View {
        if viewModel.isLoading && viewModel.sources.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, CinemaSpacing.spacing6)
        } else if let message = viewModel.errorMessage {
            // Already mapped through `userFacingMessage` by the view model.
            Text(message)
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, CinemaSpacing.spacing2)
            actionRow(field: .retry, icon: "arrow.clockwise", label: loc.localized("action.retry")) {
                Task { await viewModel.load(using: appState.apiClient, loc: loc) }
            }
        } else if viewModel.isEmpty {
            // Drawn above, with « Configurer la TV » (`list`).
            EmptyView()
        } else {
            if viewModel.sources.isEmpty {
                // A guide left without a source: listed below, removable.
                Text(loc.localized("admin.liveTv.empty.subtitle"))
                    .font(.system(size: CinemaScale.pt(18), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(viewModel.sources) { source in
                sourceRow(source)
            }
            guides
        }
    }

    /// « Aucune source »: what is missing, above « Configurer la TV ».
    private var emptyIntro: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
            Text(loc.localized("admin.liveTv.empty.title"))
                .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                .foregroundStyle(CinemaColor.onSurface)
            Text(loc.localized("admin.liveTv.empty.subtitle"))
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, CinemaSpacing.spacing2)
    }

    // MARK: - Guides

    /// « Guide »: « Ajouter un guide » first (the section's focus anchor,
    /// like « Ajouter une source »), the refresh in progress, what the last
    /// linking found, the guides — a press opens their actions — then how
    /// many channels have a programme right now (not focusable).
    @ViewBuilder
    private var guides: some View {
        sectionLabel(loc.localized("admin.liveTv.guides"))
            .padding(.top, CinemaSpacing.spacing3)
        // Any guide operation (an add, a linking run — manual or automatic)
        // holds it: the row says so instead of ignoring a press silently.
        actionRow(field: .addGuide, icon: "plus", label: loc.localized("admin.liveTv.guide.add"),
                  inFlight: viewModel.isGuideBusy) {
            guard !viewModel.isGuideBusy else { return }
            viewModel.beginAddGuide()
            settingsNav.liveTvSourcesPage = .addGuide
        }
        if viewModel.showsGuideRefresh, let phase = viewModel.guideRefresh {
            HStack(spacing: CinemaSpacing.spacing3) {
                ProgressView()
                Text(AdminLiveTvViewModel.guideRefreshLabel(phase, loc: loc))
                    .font(.system(size: CinemaScale.pt(18), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .accessibilityElement(children: .combine)
        }
        if let result = viewModel.guideLinkResult {
            note(icon: result.linked > 0 && result.failed == 0 ? "checkmark.circle" : "info.circle",
                 text: AdminLiveTvViewModel.guideLinkMessage(result, refreshing: viewModel.showsGuideRefresh, loc: loc))
        }
        if let message = viewModel.guidesErrorMessage {
            // Already mapped through `userFacingMessage`.
            Text(message)
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
        } else if viewModel.guides.isEmpty {
            Text(loc.localized("admin.liveTv.guides.empty"))
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(viewModel.guides) { guide in
            guideRow(guide)
        }
        if let coverage = AdminLiveTvViewModel.guideCoverageMessage(
            hasGuide: viewModel.showsGuideCoverage,
            coverage: LiveTvGuideCoverage.read(channels: liveTv.channels, airing: liveTv.airing),
            loc: loc
        ) {
            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                Image(systemName: "tv")
                    .font(.system(size: CinemaScale.pt(18), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .accessibilityHidden(true)
                Text(coverage)
                    .font(.system(size: CinemaScale.pt(18), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .accessibilityElement(children: .combine)
        }
    }

    /// One guide: its SHOWN address (no query, no credentials), whole and
    /// wrapped, then its type (or the linking's progress, manual or
    /// automatic). A press opens its actions: « Actualiser les programmes »,
    /// « Retirer le guide ».
    private func guideRow(_ guide: LiveTvGuide) -> some View {
        let field = Field.guide(guide.id)
        let relinking = viewModel.relinkingGuideId == guide.id
        let inFlight = (removingGuideId == guide.id && viewModel.isRemovingGuide) || relinking
        return Button {
            guard !viewModel.isRemovingGuide, !viewModel.isGuideBusy else { return }
            pendingGuideActions = guide
        } label: {
            HStack(alignment: .center, spacing: CinemaSpacing.spacing3) {
                Image(systemName: "calendar")
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(AdminLiveTvViewModel.guideTitle(guide))
                        .font(.system(size: CinemaScale.pt(20), weight: .medium))
                        .foregroundStyle(CinemaColor.onSurface)
                    Text(AdminLiveTvViewModel.guideRowProgress(relinking: relinking, step: viewModel.relinkStep, loc: loc)
                         ?? AdminLiveTvViewModel.guideTypeLabel(guide, loc: loc))
                        .font(.system(size: CinemaScale.pt(16), weight: .regular))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .monospacedDigit()
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: CinemaSpacing.spacing3)
                if inFlight {
                    ProgressView()
                } else {
                    Image(systemName: "ellipsis")
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            .tvSettingsFocusable(isFocused: focus == field, accent: themeManager.accent, colorScheme: colorScheme)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focus, equals: field)
        .accessibilityHint(loc.localized("admin.liveTv.guide.actions.hint"))
    }

    /// « Ajouter un guide »: the XMLTV guide's address (URL or server path).
    /// While it runs the button shows its progress, then the link count
    /// (« Association des programmes : n sur N »). Menu leaves it (the add goes on;
    /// its result lands on the list).
    private var guideForm: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            sectionLabel(loc.localized("admin.liveTv.guide.add"))

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                GlassTextField(
                    label: loc.localized("admin.liveTv.guide.add.address"),
                    text: $viewModel.draftGuideAddress,
                    placeholder: loc.localized("admin.liveTv.guide.add.addressPlaceholder"),
                    focusRequest: $addressFocusRequest
                )
                .onChange(of: viewModel.draftGuideAddress) {
                    viewModel.guideAddressProblem = nil
                    viewModel.addGuideErrorMessage = nil
                }
                if let problem = viewModel.guideAddressProblem {
                    Text(loc.localized(problem == .empty ? "admin.liveTv.guide.add.addressEmpty"
                                                         : "admin.liveTv.add.addressInvalid"))
                        .font(.system(size: CinemaScale.pt(18), weight: .medium))
                        .foregroundStyle(CinemaColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    hint(loc.localized("admin.liveTv.guide.add.addressHint"))
                }
            }

            if let message = viewModel.addGuideErrorMessage {
                Text(message)
                    .font(.system(size: CinemaScale.pt(18), weight: .medium))
                    .foregroundStyle(CinemaColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: CinemaSpacing.spacing4) {
                CinemaButton(
                    title: loc.localized("admin.liveTv.add.submit"),
                    style: .accent,
                    isLoading: viewModel.isAddingGuide
                ) {
                    submitGuide()
                }
                .frame(width: CinemaTVLayout.ctaWidth)
                .focused($focus, equals: .guideSubmit)
                if let progress = AdminLiveTvViewModel.guideAddProgress(viewModel.guideAddStep, loc: loc) {
                    Text(progress)
                        .font(.system(size: CinemaScale.pt(18), weight: .regular))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .focusSection()
            .padding(.top, CinemaSpacing.spacing2)
        }
    }

    /// Where the new channels show up: the « TV » tab when the bar holds it,
    /// else the custom menu (`AdminLiveTvViewModel.addedNotePlace`).
    private var addedNote: some View {
        note(icon: "clock.arrow.circlepath", text: loc.localized(
            "admin.liveTv.add.note",
            AdminLiveTvViewModel.addedNotePlace(tabIDs: menuConfig.resolvedTabs.map(\.id), loc: loc)
        ))
    }

    /// An accent-tinted information block (not focusable).
    private func note(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: icon)
                .font(.system(size: CinemaScale.pt(20)))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(CinemaSpacing.spacing4)
        .background(themeManager.accent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        .accessibilityElement(children: .combine)
    }

    /// One source: its name (or address), the address under a name, then
    /// « type · streams » as on iOS. The address (`displayAddress`: no query,
    /// no credentials) is shown WHOLE, wrapped, as on
    /// iOS — a path cut in the middle is unreadable; an M3U URL can run past
    /// 200 characters, and the row grows (the page scrolls). A press asks to
    /// remove it.
    private func sourceRow(_ source: LiveTvSource) -> some View {
        let field = Field.source(source.id)
        let isFocused = focus == field
        let inFlight = removingId == source.id && viewModel.isRemoving
        return Button {
            guard !viewModel.isRemoving else { return }
            viewModel.pendingRemoval = source
        } label: {
            HStack(alignment: .center, spacing: CinemaSpacing.spacing3) {
                Image(systemName: AdminLiveTvViewModel.icon(for: source.kind))
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.displayName)
                        .font(.system(size: CinemaScale.pt(20), weight: .medium))
                        .foregroundStyle(CinemaColor.onSurface)
                    if source.friendlyName != nil, !source.displayAddress.isEmpty {
                        Text(source.displayAddress)
                            .font(.system(size: CinemaScale.pt(16), weight: .regular))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                    }
                    Text("\(AdminLiveTvViewModel.typeLabel(for: source.kind, loc: loc)) · "
                         + AdminLiveTvViewModel.streamsLabel(source.tunerCount, loc: loc))
                        .font(.system(size: CinemaScale.pt(16), weight: .regular))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: CinemaSpacing.spacing3)
                if inFlight {
                    ProgressView()
                } else {
                    Image(systemName: "trash")
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            .tvSettingsFocusable(isFocused: isFocused, accent: themeManager.accent, colorScheme: colorScheme)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focus, equals: field)
        .accessibilityHint(loc.localized("admin.liveTv.remove"))
    }

    // MARK: - Form

    /// « Ajouter une source »: the address (URL or server path), an optional
    /// name, and how many channels the server may open at once (0 =
    /// « Illimité », − / + clamped by `steppedTunerCount`). Menu leaves it
    /// (the keyboard first, when it is up).
    private var form: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            sectionLabel(loc.localized("admin.liveTv.add"))

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                GlassTextField(
                    label: loc.localized("admin.liveTv.add.address"),
                    text: $viewModel.draftAddress,
                    placeholder: loc.localized("admin.liveTv.add.addressPlaceholder"),
                    focusRequest: $addressFocusRequest
                )
                .onChange(of: viewModel.draftAddress) {
                    viewModel.addressProblem = nil
                    viewModel.addErrorMessage = nil
                }
                if let problem = viewModel.addressProblem {
                    Text(loc.localized(problem == .empty ? "admin.liveTv.add.addressEmpty"
                                                         : "admin.liveTv.add.addressInvalid"))
                        .font(.system(size: CinemaScale.pt(18), weight: .medium))
                        .foregroundStyle(CinemaColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    hint(loc.localized("admin.liveTv.add.addressHint"))
                }
            }

            GlassTextField(
                label: loc.localized("admin.liveTv.add.name"),
                text: $viewModel.draftName,
                placeholder: loc.localized("admin.liveTv.add.namePlaceholder")
            )

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                streamsRow
                hint(loc.localized("admin.liveTv.add.streamsHint"))
            }

            if let message = viewModel.addErrorMessage {
                // Mapped by the view model (`userFacingMessage`, or the
                // « list unreadable » line of its own).
                Text(message)
                    .font(.system(size: CinemaScale.pt(18), weight: .medium))
                    .foregroundStyle(CinemaColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // A full-width focus section: Down from − / + (far right) found
            // nothing straight below and never reached the button (seen).
            HStack {
                CinemaButton(
                    title: loc.localized("admin.liveTv.add.submit"),
                    style: .accent,
                    isLoading: viewModel.isAdding
                ) {
                    submit()
                }
                .frame(width: CinemaTVLayout.ctaWidth)
                .focused($focus, equals: .submit)
                Spacer(minLength: 0)
            }
            .focusSection()
            .padding(.top, CinemaSpacing.spacing2)
        }
    }

    /// « Flux simultanés »: the value between − and +. The buttons clamp at
    /// 0 / 99 instead of disabling (a disabled button would drop the focus).
    private var streamsRow: some View {
        HStack(spacing: CinemaSpacing.spacing4) {
            Text(loc.localized("admin.liveTv.add.streams"))
                .font(.system(size: CinemaScale.pt(20), weight: .medium))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Spacer(minLength: CinemaSpacing.spacing3)
            stepButton(field: .decrease, systemImage: "minus", delta: -1,
                       label: loc.localized("admin.liveTv.add.streams.decrease"))
            Text(streamsValue)
                .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                .foregroundStyle(CinemaColor.onSurface)
                .monospacedDigit()
                .fixedSize()
                .frame(minWidth: CinemaScale.pt(120))
                .accessibilityLabel(loc.localized("admin.liveTv.add.streams"))
                .accessibilityValue(streamsValue)
            stepButton(field: .increase, systemImage: "plus", delta: 1,
                       label: loc.localized("admin.liveTv.add.streams.increase"))
        }
        .padding(.horizontal, CinemaSpacing.spacing4)
        .padding(.vertical, CinemaSpacing.spacing3)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
        )
    }

    private func stepButton(field: Field, systemImage: String, delta: Int, label: String) -> some View {
        Button {
            viewModel.draftTunerCount = AdminLiveTvViewModel.steppedTunerCount(viewModel.draftTunerCount, by: delta)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: CinemaScale.pt(22), weight: .bold))
                .foregroundStyle(CinemaColor.onSurface)
                .frame(width: CinemaScale.pt(64), height: CinemaScale.pt(56))
        }
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
        .focused($focus, equals: field)
        .accessibilityLabel(label)
    }

    private var streamsValue: String {
        viewModel.draftTunerCount == 0
            ? loc.localized("admin.liveTv.add.streamsUnlimited")
            : "\(viewModel.draftTunerCount)"
    }

    // MARK: - Actions

    /// Adds the drafted list; on success back to the list (only if the form
    /// is still the page — Menu may have left it while the server read the
    /// list) with a toast. A failure keeps the form and its message; when the
    /// form is no longer on screen, the message comes as an error toast
    /// instead (it would otherwise land on a form nobody sees).
    private func submit() {
        guard !viewModel.isAdding else { return }
        Task {
            let ok = await viewModel.add(using: appState.apiClient, loc: loc)
            let formShown = settingsNav.liveTvSourcesPage == .add
            if ok {
                toasts.success(loc.localized("admin.liveTv.add.success"))
                if formShown { settingsNav.liveTvSourcesPage = .list }
            } else if !formShown {
                // Already mapped by the view model (`userFacingMessage`, or its
                // own « list unreadable » line).
                toasts.error(viewModel.addErrorMessage ?? loc.localized("error.generic"))
            }
        }
    }

    /// Adds the drafted guide; on success back to the list (if the form is
    /// still the page) — the link count is the list's note, the refresh its
    /// progress line. A failure keeps the form and its message, or comes as
    /// an error toast once Menu has left the form.
    private func submitGuide() {
        guard !viewModel.isAddingGuide else { return }
        Task {
            let ok = await viewModel.addGuide(using: appState.apiClient, loc: loc)
            let formShown = settingsNav.liveTvSourcesPage == .addGuide
            if !formShown {
                // Menu left the form while it ran: EVERY outcome as a toast.
                AdminLiveTvViewModel.announceGuideAdd(ok: ok, viewModel: viewModel, toasts: toasts, loc: loc)
            } else if ok {
                settingsNav.liveTvSourcesPage = .list
            }
        }
    }

    /// The guide dialog's confirmation; focus back on « Ajouter un guide ».
    private func removeGuide(_ guide: LiveTvGuide) {
        removingGuideId = guide.id
        Task {
            let ok = await viewModel.removeGuide(guide, using: appState.apiClient, loc: loc)
            removingGuideId = nil
            viewModel.pendingGuideRemoval = nil
            if ok {
                toasts.success(loc.localized("admin.liveTv.guide.remove.success"))
                switch focus {
                case .guide, nil: focus = .addGuide
                default: break
                }
            } else if let message = viewModel.removeGuideErrorMessage {
                toasts.error(message)
            }
        }
    }

    /// The dialog's confirmation: the row shows its progress, then the
    /// focus goes back to « Ajouter une source » (the removed row is gone).
    private func remove(_ source: LiveTvSource) {
        removingId = source.id
        Task {
            let ok = await viewModel.remove(source, using: appState.apiClient, loc: loc)
            removingId = nil
            viewModel.pendingRemoval = nil
            if ok {
                toasts.success(loc.localized("admin.liveTv.remove.success"))
                // The removed row held the focus: back on « Ajouter une
                // source », also when the focus was re-homed outside this
                // page's lane (`focus` then reads nil).
                switch focus {
                case .source, nil: focus = .add
                default: break
                }
            } else if let message = viewModel.removeErrorMessage {
                toasts.error(message)
            }
        }
    }

    // MARK: - Pieces

    private func focusPage(_ page: Page, from left: Page? = nil) {
        switch page {
        case .add, .addGuide:
            // Re-armed from false: a request left true by an earlier visit
            // would not change, and the field would not take the focus.
            addressFocusRequest = false
            Task { @MainActor in addressFocusRequest = true }
        case .list:
            switch left {
            case .addGuide: focus = .addGuide
            // Back from the assistant: on « Configurer la TV » while it is
            // still offered (nothing was added), else « Ajouter une source ».
            case .setup: focus = viewModel.isEmpty ? .setup : .add
            default: focus = .add
            }
        case .setup:
            // The assistant focuses its own step (`LiveTvSetupTVPages`).
            break
        }
    }

    private var colorScheme: ColorScheme {
        themeManager.darkModeEnabled ? .dark : .light
    }

    /// A focusable row in the settings style (`tvActionRow`'s look).
    private func actionRow(
        field: Field, icon: String, label: String, inFlight: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: CinemaSpacing.spacing3) {
                Image(systemName: icon)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)
                Text(label)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if inFlight {
                    ProgressView()
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: focus == field, accent: themeManager.accent, colorScheme: colorScheme)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focus, equals: field)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(CinemaFont.label(.medium))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .tracking(1.5)
            .padding(.top, CinemaSpacing.spacing2)
            .accessibilityAddTraits(.isHeader)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: CinemaScale.pt(16), weight: .regular))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
