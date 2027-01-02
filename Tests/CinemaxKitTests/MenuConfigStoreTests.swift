import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

/// `MenuConfigStore` persists through `UserDefaults.standard` under the
/// `SettingsKey.menu*` keys, so the suite is `.serialized` and every test
/// starts by wiping those keys — no leakage between tests or store instances.
///
/// Menu state is per-server: nothing persists until a profile is activated, so
/// every test goes through `makeStore()` (which activates a single test server)
/// or activates explicitly when it needs more than one.
@MainActor
@Suite("MenuConfigStore", .serialized)
struct MenuConfigStoreTests {

    /// Default server id used by `makeStore()`.
    private static let testServer = "server-1"

    /// Removes every persisted menu key so each test starts from factory state.
    private func clearMenuDefaults() {
        let defaults = UserDefaults.standard
        for key in [
            SettingsKey.menuProfiles,
            SettingsKey.menuMode,
            SettingsKey.menuCustomKind,
            SettingsKey.menuContentTypeEntries,
            SettingsKey.menuLibraryEntries,
            SettingsKey.menuCachedViews
        ] {
            defaults.removeObject(forKey: key)
        }
    }

    /// A store with one server's profile activated — the shape every screen
    /// sees at runtime (`AppNavigation` activates before the tab bar renders).
    private func makeStore(_ serverId: String = MenuConfigStoreTests.testServer) -> MenuConfigStore {
        let created = MenuConfigStore(capacity: 5)
        created.activate(serverId: serverId, knownServerIds: [serverId])
        return created
    }

    /// The profile dictionary as it sits on disk.
    private func persistedProfiles() -> [String: MenuProfile] {
        guard let data = UserDefaults.standard.data(forKey: SettingsKey.menuProfiles),
              let decoded = try? JSONDecoder().decode([String: MenuProfile].self, from: data)
        else { return [:] }
        return decoded
    }

