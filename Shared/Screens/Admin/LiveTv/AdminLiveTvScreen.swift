#if os(iOS)
import SwiftUI
import CinemaxKit

/// Administration → « TV en direct »: the sources the server takes its
/// channels from. Lists every source (M3U and HDHomeRun), adds an M3U list,
/// removes one after a confirmation. Reached only when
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

    @State private var viewModel = AdminLiveTvViewModel()

    var body: some View {
        AdminLoadStateContainer(
            isLoading: viewModel.isLoading && viewModel.sources.isEmpty,
            errorMessage: viewModel.errorMessage,
            isEmpty: viewModel.isEmpty,
            emptyIcon: "antenna.radiowaves.left.and.right",
            emptyTitle: loc.localized("admin.liveTv.empty.title"),
            emptySubtitle: loc.localized("admin.liveTv.empty.subtitle"),
            emptyActionTitle: loc.localized("admin.liveTv.add"),
            onRetry: { Task { await viewModel.load(using: appState.apiClient, loc: loc) } },
            onEmptyAction: { viewModel.beginAdd() },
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
            viewModel.refreshChannels = { [liveTv, appState] in await liveTv.refresh(using: appState) }
            viewModel.invalidateChannels = { [appState] in appState.apiClient.invalidateLiveTvChannels() }
            if viewModel.sources.isEmpty {
                await viewModel.load(using: appState.apiClient, loc: loc)
            }
        }
        .sheet(isPresented: $viewModel.showAddSheet) {
            AdminLiveTvAddSheet(viewModel: viewModel) {
                toasts.success(loc.localized("admin.liveTv.add.success"))
            }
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
                    let ok = await viewModel.remove(source, using: appState.apiClient, loc: loc)
                    if ok {
                        toasts.success(loc.localized("admin.liveTv.remove.success"))
                    } else if let message = viewModel.removeErrorMessage {
                        toasts.error(message)
                    }
                    viewModel.pendingRemoval = nil
                }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {
                viewModel.pendingRemoval = nil
            }
        } message: { source in
            Text(removalMessage(for: source))
        }
    }

    // MARK: - List

    private var sourcesList: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                if viewModel.didAddSource {
                    addedNote
                }
                AdminSectionGroup(loc.localized("admin.liveTv.sources")) {
                    ForEach(viewModel.sources) { source in
                        sourceRow(source)
                        if source.id != viewModel.sources.last?.id {
                            iOSSettingsDivider
                        }
                    }
                }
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

    // MARK: - Row

    private func sourceRow(_ source: LiveTvSource) -> some View {
        iOSSettingsRow {
            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                iOSRowIcon(systemName: icon(for: source.kind), color: themeManager.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.friendlyName ?? source.url)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                    if source.friendlyName != nil, !source.url.isEmpty {
                        // The whole address, wrapped — a path cut in the middle is unreadable.
                        Text(source.url)
                            .font(CinemaFont.dynamicLabel(.small))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    Text("\(typeLabel(for: source.kind)) · \(streamsLabel(source.tunerCount))")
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
                .accessibilityLabel(loc.localized("admin.liveTv.actions", source.friendlyName ?? source.url))
                .disabled(viewModel.isRemoving)
            }
        }
    }

    private func icon(for kind: LiveTvSource.Kind) -> String {
        switch kind {
        case .m3u: "list.bullet.rectangle"
        case .hdHomeRun, .other: "antenna.radiowaves.left.and.right"
        }
    }

    private func typeLabel(for kind: LiveTvSource.Kind) -> String {
        switch kind {
        case .m3u: loc.localized("admin.liveTv.type.m3u")
        case .hdHomeRun: "HDHomeRun"
        case .other(let name): name.isEmpty ? loc.localized("admin.liveTv.type.unknown") : name
        }
    }

    private func streamsLabel(_ count: Int) -> String {
        count == 0 ? loc.localized("admin.liveTv.streams.unlimited") : loc.counted("admin.liveTv.streams", count)
    }

    private func removalMessage(for source: LiveTvSource) -> String {
        let name = source.friendlyName ?? source.url
        let message = loc.localized("admin.liveTv.remove.message", name)
        guard source.kind != .m3u else { return message }
        return message + "\n\n" + loc.localized("admin.liveTv.remove.notReAddable")
    }
}

// MARK: - Add sheet

/// « Ajouter une source »: an M3U list's address (URL or server path), an
/// optional name and how many channels the server may open at once.
private struct AdminLiveTvAddSheet: View {
    @Bindable var viewModel: AdminLiveTvViewModel
    let onAdded: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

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
                        streamsStepper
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
                            if await viewModel.add(using: appState.apiClient, loc: loc) {
                                onAdded()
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

    /// « Flux simultanés » — 0 is Jellyfin's « no limit ».
    private var streamsStepper: some View {
        iOSSettingsRow {
            SettingsRowAdaptiveLayout {
                Text(loc.localized("admin.liveTv.add.streams"))
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .accessibilityHidden(true) // carried by the stepper's own label
            } control: {
                Stepper(value: $viewModel.draftTunerCount, in: 0...99) {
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
        viewModel.draftTunerCount == 0
            ? loc.localized("admin.liveTv.add.streamsUnlimited")
            : "\(viewModel.draftTunerCount)"
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(CinemaFont.dynamicLabel(.small))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
