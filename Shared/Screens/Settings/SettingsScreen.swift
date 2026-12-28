import SwiftUI
import CinemaxKit
import JellyfinAPI
#if canImport(UIKit)
import UIKit
#endif
import Network

// `AccentOption` + `AccentEasterEgg`         → Shared/DesignSystem/AccentOption.swift
// `CinemaToggleIndicator` + `RainbowAccentSwatch` → Shared/DesignSystem/Components/

// MARK: - Settings Category

enum SettingsCategory: String, CaseIterable, Identifiable {
    // Declaration order = display order on both platforms (consumed by
    // `visibleCases` which preserves `allCases` order). Apparence stays
    // first (its pill is the accented hero on the iOS landing); Lecture
    // sits right after Interface — it hosts the most-consulted playback
    // toggles, promoted out of the Interface hub in the 2026-07 reorg.
    // « Votre niveau » / JellyGlass Pro (story PRO-01). NOT a row of the
    // list (`visibleCases` never returns it): reached from the tier chip
    // under the Settings title (design D), shown only where
    // `ProFeatureGate.showsProEntry` allows. A case so that both platforms
    // route it like any category detail.
    case pro
    case appearance
    case interface
    case playback
    // Live TV (plan Task 9): « Chaînes favorites » and, for a manager on
    // iPhone / iPad, the door to « Sources et guide ». Shown where Live TV is
    // available, and to an iOS manager whose server has no channel yet
    // (Conflict C3) — the caller computes it (`LiveTvSettingsVisibility`) and
    // passes `showsLiveTV`. Not a Pro entry, not admin-only.
    case liveTV
    case account
    // Seerr requests (spec 2026-11-06), right after Compte, both platforms.
    // Listed for a Jellyfin admin always (to set it up) and for anyone else
    // once enabled — never for an age-capped account; the caller computes
    // that (`SeerrAccess.showsSettingsCategory`) and passes `showsRequests`.
    // Its admin rows (configuration, device key) are gated INSIDE the page.
    case requests
    case server
    // Admin-only — gated by `AppState.isAdministrator` at the render site so
    // non-admins never see this row. Server still enforces authorization on
    // every admin endpoint; client-side gating is UX only. ONE category since
    // 2026-10-22: « Admin avancée » (raw value `advancedAdmin`) merged into it;
    // nothing ever persisted a category, and that raw value now decodes to
    // `nil` (the landing).
    case administration
    // QA tools, LAST of the list, both platforms — shown in Debug builds and
    // in a confirmed test environment, never in the App Store build
    // (`showsDebug(environment:isDebugBuild:)`).
    case debug

    var id: String { rawValue }

    /// Whether the page belongs to the signed-in account: its rights open it
    /// and it shows what only that account may read. Closed when the account
    /// changes (`SettingsNavCoordinator.closeAccountScopedPages`) — whatever
    /// the next one may see, its rights being read later. The others follow
    /// the new account by themselves.
    var isAccountScoped: Bool {
        switch self {
        case .liveTV, .requests, .administration: true
        case .pro, .appearance, .interface, .playback, .account, .server, .debug: false
        }
    }

    var icon: String {
        switch self {
        case .pro:            "star.circle"
        case .appearance:     "paintpalette"
        case .interface:      "tv"
        case .playback:       "play.rectangle"
        case .liveTV:         "antenna.radiowaves.left.and.right"
        case .account:        "person"
        case .requests:       "tray.and.arrow.down"
        case .server:         "server.rack"
        case .administration: "shield.lefthalf.filled"
        case .debug:          "ladybug"
        }
    }

    @MainActor func localizedName(_ loc: LocalizationManager) -> String {
        switch self {
        case .pro:            loc.localized("pro.tier.title")
        case .appearance:     loc.localized("settings.appearance")
        case .interface:      loc.localized("settings.interface")
        case .playback:       loc.localized("settings.playback")
        case .liveTV:         loc.localized("settings.liveTv")
        case .account:        loc.localized("settings.account")
        case .requests:       loc.localized("settings.requests")
        case .server:         loc.localized("settings.server")
        case .administration: loc.localized("admin.landing.title")
        case .debug:          loc.localized("settings.debug")
        }
    }

    /// A shorter name for the iOS landing row when the full one does not fit
    /// on its line (accessibility text sizes): « TV en direct » without its
    /// « (bêta) » — a short label, never a truncated one. nil = no other name.
    @MainActor func shortName(_ loc: LocalizationManager) -> String? {
        self == .liveTV ? loc.localized("settings.liveTv.short") : nil
    }

    @MainActor func subtitle(_ loc: LocalizationManager, themeManager: ThemeManager) -> String? {
        switch self {
        case .appearance:
            themeManager.darkModeEnabled ? loc.localized("settings.darkMode") : loc.localized("settings.lightMode")
        default:
            nil
        }
    }

    /// The same, in one word (« Sombre » / « Clair »): what the tvOS pill
    /// shows when `subtitle` does not fit (130 % text) — « Mode… » said nothing.
    @MainActor func shortSubtitle(_ loc: LocalizationManager, themeManager: ThemeManager) -> String? {
        switch self {
        case .appearance:
            loc.localized(themeManager.darkModeEnabled ? "settings.darkMode.short" : "settings.lightMode.short")
        default:
            nil
        }
    }