    /// Writes a profile dictionary straight to disk, simulating what a previous
    /// launch left behind.
    private func seedProfiles(_ profiles: [String: MenuProfile]) {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: SettingsKey.menuProfiles)
    }

    private func makeView(id: String, name: String) -> BaseItemDto {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = name
        // collectionType left nil — treated as video-bearing ("Mixed"/"Other").
        return dto
    }

    // MARK: - Cap

    @Test("enabling a 6th tab returns .refusedCapReached and mutates nothing")
    func sixthTabRefused() {
        clearMenuDefaults()
        let store = makeStore()
        let seeded: [MenuEntry] = [
            .init(id: MenuEntry.homeID, enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "a"), enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "b"), enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "c"), enabled: true),
            .init(id: MenuEntry.settingsID, enabled: true),
            .init(id: MenuEntry.searchID, enabled: false)
        ]
        store.libraryEntries = seeded
        store.setCustomKind(.library) // entries non-empty → not repopulated
        let persistedBefore = persistedProfiles()

        let result = store.toggle(MenuEntry.searchID)

        #expect(result == .refusedCapReached)
        #expect(store.libraryEntries == seeded)
        // A refused toggle must not persist anything either — the stored
        // profile is byte-for-byte what `setCustomKind` left behind.
        #expect(persistedProfiles() == persistedBefore)

        // Cap is count-based, not sticky: freeing a slot lets the 6th in.
        #expect(store.toggle(MenuEntry.libraryID(viewId: "a")) == .disabled)
        #expect(store.toggle(MenuEntry.searchID) == .enabled)
    }

    // MARK: - Mandatory entries

    @Test("toggling the mandatory Settings entry is a silent no-op")
    func mandatoryToggleNoChange() {
        clearMenuDefaults()
        let store = makeStore()
        let before = store.contentTypeEntries

        #expect(store.toggle(MenuEntry.settingsID) == .noChange)
        #expect(store.contentTypeEntries == before)
    }

    // MARK: - Persistence round-trips

    @Test("move() persists and round-trips through a fresh store instance")
    func moveRoundTrips() {
        clearMenuDefaults()
        let store = makeStore()
        // Defaults: [home, movies, series, search, settings].
        // Moving offset 0 to toOffset 3 lands "home" before the element
        // originally at index 3 → [movies, series, home, search, settings].
        // The hidden « TV » entry (Live TV unavailable) keeps its place
        // before Search: offsets are those of the VISIBLE list.
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)

        let expected = [
            MenuEntry.libraryHubID, MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.homeID,
            MenuEntry.liveTvID, MenuEntry.searchID, MenuEntry.settingsID
        ]
        #expect(store.contentTypeEntries.map(\.id) == expected)

        let fresh = makeStore()
        #expect(fresh.contentTypeEntries.map(\.id) == expected)
    }

    @Test("toggle persists the enabled flag across store instances")
    func togglePersists() {
        clearMenuDefaults()
        let store = makeStore()

        #expect(store.toggle(MenuEntry.moviesID) == .disabled)

        let fresh = makeStore()
        #expect(fresh.contentTypeEntries.first { $0.id == MenuEntry.moviesID }?.enabled == false)
    }

    // MARK: - Library merge (via refreshAvailableViews — mergeLibraryEntries is private)

    @Test("refreshAvailableViews preserves order/flags, adds new views, drops removed ones")
    func refreshMergesLibraryEntries() async {
        clearMenuDefaults()
        let api = MockAPIClient()
        // Server now has B (already known) and C (new); A vanished.
        api.stubbedUserViews = [makeView(id: "B", name: "Films"), makeView(id: "C", name: "Docs")]

        let store = makeStore()
        store.attach(apiClient: api, userId: "user1")
        store.libraryEntries = [
            .init(id: MenuEntry.homeID, enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "A"), enabled: true),  // removed on server
            .init(id: MenuEntry.libraryID(viewId: "B"), enabled: false), // user disabled it
            .init(id: MenuEntry.searchID, enabled: true),
            .init(id: MenuEntry.settingsID, enabled: true)
        ]
        store.setCustomKind(.library)

        await store.refreshAvailableViews()

        #expect(store.lastFetchError == nil)
        #expect(store.availableViews.map(\.id) == ["B", "C"])

        let expectedIDs = [
            MenuEntry.homeID,
            MenuEntry.libraryID(viewId: "B"),
            MenuEntry.liveTvID, // ensured by the merge, disabled, before Search
            MenuEntry.searchID,
            MenuEntry.libraryID(viewId: "C"), // new views insert before settings
            MenuEntry.settingsID
        ]
        #expect(store.libraryEntries.map(\.id) == expectedIDs)
        // User's disabled flag on B survives the merge.
        #expect(store.libraryEntries.first { $0.id == MenuEntry.libraryID(viewId: "B") }?.enabled == false)
        // New view C defaults to enabled because slots remain under the cap.
        #expect(store.libraryEntries.first { $0.id == MenuEntry.libraryID(viewId: "C") }?.enabled == true)

        // Merge result + view cache both round-trip through persistence.
        let fresh = makeStore()
        #expect(fresh.libraryEntries.map(\.id) == expectedIDs)
        #expect(fresh.availableViews.map(\.id) == ["B", "C"])
    }

    // MARK: - Resolution

    @Test("resolvedTabs: default mode yields the canonical 5 tabs")
    func resolvedDefault() {
        clearMenuDefaults()
        let store = makeStore()

        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    @Test("resolvedTabs: custom content-type mode honors enabled flags; default mode ignores them")
    func resolvedCustomContentType() {
        clearMenuDefaults()
        let store = makeStore()
        store.setMode(.custom)

        #expect(store.toggle(MenuEntry.moviesID) == .disabled)
        #expect(store.resolvedTabs.map(\.id) == ["home", "tvShows", "search", "settings"])

        // Back to default → canonical 5 regardless of custom entry state.
        store.setMode(.default)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    // MARK: - Resolution memoization (recompute-in-mutators)

    // `resolvedTabs` is a memoized stored cache recomputed at the end of every
    // mutator that changes an input (mode / customKind / entry arrays /
    // availableViews). These tests lock in that every mutation category keeps
    // the cache in sync — a missed `recomputeResolvedTabs()` call in any
    // mutator would surface here as a stale bar.

    @Test("resolvedTabs: setMode flips the cached array between default and custom")
    func resolvedTabsReflectsModeFlip() {
        clearMenuDefaults()
        let store = makeStore()
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])

        // Disable movies in the custom entries while still in default mode —
        // default mode ignores custom entries, so the cache must not change yet.
        #expect(store.toggle(MenuEntry.moviesID) == .disabled)
        #expect(store.resolvedTabs.contains { $0.id == "movies" })

        // Flipping to custom now surfaces the disabled state.
        store.setMode(.custom)
        #expect(!store.resolvedTabs.contains { $0.id == "movies" })

        // Back to default → canonical 5 regardless of custom entry state.
        store.setMode(.default)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    @Test("resolvedTabs: setCustomKind switches the cached set between content-type and library")
    func resolvedTabsReflectsKindFlip() {
        clearMenuDefaults()
        let store = makeStore()
        store.setMode(.custom)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])

        // Seed a library view + entries, then flip the kind — setCustomKind
        // recomputes the cache off the freshly-seeded state.
        store.availableViews = [LibraryView(id: "v1", name: "Ciné", collectionType: "movies")]
        store.libraryEntries = [
            .init(id: MenuEntry.homeID, enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "v1"), enabled: true),
            .init(id: MenuEntry.settingsID, enabled: true)
        ]
        store.setCustomKind(.library)
        #expect(store.resolvedTabs.map(\.id) == ["home", MenuEntry.libraryID(viewId: "v1"), "settings"])

        // Flip back to content-type → built-in tabs again.
        store.setCustomKind(.contentType)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    @Test("resolvedTabs: toggling a content-type entry updates the cache immediately")
    func resolvedTabsReflectsEntryToggle() {
        clearMenuDefaults()
        let store = makeStore()
        store.setMode(.custom)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])

        #expect(store.toggle(MenuEntry.seriesID) == .disabled)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "search", "settings"])

        #expect(store.toggle(MenuEntry.seriesID) == .enabled)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    @Test("resolvedTabs: reordering entries (move + moveBy) reorders the cache")
    func resolvedTabsReflectsReorder() {
        clearMenuDefaults()
        let store = makeStore()
        store.setMode(.custom)

        // move offset 0 → 3: [movies, series, home, search, settings]
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.resolvedTabs.map(\.id) == ["movies", "tvShows", "home", "search", "settings"])

        // moveBy swaps neighbors: home (index 2) up one → [movies, home, series, …]
        store.moveBy(MenuEntry.homeID, delta: -1)
        #expect(store.resolvedTabs.map(\.id) == ["movies", "home", "tvShows", "search", "settings"])
    }

    @Test("resolvedTabs: refreshAvailableViews surfaces new library tabs and is idempotent for unchanged views")
    func resolvedTabsReflectsRefreshAndIsIdempotent() async {
        clearMenuDefaults()
        let api = MockAPIClient()
        api.stubbedUserViews = [makeView(id: "B", name: "Films")]

        let store = makeStore()
        store.attach(apiClient: api, userId: "user1")
        store.setMode(.custom)
        store.setCustomKind(.library)

        await store.refreshAvailableViews()
        #expect(store.resolvedTabs.contains { $0.id == MenuEntry.libraryID(viewId: "B") })

        // Idempotent: a repeat refresh with the SAME views leaves the cache
        // byte-identical (mirrors the existing availableViews/libraryEntries
        // equality guards — no spurious re-resolution).
        let snapshot = store.resolvedTabs
        await store.refreshAvailableViews()
        #expect(store.resolvedTabs == snapshot)

        // A changed view set updates the cache.
        api.stubbedUserViews = [makeView(id: "B", name: "Films"), makeView(id: "C", name: "Docs")]
        await store.refreshAvailableViews()
        #expect(store.resolvedTabs != snapshot)
        #expect(store.resolvedTabs.contains { $0.id == MenuEntry.libraryID(viewId: "C") })
    }

    @Test("resolvedTabs: reset restores the canonical 5 tabs")
    func resolvedTabsReflectsReset() {
        clearMenuDefaults()
        let store = makeStore()
        store.setMode(.custom)
        #expect(store.toggle(MenuEntry.moviesID) == .disabled)
        #expect(!store.resolvedTabs.contains { $0.id == "movies" })

        store.reset()
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    @Test("resolvedTabs: library mode maps views to tabs and skips ids without a cached view")
    func resolvedLibraryMode() {
        clearMenuDefaults()
        let store = makeStore()
        store.availableViews = [LibraryView(id: "v1", name: "Ciné", collectionType: "movies")]
        store.libraryEntries = [
            .init(id: MenuEntry.homeID, enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "v1"), enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "ghost"), enabled: true), // no matching view
            .init(id: MenuEntry.settingsID, enabled: true)
        ]
        store.setMode(.custom)
        store.setCustomKind(.library)

        let tabs = store.resolvedTabs
        #expect(tabs.map(\.id) == ["home", MenuEntry.libraryID(viewId: "v1"), "settings"])

        let libTab = tabs.first { $0.id == MenuEntry.libraryID(viewId: "v1") }
        #expect(libTab?.title == "Ciné")
        #expect(libTab?.titleKey == nil)
        #expect(libTab?.destination == .libraryView(id: "v1", name: "Ciné", kind: .movie))
    }

    // MARK: - Empty-resolution fallback (post-login black screen)

    // `MainTabView` renders whatever `resolvedTabs` holds; an empty array means
    // a `TabView` with zero tabs — a fully black screen with no recovery path.
    // The real-world trigger: switching to a server whose profile is
    // `.custom + .library` but whose views have never been fetched (fresh
    // login, offline launch). The store must therefore NEVER publish an empty
    // list — it falls back to the canonical default 5.

    /// custom + library with nothing cached — a profile whose server hasn't
    /// answered `getUserViews` yet. Resolution comes up empty and MUST fall
    /// back rather than publish zero tabs.
    private var emptyLibraryProfile: MenuProfile {
        MenuProfile(
            mode: .custom,
            customKind: .library,
            contentTypeEntries: MenuConfigStore.defaultContentTypeEntries,
            libraryEntries: [],
            availableViews: []
        )
    }

    @Test("resolvedTabs: switching INTO an empty library profile falls back to the default 5, never empty")
    func resolvedTabsNeverEmptyInLibraryMode() {
        clearMenuDefaults()
        // These two tests persist the custom+library+empty combo — the exact
        // state that used to black-screen the app. Leaving it behind makes the
        // NEXT test run's live test-host boot into it, so scrub on exit.
        defer { clearMenuDefaults() }
        seedProfiles(["B": emptyLibraryProfile])
        let store = makeStore("A")
        store.activate(serverId: "B", knownServerIds: ["A", "B"])

        #expect(!store.resolvedTabs.isEmpty)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    @Test("resolvedTabs: a fresh store restoring an empty library profile still resolves tabs")
    func resolvedTabsNeverEmptyAfterRestore() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        seedProfiles([MenuConfigStoreTests.testServer: emptyLibraryProfile])

        let fresh = makeStore()
        #expect(!fresh.resolvedTabs.isEmpty)
        #expect(fresh.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
    }

    // MARK: - Per-server profiles

    // Menu state is stored per registered server (`ServerEntry.id`). Switching
    // servers swaps the whole profile in; it must never bleed one server's
    // arrangement onto another, and must never destroy the one being left.

    @Test("each server keeps its own mode, order and enabled flags, across switches and launches")
    func contentTypeProfilesAreIsolatedPerServer() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        let known: Set<String> = ["A", "B"]

        let store = MenuConfigStore(capacity: 5)
        store.activate(serverId: "A", knownServerIds: known)
        store.setMode(.custom)
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.toggle(MenuEntry.moviesID) == .disabled)
        let orderA = store.contentTypeEntries
        #expect(orderA.map(\.id) == [
            MenuEntry.libraryHubID, MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.homeID,
            MenuEntry.liveTvID, MenuEntry.searchID, MenuEntry.settingsID
        ])

        // B has never been configured → factory defaults, not A's menu.
        store.activate(serverId: "B", knownServerIds: known)
        #expect(store.mode == .default)
        #expect(store.contentTypeEntries
            == MenuTabPolicy.ensureLibraryHubEntry(
                MenuTabPolicy.ensureLiveTvEntry(MenuConfigStore.defaultContentTypeEntries), hubOn: false))

        // Back to A → exactly what the user left there.
        store.activate(serverId: "A", knownServerIds: known)
        #expect(store.mode == .custom)
        #expect(store.contentTypeEntries == orderA)

        // …and it survives a relaunch.
        let fresh = MenuConfigStore(capacity: 5)
        fresh.activate(serverId: "A", knownServerIds: known)
        #expect(fresh.mode == .custom)
        #expect(fresh.contentTypeEntries == orderA)
        fresh.activate(serverId: "B", knownServerIds: known)
        #expect(fresh.mode == .default)
    }

    @Test("switching servers preserves each server's library arrangement")
    func libraryArrangementSurvivesServerSwitch() async {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        let api = MockAPIClient()
        let known: Set<String> = ["A", "B"]
        let a1 = MenuEntry.libraryID(viewId: "a1")
        let a2 = MenuEntry.libraryID(viewId: "a2")

        // Server A: two libraries; the user reorders them and drops Search.
        api.stubbedUserViews = [makeView(id: "a1", name: "Films A"), makeView(id: "a2", name: "Séries A")]
        let store = MenuConfigStore(capacity: 5)
        store.activate(serverId: "A", knownServerIds: known)
        store.attach(apiClient: api, userId: "user")
        store.setMode(.custom)
        store.setCustomKind(.library)
        await store.refreshAvailableViews()
        store.moveBy(a2, delta: -1)
        #expect(store.toggle(MenuEntry.searchID) == .disabled)

        let arrangementA = store.libraryEntries
        #expect(arrangementA.map(\.id) == [
            MenuEntry.homeID, MenuEntry.liveTvID, MenuEntry.searchID, a2, a1, MenuEntry.settingsID
        ])
        #expect(arrangementA.first { $0.id == MenuEntry.searchID }?.enabled == false)

        // Server B: its own libraries, none of A's.
        api.stubbedUserViews = [makeView(id: "b1", name: "Films B")]
        store.activate(serverId: "B", knownServerIds: known)
        store.setMode(.custom)
        store.setCustomKind(.library)
        await store.refreshAvailableViews()
        #expect(store.availableViews.map(\.id) == ["b1"])
        #expect(!store.libraryEntries.contains { $0.id == a1 || $0.id == a2 })

        // Back to A — the whole arrangement is intact, cached views included.
        api.stubbedUserViews = [makeView(id: "a1", name: "Films A"), makeView(id: "a2", name: "Séries A")]
        store.activate(serverId: "A", knownServerIds: known)
        #expect(store.availableViews.map(\.id) == ["a1", "a2"])
        #expect(store.libraryEntries == arrangementA)
        #expect(store.resolvedTabs.map(\.id) == [MenuEntry.homeID, a2, a1, MenuEntry.settingsID])
    }

    @Test("the first activated server inherits the legacy global menu keys, and only it")
    func legacyKeysSeedTheFirstProfileOnly() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        // Exactly what a pre-update install left behind.
        let legacyEntries: [MenuEntry] = [
            .init(id: MenuEntry.homeID, enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "v1"), enabled: true),
            .init(id: MenuEntry.settingsID, enabled: true)
        ]
        let legacyViews = [LibraryView(id: "v1", name: "Ciné", collectionType: "movies")]
        let defaults = UserDefaults.standard
        defaults.set("custom", forKey: SettingsKey.menuMode)
        defaults.set("library", forKey: SettingsKey.menuCustomKind)
        if let data = try? JSONEncoder().encode(legacyEntries) {
            defaults.set(data, forKey: SettingsKey.menuLibraryEntries)
        }
        if let data = try? JSONEncoder().encode(legacyViews) {
            defaults.set(data, forKey: SettingsKey.menuCachedViews)
        }

        let store = MenuConfigStore(capacity: 5)
        store.activate(serverId: "A", knownServerIds: ["A", "B"])
        #expect(store.mode == .custom)
        #expect(store.customKind == .library)
        #expect(store.libraryEntries == MenuTabPolicy.ensureLiveTvEntry(legacyEntries))
        #expect(store.availableViews == legacyViews)
        #expect(store.resolvedTabs.map(\.id) == [
            MenuEntry.homeID, MenuEntry.libraryID(viewId: "v1"), MenuEntry.settingsID
        ])
        // The seed is written, so it survives without the legacy keys.
        #expect(persistedProfiles()["A"]?.libraryEntries == legacyEntries)

        // One-shot: a second server starts clean instead of re-consuming them.
        store.activate(serverId: "B", knownServerIds: ["A", "B"])
        #expect(store.mode == .default)
        #expect(store.libraryEntries.isEmpty)
    }

    // MARK: - No active profile (registry unavailable)

    /// `activeProfileId` stays nil whenever the registry can't say which server
    /// we are on: `migrateToMultiServerIfNeeded` returns early when its Keychain
    /// write throws, so `getActiveServerId()` is nil while the legacy mirror
    /// still restores a session. The user is signed in and the menu editor is
    /// reachable, but per-server profiles have nothing to key on. The store must
    /// then degrade to EXACTLY its pre-profiles behaviour — read *and* write the
    /// legacy global keys — so a menu is never shown wrong nor silently lost.

    @Test("with no active profile, the store shows the legacy global menu, not factory defaults")
    func noActiveProfileReadsLegacyKeys() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        let legacyEntries: [MenuEntry] = [
            .init(id: MenuEntry.homeID, enabled: true),
            .init(id: MenuEntry.libraryID(viewId: "v1"), enabled: true),
            .init(id: MenuEntry.settingsID, enabled: true)
        ]
        let defaults = UserDefaults.standard
        defaults.set("custom", forKey: SettingsKey.menuMode)
        defaults.set("library", forKey: SettingsKey.menuCustomKind)
        if let data = try? JSONEncoder().encode(legacyEntries) {
            defaults.set(data, forKey: SettingsKey.menuLibraryEntries)
        }

        // No `activate(...)`: the registry never resolved an active server.
        let store = MenuConfigStore(capacity: 5)

        #expect(store.activeProfileId == nil)
        #expect(store.mode == .custom, "the user's own menu must show, not the factory default")
        #expect(store.customKind == .library)
        #expect(store.libraryEntries == MenuTabPolicy.ensureLiveTvEntry(legacyEntries))
    }

    @Test("with no active profile, an edit survives a relaunch and is adopted on the next activation")
    func noActiveProfileWritesLegacyKeys() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }

        let store = MenuConfigStore(capacity: 5)
        #expect(store.activeProfileId == nil)
        store.setMode(.custom)
        #expect(store.toggle(MenuEntry.moviesID) == .disabled)

        // Relaunch, registry still unavailable: the edit must still be there.
        let relaunched = MenuConfigStore(capacity: 5)
        #expect(relaunched.mode == .custom, "a menu edit must never be silently lost")
        #expect(relaunched.contentTypeEntries.first { $0.id == MenuEntry.moviesID }?.enabled == false)

        // Registry recovers: the first activated server adopts the edit.
        relaunched.activate(serverId: "A", knownServerIds: ["A"])
        #expect(relaunched.mode == .custom)
        #expect(persistedProfiles()["A"]?.contentTypeEntries
            .first { $0.id == MenuEntry.moviesID }?.enabled == false)
    }

    @Test("activate drops the profiles of servers that are no longer registered")
    func pruneRemovesOrphanProfiles() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        seedProfiles(["A": MenuProfile.factoryDefault, "gone": emptyLibraryProfile])

        let store = MenuConfigStore(capacity: 5)
        store.activate(serverId: "A", knownServerIds: ["A"])

        #expect(persistedProfiles().keys.sorted() == ["A"])
        #expect(store.activeProfileId == "A")
    }

    @Test("activate prunes nothing when the registry snapshot is empty")
    func pruneSkippedWithEmptyRegistry() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        seedProfiles(["A": MenuProfile.factoryDefault, "B": emptyLibraryProfile])

        let store = MenuConfigStore(capacity: 5)
        store.activate(serverId: "A", knownServerIds: [])

        #expect(persistedProfiles().keys.sorted() == ["A", "B"])
        #expect(store.activeProfileId == "A")
    }

    @Test("activate(nil) keeps the loaded profile, prunes nothing, and re-activating is a no-op")
    func activateNoOps() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        seedProfiles(["B": emptyLibraryProfile])

        let store = MenuConfigStore(capacity: 5)
        store.activate(serverId: "A", knownServerIds: ["A", "B"])
        store.setMode(.custom)
        #expect(store.toggle(MenuEntry.moviesID) == .disabled)
        let entries = store.contentTypeEntries
        let tabs = store.resolvedTabs

        // Logout: no active server. The menu must not blank out, and B's
        // profile must not be collected just because it isn't the target.
        store.activate(serverId: nil, knownServerIds: ["A"])
        #expect(store.activeProfileId == "A")
        #expect(store.contentTypeEntries == entries)
        #expect(store.resolvedTabs == tabs)
        #expect(persistedProfiles()["B"] != nil)

        // Re-activating the same server (cold launch fires `.task` AND the
        // observer) changes nothing.
        store.activate(serverId: "A", knownServerIds: ["A", "B"])
        #expect(store.contentTypeEntries == entries)
        #expect(store.resolvedTabs == tabs)
    }

    // MARK: - Per-account profiles (multi-account)

    @Test("Un compte prend son propre profil, semé une fois depuis celui de son serveur")
    func accountProfileSeededFromServer() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        seedProfiles(["S1": emptyLibraryProfile])

        let store = MenuConfigStore(capacity: 5)
        store.activate(accountKey: "S1|A", serverId: "S1", knownProfileIds: ["S1", "S1|A", "S1|B"])
        #expect(store.activeProfileId == "S1|A")
        #expect(store.mode == emptyLibraryProfile.mode)
        #expect(persistedProfiles()["S1|A"] != nil)

        // A's own edit stays A's: B, seeded from the server, does not get it.
        store.setMode(.default)
        store.activate(accountKey: "S1|B", serverId: "S1", knownProfileIds: ["S1", "S1|A", "S1|B"])
        #expect(store.mode == emptyLibraryProfile.mode)
        store.activate(accountKey: "S1|A", serverId: "S1", knownProfileIds: ["S1", "S1|A", "S1|B"])
        #expect(store.mode == .default)
    }

    @Test("Le profil d'un compte retiré est élagué")
    func accountProfilePruned() {
        clearMenuDefaults()
        defer { clearMenuDefaults() }
        seedProfiles(["S1|A": MenuProfile.factoryDefault, "S1|gone": emptyLibraryProfile])

        let store = MenuConfigStore(capacity: 5)
        store.activate(accountKey: "S1|A", serverId: "S1", knownProfileIds: ["S1", "S1|A"])
        #expect(persistedProfiles().keys.sorted() == ["S1|A"])
    }

    // MARK: - LibraryView filtering

    @Test("LibraryView.isVideoLibrary excludes non-video collection types, keeps nil/mixed")
    func isVideoLibrary() {
        #expect(LibraryView(id: "1", name: "Films", collectionType: "movies").isVideoLibrary)
        #expect(LibraryView(id: "2", name: "Mixed", collectionType: nil).isVideoLibrary)
        #expect(!LibraryView(id: "3", name: "Musique", collectionType: "music").isVideoLibrary)
        #expect(!LibraryView(id: "5", name: "Photos", collectionType: "photos").isVideoLibrary)
        // Collections (boxsets) and playlists carry video content and ARE
        // surfaced — they route to the folder-browse screen, not the flat grid.
        #expect(LibraryView(id: "4", name: "Coffrets", collectionType: "boxsets").isVideoLibrary)
        #expect(LibraryView(id: "6", name: "Listes", collectionType: "playlists").isVideoLibrary)
    }
}

