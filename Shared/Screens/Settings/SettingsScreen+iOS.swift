import SwiftUI
import CinemaxKit

// MARK: - iOS pages (the list itself: `SettingsLanding+iOS.swift`)

#if os(iOS)
extension SettingsScreen {

    // MARK: - iOS Detail Views

    @ViewBuilder
    func settingsDetailView(for category: SettingsCategory) -> some View {
        // Admin landings manage their own scrolling + background so pushed
        // sub-screens aren't fighting the wrapping ScrollView. The remaining
        // static-form categories keep the original wrapper.
        switch category {
        case .pro:
            ProScreen()
        case .administration:
            AdminLandingScreen()
        case .requests:
            // Owns its scroll view, title and bar button: the pull-to-refresh
            // and « Actualiser » live with the lists they re-read.
            // A standalone view: a pushed destination only redraws on
            // `@Observable` changes it reads itself (root RULE).
            RequestsSettingsScreen()
        case .liveTV:
            // Standalone: its rows follow `LiveTvStore.isAvailable` and the
            // account's policy, which a pushed destination only redraws on
            // when it reads them itself (root RULE).
            LiveTvSettingsScreen()
        default:
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                    switch category {
                    case .appearance:
                        IOSAppearanceDetailView()
                    case .account:
                        iOSAccountDetail
                    case .server:
                        iOSServerDetail.watchesServer()
                    case .interface:
                        IOSInterfacePage { iOSInterfaceSubDetailView(for: $0) }
                    case .playback:
                        iOSPlaybackDetail
                    case .debug:
                        iOSDebugDetail
                    case .pro, .administration, .requests, .liveTV:
                        EmptyView() // handled above
                    }
                }
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.bottom, CinemaSpacing.spacing8)
            }
            .settingsPageBackground()
            .settingsPageTitle(category.localizedName(loc))
        }
    }

    // MARK: Account Detail (iOS)

    var iOSAccountDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            SettingsProfileLabel(detail: .role, tier: headerTierLook)
                .padding(CinemaSpacing.spacing3)
                .settingsGroup()
                .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                iOSSettingsSectionHeader(loc.localized("settings.account"))

                VStack(spacing: 0) {
                    navigationRow(icon: "person.crop.circle", label: loc.localized("profile.title")) {
                        showProfile = true
                    }

                    iOSSettingsDivider

                    navigationRow(icon: "heart", label: loc.localized("home.favorites")) {
                        showFavoritesScreen = true
                    }

                    iOSSettingsDivider

                    navigationRow(icon: "clock.arrow.circlepath", label: loc.localized("settings.watchedHistory")) {
                        showWatchedHistory = true
                    }

                    iOSSettingsDivider

                    navigationRow(icon: "lock.shield", label: loc.localized("settings.privacySecurity")) {
                        showPrivacySecurity = true
                    }

                    iOSSettingsDivider

                    if quickConnectEnabled {
                        navigationRow(icon: "qrcode.viewfinder", label: loc.localized("settings.quickConnect")) {
                            showQuickConnectAuthorize = true
                        }

                        iOSSettingsDivider
                    }

                    navigationRow(icon: "person.2.circle", label: loc.localized("settings.switchAccount")) {
                        showUserSwitch = true
                    }

                    iOSSettingsDivider

                    Button {
                        showLogOutAlert = true
                    } label: {
                        iOSSettingsRow {
                            HStack(spacing: 0) {
                                iOSRowIcon(systemName: "rectangle.portrait.and.arrow.right", color: CinemaColor.error)

                                Text(loc.localized("action.logOut"))
                                    .font(CinemaFont.dynamicLabel(.large))
                                    .foregroundStyle(CinemaColor.error)

                                Spacer()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .settingsGroup()
            }
        }
        .alert(loc.localized("action.logOut"), isPresented: $showLogOutAlert) {
            Button(loc.localized("action.logOut"), role: .destructive) {
                // Revokes this device's session server-side, keeps the (now
                // tokenless) registry entry, and hops to another registered
                // server when one still holds a valid session — `performLogout`
                // toasts that hop, which is otherwise unexplained.
                Task { await performLogout() }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("settings.logOutConfirm"))
        }
    }

    // MARK: Server Detail (iOS)

    var iOSServerDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                iOSSettingsSectionHeader(loc.localized("settings.infrastructure"))

                IOSActiveServerCard { SettingsServerBadge() }
            }

            // Servers (multi-server list)
            VStack(spacing: 0) {
                navigationRow(icon: "server.rack", label: loc.localized("settings.servers")) {
                    showServers = true
                }
                iOSSettingsDivider
                navigationRow(icon: "sparkles", label: loc.localized("settings.discoverApp")) {
                    showOnboarding = true
                }
                iOSSettingsDivider
                navigationRow(icon: "wand.and.stars", label: loc.localized("settings.whatsNew")) {
                    showWhatsNew = true
                }
            }
            .settingsGroup()

            // Refresh Catalogue
            VStack(spacing: 0) {
                Button { refreshCatalogue() } label: {
                    iOSSettingsRow {
                        HStack(alignment: .center, spacing: 0) {
                            iOSRowIcon(systemName: "arrow.triangle.2.circlepath", color: themeManager.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(loc.localized("settings.refreshCatalogue"))
                                    .font(CinemaFont.dynamicLabel(.large))
                                    .foregroundStyle(CinemaColor.onSurface)
                                Text(loc.localized("settings.refreshCatalogue.subtitle"))
                                    .font(CinemaFont.dynamicLabel(.medium))
                                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .settingsGroup()
        }
    }

    // MARK: - iOS Interface Sub-Detail Views

    @ViewBuilder
    func iOSInterfaceSubDetailView(for sub: InterfaceSubcategory) -> some View {
        // Menu has its own root chrome (background + title); the other
        // sub-pages share the standard ScrollView + glassPanel wrapper.
        if sub == .menu {
            MenuSettingsScreen()
        } else {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                    switch sub {
                    case .menu:       EmptyView() // handled above
                    case .homePage:   iOSHomePageSection
                    case .library:    iOSLibrarySection
                    case .detailPage: iOSDetailPageSection
                    }
                }
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.bottom, CinemaSpacing.spacing8)
            }
            .settingsPageBackground()
            .settingsPageTitle(sub.localizedName(loc))
        }
    }

    /// The rows as on Home. « Rangées par genre » is followed by the page that
    /// chooses them, while it is on.
    var iOSHomePageSection: some View {
        let rows = homePageToggleRows
        let split = (rows.firstIndex { $0.id == "homeGenreRows" } ?? rows.count - 1) + 1
        let after = Array(rows[split...])
        return VStack(spacing: 0) {
            iOSToggleRowsJoined(Array(rows[..<split]), accent: themeManager.accent, animated: motionEffects, loc: loc) { row in
                if row.id == "homeUpcoming" { UpcomingSourceCaption() }
            }
            if showGenreRows {
                iOSSettingsDivider
                NavigationLink {
                    IOSHomeGenrePickerView()
                } label: {
                    SettingsListRow(icon: "theatermasks", title: loc.localized("settings.homePage.genreRows.choose")) {
                        EmptyView()
                    }
                }
                .buttonStyle(.plain)
            }
            if !after.isEmpty {
                iOSSettingsDivider
                iOSToggleRowsJoined(after, accent: themeManager.accent, animated: motionEffects, loc: loc)
            }
        }
        .settingsGroup()
    }

    var iOSLibrarySection: some View {
        VStack(spacing: 0) {
            iOSSettingsRow {
                // Label on its own line, the two-option control full-width
                // below it — side-by-side gets squeezed to "Par…/Tout…" once
                // the label + buttons can't share one row (e.g. FR @ 100%).
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                    HStack(spacing: 0) {
                        iOSRowIcon(systemName: "square.grid.2x2", color: themeManager.accent)
                        Text(loc.localized("settings.libraryLayout"))
                            .font(CinemaFont.dynamicLabel(.large))
                            .foregroundStyle(CinemaColor.onSurface)
                        Spacer()
                    }
                    libraryLayoutPicker
                }
            }
        }
        .settingsGroup()
    }

    /// "By genre" = browse (hero + genre rows); "Show all" = flat grid. Each
    /// option takes half the row so the full labels fit.
    var libraryLayoutPicker: some View {
        SettingsChoicePills(
            options: [
                .init(value: LibraryBrowseLayout.browse, label: loc.localized("settings.libraryLayout.browse")),
                .init(value: .grid, label: loc.localized("settings.libraryLayout.grid"))
            ],
            selection: LibraryBrowseLayout(rawValue: libraryBrowseLayout) ?? .browse,
            fillsWidth: true
        ) { libraryBrowseLayout = $0.rawValue }
    }

    var iOSDetailPageSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            VStack(spacing: 0) {
                iOSToggleRowsJoined(detailPageToggleRows, accent: themeManager.accent, animated: motionEffects, loc: loc)
            }
            .settingsGroup()

            // « Masquer les spoilers », the last row: what it hides.
            Text(loc.localized(SettingsHelp.key("detailHideSpoilers")))
                .font(CinemaFont.dynamicLabel(.small))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .padding(.horizontal, CinemaSpacing.spacing2)
        }
    }

    /// Page Lecture top-level : réglages du player (la section Débogage est
    /// devenue la catégorie Debug, 2026-10-22).
    var iOSPlaybackDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            VStack(spacing: 0) {
                iOSToggleRowsJoined(playbackToggleRows, accent: themeManager.accent, animated: motionEffects, loc: loc)
                iOSSettingsDivider
                iOSSleepTimerRow
            }
            .settingsGroup()
            PlaybackLanguageSection()
        }
    }

    /// Page Debug (dernière catégorie) : les outils QA qui fermaient la page
    /// Lecture, inchangés. Visible hors App Store — voir
    /// `SettingsCategory.showsDebug` et `Settings/CLAUDE.md`.
    var iOSDebugDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                VStack(spacing: 0) {
                    iOSToggleRowsJoined(debugToggleRows, accent: themeManager.accent, animated: motionEffects, loc: loc)
                    iOSSettingsDivider
                    EntitlementDebugRows()
                    iOSSettingsDivider
                    DiagnosticsExportRows()
                }
                .settingsGroup()

                Text(loc.localized("settings.debug.diagnostics.footer"))
                    .font(CinemaFont.dynamicLabel(.small))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .padding(.horizontal, CinemaSpacing.spacing2)
            }
        }
    }

    // MARK: - iOS Reusable Components

    func navigationRow(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsListRow(icon: icon, title: label) { EmptyView() }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Sleep Timer Row (iOS)

    /// Menu-based picker for the default sleep timer duration. Label matches the selected
    /// option's localized name ("Off", "30 minutes", etc.).
    @ViewBuilder
    var iOSSleepTimerRow: some View {
        iOSSettingsRow {
            SettingsRowAdaptiveLayout {
                HStack(spacing: 0) {
                    iOSRowIcon(systemName: "moon.zzz", color: themeManager.accent)
                    Text(loc.localized("settings.sleepTimer"))
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                }
            } control: {
                Menu {
                    ForEach(SleepTimerOption.allCases) { option in
                        Button {
                            sleepTimerMinutes = option.rawValue
                        } label: {
                            if sleepTimerMinutes == option.rawValue {
                                Label(loc.localized(option.localizationKey), systemImage: "checkmark")
                            } else {
                                Text(loc.localized(option.localizationKey))
                            }
                        }
                    }
                } label: {
                    let selected = SleepTimerOption(rawValue: sleepTimerMinutes) ?? .disabled
                    HStack(spacing: 4) {
                        Text(loc.localized(selected.localizationKey))
                            .font(CinemaFont.dynamicLabel(.large))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: CinemaScale.pt(11), weight: .semibold))
                            .foregroundStyle(CinemaColor.outlineVariant)
                    }
                }
                .tint(themeManager.accent)
            }
        }
    }
}

