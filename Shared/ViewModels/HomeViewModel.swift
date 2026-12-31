import Foundation
import Observation
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "Home")

/// Presentation state for a single genre row on Home. `.failed` surfaces a
/// retry chip instead of silently skipping the row, so transient server
/// errors don't just make content disappear.
enum GenreRowState: Equatable {
    case items([BaseItemDto])
    case failed
}

struct GenreRow: Identifiable, Equatable {
    let genre: String
    var state: GenreRowState
    var id: String { genre }
}

/// Whether coming back to the app calls for Home's playback rails and watched
/// marks to be asked again. Pure.
enum HomeReturnPolicy {
    /// The shortest absence that counts. A Jellyfin client reports its position
    /// every 10 s, so a shorter one cannot have moved a « Reprendre » bar, and
    /// a hop to another app and back costs no request.
    static let shortestAbsence: Duration = .seconds(10)

    /// `away`: how long the app was in the BACKGROUND — `nil` when it never
    /// went there (Control Center, a banner, the app switcher: `.inactive`).
    static func isAbsence(_ away: Duration?) -> Bool {
        guard let away else { return false }
        return away >= shortestAbsence
    }

    /// Asked now, or kept for when Home is seen again: never behind another
    /// tab, never under a player (its stop report refreshes Home by itself).
    static func refreshesNow(isVisible: Bool, playerIsUp: Bool) -> Bool {
        isVisible && !playerIsUp
    }

    /// A full reload is running in place of what was owed: whether it is owed
    /// again once it has landed. An incomplete one leaves rows as they were.
    static func stillOwed(owedBefore: Bool, reloadIsComplete: Bool) -> Bool {
        owedBefore && !reloadIsComplete
    }
}

/// What seeded the « Parce que vous avez vu … » rail — the movie, or the
/// SERIES of an episode. The header draws its poster and opens its fiche, so
/// it carries the kind and the primary-image tag along with the id and name.
struct BecauseYouWatchedSeed: Equatable {
    let id: String
    let title: String
    let kind: BaseItemKind
    let imageTag: String?
}

/// The « Parce que vous avez vu … » rail: the title that seeded it and what
/// the server finds similar to it, minus what the user has already watched or
/// is in the middle of. `nil` on the view model means "hide the rail".
struct BecauseYouWatchedRail: Equatable {
    let seed: BecauseYouWatchedSeed
    let items: [BaseItemDto]
}

/// The phase-1 rails of Home as they last landed, kept on disk so a COLD
/// launch paints the last known Home at once instead of a skeleton.
///
/// Nothing else survives a relaunch: `APICache` is memory-only and
/// `reconnect` clears it, so every cold start used to wait for the slowest
/// phase-1 rail before showing anything. Replayed against a 10.11 server with
/// the app's exact phase-1 queries (6-connection pool, median of 15), that
/// wait is ~140 ms on the LAN and ~220 ms at 60 ms RTT — before the new
/// connections' TCP + TLS handshakes, which a cold launch also pays. The
/// snapshot is shown only while that first load is in flight and is replaced
/// wholesale by it (`HomeViewModel.load`): it never outlives a successful
/// phase 1, and a load that fails everywhere drops it for the usual error.
///
/// One file per server + user + content-age cap (a lowered cap must never
/// show a title the new cap hides), in Caches — the system may purge it,
/// which only costs one skeleton. No token or URL is stored: items only.
/// Signing out of a server or removing it deletes that server's files.
struct HomeSnapshot: DiskSnapshot, Equatable {
    /// Bumped when the shape changes; an older file is ignored, not migrated.
    /// 2: an unrated episode of a series above the age cap no longer passes, and
    /// a file written before that still held it.
    static let currentVersion = 2

    var version = Self.currentVersion
    var resumeItems: [BaseItemDto] = []
    var latestItems: [BaseItemDto] = []
    var favoriteItems: [BaseItemDto] = []
    var nextUpItems: [BaseItemDto] = []
    var playlists: [BaseItemDto] = []
    var upcomingItems: [BaseItemDto] = []
    var collections: [BaseItemDto] = []
}

/// A page's last known content, as one file of `HomeSnapshotStore`.
protocol DiskSnapshot: Codable, Sendable {
    /// Bumped when the shape changes; an older file is ignored, not migrated.
    static var currentVersion: Int { get }
    var version: Int { get }
}

/// `page`: `nil` for Home, the library for `LibrarySnapshot`, a fixed name for
/// `UpcomingAnswers`.
struct HomeSnapshotStore: Sendable {
    /// `nil` disables the store (no directory resolvable).
    let directory: URL?

    /// Every write and every clear runs here, in order: a clear (sign-out,
    /// server removal) waits for the saves already queued, so a save can never
    /// re-create a file the clear has just deleted.
    private static let queue = DispatchQueue(label: "com.cinemax.home-snapshot", qos: .utility)

    static let standard = Self(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("HomeSnapshots", isDirectory: true)
    )

