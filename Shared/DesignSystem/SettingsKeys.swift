import Foundation

/// Single source of truth for every `@AppStorage` key and its default value.
/// Previously these were duplicated as string literals across `SettingsScreen`,
/// `HomeScreen`, `MediaDetailScreen`, `VideoPlayerView`, `VideoPlayerCoordinator`,
/// `ThemeManager`, `LocalizationManager`, and `AppNavigation` — a typo or default
/// drift in one site could silently break another.
///
/// Usage at call sites:
///     @AppStorage(SettingsKey.motionEffects) var motionEffects: Bool = SettingsKey.Default.motionEffects
enum SettingsKey {
    // Appearance / theme
    static let darkMode = "darkMode"
    static let accentColor = "accentColor"
    static let uiScale = "uiScale"
    static let appLanguage = "appLanguage"
    /// What the system asked for at the last launch — `AppLanguage.languageToAdopt`.
    static let appLanguageSystemSeen = "appLanguage.systemSeen"
    /// Seasonal themes (`SeasonalThemeController`): `SeasonalSetting` raw value.
    static let seasonalTheme = "appearance.seasonalTheme"
    static let seasonalAmbiance = "appearance.seasonalAmbiance"
    static let seasonalRow = "appearance.seasonalRow"

    // Interface
    static let motionEffects = "motionEffects"
    static let render4K = "render4K"
    static let autoPlayNextEpisode = "autoPlayNextEpisode"
    /// The lock of the player's deck in table posture (iPhone Duo): `true` = the
    /// deck never hides by itself. Remembered from one video to the next.
    static let playerTabletopHUDLocked = "player.tabletopHUDLocked"
    /// Opt-in: the player skips a detected intro / outro / recap on its own,
    /// once per segment (`AutoSkipPolicy`). Off by default so the skip button
    /// stays the behaviour an untouched install gets.
    static let autoSkipIntro = "playback.autoSkipIntro"
    static let autoSkipCredits = "playback.autoSkipCredits"
    static let autoSkipRecap = "playback.autoSkipRecap"
    static let sleepTimerDefaultMinutes = "sleepTimerDefaultMinutes"
    /// Whether this device advertises itself as a remote-control target, so
    /// another Jellyfin session can start playback here ("Lire sur…" from an
    /// iPhone onto this Apple TV). Drives `RemoteControlListener`: on ⇒ publish
    /// `supportsMediaControl` + hold the inbound session socket open; off ⇒
    /// re-publish with the flag cleared, which removes the device from every
    /// picker, and close the socket.
    static let remoteControlEnabled = "playback.remoteControl"

    // Home page sections
    static let homeShowContinueWatching = "home.showContinueWatching"
    static let homeShowNextUp = "home.showNextUp"
    static let homeShowRecentlyAdded = "home.showRecentlyAdded"
    static let homeShowFavorites = "home.showFavorites"
    static let homeShowPlaylists = "home.showPlaylists"
    static let homeShowUpcoming = "home.showUpcoming"
    /// `UpcomingScope`: whose next episode « Prochainement » announces.
    static let homeUpcomingScope = "home.upcomingScope"
    static let homeShowCollections = "home.showCollections"
    /// « Parce que vous avez vu … » — `getSimilarItems` seeded by the most
    /// recently played movie (or the series of the most recently played
    /// episode). See `HomeViewModel.loadBecauseYouWatched`.
    static let homeShowBecauseYouWatched = "home.showBecauseYouWatched"
    static let homeShowGenreRows = "home.showGenreRows"
    static let homeShowWatchingNow = "home.showWatchingNow"
    /// JSON `[String]` — the genres the user picked to surface as Home rows.
    /// An **empty string** (the default) means "never configured" → Home shows
    /// a deterministic default set; once the user touches the picker the value
    /// becomes a JSON array (possibly `[]`, meaning an explicit empty choice).
    /// Stored as a string so `@AppStorage` drives live re-renders even inside a
    /// `navigationDestination` rendered from an extension method (where
    /// `@Observable` changes don't re-render — see CLAUDE.md). Read/write
    /// through `HomeGenrePreferences`.
    static let homeSelectedGenres = "home.selectedGenres"