/// The active-server card of Réglages → Serveur, with the « Mes serveurs »
/// card context menu for that server: « Renommer » and « Adresse locale… », never
/// « Supprimer » (the server the app is on cannot be removed). The flow is the
/// shared `ServerEntryEditor` (`ServerEntryEditing.swift`), the very one the
/// « Mes serveurs » cards use.
///
/// A standalone `View` owning its editor, NOT a part of the `iOSServerDetail`
/// extension property: that page is a `navigationDestination(item:)`, where an
/// extension property does not re-render on `@Observable` changes (root RULE),
/// so the alerts hung off it would never open. The menu targets
/// `appState.activeServerId` (never `currentActiveEntry`, `ServersScreen` RULE
/// (a)) and carries only the id — the edits re-resolve the entry at action time.
struct IOSActiveServerCard<Badge: View>: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @ViewBuilder let badge: () -> Badge

    @State private var editor = ServerEntryEditor()

    /// The server the app is ON, when it is in the registry.
    private var activeId: String? {
        guard let id = appState.activeServerId,
              appState.servers.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
        HStack(spacing: CinemaSpacing.spacing3) {
            ZStack {
                RoundedRectangle(cornerRadius: CinemaRadius.medium)
                    .fill(themeManager.accent.opacity(0.15))
                    .frame(width: 40, height: 40)

                Image(systemName: "server.rack")
                    .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                    .foregroundStyle(themeManager.accent)
            }

            IOSActiveServerLabel(badge: badge)
        }
        .padding(CinemaSpacing.spacing4)
        .settingsGroup()
        // The long press answers on the whole panel, padding included, and the
        // lifted preview keeps the panel's corners.
        .contentShape(.interaction, shape)
        .contentShape(.contextMenuPreview, shape)
        .contextMenu {
            if let activeId {
                editor.renameButton(for: activeId, appState: appState, loc: loc)
                editor.localAddressButton(for: activeId, appState: appState, loc: loc)
            }
        }
        .serverEntryEditing(editor)
    }
}