    /// The Pro feature behind this category, if any (lot B): Administration
    /// and Demandes stay LISTED for a free user, with a PRO badge, and the tap
    /// opens the Pro sheet (`ProFeatureAccess.admit`) instead of the page.
    var proFeature: ProFeatureID? {
        switch self {
        case .administration: .administration
        case .requests: .requests
        default: nil
        }
    }

    /// Whether this category is admin-gated. Used by the iOS landing to hide
    /// admin rows for non-admin users. tvOS never renders these categories
    /// (the admin workflows are mobile-only by product decision). One
    /// deliberate exception: « Demandes » is NOT admin-only — its admin rows
    /// (the Seerr configuration, the device key) are gated inside the page
    /// and DO render on tvOS, where the living-room Apple TV gets set up.
    var isAdminOnly: Bool {
        switch self {
        case .administration: true
        default: false
        }
    }

    /// Whether the Debug category is listed: always in a Debug build (run from
    /// Xcode — it never asks the App Store, and a stale `.production` record in
    /// the Keychain must not hide it), otherwise only once the verified
    /// `AppTransaction` (`EarlyAdopterService.transaction`) has CONFIRMED a
    /// test environment (TestFlight answers `.sandbox`). Unknown ⇒ hidden: an
    /// App Store install offline at its first launch must never show it.
    /// The build flag only ever ADDS visibility (see `Settings/CLAUDE.md`).
    nonisolated static func showsDebug(environment: AppTransactionSnapshot.Environment?, isDebugBuild: Bool) -> Bool {
        if isDebugBuild { return true }
        return environment == .sandbox || environment == .xcode
    }

    /// `true` in a Debug build — the one input `showsDebug` takes from the
    /// compiler.
    nonisolated static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Filters `allCases` by admin visibility, platform, the Debug decision,
    /// the Requests one (`SeerrAccess.showsSettingsCategory`) and the Live TV
    /// one (`LiveTvSettingsVisibility.showsCategory`), both computed by the
    /// caller. Use this instead of raw `allCases` in rendering code — keeps
    /// gating in one place.
    @MainActor static func visibleCases(isAdmin: Bool, isTVOS: Bool, showsDebug: Bool, showsRequests: Bool,
                                        showsLiveTV: Bool) -> [Self] {
        allCases.filter { category in
            if category == .pro { return false }
            if category == .debug { return showsDebug }
            if category == .requests { return showsRequests }
            if category == .liveTV { return showsLiveTV }
            if isTVOS && category.isAdminOnly { return false }
            if category.isAdminOnly && !isAdmin { return false }
            return true
        }
    }
}

// MARK: - Interface Subcategory
//
// The Interface detail page is itself a hub of sub-pages — one per configurable
// screen: main menu, Home, Library, Detail. Playback and Debug moved to the
// top-level `.playback` category in the 2026-07 reorg.

enum InterfaceSubcategory: String, CaseIterable, Identifiable {
    case menu
    case homePage
    case library
    case detailPage

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .menu:       "rectangle.grid.2x2"
        case .homePage:   "house"
        case .library:    "books.vertical"
        case .detailPage: "info.square"
        }
    }

    @MainActor func localizedName(_ loc: LocalizationManager) -> String {
        switch self {
        case .menu:       loc.localized("settings.interface.menu")
        case .homePage:   loc.localized("settings.homePage")
        case .library:    loc.localized("settings.interface.library")
        case .detailPage: loc.localized("settings.detailPage")
        }
    }
}

// MARK: - tvOS Focus Tracking

#if os(tvOS)
enum SettingsFocus: Hashable {
    case category(String)
    case interfaceSub(String)
    case back
    case profile(String)
    case switchAccount
    case refreshConnection
    case toggle(String)
    /// A tile of the « Icône de l'app » page, keyed by `AppIconChoice.id`.
    case appIcon(String)
    case accentColor(String)
    case language(String)
    case rateApp
    /// The landing's « Votre niveau » chip.
    case tierChip
}

/// The row a closed Réglages page gives the focus back to: the one that opened
/// it. tvOS picked the first focusable instead — « Apparence », or the « ‹ »
/// row of the page above (recette 2026-12-28).
enum SettingsReturnFocus {
    /// `nil` for « Votre niveau »: the landing never comes back on its chip
    /// (Settings RULE), tvOS picks the first pill.
    static func row(closing category: SettingsCategory) -> SettingsFocus? {
        category == .pro ? nil : .category(category.rawValue)
    }

    static func row(closing sub: InterfaceSubcategory) -> SettingsFocus {
        .interfaceSub(sub.rawValue)
    }

    static let appIconRow = SettingsFocus.toggle("appIcon")
}
#endif

// MARK: - Settings Screen

