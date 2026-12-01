import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

/// Verrouille D4, trouvé en recette adversariale.
///
/// Marquer un item « vu » depuis le menu contextuel d'une vignette poste
/// `.cinemaxItemUserDataChanged`. `MovieLibraryScreen` y répondait par un
/// rechargement complet : `applyFilter` appelle `filteredLoader.reset()`, qui
/// vide la liste et ne redemande que la page 0. Une grille filtrée parcourue
/// sur plusieurs pages était donc ramenée à 40 items, en haut, **sous le doigt
/// de l'utilisateur** — alors que le remède documenté (`refreshLoadedSpan`)
/// existait déjà et n'était câblé que sur Favoris et Historique.
// `@MainActor` must precede `@Suite`: applied after, the macro expansion does
// not carry the isolation, the test bodies become nonisolated, and every read
// of the `@MainActor` loader turns into a cross-actor access of a
// non-`Sendable` `BaseItemDto`. Same order as `FavoritesViewModelTests`.
@MainActor
@Suite("Bibliothèque — rafraîchissement ciblé")
struct MediaLibraryRefreshSpanTests {

    private func makeAppState(api: MockAPIClient) -> AppState {
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "user1"
        return appState
    }

    /// Sert 40 items par page sur un catalogue de 200, en numérotant les ids
    /// d'après `startIndex` — ce qui rend l'identité des items observable.
    private func makePagingAPI(total: Int = 200) -> MockAPIClient {
        let api = MockAPIClient()
        api.getItemsHandler = { [weak api] startIndex in
            let start = startIndex ?? 0
            // The handler is only handed `startIndex`, but the mock records the
            // call (limit included) *before* invoking it — so honour the real
            // limit. Serving a fixed 40 would make the whole-span refresh look
            // like it collapsed even once it is fixed.
            let limit = api?.getItemsCalls.last?.limit ?? 40
            let span = min(limit, max(0, total - start))
            let items: [BaseItemDto] = (start..<(start + span)).map { i in
                var item = BaseItemDto()
                item.id = "m\(i)"
                item.name = "Film \(i)"
                return item
            }
            return (items: items, totalCount: total)
        }
        return api
    }