    // Detail page
    static let detailShowQualityBadges = "detail.showQualityBadges"
    /// iOS only — shows the "Bande-annonce" button on `MediaDetailScreen` when
    /// the item carries `remoteTrailers`. tvOS has no browser to open the URL,
    /// so the button (and its settings row) don't exist there.
    static let detailShowTrailerButton = "detail.showTrailerButton"
    /// « Masquer les spoilers »: the photo and the synopsis of an episode not
    /// watched yet (`EpisodeSpoilers`).
    static let detailHideSpoilers = "detail.hideSpoilers"

    // Search
    /// When `true` (default), successful search queries are persisted to
    /// `searchRecentQueries` and surfaced as tappable chips on the empty
    /// search screen. Toggle lives in Privacy & Security (it's a privacy
    /// concern, not an interface one).
    static let searchSaveHistory = "search.saveHistory"
    /// JSON `[String]` — most-recent-first list of past queries. Not a user
    /// setting; written only through `SearchHistoryStore`.
    ///
    /// Since history became per-server this bare key is the LEGACY global
    /// list: read once by the migration, and still the read/write destination
    /// while no server is active (same degrade as the `menu.*` keys). Each
    /// server's own list lives under `searchRecentQueries(serverId:)`.
    static let searchRecentQueries = "search.recentQueries"
    /// `search.recentQueries.<serverId>` — one server's history. The prefix is
    /// the legacy key plus a dot, which is what `SearchHistoryStore.clearAll`
    /// sweeps.
    static func searchRecentQueries(serverId: String) -> String {
        "\(searchRecentQueries).\(serverId)"
    }
    /// The server id that inherited the legacy global history. Its presence is
    /// what makes the migration one-shot — see `SearchHistoryStore`.
    /// Deliberately OUTSIDE the `search.recentQueries.` prefix, so a history
    /// wipe can never mistake it for a server's list.
    static let searchRecentQueriesMigratedTo = "search.recentQueriesMigratedTo"
    /// Marker of the one-shot copy of server `serverId`'s list into the first
    /// of its accounts to open Search (multi-account) — its value is that
    /// account's key.
    static func searchRecentQueriesAccountMigration(serverId: String) -> String {
        "search.recentQueriesAccountMigratedTo.\(serverId)"
    }

    /// Prefix of `seerr.searchPromptDismissed.<accountKey>` — `true` once that
    /// account answered « Plus tard » to the search screen's invitation to
    /// sign in to Seerr: hidden from search for it on this device (Réglages →
    /// Demandes still offers the sign-in). Built by
    /// `seerrSearchPromptDismissed(accountKey:)`.
    static let seerrSearchPromptDismissedPrefix = "seerr.searchPromptDismissed."
    static func seerrSearchPromptDismissed(accountKey: String) -> String {
        seerrSearchPromptDismissedPrefix + accountKey
    }
    /// Prefix of `seerr.arrivals.seen.<accountKey>` — a plain `[Int]`, the
    /// ids of that account's requests already found AVAILABLE on this device
    /// (the arrival message announces only the others). Absent = never
    /// checked here: the first check seeds it without a toast. Read and
    /// written by `SeerrArrivalWatcher` only.
    static let seerrArrivalsSeenPrefix = "seerr.arrivals.seen."
    /// `[Int]` — the TMDb ids of the series whose missing EPISODES the user
    /// hid on this device (« Masquer pour cette série »: a numbering the
    /// automatic check cannot see through). Read and written by
    /// `MediaDetailViewModel` only.
    static let seerrHiddenMissingEpisodes = "seerr.missingEpisodes.hidden"
    static func seerrArrivalsSeen(accountKey: String) -> String {
        seerrArrivalsSeenPrefix + accountKey
    }

    // Library landing (iOS + tvOS)
    /// `"browse"` (default) shows the cinematic hero + genre rows ("By genre");
    /// `"grid"` shows a flat poster grid using the default sort ("Show all").
    /// Honored on both platforms — the iOS toggle lives in Appearance, the
    /// tvOS one in Appearance too. Raw key keeps its legacy `tv` name to
    /// preserve any existing on-device preference; the value is platform-neutral.
    static let libraryBrowseLayout = "library.tvBrowseLayout"