// MARK: - Menu with Live TV

/// Records `resolvedTabs` publications (an `onChange` fires synchronously on
/// the mutating main thread).
private final class TabPublications: @unchecked Sendable {
    var count = 0
}

/// « TV » in the bar (`MenuTabPolicy`, `MenuConfigStore.setLiveTvAvailable`).
/// Nested in `MenuConfigStoreTests` so it inherits `.serialized`: the stores
/// below persist through the same `UserDefaults.standard` menu keys.
extension MenuConfigStoreTests {
    @MainActor
    @Suite("Menu with Live TV")
    struct LiveTvMenuTests {
        private static let canonical = [
            MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID,
            MenuEntry.searchID, MenuEntry.settingsID
        ]
        private static let canonicalTabs = ["home", "movies", "tvShows", "search", "settings"]

        private func clearMenuDefaults() {
            for key in [
                SettingsKey.menuProfiles, SettingsKey.menuMode, SettingsKey.menuCustomKind,
                SettingsKey.menuContentTypeEntries, SettingsKey.menuLibraryEntries,
                SettingsKey.menuCachedViews
            ] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        private func makeStore(capacity: Int) -> MenuConfigStore {
            let store = MenuConfigStore(capacity: capacity)
            store.activate(serverId: "server-tv", knownServerIds: ["server-tv"])
            return store
        }

        /// Number of `resolvedTabs` publications `mutate` causes.
        private func publications(of store: MenuConfigStore, _ mutate: () -> Void) -> Int {
            let seen = TabPublications()
            withObservationTracking { _ = store.resolvedTabs } onChange: { seen.count += 1 }
            mutate()
            return seen.count
        }

        // MARK: Pure policy

        @Test("capacity is the platform's: 6 on Apple TV, 5 on iPhone and iPad (owner 30/11)")
        func capacityByIdiom() {
            #expect(MenuTabPolicy.capacity(isTV: true) == 6)
            #expect(MenuTabPolicy.capacity(isTV: false) == 5)
            #if os(tvOS)
            #expect(MenuTabPolicy.isTV)
            #else
            #expect(!MenuTabPolicy.isTV)
            #endif
        }

        @Test("iPad (capacity 5, R6): the default bar never gains « TV »; the custom menu offers it off, a 6th is refused")
        func iPadKeepsFiveTabs() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let store = makeStore(capacity: MenuTabPolicy.capacity(isTV: false))
            store.setLiveTvAvailable(true)
            #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: true, capacity: store.capacity, liveTvCapped: false) == Self.canonical)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)

            store.setMode(.custom)
            #expect(store.editableEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false,
                    "offered, off by default")
            #expect(store.toggle(MenuEntry.liveTvID) == .refusedCapReached)
            #expect(store.enableLimit(for: MenuEntry.liveTvID) == 5, "the cap toast says « Maximum 5 »")

            // One tab off, « TV » on: it shows.
            #expect(store.toggle(MenuEntry.seriesID) == .disabled)
            #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
            #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "livetv", "search", "settings"])
        }