    @Test("Une bascule « vu » ne renvoie pas la grille filtrée à la page 0")
    func userDataRefreshPreservesLoadedSpan() async {
        let api = makePagingAPI()
        let appState = makeAppState(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.showUnwatchedOnly = true // → grille filtrée

        await vm.applyFilter(using: appState)
        await vm.loadMoreFiltered(using: appState)
        // `BaseItemDto` n'est pas Sendable : on extrait des valeurs simples
        // avant `#expect`, dont la macro capture les sous-expressions.
        let loadedBefore = vm.filteredLoader.items.count
        #expect(loadedBefore == 80, "pré-condition : deux pages chargées")

        await vm.refreshUserData(using: appState)

        let loadedAfter = vm.filteredLoader.items.count
        let firstID = vm.filteredLoader.items.first?.id
        let lastID = vm.filteredLoader.items.last?.id
        #expect(loadedAfter == 80)
        #expect(firstID == "m0")
        #expect(lastID == "m79")
    }

    @Test("Le rafraîchissement ciblé tient en une seule requête")
    func refreshIssuesOneRequestForTheWholeSpan() async {
        let api = makePagingAPI()
        let appState = makeAppState(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.showUnwatchedOnly = true

        await vm.applyFilter(using: appState)
        await vm.loadMoreFiltered(using: appState)
        let before = api.getItemsCalls.count

        await vm.refreshUserData(using: appState)

        let issued = api.getItemsCalls.suffix(from: before)
        #expect(issued.count == 1)
        #expect(issued.first?.startIndex == 0)
        #expect(issued.first?.limit == 80, "la requête couvre toute la portée déjà paginée")
    }

    @Test("Un ensemble qui rétrécit cesse de demander la suite")
    func shrunkSetStopsPaginating() async {
        let api = makePagingAPI()
        let appState = makeAppState(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.showUnwatchedOnly = true

        await vm.applyFilter(using: appState)
        await vm.loadMoreFiltered(using: appState)

        // L'item vient d'être marqué vu : sous « Non vus uniquement » il quitte
        // l'ensemble, dont le total passe sous la portée déjà chargée.
        api.getItemsHandler = { _ in
            var item = BaseItemDto()
            item.id = "m0"
            return (items: [item], totalCount: 1)
        }
        await vm.refreshUserData(using: appState)

        let remaining = vm.filteredLoader.items.count
        let doneP = vm.filteredLoader.hasLoadedAll
        #expect(remaining == 1)
        #expect(doneP == true)
    }

    // MARK: - Défaut E : l'aller-retour d'onglet ne doit pas rejouer le filtre

    /// `MovieLibraryScreen` pilote la grille filtrée par
    /// `.task(id: viewModel.sortFilter)`, et `.task(id:)` se redéclenche **à
    /// chaque attachement**, pas seulement au changement d'id — comportement
    /// déjà documenté pour le fan-out des genres. Un simple aller-retour
    /// d'onglet rejouait donc `applyFilter` → `filteredLoader.reset()` → page 0 :
    /// mesuré sur appareil le 2026-08-21, une grille « Non vus » parcourue
    /// jusqu'à « Les Rayons et les Ombres / Le Parrain 3 / Dirty Dancing »
    /// revenait à « La Petite Princesse » dès un passage par Accueil.
    @Test("Rejouer le même filtre ne renvoie pas la grille à la page 0")
    func applyFilterIgnoresARepeatOfTheSameFilter() async {
        let api = makePagingAPI()
        let appState = makeAppState(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.showUnwatchedOnly = true

        await vm.applyFilter(using: appState)
        await vm.loadMoreFiltered(using: appState)
        let loadedBefore = vm.filteredLoader.items.count
        let callsBefore = api.getItemsCalls.count
        #expect(loadedBefore == 80, "pré-condition : deux pages chargées")

        // Le re-déclenchement du `.task(id:)` au retour sur l'onglet.
        await vm.applyFilter(using: appState)

        let loadedAfter = vm.filteredLoader.items.count
        let firstID = vm.filteredLoader.items.first?.id
        let lastID = vm.filteredLoader.items.last?.id
        #expect(loadedAfter == 80, "la portée déjà paginée survit à l'aller-retour")
        #expect(firstID == "m0")
        #expect(lastID == "m79")
        #expect(api.getItemsCalls.count == callsBefore, "et rien n'est redemandé au serveur")
    }

    @Test("Un filtre RÉELLEMENT changé repart bien de la page 0")
    func applyFilterRunsWhenTheFilterChanges() async {
        let api = makePagingAPI()
        let appState = makeAppState(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.showUnwatchedOnly = true

        await vm.applyFilter(using: appState)
        await vm.loadMoreFiltered(using: appState)
        #expect(vm.filteredLoader.items.count == 80)

        vm.sortFilter.selectedGenres = ["Action"]
        await vm.applyFilter(using: appState)

        let loaded = vm.filteredLoader.items.count
        #expect(loaded == 40, "un nouveau filtre décrit une autre liste : on repart de zéro")
    }

    @Test("Un rafraîchissement explicite ré-arme l'estampille")
    func reloadReArmsTheStamp() async {
        let api = makePagingAPI()
        let appState = makeAppState(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.showUnwatchedOnly = true

        await vm.applyFilter(using: appState)
        await vm.loadMoreFiltered(using: appState)
        #expect(vm.filteredLoader.items.count == 80)

        // Tirer-pour-rafraîchir / notification de niveau 1.
        await vm.reload(using: appState, loc: LocalizationManager())
        await vm.applyFilter(using: appState)

        let loaded = vm.filteredLoader.items.count
        #expect(loaded == 40, "l'estampille effacée laisse le filtre se rejouer")
    }

    @Test("Sans rien de paginé, le rafraîchissement ciblé ne fait rien")
    func noOpWhenNothingPagedIn() async {
        let api = makePagingAPI()
        let appState = makeAppState(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.showUnwatchedOnly = true

        let before = api.getItemsCalls.count
        await vm.refreshUserData(using: appState)

        let after = api.getItemsCalls.count
        let isEmpty = vm.filteredLoader.items.isEmpty
        #expect(after == before)
        #expect(isEmpty)
    }
}

// MARK: - Library hub kept models

/// The « Bibliothèque » hub keeps one view model per rubrique
/// (`LibraryHubCoordinator`), so switching rubrique neither reloads nor replays
/// the skeleton — and a refresh that arrives while a rubrique is not on screen
/// is kept on ITS model, to run when it is reopened (Review Focus 4).
@MainActor
@Suite("Library hub kept models")
struct LibraryHubKeptModelsTests {

    @Test("a pending catalogue refresh subsumes a pending userData one, and take clears it")
    func pendingRefreshSubsumes() {
        var pending = LibraryPendingRefresh()
        pending.note(.userData)
        pending.note(.catalogue)
        #expect(pending.take() == .catalogue)
        #expect(pending.take() == nil)

        pending.note(.catalogue)
        pending.note(.userData)
        #expect(pending.take() == .catalogue)

        pending.note(.userData)
        pending.note(.userData)
        #expect(pending.take() == .userData)
        #expect(pending.take() == nil)
    }

    @Test("one model per rubrique and profile, kept across asks")
    func coordinatorKeepsModelsPerProfile() {
        let hub = LibraryHubCoordinator()
        let movies = hub.mediaModel(for: .movies, profileId: "p1")
        #expect(hub.mediaModel(for: .movies, profileId: "p1") === movies)
        let series = hub.mediaModel(for: .series, profileId: "p1")
        #expect(series !== movies)
        #expect(series.itemType == .series)
        #expect(movies.itemType == .movie)
        #expect(series.parentId == nil)

        let playlists = hub.folderModel(for: .playlists, profileId: "p1")
        #expect(hub.folderModel(for: .playlists, profileId: "p1") === playlists)
        #expect(hub.folderModel(for: .collections, profileId: "p1") !== playlists)
    }

    @Test("another account starts from new models, and nothing of the previous one survives")
    func coordinatorDropsModelsOnProfileChange() {
        let hub = LibraryHubCoordinator()
        let firstMovies = hub.mediaModel(for: .movies, profileId: "p1")
        let firstPlaylists = hub.folderModel(for: .playlists, profileId: "p1")

        let otherMovies = hub.mediaModel(for: .movies, profileId: "p2")
        #expect(otherMovies !== firstMovies)
        #expect(hub.folderModel(for: .playlists, profileId: "p2") !== firstPlaylists)

        // Back on the first account: new models again, not the old ones.
        #expect(hub.mediaModel(for: .movies, profileId: "p1") !== firstMovies)
        #expect(hub.mediaModel(for: .movies, profileId: "p1") !== otherMovies)
        #expect(hub.folderModel(for: .playlists, profileId: "p1") !== firstPlaylists)
    }

    @Test("a refresh reaches the rubriques not on screen, never the open one")
    func coordinatorRoutesRefreshToHiddenRubriques() {
        let hub = LibraryHubCoordinator()
        let movies = hub.mediaModel(for: .movies, profileId: "p1")
        let series = hub.mediaModel(for: .series, profileId: "p1")

        hub.noteRefresh(.catalogue, except: .movies)
        #expect(movies.pendingRefresh.take() == nil)
        #expect(series.pendingRefresh.take() == .catalogue)

        hub.noteRefresh(.userData, except: .movies)
        hub.noteRefresh(.userData, except: .movies)
        #expect(movies.pendingRefresh.take() == nil)
        #expect(series.pendingRefresh.take() == .userData)
    }

    @Test("a folder rubrique loads once, and again only once marked stale")
    func folderReloadsWhenStale() async {
        let api = MockAPIClient()
        api.stubbedPlaylists = [BaseItemDto(id: "pl1", name: "Soirée", type: .playlist)]
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "u1"
        let hub = LibraryHubCoordinator()
        let playlists = hub.folderModel(for: .playlists, profileId: "p1")

        await playlists.loadIfNeeded(source: .playlists, using: appState)
        await playlists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 1)

        playlists.markStale()
        await playlists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 2)

        // A playlist changed while Films was on screen: the playlists rubrique
        // reloads when it is reopened.
        hub.notePlaylistsChanged(except: .movies)
        await playlists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 3)

        // Open itself: it reloads on its own, the coordinator leaves it alone.
        hub.notePlaylistsChanged(except: .playlists)
        await playlists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 3)

        // The folder screen has no catalogue observer of its own: a tier-1
        // refresh marks it stale even while open (its next attach reloads),
        // a tier-2 one never does — it shows no userData.
        hub.noteRefresh(.userData, except: .movies)
        await playlists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 3)
        hub.noteRefresh(.catalogue, except: .playlists)
        await playlists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 4)
    }

    @Test("a kept folder model's read outlives the attach that started it")
    func folderLoadSurvivesCancelledAttach() async {
        // A pick from the iPad sidebar's menu cancelled the page's `.task`
        // while its read was out, and nothing attached again: the page sat on
        // « Une erreur est survenue » (iPad, 2026-12-01).
        let api = MockAPIClient()
        api.stubbedPlaylists = [BaseItemDto(id: "pl1", name: "Soirée", type: .playlist)]
        let gate = TestLatch()
        api.playlistsGate = gate
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "u1"
        let playlists = LibraryHubCoordinator().folderModel(for: .playlists, profileId: "p1")

        let attach = Task { await playlists.loadIfNeeded(source: .playlists, using: appState) }
        #expect(await eventually { api.getPlaylistsCallCount == 1 })
        attach.cancel()
        // A second attach meanwhile starts no parallel read.
        let second = Task { await playlists.loadIfNeeded(source: .playlists, using: appState) }
        gate.open()
        await attach.value
        await second.value

        #expect(api.getPlaylistsCallCount == 1)
        guard case .loaded(let folders) = playlists.state else {
            Issue.record("expected the playlists, got \(playlists.state)")
            return
        }
        #expect(folders.map(\.id) == ["pl1"])
    }

    @Test("two attaches in the same turn start one folder read")
    func folderLoadIfNeededTwiceInOneTurn() async {
        let api = MockAPIClient()
        api.stubbedPlaylists = [BaseItemDto(id: "pl1", name: "Soirée", type: .playlist)]
        let gate = TestLatch()
        api.playlistsGate = gate
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "u1"
        let playlists = LibraryHubCoordinator().folderModel(for: .playlists, profileId: "p1")

        let first = Task { await playlists.loadIfNeeded(source: .playlists, using: appState) }
        let second = Task { await playlists.loadIfNeeded(source: .playlists, using: appState) }
        #expect(await eventually { api.getPlaylistsCallCount >= 1 })
        gate.open()
        await first.value
        await second.value
        #expect(api.getPlaylistsCallCount == 1)
    }

    @Test("a folder read cancelled outside the hub leaves no error behind; the next load reads again")
    func folderLoadCancelledIsNoError() async {
        let api = MockAPIClient()
        api.stubbedPlaylists = [BaseItemDto(id: "pl1", name: "Soirée", type: .playlist)]
        let gate = TestLatch()
        api.playlistsGate = gate
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "u1"
        let playlists = FolderBrowseViewModel()

        let first = Task { await playlists.load(source: .playlists, using: appState) }
        #expect(await eventually { api.getPlaylistsCallCount == 1 })
        first.cancel()
        gate.open()
        await first.value
        if case .failed = playlists.state { Issue.record("a cancelled read showed the error state") }

        await playlists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 2)
        if case .loaded = playlists.state {} else { Issue.record("expected the playlists, got \(playlists.state)") }
    }

