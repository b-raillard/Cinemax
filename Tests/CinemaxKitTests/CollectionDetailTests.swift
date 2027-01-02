import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

/// Verrouille la fiche de collection.
///
/// Un BoxSet empruntait la chrome d'une œuvre : titre, Lecture, favori / vu /
/// playlist, « Titres similaires » — sans année, durée, genre ni résumé (un
/// BoxSet n'en porte aucun) et, surtout, sans la liste de ce qu'il contient,
/// qui est la seule chose qu'on vient y chercher. Appuyer sur Lecture ouvrait
/// le lecteur puis accusait le SERVEUR pour un flux qui n'a jamais existé.
@MainActor
@Suite("Fiche de collection")
struct CollectionDetailTests {

    /// Sert un BoxSet sur `getItem`, et ses membres sur `getItems`.
    private func makeAPI(children: [(id: String, name: String, year: Int)]) -> MockAPIClient {
        let api = MockAPIClient()
        api.getItemHandler = { id in
            var item = BaseItemDto()
            item.id = id
            item.name = "Wonder Woman - Saga"
            item.type = .boxSet
            return item
        }
        let payload: [BaseItemDto] = children.map { spec in
            var item = BaseItemDto()
            item.id = spec.id
            item.name = spec.name
            item.type = .movie
            item.productionYear = spec.year
            return item
        }
        api.getItemsHandler = { _ in (items: payload, totalCount: payload.count) }
        return api
    }

    /// `loadCollectionChildren` est une tâche latérale : on lui laisse le temps
    /// d'atterrir sans se reposer sur un délai fixe.
    private func waitForChildren(_ vm: MediaDetailViewModel) async {
        for _ in 0..<200 {
            if !vm.collectionChildren.isEmpty { return }
            await Task.yield()
        }
    }

    @Test("Une collection charge ce qu'elle contient")
    func boxSetLoadsItsMembers() async {
        let api = makeAPI(children: [
            (id: "c1", name: "Wonder Woman", year: 2017),
            (id: "c2", name: "Wonder Woman 1984", year: 2020)
        ])
        let appState = AppState.forTesting(api: api)
        let vm = MediaDetailViewModel(itemId: "box1", itemType: .boxSet)

        await vm.load(using: appState, loc: LocalizationManager())
        await waitForChildren(vm)

        #expect(vm.resolvedType == .boxSet)
        #expect(vm.collectionChildren.count == 2)
    }

    /// Recette du 2026-12-31 (A3 / A19) : un film marqué ou lu depuis la fiche
    /// gardait son ancienne coche, et « Tout lire » repartait du mauvais film.
    @Test("Après une lecture ou une marque, les films de la collection sont à jour")
    func membersFollowTheServer() async {
        let api = makeAPI(children: [
            (id: "c1", name: "Wonder Woman", year: 2017),
            (id: "c2", name: "Wonder Woman 1984", year: 2020)
        ])
        let appState = AppState.forTesting(api: api)
        let vm = MediaDetailViewModel(itemId: "box1", itemType: .boxSet)
        await vm.load(using: appState, loc: LocalizationManager())
        await vm.collectionTask?.value
        func start() -> Int? {
            CollectionPlayTarget.startIndex(playedFlags: vm.collectionChildren.map { $0.userData?.isPlayed == true })
        }
        func played(_ value: Bool) -> UserItemDataDto {
            var data = UserItemDataDto(key: "k")
            data.isPlayed = value
            return data
        }

        api.stubbedUserData = ["c1": played(true), "c2": played(false)]
        await vm.refreshAfterPlayback(using: appState)
        #expect(start() == 1)

        api.stubbedUserData = ["c1": played(true), "c2": played(true)]
        await vm.refreshAfterPlayback(using: appState)
        #expect(vm.collectionChildren.allSatisfy { $0.userData?.isPlayed == true })
        #expect(start() == 0)
        // Les fiches elles-mêmes et leur ordre ne bougent pas.
        #expect(vm.collectionChildren.map(\.name) == ["Wonder Woman", "Wonder Woman 1984"])
    }

    /// Une collection n'a rien à quoi être « semblable » : la requête coûtait
    /// un aller-retour pour remplir une rangée que la fiche ne dessine plus.
    @Test("Une collection ne demande pas de titres similaires")
    func boxSetSkipsSimilarItems() async {
        let api = makeAPI(children: [(id: "c1", name: "Wonder Woman", year: 2017)])
        let appState = AppState.forTesting(api: api)
        let vm = MediaDetailViewModel(itemId: "box1", itemType: .boxSet)

        await vm.load(using: appState, loc: LocalizationManager())

        #expect(api.getSimilarItemsCallCount == 0)
        #expect(vm.similarItems.isEmpty)
    }