/// Name + address of the active server on the Server page.
///
/// A standalone `View` with its own `@Environment`, NOT a read of
/// `SettingsScreen.serverName`: that page is rendered through
/// `navigationDestination(item:)`, where an extension property does not
/// re-render on `@Observable` changes (see the iOS `NavigationStack` RULE) —
/// a switch made from « Mes serveurs », presented over this page, left the
/// previous server's name on it.
///
/// The status badge (« EN LIGNE ») rides the NAME row, so the address and
/// route lines under it span the card's full width: beside the badge they had
/// ~135 pt on an iPhone, the public address was cut and « Local · host:port »
/// never fit.
struct IOSActiveServerLabel<Badge: View>: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @ViewBuilder let badge: () -> Badge

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing2) {
                Text(appState.activeServerDisplayName)
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)

                badge()
                    .fixedSize()
            }

            Text(appState.activeServerAddress ?? loc.localized("settings.server.unknownAddress"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .lineLimit(1)
                .truncationMode(.middle)

            // The road being dialled: « Local · 192.168.1.10:8920 » / « Internet ».
            ServerRouteLine(font: CinemaFont.dynamicLabel(.medium))
        }
    }
}

// MARK: - iOS Home Genre Rows Picker

/// Native multi-select `List` for choosing which genres appear as rows on
/// Home. Pushed from the Home page settings section. Standalone `View` so its
/// `@State` (fetched genres) and `@AppStorage` selection drive re-renders even
/// though it's reached through a `NavigationLink` inside the settings stack.
/// Selection persists through `HomeGenrePreferences` (`home.selectedGenres`).
struct IOSHomeGenrePickerView: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    /// Held only for reactivity — the source of truth is `HomeGenrePreferences`.
    @AppStorage(SettingsKey.homeSelectedGenres) private var selectionJSON: String = ""
    @State private var availableGenres: [String] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if availableGenres.isEmpty {
                EmptyStateView(
                    systemImage: "theatermasks",
                    title: loc.localized("settings.homePage.genreRows.empty")
                )
            } else {
                List(availableGenres, id: \.self, selection: selectionBinding) { genre in
                    Text(genre)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .listRowBackground(CinemaColor.surfaceContainer)
                }
                .environment(\.editMode, .constant(.active))
                .scrollContentBackground(.hidden)
                .tint(themeManager.accent)
            }
        }
        .settingsPageBackground()
        .navigationTitle(loc.localized("settings.homePage.genreRows"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !availableGenres.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.localized(allSelected
                        ? "settings.homePage.genreRows.deselectAll"
                        : "settings.homePage.genreRows.selectAll")) {
                        HomeGenrePreferences.setSelectedGenres(allSelected ? [] : availableGenres)
                    }
                    .tint(themeManager.accent)
                }
            }
        }
        .task { await loadGenres() }
    }

    /// `true` when every available genre is currently selected — drives the
    /// select-all / deselect-all toggle label and action.
    private var allSelected: Bool {
        !availableGenres.isEmpty && selectionBinding.wrappedValue.count == availableGenres.count
    }

    /// `Set` binding the multi-select `List` drives. The getter falls back to a
    /// default prefix while unconfigured so the checkmarks match what Home
    /// shows; the first edit materializes the explicit selection.
    private var selectionBinding: Binding<Set<String>> {
        Binding(
            get: {
                let explicit = HomeGenrePreferences.decode(selectionJSON)
                if explicit.isEmpty && !HomeGenrePreferences.isConfigured() {
                    return Set(availableGenres.prefix(HomeGenrePreferences.defaultRowCount))
                }
                return Set(explicit)
            },
            set: { newValue in
                // Persist in canonical (available) order — matches Home's row order.
                HomeGenrePreferences.setSelectedGenres(availableGenres.filter { newValue.contains($0) })
            }
        )
    }

    private func loadGenres() async {
        guard let userId = appState.currentUserId else { isLoading = false; return }
        let genres = (try? await appState.apiClient.getGenres(
            userId: userId, includeItemTypes: [.movie, .series]
        )) ?? []
        availableGenres = genres.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        isLoading = false
    }
}

#endif
