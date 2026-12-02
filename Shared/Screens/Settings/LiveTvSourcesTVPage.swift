#if os(tvOS)
import SwiftUI
import CinemaxKit

/// Réglages → « TV en direct » → Sources on Apple TV: the server's channel
/// sources (list, add an M3U list, remove one) — the one administration page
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
    /// The source being removed, for its row's progress (the view model's
    /// `pendingRemoval` is cleared as soon as the dialog closes).
    @State private var removingId: String?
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
    }

    var body: some View {
        Group {
            switch page {
            case .list: list
            case .add: form
            }
        }
        // Wired and loaded once for the page, on the OUTER view: switching
        // to the form and back keeps the list (and the drafts) as they were.
        .task {
            viewModel.refreshChannels = { [liveTv, appState] in await liveTv.refresh(using: appState) }
            viewModel.invalidateChannels = { [appState] in appState.apiClient.invalidateLiveTvChannels() }
            focusPage(page)
            if viewModel.sources.isEmpty {
                await viewModel.load(using: appState.apiClient, loc: loc)
            }
        }
        .onChange(of: page) { _, now in
            // The focused control left with the page: the form opens on the
            // address, the list comes back on « Ajouter une source ».
            Task { @MainActor in focusPage(now) }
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
    }

    // MARK: - List

    private var list: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            if viewModel.didAddSource {
                addedNote
            }
            sectionLabel(loc.localized("admin.liveTv.sources"))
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
        } else {
            ForEach(viewModel.sources) { source in
                sourceRow(source)
            }
        }
    }

    /// Where the new channels show up: the « TV » tab when the bar holds it,
    /// else the custom menu (`AdminLiveTvViewModel.addedNotePlace`).
    private var addedNote: some View {
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: CinemaScale.pt(20)))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            Text(loc.localized(
                "admin.liveTv.add.note",
                AdminLiveTvViewModel.addedNotePlace(tabIDs: menuConfig.resolvedTabs.map(\.id), loc: loc)
            ))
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

    private func focusPage(_ page: Page) {
        switch page {
        case .add:
            // Re-armed from false: a request left true by an earlier visit
            // would not change, and the field would not take the focus.
            addressFocusRequest = false
            Task { @MainActor in addressFocusRequest = true }
        case .list: focus = .add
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