    /// Contrôle apparié : un film, lui, garde son comportement d'origine.
    @Test("Un film garde ses titres similaires")
    func movieStillAsksForSimilarItems() async {
        let api = MockAPIClient()
        api.getItemHandler = { id in
            var item = BaseItemDto()
            item.id = id
            item.name = "Matrix Resurrections"
            item.type = .movie
            return item
        }
        let appState = AppState.forTesting(api: api)
        let vm = MediaDetailViewModel(itemId: "m1", itemType: .movie)

        await vm.load(using: appState, loc: LocalizationManager())
        // A side task since the audit of 2026-09-22 (P1): awaited, not raced.
        await vm.similarTask?.value

        #expect(api.getSimilarItemsCallCount == 1)
        #expect(vm.collectionChildren.isEmpty)
    }
}

/// Verrouille la règle de « Tout lire ».
@Suite("Collection — point de départ de « Tout lire »")
struct CollectionPlayTargetTests {

    @Test("Une collection vide n'a rien à lire")
    func emptyCollectionHasNoTarget() {
        #expect(CollectionPlayTarget.startIndex(playedFlags: []) == nil)
    }

    @Test("Rien de vu : on commence au début")
    func nothingWatchedStartsAtTheBeginning() {
        #expect(CollectionPlayTarget.startIndex(playedFlags: [false, false, false]) == 0)
    }

    @Test("On reprend au premier titre non terminé")
    func resumesAtTheFirstUnfinished() {
        #expect(CollectionPlayTarget.startIndex(playedFlags: [true, true, false]) == 2)
    }

    /// Un trou au milieu compte : le premier non vu est le bon point de reprise,
    /// pas le premier après le dernier vu.
    @Test("Un titre sauté est repris avant la suite")
    func aSkippedTitleComesFirst() {
        #expect(CollectionPlayTarget.startIndex(playedFlags: [true, false, true]) == 1)
    }

    /// Le repli qui compte : `getNextUp` ne renvoie rien précisément sur la
    /// série qu'on vient de terminer. Sans ce repli, une saga vue en entier
    /// refuserait de se lire.
    @Test("Une saga vue en entier se rejoue depuis le début")
    func fullyWatchedReplaysFromTheStart() {
        #expect(CollectionPlayTarget.startIndex(playedFlags: [true, true, true]) == 0)
    }
}

/// Locks the « Bibliothèque » hub's Collections rubrique: EVERY collection of
/// the user, wherever it lives — Home's « Collections » rail query
/// (`HomeViewModel`) without its `limit: 20`.
@MainActor
@Suite("Library hub collections")
struct LibraryHubCollectionsTests {

    @Test("the Collections source asks for every BoxSet, by name, unlimited and uncounted")
    func collectionsSourceAsksEveryBoxSet() async throws {
        let api = MockAPIClient()
        api.stubbedItems = [
            BaseItemDto(id: "box1", name: "Alien - Saga", type: .boxSet),
            BaseItemDto(id: "box2", name: "Wonder Woman - Saga", type: .boxSet)
        ]
        let model = FolderBrowseViewModel()

        await model.load(source: .collections, using: AppState.forTesting(api: api))

        guard case .loaded(let folders) = model.state else {
            Issue.record("expected the collections, got \(model.state)")
            return
        }
        #expect(folders.count == 2)
        let query = try #require(api.getItemsQueries.last)
        // Every collection of the user, wherever it lives: no parent.
        #expect(query.parentId == nil)
        #expect(query.includeItemTypes == [.boxSet])
        #expect(query.limit == nil)
        #expect(query.sortBy == [.sortName])
        #expect(query.sortOrder == [.ascending])
        #expect(query.enableTotalRecordCount == false)
        #expect(query.fieldSet == .card)
    }

    @Test("no collection on the server is the empty state, not an error")
    func collectionsEmptyIsEmpty() async {
        let api = MockAPIClient()
        let model = FolderBrowseViewModel()

        await model.load(source: .collections, using: AppState.forTesting(api: api))

        guard case .empty = model.state else {
            Issue.record("expected the empty state, got \(model.state)")
            return
        }
    }

    /// Sweep D-1: with the server down, Films said « Serveur injoignable… »
    /// and Collections / Playlists, in the same hub, the generic « Une erreur
    /// est survenue » — the folder model dropped the error it caught.
    @Test("an unreachable server is the network message on Collections and Playlists, like Films",
          arguments: [LibraryFolderBrowseScreen.Source.collections, .playlists])
    func unreachableServerIsTheNetworkMessage(source: LibraryFolderBrowseScreen.Source) async throws {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        let model = FolderBrowseViewModel()

        await model.load(source: source, using: AppState.forTesting(api: api))

        guard case .failed(let failure) = model.state else {
            Issue.record("expected the error state, got \(model.state)")
            return
        }
        let loc = LocalizationManager()
        #expect(loc.userFacingMessage(for: try #require(failure)) == loc.localized("error.network"))
    }
}