        @Test("default ids: « TV » after « Séries » only when available AND there is a 6th slot")
        func defaultIDs() {
            #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: true, capacity: 6, liveTvCapped: false) == [
                MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID,
                MenuEntry.liveTvID, MenuEntry.searchID, MenuEntry.settingsID
            ])
            #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: true, capacity: 5, liveTvCapped: false) == Self.canonical)
            #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: false, capacity: 6, liveTvCapped: false) == Self.canonical)
        }

        @Test("ensureLiveTvEntry inserts « TV » DISABLED before Search, leaves a present one alone")
        func ensureEntry() {
            let ensured = MenuTabPolicy.ensureLiveTvEntry(MenuConfigStore.defaultContentTypeEntries)
            #expect(ensured.map(\.id) == [
                MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID,
                MenuEntry.liveTvID, MenuEntry.searchID, MenuEntry.settingsID
            ])
            #expect(ensured.first { $0.id == MenuEntry.liveTvID }?.enabled == false)

            // Already there — enabled and moved first by the user: untouched.
            let arranged = [MenuEntry(id: MenuEntry.liveTvID, enabled: true)]
                + MenuConfigStore.defaultContentTypeEntries
            #expect(MenuTabPolicy.ensureLiveTvEntry(arranged) == arranged)

            // No Search: before Settings. An empty (never populated) list stays empty.
            let noSearch: [MenuEntry] = [.init(id: MenuEntry.homeID, enabled: true),
                                         .init(id: MenuEntry.settingsID, enabled: true)]
            #expect(MenuTabPolicy.ensureLiveTvEntry(noSearch).map(\.id)
                == [MenuEntry.homeID, MenuEntry.liveTvID, MenuEntry.settingsID])
            #expect(MenuTabPolicy.ensureLiveTvEntry([]).isEmpty)
        }

        /// Rewritten for spec § 9 (lot 5): « hidden » is capped, or off AND
        /// unavailable — an enabled « TV » while unavailable is a request, and counts.
        @Test("enabledCount: a hidden « TV » (capped, or off and unavailable) counts for nothing; a requested one counts")
        func enabledCountIgnoresHidden() {
            let tvOn = MenuConfigStore.defaultContentTypeEntries
                + [MenuEntry(id: MenuEntry.liveTvID, enabled: true)]
            let tvOff = MenuConfigStore.defaultContentTypeEntries
                + [MenuEntry(id: MenuEntry.liveTvID, enabled: false)]
            func count(_ entries: [MenuEntry], available: Bool, capped: Bool) -> Int {
                MenuTabPolicy.enabledCount(entries, hidden: MenuTabPolicy.hiddenEntryIDs(
                    in: entries, kind: .library, libraryHub: false, liveTvAvailable: available, liveTvCapped: capped))
            }
            #expect(count(tvOn, available: true, capped: false) == 6)
            #expect(count(tvOn, available: false, capped: false) == 6, "a requested « TV » holds its slot")
            #expect(count(tvOn, available: false, capped: true) == 5)
            #expect(count(tvOn, available: true, capped: true) == 5)
            #expect(count(tvOff, available: false, capped: false) == 5)
            #expect(MenuTabPolicy.hiddenEntryIDs(in: tvOff, kind: .library, libraryHub: false,
                                                 liveTvAvailable: false, liveTvCapped: false) == [MenuEntry.liveTvID])
            #expect(MenuTabPolicy.hiddenEntryIDs(in: tvOn, kind: .library, libraryHub: false,
                                                 liveTvAvailable: false, liveTvCapped: false).isEmpty)
        }

        @Test("selection repair: Home, else the first tab; unchanged while still listed")
        func selectionRepair() {
            #expect(MenuTabPolicy.selection(after: "livetv", in: ["home", "movies", "search", "settings"]) == "home")
            #expect(MenuTabPolicy.selection(after: "livetv", in: ["movies", "search", "settings"]) == "movies")
            #expect(MenuTabPolicy.selection(after: "movies", in: ["home", "movies", "settings"]) == "movies")
        }

        // MARK: Store

        @Test("default bar on a 6-slot device gains « TV » 4th while available; one publish per real change")
        func defaultBarFollowsAvailability() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let store = makeStore(capacity: 6)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)

            #expect(publications(of: store) { store.setLiveTvAvailable(true) } == 1)
            #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "livetv", "search", "settings"])
            let tv = store.resolvedTabs.first { $0.id == "livetv" }
            #expect(tv?.destination == .liveTv)
            #expect(tv?.icon == "antenna.radiowaves.left.and.right")
            #expect(tv?.titleKey == "tab.liveTV")

            // The same value again publishes nothing.
            #expect(publications(of: store) { store.setLiveTvAvailable(true) } == 0)

            store.setLiveTvAvailable(false)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
        }

        @Test("default bar on a 5-slot device (iPhone) keeps its five tabs")
        func iPhoneDefaultBarKeepsFive() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let store = makeStore(capacity: 5)
            store.setLiveTvAvailable(true)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
        }

        @Test("a customised menu never switches « TV » on by itself, even with a free slot (R2)")
        func customMenuNeverGainsTV() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let store = makeStore(capacity: 6)
            store.setMode(.custom)
            store.setLiveTvAvailable(true)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
            #expect(store.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)

            // Switched on by the user → a tab.
            #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
            #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "livetv", "search", "settings"])
        }

        /// A store on its own defaults (the rewritten tests below never touch `.standard`).
        private func makeIsolatedStore(capacity: Int) -> MenuConfigStore {
            let store = MenuConfigStore(capacity: capacity, defaults: .isolatedForTesting())
            store.activate(serverId: "server-tv", knownServerIds: ["server-tv"])
            return store
        }

        /// Rewritten for spec § 9 (lot 5) — was `enabledTvHiddenWhileUnavailable`
        /// (« an enabled « TV » is dropped while unavailable »).
        @Test("a requested « TV » stays in the bar while Live TV is unavailable; availability mutates no entry")
        func requestedTvStaysWhileUnavailable() {
            let store = makeIsolatedStore(capacity: 6)
            store.setMode(.custom)
            store.setLiveTvAvailable(true)
            #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
            let entries = store.contentTypeEntries

            store.setLiveTvAvailable(false)
            #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "livetv", "search", "settings"])
            #expect(store.editableEntries.contains { $0.id == MenuEntry.liveTvID }, "its editor row stays")
            #expect(store.contentTypeEntries == entries, "availability mutates no stored entry")

            store.setLiveTvAvailable(true)
            #expect(store.resolvedTabs.contains { $0.id == "livetv" })
        }

        /// Rewritten for spec § 9 (lot 5) — was `capIgnoresHiddenTV` (« a hidden
        /// « TV » eats no slot », which freed the slot of an unavailable one).
        @Test("cap: a requested « TV » holds its slot while unavailable; a capped one frees it")
        func capCountsARequestedTv() {
            let store = makeIsolatedStore(capacity: 5)
            store.setMode(.custom)
            store.setLiveTvAvailable(true)
            #expect(store.toggle(MenuEntry.moviesID) == .disabled)
            #expect(store.toggle(MenuEntry.liveTvID) == .enabled)   // 5 enabled
            #expect(store.toggle(MenuEntry.moviesID) == .refusedCapReached)

            // Unavailable: « TV » is still asked for, so it keeps its slot.
            store.setLiveTvAvailable(false)
            #expect(store.toggle(MenuEntry.moviesID) == .refusedCapReached)
            #expect(store.resolvedTabs.map(\.id) == ["home", "tvShows", "livetv", "search", "settings"])

            // Capped: « TV » is hidden, so Films gets its slot back.
            store.setLiveTvCapped(true)
            #expect(store.toggle(MenuEntry.moviesID) == .enabled)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)

            // Uncapped: « TV » would be the 6th tab on a 5-slot bar → left out,
            // the bar never resolves more than its capacity through it.
            store.setLiveTvCapped(false)
            store.setLiveTvAvailable(true)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
        }

        @Test("reorder while « TV » is hidden: offsets are the visible list's, « TV » keeps its place")
        func reorderAroundHiddenTV() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let store = makeStore(capacity: 5)
            store.setMode(.custom)
            #expect(store.editableEntries.map(\.id) == Self.canonical)

            // Visible [home, movies, series, search, settings]: Search up past Series.
            store.moveBy(MenuEntry.searchID, delta: -1)
            #expect(store.contentTypeEntries.map(\.id) == [
                MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.moviesID, MenuEntry.searchID,
                MenuEntry.liveTvID, MenuEntry.seriesID, MenuEntry.settingsID
            ])
            // iOS drag: Settings (visible index 4) to the top.
            store.move(fromOffsets: IndexSet(integer: 4), toOffset: 0)
            #expect(store.editableEntries.map(\.id) == [
                MenuEntry.settingsID, MenuEntry.homeID, MenuEntry.moviesID,
                MenuEntry.searchID, MenuEntry.seriesID
            ])
            #expect(store.contentTypeEntries.map(\.id) == [
                MenuEntry.settingsID, MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.moviesID,
                MenuEntry.searchID, MenuEntry.liveTvID, MenuEntry.seriesID
            ])

            // Available: the row is offered.
            store.setLiveTvAvailable(true)
            #expect(store.editableEntries.contains { $0.id == MenuEntry.liveTvID })
        }

        @Test("reset and every profile load carry the « TV » entry, disabled")
        func resetAndLoadEnsureEntry() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            // A profile saved before « TV » existed.
            let old = MenuProfile(mode: .custom, customKind: .contentType,
                                  contentTypeEntries: MenuConfigStore.defaultContentTypeEntries,
                                  libraryEntries: [], availableViews: [])
            if let data = try? JSONEncoder().encode(["server-tv": old]) {
                UserDefaults.standard.set(data, forKey: SettingsKey.menuProfiles)
            }
            let store = makeStore(capacity: 6)
            #expect(store.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)

            store.reset()
            #expect(store.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)
            #expect(store.libraryEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)
        }

        @Test("the cap applied at a load never switches an entry off to make room for « TV »")
        func loadCapIgnoresTV() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            // The five on, « TV » on too — reachable when the user filled the
            // slot « TV » left while it was hidden.
            let stored: [MenuEntry] = [
                .init(id: MenuEntry.homeID, enabled: true),
                .init(id: MenuEntry.moviesID, enabled: true),
                .init(id: MenuEntry.seriesID, enabled: true),
                .init(id: MenuEntry.liveTvID, enabled: true),
                .init(id: MenuEntry.searchID, enabled: true),
                .init(id: MenuEntry.settingsID, enabled: true)
            ]
            let profile = MenuProfile(mode: .custom, customKind: .contentType,
                                      contentTypeEntries: stored, libraryEntries: [], availableViews: [])
            if let data = try? JSONEncoder().encode(["server-tv": profile]) {
                UserDefaults.standard.set(data, forKey: SettingsKey.menuProfiles)
            }

            // Live TV already known when the profile loads (launch timing).
            let store = MenuConfigStore(capacity: 5)
            store.setLiveTvAvailable(true)
            store.activate(serverId: "server-tv", knownServerIds: ["server-tv"])

            #expect(store.contentTypeEntries == [
                .init(id: MenuEntry.homeID, enabled: true),
                .init(id: MenuEntry.libraryHubID, enabled: false),
                .init(id: MenuEntry.moviesID, enabled: true),
                .init(id: MenuEntry.seriesID, enabled: true),
                .init(id: MenuEntry.liveTvID, enabled: true),
                .init(id: MenuEntry.searchID, enabled: true),
                .init(id: MenuEntry.settingsID, enabled: true)
            ], "no entry switched off by the load")
            // …and the bar still holds its capacity: « TV » is the one left out.
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
        }

        @Test("the never-empty fallback of a customised menu never adds « TV » (R2)")
        func customFallbackWithoutTV() {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            // custom + library with nothing stored yet (a legacy seed without
            // the library key) — the resolution is empty and falls back.
            let profile = MenuProfile(mode: .custom, customKind: .library,
                                      contentTypeEntries: MenuConfigStore.defaultContentTypeEntries,
                                      libraryEntries: [], availableViews: [])
            if let data = try? JSONEncoder().encode(["server-tv": profile]) {
                UserDefaults.standard.set(data, forKey: SettingsKey.menuProfiles)
            }
            let store = makeStore(capacity: 6)
            store.setLiveTvAvailable(true)
            #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
        }

        @Test("library mode: a Live TV view is never a library tab; the built-in entry resolves to .liveTv")
        func libraryModeUsesBuiltInEntry() async {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let api = MockAPIClient()
            var tvView = BaseItemDto()
            tvView.id = "tvview"
            tvView.name = "TV en direct"
            tvView.collectionType = .livetv
            var films = BaseItemDto()
            films.id = "films"
            films.name = "Films"
            api.stubbedUserViews = [tvView, films]

            let store = makeStore(capacity: 6)
            store.attach(apiClient: api, userId: "user-tv")
            store.setMode(.custom)
            store.setCustomKind(.library)
            await store.refreshAvailableViews()

            #expect(!store.libraryEntries.contains { $0.id == MenuEntry.libraryID(viewId: "tvview") })
            #expect(store.libraryEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)

            store.setLiveTvAvailable(true)
            #expect(!store.resolvedTabs.contains { $0.id == "livetv" }, "R2: not switched on by itself")
            #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
            #expect(store.resolvedTabs.first { $0.id == "livetv" }?.destination == .liveTv)
        }

        // MARK: The 6th slot is « TV »'s alone (review I1, owner's ruling 29/11)

        private static func view(_ id: String) -> BaseItemDto {
            var dto = BaseItemDto()
            dto.id = id
            dto.name = id
            return dto
        }

        private static func lib(_ id: String) -> String { MenuEntry.libraryID(viewId: id) }

        /// Rewritten for spec § 9 (lot 5): a shown « TV » is enabled and not
        /// capped — availability no longer decides it.
        @Test("enableLimit: « TV » may take the whole bar, any other entry keeps 5 plus a shown « TV »'s slot")
        func enableLimitPolicy() {
            #expect(MenuTabPolicy.otherEntriesCap(capacity: 6) == 5)
            #expect(MenuTabPolicy.otherEntriesCap(capacity: 5) == 5)
            let tvOff = MenuConfigStore.defaultContentTypeEntries
                + [MenuEntry(id: MenuEntry.liveTvID, enabled: false)]
            let tvOn = MenuConfigStore.defaultContentTypeEntries
                + [MenuEntry(id: MenuEntry.liveTvID, enabled: true)]
            let other = Self.lib("x")
            #expect(MenuTabPolicy.enableLimit(for: MenuEntry.liveTvID, in: tvOff, liveTvCapped: false, capacity: 6) == 6)
            #expect(MenuTabPolicy.enableLimit(for: MenuEntry.liveTvID, in: tvOff, liveTvCapped: false, capacity: 5) == 5)
            #expect(MenuTabPolicy.enableLimit(for: other, in: tvOff, liveTvCapped: false, capacity: 6) == 5)
            #expect(MenuTabPolicy.enableLimit(for: other, in: tvOn, liveTvCapped: false, capacity: 6) == 6)
            // An enabled « TV » that is hidden (capped) holds no slot.
            #expect(MenuTabPolicy.enableLimit(for: other, in: tvOn, liveTvCapped: true, capacity: 6) == 5)
            // An iPhone never goes past its five.
            #expect(MenuTabPolicy.enableLimit(for: other, in: tvOn, liveTvCapped: false, capacity: 5) == 5)
        }

        private struct NoLiveTvOutcome: Equatable {
            var libraryDefaults: [MenuEntry]
            var sixthToggle: MenuConfigStore.ToggleResult
            var toastLimit: Int
            var afterNewLibrary: [MenuEntry]
            var tabs: [String]
        }

        /// Library defaults, a manual 6th toggle, then a library added on the
        /// server — on a server WITHOUT Live TV.
        private func noLiveTvOutcome(capacity: Int) async -> NoLiveTvOutcome {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let api = MockAPIClient()
            api.stubbedUserViews = ["v1", "v2", "v3"].map(Self.view)
            let store = makeStore(capacity: capacity)
            store.attach(apiClient: api, userId: "user-tv")
            await store.refreshAvailableViews()
            store.reset()   // library defaults built from the three views
            let defaults = store.libraryEntries
            store.setMode(.custom)
            store.setCustomKind(.library)
            let sixth = store.toggle(Self.lib("v3"))
            let limit = store.enableLimit(for: Self.lib("v3"))
            api.stubbedUserViews = ["v1", "v2", "v3", "v4"].map(Self.view)
            await store.refreshAvailableViews()
            return NoLiveTvOutcome(libraryDefaults: defaults, sixthToggle: sixth, toastLimit: limit,
                                   afterNewLibrary: store.libraryEntries,
                                   tabs: store.resolvedTabs.map(\.id))
        }

        @Test("without Live TV, a 6-slot bar behaves exactly as a 5-slot one: defaults, a new library, a 6th toggle")
        func noLiveTvSixSlotsMatchFive() async {
            let five = await noLiveTvOutcome(capacity: 5)
            let six = await noLiveTvOutcome(capacity: 6)
            #expect(six == five)
            // …and that is the pre-Live-TV menu: two libraries on, the rest off.
            #expect(six.libraryDefaults.filter(\.enabled).map(\.id) == [
                MenuEntry.homeID, Self.lib("v1"), Self.lib("v2"), MenuEntry.searchID, MenuEntry.settingsID
            ])
            #expect(six.sixthToggle == .refusedCapReached)
            #expect(six.toastLimit == 5)
            #expect(six.afterNewLibrary.first { $0.id == Self.lib("v4") }?.enabled == false)
            #expect(six.tabs.count == 5)
        }

        @Test("with Live TV on a 6-slot bar, « TV » may be the 6th and nothing else")
        func onlyTvTakesTheSixthSlot() async {
            clearMenuDefaults()
            defer { clearMenuDefaults() }
            let api = MockAPIClient()
            api.stubbedUserViews = ["v1", "v2", "v3"].map(Self.view)
            let store = makeStore(capacity: 6)
            store.attach(apiClient: api, userId: "user-tv")
            store.setLiveTvAvailable(true)
            await store.refreshAvailableViews()
            store.reset()
            store.setMode(.custom)
            store.setCustomKind(.library)
            #expect(store.libraryEntries.filter(\.enabled).count == 5, "library defaults keep 5 with Live TV too")

            // Five on: a library is refused, « TV » joins as the 6th.
            #expect(store.toggle(Self.lib("v3")) == .refusedCapReached)
            #expect(store.enableLimit(for: Self.lib("v3")) == 5)
            #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
            #expect(store.resolvedTabs.count == 6)
            #expect(store.toggle(Self.lib("v3")) == .refusedCapReached)
            #expect(store.enableLimit(for: Self.lib("v3")) == 6)

            // A library added on the server with the bar full joins disabled.
            api.stubbedUserViews = ["v1", "v2", "v3", "v4"].map(Self.view)
            await store.refreshAvailableViews()
            #expect(store.libraryEntries.first { $0.id == Self.lib("v4") }?.enabled == false)

            // « TV » on and four others: the 5th other fits (5 others + « TV »).
            #expect(store.toggle(Self.lib("v2")) == .disabled)
            #expect(store.toggle(Self.lib("v3")) == .enabled)
            #expect(store.resolvedTabs.count == 6)

            // « TV » off: back to five, the 6th slot is not anyone else's.
            #expect(store.toggle(MenuEntry.liveTvID) == .disabled)
            #expect(store.toggle(Self.lib("v4")) == .refusedCapReached)
            #expect(store.resolvedTabs.count == 5)
        }
    }
}

// MARK: - Settings categories

/// Verrouille la structure du landing Réglages après la réorganisation
/// (Lecture promue au 1er niveau) : l'ordre de déclaration = l'ordre
/// d'affichage, et `.playback` doit rester visible sur les deux plateformes
/// pour tout utilisateur — ni admin-gated, ni platform-gated. Depuis le
/// 2026-10-22 (lot A) : une seule catégorie Administration, et Debug en
/// dernier, montrée hors App Store (`showsDebug(environment:isDebugBuild:)`).
@Suite("SettingsCategory")
struct SettingsCategoryTests {
    @Test("le landing non-admin résout les 5 catégories canoniques puis Debug, dans l'ordre, sur les deux plateformes")
    @MainActor func nonAdminOrder() {
        let expected: [SettingsCategory] = [.appearance, .interface, .playback, .account, .server, .debug]
        #expect(SettingsCategory.visibleCases(isAdmin: false, isTVOS: false, showsDebug: true, showsRequests: false, showsLiveTV: false) == expected)
        #expect(SettingsCategory.visibleCases(isAdmin: false, isTVOS: true, showsDebug: true, showsRequests: false, showsLiveTV: false) == expected)
        // « Demandes » (Seerr) sits right after « Compte », on BOTH platforms.
        let withRequests: [SettingsCategory] = [.appearance, .interface, .playback, .account, .requests, .server, .debug]
        #expect(SettingsCategory.visibleCases(isAdmin: false, isTVOS: false, showsDebug: true, showsRequests: true, showsLiveTV: false) == withRequests)
        #expect(SettingsCategory.visibleCases(isAdmin: false, isTVOS: true, showsDebug: true, showsRequests: true, showsLiveTV: false) == withRequests)
    }