struct SettingsScreen: View {
    @Environment(AppState.self) var appState
    @Environment(ThemeManager.self) var themeManager
    @Environment(LocalizationManager.self) var loc
    @Environment(ToastCenter.self) var toasts
    @Environment(SeasonalThemeController.self) var seasonal
    /// Forwarded into `watchedHistorySheet`, whose cards raise the "add to a
    /// playlist" sheet. Optional so a preview / test host without the root
    /// injection doesn't trap (see `MediaCardContextMenu`).
    @Environment(AddToPlaylistPresenter.self) var playlists: AddToPlaylistPresenter?
    /// Forwarded into `watchedHistorySheet` for the same reason as `playlists`
    /// above — its cards' menu now also carries play / "play on…" entries.
    /// Optional for the same reason as `playlists`: a preview / test host
    /// without the root injection would otherwise trap.
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?
    #if os(tvOS)
    @Environment(VideoPlayerCoordinator.self) private var playerCoordinator: VideoPlayerCoordinator?
    #endif
    /// Hoisted out of this view's `@State` because tvOS's `UITabBarController`-
    /// backed `TabView` recreates the hosting controller (and resets `@State`)
    /// whenever the Settings tab's position-index in the bar shifts — toggle
    /// off / reorder / change tab source. The coordinator lives on
    /// `AppNavigation`, which never remounts during normal usage, so the
    /// sub-navigation depth survives the Settings remount.
    @Environment(SettingsNavCoordinator.self) var settingsNav
    /// Forwarded into `privacySecuritySheet` — that sheet is a separate
    /// presentation context and re-injects its environment by hand.
    @Environment(ParentalLockController.self) var parentalLock
    /// Settings → Debug (tvOS; iOS reads them inside `EntitlementDebugRows`,
    /// its Debug page being a pushed destination), the Debug category's
    /// visibility (both platforms)
    /// and the Pro gate of « Changer de compte » (both platforms).
    @Environment(EntitlementStore.self) var entitlements
    @Environment(EarlyAdopterService.self) var earlyAdopter
    @Environment(ProStore.self) var proStore
    @Environment(AccountLockStore.self) var accountLocks
    /// The Pro gate of the Administration row (lot B). Optional like the
    /// presenters above: absent ⇒ ungated.
    @Environment(ProFeatureAccess.self) var proAccess: ProFeatureAccess?
    /// Whether « Demandes » is listed (both platforms) — read at render, so the
    /// row follows the account's Seerr configuration and age cap.
    @Environment(SeerrSession.self) var seerr
    /// Whether « TV en direct » is listed (both platforms) and, on tvOS, what
    /// its page shows — read at render, so the row follows availability.
    @Environment(LiveTvStore.self) var liveTv
    /// Handed to the « Nouveautés » replay, whose two menu offers act on it.
    /// Optional: without it the replay shows those pages as plain pages.
    @Environment(MenuConfigStore.self) private var menuConfig: MenuConfigStore?
    @State var showLogOutAlert = false
    @State var showLicenses = false
    @State var showUserSwitch = false

    /// The tier the Settings header wears (design D) — `nil` = show nothing
    /// (before the Pro launches, see `ProFeatureGate.showsProEntry`).
    /// Whether the Debug category is listed (`SettingsCategory.showsDebug`):
    /// re-read on every render, so it follows the App Store's answer the
    /// moment `EarlyAdopterService` records it.
    var showsDebugCategory: Bool {
        SettingsCategory.showsDebug(environment: earlyAdopter.transaction?.environment,
                                    isDebugBuild: SettingsCategory.isDebugBuild)
    }

    /// « Demandes »: a Jellyfin admin always (to set Seerr up), anyone else
    /// once enabled, never an age-capped account (spec, § Age-capped).
    var showsRequestsCategory: Bool {
        SeerrAccess.showsSettingsCategory(ageCapped: seerr.isAgeCapped, isAdmin: appState.isAdministrator,
                                          config: seerr.config)
    }

    /// The signed-in account may manage the server's Live TV sources.
    var canManageLiveTv: Bool {
        LiveTvSettingsVisibility.canManage(LiveTvStore.currentPolicy(appState))
    }

    /// « TV en direct »: wherever Live TV is available, and to a manager
    /// whose server has no channel yet (Conflict C3), on both platforms. A
    /// capped profile reads `isAvailable == false` (the store applies both caps).
    var showsLiveTVCategory: Bool {
        LiveTvSettingsVisibility.showsCategory(available: liveTv.isAvailable, canManage: canManageLiveTv)
    }

    /// The « Seerr » entry's bubble: « 3 », « 99+ », or nothing
    /// (`SeerrSession.settingsBadgeCount` — requests waiting for a manager of
    /// requests, plus reports open for a manager of reports).
    var pendingBadgeLabel: String? {
        SeerrPendingModel.badgeLabel(seerr.settingsBadgeCount)
    }

    /// What VoiceOver reads after « Seerr »: « 3 demandes à valider »,
    /// « 2 signalements à traiter », or both, each half only when not 0.
    var pendingBadgeValue: String {
        guard pendingBadgeLabel != nil else { return "" }
        return Self.badgeValue(pending: seerr.pendingBadgeCount, issues: seerr.issueBadgeCount, loc: loc)
    }

    static func badgeValue(pending: Int?, issues: Int?, loc: LocalizationManager) -> String {
        var parts: [String] = []
        if let pending, pending > 0 { parts.append(loc.counted("seerr.settings.pendingBubble", pending)) }
        if let issues, issues > 0 { parts.append(loc.counted("seerr.settings.issuesBubble", issues)) }
        return parts.joined(separator: ", ")
    }