    /// tvOS only. When `true`, poster grids dim every non-focused card to
    /// spotlight the one holding focus (a stronger "repérage" cue than the
    /// scale + accent ring alone). Default `false` — the focus scale/halo
    /// already disambiguates; dimming is an opt-in for users who want the
    /// cinema-spotlight effect. Read in `PosterCardContent` (file-private in
    /// `LibraryPosterCard.swift`); the toggle lives in Settings → Appearance
    /// (tvOS).
    static let dimUnfocusedPosters = "tvos.dimUnfocusedPosters"

    // Privacy & Security
    /// Maximum content age (years) for items shown across the app.
    /// `0` = unrestricted; 10/12/14/16/18 select a ceiling and any item rated
    /// above it is hidden. Routes through `apiClient.applyContentRatingLimit`.
    static let privacyMaxContentAge = "privacy.maxContentAge"
    /// JSON `[accountKey: AccountSettingsSnapshot]` — the age cap, accent and
    /// light/dark of every account remembered on this device (multi-account).
    /// Written only through `AccountSettingsStore`.
    static let accountSettings = "account.settings"
    /// `[accountKey]` — the accounts whose SERVER age cap was last read as set
    /// (`LiveTvCapMemory`, R4 fail-closed for the « TV » tab). Cap only.
    static let liveTvServerCapped = "liveTv.serverCapped"
    /// tvOS « Qui regarde ? » at launch (multi-account), default on.
    static let accountsAskOnLaunch = "accounts.askOnLaunch"

    // Debug
    static let debugFastSleepTimer = "debug.fastSleepTimer"
    /// Debug (iOS): the iPhone Duo table layout on any iPhone held in portrait.
    static let debugSimulateTabletop = "debug.simulateTabletop"
    /// Debug: id of a catalogue season to force regardless of the date ("" = none).
    static let debugForcedSeason = "debug.forcedSeason"
    /// Debug: resolve the entitlement as Pro without any purchase. Read and
    /// written ONLY by `EntitlementStore` (`setDebugOverride`), and only in a
    /// DEBUG build — a Release build never reads it (`EntitlementPolicy`).
    static let debugSimulatePro = "debug.simulatePro"
    /// DEBUG « Palier simulé » — `ProTierOverride` raw value (automatic / free / pro / founder).
    static let debugProTier = "debug.proTier"
    /// Debug: force the early-adopter status (`EarlyAdopterDebugOverride`
    /// raw value; absent = automatic). Read and written ONLY by
    /// `EarlyAdopterService`, and only in a DEBUG build.
    static let debugEarlyAdopterOverride = "debug.earlyAdopterOverride"

    // Entitlements (`Shared/Entitlements/`)
    /// JSON `CloudEntitlementRecord` of a purchase made on THIS device — the
    /// local half of the entitlement; its iCloud mirror lives in the shared
    /// key-value store, not here. Read and written only by `EntitlementStore`.
    static let entitlementLocalRecord = "entitlement.localRecord"

    // Main menu customization — one `MenuProfile` per registered server,
    // keyed by `ServerEntry.id`. See `MenuConfigStore.activate(serverId:…)`.
    static let menuProfiles = "menu.profiles"                  // JSON [serverId: MenuProfile]

    // Legacy single-profile keys — MIGRATION ONLY. Read once by
    // `MenuConfigStore` to seed the first server's profile (see
    // `legacyProfileSeed`), never written again. Not deleted: the migration is
    // non-destructive, mirroring `KeychainService.migrateToMultiServerIfNeeded`.
    static let menuMode = "menu.mode"                          // "default" | "custom"
    static let menuCustomKind = "menu.customKind"              // "contentType" | "library"
    static let menuContentTypeEntries = "menu.contentTypeEntries" // JSON [MenuEntry]
    static let menuLibraryEntries = "menu.libraryEntries"   // JSON [MenuEntry]
    static let menuCachedViews = "menu.cachedViews"               // JSON [LibraryView]

    // Easter eggs
    static let rainbowUnlocked = "easterEgg.rainbowUnlocked"

    // First-run onboarding
    /// `true` once the first-run onboarding has been finished or skipped — or
    /// once a launch found a server already known (an upgrade from a version
    /// without onboarding). Read through `OnboardingPolicy` only.
    static let onboardingSeen = "onboarding.seen"

