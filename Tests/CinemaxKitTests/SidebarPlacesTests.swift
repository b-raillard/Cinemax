import Foundation
import JellyfinAPI
import Testing
@testable import Cinemax

/// The iPad sidebar's own entries: what the server has, minus the menu's tabs.
@Suite("iPad sidebar places")
struct SidebarPlacesTests {
    private static let everything: [String?] = ["movies", "tvshows", "boxsets", "playlists"]
    private static let defaultTabs: [ResolvedTab.Destination] = [
        .home, .mediaLibrary(.movie), .mediaLibrary(.series), .search, .settings
    ]

    @Test("Films and Séries as tabs: neither is repeated")
    func defaultMenu() {
        #expect(SidebarPolicy.libraryPlaces(tabs: Self.defaultTabs, collectionTypes: Self.everything)
            == [.collections, .playlists, .favorites])
    }

    @Test("One « Bibliothèque » tab: its four rubriques are offered")
    func hubMenu() {
        #expect(SidebarPolicy.libraryPlaces(tabs: [.home, .libraryHub, .liveTv, .search, .settings],
                                            collectionTypes: Self.everything)
            == [.movies, .series, .collections, .playlists, .favorites])
    }

    @Test("A library menu: what each library tab shows is not repeated")
    func libraryMenu() {
        let tabs: [ResolvedTab.Destination] = [
            .home, .libraryView(id: "1", name: "Cinéma", kind: .movie),
            .libraryFolders(id: "2", name: "Playlists", isPlaylist: true), .settings
        ]
        #expect(SidebarPolicy.libraryPlaces(tabs: tabs, collectionTypes: Self.everything)
            == [.series, .collections, .favorites])
    }

    @Test("Only what the server has")
    func onlyWhatExists() {
        let bare: [ResolvedTab.Destination] = [.home, .settings]
        #expect(SidebarPolicy.libraryPlaces(tabs: bare, collectionTypes: ["movies", "music"]) == [.movies, .favorites])
        // A mixed library holds films and series.
        #expect(SidebarPolicy.libraryPlaces(tabs: bare, collectionTypes: [nil]) == [.movies, .series, .favorites])
        #expect(SidebarPolicy.libraryPlaces(tabs: bare, collectionTypes: nil) == [.favorites])
    }

    @Test("Genres sorted for a reader, without blanks, bounded")
    func genres() {
        #expect(SidebarPolicy.genrePlaces(["Western", "", "comédie", "Action"])
            == [.genre("Action"), .genre("comédie"), .genre("Western")])
        let many = (0..<200).map { "G\($0)" }
        #expect(SidebarPolicy.genrePlaces(many).count == SidebarPolicy.genreLimit)
    }

    @MainActor
    @Test("A failed refresh keeps the account's answer; another account never sees it")
    func contentBelongsToOneAccount() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action"]
        api.stubbedUserViews = [BaseItemDto(collectionType: .movies)]
        let content = SidebarContent()
        await content.load(accountKey: "s|a", userId: "a", api: api)
        #expect(content.genres == ["Action"])
        #expect(content.collectionTypes == ["movies"])

        api.shouldThrow = true
        await content.load(accountKey: "s|a", userId: "a", api: api)
        #expect(content.genres == ["Action"])

        await content.load(accountKey: "s|b", userId: "b", api: api)
        #expect(content.accountKey == "s|b")
        #expect(content.genres.isEmpty)
        #expect(content.collectionTypes == nil)
    }
}