    var headerTierLook: ProTierLook? {
        guard entitlements.showsProEntry else { return nil }
        return ProTierLook(tier: entitlements.proTier(earlyAdopter: earlyAdopter), themeManager: themeManager)
    }
    @State var showPrivacySecurity = false
    @State var showQuickConnectAuthorize = false
    @State var showWatchedHistory = false
    @State var showFavoritesScreen = false
    @State var showProfile = false
    @State var showServers = false
    /// The first-run introduction, re-opened from Réglages → Serveur. The
    /// screen is the same one `AppNavigation` shows at first run — only
    /// `isReplay` differs, which is what `OnboardingExit` keys the tvOS Menu
    /// button on.
    @State var showOnboarding = false
    /// « Quoi de neuf », re-opened from Réglages. A replay shows the WHOLE
    /// catalogue (`WhatsNewCatalogue.allPages()`), not the slice this user had
    /// left to see, and stamps nothing — somebody asking for it has not just
    /// updated, they are looking something up. LOCAL state on purpose:
    /// `settingsNav.showsWhatsNewReplay` only MIRRORS it (the tvOS bar holds
    /// while it is up, `whatsNewReplayMirror`; the flag cleared from outside
    /// closes it, never opens it). Bound to the root-lifetime
    /// flag instead (round 1), it was read by an outgoing `SettingsScreen` too
    /// — the instance a bar rebuild leaves alive after its `onDisappear` —
    /// which presented its own cover from outside the window; the live
    /// instance's cover was then dropped and the flag written back to false:
    /// the first press after a hub toggle opened nothing (sweep D2, probe
    /// logs 2026-12-02).
    @State var showWhatsNew = false
    /// TV en direct → « Chaînes favorites » (tvOS: a full-screen cover; iOS
    /// pushes it from `LiveTvSettingsScreen`).
    @State var showLiveTvFavourites = false
    /// « Noter JellyGlass », on the landing of both platforms — what
    /// `AppUpdateChecker.rateAppURL` resolved when the landing appeared; `nil`
    /// hides the row.
    @State var rateAppURL: URL?

    /// Whether the server has Quick Connect enabled — gates the account-screen
    /// "Quick Connect" (authorize) row so we never surface a flow the server
    /// will reject (mirrors the login screen's CTA gating). Resolved once by
    /// `probeQuickConnect`.
    @State var quickConnectEnabled = false
    /// Idempotency guard for `probeQuickConnect`, same rationale as
    /// `serverUsersLoadAttempted` — the tvOS `.task` re-fires on every menu
    /// mutation.
    @State var quickConnectProbeAttempted = false

    /// Convenience pass-throughs so the rest of the code keeps using
    /// `selectedCategory` / `selectedInterfaceSub` and the `$`-projection
    /// bindings without churn. The actual storage is on `settingsNav`.
    var selectedCategory: SettingsCategory? {
        get { settingsNav.selectedCategory }
        nonmutating set { settingsNav.selectedCategory = newValue }
    }
    var selectedInterfaceSub: InterfaceSubcategory? {
        get { settingsNav.selectedInterfaceSub }
        nonmutating set { settingsNav.selectedInterfaceSub = newValue }
    }
    var showsAppIconPage: Bool {
        get { settingsNav.showsAppIconPage }
        nonmutating set { settingsNav.showsAppIconPage = newValue }
    }

