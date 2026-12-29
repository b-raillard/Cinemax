import Testing
import Foundation
import JellyfinAPI
@testable import CinemaxKit
@testable import Cinemax

/// The search screen's genre tiles: which genres, in which order, with which
/// picture — from one batch of titles.
@Suite("Search genre wall")
struct SearchGenreWallTests {

    private func title(_ id: String, _ genres: [String], series: Bool = false, picture: Bool = true) -> SearchGenreWall.Title {
        SearchGenreWall.Title(id: id, genres: genres, isSeries: series, backdropTag: picture ? "t-\(id)" : nil)
    }

    @Test("most titles first, the name settles a tie, capped")
    func orderAndCap() {
        let titles = [
            title("1", ["Drame", "Action"]), title("2", ["Drame"]), title("3", ["Comédie"]), title("4", ["Thriller", "Thriller"]),
        ]
        #expect(SearchGenreWall.tiles(from: titles).map(\.genre) == ["Drame", "Action", "Comédie", "Thriller"])
        #expect(SearchGenreWall.tiles(from: titles, limit: 2).map(\.genre) == ["Drame", "Action"])
    }

    @Test("every genre gets a different picture, the rarest choosing first")
    func distinctPictures() {
        // « Familial » has one title, which « Drame » would take if it went first.
        let titles = [title("a", ["Drame", "Familial"]), title("b", ["Drame"]), title("c", ["Drame", "Action"])]
        let tiles = SearchGenreWall.tiles(from: titles)
        let pictures = Dictionary(uniqueKeysWithValues: tiles.map { ($0.genre, $0.artwork?.itemId) })
        #expect(pictures["Familial"] == "a")
        #expect(pictures["Action"] == "c")
        #expect(pictures["Drame"] == "b")
    }

    @Test("the picture is a title naming the genre first, else the newest")
    func representativePicture() {
        let titles = [title("new", ["Drame", "Horreur"]), title("true", ["Horreur"]), title("x", ["Drame"], picture: false)]
        let horror = SearchGenreWall.tiles(from: titles).first { $0.genre == "Horreur" }
        #expect(horror?.artwork == .init(itemId: "true", tag: "t-true"))
    }

    @Test("no picture left: the tile stays, without one")
    func plainTile() {
        let tiles = SearchGenreWall.tiles(from: [title("1", ["Action", "Drame"]), title("2", ["Drame"], picture: false)])
        #expect(tiles.map(\.genre) == ["Drame", "Action"])
        #expect(tiles.map { $0.artwork == nil } == [true, false])
    }

    @Test("the tile opens the type holding most of the genre's titles, films on a tie")
    func opensTheRightType() {
        let titles = [
            title("1", ["Animation"], series: true), title("2", ["Animation"], series: true), title("3", ["Animation"]),
            title("4", ["Drame"], series: true), title("5", ["Drame"]), title("6", ["Reality"], series: true),
        ]
        let opens = Dictionary(uniqueKeysWithValues: SearchGenreWall.tiles(from: titles).map { ($0.genre, $0.opensSeries) })
        #expect(opens == ["Animation": true, "Drame": false, "Reality": true])
    }

    @Test("same batch, same tiles")
    func deterministic() {
        let genres = ["Action", "Drame", "Comédie", "Horreur", "Romance"]
        let titles = (0..<60).map { title("\($0)", [genres[$0 % 5], genres[($0 + 2) % 5]]) }
        #expect(SearchGenreWall.tiles(from: titles) == SearchGenreWall.tiles(from: titles))
    }

    @Test("a title without a backdrop of its own brings no picture")
    func readsTheItem() {
        var item = BaseItemDto()
        item.id = "m1"
        item.type = .series
        item.genres = ["Drame"]
        item.backdropImageTags = []
        #expect(SearchGenreWall.titles(from: [item, BaseItemDto()]) == [title("m1", ["Drame"], series: true, picture: false)])
    }

    // MARK: Layout

    @Test("columns follow the page's width: 2, 3, 4, and one at the largest text on a phone", arguments: [
        (375.0, 2), (402.0, 2), (590.0, 2), (750.0, 3), (834.0, 3), (1000.0, 3), (1210.0, 4), (1376.0, 4),
    ])
    func genreColumns(width: Double, columns: Int) {
        #expect(SearchLayout.genreColumns(width: width) == columns)
        #expect(SearchLayout.genreColumns(width: width, oneColumn: true) == (width < 600 ? 1 : columns))
        #expect(SearchLayout.genreLimit(columns: columns).isMultiple(of: columns))
    }

    @Test("as many posters per row as the app's adaptive grid", arguments: [
        (700.0, 4), (770.0, 4), (1146.0, 6), (1312.0, 7), (100.0, 1),
    ])
    func posterColumns(width: Double, columns: Int) {
        #expect(SearchLayout.posterColumns(contentWidth: width) == columns)
    }