    /// File-name safe: server ids are UUIDs and user ids hex, but nothing
    /// outside `[A-Za-z0-9-]` is ever let into a path component.
    private static func sanitize(_ value: String) -> String {
        String(value.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" })
    }

    func fileURL(serverId: String, userId: String, maxContentAge: Int, page: String? = nil) -> URL? {
        directory?.appendingPathComponent(
            "\(Self.sanitize(serverId))_\(Self.sanitize(userId))_\(maxContentAge)"
                + (page.map { "_\(Self.sanitize($0))" } ?? "") + ".json"
        )
    }

    func load<Snapshot: DiskSnapshot>(
        _ type: Snapshot.Type = HomeSnapshot.self, serverId: String, userId: String, maxContentAge: Int, page: String? = nil
    ) -> Snapshot? {
        guard let url = fileURL(serverId: serverId, userId: userId, maxContentAge: maxContentAge, page: page),
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.version == Snapshot.currentVersion
        else { return nil }
        return snapshot
    }

    /// Queues the write off the caller's thread — see `queue`.
    func enqueueSave(_ snapshot: some DiskSnapshot, serverId: String, userId: String, maxContentAge: Int, page: String? = nil) {
        let store = self
        Self.queue.async {
            store.write(snapshot, serverId: serverId, userId: userId, maxContentAge: maxContentAge, page: page)
        }
    }

    /// Synchronous: returns once the file is written.
    func save(_ snapshot: some DiskSnapshot, serverId: String, userId: String, maxContentAge: Int, page: String? = nil) {
        let store = self
        Self.queue.sync {
            store.write(snapshot, serverId: serverId, userId: userId, maxContentAge: maxContentAge, page: page)
        }
    }

    private func write(_ snapshot: some DiskSnapshot, serverId: String, userId: String, maxContentAge: Int, page: String?) {
        guard let directory,
              let url = fileURL(serverId: serverId, userId: userId, maxContentAge: maxContentAge, page: page),
              let data = try? JSONEncoder().encode(snapshot)
        else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// One file. Synchronous, and ordered after every save already queued.
    func clear(serverId: String, userId: String, maxContentAge: Int, page: String) {
        guard let url = fileURL(serverId: serverId, userId: userId, maxContentAge: maxContentAge, page: page) else { return }
        Self.queue.sync { try? FileManager.default.removeItem(at: url) }
    }

    /// Every file of one server — all its users and caps. Synchronous, and
    /// ordered after every save already queued.
    func clear(serverId: String) {
        guard let directory else { return }
        let prefix = "\(Self.sanitize(serverId))_"
        Self.queue.sync {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names where name.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}

@MainActor @Observable
final class HomeViewModel {
    var heroItem: BaseItemDto?
    var resumeItems: [BaseItemDto] = []
    var latestItems: [BaseItemDto] = []
    /// User-hearted movies/series, most recently favorited first.
    var favoriteItems: [BaseItemDto] = []

    /// The user's playlists, for the Home rail.
    ///
    /// Before this rail existed the app could CREATE a playlist and then never
    /// show it again: `getPlaylists` had exactly one caller — the "add to a
    /// playlist" sheet — and the only screen listing playlists was reachable
    /// solely from a `.custom + .library` menu on a server that exposes a
    /// Playlists view. On the default five-tab menu there was no path at all.
    var playlists: [BaseItemDto] = []
    /// Episodes the server expects to air soon. A calendar, not a queue —
    /// nothing here is playable yet, which is why its cards carry no Play and
    /// no context menu.
    var upcomingItems: [BaseItemDto] = []
    /// The user's collections (BoxSets). On the default five tabs a collection
    /// was reachable only through a `.custom + .library` menu on a server that
    /// exposes a Collections view — the same shape that made playlists
    /// unfindable before their own rail.
    var collections: [BaseItemDto] = []
    /// « Parce que vous avez vu … ». `nil` when there is nothing to show — no
    /// played item yet, or nothing similar left once the watched and
    /// in-progress titles are filtered out — so the rail hides itself rather
    /// than drawing a header over nothing. Written only through
    /// `setBecauseYouWatched`, which is equality-guarded.
    var becauseYouWatched: BecauseYouWatchedRail?
    /// Next unwatched episode for every in-progress series — the global
    /// "Next Up" rail, as the server answered: it may hold an episode in
    /// progress. The screen draws `visibleNextUp`.
    var nextUpItems: [BaseItemDto] = []
    /// The episodes « À suivre » may leave out as repeats of « Reprendre »:
    /// what that rail held at the last FULL load. The light refresh after a
    /// playback only takes ids out, never adds one: the card just played from
    /// would leave the screen, and on tvOS a focused card that is removed
    /// loses the focus — nothing highlighted, OK dead (2026-12-21).
    private(set) var nextUpHiddenIds: Set<String> = []
    /// Ordered genre rows. `.failed` rows render a retry chip; rows that
    /// succeed but return zero items are dropped.
    var genreRows: [GenreRow] = []
    /// « Frissons d'Halloween » and the like — the active season's row
    /// (`SeasonRow`). Decorative: empty on no match, no items or failure,
    /// never a retry chip.
    var seasonRowItems: [BaseItemDto] = []
    /// Set by `HomeScreen` from the active season + the row switch.
    @ObservationIgnored private var seasonRowConfig: SeasonRow?
    /// Episode navigation keyed by episode item ID. Populated after resumeItems loads.
    var resumeNavigation: [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] = [:]
    /// Episode navigation for the Next Up rail, keyed by episode item ID. Mirrors
    /// `resumeNavigation` so Next Up cards also get prev/next episode buttons in
    /// the player. Populated after nextUpItems loads.
    var nextUpNavigation: [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] = [:]
    /// Other users currently watching something on this server. Excludes the logged-in user.
    var activeSessions: [SessionInfoDto] = []
    /// Watch Together groups open on the server. Governed by the server's own
    /// `UserPolicy.syncPlayAccess`, NOT by `isAdministrator` — which is what
    /// lets a regular account see (and join) a session at all.
    var syncPlayGroups: [SyncPlayGroup] = []

    /// The merged "En direct" row: groups folded into one card each, then
    /// whoever is watching alone. See `LiveSessionsRow` for why the two sources
    /// share a row rather than sitting in two.
    var liveEntries: [LiveSessionsRow.Entry] {
        LiveSessionsRow.build(
            groups: syncPlayGroups,
            sessions: activeSessions,
            currentUserName: currentUserName
        )
    }
    /// Set alongside the fetch so the merge can drop the viewer from every card.
    private var currentUserName: String?
    /// Gates the full-screen skeleton — flips false once the phase-1 fetches
    /// (resume/latest/favorites/next-up) land and the hero is chosen, so the
    /// hero + rails render while genre rows and the episode-nav maps keep
    /// filling in off their own `@Observable` slices.
    var isLoading = true
    /// True only after the *entire* load (genre rows + nav maps included)
    /// completes. `HomeScreen` gates the all-empty `EmptyStateView` on this so
    /// it can't flash mid-load while later phases are still populating.
    var isFullyLoaded = false
    /// Set when EVERY phase-1 fetch of the last load failed — the server could
    /// not be reached, or refused every request. Kept apart from "the server
    /// answered and has nothing", because the two used to render the same
    /// « Votre bibliothèque est vide » screen: offline, the app told the user
    /// their content was gone and invited them to add films. `HomeScreen`
    /// shows an error state for it only while there is nothing on screen, so
    /// a failed refresh never blanks rails that loaded earlier.
    private(set) var loadFailure: (any Error)?
    /// No phase-1 source of the last load reported an error. `loadFailure` only
    /// says that NONE answered.
    @ObservationIgnored private(set) var lastLoadIsComplete = false

    /// How many cards "Recently Added" shows, and how many of them may be
    /// shows-that-just-got-episodes. The cap is what keeps the second source a
    /// *signal* rather than the row's content — an active TV library produces
    /// new episodes far faster than new titles, and letting it fill the row
    /// would recreate the crowding this split exists to fix.
    /// `nonisolated` because `mergeRecentlyAdded` is, and a nonisolated function
    /// can't read a main-actor-isolated `static let` — safe here, both are `Int`.
    nonisolated static let recentlyAddedLimit = 20
    nonisolated static let newEpisodeShowsLimit = 6

    /// Interleaves the two "Recently Added" sources.
    ///
    /// **The union cannot be sorted into one timeline.** A grouped series
    /// carries its OWN creation date, not the date of the episode that made it
    /// surface — so sorting by `dateCreated` would bury every long-owned show
    /// that just got a new season, which is precisely the signal the second
    /// source exists to carry. Shows with new episodes therefore lead (capped),
    /// new titles fill the rest, and a show present in both keeps its lead
    /// position.
    ///
    /// `nonisolated` + pure so the ordering rule is unit-testable without a
    /// view model or an API — same treatment as `buildNavigationMap`.
    nonisolated static func mergeRecentlyAdded(
        showsWithNewEpisodes: [BaseItemDto],
        newTitles: [BaseItemDto]
    ) -> [BaseItemDto] {
        var seen = Set<String>()
        var merged: [BaseItemDto] = []
        merged.reserveCapacity(recentlyAddedLimit)
        for item in showsWithNewEpisodes.prefix(newEpisodeShowsLimit) + newTitles {
            // An id-less item can't be deduplicated, but it is still shown:
            // dropping it would silently shrink the row, and the card layer
            // already degrades gracefully without an id.
            if let id = item.id, !seen.insert(id).inserted { continue }
            merged.append(item)
            if merged.count == recentlyAddedLimit { break }
        }
        return merged
    }

    /// What « À suivre » draws: the server's list, minus the episodes already
    /// visible in « Reprendre ». `/Shows/NextUp` names the episode IN PROGRESS
    /// of a series, so a started one sat in both rails. Derived at render, never
    /// written back to `nextUpItems`: the two rails land at different moments,
    /// and an episode leaving « Reprendre » is back here by itself.
    /// `hidden` (`nextUpHiddenIds`) says which ones may be left out at all: an
    /// episode started since the last full load keeps its card.
    /// `showsResume` is that rail's switch — off, nothing is a repeat.
    nonisolated static func visibleNextUp(
        _ nextUp: [BaseItemDto], hidden: Set<String>, resume: [BaseItemDto], showsResume: Bool
    ) -> [BaseItemDto] {
        guard showsResume else { return nextUp }
        let repeated = hidden.intersection(resume.compactMap(\.id))
        return nextUp.filter { item in !(item.id.map(repeated.contains) ?? false) }
    }

    /// Guards `loadInitial` so tab remounts (tvOS recreates hosting controllers
    /// when the bar layout shifts) don't re-hit the API and re-shuffle the
    /// genre rows. Same pattern as `MediaLibraryViewModel.hasLoaded`.
    private var hasLoaded = false

    /// Where the rail switches and genre picks are read. `.standard` in the
    /// app; a test passes its own suite (see `HomeRailPreferences.snapshot`).
    private let defaults: UserDefaults
    private let snapshotStore: HomeSnapshotStore

    init(defaults: UserDefaults = .standard, snapshotStore: HomeSnapshotStore = .standard) {
        self.defaults = defaults
        self.snapshotStore = snapshotStore
    }

    /// Waits for the route the launch (or a path change) is deciding — LAN at
    /// home — before a load's first request (`load`). A seam: a test holds it
    /// open with a latch.
    @ObservationIgnored var awaitRoute: @MainActor () async -> Void = {
        await ServerRouteController.shared.awaitPendingProbe()
    }
    /// Loads parked in `awaitRoute`: they will go out on the route being decided.
    @ObservationIgnored private(set) var loadsAwaitingRoute = 0
    /// The dial the last load's requests went out on (`currentDialURL()` once
    /// `awaitRoute` returned).
    @ObservationIgnored private var loadedDial: URL?
    /// Whether the route owner's launch refresh (`.cinemaxShouldRefreshCatalogue`
    /// posted by `ServerRouteController`) must reload Home: only when its last
    /// load went out on ANOTHER dial (tunnel down at launch, a launch decision
    /// superseded). At home the first load waited for the route and already
    /// went out on the LAN — reloading it would load Home twice per launch.
    func needsRouteReload(currentDial: URL?) -> Bool {
        hasLoaded && loadsAwaitingRoute == 0 && loadedDial != currentDial
    }

    /// True while the rails on screen came from `HomeSnapshot` rather than
    /// from this session's phase 1 — see `load`.
    @ObservationIgnored private(set) var isShowingSnapshot = false

    /// Bumped by every `load`. Two loads overlap routinely (a pull-to-refresh
    /// during the first paint, the tier-1 refresh a server switch posts while
    /// the previous server's load is still in flight), and without it the
    /// slower one — often the OLDER one — wrote its rails last (audit
    /// 2026-09-22, B13).
    private var loadGeneration = 0
    /// Server, account and age cap the rails on screen belong to. A load for
    /// another scope clears them first: rails from the previous server were
    /// otherwise left on screen — tappable, pointing at ids this server does
    /// not have — for as long as the new load took, and for good when it
    /// failed (`loadFailure` only replaces an EMPTY Home).
    private var loads = ContentLoads()

    /// Whether a pass started under `generation` may still write. A newer
    /// `load` supersedes it, and so does cancellation: when a superseded load
    /// returns, its `async let` children are cancelled and every `try?` in
    /// them comes back empty — written out, that painted `.failed` genre rows
    /// and an empty « En direct » over the NEWER load's screen, which also hid
    /// its error state behind them (adversarial review of B13, 2026-09-22).
    private func isCurrent(_ generation: Int) -> Bool {
        generation == loadGeneration && !Task.isCancelled
    }

    /// Whether no phase-1 rail holds anything — the state in which a cold
    /// start may paint `HomeSnapshot`.
    private var isPhaseOneEmpty: Bool {
        resumeItems.isEmpty && latestItems.isEmpty && favoriteItems.isEmpty
            && nextUpItems.isEmpty && playlists.isEmpty && upcomingItems.isEmpty
            && collections.isEmpty
    }

    /// Nothing the page can draw: skeleton, error page or empty state.
    var isHomeEmpty: Bool {
        heroItem == nil && resumeItems.isEmpty && latestItems.isEmpty && genreRows.isEmpty
    }

    private func clearPhaseOneRails() {
        resumeItems = []
        latestItems = []
        favoriteItems = []
        nextUpItems = []
        playlists = []
        upcomingItems = []
        collections = []
    }

    /// Paints a disk snapshot and drops the skeleton. Rails switched off
    /// since it was written stay empty; resume and recently added feed the
    /// hero and are never gated, as in `load`.
    private func applySnapshot(_ snapshot: HomeSnapshot, rails: HomeRailPreferences.Snapshot) {
        resumeItems = snapshot.resumeItems
        latestItems = snapshot.latestItems
        if rails.favorites { favoriteItems = snapshot.favoriteItems }
        if rails.nextUp { nextUpItems = snapshot.nextUpItems }
        if rails.playlists { playlists = snapshot.playlists }
        if rails.upcoming { upcomingItems = snapshot.upcomingItems }
        if rails.collections { collections = snapshot.collections }
        heroItem = resumeItems.first ?? latestItems.first
        nextUpHiddenIds = Set(resumeItems.compactMap(\.id))
        isShowingSnapshot = true
        isLoading = false
    }

    private func clearContent() {
        isShowingSnapshot = false
        elsewhere = [:]
        heroItem = nil
        resumeItems = []
        latestItems = []
        favoriteItems = []
        playlists = []
        upcomingItems = []
        collections = []
        becauseYouWatched = nil
        nextUpItems = []
        nextUpHiddenIds = []
        genreRows = []
        seasonRowItems = []
        resumeNavigation = [:]

        nextUpNavigation = [:]
        activeSessions = []
        syncPlayGroups = []
    }

    /// First load — no-op if content is already loaded (screen remount), and
    /// JOINED when it is still running. It belongs to the view model, never to
    /// the page's `.task`: SwiftUI cancels that one on a tab switch, and the
    /// load, already counted as done, left « Votre bibliothèque est vide » for
    /// good (same shape as `MediaLibraryViewModel.loadInitial`).
    func loadInitial(using appState: AppState) async {
        if !hasLoaded, initialLoad == nil {
            initialLoad = Task {
                await self.load(using: appState)
                self.initialLoad = nil
            }
        }
        await initialLoad?.value
    }

    @ObservationIgnored private var initialLoad: Task<Void, Never>?

    /// Re-runs the full home load (equivalent to calling `load` again). Exposed
    /// for pull-to-refresh and `.cinemaxShouldRefreshCatalogue` — bypasses the
    /// `hasLoaded` guard.
    ///
    /// Runs on a task of its OWN: a pull-to-refresh's task is cancelled by
    /// SwiftUI about 10 ms after it starts (measured on the simulator,
    /// 2026-11-20 — every request then failed « annulé », on `main` as on the
    /// theme branches), so a load run inside it fetched nothing.
    ///
    /// Returns once PHASE 1 has landed (hero + the top rails — `isLoading`
    /// back to false), not at the end of the load: awaiting the whole of it
    /// kept the spinner up through the genre fan-out, « En direct », « Parce
    /// que vous avez vu » and the episode-nav fetches — seconds behind a
    /// tunnel (owner, 2026-11-22). The rest keeps filling in below, as on a
    /// first load; `reloadTask` is that load, for the tests.
    ///
    /// No pre-clear of « En direct » either: the row stays as it is until its
    /// own fresh answer, like every other row of a refresh.
    func reload(using appState: AppState) async {
        let gate = PhaseOneGate()
        phaseOneGate = gate
        let task = Task {
            await self.load(using: appState)
            gate.open()
        }
        reloadTask = task
        await gate.wait()
    }

    /// The load the last `reload` started — awaited by tests that check what
    /// phase 2 left behind.
    @ObservationIgnored private(set) var reloadTask: Task<Void, Never>?
    /// Opened when the current load's phase 1 lands (or the load ends).
    @ObservationIgnored private var phaseOneGate: PhaseOneGate?

    /// Main-actor one-shot: `wait()` returns once `open()` has been called.
    @MainActor private final class PhaseOneGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func open() {
            guard !isOpen else { return }
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    /// Phase 1 of the CURRENT load is on screen: a waiting `reload` returns.
    private func phaseOneLanded() {
        phaseOneGate?.open()
        phaseOneGate = nil
    }

    /// Internal (not private) so `HomeViewModelTests` can drive it directly
    /// via `@testable` — app code goes through `loadInitial`/`reload`.
    func load(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        hasLoaded = true
        loadGeneration += 1
        let generation = loadGeneration
        let pass = loads.begin(ContentScope(appState, defaults: defaults))
        if pass.replacesAnother {
            clearContent()
            // That scope's own last known Home may be painted.
            loadFailure = nil
        }
        isLoading = true
        isFullyLoaded = false
        lastLoadIsComplete = false

        enum Section {
            case resume([BaseItemDto]); case latest([BaseItemDto]); case favorites([BaseItemDto])
            case nextUp([BaseItemDto]); case playlists([BaseItemDto])
            case upcoming([BaseItemDto]); case collections([BaseItemDto])
            case failed(any Error)
        }
        var anySucceeded = false
        var firstError: (any Error)?
        var sections: [Section] = []

        // A rail the user has switched off is not fetched. Every branch below
        // used to run unconditionally, so « Prochainement » and « Collections »
        // — both OFF by default — cost two requests on every Home load of every
        // default install, and turning a rail off in Settings saved nothing at
        // all. Read once, here, rather than per branch: one coherent snapshot
        // of the layout this load is building.
        //
        // Resume and Recently Added are deliberately absent from the gate:
        // they also feed `heroItem` below, and the hero is never gated.
        let rails = HomeRailPreferences.snapshot(in: defaults)

        // Cold start — nothing of this identity on screen yet: paint the last
        // known Home from disk while phase 1 is in flight (see `HomeSnapshot`).
        // Read off the main actor, and applied only if phase 1 has not landed
        // first. Never on a refresh: a Home already on screen stays as it is.
        let maxContentAge = defaults.integer(forKey: SettingsKey.privacyMaxContentAge)
        let snapshotServerId = appState.activeServerId
        var snapshotRead: Task<Void, Never>?
        // Not after a failed load either: Retry from the error state would
        // flash yesterday's Home before the same error came back.
        if let snapshotServerId, isPhaseOneEmpty, loadFailure == nil {
            let store = snapshotStore
            snapshotRead = Task { [weak self] in
                let snapshot = await Task.detached(priority: .userInitiated) {
                    store.load(serverId: snapshotServerId, userId: userId, maxContentAge: maxContentAge)
                }.value
                guard let self, let snapshot, self.isCurrent(generation),
                      self.isLoading, self.isPhaseOneEmpty else { return }
                self.applySnapshot(snapshot, rails: rails)
            }
        }

        // LAN first: wait for the route being decided (≤ 1 s on a foreign
        // Wi-Fi, none on cellular, a few ms at home) — AFTER the snapshot read
        // is dispatched, so the last known Home is still painted meanwhile.
        loadsAwaitingRoute += 1
        await awaitRoute()
        loadsAwaitingRoute -= 1
        loadedDial = appState.apiClient.currentDialURL()

        await withTaskGroup(of: Section?.self) { group in
            group.addTask {
                do {
                    return .resume(try await appState.apiClient.getResumeItems(userId: userId, limit: 20))
                } catch {
                    logger.warning("Home resume fetch failed: \(error.localizedDescription, privacy: .public)")
                    return .failed(error)
                }
            }
            group.addTask {
                // "Recently added" has TWO sources, because no single query
                // expresses both halves of what the row means.
                //
                // `/Items/Latest` alone was the bug: it scans raw items —
                // episodes included — and groups them under their series, so a
                // library ingesting one show's back catalogue filled the whole
                // scan with its episodes and they collapsed into a SINGLE card.
                // But that grouping is also the *feature*: it's what makes a
                // long-owned series resurface when a new season lands.
                //
                // So: new titles by date added, plus shows that just received
                // episodes, each fetched with its own budget. No single show can
                // crowd the row out, and that holds regardless of whether the
                // server applies its limit before or after grouping.
                //
                // Each source degrades on its own — one failing leaves the other
                // populating the row rather than blanking it.
                //
                // Fetched CONCURRENTLY: this branch feeds `heroItem`, so it sits on
                // the first-display path, and the two queries used to run one
                // after the other — 184 ms against 128 ms in parallel on the LAN
                // (median of 7, lot 8, audit P6), more through a remote proxy.
                async let newTitlesFetch = try? appState.apiClient.getItems(
                    userId: userId,
                    includeItemTypes: [.movie, .series],
                    sortBy: [.dateCreated],
                    sortOrder: [.descending],
                    limit: Self.recentlyAddedLimit,
                    enableTotalRecordCount: false
                ).items
                async let showsFetch = try? appState.apiClient.getSeriesWithRecentEpisodes(
                    userId: userId, limit: Self.newEpisodeShowsLimit
                )
                let (newTitles, showsWithNewEpisodes) = await (newTitlesFetch, showsFetch)
                if newTitles == nil && showsWithNewEpisodes == nil {
                    logger.warning("Home latest fetch failed: both sources errored")
                    return nil
                }
                return .latest(HomeViewModel.mergeRecentlyAdded(
                    showsWithNewEpisodes: showsWithNewEpisodes ?? [],
                    newTitles: newTitles ?? []
                ))
            }
            if rails.favorites {
                group.addTask {
                    do {
                        return .favorites(try await appState.apiClient.getItems(
                            userId: userId,
                            includeItemTypes: [.movie, .series],
                            sortBy: [.dateCreated],
                            sortOrder: [.descending],
                            isFavorite: true,
                            limit: 20,
                            enableTotalRecordCount: false,
                            fieldSet: .card
                        ).items)
                    } catch {
                        logger.warning("Home favorites fetch failed: \(error.localizedDescription, privacy: .public)")
                        return .failed(error)
                    }
                }
            }
            if rails.nextUp {
                group.addTask {
                    do {
                        return .nextUp(try await appState.apiClient.getNextUpEpisodes(userId: userId, limit: 20))
                    } catch {
                        logger.warning("Home next-up fetch failed: \(error.localizedDescription, privacy: .public)")
                        return .failed(error)
                    }
                }
            }
            if rails.playlists {
                group.addTask {
                    do {
                        return .playlists(try await appState.apiClient.getPlaylists(userId: userId))
                    } catch {
                        logger.warning("Home playlists fetch failed: \(error.localizedDescription, privacy: .public)")
                        return .failed(error)
                    }
                }
            }
            if rails.upcoming {
                group.addTask {
                    do {
                        return .upcoming(try await appState.apiClient.getUpcomingEpisodes(userId: userId, limit: UpcomingEpisodes.serverLimit))
                    } catch {
                        logger.warning("Home upcoming fetch failed: \(error.localizedDescription, privacy: .public)")
                        return .failed(error)
                    }
                }
            }
            if rails.collections {
                group.addTask {
                    do {
                        // No `parentId`: the user's collections wherever they live,
                        // rather than those of one library.
                        return .collections(try await appState.apiClient.getItems(
                            userId: userId,
                            includeItemTypes: [.boxSet],
                            sortBy: [.sortName],
                            sortOrder: [.ascending],
                            limit: 20,
                            enableTotalRecordCount: false,
                            fieldSet: .card
                        ).items)
                    } catch {
                        logger.warning("Home collections fetch failed: \(error.localizedDescription, privacy: .public)")
                        return .failed(error)
                    }
                }
            }
            for await result in group {
                // A `nil` is the Recently Added task, whose two sources degrade
                // on their own and report no error when both fail.
                guard let result else { continue }
                if case .failed(let error) = result {
                    if firstError == nil { firstError = error }
                    continue
                }
                anySucceeded = true
                sections.append(result)
            }
        }

        // Superseded while phase 1 was in flight: the newer load owns every
        // slice from here on, including the loading flags.
        guard generation == loadGeneration else { return }
        // Nobody answered: the last known Home stays, under the sign that says
        // so (`ServerAbsence`) — a refusal is quicker than the disk, so its
        // read is waited for. Any other failure keeps the error page.
        let foundNobody = !anySucceeded && firstError.flatMap { ServerOutage($0) } != nil
        if foundNobody {
            await snapshotRead?.value
            guard generation == loadGeneration else { return }
        } else {
            snapshotRead?.cancel()
        }
        // Its cap or its account changed meanwhile: nothing of it is shown,
        // and the page loads again when next seen.
        if loads.verdict(of: pass, now: ContentScope(appState, defaults: defaults)) == .clear {
            clearContent()
            hasLoaded = false
            return
        }
        // Phase 1 replaces the snapshot WHOLESALE: a rail whose fetch failed
        // goes back to empty, exactly as it would have without a snapshot, so
        // nothing read from disk outlives the first real answer.
        if isShowingSnapshot, !foundNobody {
            clearPhaseOneRails()
            isShowingSnapshot = false
        }
        for result in sections {
            switch result {
            case .resume(let items): resumeItems = items
            case .latest(let items): latestItems = items
            case .favorites(let items): favoriteItems = items
            case .nextUp(let items): nextUpItems = items
            case .playlists(let items): playlists = items
            case .upcoming(let items): upcomingItems = items
            case .collections(let items): collections = items
            case .failed: break
            }
        }

        heroItem = resumeItems.first ?? latestItems.first
        nextUpHiddenIds = Set(resumeItems.compactMap(\.id))
        lastLoadIsComplete = anySucceeded && firstError == nil

        // A clean phase 1 becomes the next cold start's first paint — only
        // while that same account is still the one signed in: a load landing
        // after a sign-out must not re-create the file the sign-out deleted.
        if firstError == nil, anySucceeded, let snapshotServerId,
           appState.currentUserId == userId, appState.activeServerId == snapshotServerId {
            let snapshot = HomeSnapshot(
                resumeItems: resumeItems, latestItems: latestItems,
                favoriteItems: favoriteItems, nextUpItems: nextUpItems,
                playlists: playlists, upcomingItems: upcomingItems,
                collections: collections
            )
            snapshotStore.enqueueSave(snapshot, serverId: snapshotServerId, userId: userId, maxContentAge: maxContentAge)
        }

        // Every source failed: the server is unreachable (or refusing every
        // request). Stop here rather than running phase 2 — its genre fan-out
        // would only fail the same way, after up to another request timeout
        // spent behind the skeleton. Cancellation is not a failure.
        guard anySucceeded || Task.isCancelled else {
            loadFailure = firstError ?? URLError(.unknown)
            isLoading = false
            isFullyLoaded = true
            phaseOneLanded()
            return
        }
        loadFailure = nil
        // The server answered: the account too, if the launch never got it.
        if anySucceeded { appState.ensureCurrentUserKnown() }

        // Progressive render: the hero + rails are ready, so drop the skeleton
        // now. Genre rows, active sessions, and the episode-nav maps keep filling
        // in below off their own `@Observable` slices (the nav maps only gate the
        // in-player prev/next buttons — nothing on the initial paint).
        isLoading = false
        // …and a pull-to-refresh lets go of its spinner here.
        phaseOneLanded()

        // Genre rows + active sessions depend on nothing from the episode-nav
        // phase below — run them concurrently with the navigation builds (each
        // method only mutates its own state slice, serialized on the main actor).
        // Both are skipped when their rail is off: the genre fan-out is the
        // single most expensive thing on this screen (up to 8 queries), and the
        // « En direct » pair costs two more.
        async let genreRowsDone: Void = rails.genreRows
            ? loadGenreRows(userId: userId, appState: appState, generation: generation)
            : ()
        async let sessionsDone: Void = rails.watchingNow
            ? loadActiveSessions(userId: userId, appState: appState, generation: generation)
            : ()
        // Phase 2, not phase 1: its exclusion list is Continue Watching, which
        // is only known once phase 1 has landed — and the rail sits just above
        // the genre rows, so filling in late moves nothing already on screen.
        async let becauseYouWatchedDone: Void = rails.becauseYouWatched
            ? loadBecauseYouWatched(userId: userId, appState: appState, generation: generation)
            : ()
        // The season's row: its own slice, nothing to wait for.
        async let seasonRowDone: Void = loadSeasonRow(userId: userId, appState: appState, generation: generation)
        // « Reprendre ici »: matched against Continue Watching, which phase 1
        // has just filled. Asks nothing when the Pro gate says no.
        async let elsewhereDone: Void = refreshElsewhere(using: appState)

        // Build prev/next episode navigation for BOTH episode rails — Continue
        // Watching and Next Up. Fetch every referenced season's episode list
        // exactly once across BOTH rails (overlapping seasons were fetched twice
        // before), then derive each map from the shared season→episodes dict.
        let resumeEpisodes = resumeItems.filter { $0.type == .episode }
        let nextUpEpisodes = nextUpItems.filter { $0.type == .episode }
        let seriesEpisodes = await fetchSeriesEpisodes(
            for: resumeEpisodes + nextUpEpisodes, userId: userId, appState: appState
        )
        // Returning here cancels this load's own genre / sessions / « Parce
        // que vous avez vu » children, which the newer load re-runs anyway.
        guard generation == loadGeneration else { return }
        resumeNavigation = buildNavigationMap(for: resumeEpisodes, seriesEpisodes: seriesEpisodes)
        nextUpNavigation = buildNavigationMap(for: nextUpEpisodes, seriesEpisodes: seriesEpisodes)

        _ = await (genreRowsDone, sessionsDone, becauseYouWatchedDone, seasonRowDone, elsewhereDone)

        guard generation == loadGeneration else { return }
        isFullyLoaded = true
    }

    /// Fetches the series-wide episode list for every unique SERIES referenced
    /// by `episodeItems`, exactly once — shared across the Continue Watching
    /// and Next Up rails. Series-wide, not per season: a season's own list ends
    /// the chain at its last episode, which is what stopped autoplay and raised
    /// the end-of-series card at every season's end.
    private func fetchSeriesEpisodes(
        for episodeItems: [BaseItemDto],
        userId: String,
        appState: AppState
    ) async -> [String: [EpisodeReference]] {
        guard !episodeItems.isEmpty else { return [:] }

        // Dedup first — one entry per unique series across BOTH rails. The
        // season kept is only the fallback when the series-wide request fails.
        var seen = Set<String>()
        var series: [(seriesId: String, seasonId: String?)] = []
        for item in episodeItems {
            guard let seriesId = item.seriesID, !seen.contains(seriesId) else { continue }
            seen.insert(seriesId)
            series.append((seriesId: seriesId, seasonId: item.seasonID))
        }

        // Bound the fan-out to chunks of 6, matching every other fan-out in the
        // app (`loadGenreRows` below, `MediaLibraryViewModel.fetchGenreItems`).
        // The two rails carry up to 20 items each, so an unchunked group could
        // fire ~40 concurrent requests at a self-hosted server — while the
        // genre fan-out is running alongside it.
        let concurrencyLimit = 6
        var seriesEpisodes: [String: [EpisodeReference]] = [:]
        for start in stride(from: 0, to: series.count, by: concurrencyLimit) {
            let chunk = series[start..<min(start + concurrencyLimit, series.count)]
            await withTaskGroup(of: (String, [EpisodeReference])?.self) { group in
                for entry in chunk {
                    group.addTask {
                        // The lean refs, never `getEpisodes`: the only thing
                        // derived from this is prev/next (id + title). The full
                        // DTO measured 9.0× bigger on a 23-episode season.
                        let api = appState.apiClient
                        if let all = try? await api.getSeriesEpisodeRefs(
                            seriesId: entry.seriesId, userId: userId
                        ) {
                            return (entry.seriesId, all)
                        }
                        guard let seasonId = entry.seasonId,
                              let season = try? await api.getEpisodeRefs(
                                  seriesId: entry.seriesId, seasonId: seasonId, userId: userId
                              ) else { return nil }
                        return (entry.seriesId, season)
                    }
                }
                for await result in group {
                    if let (seriesId, eps) = result { seriesEpisodes[seriesId] = eps }
                }
            }
        }
        return seriesEpisodes
    }

    /// Builds a prev/next episode-navigation map keyed by episode item ID for a
    /// set of episode items, from the shared `seriesEpisodes` dict. One
    /// `SeriesEpisodeChains` per referenced series, so each lookup is O(1).
    /// Pure (no fetching) — the lists are resolved once up front by
    /// `fetchSeriesEpisodes`.
    private func buildNavigationMap(
        for episodeItems: [BaseItemDto],
        seriesEpisodes: [String: [EpisodeReference]]
    ) -> [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] {
        guard !episodeItems.isEmpty else { return [:] }

        let chains = seriesEpisodes.mapValues { SeriesEpisodeChains($0) }
        var navigation: [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] = [:]
        for item in episodeItems {
            guard let id = item.id,
                  let seriesId = item.seriesID,
                  let chain = chains[seriesId] else { continue }
            // An episode the list does not know (the season fallback of another
            // season) keeps an explicit empty entry, as before.
            guard let pre = chain.precomputed(for: id) else {
                navigation[id] = (nil, nil, nil)
                continue
            }
            navigation[id] = buildEpisodeNavigation(for: id, refs: pre.refs, indexByID: pre.indexByID)
        }
        return navigation
    }

    // MARK: - Continue Watching context-menu mutations

    /// Removes an item from Continue Watching. There is no dedicated
    /// "hide from resume" endpoint in Jellyfin — the standard client mechanism
    /// is to clear the item's progress: `markItemUnplayed` for an unwatched
    /// item, `markItemPlayed` (no date) for a watched one being rewatched,
    /// either of which zeroes the position so `/UserItems/Resume` stops
    /// returning it.
    /// Optimistic removal → server call → success toast, restoring the card on
    /// failure.
    ///
    /// This was two functions, a wrapper passing a `successKey` into a shared
    /// body, back when a "mark as watched" sibling existed. That sibling moved
    /// into the shared card menu, leaving one caller and one constant key — so
    /// the indirection is gone with it.
    /// « Retirer de À suivre »: the series leaves the rail until its next-up
    /// episode changes — watching any episode of it brings it back
    /// (`NextUpHiddenList`). Nothing about the item's watched state moves.
    func removeNextUpItem(
        _ item: BaseItemDto,
        using appState: AppState,
        toast: ToastCenter,
        loc: LocalizationManager
    ) async {
        guard let userId = appState.currentUserId, let id = item.id, let seriesId = item.seriesID,
              let index = nextUpItems.firstIndex(where: { $0.id == id }) else { return }

        let removed = nextUpItems.remove(at: index)
        do {
            try await appState.apiClient.hideFromNextUp(seriesId: seriesId, episodeId: id, userId: userId)
            toast.success(loc.localized("home.nextUp.removed"))
        } catch {
            logger.error("Next-up removal failed: \(error.localizedDescription, privacy: .public)")
            nextUpItems.insert(removed, at: min(index, nextUpItems.count))
            toast.error(loc.userFacingMessage(for: error))
        }
    }

    func removeResumeItem(
        _ item: BaseItemDto,
        using appState: AppState,
        toast: ToastCenter,
        loc: LocalizationManager
    ) async {
        guard let userId = appState.currentUserId, let id = item.id,
              let index = resumeItems.firstIndex(where: { $0.id == id }) else { return }

        // Optimistic removal so the rail updates instantly.
        let removed = resumeItems.remove(at: index)
        resumeNavigation[id] = nil

        do {
            // A WATCHED item here is a rewatch stopped part-way: un-marking it
            // also wiped its watched state — gone from the history, listed as
            // unwatched (recette 2026-10-08, M2-12). `MarkPlayed` without a date
            // only zeroes the position and keeps the play count and last-played
            // date (`BaseItem.MarkPlayed`, read in the 12.2 sources), which is
            // all `/UserItems/Resume` needs to drop it.
            if removed.userData?.isPlayed == true {
                try await appState.apiClient.markItemPlayed(itemId: id, userId: userId)
            } else {
                try await appState.apiClient.markItemUnplayed(itemId: id, userId: userId)
            }
            toast.success(loc.localized("home.continueWatching.removed"))
            // One item's userData changed — post the lighter tier-2 notification.
            // Home's own `.cinemaxItemUserDataChanged` handler re-fetches the
            // resume rail exactly once (via `refreshUserDataRails`), which also
            // catches server truth like a series' next-up episode surfacing once
            // the current one is watched; other screens react per the two-tier
            // scheme. No explicit `refreshResume` here — that would double-fetch.
            NotificationCenter.default.post(name: .cinemaxItemUserDataChanged, object: nil)
        } catch {
            logger.error("Resume item mutation failed: \(error.localizedDescription, privacy: .public)")
            // Restore at (clamped) original position and surface the error.
            resumeItems.insert(removed, at: min(index, resumeItems.count))
            toast.error(loc.userFacingMessage(for: error))
        }
    }

    /// Re-fetches just the Continue Watching rail from the server — used after
    /// a context-menu mutation so the rail reflects server truth without
    /// re-running the whole Home load (which would re-shuffle the genre rows).
    ///
    /// `false` when the server did not answer: the rail is left as it was.
    @discardableResult
    private func refreshResume(using appState: AppState) async -> Bool {
        guard let userId = appState.currentUserId else { return false }
        guard let items = try? await appState.apiClient.getResumeItems(userId: userId, limit: 20) else { return false }
        if items != resumeItems { resumeItems = items }
        // One that left the rail is back in « À suivre »: started from
        // there, it keeps its card like any other.
        let hidden = nextUpHiddenIds.intersection(items.compactMap(\.id))
        if hidden != nextUpHiddenIds { nextUpHiddenIds = hidden }
        // The hero is derived from this rail, and `load()` used to be its
        // only writer: iOS draws its carousel off `resumeItems` live, but
        // tvOS renders `heroItem`, so after a playback its « Reprendre »
        // reopened the film where it was at page load while the card right
        // under it showed the new position — and a film just finished
        // stayed in the hero. Equality-guarded like every write here.
        let hero = resumeItems.first ?? latestItems.first
        if hero != heroItem { heroItem = hero }
        return true
    }

    /// Re-reads the userData of the « Recently added » cards that show a
    /// PROGRESS — the only stale state there that can mislead: a card's
    /// « Resume » reads the position alone (`CardPlayTargetResolver
    /// .isResumable`), so a snapshot left behind by a watched toggle made
    /// elsewhere offered « Resume » and « 9 % watched » on a title the server
    /// holds unwatched at 0 (recette 2026-10-08, M2-10). Per card, not the
    /// row: re-running its two catalogue queries on every toggle is what this
    /// targeted refresh exists to avoid. Usually zero to three light requests.
    private func refreshLatestProgress(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        let ids = latestItems.compactMap { item -> String? in
            guard (item.userData?.playbackPositionTicks ?? 0) > 0 else { return nil }
            return item.id
        }
        guard !ids.isEmpty else { return }
        let api = appState.apiClient
        let fresh = await withTaskGroup(of: (String, UserItemDataDto?).self) { group in
            for id in ids {
                group.addTask { (id, try? await api.fetchUserData(itemId: id, userId: userId)) }
            }
            var result: [String: UserItemDataDto] = [:]
            for await (id, data) in group { if let data { result[id] = data } }
            return result
        }
        guard !fresh.isEmpty else { return }
        let patched = latestItems.map { item -> BaseItemDto in
            guard let id = item.id, let data = fresh[id] else { return item }
            var copy = item
            copy.userData = data
            return copy
        }
        if patched != latestItems { latestItems = patched }
    }

    /// Lightweight refresh of just the Favorites row — fired by
    /// `.cinemaxFavoritesChanged` after a heart toggle, so the row reflects
    /// the change without re-running the whole Home load (which would
    /// re-shuffle genre rows).
    func refreshFavorites(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        do {
            let items = try await appState.apiClient.getItems(
                userId: userId,
                includeItemTypes: [.movie, .series],
                sortBy: [.dateCreated],
                sortOrder: [.descending],
                isFavorite: true,
                limit: 20,
                enableTotalRecordCount: false,
                fieldSet: .card
            ).items
            if items != favoriteItems { favoriteItems = items }
        } catch {
            logger.warning("Favorites refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A Home rail whose content `load()` skips when the user has switched it
    /// off. `HomeScreen` asks for one by name when the matching `home.show*`
    /// key flips back ON, so a rail the user has just enabled fills in without
    /// a full reload — and without it, enabling one showed an empty row until
    /// the next tier-1 refresh or app launch, which reads as a broken setting.
    ///
    /// Only the rails `load()` actually gates are listed. Continue Watching and
    /// Recently Added are always fetched (they feed the hero), so enabling
    /// those rails has data to render already.
    enum Rail: CaseIterable {
        case nextUp, favorites, playlists, upcoming, collections, becauseYouWatched, genreRows, watchingNow
    }

    /// Fetches one rail's content, now. Each case is an existing single-purpose
    /// fetch — nothing here flips `isLoading`, so the user keeps their scroll
    /// position (the same discipline as `refreshLiveRow` / `reloadGenreRows`).
    func refreshRail(_ rail: Rail, using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        switch rail {
        case .nextUp: await refreshNextUp(using: appState)
        case .favorites: await refreshFavorites(using: appState)
        case .playlists: await refreshPlaylists(using: appState)
        case .upcoming: await refreshUpcoming(using: appState)
        case .collections: await refreshCollections(using: appState)
        case .becauseYouWatched: await loadBecauseYouWatched(userId: userId, appState: appState, generation: loadGeneration)
        case .genreRows: await loadGenreRows(userId: userId, appState: appState, generation: loadGeneration)
        case .watchingNow: await loadActiveSessions(userId: userId, appState: appState, generation: loadGeneration)
        }
    }

    /// Re-fetches just the « Prochainement » row. Companion to
    /// `refreshPlaylists`, for the rail-enabled path.
    private func refreshUpcoming(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        if let items = try? await appState.apiClient.getUpcomingEpisodes(userId: userId, limit: UpcomingEpisodes.serverLimit) {
            upcomingItems = items
        }
    }

    /// Re-fetches just the « Collections » row.
    private func refreshCollections(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        if let result = try? await appState.apiClient.getItems(
            userId: userId,
            includeItemTypes: [.boxSet],
            sortBy: [.sortName],
            sortOrder: [.ascending],
            limit: 20,
            enableTotalRecordCount: false
        ) {
            collections = result.items
        }
    }

    // MARK: - « Parce que vous avez vu … »

    /// How many similar titles are asked for. Before filtering: a heavy viewer
    /// loses several to the watched / in-progress exclusions.
    nonisolated static let becauseYouWatchedLimit = 20

    /// What seeds the rail, from the most recently played item: a movie seeds
    /// itself, an episode seeds its SERIES — « Parce que vous avez vu S01E04 »
    /// means nothing, and `/Items/{id}/Similar` on an episode finds other
    /// episodes. `nil` (rail hidden) when the item carries no usable id or
    /// title, rather than a header naming the wrong thing.
    ///
    /// `nonisolated` + pure, like `mergeRecentlyAdded`, so the rule is
    /// unit-testable without an API.
    nonisolated static func becauseYouWatchedSeed(from lastPlayed: BaseItemDto) -> BecauseYouWatchedSeed? {
        let id: String?
        let title: String?
        let kind: BaseItemKind
        let imageTag: String?
        if lastPlayed.type == .episode {
            id = lastPlayed.seriesID
            title = lastPlayed.seriesName
            kind = .series
            imageTag = lastPlayed.seriesPrimaryImageTag
        } else {
            id = lastPlayed.id
            title = lastPlayed.name
            kind = lastPlayed.type ?? .movie
            imageTag = lastPlayed.primaryImageTagValue
        }
        guard let id, !id.isEmpty, let title, !title.isEmpty else { return nil }
        return BecauseYouWatchedSeed(id: id, title: title, kind: kind, imageTag: imageTag)
    }

    /// The rail's cards: `similar` minus the seed itself, anything already
    /// played, and anything in Continue Watching — including the SERIES of a
    /// resumed episode, since a show the user is halfway through is not a
    /// recommendation. Id-less items are dropped (a card that can't open its
    /// fiche is noise here, and `ContentRow` keys on the id); duplicates
    /// collapse, server order is kept.
    nonisolated static func becauseYouWatchedItems(
        similar: [BaseItemDto],
        seedId: String,
        resumeItems: [BaseItemDto]
    ) -> [BaseItemDto] {
        var excluded: Set<String> = [seedId]
        for item in resumeItems {
            if let id = item.id { excluded.insert(id) }
            if let seriesId = item.seriesID { excluded.insert(seriesId) }
        }
        var seen = Set<String>()
        return similar.filter { item in
            guard let id = item.id, item.userData?.isPlayed != true else { return false }
            return !excluded.contains(id) && seen.insert(id).inserted
        }
    }

    /// Fetches the rail: the last played movie or episode (one item, no
    /// count), then what the server finds similar to its seed. Shared by
    /// `load()` (phase 2), `refreshRail(.becauseYouWatched)` and the tier-2
    /// refresh. Must run after `resumeItems` is known — it is the exclusion
    /// list. A failed request leaves the rail as it was (same discipline as
    /// `refreshCollections`); a SUCCESSFUL answer with nothing to show hides it.
    private func loadBecauseYouWatched(userId: String, appState: AppState, generation: Int) async {
        let lastPlayed: BaseItemDto?
        do {
            lastPlayed = try await appState.apiClient.getItems(
                userId: userId,
                includeItemTypes: [.movie, .episode],
                sortBy: [.datePlayed],
                sortOrder: [.descending],
                filters: [.isPlayed],
                limit: 1,
                // Only `.items.first` is read.
                enableTotalRecordCount: false
            ).items.first
        } catch {
            logger.warning("Home because-you-watched seed fetch failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard isCurrent(generation) else { return }
        guard let lastPlayed, let seed = Self.becauseYouWatchedSeed(from: lastPlayed) else {
            setBecauseYouWatched(nil)
            return
        }
        let similar: [BaseItemDto]
        do {
            similar = try await appState.apiClient.getSimilarItems(
                itemId: seed.id, userId: userId, limit: Self.becauseYouWatchedLimit
            )
        } catch {
            logger.warning("Home because-you-watched similar fetch failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard isCurrent(generation) else { return }
        let items = Self.becauseYouWatchedItems(similar: similar, seedId: seed.id, resumeItems: resumeItems)
        setBecauseYouWatched(items.isEmpty ? nil : BecauseYouWatchedRail(seed: seed, items: items))
    }

    /// Equality-guarded: the tier-2 refresh re-runs this after every watched
    /// toggle anywhere in the app, and `@Observable` fires `withMutation` even
    /// for an identical value — which on tvOS invalidates the rail's focusable
    /// cards under the user (same reason as `loadActiveSessions`' guards).
    private func setBecauseYouWatched(_ value: BecauseYouWatchedRail?) {
        if becauseYouWatched != value { becauseYouWatched = value }
    }

    /// Lightweight refresh of just the Playlists row — fired by
    /// `.cinemaxPlaylistsChanged` after a create-or-add, so a playlist the user
    /// just made appears without a full Home reload. Without it the rail that
    /// exists to make playlists findable would itself be the last place to
    /// learn about a new one.
    func refreshPlaylists(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        do {
            playlists = try await appState.apiClient.getPlaylists(userId: userId)
        } catch {
            logger.warning("Playlists refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Targeted refresh of only the userData-dependent rails — Continue Watching
    /// (resume), Next Up, and Favorites — fired by `.cinemaxItemUserDataChanged`
    /// after a per-item watched / resume toggle anywhere in the app. Mirrors
    /// `refreshResume` / `refreshFavorites`: single fetches mutating only those
    /// `@Observable` slices, NO genre fan-out / latest / sessions.
    ///
    /// It *does* fill in episode navigation for whatever card these fetches
    /// bring in — see `fillMissingEpisodeNavigation`. It used to skip that on
    /// the grounds that the maps "only gate the in-player prev/next buttons and
    /// tolerate brief staleness". Both halves were wrong: a nil navigator also
    /// silences autoplay-next and the end-of-series card, and a card that has
    /// just ENTERED a rail has no entry at all rather than a stale one.
    /// The two switches are parameters (nil = the stored preferences, read from
    /// the injected `defaults`) so a test can state them outright.
    func refreshUserDataRails(
        using appState: AppState,
        showNextUp: Bool? = nil,
        showFavorites: Bool? = nil
    ) async {
        // Same gate as `load()`: a rail the user switched off is not fetched —
        // this ran on every playback end and every watched toggle anywhere in
        // the app, so the two gated rails cost two requests each time for
        // cards nobody could see. Resume stays ungated: it feeds the hero.
        let rails = HomeRailPreferences.snapshot(in: defaults)
        let showNextUp = showNextUp ?? rails.nextUp
        let showFavorites = showFavorites ?? rails.favorites
        async let resume = refreshResume(using: appState)
        async let nextUp = showNextUp ? refreshNextUp(using: appState) : true
        async let favorites: Void = showFavorites ? refreshFavorites(using: appState) : ()
        async let latestProgress: Void = refreshLatestProgress(using: appState)
        _ = await (resume, nextUp, favorites, latestProgress)
        // « Parce que vous avez vu … » is userData-dependent twice over: its
        // SEED is the last played item — finishing a film is exactly when it
        // should change — and it excludes what is played or in Continue
        // Watching. After the resume fetch, which it filters against.
        async let navigation: Void = fillMissingEpisodeNavigation(using: appState)
        async let recommendations: Void = rails.becauseYouWatched
            ? refreshRail(.becauseYouWatched, using: appState)
            : ()
        _ = await (navigation, recommendations)
    }

    /// Back in the app after a real absence (`HomeReturnPolicy`): what another
    /// device moved meanwhile. « Reprendre », « À suivre » (hero included) and
    /// the marks of every poster on the page — the caller has dropped the
    /// caches (`invalidateUserDataCaches`).
    ///
    /// The in-place half of `refreshUserDataRails`: the user is looking at the
    /// page, possibly with the focus on a card. The two playback rails may lose
    /// one (`HomeCardFocusKeeper` hands the focus on); every other row keeps
    /// its cards and only has its marks corrected — « Favoris » and « Parce
    /// que vous avez vu » are not re-queried, a card leaving there would take
    /// the Apple TV's focus with it.
    ///
    /// `false` when a rail could not be read (an Apple TV waking before its
    /// network): the page is as it was, the caller asks again later.
    @discardableResult
    func refreshAfterAbsence(using appState: AppState) async -> Bool {
        // The error page has its own retry; two rails alone would replace it
        // with a Home missing everything else. A reload that failed over rows
        // still on screen is another matter: those rows are refreshed.
        // Nor over the last known Home: the first real answer replaces it whole.
        guard loadFailure == nil || !(isHomeEmpty || isShowingSnapshot) else { return true }
        await awaitRoute()
        let rails = HomeRailPreferences.snapshot(in: defaults)
        async let resume = refreshResume(using: appState)
        async let nextUp = rails.nextUp ? refreshNextUp(using: appState) : true
        async let marks: Void = refreshCardMarks(using: appState)
        let (resumeRead, nextUpRead, _) = await (resume, nextUp, marks)
        await fillMissingEpisodeNavigation(using: appState)
        return resumeRead && nextUpRead
    }

    /// Re-reads the watched marks and progress of the posters on the page, in
    /// one light request by ids, and patches them in place: no row is
    /// re-queried, no card comes or goes.
    private func refreshCardMarks(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        let genreItems = genreRows.flatMap { row -> [BaseItemDto] in
            if case .items(let items) = row.state { items } else { [] }
        }
        let cards = latestItems + favoriteItems + seasonRowItems + (becauseYouWatched?.items ?? []) + genreItems
        let ids = Set(cards.compactMap(\.id))
        guard !ids.isEmpty,
              let fresh = try? await appState.apiClient.getUserData(itemIds: ids.sorted(), userId: userId),
              !fresh.isEmpty else { return }

        // On the rows as they are NOW: one may have been replaced meanwhile.
        // Equality-guarded, like every write to a row of focusable cards.
        func patched(_ items: [BaseItemDto]) -> [BaseItemDto] {
            items.map { item in
                guard let id = item.id, let data = fresh[id] else { return item }
                var copy = item
                copy.userData = data
                return copy
            }
        }
        let latest = patched(latestItems)
        if latest != latestItems { latestItems = latest }
        let favorites = patched(favoriteItems)
        if favorites != favoriteItems { favoriteItems = favorites }
        let season = patched(seasonRowItems)
        if season != seasonRowItems { seasonRowItems = season }
        if let rail = becauseYouWatched {
            setBecauseYouWatched(BecauseYouWatchedRail(seed: rail.seed, items: patched(rail.items)))
        }
        let genres = genreRows.map { row -> GenreRow in
            guard case .items(let items) = row.state else { return row }
            return GenreRow(genre: row.genre, state: .items(patched(items)))
        }
        if genres != genreRows { genreRows = genres }
        // Nothing in « Reprendre »: the hero is a « Recently added » title.
        let hero = resumeItems.first ?? latestItems.first
        if hero != heroItem { heroItem = hero }
    }

    /// Builds episode navigation for the rail cards that don't have any yet.
    ///
    /// `load()` builds both maps in one pass over the rails as they were then;
    /// this covers every card that enters a rail LATER, through
    /// `refreshUserDataRails` — which is the ordinary path, not an edge case:
    /// finishing an episode posts the tier-2 notification, the rails refetch,
    /// and the very next thing the user taps is the freshly-arrived card.
    /// Measured on device 2026-08-21: that card played with **3** transport
    /// buttons where a full Home reload gave it **5**, and the same card's
    /// context menu — which resolves its own navigation — gave 5 throughout.
    ///
    /// Deliberately scoped to the **missing** entries. An existing one stays
    /// valid (navigation depends on the season's episode list, not on the
    /// card's userData), so re-deriving the whole map on every watched toggle
    /// anywhere in the app would re-fetch every referenced season for nothing.
    /// With nothing new in the rails this is a no-op that issues no request.
    private func fillMissingEpisodeNavigation(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        let missingResume = resumeItems.filter { item in
            item.type == .episode && item.id.map { resumeNavigation[$0] == nil } == true
        }
        let missingNextUp = nextUpItems.filter { item in
            item.type == .episode && item.id.map { nextUpNavigation[$0] == nil } == true
        }
        guard !missingResume.isEmpty || !missingNextUp.isEmpty else { return }

        let seriesEpisodes = await fetchSeriesEpisodes(
            for: missingResume + missingNextUp, userId: userId, appState: appState
        )
        resumeNavigation.merge(
            buildNavigationMap(for: missingResume, seriesEpisodes: seriesEpisodes)
        ) { _, new in new }
        nextUpNavigation.merge(
            buildNavigationMap(for: missingNextUp, seriesEpisodes: seriesEpisodes)
        ) { _, new in new }
    }

    /// Re-fetches just the Next Up rail. Companion to `refreshResume` — used by
    /// `refreshUserDataRails` so a watched toggle surfaces the freshly-unlocked
    /// next-up episode without re-running the whole Home load.
    ///
    /// `false` when the server did not answer: the rail is left as it was.
    @discardableResult
    private func refreshNextUp(using appState: AppState) async -> Bool {
        guard let userId = appState.currentUserId,
              let items = try? await appState.apiClient.getNextUpEpisodes(userId: userId, limit: 20) else { return false }
        if items != nextUpItems { nextUpItems = items }
        return true
    }

    /// Re-asks the two « En direct » sources and nothing else.
    ///
    /// Deliberately NOT `reload()`: that flips `isLoading`, which swaps the body
    /// for the skeleton and costs the user their scroll position — the same
    /// mistake the two-tier refresh RULE documents for `MediaLibraryScreen`.
    /// A session someone else opens has no other way of reaching this screen:
    /// Jellyfin sends group updates over the socket only to a group's own
    /// members, so a non-member is told nothing at all.
    func refreshLiveRow(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        await loadActiveSessions(userId: userId, appState: appState, generation: loadGeneration)
    }

    // MARK: - « Reprendre ici » (spec 2026-10-24)

    /// What this user is watching on ANOTHER of their devices, keyed by item
    /// id — matched against `resumeItems` by the screen. Empty when the Pro
    /// gate says no (`allowsElsewhere`), so a free user sees Home unchanged.
    var elsewhere: [String: ElsewherePlayback] = [:]
    /// The Pro gate (`ProFeatureAccess.allows(.resumeHere)`), wired by
    /// `HomeScreen` before the first load. `false` by default so tests and
    /// previews never reach the entitlement singletons.
    @ObservationIgnored var allowsElsewhere: @MainActor () -> Bool = { false }
    /// Sessions just handed off (`sessionId|itemId` → when): the source takes
    /// a moment to stop and to report it, so without this the pill
    /// would come back on the next poll for a film already playing here.
    @ObservationIgnored private var handedOff: [String: Date] = [:]
    private static let handOffMemory: TimeInterval = 60

    /// One probe through the « Lire sur… » query, at every Home load (pull to
    /// refresh included), on the screen's 20 s poll, on arriving on Accueil and
    /// on coming back to the foreground. UNCACHED: the 30 s cache made a pull
    /// to refresh show a stale answer (user report 2026-10-25), and the request
    /// is one small JSON while Accueil is on screen. A failure keeps what is
    /// on screen.
    func refreshElsewhere(using appState: AppState) async {
        guard allowsElsewhere(), let userId = appState.currentUserId else {
            if !elsewhere.isEmpty { elsewhere = [:] }
            return
        }
        let generation = loadGeneration
        guard let sessions = try? await appState.apiClient.getControllableSessions(userId: userId, cached: false),
              isCurrent(generation) else { return }
        let now = Date()
        handedOff = handedOff.filter { now.timeIntervalSince($0.value) < Self.handOffMemory }
        let fresh = ElsewherePlayback.resolve(
            sessions: sessions, currentUserId: userId,
            excludingDeviceId: KeychainService.getOrCreateDeviceID(), now: now
        ).filter { handedOff["\($0.value.sessionId)|\($0.key)"] == nil }
        // Equality-guarded: the poll runs every 20 s and tvOS pulls focus off
        // a card whose row is invalidated (see `loadActiveSessions`).
        if fresh != elsewhere { elsewhere = fresh }
        // The pill rides a « Reprendre » card, and Jellyfin lists a film there
        // only past 5 % of it: one started elsewhere moments ago had no card
        // until the next Home load (integration report 2026-10-25, OBS-1).
        // Re-read that row — only while such a film is missing from it.
        let resumeIds = Set(resumeItems.compactMap(\.id))
        if fresh.keys.contains(where: { !resumeIds.contains($0) }) {
            await refreshResume(using: appState)
        }
    }

    /// A playback here has ended: the hand-off memory has done its job (it
    /// only covers the moments the source takes to stop). Kept, it hid for
    /// up to 60 s a film taken BACK by the other device — the round trip
    /// phone → TV → phone left the TV without its pill for ~40 s (user test
    /// 2026-10-25, YOU-2).
    func forgetHandOffs() {
        handedOff = [:]
    }

    /// The playback is now HERE: tell the source, then stop it. Called by
    /// `PlayLink.onStart`, i.e. once the local player has really opened the
    /// media — never on the tap, so a failed or abandoned open leaves the
    /// source playing. Fire-and-forget — a failure is logged, never shown.
    /// Idempotent per session + item.
    func handOff(_ entry: ElsewherePlayback, using appState: AppState, message: String) {
        let key = "\(entry.sessionId)|\(entry.itemId)"
        guard handedOff[key] == nil else { return }
        handedOff[key] = Date()
        elsewhere[entry.itemId] = nil
        guard entry.canStop else { return }
        let api = appState.apiClient
        Task {
            do {
                // Never an empty header: Jellyfin then sends its own English
                // « Message from Server » (bench, 2026-10-24).
                try await api.sendMessage(sessionId: entry.sessionId, header: "JellyGlass", text: message, timeoutMs: 6000)
            } catch {
                logger.warning("Resume here: message to the source failed: \(error.localizedDescription, privacy: .public)")
            }
            do {
                try await api.stopSession(sessionId: entry.sessionId)
            } catch {
                logger.warning("Resume here: stopping the source failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Fetches active sessions and filters down to ones with a currently-playing item,
    /// excluding the logged-in user (their own "resume" already covers that).
    private func loadActiveSessions(userId: String, appState: AppState, generation: Int) async {
        // Equality-guarded, all three of them: `HomeScreen` re-runs this every
        // 20 s while Accueil is the visible tab, and `@Observable` fires
        // `withMutation` even for an identical value — so an unchanged poll was
        // invalidating the « En direct » row's focusable cards four times a
        // minute on tvOS, where that pulls focus off whatever the user is on.
        // `SessionInfoDto` is `Hashable` and `SyncPlayGroup` is `Equatable`, so
        // the comparison is the server's own answer, not a digest of it.
        // The account is not known yet — the launch's first load runs before
        // `refreshCurrentUser` answers (measured: no policy, not admin). That is
        // « don't know », not « may not see anyone »: ask nothing, write
        // nothing; the next refresh of the row has the answer.
        guard appState.currentUser != nil else { return }
        if currentUserName != appState.currentUser?.name {
            currentUserName = appState.currentUser?.name
        }

        // Two sources, two per-user permissions — neither of them
        // `isAdministrator` any more. `GET /SyncPlay/List` is governed by the
        // server's own SyncPlay policy; `/Sessions`, which hands out every
        // account's current activity, by `canSeeOthers` (see the reasoning
        // there — the administrator gate that used to sit here was Cinemax's
        // own, not a server rule).
        // Both permissions are read HERE, on the main actor, and only the
        // resulting scalars cross into the concurrent closures below —
        // `AppState` is main-actor isolated and cannot be touched from them.
        let policy = appState.currentUser?.policy
        let maySeeOthers = LiveSessionsRow.canSeeOthers(
            isAdministrator: appState.isAdministrator, policy: policy
        )
        let mayJoin = LiveSessionsRow.canJoin(policy?.syncPlayAccess)
        // The permission says whether to ask; the query SHAPE decides whether
        // the server answers with anyone but ourselves — see
        // `sessionsQueryUserId`. Both are decided here, off the same policy.
        let queryUserId = LiveSessionsRow.sessionsQueryUserId(
            isAdministrator: appState.isAdministrator, currentUserId: userId
        )
        let client = appState.apiClient

        // `nil` = the request FAILED (cancelled included), which is not « nobody
        // is watching »: that source keeps what is on screen. `try? … ?? []`
        // turned every failed refresh into an empty row (owner, 2026-11-20).
        async let sessions: [SessionInfoDto]? = {
            guard maySeeOthers else { return [] }
            guard let all = try? await client.getActiveSessions(
                activeWithinSeconds: 60, controllableByUserId: queryUserId
            ) else { return nil }
            let watching = all.filter { $0.nowPlayingItem != nil && ($0.userID ?? "") != userId }
            // What they watch obeys the age cap like every other row. Unread
            // ratings are a failed refresh too: the row stays as it was.
            guard let shown = try? await client.titlesPassingAgeCap(
                watching.compactMap(\.nowPlayingItem), userId: userId
            ) else { return nil }
            return watching.filter { $0.nowPlayingItem.map(shown.contains) ?? false }
        }()

        async let groups: [SyncPlayGroup]? = {
            guard mayJoin else { return [] }
            return try? await client.syncPlayListGroups()
        }()

        // Each source fails on its own: a dead `/Sessions` must not take the
        // groups down with it, and vice versa.
        let freshSessions = await sessions
        let freshGroups = await groups
        guard isCurrent(generation) else { return }
        if let freshSessions, activeSessions != freshSessions { activeSessions = freshSessions }
        if let freshGroups, syncPlayGroups != freshGroups { syncPlayGroups = freshGroups }
    }

    /// Re-fetches only the genre rows — fired from `HomeScreen` when the user
    /// changes their genre selection in Settings (the `home.selectedGenres`
    /// `@AppStorage` flips). Bypasses the `hasLoaded` guard so the change is
    /// reflected live without re-running the whole Home load.
    func reloadGenreRows(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        await loadGenreRows(userId: userId, appState: appState, generation: loadGeneration)
    }

    func setSeasonRow(_ row: SeasonRow?) {
        seasonRowConfig = row
    }

    /// Re-fetches only the season row — the season or its switch changed.
    func refreshSeasonRow(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        await loadSeasonRow(userId: userId, appState: appState, generation: loadGeneration)
    }

    private func loadSeasonRow(userId: String, appState: AppState, generation: Int) async {
        guard let row = seasonRowConfig else {
            if isCurrent(generation) { seasonRowItems = [] }
            return
        }
        let items = (try? await SeasonRowLoader.items(for: row, limit: SeasonRowLoader.rowLimit, userId: userId, appState: appState)) ?? []
        // Two season-row fetches share a generation (a switch toggled while
        // the first load's is in flight): the older one landing last must not
        // overwrite the row the newer config asked for.
        guard isCurrent(generation), seasonRowConfig == row else { return }
        seasonRowItems = items
    }

    private func loadGenreRows(userId: String, appState: AppState, generation: Int) async {
        let allGenres: [String]
        do {
            allGenres = try await appState.apiClient.getGenres(
                userId: userId, includeItemTypes: [.movie, .series]
            )
        } catch {
            if isCurrent(generation) { genreRows = [] }
            return
        }

        // Sort once so Home's row order matches the Settings picker order (both
        // use the same comparator) and stays coherent across launches.
        let sortedGenres = allGenres.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        guard !sortedGenres.isEmpty else {
            if isCurrent(generation) { genreRows = [] }
            return
        }

        // User-configurable: the explicit picks (no cap), or a deterministic
        // default set when unconfigured. Each row's item fetch is still bounded
        // (limit 10) — we bound the fetch, not the number of rows.
        // In season, the season row already shows this genre's newest titles
        // (same query): its genre row would repeat them a few rows down.
        // (A row with a `filter` reads its genres only to sort a keyword's
        // hits: it does not show a genre's newest titles, so every genre row
        // stays.)
        let seasonGenre = seasonRowConfig.flatMap {
            $0.filter != nil ? nil : SeasonRowMatcher.match(candidates: $0.genreCandidates, in: sortedGenres)
        }
        let picked = HomeGenrePreferences.effectiveGenres(available: sortedGenres, in: defaults)
            .filter { $0 != seasonGenre }

        guard !picked.isEmpty else {
            if isCurrent(generation) { genreRows = [] }
            return
        }

        // Fetch items for each picked genre. Since the row count is now
        // user-driven (no cap), bound the fan-out to chunks of 6 so a large
        // selection doesn't fire dozens of concurrent `getItems` at a
        // self-hosted server at once. Order is rebuilt from `picked` afterwards.
        // Distinguish failure (→ retry chip) from empty success (→ drop the row).
        enum FetchResult { case success([BaseItemDto]); case failure }
        let concurrencyLimit = 6
        var results: [String: FetchResult] = [:]
        for start in stride(from: 0, to: picked.count, by: concurrencyLimit) {
            let chunk = picked[start..<min(start + concurrencyLimit, picked.count)]
            await withTaskGroup(of: (String, FetchResult).self) { group in
                for genre in chunk {
                    group.addTask {
                        do {
                            let items = try await Self.fetchGenreItems(
                                genre: genre, userId: userId, appState: appState
                            )
                            return (genre, .success(items))
                        } catch {
                            return (genre, .failure)
                        }
                    }
                }
                for await (genre, result) in group {
                    results[genre] = result
                }
            }
        }

        guard isCurrent(generation) else { return }
        genreRows = picked.compactMap { genre in
            switch results[genre] {
            case .success(let items) where !items.isEmpty:
                return GenreRow(genre: genre, state: .items(items))
            case .failure:
                return GenreRow(genre: genre, state: .failed)
            default:
                return nil
            }
        }
    }

    /// Re-fetches a single genre after the user taps its retry chip.
    /// Updates `genreRows` in place so only the affected row re-renders.
    /// The index is deliberately re-resolved by genre AFTER the await, in both
    /// the success and the failure path: `genreRows` can shrink or be replaced
    /// wholesale while the fetch is in flight (a pull-to-refresh runs
    /// `loadGenreRows`, a Settings genre-selection change runs
    /// `reloadGenreRows`, another retry chip can remove a row), and reusing the
    /// pre-await index crashes with `Fatal error: Index out of range` or writes
    /// into the wrong row. A nil lookup means the row is gone — the superseding
    /// load owns the state, so bail silently.
    func retryGenre(_ genre: String, using appState: AppState) async {
        guard let userId = appState.currentUserId,
              genreRows.contains(where: { $0.genre == genre }) else { return }
        let generation = loadGeneration
        do {
            let items = try await Self.fetchGenreItems(genre: genre, userId: userId, appState: appState)
            guard isCurrent(generation) else { return }
            guard let index = genreRows.firstIndex(where: { $0.genre == genre }) else { return }
            if items.isEmpty {
                genreRows.remove(at: index)
            } else {
                genreRows[index].state = .items(items)
            }
        } catch {
            guard isCurrent(generation),
                  let index = genreRows.firstIndex(where: { $0.genre == genre }) else { return }
            genreRows[index].state = .failed
        }
    }

    nonisolated private static func fetchGenreItems(
        genre: String, userId: String, appState: AppState
    ) async throws -> [BaseItemDto] {
        let response = try await appState.apiClient.getItems(
            userId: userId,
            parentId: nil,
            includeItemTypes: [.movie, .series],
            sortBy: [.dateCreated],
            sortOrder: [.descending],
            genres: [genre],
            isFavorite: nil,
            filters: nil,
            limit: 10,
            startIndex: nil,
            // Only `.items` is read, and this runs once per genre row — up to 8
            // COUNT queries per Home load before this.
            enableTotalRecordCount: false,
            // Genre rows are cards; the hero never comes from them (P8).
            fieldSet: .card
        )
        return response.items
    }
}