    // Shared stored properties — keys + defaults live in SettingsKey
    /// The app's own Motion Effects switch — what the toggle row writes. Every
    /// animation on this screen reads `motionEffects` below instead, which also
    /// honours the system's Reduce Motion.
    @AppStorage(SettingsKey.motionEffects) var motionEffectsSetting: Bool = SettingsKey.Default.motionEffects
    @Environment(\.motionEffectsEnabled) var motionEffects
    /// Drives the Motion Effects row's "the system setting overrides this" line.
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion
    #if os(iOS)
    /// A landscape iPhone shrinks the landing header (`iOSHeader`).
    @Environment(\.verticalSizeClass) var verticalSizeClass
    /// Never read: declaring it makes the landing redraw when the text size
    /// changes. Its row titles (`CinemaFont.dynamic*`) are point sizes computed
    /// while the body runs, so without it they kept the old size while the
    /// « Demandes » bubble — which reads it — took the new one (recette
    /// 2026-11-08: big titles + small bubble, or the reverse).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif
    @AppStorage(SettingsKey.render4K) var render4K: Bool = SettingsKey.Default.render4K
    @AppStorage(SettingsKey.autoPlayNextEpisode) var autoPlayNextEpisode: Bool = SettingsKey.Default.autoPlayNextEpisode
    @AppStorage(SettingsKey.autoSkipIntro) var autoSkipIntro: Bool = SettingsKey.Default.autoSkipIntro
    @AppStorage(SettingsKey.autoSkipCredits) var autoSkipCredits: Bool = SettingsKey.Default.autoSkipCredits
    @AppStorage(SettingsKey.autoSkipRecap) var autoSkipRecap: Bool = SettingsKey.Default.autoSkipRecap
    @AppStorage(SettingsKey.remoteControlEnabled) var remoteControlEnabled: Bool = SettingsKey.Default.remoteControlEnabled
    @AppStorage(SettingsKey.homeShowContinueWatching) var showContinueWatching: Bool = SettingsKey.Default.homeShowContinueWatching
    @AppStorage(SettingsKey.homeShowNextUp) var showNextUp: Bool = SettingsKey.Default.homeShowNextUp
    @AppStorage(SettingsKey.homeShowRecentlyAdded) var showRecentlyAdded: Bool = SettingsKey.Default.homeShowRecentlyAdded
    @AppStorage(SettingsKey.homeShowFavorites) var showFavorites: Bool = SettingsKey.Default.homeShowFavorites
    @AppStorage(SettingsKey.homeShowPlaylists) var showPlaylists: Bool = SettingsKey.Default.homeShowPlaylists
    @AppStorage(SettingsKey.homeShowUpcoming) var showUpcoming: Bool = SettingsKey.Default.homeShowUpcoming
    @AppStorage(SettingsKey.homeShowCollections) var showCollections: Bool = SettingsKey.Default.homeShowCollections
    @AppStorage(SettingsKey.homeShowBecauseYouWatched) var showBecauseYouWatched: Bool = SettingsKey.Default.homeShowBecauseYouWatched
    @AppStorage(SettingsKey.homeShowGenreRows) var showGenreRows: Bool = SettingsKey.Default.homeShowGenreRows
    @AppStorage(SettingsKey.homeShowWatchingNow) var showWatchingNow: Bool = SettingsKey.Default.homeShowWatchingNow
    @AppStorage(SettingsKey.detailShowQualityBadges) var showQualityBadges: Bool = SettingsKey.Default.detailShowQualityBadges
    @AppStorage(SettingsKey.detailShowTrailerButton) var showTrailerButton: Bool = SettingsKey.Default.detailShowTrailerButton
    @AppStorage(SettingsKey.libraryBrowseLayout) var libraryBrowseLayout: String = SettingsKey.Default.libraryBrowseLayout
    @AppStorage(SettingsKey.dimUnfocusedPosters) var dimUnfocusedPosters: Bool = SettingsKey.Default.dimUnfocusedPosters
    @AppStorage(SettingsKey.sleepTimerDefaultMinutes) var sleepTimerMinutes: Int = SettingsKey.Default.sleepTimerDefaultMinutes
    @AppStorage(SettingsKey.debugFastSleepTimer) var debugFastSleepTimer: Bool = SettingsKey.Default.debugFastSleepTimer
    @AppStorage(SettingsKey.debugSimulateTabletop) var debugSimulateTabletop: Bool = SettingsKey.Default.debugSimulateTabletop
    /// READ through `@AppStorage`, written through `seasonal.setForcedSeason`: the
    /// Debug rows live in a pushed destination, which re-renders on an
    /// `@AppStorage` change but not on the controller's `@Observable` one
    /// (root RULE on `navigationDestination`) — the switch stayed « on ».
    @AppStorage(SettingsKey.debugForcedSeason) var debugForcedSeason: String = SettingsKey.Default.debugForcedSeason
    @AppStorage(SettingsKey.rainbowUnlocked) var rainbowUnlocked: Bool = SettingsKey.Default.rainbowUnlocked
    @State var fontScale: Double = UserDefaults.standard.object(forKey: SettingsKey.uiScale) as? Double ?? SettingsKey.Default.uiScale
    @State var showFontSizePicker = false
    let fontScaleOptions: [Double] = [0.80, 0.85, 0.90, 0.95, 1.00, 1.05, 1.10, 1.15, 1.20, 1.25, 1.30]

    // tvOS-only stored properties
    #if os(tvOS)
    @FocusState var focusedItem: SettingsFocus?
    /// The « Votre niveau » chip stays out of focus until a category pill has
    /// had it — see `tvBrandPanel`. Reset each time the landing comes back.
    @State var tierChipFocusable = false
    /// How far the landing has scrolled (tvOS) — the brand panel moves back
    /// down by as much, so the logo stays put while the menu scrolls.
    @State var tvLandingScrollY: CGFloat = 0
    /// The landing's visible height, below the tab bar (tvOS): the brand
    /// panel's height, so the logo is centred on the screen.
    @State var tvLandingVisibleHeight: CGFloat = 0
    @State var serverUsers: [UserDto] = []
    /// Idempotency guard for `loadServerUsers`. tvOS `.task` re-fires every
    /// time SwiftUI re-enters the view hierarchy (which happens whenever
    /// `MenuConfigStore` mutates — refresh libraries, change tab source,
    /// reorder), and we don't want to spam `getUsers`/`getPublicUsers`
    /// requests (and any toast on failure) on every menu interaction.
    @State var serverUsersLoadAttempted = false
    @State var showSleepTimerPicker = false
    @State var showLibraryLayoutPicker = false
    /// `UIApplication.alternateIconName` is not observable: a copy for
    /// `tvAppIconPicker`, refreshed on appear and after each switch (lot D).
    @State var appIconName: String?
    #endif

    // MARK: Shared Computed Properties

    var username: String {
        appState.keychain.getUserSession()?.username ?? "User"
    }

    /// The user's own label for the active server wins over the name the
    /// server reports — a rename in « Mes serveurs » must show here too.
    var serverName: String {
        appState.activeServerDisplayName
    }

    var serverAddress: String {
        appState.activeServerAddress ?? loc.localized("settings.server.unknownAddress")
    }