    @Test("a card knows its own row's titles, the last short row included")
    func rowTitles() {
        #expect(SearchResultRows.rowTitles(["a", "b", "c", "d"], columns: 3)
            == [["a", "b", "c"], ["a", "b", "c"], ["a", "b", "c"], ["d"]])
        #expect(SearchResultRows.rowTitles([], columns: 3).isEmpty)
    }

    @Test("a new search keeps the results on screen; the loader is for the first one, or after a failure")
    func phases() {
        #expect(SearchPhase.make(isSearching: false, hasSearched: false, searchFailed: false) == .idle)
        #expect(SearchPhase.make(isSearching: true, hasSearched: false, searchFailed: false) == .loading)
        #expect(SearchPhase.make(isSearching: false, hasSearched: true, searchFailed: false) == .results)
        #expect(SearchPhase.make(isSearching: true, hasSearched: true, searchFailed: false) == .results)
        #expect(SearchPhase.make(isSearching: false, hasSearched: true, searchFailed: true) == .failed)
        // Apple TV, a recent search picked: its chip keeps the focus until the answer.
        #expect(SearchPhase.make(
            isSearching: true, hasSearched: false, searchFailed: false, holdsIdleFocus: true) == .idle)
        #expect(SearchPhase.make(
            isSearching: true, hasSearched: true, searchFailed: false, holdsIdleFocus: true) == .results)
        #expect(SearchPhase.make(isSearching: true, hasSearched: true, searchFailed: true) == .loading)
    }

    @Test("best titles first: one row on Apple TV and iPad, two on a phone, all of them without people")
    func resultBlocks() {
        func first(_ total: Int, _ columns: Int, compact: Bool = false, people: Bool = true, tv: Bool = false) -> Int {
            SearchResultBlocks.firstCount(total: total, columns: columns, isCompact: compact, hasPeople: people, isTV: tv)
        }
        #expect(first(28, 6, tv: true) == 6)
        #expect(first(28, 6, people: false, tv: true) == 6)
        #expect(first(2, 6, tv: true) == 2)
        #expect(first(28, 3, compact: true) == 6)
        #expect(first(28, 6) == 6)
        #expect(first(28, 3, compact: true, people: false) == 28)
    }
}

/// The tiles as the search screen holds them: one request, kept for the
/// session, never drawn for another account or another age limit.
@MainActor
@Suite("Search genre tiles — loading")
struct SearchGenreLoadingTests {

    private let adult = SearchViewModel.GenreWallKey(accountKey: "s|parent", maxContentAge: 0)
    private let child = SearchViewModel.GenreWallKey(accountKey: "s|parent", maxContentAge: 10)

    private func movie(_ id: String, _ genre: String) -> BaseItemDto {
        var item = BaseItemDto()
        item.id = id
        item.type = .movie
        item.genres = [genre]
        item.backdropImageTags = ["t"]
        return item
    }

    @Test("one lean request for the whole wall, asked once")
    func oneRequest() async {
        let api = MockAPIClient()
        api.stubbedLatestItems = [movie("1", "Drame"), movie("2", "Action")]
        let app = AppState.forTesting(api: api)
        let vm = SearchViewModel(defaults: .isolatedForTesting())
        #expect(vm.genreTiles(for: adult) == nil)

        await vm.loadGenres(for: adult, using: app)
        await vm.loadGenres(for: adult, using: app)

        #expect(vm.genreTiles(for: adult)?.map(\.genre) == ["Action", "Drame"])
        #expect(api.getItemsQueries.count == 1)
        #expect(api.getItemsQueries.first?.fieldSet == .genreArtwork)
        #expect(api.getItemsQueries.first?.limit == SearchGenreWall.batchLimit)
    }

    @Test("tiles built under another age limit are not drawn, not even while the new ones load")
    func ageLimitDropsTheTiles() async {
        let api = MockAPIClient()
        api.stubbedLatestItems = [movie("1", "Horreur")]
        let app = AppState.forTesting(api: api)
        let vm = SearchViewModel(defaults: .isolatedForTesting())
        await vm.loadGenres(for: adult, using: app)

        #expect(vm.genreTiles(for: child) == nil)
        api.stubbedLatestItems = [movie("2", "Animation")]
        await vm.loadGenres(for: child, using: app)
        #expect(vm.genreTiles(for: child)?.map(\.genre) == ["Animation"])
        #expect(vm.genreTiles(for: adult) == nil)
    }

    @Test("a failure is silent — no tiles — and asked again at the next visit")
    func failureRetries() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        let app = AppState.forTesting(api: api)
        let vm = SearchViewModel(defaults: .isolatedForTesting())
        await vm.loadGenres(for: adult, using: app)
        #expect(vm.genreTiles(for: adult) == [])
        #expect(!vm.searchFailed)

        api.shouldThrow = false
        api.stubbedLatestItems = [movie("1", "Drame")]
        await vm.loadGenres(for: adult, using: app)
        #expect(vm.genreTiles(for: adult)?.map(\.genre) == ["Drame"])
    }

    @Test("a refreshed catalogue asks again, the tiles staying meanwhile and through a failure")
    func refresh() async {
        let api = MockAPIClient()
        api.stubbedLatestItems = [movie("1", "Drame")]
        let app = AppState.forTesting(api: api)
        let vm = SearchViewModel(defaults: .isolatedForTesting())
        await vm.loadGenres(for: adult, using: app)

        vm.invalidateGenres()
        #expect(vm.genreTiles(for: adult)?.map(\.genre) == ["Drame"])
        api.shouldThrow = true
        await vm.loadGenres(for: adult, using: app)
        #expect(vm.genreTiles(for: adult)?.map(\.genre) == ["Drame"])
        api.shouldThrow = false
        api.stubbedLatestItems = [movie("1", "Action")]
        await vm.loadGenres(for: adult, using: app)
        #expect(vm.genreTiles(for: adult)?.map(\.genre) == ["Action"])
    }
}