    /// The app version whose « Quoi de neuf » pages have already been shown.
    /// **Absent is NOT "first run"** — it is also every install upgrading from
    /// a build that predates the reel, which is exactly who it exists for; the
    /// two are told apart by `OnboardingPolicy.shouldShow`, never by this being
    /// missing. Read and written only through `WhatsNewPolicy`.
    static let whatsNewLastSeenVersion = "whatsNew.lastSeenVersion"
    /// Account key (server + user) → the installed version stamped when that
    /// account saw its « Quoi de neuf » MENU offers (owner, 02/12: once per
    /// profile). Read and written only through `WhatsNewAccountOffers`.
    static let whatsNewOffersSeenByAccount = "whatsNew.offersSeenByAccount"
    /// The install's first-run version, written once: its accounts owe no
    /// menu offer from before it. Only through `WhatsNewAccountOffers`.
    static let whatsNewOffersBaseline = "whatsNew.offersBaseline"
    /// The account keys whose « TV » offer was held back against an unknown
    /// Live TV status, still owed (fix round 1, I1). Only through
    /// `WhatsNewAccountOffers`.
    static let whatsNewLiveTvOfferOwed = "whatsNew.liveTvOfferOwed"

    // App update check — all four written only through `AppUpdateChecker`.
    /// When the App Store was last asked (seconds since 1970, `0` = never).
    /// Throttles the REQUEST only: the decision is re-derived from the stored
    /// release on every launch, so a standing offer survives the throttle.
    static let updateLastCheckedAt = "update.lastCheckedAt"
    /// The newest version string the Store reported, verbatim (`"2.1"` stays
    /// `"2.1"` — `ServerVersion.description` would print `2.1.0.0` at the user).
    static let updateLatestVersion = "update.latestVersion"
    /// That release's Store page.
    static let updateLatestStoreURL = "update.latestStoreURL"
    /// The version the user answered « Plus tard » to. Suppresses that version
    /// alone — a later release asks again, because declining one update is not
    /// an instruction to stop mentioning every future one.
    static let updateDeclinedVersion = "update.declinedVersion"

    // App Store review prompt — written only through ReviewPromptTracker.
    /// Engaged playback sessions (≥ `ReviewPromptPolicy.minimumWatchedSeconds`)
    /// since the last request. Reset when a request goes out.
    static let reviewQualifyingPlaybacks = "review.qualifyingPlaybacks"
    /// The app version the last request was made on (`""` = never).
    static let reviewLastPromptedVersion = "review.lastPromptedVersion"
    /// When the last request was made (seconds since 1970, `0` = never).
    static let reviewLastPromptedAt = "review.lastPromptedAt"

    enum Default {
        static let darkMode = true
        static let accentColor = "green"
        static let uiScale = 1.0
        /// Not a constant: the device's language. Only a fallback — the key is
        /// written once at launch (`AppLanguage.settleStoredLanguage`).
        static var appLanguage: String { AppLanguage.deviceDefault }
        /// Off until the user accepts it (« Quoi de neuf » « Activer », or Réglages).
        static let seasonalTheme = SeasonalSetting.off.rawValue
        static let seasonalAmbiance = true
        static let seasonalRow = true

        static let motionEffects = true
        static let render4K = true
        static let autoPlayNextEpisode = true
        static let autoSkipIntro = false
        static let autoSkipCredits = false
        static let autoSkipRecap = false
        static let sleepTimerDefaultMinutes = 0
        static let remoteControlEnabled = true

        static let homeShowContinueWatching = true
        static let homeShowNextUp = true
        static let homeShowRecentlyAdded = true
        static let homeShowFavorites = true
        static let homeShowPlaylists = true
        /// Both default OFF, unlike every other rail: a server with no upcoming
        /// schedule and no collections would otherwise show two headers over
        /// nothing on first launch, and Home is already seven rows deep.
        static let homeShowUpcoming = false
        static let homeUpcomingScope = UpcomingScope.all.rawValue
        static let homeShowCollections = false
        /// On by default: unlike « Prochainement » / « Collections », it hides
        /// itself whenever it has nothing to say (no played item yet, or no
        /// similar title left once the watched ones are filtered out).
        static let homeShowBecauseYouWatched = true
        static let homeShowGenreRows = true
        static let homeShowWatchingNow = true

        static let detailShowQualityBadges = true
        static let detailShowTrailerButton = true
        static let detailHideSpoilers = false

        static let searchSaveHistory = true