    var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.6.0"
    }

    var deviceName: String {
        UIDevice.current.name
    }

    var networkName: String {
        // Fallback display — actual SSID requires entitlements
        serverAddress
    }

    // MARK: - Shared Toggle Row Lists
    //
    // Single source of truth for every boolean settings row. Both platform
    // renderers (iOS glass-panel + divider stack, tvOS focused accent row)
    // consume these arrays via `iOSToggleRowsJoined` / inline `ForEach`.
    // Adding or renaming a toggle is now a single-file change.

    /// Playback toggles (4K rendering, auto-play next, auto-skip, remote
    /// control). The sleep timer picker is a non-boolean row appended per
    /// platform.
    var playbackToggleRows: [SettingsToggleRow] {
        [
            .init(id: "4k", icon: "4k.tv", label: loc.localized("settings.4kRendering"), value: $render4K),
            .init(id: "autoPlayNext", icon: "play.square.stack", label: loc.localized("settings.autoPlayNextEpisode"), value: $autoPlayNextEpisode),
            // All opt-in: the skip button stays the default, these make it
            // press itself (once per segment — see `AutoSkipPolicy`).
            .init(id: "autoSkipIntro", icon: "forward.frame", label: loc.localized("settings.autoSkipIntro"), value: $autoSkipIntro),
            .init(id: "autoSkipCredits", icon: "forward.end.alt", label: loc.localized("settings.autoSkipCredits"), value: $autoSkipCredits),
            .init(id: "autoSkipRecap", icon: "arrow.uturn.forward", label: loc.localized("settings.autoSkipRecap"), value: $autoSkipRecap),
            // Both platforms: an iPhone is a legitimate (if rarer) target too,
            // and the opt-out has to exist wherever the capability is published.
            .init(id: "remoteControl", icon: "tv.badge.wifi", label: loc.localized("settings.playback.remoteControl"), value: $remoteControlEnabled)
        ]
    }

    var homePageToggleRows: [SettingsToggleRow] {
        var rows: [SettingsToggleRow] = [
            .init(id: "homeContinueWatching", icon: "play.circle", label: loc.localized("settings.homePage.continueWatching"), value: $showContinueWatching),
            .init(id: "homeNextUp", icon: "forward.end", label: loc.localized("settings.homePage.nextUp"), value: $showNextUp),
            .init(id: "homeRecentlyAdded", icon: "sparkles.rectangle.stack", label: loc.localized("settings.homePage.recentlyAdded"), value: $showRecentlyAdded),
            .init(id: "homeFavorites", icon: "heart", label: loc.localized("settings.homePage.favorites"), value: $showFavorites),
            .init(id: "homePlaylists", icon: "music.note.list", label: loc.localized("settings.homePage.playlists"), value: $showPlaylists),
            .init(id: "homeCollections", icon: "rectangle.stack", label: loc.localized("settings.homePage.collections"), value: $showCollections),
            .init(id: "homeUpcoming", icon: "calendar", label: loc.localized("settings.homePage.upcoming"), value: $showUpcoming),
            // Same order as on Home: just above the genre rows.
            .init(id: "homeBecauseYouWatched", icon: "wand.and.stars", label: loc.localized("settings.homePage.becauseYouWatched"), value: $showBecauseYouWatched),
            .init(id: "homeGenreRows", icon: "square.grid.2x2", label: loc.localized("settings.homePage.genreRows"), value: $showGenreRows)
        ]
        // "En direct" now governs TWO things: other users' active sessions
        // (admin-only — Jellyfin's /Sessions is meant to be elevated and even
        // leaks to non-admins on some servers, jellyfin#5210) and Watch
        // Together sessions (governed by the server's own per-user SyncPlay
        // policy). So the toggle is shown when EITHER half is reachable; the
        // admin half stays gated inside `HomeViewModel.loadActiveSessions`,
        // which is the only place that can actually leak.
        if appState.isAdministrator || LiveSessionsRow.canJoin(appState.currentUser?.policy?.syncPlayAccess) {
            rows.append(.init(id: "homeWatchingNow", icon: "person.2.wave.2", label: loc.localized("settings.homePage.watchingNow"), value: $showWatchingNow))
        }
        return rows
    }

    var detailPageToggleRows: [SettingsToggleRow] {
        var rows: [SettingsToggleRow] = [
            .init(id: "detailQualityBadges", icon: "info.square", label: loc.localized("settings.detailPage.qualityBadges"), value: $showQualityBadges)
        ]
        // Both platforms. iOS opens a `remoteTrailers` link in Safari; tvOS,
        // which has no browser, plays a trailer the SERVER holds through the
        // normal player. Different mechanisms, one setting — what the user is
        // choosing is whether trailers are offered at all.
        rows.append(.init(id: "detailTrailerButton", icon: "movieclapper", label: loc.localized("settings.detailPage.trailerButton"), value: $showTrailerButton))
        return rows
    }

    /// iOS marks debug icons orange to signal developer territory. tvOS
    /// currently ignores `tint` and uses `themeManager.accent` — preserving
    /// the existing platform difference.
    /// iOS only: table mode does not exist on tvOS.
    private var debugTabletopRows: [SettingsToggleRow] {
        #if os(iOS)
        // An iPhone's simulation: on an iPad it stretched the deck (M4-18).
        guard UIDevice.current.userInterfaceIdiom == .phone else { return [] }
        return [.init(id: "debugSimulateTabletop", icon: "laptopcomputer", label: loc.localized("settings.debug.simulateTabletop"),
               value: $debugSimulateTabletop, tint: .orange)]
        #else
        []
        #endif
    }

    var debugToggleRows: [SettingsToggleRow] {
        [
            .init(id: "debugFastSleep", icon: "moon.zzz.fill", label: loc.localized("settings.debug.fastSleepTimer"), value: $debugFastSleepTimer, tint: .orange)
        ] + debugTabletopRows + SeasonalThemeCatalogue.all.map { theme in
            .init(
                id: "debugSeason.\(theme.id)",
                icon: "calendar.badge.exclamationmark",
                label: loc.localized("settings.debug.forceSeason", loc.localized(theme.nameKey)),
                // A binding PROJECTED from the `@AppStorage` (like every other
                // Debug switch): the only kind a pushed destination re-renders
                // on. The controller follows through `onChange` in `body`.
                value: $debugForcedSeason[isForcedSeason: theme.id],
                tint: .orange
            )
        }
    }

    // MARK: Body

    /// Clears the API client cache and broadcasts `cinemaxShouldRefreshCatalogue` so Home
    /// and Library reload from the server on their next render. Shown as a toast for feedback.
    func refreshCatalogue() {
        appState.apiClient.clearCache()
        NotificationCenter.default.post(name: .cinemaxShouldRefreshCatalogue, object: nil)
        toasts.success(loc.localized("toast.catalogueRefreshed"))
    }

    /// Probes Quick Connect availability once so the account screen only shows
    /// the authorize row on servers that support it. Silent on failure (the row
    /// just stays hidden). Guarded against the tvOS `.task` re-fire storm like
    /// `loadServerUsers`.
    func probeQuickConnect() async {
        guard !quickConnectProbeAttempted else { return }
        quickConnectProbeAttempted = true
        quickConnectEnabled = (try? await appState.apiClient.isQuickConnectEnabled()) ?? false
    }

    var body: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()

            #if os(tvOS)
            tvOSLayout
            #else
            iOSLayout
            #endif
        }
        #if os(iOS)
        // The bar stays — empty and untitled (the header below is the title)
        // — so the account avatar `MainTabView` puts on every tab root sits
        // here as THE SAME toolbar item, same size and place to the pixel. A
        // hand-placed copy over a hidden bar was always a few points off
        // (recette 2026-10-13, C-03).
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // The Debug « Forcer … » switches write `debug.forcedSeason` through
        // `@AppStorage`; the controller, which re-evaluates the season, follows.
        .onChange(of: debugForcedSeason) { _, id in
            // NEXT turn, not this update: flipping the season in the same
            // update as the switch rebuilt the app root first, and the pushed
            // Debug page kept its old rendering (switch still « on »).
            Task { @MainActor in seasonal.setForcedSeason(id) }
        }
        // tvOS `.sheet` renders a cramped modal (same reason the login Quick
        // Connect sheet uses `.fullScreenCover` there), so split the
        // presentation by platform. Licences and the user switcher used to sit
        // outside this split and rendered as that cramped modal on tvOS.
        #if os(iOS)
        .sheet(isPresented: $showLicenses) { licensesSheet }
        .sheet(isPresented: $showUserSwitch) { userSwitchSheet }
        .sheet(isPresented: $showPrivacySecurity) { privacySecuritySheet }
        .sheet(isPresented: $showQuickConnectAuthorize) { quickConnectAuthorizeSheet }
        .sheet(isPresented: $showWatchedHistory) { watchedHistorySheet }
        .sheet(isPresented: $showFavoritesScreen) { favoritesSheet }
        .sheet(isPresented: $showServers) { serversSheet }
        .sheet(isPresented: $showOnboarding) { onboardingSheet }
        .whatsNewPresentation(isPresented: $showWhatsNew) { whatsNewSheet }
        .sheet(isPresented: $showProfile) { profileSheet }
        #else
        .fullScreenCover(isPresented: $showLicenses) { licensesSheet }
        .fullScreenCover(isPresented: $showUserSwitch) { userSwitchSheet }
        .fullScreenCover(isPresented: $showPrivacySecurity) { privacySecuritySheet }
        .fullScreenCover(isPresented: $showQuickConnectAuthorize) { quickConnectAuthorizeSheet }
        .fullScreenCover(isPresented: $showWatchedHistory) { watchedHistorySheet }
        .fullScreenCover(isPresented: $showFavoritesScreen) { favoritesSheet }
        .fullScreenCover(isPresented: $showServers) { serversSheet }
        .fullScreenCover(isPresented: $showOnboarding) { onboardingSheet }
        .whatsNewPresentation(isPresented: $showWhatsNew) { whatsNewSheet }
        .fullScreenCover(isPresented: $showProfile) { profileSheet }
        .fullScreenCover(isPresented: $showLiveTvFavourites) { liveTvFavouritesSheet }
        #endif
        .onChange(of: showWhatsNew) { _, up in whatsNewReplayMirror(up) }
        // « Configurer »'s request belongs to « TV en direct » alone.
        .onChange(of: settingsNav.selectedCategory) { _, category in settingsNav.categoryDidChange(to: category) }
        .onChange(of: settingsNav.showsWhatsNewReplay) { _, up in
            // The way back is a CLOSE only: `endWhatsNewReplay()` from an
            // account change or a sign-in / sign-out still closes the
            // replay. Never an open — an outgoing instance must not present.
            if !up, showWhatsNew { showWhatsNew = false }
        }
    }

    /// The replay's open state, mirrored into `settingsNav` for the tvOS bar
    /// hold. Read back for a close only (the `onChange` above), never to
    /// present.
    private func whatsNewReplayMirror(_ up: Bool) {
        if up { settingsNav.showsWhatsNewReplay = true } else { settingsNav.endWhatsNewReplay() }
    }

    #if os(tvOS)
    /// TV en direct → « Chaînes favorites »: a modal does not inherit the
    /// root's environment here — the same re-injection as
    /// `watchedHistorySheet`, the coordinator included, plus the
    /// store the list reads and the presenter its rows' menus read.
    private var liveTvFavouritesSheet: some View {
        LiveTvFavouritesCover()
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            .environment(liveTv)
            .environment(cardActions)
            .environment(playerCoordinator)
    }
    #endif

    private var licensesSheet: some View {
        LicensesView()
    }

    /// « Changer de compte »: the profile list, for every tier (spec
    /// 2026-10-20) — in free, opening another profile asks for its password
    /// or Quick Connect (`AppState.switchAccount`).
    @ViewBuilder
    private var userSwitchSheet: some View {
        #if os(iOS)
        AccountSwitcherView()
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            .environment(accountLocks)
            .environment(parentalLock)
            .environment(entitlements)
            .environment(earlyAdopter)
            .environment(proStore)
        #else
        WhoIsWatchingScreen(mode: .cover) { showUserSwitch = false }
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            .environment(accountLocks)
            .environment(parentalLock)
            .environment(entitlements)
            .environment(earlyAdopter)
            .environment(proStore)
        #endif
    }

    /// Signs out of the active server and reports what happened. The auto-hop
    /// to another registered server is invisible otherwise — the plan mandates
    /// it always be accompanied by the toast.
    func performLogout() async {
        let outcome = await appState.logout(reason: .userInitiated)
        switch outcome {
        case .switchedTo(let entry):
            toasts.success(loc.localized("servers.switchedTo", entry.displayName))
        case .switchedAccount(let name):
            toasts.success(loc.localized("accounts.switchedTo", name))
        case .signedOut:
            break
        }
    }

    private var onboardingSheet: some View {
        OnboardingScreen(isReplay: true) { showOnboarding = false }
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
    }

    /// Like `onboardingSheet`, the environment is re-injected by hand: a
    /// presentation is its own context and does not carry the injected
    /// `@Observable` objects down with it.
    private var whatsNewSheet: some View {
        WhatsNewScreen(pages: WhatsNewCatalogue.resolvingOffers(
            WhatsNewCatalogue.allPages(), appLanguage: loc.languageCode, preferredLanguages: AppLanguage.deviceLanguages()
        )) { showWhatsNew = false }
            // Torn down without its binding written back (a UIKit dismiss,
            // the Réglages tab unmounted): the flag must not outlive it.
            .onDisappear { settingsNav.endWhatsNewReplay() }
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            .environment(seasonal)
            .environment(menuConfig)
    }

    private var serversSheet: some View {
        ServersScreen()
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
    }

    private var watchedHistorySheet: some View {
        WatchedHistoryScreen()
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            // Its cards carry `mediaCardContextMenu`, whose "add to a playlist"
            // entry reads this presenter. A modal doesn't inherit the root's
            // environment here — same reason `toasts` is re-injected above.
            .environment(playlists)
            // Same reason, for the menu's play / "play on…" entries.
            .environment(cardActions)
            #if os(tvOS)
            .environment(playerCoordinator)
            #endif
    }

    /// Same re-injection as `watchedHistorySheet`: the favourites grid's cards
    /// carry the same context menu.
    private var favoritesSheet: some View {
        FavoritesSheet()
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            .environment(playlists)
            .environment(cardActions)
            #if os(tvOS)
            .environment(playerCoordinator)
            #endif
    }

    /// The signed-in user's own account. Not admin: it changes THEIR password
    /// through `AuthAPI`, never the admin reset path.
    private var profileSheet: some View {
        #if os(iOS)
        NavigationStack {
            ProfileScreen()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(loc.localized("action.done")) { showProfile = false }
                    }
                }
        }
        .environment(appState)
        .environment(themeManager)
        .environment(loc)
        .environment(toasts)
        #else
        // tvOS draws no toolbar on a cover, so it carries its own Done button —
        // which is also the focusable every state of the screen needs, per the
        // pushed-inside-a-cover rule.
        // The design-system cover chrome (`WatchedHistoryScreen.tvHeader`):
        // the title rides in the header, not in the scroll (audit §5, lot 9).
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text(loc.localized("profile.title"))
                    .font(CinemaFont.headline(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer(minLength: CinemaSpacing.spacing6)
                CinemaButton(title: loc.localized("action.done"), style: .accent) {
                    showProfile = false
                }
                .frame(width: CinemaTVLayout.ctaWidth)
            }
            .padding(.horizontal, CinemaTVLayout.pagePadding)
            .padding(.top, CinemaSpacing.spacing8)
            .padding(.bottom, CinemaSpacing.spacing5)
            .focusSection()

            ProfileScreen()
        }
        .background(CinemaColor.surface.ignoresSafeArea())
        .environment(appState)
        .environment(themeManager)
        .environment(loc)
        .environment(toasts)
        .tvCoverColorScheme()
        .onExitCommand { showProfile = false }
        #endif
    }

    private var privacySecuritySheet: some View {
        PrivacySecurityScreen()
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            // Required, not optional: `ParentalLockGate` reads this
            // non-optionally on purpose, so a forgotten injection traps here
            // instead of silently unprotecting the screen. See the RULE there.
            .environment(parentalLock)
    }

    private var quickConnectAuthorizeSheet: some View {
        QuickConnectAuthorizeSheet()
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
    }
}

private extension String {
    /// `debug.forcedSeason` seen as one season's switch: on ⇔ it names that
    /// season. A writable subscript, so `$debugForcedSeason[isForcedSeason:]`
    /// stays a binding projected from the `@AppStorage`.
    subscript(isForcedSeason id: String) -> Bool {
        get { self == id }
        set { self = newValue ? id : "" }
    }
}
