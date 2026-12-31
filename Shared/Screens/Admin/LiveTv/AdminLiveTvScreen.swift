#if os(iOS)
import SwiftUI
import CinemaxKit

/// Administration → « TV en direct »: the sources the server takes its
/// channels from, then its programme guides. Lists every source (M3U and
/// HDHomeRun), adds an M3U list, removes one after a confirmation; lists the
/// guides, adds an XMLTV guide, removes one — the channels are linked to the
/// guides by name automatically after a guide add and after a source add or
/// removal, then the guide refresh is followed; « Actualiser les programmes »
/// (a guide's « … ») reruns it by hand. Under the guides, how many channels
/// have a programme right now. Reached only when
/// `AdminLiveTvViewModel.canManage` passes.
struct AdminLiveTvScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts
    /// The app's channel list, re-read after an add / a removal so the « TV »
    /// tab and Réglages → « TV en direct » follow the change.
    @Environment(LiveTvStore.self) private var liveTv
    /// Whether the bar holds « TV » — the post-add note names it, or the menu.
    @Environment(MenuConfigStore.self) private var menuConfig
    /// « Configurer »'s request (`pendingLiveTvSetup`), taken after the load.
    @Environment(SettingsNavCoordinator.self) private var settingsNav

    @State private var viewModel = AdminLiveTvViewModel()
    /// Bumped by a « Configurer » that finds this screen already up: the
    /// request is decided on a FRESH read (`.task(id:)` below), never on the
    /// list this screen loaded earlier — the server may have been set up
    /// since (seen 12/12: the assistant opened over a configured server).
    @State private var configureReload = 0

    var body: some View {
        AdminLoadStateContainer(
            isLoading: viewModel.isLoading && viewModel.sources.isEmpty,
            errorMessage: viewModel.errorMessage,
            isEmpty: viewModel.isEmpty,
            emptyIcon: "antenna.radiowaves.left.and.right",
            emptyTitle: loc.localized("admin.liveTv.empty.title"),
            emptySubtitle: loc.localized("admin.liveTv.empty.subtitle"),
            // Nothing configured: the setup assistant, not the short form
            // (the toolbar « + » keeps the form).
            emptyActionTitle: loc.localized("admin.liveTv.setup.start"),
            onRetry: { Task { await viewModel.load(using: appState.apiClient, loc: loc) } },
            onEmptyAction: { viewModel.beginSetup() },
            content: { sourcesList }
        )
        .background(CinemaColor.surface.ignoresSafeArea())
        .navigationTitle(loc.localized("admin.liveTv.title"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.beginAdd()
                } label: {
                    Image(systemName: "plus")
                }
                .tint(themeManager.accent)
                .accessibilityLabel(loc.localized("admin.liveTv.add"))
            }
        }
        .refreshable { await viewModel.load(using: appState.apiClient, loc: loc) }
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
            // The process's watch: it outlives this screen (no stop on
            // disappear), so leaving mid-refresh still drops the caches.
            viewModel.guideMonitor = liveTv.guideRefresh
            // The process's linking owner: a run started by an earlier visit
            // keeps the guide operations busy here too, and its note shows.
            viewModel.guideLinker = liveTv.guideLinker
            viewModel.currentSession = { [appState] in appState.activeAccountKey }
            if viewModel.sources.isEmpty && viewModel.guides.isEmpty {
                await viewModel.load(using: appState.apiClient, loc: loc)
            } else if !viewModel.guideMonitor.isWatching {
                await viewModel.followGuideRefresh(.resume, using: appState.apiClient)
            }
            takeConfigureRequest(cancelled: Task.isCancelled)
            // The status line under the guides reads the store: brought up
            // to date once (two cheap cached reads, never the mapping options).
            await liveTv.refresh(using: appState)
            await liveTv.refreshAiring(using: appState)
        }
        // A « Configurer » made while this screen is already up: read again,
        // then decided. And a load that ends (« Réessayer », a pull): the
        // request is taken there.
        .onChange(of: settingsNav.pendingLiveTvSetup) { _, pending in
            if pending { configureReload &+= 1 }
        }
        .task(id: configureReload) {
            guard configureReload > 0, settingsNav.pendingLiveTvSetup else { return }
            await viewModel.load(using: appState.apiClient, loc: loc)
            takeConfigureRequest(cancelled: Task.isCancelled)
        }
        .onChange(of: viewModel.isLoading) { _, loading in
            if !loading { takeConfigureRequest(cancelled: false) }
        }
        .sheet(isPresented: $viewModel.showAddSheet) {
            AdminLiveTvAddSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showAddGuideSheet) {
            AdminLiveTvAddGuideSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showSetupAssistant) {
            LiveTvSetupAssistantSheet(viewModel: viewModel)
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
            Button(loc.localized("admin.liveTv.remove.confirm"), role: .destructive) {
                Task {
                    await viewModel.announcing {
                        await viewModel.remove(source, using: appState.apiClient, loc: loc)
                    } _: { ok in
                        if ok {
                            toasts.success(loc.localized("admin.liveTv.remove.success"))
                        } else if let message = viewModel.removeErrorMessage {
                            toasts.error(message)
                        }
                    }
                    viewModel.pendingRemoval = nil
                }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {
                viewModel.pendingRemoval = nil
            }
        } message: { source in
            Text(AdminLiveTvViewModel.removalMessage(for: source, loc: loc))
        }
    }

    /// « Configurer »'s request (`LiveTvSetupArrival.decision`): taken by a
    /// run that is not cancelled, with no load running, whatever the answer;
    /// the assistant opens only while nothing is configured and no add sheet
    /// is up (the toolbar « + » works during the load).
    private func takeConfigureRequest(cancelled: Bool) {
        let decision = LiveTvSetupArrival.decision(.init(
            pending: settingsNav.pendingLiveTvSetup, isLoading: !viewModel.isLoaded, isCancelled: cancelled,
            isEmpty: viewModel.isEmpty,
            canManage: AdminLiveTvViewModel.canManage(LiveTvStore.currentPolicy(appState)),
            isFree: !viewModel.showAddSheet && !viewModel.showAddGuideSheet))
        guard decision != .leave else { return }
        _ = settingsNav.takePendingLiveTvSetup()
        if decision == .takeAndOpen { viewModel.beginSetup() }
    }

    // MARK: - List

    private var sourcesList: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                if viewModel.didAddSource {
                    addedNote
                }
                AdminSectionGroup(loc.localized("admin.liveTv.sources")) {
                    if viewModel.sources.isEmpty {
                        // A guide left without a source: the guides stay
                        // listed below so it can be removed.
                        guideInfoRow(loc.localized("admin.liveTv.empty.subtitle"), color: CinemaColor.onSurfaceVariant)
                    }
                    ForEach(viewModel.sources) { source in
                        sourceRow(source)
                        if source.id != viewModel.sources.last?.id {
                            iOSSettingsDivider
                        }
                    }
                }
                guidesSection
            }
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.top, CinemaSpacing.spacing4)
            .padding(.bottom, CinemaSpacing.spacing8)
        }
    }

    // MARK: - Added note

    /// Where the new channels show up: the « TV » tab when the bar holds it,
    /// else the custom menu (`AdminLiveTvViewModel.addedNotePlace`). Read from
    /// the live `resolvedTabs`, so the wording follows the tab's arrival.
    private var addedNote: some View {
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: CinemaScale.pt(18)))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            Text(loc.localized(
                "admin.liveTv.add.note",
                AdminLiveTvViewModel.addedNotePlace(tabIDs: menuConfig.resolvedTabs.map(\.id), loc: loc)
            ))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(CinemaSpacing.spacing4)
        .background(themeManager.accent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Guides

    /// « Guide »: the server's guides, the refresh in progress, « Ajouter un
    /// guide », what the last linking found, then how many channels have a
    /// programme right now.
    private var guidesSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            AdminSectionGroup(loc.localized("admin.liveTv.guides")) {
                if let message = viewModel.guidesErrorMessage {
                    // Already mapped through `userFacingMessage`.
                    guideInfoRow(message, color: CinemaColor.error)
                    iOSSettingsDivider
                } else if viewModel.guides.isEmpty {
                    guideInfoRow(loc.localized("admin.liveTv.guides.empty"), color: CinemaColor.onSurfaceVariant)
                    iOSSettingsDivider
                }
                ForEach(viewModel.guides) { guide in
                    guideRow(guide)
                    iOSSettingsDivider
                }
                if viewModel.showsGuideRefresh, let phase = viewModel.guideRefresh {
                    iOSSettingsRow {
                        HStack(spacing: CinemaSpacing.spacing3) {
                            ProgressView()
                                .tint(themeManager.accent)
                            Text(AdminLiveTvViewModel.guideRefreshLabel(phase, loc: loc))
                                .font(CinemaFont.dynamicLabel(.medium))
                                .foregroundStyle(CinemaColor.onSurface)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    iOSSettingsDivider
                }
                Button {
                    viewModel.beginAddGuide()
                } label: {
                    iOSSettingsRow {
                        HStack(spacing: CinemaSpacing.spacing3) {
                            iOSRowIcon(systemName: "plus", color: themeManager.accent)
                            Text(loc.localized("admin.liveTv.guide.add"))
                                .font(CinemaFont.dynamicLabel(.large))
                                .foregroundStyle(CinemaColor.onSurface)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            // Any guide operation in flight (an add, a linking
                            // run — manual or automatic), as on Apple TV.
                            if viewModel.isGuideBusy {
                                ProgressView()
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isGuideBusy)
            }
            if let result = viewModel.guideLinkResult {
                HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                    Image(systemName: result.linked > 0 && result.failed == 0 ? "checkmark.circle" : "info.circle")
                        .font(.system(size: CinemaScale.pt(18)))
                        .foregroundStyle(themeManager.accent)
                        .accessibilityHidden(true)
                    Text(AdminLiveTvViewModel.guideLinkMessage(result, refreshing: viewModel.showsGuideRefresh, loc: loc))
                        .font(CinemaFont.dynamicLabel(.medium))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(CinemaSpacing.spacing4)
                .background(themeManager.accent.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                .accessibilityElement(children: .combine)
            }
            if let coverage = AdminLiveTvViewModel.guideCoverageMessage(
                hasGuide: viewModel.showsGuideCoverage,
                coverage: LiveTvGuideCoverage.read(channels: liveTv.channels, airing: liveTv.airing),
                loc: loc
            ) {
                HStack(alignment: .top, spacing: CinemaSpacing.spacing2) {
                    Image(systemName: "tv")
                        .font(CinemaFont.dynamicLabel(.small))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .accessibilityHidden(true)
                    Text(coverage)
                        .font(CinemaFont.dynamicLabel(.small))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, CinemaSpacing.spacing4)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func guideInfoRow(_ text: String, color: Color) -> some View {
        iOSSettingsRow {
            Text(text)
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One guide: its SHOWN address (no query, no credentials), wrapped,
    /// then its type; « … » → « Actualiser les programmes » or remove.
    private func guideRow(_ guide: LiveTvGuide) -> some View {
        let title = AdminLiveTvViewModel.guideTitle(guide)
        return iOSSettingsRow {
            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                iOSRowIcon(systemName: "calendar", color: themeManager.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Text(AdminLiveTvViewModel.guideTypeLabel(guide, loc: loc))
                        .font(CinemaFont.dynamicLabel(.small))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                    if let progress = AdminLiveTvViewModel.guideRowProgress(
                        relinking: viewModel.relinkingGuideId == guide.id, step: viewModel.relinkStep, loc: loc) {
                        HStack(spacing: CinemaSpacing.spacing2) {
                            ProgressView()
                            Text(progress)
                                .font(CinemaFont.dynamicLabel(.small))
                                .foregroundStyle(CinemaColor.onSurfaceVariant)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    Button {
                        Task { await viewModel.relinkGuide(guide, using: appState.apiClient) }
                    } label: {
                        Label(loc.localized("admin.liveTv.guide.refreshProgrammes"), systemImage: "arrow.clockwise")
                    }
                    .disabled(viewModel.isGuideBusy)
                    Button(role: .destructive) {
                        viewModel.pendingGuideRemoval = guide
                    } label: {
                        Label(loc.localized("admin.liveTv.remove"), systemImage: "trash")
                    }
                    // Not while a linking run goes through the guides (as on Apple TV).
                    .disabled(viewModel.isGuideBusy)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(loc.localized("admin.liveTv.actions", title))
                .disabled(viewModel.isRemovingGuide)
                // On the guide's own « … »: iPad draws the dialog as a
                // popover pointing at what opened it.
                .confirmationDialog(
                    loc.localized("admin.liveTv.guide.remove.title"),
                    isPresented: Binding(
                        get: { viewModel.pendingGuideRemoval?.id == guide.id },
                        set: { if !$0 { viewModel.pendingGuideRemoval = nil } }
                    ),
                    titleVisibility: .visible
                ) {
                    Button(loc.localized("admin.liveTv.guide.remove.confirm"), role: .destructive) {
                        removeGuide(guide)
                    }
                    Button(loc.localized("action.cancel"), role: .cancel) {
                        viewModel.pendingGuideRemoval = nil
                    }
                } message: {
                    Text(AdminLiveTvViewModel.guideRemovalMessage(guide, loc: loc))
                }
            }
        }
    }

    private func removeGuide(_ guide: LiveTvGuide) {
        Task {
            await viewModel.announcing {
                await viewModel.removeGuide(guide, using: appState.apiClient, loc: loc)
            } _: { ok in
                if ok {
                    toasts.success(loc.localized("admin.liveTv.guide.remove.success"))
                } else if let message = viewModel.removeGuideErrorMessage {
                    toasts.error(message)
                }
            }
            viewModel.pendingGuideRemoval = nil
        }
    }

    // MARK: - Row

    private func sourceRow(_ source: LiveTvSource) -> some View {
        iOSSettingsRow {
            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                iOSRowIcon(systemName: AdminLiveTvViewModel.icon(for: source.kind), color: themeManager.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.displayName)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                    if source.friendlyName != nil, !source.displayAddress.isEmpty {
                        // The whole SHOWN address, wrapped — a path cut in the
                        // middle is unreadable; no query, no credentials.
                        Text(source.displayAddress)
                            .font(CinemaFont.dynamicLabel(.small))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    Text("\(AdminLiveTvViewModel.typeLabel(for: source.kind, loc: loc)) · \(AdminLiveTvViewModel.streamsLabel(source.tunerCount, loc: loc))")
                        .font(CinemaFont.dynamicLabel(.small))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Menu {
                    Button(role: .destructive) {
                        viewModel.pendingRemoval = source
                    } label: {
                        Label(loc.localized("admin.liveTv.remove"), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(loc.localized("admin.liveTv.actions", source.displayName))
                .disabled(viewModel.isRemoving)
            }
        }
    }
}

// MARK: - Add guide sheet

/// « Ajouter un guide »: one field, the XMLTV guide's address (URL or server
/// path). While it runs: the server reads the guide, then the channels are
/// linked one by one (« Association des programmes : n sur N »).
private struct AdminLiveTvAddGuideSheet: View {
    @Bindable var viewModel: AdminLiveTvViewModel

    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                        GlassTextField(
                            label: loc.localized("admin.liveTv.guide.add.address"),
                            text: $viewModel.draftGuideAddress,
                            placeholder: loc.localized("admin.liveTv.guide.add.addressPlaceholder"),
                            keyboardType: .URL
                        )
                        .onChange(of: viewModel.draftGuideAddress) {
                            viewModel.guideAddressProblem = nil
                            viewModel.addGuideErrorMessage = nil
                        }
                        if let problem = viewModel.guideAddressProblem {
                            Text(loc.localized(problem == .empty ? "admin.liveTv.guide.add.addressEmpty"
                                                                 : "admin.liveTv.add.addressInvalid"))
                                .font(CinemaFont.dynamicLabel(.medium))
                                .foregroundStyle(CinemaColor.error)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(loc.localized("admin.liveTv.guide.add.addressHint"))
                                .font(CinemaFont.dynamicLabel(.small))
                                .foregroundStyle(CinemaColor.onSurfaceVariant)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let message = viewModel.addGuideErrorMessage {
                        Text(message)
                            .font(CinemaFont.dynamicLabel(.medium))
                            .foregroundStyle(CinemaColor.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    CinemaButton(
                        title: loc.localized("admin.liveTv.add.submit"),
                        style: .accent,
                        isLoading: viewModel.isAddingGuide
                    ) {
                        submit()
                    }
                    .disabled(viewModel.isAddingGuide)
                    .padding(.top, CinemaSpacing.spacing3)

                    if let progress = AdminLiveTvViewModel.guideAddProgress(viewModel.guideAddStep, loc: loc) {
                        Text(progress)
                            .font(CinemaFont.dynamicLabel(.medium))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(CinemaSpacing.spacing4)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(CinemaColor.surface.ignoresSafeArea())
            .navigationTitle(loc.localized("admin.liveTv.guide.add"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(loc.localized("action.cancel")) { viewModel.closeAddGuideForm() }
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
        }
        .presentationDetents([.large])
        // Same rule as the source form: a typed address is never thrown
        // away by a swipe. An add in flight keeps running if « Annuler »
        // closes the form; its result lands under the guides.
        .interactiveDismissDisabled(viewModel.isAddingGuide || !viewModel.draftGuideAddress.isEmpty)
    }

    /// « Annuler » stays enabled during an add, like the source form's: the
    /// add goes on, and once the form is closed EVERY outcome comes as a
    /// toast (`announceGuideAdd`) — success, « added but its programmes not
    /// matched », error.
    private func submit() {
        Task {
            await viewModel.announcing {
                await viewModel.addGuide(using: appState.apiClient, loc: loc)
            } _: { ok in
                if viewModel.addGuideFormClosedEarly {
                    AdminLiveTvViewModel.announceGuideAdd(ok: ok, viewModel: viewModel, toasts: toasts, loc: loc)
                }
            }
        }
    }
}

// MARK: - Add sheet

/// « Ajouter une source »: an M3U list's address (URL or server path), an
/// optional name and how many channels the server may open at once.
private struct AdminLiveTvAddSheet: View {
    @Bindable var viewModel: AdminLiveTvViewModel

    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                        GlassTextField(
                            label: loc.localized("admin.liveTv.add.address"),
                            text: $viewModel.draftAddress,
                            placeholder: loc.localized("admin.liveTv.add.addressPlaceholder"),
                            keyboardType: .URL
                        )
                        .onChange(of: viewModel.draftAddress) {
                            viewModel.addressProblem = nil
                            viewModel.addErrorMessage = nil
                        }
                        if let problem = viewModel.addressProblem {
                            Text(loc.localized(problem == .empty ? "admin.liveTv.add.addressEmpty"
                                                                 : "admin.liveTv.add.addressInvalid"))
                                .font(CinemaFont.dynamicLabel(.medium))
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
                        AdminLiveTvStreamsStepper(value: $viewModel.draftTunerCount)
                        hint(loc.localized("admin.liveTv.add.streamsHint"))
                    }

                    if let message = viewModel.addErrorMessage {
                        Text(message)
                            .font(CinemaFont.dynamicLabel(.medium))
                            .foregroundStyle(CinemaColor.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    CinemaButton(
                        title: loc.localized("admin.liveTv.add.submit"),
                        style: .accent,
                        isLoading: viewModel.isAdding
                    ) {
                        Task {
                            await viewModel.announcing {
                                await viewModel.add(using: appState.apiClient, loc: loc)
                            } _: { ok in
                                // « Annuler » stays enabled: the add goes on,
                                // and a failure then comes as a toast.
                                AdminLiveTvViewModel.announceSourceAdd(
                                    ok: ok, formShown: viewModel.showAddSheet,
                                    viewModel: viewModel, toasts: toasts, loc: loc)
                            }
                        }
                    }
                    .disabled(viewModel.isAdding)
                    .padding(.top, CinemaSpacing.spacing3)
                }
                .padding(CinemaSpacing.spacing4)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(CinemaColor.surface.ignoresSafeArea())
            .navigationTitle(loc.localized("admin.liveTv.add"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(loc.localized("action.cancel")) { viewModel.showAddSheet = false }
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
        }
        .presentationDetents([.large])
        // A swipe down must not throw away a typed address: once anything is
        // typed, « Annuler » is the way out (a swipe only lowers the keyboard).
        .interactiveDismissDisabled(viewModel.isAdding || !viewModel.draftAddress.isEmpty || !viewModel.draftName.isEmpty)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(CinemaFont.dynamicLabel(.small))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Streams stepper

/// « Flux simultanés » — 0 is Jellyfin's « no limit ». Shared by the add form
/// (its draft) and the setup assistant (its flow, through the model's mutator).
struct AdminLiveTvStreamsStepper: View {
    @Binding var value: Int

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        iOSSettingsRow {
            SettingsRowAdaptiveLayout {
                Text(loc.localized("admin.liveTv.add.streams"))
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .accessibilityHidden(true) // carried by the stepper's own label
            } control: {
                Stepper(value: $value, in: 0...99) {
                    Text(streamsValue)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .monospacedDigit()
                }
                .fixedSize()
                .tint(themeManager.accent)
                // VoiceOver: « Flux simultanés, Illimité, ajustable » — the
                // visible label is only the value.
                .accessibilityLabel(loc.localized("admin.liveTv.add.streams"))
                .accessibilityValue(streamsValue)
            }
        }
        .glassPanel(cornerRadius: CinemaRadius.large)
    }

    private var streamsValue: String {
        value == 0 ? loc.localized("admin.liveTv.add.streamsUnlimited") : "\(value)"
    }
}
#endif