        static let libraryBrowseLayout = LibraryBrowseLayout.browse.rawValue
        static let dimUnfocusedPosters = false

        static let privacyMaxContentAge = 0
        static let accountsAskOnLaunch = true

        static let debugFastSleepTimer = false
        static let debugSimulateTabletop = false
        static let debugForcedSeason = ""

        static let rainbowUnlocked = false

        static let onboardingSeen = false
    }
}

/// Landing layout for `MediaLibraryScreen` (iOS + tvOS). Controls whether the
/// screen opens on the cinematic browse view (hero + genre rows + browse grid,
/// "By genre") or on the flat poster grid using the default sort ("Show all").
/// Filter state still toggles to the grid regardless — this only governs the
/// *unfiltered* landing.
enum LibraryBrowseLayout: String, CaseIterable, Identifiable {
    case browse
    case grid

    var id: String { rawValue }
}

/// Which Home rails the user has left switched on.
///
/// `HomeViewModel` is not a `View`, so it can't hold `@AppStorage` (and
/// wouldn't want the reactivity: it reads these once, at the top of a load).
/// It reads `UserDefaults` directly — the same arrangement as
/// `HomeGenrePreferences` — and that is exactly why this exists rather than a
/// bare `UserDefaults.standard.bool(forKey:)` at each site: an **absent** key
/// reads back as `false` there, while most of these default to `true`, so a
/// fresh install would come up with every rail it has never been told about
/// switched off. `isOn` falls back to the `SettingsKey.Default` value whenever
/// no value has been stored.
///
/// The rails whose keys are read here are the ones `HomeViewModel.load()` can
/// skip fetching. `home.showContinueWatching` and `home.showRecentlyAdded`
/// are deliberately NOT among them: those two fetches also feed `heroItem`
/// (`resumeItems.first ?? latestItems.first`), and the hero is never gated —
/// skipping them because the rails are off would blank the top of the screen.
enum HomeRailPreferences {
    /// Whether `key` is switched on, honouring the registered default for an
    /// absent value. `default` must be that key's `SettingsKey.Default`.
    static func isOn(_ key: String, default defaultValue: Bool, in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    /// One coherent read of every gated rail. `defaults` is injectable so a
    /// test suite can hold its own store: several suites load Home in
    /// parallel, and one of them switching rails off in `.standard` used to
    /// leak into the others (audit 2026-09-22, T2).
    struct Snapshot: Equatable, Sendable {
        var nextUp, favorites, playlists, upcoming, collections: Bool
        var becauseYouWatched, genreRows, watchingNow: Bool
    }

    static func snapshot(in defaults: UserDefaults = .standard) -> Snapshot {
        Snapshot(
            nextUp: isOn(SettingsKey.homeShowNextUp, default: SettingsKey.Default.homeShowNextUp, in: defaults),
            favorites: isOn(SettingsKey.homeShowFavorites, default: SettingsKey.Default.homeShowFavorites, in: defaults),
            playlists: isOn(SettingsKey.homeShowPlaylists, default: SettingsKey.Default.homeShowPlaylists, in: defaults),
            upcoming: isOn(SettingsKey.homeShowUpcoming, default: SettingsKey.Default.homeShowUpcoming, in: defaults),
            collections: isOn(SettingsKey.homeShowCollections, default: SettingsKey.Default.homeShowCollections, in: defaults),
            becauseYouWatched: isOn(SettingsKey.homeShowBecauseYouWatched, default: SettingsKey.Default.homeShowBecauseYouWatched, in: defaults),
            genreRows: isOn(SettingsKey.homeShowGenreRows, default: SettingsKey.Default.homeShowGenreRows, in: defaults),
            watchingNow: isOn(SettingsKey.homeShowWatchingNow, default: SettingsKey.Default.homeShowWatchingNow, in: defaults)
        )
    }

    static var showNextUp: Bool { isOn(SettingsKey.homeShowNextUp, default: SettingsKey.Default.homeShowNextUp) }
    static var showFavorites: Bool { isOn(SettingsKey.homeShowFavorites, default: SettingsKey.Default.homeShowFavorites) }
    static var showPlaylists: Bool { isOn(SettingsKey.homeShowPlaylists, default: SettingsKey.Default.homeShowPlaylists) }
    static var showUpcoming: Bool { isOn(SettingsKey.homeShowUpcoming, default: SettingsKey.Default.homeShowUpcoming) }
    static var showCollections: Bool { isOn(SettingsKey.homeShowCollections, default: SettingsKey.Default.homeShowCollections) }
    static var showBecauseYouWatched: Bool { isOn(SettingsKey.homeShowBecauseYouWatched, default: SettingsKey.Default.homeShowBecauseYouWatched) }
    static var showGenreRows: Bool { isOn(SettingsKey.homeShowGenreRows, default: SettingsKey.Default.homeShowGenreRows) }
    static var showWatchingNow: Bool { isOn(SettingsKey.homeShowWatchingNow, default: SettingsKey.Default.homeShowWatchingNow) }
}

/// Read/write helper for the user-configurable Home genre rows
/// (`SettingsKey.homeSelectedGenres`). Centralizes the JSON encoding and the
/// "empty string = never configured" sentinel so `HomeViewModel` (not a View,
/// reads `UserDefaults` directly) and the Settings genre pickers (Views, bind
/// through `@AppStorage`) agree on the exact same semantics.
enum HomeGenrePreferences {
    /// How many genre rows Home shows when the user hasn't picked any. A
    /// deterministic prefix of the server's (sorted) genre list — coherent,
    /// not random (see the de-randomization decision).
    static let defaultRowCount = 6