    @Test("the hub tab is in the bar only while a resolved tab routes to the hub")
    func hubTabPresenceInBar() {
        #expect(LibraryHubPolicy.isInBar([.home, .libraryHub, .search, .settings]))
        // Hub off, or its tab switched off in a custom menu, or a library-mode
        // menu the hub does not apply to: no hub destination, whatever the flag.
        #expect(!LibraryHubPolicy.isInBar([.home, .mediaLibrary(.movie), .mediaLibrary(.series), .settings]))
        #expect(!LibraryHubPolicy.isInBar([
            .home,
            .libraryView(id: "lib-films", name: "Films", kind: .movie),
            .libraryFolders(id: "lib-pl", name: "Playlists", isPlaylist: true),
            .settings,
        ]))
        #expect(!LibraryHubPolicy.isInBar([]))
    }

    @Test("a reset drops every kept model and what was pending on it")
    func coordinatorResetDropsModels() async {
        let api = MockAPIClient()
        api.stubbedPlaylists = [BaseItemDto(id: "pl1", name: "Soirée", type: .playlist)]
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "u1"
        let hub = LibraryHubCoordinator()
        let movies = hub.mediaModel(for: .movies, profileId: "p1")
        let series = hub.mediaModel(for: .series, profileId: "p1")
        let playlists = hub.folderModel(for: .playlists, profileId: "p1")
        await playlists.loadIfNeeded(source: .playlists, using: appState)
        hub.noteRefresh(.catalogue, except: .movies)
        let generation = hub.generation

        // The tab left the bar (e.g. a lowered age cap is about to post tier-1
        // with nobody forwarding it): nothing kept may come back latched.
        hub.reset()
        #expect(hub.generation != generation)

        let newMovies = hub.mediaModel(for: .movies, profileId: "p1")
        let newSeries = hub.mediaModel(for: .series, profileId: "p1")
        let newPlaylists = hub.folderModel(for: .playlists, profileId: "p1")
        #expect(newMovies !== movies)
        #expect(newSeries !== series)
        #expect(newPlaylists !== playlists)
        #expect(newSeries.pendingRefresh.take() == nil)
        // The new playlists model has loaded nothing: it fetches on its attach.
        await newPlaylists.loadIfNeeded(source: .playlists, using: appState)
        #expect(api.getPlaylistsCallCount == 2)
        // Kept again after the reset, until the next one.
        #expect(hub.mediaModel(for: .movies, profileId: "p1") === newMovies)
    }
}