    @Test("l'admin iOS ajoute UNE catégorie Administration, avant Debug ; tvOS ne la montre jamais, mais garde « Demandes »")
    @MainActor func adminGating() {
        #expect(SettingsCategory.visibleCases(isAdmin: true, isTVOS: false, showsDebug: true, showsRequests: false, showsLiveTV: false)
                == [.appearance, .interface, .playback, .account, .server, .administration, .debug])
        #expect(SettingsCategory.visibleCases(isAdmin: true, isTVOS: true, showsDebug: true, showsRequests: false, showsLiveTV: false)
                == [.appearance, .interface, .playback, .account, .server, .debug])
        // The Requests category carries admin rows on tvOS too (its
        // configuration) — a deliberate exception to « no admin on tvOS ».
        #expect(SettingsCategory.visibleCases(isAdmin: true, isTVOS: false, showsDebug: true, showsRequests: true, showsLiveTV: false)
                == [.appearance, .interface, .playback, .account, .requests, .server, .administration, .debug])
        #expect(SettingsCategory.visibleCases(isAdmin: true, isTVOS: true, showsDebug: true, showsRequests: true, showsLiveTV: false)
                == [.appearance, .interface, .playback, .account, .requests, .server, .debug])
    }

    @Test("Debug est la DERNIÈRE ligne quand elle est montrée, et absente sinon, quels que soient admin et plateforme")
    @MainActor func debugLastOrAbsent() {
        for isTVOS in [false, true] {
            for isAdmin in [false, true] {
                for showsRequests in [false, true] {
                    let shown = SettingsCategory.visibleCases(isAdmin: isAdmin, isTVOS: isTVOS, showsDebug: true,
                                                              showsRequests: showsRequests, showsLiveTV: false)
                    #expect(shown.last == .debug)
                    let hidden = SettingsCategory.visibleCases(isAdmin: isAdmin, isTVOS: isTVOS, showsDebug: false,
                                                               showsRequests: showsRequests, showsLiveTV: false)
                    #expect(!hidden.contains(.debug))
                    #expect(hidden == shown.filter { $0 != .debug })
                    #expect(shown.contains(.requests) == showsRequests)
                }
            }
        }
    }

    /// Toujours visible dans une build Debug (Xcode : elle ne demande jamais
    /// l'`AppTransaction`, et un vieil enregistrement `.production` du
    /// Trousseau ne doit pas la cacher) ; ailleurs, seulement quand l'App
    /// Store a CONFIRMÉ un environnement de test (TestFlight = sandbox).
    /// Inconnu ⇒ cachée : une installation App Store hors ligne au premier
    /// lancement ne doit jamais l'afficher.
    @Test("Debug : toujours en build Debug ; en Release seulement si l'environnement confirmé n'est pas la production")
    func debugVisibilityByEnvironment() {
        #expect(SettingsCategory.showsDebug(environment: nil, isDebugBuild: true))
        #expect(SettingsCategory.showsDebug(environment: .production, isDebugBuild: true))
        #expect(SettingsCategory.showsDebug(environment: .sandbox, isDebugBuild: false))
        #expect(SettingsCategory.showsDebug(environment: .xcode, isDebugBuild: false))
        #expect(!SettingsCategory.showsDebug(environment: nil, isDebugBuild: false))
        #expect(!SettingsCategory.showsDebug(environment: .production, isDebugBuild: false))
    }

    @Test("l'ancienne catégorie « Admin avancée » ne se décode plus : une valeur brute retombe sur nil, jamais un plantage")
    func advancedAdminRawValueFallsBack() {
        #expect(SettingsCategory(rawValue: "advancedAdmin") == nil)
        #expect(SettingsCategory(rawValue: "administration") == .administration)
        #expect(SettingsCategory(rawValue: "debug") == .debug)
    }

    @Test("« Votre niveau » n'est jamais une ligne de la liste : on l'ouvre par la pastille de l'en-tête")
    @MainActor func proNeverListed() {
        for isTVOS in [false, true] {
            for isAdmin in [false, true] {
                for showsDebug in [false, true] {
                    #expect(!SettingsCategory.visibleCases(isAdmin: isAdmin, isTVOS: isTVOS, showsDebug: showsDebug,
                                                           showsRequests: true, showsLiveTV: false).contains(.pro))
                }
            }
        }
    }

    @Test("La page Pro ne se montre qu'une fois le Pro lancé, ou un palier Debug choisi")
    func proEntryVisibility() {
        #expect(ProFeatureGate.showsProEntry(proLaunched: true, override: .automatic))
        #expect(!ProFeatureGate.showsProEntry(proLaunched: false, override: .automatic))
        for forced in ProTierOverride.allCases where forced != .automatic {
            #expect(ProFeatureGate.showsProEntry(proLaunched: false, override: forced))
        }
    }

    /// Lot B: the Administration row is a Settings entry behind the Pro gate —
    /// shown to a free admin with a lock, its tap opening the Pro sheet. Seerr
    /// (2026-11-07): « Demandes » is the second, same shape.
    @Test("Seules les catégories Administration et Demandes sont des fonctions Pro")
    func onlyAdministrationAndRequestsArePro() {
        let expected: [SettingsCategory: ProFeatureID] = [.administration: .administration, .requests: .requests]
        for category in SettingsCategory.allCases {
            #expect(category.proFeature == expected[category], "\(category)")
        }
    }

    /// Admin-only rows of « Demandes » are gated INSIDE the page: the
    /// category itself must not be `isAdminOnly`, which would drop it on tvOS.
    @Test("« Demandes » n'est pas une catégorie réservée aux admins")
    func requestsIsNotAdminOnly() {
        #expect(!SettingsCategory.requests.isAdminOnly)
    }

    @Test("le hub Interface expose exactement les quatre sous-pages écran, dans l'ordre")
    func interfaceSubPages() {
        #expect(InterfaceSubcategory.allCases == [.menu, .homePage, .library, .detailPage])
    }

    /// Live TV (plan Task 9): « TV en direct » sits right after « Lecture »
    /// on both platforms when the caller shows it (`LiveTvSettingsVisibility`),
    /// is absent otherwise, and is neither admin-only nor a Pro entry — its
    /// door to « Sources et guide » is not behind the Pro gate.
    @Test("« TV en direct » suit « Lecture » sur les deux plateformes quand elle est montrée, absente sinon")
    @MainActor func liveTVRightAfterPlayback() {
        for isTVOS in [false, true] {
            for isAdmin in [false, true] {
                for showsRequests in [false, true] {
                    let shown = SettingsCategory.visibleCases(isAdmin: isAdmin, isTVOS: isTVOS, showsDebug: true,
                                                              showsRequests: showsRequests, showsLiveTV: true)
                    let playback = shown.firstIndex(of: .playback)
                    #expect(playback.map { shown[$0 + 1] } == .liveTV)
                    let hidden = SettingsCategory.visibleCases(isAdmin: isAdmin, isTVOS: isTVOS, showsDebug: true,
                                                               showsRequests: showsRequests, showsLiveTV: false)
                    #expect(!hidden.contains(.liveTV))
                    #expect(hidden == shown.filter { $0 != .liveTV })
                }
            }
        }
        #expect(SettingsCategory.visibleCases(isAdmin: false, isTVOS: true, showsDebug: false, showsRequests: false,
                                              showsLiveTV: true)
                == [.appearance, .interface, .playback, .liveTV, .account, .server])
        #expect(!SettingsCategory.liveTV.isAdminOnly)
        #expect(SettingsCategory.liveTV.proFeature == nil)
        #expect(SettingsCategory.liveTV.icon == "antenna.radiowaves.left.and.right")
    }
}

// MARK: - Menu with library hub

/// The « Bibliothèque » hub tab: its flag and open rubrique (`MenuProfile`,
/// per account), the built-in `library` entry, and the hidden entries every
/// count, cap, move and resolution skips (`MenuTabPolicy`, `MenuConfigStore`).
/// Every store runs on its own `UserDefaults.isolatedForTesting()`: nothing
/// here touches `.standard`, so the suite needs no serialisation.
@MainActor
@Suite("Menu with library hub")
struct LibraryHubMenuTests {
    private static let canonical = [
        MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID,
        MenuEntry.searchID, MenuEntry.settingsID
    ]
    private static let canonicalTabs = ["home", "movies", "tvShows", "search", "settings"]

    /// A profile exactly as a build before the hub wrote it: no `libraryHub`,
    /// no `libraryHubRubrique`.
    private static let preFeatureJSON = """
    {"s1":{"mode":"custom","customKind":"contentType","contentTypeEntries":[\
    {"id":"home","enabled":true},{"id":"movies","enabled":true},{"id":"series","enabled":true},\
    {"id":"search","enabled":true},{"id":"settings","enabled":true}],\
    "libraryEntries":[],"availableViews":[]}}
    """

    private static func entry(_ id: String, _ enabled: Bool = true) -> MenuEntry {
        MenuEntry(id: id, enabled: enabled)
    }

    private func makeStore(capacity: Int = 5, defaults: UserDefaults = .isolatedForTesting(),
                           server: String = "s") -> MenuConfigStore {
        let store = MenuConfigStore(capacity: capacity, defaults: defaults)
        store.activate(serverId: server, knownServerIds: [server])
        return store
    }

    private func persisted(_ defaults: UserDefaults) -> [String: MenuProfile] {
        guard let data = defaults.data(forKey: SettingsKey.menuProfiles),
              let decoded = try? JSONDecoder().decode([String: MenuProfile].self, from: data)
        else { return [:] }
        return decoded
    }

    /// Number of `resolvedTabs` publications `mutate` causes.
    private func publications(of store: MenuConfigStore, _ mutate: () -> Void) -> Int {
        let seen = TabPublications()
        withObservationTracking { _ = store.resolvedTabs } onChange: { seen.count += 1 }
        mutate()
        return seen.count
    }

    // MARK: Old profiles

    @Test("a profile saved before the hub decodes: hub off, no rubrique")
    func oldProfileJSONDecodes() throws {
        let decoded = try JSONDecoder().decode([String: MenuProfile].self, from: Data(Self.preFeatureJSON.utf8))
        let profile = try #require(decoded["s1"])
        #expect(profile.libraryHub == false)
        #expect(profile.libraryHubRubrique == nil)
        #expect(profile.mode == .custom)
        #expect(profile.contentTypeEntries.map(\.id) == Self.canonical)
    }