    /// `true` once the user has made an explicit choice in the picker. Distinct
    /// from "has selected genres" so an explicit empty choice (zero rows) is not
    /// mistaken for the unconfigured default.
    static func isConfigured(in defaults: UserDefaults = .standard) -> Bool {
        guard let raw = defaults.string(forKey: SettingsKey.homeSelectedGenres) else { return false }
        return !raw.isEmpty
    }

    /// The user's explicit genre picks (empty if unconfigured or explicitly empty).
    static func selectedGenres(in defaults: UserDefaults = .standard) -> [String] {
        decode(defaults.string(forKey: SettingsKey.homeSelectedGenres))
    }

    /// Persist an explicit selection. Always marks the preference configured —
    /// even for an empty array, which means "no genre rows".
    static func setSelectedGenres(_ genres: [String], in defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(genres),
              let json = String(data: data, encoding: .utf8) else { return }
        defaults.set(json, forKey: SettingsKey.homeSelectedGenres)
    }

    /// The genres to actually render as Home rows, given the full available
    /// list (already sorted by the caller). Unconfigured → default prefix;
    /// configured → the explicit picks intersected with what's available and
    /// re-ordered to the canonical (available) order. No cap on count.
    static func effectiveGenres(available: [String], in defaults: UserDefaults = .standard) -> [String] {
        guard isConfigured(in: defaults) else { return Array(available.prefix(defaultRowCount)) }
        let chosen = Set(selectedGenres(in: defaults))
        return available.filter { chosen.contains($0) }
    }

    /// Decodes the JSON `[String]` payload of `homeSelectedGenres`. Shared by
    /// the static accessors and the picker Views (which hold the raw string in
    /// `@AppStorage` for reactivity and decode it for display).
    static func decode(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return arr
    }
}

/// Settings a release removed, cleared once per launch (`AppNavigation.init`).
enum RetiredSettings {
    /// The « Lecteur natif » switch (`true` ⇒ the native AVPlayer engine),
    /// removed with that engine in 2026-12: VLC is the only player. An old
    /// install still carries the value; nothing reads it any more, so whatever
    /// it holds, playback opens in VLC. The raw key lives ONLY here, for this
    /// cleanup — never give it back a `SettingsKey`. It was never in the iCloud
    /// KVS mirror (it holds the Pro and early-adopter records only), so no other
    /// device, old build included, can bring it back.
    private static let nativePlayerKey = "forceNativeAVPlayer"
    /// The Debug « aller à la fin » switch (Xcode / TestFlight builds only),
    /// read by the native player alone and removed with it. Same rule: the raw
    /// key lives only here.
    private static let debugSkipToEndKey = "debug.showSkipToEnd"

    /// Removes what is left. Idempotent; reads before it writes, so a launch
    /// with nothing to clear does not touch the store.
    static func clear(in defaults: UserDefaults) {
        for key in [nativePlayerKey, debugSkipToEndKey] where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
    }
}