    @Test("loading an old profile keeps every enabled entry; `library` is added, off; the bar is unchanged")
    func oldProfileLoadKeepsEveryEnabledEntry() {
        let defaults = UserDefaults.isolatedForTesting()
        defaults.set(Data(Self.preFeatureJSON.utf8), forKey: SettingsKey.menuProfiles)
        let store = MenuConfigStore(capacity: 5, defaults: defaults)
        store.activate(serverId: "s1", knownServerIds: ["s1"])

        for id in Self.canonical {
            #expect(store.contentTypeEntries.first { $0.id == id }?.enabled == true, "\(id) still on")
        }
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.libraryHubID }?.enabled == false)
        #expect(store.libraryHub == false)
        #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
    }

    // MARK: Pure policy

    @Test("default ids with the hub: Accueil, Bibliothèque, [TV on a 6-slot bar], Recherche, Réglages")
    func defaultBarWithHub() {
        let hub = [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.searchID, MenuEntry.settingsID]
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: false, capacity: 5, libraryHub: true, liveTvCapped: false) == hub)
        // iPhone / iPad: no « TV » by itself, even with the slot the hub frees.
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: true, capacity: 5, libraryHub: true, liveTvCapped: false) == hub)
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: true, capacity: 6, libraryHub: true, liveTvCapped: false) == [
            MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.liveTvID, MenuEntry.searchID, MenuEntry.settingsID
        ])
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: false, capacity: 6, libraryHub: true, liveTvCapped: false) == hub)

        // Hub off: unchanged.
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: true, capacity: 5, liveTvCapped: false) == Self.canonical)
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: false, capacity: 6, liveTvCapped: false) == Self.canonical)
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: true, capacity: 6, libraryHub: false, liveTvCapped: false) == [
            MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID,
            MenuEntry.liveTvID, MenuEntry.searchID, MenuEntry.settingsID
        ])
    }

    @Test("placeLibraryHubEntry: where the first of Films / Séries was, on if either was; ensure leaves a present one")
    func placeLibraryHubEntry() {
        let mixed = [Self.entry(MenuEntry.homeID), Self.entry(MenuEntry.moviesID, false),
                     Self.entry(MenuEntry.seriesID), Self.entry(MenuEntry.searchID), Self.entry(MenuEntry.settingsID)]
        let placed = MenuTabPolicy.placeLibraryHubEntry(mixed)
        #expect(placed.map(\.id) == [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.moviesID,
                                     MenuEntry.seriesID, MenuEntry.searchID, MenuEntry.settingsID])
        #expect(placed[1].enabled)
        #expect(Array(placed.dropFirst(2)) == Array(mixed.dropFirst()), "Films and Séries untouched")

        // Both off → the hub entry is off.
        let bothOff = mixed.map { $0.id == MenuEntry.seriesID ? Self.entry($0.id, false) : $0 }
        #expect(MenuTabPolicy.placeLibraryHubEntry(bothOff)[1] == Self.entry(MenuEntry.libraryHubID, false))

        // No Films / Séries → before Search.
        let noMedia = [Self.entry(MenuEntry.homeID), Self.entry(MenuEntry.searchID), Self.entry(MenuEntry.settingsID)]
        #expect(MenuTabPolicy.placeLibraryHubEntry(noMedia).map(\.id)
            == [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.searchID, MenuEntry.settingsID])

        // An existing `library` is moved, never duplicated.
        let elsewhere = [Self.entry(MenuEntry.homeID), Self.entry(MenuEntry.moviesID), Self.entry(MenuEntry.seriesID),
                         Self.entry(MenuEntry.searchID), Self.entry(MenuEntry.libraryHubID, false),
                         Self.entry(MenuEntry.settingsID)]
        let moved = MenuTabPolicy.placeLibraryHubEntry(elsewhere)
        #expect(moved.map(\.id) == [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.moviesID,
                                    MenuEntry.seriesID, MenuEntry.searchID, MenuEntry.settingsID])
        #expect(moved.filter { $0.id == MenuEntry.libraryHubID }.count == 1)
        #expect(moved[1].enabled, "re-derived from Films / Séries")

        #expect(MenuTabPolicy.placeLibraryHubEntry([]).isEmpty)

        // ensure: a present one stays where it is, as it is.
        #expect(MenuTabPolicy.ensureLibraryHubEntry(elsewhere, hubOn: true) == elsewhere)
        // Missing: placed — DISABLED when the hub is off.
        let canonical = MenuConfigStore.defaultContentTypeEntries
        let off = MenuTabPolicy.ensureLibraryHubEntry(canonical, hubOn: false)
        #expect(off.map(\.id) == [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.moviesID,
                                  MenuEntry.seriesID, MenuEntry.searchID, MenuEntry.settingsID])
        #expect(off[1].enabled == false)
        #expect(MenuTabPolicy.ensureLibraryHubEntry(canonical, hubOn: true)[1].enabled)
        #expect(MenuTabPolicy.ensureLibraryHubEntry([], hubOn: false).isEmpty)
    }

    @Test("hiddenEntryIDs: the hub hides Films + Séries, no hub hides `library`, « TV » while unavailable")
    func hiddenEntryIDs() {
        let entries = MenuTabPolicy.ensureLibraryHubEntry(
            MenuTabPolicy.ensureLiveTvEntry(MenuConfigStore.defaultContentTypeEntries), hubOn: false)
        let hubOn = MenuTabPolicy.hiddenEntryIDs(in: entries, kind: .contentType, libraryHub: true, liveTvAvailable: true, liveTvCapped: false)
        #expect(hubOn == [MenuEntry.moviesID, MenuEntry.seriesID])
        #expect(!hubOn.contains(MenuEntry.libraryHubID))
        #expect(MenuTabPolicy.hiddenEntryIDs(in: entries, kind: .contentType, libraryHub: false, liveTvAvailable: true, liveTvCapped: false)
            == [MenuEntry.libraryHubID])
        #expect(MenuTabPolicy.hiddenEntryIDs(in: entries, kind: .contentType, libraryHub: true, liveTvAvailable: false, liveTvCapped: false)
            == [MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.liveTvID])
        #expect(MenuTabPolicy.hiddenEntryIDs(in: entries, kind: .contentType, libraryHub: false, liveTvAvailable: false, liveTvCapped: false)
            == [MenuEntry.libraryHubID, MenuEntry.liveTvID])

        // Library kind: the hub never applies.
        let libraries = [Self.entry(MenuEntry.homeID), Self.entry(MenuEntry.libraryID(viewId: "x")),
                         Self.entry(MenuEntry.liveTvID, false), Self.entry(MenuEntry.searchID),
                         Self.entry(MenuEntry.settingsID)]
        for hub in [false, true] {
            #expect(MenuTabPolicy.hiddenEntryIDs(in: libraries, kind: .library, libraryHub: hub, liveTvAvailable: true, liveTvCapped: false)
                .isEmpty)
            #expect(MenuTabPolicy.hiddenEntryIDs(in: libraries, kind: .library, libraryHub: hub, liveTvAvailable: false, liveTvCapped: false)
                == [MenuEntry.liveTvID])
            let hubIDs: Set<String> = [MenuEntry.libraryHubID, MenuEntry.moviesID, MenuEntry.seriesID]
            #expect(MenuTabPolicy.hiddenEntryIDs(in: entries, kind: .library, libraryHub: hub, liveTvAvailable: true, liveTvCapped: false)
                .isDisjoint(with: hubIDs))
        }

        // enabledCount skips the hidden ones. (Rewritten in lot 5: the old
        // `enabledCount(_:liveTvAvailable:)` form is gone — an enabled « TV » is
        // hidden only when capped.)
        let all = entries.map { Self.entry($0.id) }
        #expect(MenuTabPolicy.enabledCount(all, hidden: [MenuEntry.moviesID, MenuEntry.seriesID]) == 5)
        #expect(MenuTabPolicy.enabledCount(all, hidden: MenuTabPolicy.hiddenEntryIDs(
            in: all, kind: .library, libraryHub: false, liveTvAvailable: false, liveTvCapped: false)) == 7)
        #expect(MenuTabPolicy.enabledCount(all, hidden: MenuTabPolicy.hiddenEntryIDs(
            in: all, kind: .library, libraryHub: false, liveTvAvailable: false, liveTvCapped: true)) == 6)
        // Capped hides « TV » whatever its flag, in both kinds.
        #expect(MenuTabPolicy.hiddenEntryIDs(in: entries, kind: .contentType, libraryHub: false,
                                             liveTvAvailable: true, liveTvCapped: true)
            == [MenuEntry.libraryHubID, MenuEntry.liveTvID])
    }

    @Test("moveVisible / swapVisible: offsets of the visible list; each hidden entry rides in front of the next visible one")
    func moveAndSwapAroundHiddenEntries() {
        let entries = [MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.libraryHubID,
                       MenuEntry.searchID, MenuEntry.settingsID].map { Self.entry($0) }
        let hidden: Set<String> = [MenuEntry.moviesID, MenuEntry.seriesID]

        let moved = MenuTabPolicy.moveVisible(entries, hidden: hidden, fromOffsets: IndexSet(integer: 3), toOffset: 0)
        #expect(moved.map(\.id) == [MenuEntry.settingsID, MenuEntry.homeID, MenuEntry.moviesID,
                                    MenuEntry.seriesID, MenuEntry.libraryHubID, MenuEntry.searchID])

        let swapped = MenuTabPolicy.swapVisible(entries, hidden: hidden, id: MenuEntry.libraryHubID, delta: -1)
        #expect(swapped?.filter { !hidden.contains($0.id) }.map(\.id)
            == [MenuEntry.libraryHubID, MenuEntry.homeID, MenuEntry.searchID, MenuEntry.settingsID])
        #expect(swapped?[1].id == MenuEntry.moviesID, "hidden entries keep their indices")
        #expect(swapped?[2].id == MenuEntry.seriesID)

        // Nothing to swap with, or a hidden id: no move.
        #expect(MenuTabPolicy.swapVisible(entries, hidden: hidden, id: MenuEntry.homeID, delta: -1) == nil)
        #expect(MenuTabPolicy.swapVisible(entries, hidden: hidden, id: MenuEntry.moviesID, delta: 1) == nil)
    }

    // MARK: Store

    @Test("default mode with the hub: four tabs, `library` → .libraryHub; persisted; off → the canonical five")
    func hubOnDefaultMode() {
        let defaults = UserDefaults.isolatedForTesting()
        let store = makeStore(capacity: 5, defaults: defaults)
        store.setLibraryHub(true)
        #expect(store.libraryHub)
        #expect(store.resolvedTabs.map(\.id) == ["home", "library", "search", "settings"])
        let tab = store.resolvedTabs.first { $0.id == "library" }
        #expect(tab?.destination == .libraryHub)
        #expect(tab?.icon == "books.vertical.fill")
        #expect(tab?.titleKey == "tab.library")
        #expect(persisted(defaults)["s"]?.libraryHub == true)

        store.setLibraryHub(false)
        #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
        #expect(persisted(defaults)["s"]?.libraryHub == false)
    }

    @Test("content-type mode: the hub replaces Films + Séries in the editor and the bar; off brings them back as they were")
    func hubInContentTypeMode() {
        let store = makeStore()
        store.setMode(.custom)
        #expect(store.toggle(MenuEntry.seriesID) == .disabled)

        store.setLibraryHub(true)
        #expect(store.editableEntries.map(\.id)
            == [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.searchID, MenuEntry.settingsID])
        #expect(store.editableEntries.first { $0.id == MenuEntry.libraryHubID }?.enabled == true)
        #expect(store.resolvedTabs.map(\.id) == ["home", "library", "search", "settings"])

        store.setLibraryHub(false)
        #expect(store.editableEntries.map(\.id) == Self.canonical)
        #expect(store.editableEntries.first { $0.id == MenuEntry.seriesID }?.enabled == false, "Séries still off")
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "search", "settings"])
    }

    @Test("switching the hub off disables the stored `library` entry; Films and Séries are untouched")
    func libraryEntryOffWhileHubOff() {
        let defaults = UserDefaults.isolatedForTesting()
        let store = makeStore(defaults: defaults)
        store.setMode(.custom)
        store.setLibraryHub(true)
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.libraryHubID }?.enabled == true)

        store.setLibraryHub(false)
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.libraryHubID }?.enabled == false)
        #expect(persisted(defaults)["s"]?.contentTypeEntries.first { $0.id == MenuEntry.libraryHubID }?.enabled
            == false)
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.moviesID }?.enabled == true)
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.seriesID }?.enabled == true)
    }

    @Test("library mode: the hub changes no tab and does not apply")
    func hubIgnoredInLibraryMode() {
        let store = makeStore()
        #expect(store.libraryHubApplies)
        store.availableViews = [LibraryView(id: "a", name: "Ciné", collectionType: "movies")]
        store.libraryEntries = [Self.entry(MenuEntry.homeID), Self.entry(MenuEntry.libraryID(viewId: "a")),
                                Self.entry(MenuEntry.searchID), Self.entry(MenuEntry.settingsID)]
        store.setMode(.custom)
        store.setCustomKind(.library)
        let before = store.resolvedTabs
        let entriesBefore = store.libraryEntries

        store.setLibraryHub(true)
        #expect(!store.libraryHubApplies)
        #expect(store.resolvedTabs == before)
        #expect(store.libraryEntries == entriesBefore)
        #expect(!store.libraryEntries.contains { $0.id == MenuEntry.libraryHubID })

        store.setCustomKind(.contentType)
        #expect(store.libraryHubApplies)
    }

    @Test("cap: Films and Séries hidden under the hub count for nothing — at a toggle and at a load")
    func capIgnoresHiddenHubEntries() {
        let defaults = UserDefaults.isolatedForTesting()
        let store = makeStore(capacity: 5, defaults: defaults)
        store.setMode(.custom)
        store.setLiveTvAvailable(true)
        store.setLibraryHub(true)
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.moviesID }?.enabled == true)
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.seriesID }?.enabled == true)

        #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
        #expect(store.resolvedTabs.map(\.id) == ["home", "library", "livetv", "search", "settings"])

        // Relaunch: the load-time cap must not count the hidden Films / Séries
        // and trim Search to make room for them.
        let relaunched = MenuConfigStore(capacity: 5, defaults: defaults)
        relaunched.setLiveTvAvailable(true)
        relaunched.activate(serverId: "s", knownServerIds: ["s"])
        #expect(relaunched.contentTypeEntries == store.contentTypeEntries)
        for id in [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.liveTvID, MenuEntry.searchID] {
            #expect(relaunched.contentTypeEntries.first { $0.id == id }?.enabled == true, "\(id) kept on")
        }
        #expect(relaunched.resolvedTabs.map(\.id) == ["home", "library", "livetv", "search", "settings"])

        // Hub off from « hub on, then TV on » — reachable only with the hub
        // on, and nothing locks switching the hub off from it: Films + Séries
        // come back, « TV » goes off when they fill the bar
        // (`ungroupingKeepsEditorAndBarInStep`), the bar holds its capacity.
        store.setLibraryHub(false)
        #expect(store.resolvedTabs.count <= 5)
    }

    @Test("switching the hub on / off never puts more tabs in the bar than its capacity")
    func hubToggleNeverExceedsCapacity() {
        let ids = [MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.searchID, MenuEntry.liveTvID]
        var checked = 0
        for capacity in [5, 6] {
            for available in [false, true] {
                for mask in 0..<(1 << ids.count) {
                    let wanted = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, mask & (1 << $0) != 0) })
                    let store = makeStore(capacity: capacity)
                    store.setMode(.custom)
                    store.setLiveTvAvailable(true)
                    // Switch off first, then on, so a refusal means the cap forbids it.
                    let isOn = { (id: String) in store.contentTypeEntries.first { $0.id == id }?.enabled == true }
                    let offs = ids.filter { wanted[$0] == false && isOn($0) }
                    let ons = ids.filter { wanted[$0] == true && !isOn($0) }
                    guard (offs + ons).allSatisfy({ store.toggle($0) != .refusedCapReached }) else { continue }
                    store.setLiveTvAvailable(available)
                    checked += 1

                    for capped in [false, true] {
                        store.setLiveTvCapped(capped)
                        for on in [true, false, true] {
                            store.setLibraryHub(on)
                            #expect(store.resolvedTabs.count <= capacity,
                                    "capacity \(capacity), mask \(mask), TV \(available), capped \(capped), hub \(on)")
                        }
                    }
                    store.setLiveTvCapped(false)
                    store.setMode(.default)
                    // Lot 5: with « TV » asked for in the default bar too.
                    for inBar in [false, true] {
                        store.setLiveTvInBar(inBar)
                        for capped in [false, true] {
                            store.setLiveTvCapped(capped)
                            for on in [false, true, false] {
                                store.setLibraryHub(on)
                                #expect(store.resolvedTabs.count <= capacity,
                                        "default, capacity \(capacity), TV \(available), in bar \(inBar), capped \(capped), hub \(on)")
                            }
                        }
                    }
                }
            }
        }
        #expect(checked > 0)
    }

    /// Recette 16/12 (IPH2-2): « Activer et regrouper » (hub on, then « TV »)
    /// and the hub switched off again brought Films and Séries back beside
    /// « TV »: six entries on for a bar of five, « TV » ticked in the editor
    /// but left out of the bar. Ungrouping switches « TV » off exactly when
    /// the bar would leave it out; every other choice is kept. Also from
    /// « Bibliothèque » unticked first (Films and Séries stay on underneath).
    @Test("ungrouping never leaves « TV » ticked in the editor and out of the bar")
    func ungroupingKeepsEditorAndBarInStep() {
        let editorOn = { (store: MenuConfigStore) in store.editableEntries.filter(\.enabled).map(\.id) }
        let barIDs = [MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.searchID,
                      MenuEntry.settingsID]
        for untickLibraryFirst in [false, true] {
            let store = makeStore(capacity: 5)
            store.setMode(.custom)
            store.setLiveTvAvailable(true)
            store.answerWhatsNewOffer(.liveTvTab, accepted: true)
            #expect(store.libraryHub)
            #expect(store.resolvedTabs.map(\.id).contains(MenuEntry.liveTvID))
            if untickLibraryFirst { #expect(store.toggle(MenuEntry.libraryHubID) == .disabled) }

            store.setLibraryHub(false)
            #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "search", "settings"])
            #expect(editorOn(store) == barIDs, "untick library first: \(untickLibraryFirst)")
            #expect(store.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)
        }

        // Apple TV: the 6th slot is « TV »'s, it stays on and in the bar.
        let tv = makeStore(capacity: 6)
        tv.setMode(.custom)
        tv.setLiveTvAvailable(true)
        tv.setLibraryHub(true)
        #expect(tv.toggle(MenuEntry.liveTvID) == .enabled)
        tv.setLibraryHub(false)
        #expect(tv.resolvedTabs.map(\.id) == ["home", "movies", "tvShows", "livetv", "search", "settings"])
        #expect(editorOn(tv) == tv.resolvedTabs.map(\.id).map { $0 == "tvShows" ? MenuEntry.seriesID : $0 })

        // Room left (Séries off before grouping): « TV » stays on.
        let room = makeStore(capacity: 5)
        room.setMode(.custom)
        room.setLiveTvAvailable(true)
        #expect(room.toggle(MenuEntry.seriesID) == .disabled)
        room.setLibraryHub(true)
        #expect(room.toggle(MenuEntry.liveTvID) == .enabled)
        room.setLibraryHub(false)
        #expect(room.resolvedTabs.map(\.id) == ["home", "movies", "livetv", "search", "settings"])
        #expect(room.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == true)
    }

    /// Recette 16/12 (IPH2-5 / IPAD-3): only Réglages is mandatory, so the
    /// editor's footers name it alone — never Accueil nor Recherche, which
    /// have a switch.
    @Test("the editor's footers say only Settings is always present")
    func footersNameOnlySettings() throws {
        #expect(MenuEntry.mandatoryIDs == [MenuEntry.settingsID])
        for language in ["fr", "en", "de"] {
            let path = try #require(Bundle.main.path(forResource: "Localizable", ofType: "strings",
                                                     inDirectory: nil, forLocalization: language))
            let strings = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
            let home = try #require(strings["tab.home"])
            let search = try #require(strings["tab.search"])
            let settings = try #require(strings["tab.settings"])
            for key in ["menu.entries.footer.contentType", "menu.entries.footer.contentType.hub",
                        "menu.entries.footer.library"] {
                let footer = try #require(strings[key])
                #expect(footer.contains(settings), "\(language) \(key)")
                #expect(!footer.contains(home), "\(language) \(key)")
                #expect(!footer.contains(search), "\(language) \(key)")
            }
        }
    }

    /// Recette 16/12 (IPH2-3 / NAV-2): a Siri / Shortcuts search while the
    /// Search tab is out of the menu is said at once and dropped — it used to
    /// stay armed and run at the next opening of the tab.
    @Test("a tab request: selected when in the bar, a missing Search is said, anything else ignored")
    func deepLinkTabOutcome() {
        let bar = [MenuEntry.homeID, MenuEntry.searchID, MenuEntry.settingsID]
        let noSearch = [MenuEntry.homeID, MenuEntry.settingsID]
        #expect(MenuTabPolicy.deepLinkTab(MenuEntry.searchID, in: bar) == .select(MenuEntry.searchID))
        #expect(MenuTabPolicy.deepLinkTab(MenuEntry.searchID, in: noSearch) == .searchUnavailable)
        #expect(MenuTabPolicy.deepLinkTab(MenuEntry.settingsID, in: noSearch) == .select(MenuEntry.settingsID))
        #expect(MenuTabPolicy.deepLinkTab(MenuEntry.homeID, in: [MenuEntry.settingsID]) == .ignore)
    }

    @Test("the open rubrique is remembered per account and publishes no tab change")
    func rubriqueRememberedPerAccount() {
        let defaults = UserDefaults.isolatedForTesting()
        let known: Set<String> = ["s", "s|a", "s|b"]
        let store = MenuConfigStore(capacity: 5, defaults: defaults)
        store.activate(accountKey: "s|a", serverId: "s", knownProfileIds: known)
        #expect(store.libraryHubRubrique == nil)

        #expect(publications(of: store) { store.setLibraryHubRubrique(.series) } == 0)
        #expect(store.libraryHubRubrique == .series)
        #expect(persisted(defaults)["s|a"]?.libraryHubRubrique == .series)

        store.activate(accountKey: "s|b", serverId: "s", knownProfileIds: known)
        #expect(store.libraryHubRubrique == nil)

        store.activate(accountKey: "s|a", serverId: "s", knownProfileIds: known)
        #expect(store.libraryHubRubrique == .series)
    }

    @Test("reset switches the hub off and restores the canonical tabs")
    func resetClearsHub() {
        let defaults = UserDefaults.isolatedForTesting()
        let store = makeStore(defaults: defaults)
        store.setLibraryHub(true)
        store.reset()
        #expect(store.libraryHub == false)
        #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs)
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.libraryHubID }?.enabled == false)
        #expect(persisted(defaults)["s"]?.libraryHub == false)
    }

    // MARK: Rubriques

    @Test("the rubrique opened: the remembered one while offered, else Films")
    func openedRubrique() {
        #expect(LibraryRubrique.offered == [.movies, .series, .collections, .playlists])
        #expect(LibraryHubPolicy.opened(remembered: nil) == .movies)
        #expect(LibraryHubPolicy.opened(remembered: .series) == .series)
        #expect(LibraryHubPolicy.opened(remembered: .collections) == .collections)
        #expect(LibraryHubPolicy.opened(remembered: .collections, offered: [.movies, .series, .playlists]) == .movies)
        #expect(LibraryHubPolicy.opened(remembered: .collections, offered: LibraryRubrique.allCases) == .collections)

        #expect(LibraryRubrique.allCases.map(\.titleKey)
            == ["tab.movies", "tab.tvShows", "library.collections", "library.playlists"])
        #expect(LibraryRubrique.allCases.map(\.icon)
            == ["film", "tv.fill", "rectangle.stack.fill", "music.note.list"])
    }

    @Test("a rubrique picked in the title menu or the sidebar menu is remembered and opened")
    func selectWritesRubrique() {
        let store = makeStore()
        store.setLibraryHub(true)
        LibraryHubCoordinator().select(.series, in: store)
        #expect(store.libraryHubRubrique == .series)
        #expect(LibraryHubPolicy.opened(remembered: store.libraryHubRubrique) == .series)
    }

    @Test("Apple TV pill row: sort and Filtres beside Films and Séries, « Nouvelle playlist » beside Playlists, nothing beside Collections")
    func trailingControlsPerRubrique() {
        #expect(LibraryHubPolicy.trailingControls(for: .movies) == .sortFilter)
        #expect(LibraryHubPolicy.trailingControls(for: .series) == .sortFilter)
        #expect(LibraryHubPolicy.trailingControls(for: .playlists) == .newPlaylist)
        #expect(LibraryHubPolicy.trailingControls(for: .collections) == LibraryHubTrailing.none)
    }

    // MARK: « TV » on request (lot 5, spec § 5 and § 9)

    private static let hubTabs = ["home", "library", "search", "settings"]
    private static let hubTabsWithTv = ["home", "library", "livetv", "search", "settings"]

    /// A profile as lots 1–4 wrote it: the hub on, no `liveTvInBar`.
    private static let hubOnWithoutInBarJSON = """
    {"s1":{"mode":"default","customKind":"contentType","contentTypeEntries":[\
    {"id":"home","enabled":true},{"id":"library","enabled":true},{"id":"movies","enabled":true},\
    {"id":"series","enabled":true},{"id":"livetv","enabled":false},{"id":"search","enabled":true},\
    {"id":"settings","enabled":true}],"libraryEntries":[],"availableViews":[],"libraryHub":true}}
    """

    @Test("an old profile (no `liveTvInBar`) decodes as « not asked for » and resolves to the same tabs")
    func oldProfileWithoutLiveTvInBar() throws {
        let old = try JSONDecoder().decode([String: MenuProfile].self, from: Data(Self.preFeatureJSON.utf8))
        #expect(old["s1"]?.liveTvInBar == false)
        let hub = try JSONDecoder().decode([String: MenuProfile].self, from: Data(Self.hubOnWithoutInBarJSON.utf8))
        #expect(hub["s1"]?.liveTvInBar == false)
        #expect(hub["s1"]?.libraryHub == true)

        for (json, tabs) in [(Self.preFeatureJSON, Self.canonicalTabs), (Self.hubOnWithoutInBarJSON, Self.hubTabs)] {
            for available in [false, true] {
                let defaults = UserDefaults.isolatedForTesting()
                defaults.set(Data(json.utf8), forKey: SettingsKey.menuProfiles)
                let store = MenuConfigStore(capacity: 5, defaults: defaults)
                store.setLiveTvAvailable(available)
                store.activate(serverId: "s1", knownServerIds: ["s1"])
                #expect(store.liveTvInBar == false)
                #expect(store.resolvedTabs.map(\.id) == tabs, "available \(available)")
            }
        }
    }

    @Test("iPhone / iPad with the hub: « TV » only on request; it stays without Live TV, never for a capped profile")
    func iPhoneHubTvOnRequest() {
        let defaults = UserDefaults.isolatedForTesting()
        let store = makeStore(capacity: 5, defaults: defaults)
        store.setLiveTvAvailable(true)
        store.setLibraryHub(true)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabs, "never by itself")
        #expect(!store.liveTvRequested)

        store.setLiveTvInBar(true)
        #expect(store.liveTvInBar)
        #expect(store.liveTvRequested)
        #expect(persisted(defaults)["s"]?.liveTvInBar == true)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabsWithTv)

        store.setLiveTvAvailable(false)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabsWithTv, "asked for: it stays")

        store.setLiveTvCapped(true)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabs, "never for a capped profile")
        #expect(store.liveTvInBar, "the cap stores nothing")

        store.setLiveTvCapped(false)
        store.setLibraryHub(false)
        #expect(store.resolvedTabs.map(\.id) == Self.canonicalTabs, "the full bar has no free slot")
        #expect(store.liveTvInBar)

        store.setLibraryHub(true)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabsWithTv)

        // The request rides the profile across a relaunch.
        let relaunched = MenuConfigStore(capacity: 5, defaults: defaults)
        relaunched.activate(serverId: "s", knownServerIds: ["s"])
        #expect(relaunched.liveTvInBar)
        #expect(relaunched.resolvedTabs.map(\.id) == Self.hubTabsWithTv)

        // reset() forgets it.
        store.reset()
        #expect(!store.liveTvInBar)
        #expect(persisted(defaults)["s"]?.liveTvInBar == false)
    }

    @Test("Apple TV (6 slots): the default bar shows « TV » only while available; `liveTvInBar` changes nothing")
    func tvOSDefaultBarUnchanged() {
        let store = makeStore(capacity: 6)
        for hub in [false, true] {
            store.setLibraryHub(hub)
            let without = hub ? Self.hubTabs : Self.canonicalTabs
            let with = hub ? Self.hubTabsWithTv : ["home", "movies", "tvShows", "livetv", "search", "settings"]
            for inBar in [false, true] {
                store.setLiveTvInBar(inBar)
                store.setLiveTvAvailable(false)
                #expect(store.resolvedTabs.map(\.id) == without, "hub \(hub), in bar \(inBar)")
                store.setLiveTvAvailable(true)
                #expect(store.resolvedTabs.map(\.id) == with, "hub \(hub), in bar \(inBar)")
            }
        }
        #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: false, capacity: 6, libraryHub: true, liveTvRequested: true, liveTvCapped: false)
            == [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.searchID, MenuEntry.settingsID])
    }

    @Test("defaultIDs: a request adds « TV » on a 5-slot bar with the hub only, never past capacity, never capped")
    func defaultIDsOnRequest() {
        let hub = [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.searchID, MenuEntry.settingsID]
        let hubTv = [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.liveTvID, MenuEntry.searchID, MenuEntry.settingsID]
        for available in [false, true] {
            #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: available, capacity: 5, libraryHub: true,
                                             liveTvRequested: true, liveTvCapped: false) == hubTv)
            #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: available, capacity: 5, libraryHub: true,
                                             liveTvRequested: true, liveTvCapped: true) == hub)
            #expect(MenuTabPolicy.defaultIDs(liveTvAvailable: available, capacity: 5, libraryHub: false,
                                             liveTvRequested: true, liveTvCapped: false) == Self.canonical)
        }
    }

    @Test("custom menu: a ticked « TV » stays while unavailable; capped, it is hidden, off the editor and counts nothing")
    func requestedTvStaysButNotForACappedProfile() {
        // Content-type list.
        let store = makeStore(capacity: 5)
        store.setMode(.custom)
        store.setLiveTvAvailable(true)
        #expect(store.toggle(MenuEntry.seriesID) == .disabled)
        #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
        #expect(store.liveTvRequested)
        store.setLiveTvAvailable(false)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "livetv", "search", "settings"])
        #expect(store.editableEntries.contains { $0.id == MenuEntry.liveTvID })

        store.setLiveTvCapped(true)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "search", "settings"])
        #expect(!store.editableEntries.contains { $0.id == MenuEntry.liveTvID }, "no editor row")
        #expect(store.toggle(MenuEntry.seriesID) == .enabled, "it counts nothing: Séries gets the slot")
        #expect(store.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == true, "nothing stored changes")

        // Library list: `shownEntries` is the only « TV » filter there.
        let library = makeStore(capacity: 5)
        library.availableViews = [LibraryView(id: "a", name: "Ciné", collectionType: "movies")]
        library.libraryEntries = [Self.entry(MenuEntry.homeID), Self.entry(MenuEntry.libraryID(viewId: "a")),
                                  Self.entry(MenuEntry.liveTvID), Self.entry(MenuEntry.searchID),
                                  Self.entry(MenuEntry.settingsID)]
        library.setMode(.custom)
        library.setCustomKind(.library)
        #expect(library.liveTvRequested)
        #expect(library.resolvedTabs.map(\.id) == ["home", MenuEntry.libraryID(viewId: "a"), "livetv", "search", "settings"],
                "unavailable, asked for: shown")
        #expect(library.editableEntries.contains { $0.id == MenuEntry.liveTvID })
        library.setLiveTvCapped(true)
        #expect(library.resolvedTabs.map(\.id) == ["home", MenuEntry.libraryID(viewId: "a"), "search", "settings"])
        #expect(!library.editableEntries.contains { $0.id == MenuEntry.liveTvID })
    }

    @Test("« Retirer du menu » undoes the request: default, custom content-type, custom library")
    func removeUndoesTheRequest() {
        // Default mode: the stored request.
        let defaults = UserDefaults.isolatedForTesting()
        let store = makeStore(capacity: 5, defaults: defaults)
        store.setLibraryHub(true)
        store.setLiveTvInBar(true)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabsWithTv)
        store.removeLiveTvFromMenu()
        #expect(!store.liveTvInBar)
        #expect(!store.liveTvRequested)
        #expect(persisted(defaults)["s"]?.liveTvInBar == false)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabs)

        // Custom content-type: the entry off; unavailable, its row then hides.
        let custom = makeStore(capacity: 5)
        custom.setMode(.custom)
        custom.setLiveTvAvailable(true)
        #expect(custom.toggle(MenuEntry.seriesID) == .disabled)
        #expect(custom.toggle(MenuEntry.liveTvID) == .enabled)
        custom.setLiveTvAvailable(false)
        custom.removeLiveTvFromMenu()
        #expect(custom.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)
        #expect(!custom.liveTvRequested)
        #expect(custom.resolvedTabs.map(\.id) == ["home", "movies", "search", "settings"])
        #expect(!custom.editableEntries.contains { $0.id == MenuEntry.liveTvID },
                "put back only once the server has Live TV again")
        custom.setLiveTvAvailable(true)
        #expect(custom.editableEntries.contains { $0.id == MenuEntry.liveTvID })

        // Custom library: the library list's entry off; the content-type list untouched.
        let library = makeStore(capacity: 5)
        library.availableViews = [LibraryView(id: "a", name: "Ciné", collectionType: "movies")]
        library.libraryEntries = [Self.entry(MenuEntry.homeID), Self.entry(MenuEntry.libraryID(viewId: "a")),
                                  Self.entry(MenuEntry.liveTvID), Self.entry(MenuEntry.searchID),
                                  Self.entry(MenuEntry.settingsID)]
        library.setMode(.custom)
        library.setCustomKind(.library)
        let contentType = library.contentTypeEntries
        library.removeLiveTvFromMenu()
        #expect(library.libraryEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)
        #expect(library.contentTypeEntries == contentType)
        #expect(!library.resolvedTabs.contains { $0.id == "livetv" })
    }

    @Test("offersLiveTvInBar: 5 slots, default mode, the hub, not capped — and Live TV, already in the bar, or a manager")
    func offersLiveTvInBarRow() {
        func offers(capacity: Int = 5, mode: MenuConfigStore.Mode = .default, hub: Bool = true,
                    available: Bool = false, capped: Bool = false, inBar: Bool = false, manager: Bool = false) -> Bool {
            MenuTabPolicy.offersLiveTvInBar(
                capacity: capacity, mode: mode, libraryHub: hub, inBar: inBar,
                liveTv: LiveTvMenuInputs(available: available, capped: capped, canManage: manager))
        }
        #expect(offers(available: true))
        #expect(offers(inBar: true), "already asked for: the row stays to take it back out")
        #expect(offers(manager: true), "a manager without Live TV is offered it")
        #expect(!offers(), "a non-manager without Live TV, not in the bar")
        #expect(!offers(available: true, capped: true))
        #expect(!offers(capped: true, inBar: true, manager: true), "never to a capped profile")
        #expect(!offers(hub: false, available: true), "the full bar has no free slot")
        #expect(!offers(mode: .custom, available: true), "custom: the editor row does it")
        #expect(!offers(capacity: 6, available: true, inBar: true, manager: true), "Apple TV: « TV » comes by itself")
    }

    @Test("a never-seen account seeded from its server's profile does not inherit its « TV » request")
    func aNewAccountDoesNotInheritTheTvRequest() {
        let defaults = UserDefaults.isolatedForTesting()
        let store = MenuConfigStore(capacity: 5, defaults: defaults)
        // The server-keyed profile (written before multi-account, or while no
        // account key exists) asked for « TV ».
        store.activate(serverId: "s", knownServerIds: ["s"])
        store.setLibraryHub(true)
        store.setLiveTvInBar(true)
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabsWithTv)

        store.activate(accountKey: "s|u2", serverId: "s", knownProfileIds: ["s", "s|u2"])
        #expect(store.libraryHub, "the arrangement comes along")
        #expect(!store.liveTvInBar, "the request is the first account's own act")
        #expect(store.resolvedTabs.map(\.id) == Self.hubTabs)
        #expect(persisted(defaults)["s|u2"]?.liveTvInBar == false)
        #expect(persisted(defaults)["s"]?.liveTvInBar == true, "the server's profile is untouched")

        // A ticked custom « TV » is a request too: switched off in the copy,
        // the rest of the arrangement kept; the first account's own profile
        // untouched.
        let customDefaults = UserDefaults.isolatedForTesting()
        let custom = MenuConfigStore(capacity: 5, defaults: customDefaults)
        custom.activate(serverId: "s", knownServerIds: ["s"])
        custom.setMode(.custom)
        custom.setLiveTvAvailable(true)
        #expect(custom.toggle(MenuEntry.seriesID) == .disabled)
        #expect(custom.toggle(MenuEntry.liveTvID) == .enabled)
        let first = custom.contentTypeEntries
        custom.activate(accountKey: "s|u2", serverId: "s", knownProfileIds: ["s", "s|u2"])
        #expect(custom.mode == .custom, "the arrangement comes along")
        #expect(custom.contentTypeEntries.first { $0.id == MenuEntry.liveTvID }?.enabled == false)
        #expect(custom.contentTypeEntries.first { $0.id == MenuEntry.seriesID }?.enabled == false, "Séries stays off")
        #expect(custom.contentTypeEntries.map(\.id) == first.map(\.id), "same order")
        #expect(!custom.resolvedTabs.contains { $0.id == MenuEntry.liveTvID })
        #expect(persisted(customDefaults)["s"]?.contentTypeEntries == first, "the first account's profile untouched")
        custom.setMode(.default)
        #expect(!custom.resolvedTabs.contains { $0.id == MenuEntry.liveTvID }, "nor in the default bar")
    }

    @Test("custom editor: without Live TV, the « TV » row is a manager's (owner 01/12); never a capped profile's")
    func managerKeepsTheTvRowWithoutLiveTv() {
        let entries = MenuTabPolicy.ensureLibraryHubEntry(
            MenuTabPolicy.ensureLiveTvEntry(MenuConfigStore.defaultContentTypeEntries), hubOn: false)
        func tvHidden(available: Bool, capped: Bool = false, manager: Bool) -> Bool {
            MenuTabPolicy.hiddenEntryIDs(in: entries, kind: .contentType, libraryHub: false, liveTvAvailable: available,
                                         liveTvCapped: capped, liveTvCanManage: manager)
                .contains(MenuEntry.liveTvID)
        }
        #expect(tvHidden(available: false, manager: false), "a non-manager without Live TV")
        #expect(!tvHidden(available: false, manager: true), "a manager without Live TV keeps the row")
        #expect(!tvHidden(available: true, manager: false))
        #expect(tvHidden(available: true, capped: true, manager: true), "never a capped profile")
        #expect(tvHidden(available: false, capped: true, manager: true))

        let store = makeStore(capacity: 5)
        store.setMode(.custom)
        #expect(!store.editableEntries.contains { $0.id == MenuEntry.liveTvID })
        store.setLiveTvCanManage(true)
        #expect(store.editableEntries.contains { $0.id == MenuEntry.liveTvID }, "the manager can switch it on")
        #expect(store.toggle(MenuEntry.seriesID) == .disabled)
        #expect(store.toggle(MenuEntry.liveTvID) == .enabled)
        #expect(store.resolvedTabs.map(\.id) == ["home", "movies", "livetv", "search", "settings"],
                "asked for: it shows, its page holds the empty state")
        #expect(store.toggle(MenuEntry.liveTvID) == .disabled)
        #expect(store.editableEntries.contains { $0.id == MenuEntry.liveTvID }, "unticked, the manager keeps the row")
        store.setLiveTvCanManage(false)
        #expect(!store.editableEntries.contains { $0.id == MenuEntry.liveTvID })
    }

    @Test("an account change closes the tabs out of sight, each until it is selected — switched back included")
    func accountChangeClosesTheOtherTabs() {
        var tabs = TabAccounts()
        tabs.opened("home", by: "a")
        tabs.opened("movies", by: "a")
        #expect(!tabs.isClosed("home", selected: "movies", account: "a"))
        #expect(!tabs.isClosed("series", selected: "movies", account: "a"), "never opened")

        // Before the change is even noted: nothing is rebuilt out of sight.
        #expect(tabs.isClosed("home", selected: "movies", account: "b"))
        #expect(!tabs.isClosed("movies", selected: "movies", account: "b"))
        tabs.accountChanged(to: "b", selected: "movies")
        #expect(!tabs.isClosed("movies", selected: "series", account: "b"), "on screen at the change")
        #expect(!tabs.isClosed("series", selected: "movies", account: "b"))

        tabs.accountChanged(to: "a", selected: "movies")
        #expect(tabs.isClosed("home", selected: "movies", account: "a"), "back, it waits to be selected")
        #expect(!tabs.isClosed("home", selected: "home", account: "a"))
        tabs.opened("home", by: "a")
        #expect(!tabs.isClosed("home", selected: "movies", account: "a"))
    }
}
