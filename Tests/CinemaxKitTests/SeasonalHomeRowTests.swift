import Foundation
import Testing
import JellyfinAPI
@testable import Cinemax
@testable import CinemaxKit

@Suite("Seasonal Home row")
@MainActor
struct SeasonalHomeRowTests {
    private let defaults = UserDefaults.isolatedForTesting()
    private let row = SeasonRow(titleKey: "season.halloween.row", genreCandidates: ["Horror", "Horreur"])

    private func item(
        _ id: String, _ kind: BaseItemKind = .movie, name: String? = nil,
        genres: [String]? = nil, tags: [String]? = nil
    ) -> BaseItemDto {
        var i = BaseItemDto(); i.id = id; i.name = name ?? id; i.type = kind
        i.genres = genres; i.tags = tags
        return i
    }

    private func appState(_ api: MockAPIClient) -> AppState {
        let s = AppState(apiClient: api, keychain: MockKeychain())
        s.currentUserId = "user1"
        return s
    }

    @Test("The row queries the server's spelling of the genre")
    func loadsMatchingGenre() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action", "Horreur"]
        api.stubbedLatestItems = [item("nosferatu")]
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(row)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.map(\.id) == ["nosferatu"])
        #expect(api.getItemsQueries.contains { $0.genres == ["Horreur"] })
    }

    @Test("« Films de Noël »: one `christmas` query with the match fields, read on the device")
    func filteredRow() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action", "Animation", "Familial"]
        api.stubbedTaggedItems = [
            item("klaus", genres: ["Animation"], tags: ["christmas"]),
            item("dash", .series, genres: ["Comédie"], tags: ["christmas", "holiday"]),
            item("hp", genres: ["Aventure", "Fantastique"], tags: ["christmas", "wizard"])
        ]
        let vm = HomeViewModel(defaults: defaults)
        let christmas = SeasonalThemeCatalogue.christmas.row!
        vm.setSeasonRow(christmas)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.map(\.id) == ["klaus", "dash"])
        let queries = api.getItemsQueries.filter { $0.tags != nil }
        #expect(queries.count == 1)
        #expect(queries.first?.tags == ["christmas"])
        #expect(queries.first?.genres == nil)
        #expect(queries.first?.fieldSet == .cardWithMatchFields)
        // The filter is cut AFTER: the server is always asked for « Tout voir »'s size.
        #expect(queries.first?.limit == SeasonRowLoader.fullLimit)
        // No genre-only query: the row is not « the family genre's newest ».
        #expect(!api.getItemsQueries.contains { $0.tags == nil && $0.genres != nil })
    }

    @Test("« Films de Noël » shows on a server without any family genre")
    func filteredRowWithoutFamilyGenre() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action", "Drame"]
        api.stubbedTaggedItems = [
            item("violent-night", genres: ["Action", "Comédie"], tags: ["christmas", "saving christmas"])
        ]
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(SeasonalThemeCatalogue.christmas.row)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.map(\.id) == ["violent-night"])
        // The genres ride on the items: the server's genre list is not asked.
        #expect(api.getGenresCallCount == 0)
    }

    @Test("« Films de Noël » hides on a failed or empty keyword query, no retry chip")
    func filteredRowFailureOrEmptyHides() async {
        let api = MockAPIClient()
        api.stubbedTaggedItems = [item("klaus", genres: ["Animation"], tags: ["christmas"])]
        api.shouldThrow = true
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(SeasonalThemeCatalogue.christmas.row)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.isEmpty)
        #expect(api.getItemsQueries.contains { $0.tags == ["christmas"] })

        api.shouldThrow = false
        api.stubbedTaggedItems = []
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.isEmpty)
    }

    @Test("No matching genre hides the row")
    func noMatchingGenreHidesTheRow() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Comédie"]
        api.stubbedLatestItems = [item("x")]
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(row)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.isEmpty)
        #expect(!api.getItemsQueries.contains { $0.genres == ["Comédie"] })
    }

    @Test("A matching genre with no items hides the row")
    func emptyGenreHidesTheRow() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Horror"]
        api.stubbedLatestItems = []
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(row)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.isEmpty)
    }

    @Test("A network failure hides the row, no retry chip")
    func failureHidesTheRow() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Horror"]
        api.shouldThrow = true
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(row)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.isEmpty)
    }

    @Test("Out of season: no request at all")
    func outOfSeasonNoRequest() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Horror"]
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(nil)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.isEmpty)
        #expect(api.getGenresCallCount == 0)
    }

    @Test("A fetch that lands after the row changed never writes")
    func staleFetchDoesNotWrite() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Horror"]
        let entered = TestLatch(), release = TestLatch()
        let late = [item("late")]
        api.getItemsHandler = { _ in
            entered.open()
            await release.wait()
            return (late, 1)
        }
        let vm = HomeViewModel(defaults: defaults)
        let state = appState(api)
        vm.setSeasonRow(row)
        let first = Task { await vm.refreshSeasonRow(using: state) }
        await entered.wait()
        vm.setSeasonRow(nil)                      // the season ended meanwhile
        await vm.refreshSeasonRow(using: state)
        release.open()
        await first.value
        #expect(vm.seasonRowItems.isEmpty)
    }

    @Test("In season, the season row's genre is not repeated as a genre row")
    func seasonGenreNotDuplicated() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action", "Horror"]
        api.stubbedLatestItems = [item("x")]
        HomeGenrePreferences.setSelectedGenres(["Action", "Horror"], in: defaults)
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(row)
        await vm.load(using: appState(api))
        #expect(vm.genreRows.map(\.genre) == ["Action"])
    }

    @Test("Out of season, the genre row stays")
    func genreRowOutOfSeason() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action", "Horror"]
        api.stubbedLatestItems = [item("x")]
        HomeGenrePreferences.setSelectedGenres(["Action", "Horror"], in: defaults)
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(nil)
        await vm.load(using: appState(api))
        #expect(vm.genreRows.map(\.genre) == ["Action", "Horror"])
    }

    @Test("A series tagged with the season's keyword joins the row without the genre")
    func taggedSeriesJoinsTheRow() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Horror"]
        api.stubbedLatestItems = [item("nosferatu"), item("scream")]
        api.stubbedTaggedItems = [item("mercredi", .series)]
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(SeasonRow(titleKey: "t", genreCandidates: ["Horror"], tagCandidates: ["halloween"]))
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.map(\.id) == ["nosferatu", "mercredi", "scream"])
        #expect(api.getItemsQueries.contains { $0.tags == ["halloween"] && $0.genres == nil })
    }

    @Test("Keywords alone fill the row when the library has no season genre")
    func tagsWithoutGenre() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Comédie"]
        api.stubbedTaggedItems = [item("hocus-pocus")]
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(SeasonRow(titleKey: "t", genreCandidates: ["Horror"], tagCandidates: ["halloween"]))
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.map(\.id) == ["hocus-pocus"])
    }

    @Test("Merge: keyword hits first, deduplicated, films and series alternate, capped")
    func mixAlternatesKinds() {
        let merged = SeasonRowMix.merge(
            tagged: [item("hp"), item("mercredi", .series)],
            genre: [item("a"), item("b"), item("hp"), item("c"), item("hill-house", .series)],
            limit: 5
        )
        #expect(merged.map(\.id) == ["hp", "mercredi", "a", "hill-house", "b"])
    }

    // MARK: - « Films de Noël »: the filter

    private var christmasFilter: SeasonRowFilter { SeasonalThemeCatalogue.christmas.row!.filter! }

    /// The 16 titles tagged `christmas` on the owner's NAS (Jellyfin 12.4.0,
    /// read 2026-11-30: `Tags=christmas&Fields=Tags,Genres,OriginalTitle`),
    /// names, original titles, kinds, genres and tags as the server returned
    /// them. The Harry Potter films carry 21 to 31 tags each, none of them a
    /// Christmas sign besides the bare keyword: the four they all share stand
    /// for them.
    private struct NASTitle {
        let name: String
        let originalTitle: String
        let genres: [String]
        let tags: [String]
        var kind: BaseItemKind = .movie
    }

    private static let potterTags = ["wizard", "witch", "magic", "christmas"]

    private static func potter(_ name: String, _ originalTitle: String) -> NASTitle {
        NASTitle(name: name, originalTitle: originalTitle, genres: ["Aventure", "Fantastique"], tags: potterTags)
    }

    private static let nasTitles: [NASTitle] = [
        NASTitle(name: "Violent Night", originalTitle: "Violent Night", genres: ["Action", "Comédie"], tags: [
            "holiday", "santa claus", "mercenary", "saving christmas", "booby trap", "questioning",
            "duringcreditsstinger", "christmas", "audacious"
        ]),
        NASTitle(name: "Noël à la page", originalTitle: "Clashing Through the Snow", genres: ["Romance", "Comédie"], tags: [
            "co-workers relationship", "duringcreditsstinger", "christmas", "enemies to lovers", "holiday road trip"
        ]),
        NASTitle(
            name: "Un Noël à Ashford", originalTitle: "Coming Home for Christmas",
            genres: ["Téléfilm", "Romance", "Comédie"], tags: ["holiday", "virginia", "christmas"]
        ),
        NASTitle(name: "Esprit de famille", originalTitle: "The Family Stone", genres: ["Comédie", "Drame", "Romance"], tags: [
            "big family", "christmas", "christmas romance", "christmas tradition", "cliché", "comedy of errors",
            "connecticut", "engagement ring", "falling in love", "family relationships", "fish out of water",
            "holiday", "unassuming", "hilarious"
        ]),
        NASTitle(name: "Hawkeye", originalTitle: "Hawkeye", genres: ["Action & Adventure", "Comédie", "Drame"], tags: [
            "based on comic", "buddy comedy", "christmas", "crime fighter", "holiday", "marvel cinematic universe (mcu)",
            "miniseries", "new york city", "sign languages", "superhero", "suspenseful", "witty"
        ], kind: .series),
        NASTitle(
            name: "L'âge de glace fête Noël", originalTitle: "Ice Age: A Mammoth Christmas",
            genres: ["Animation", "Familial", "Téléfilm"], tags: ["christmas", "holiday", "prehistory", "short film"]
        ),
        NASTitle(name: "Panique à Noël", originalTitle: "Hvis ingen går i fella", genres: ["Animation", "Comédie", "Familial"], tags: [
            "cgi-live action hybrid", "christmas", "human animal relationship", "hunt", "live action and animation",
            "mice", "mouse"
        ]),
        NASTitle(name: "Silent Night, Deadly Night", originalTitle: "Silent Night, Deadly Night", genres: ["Horreur", "Thriller"], tags: [
            "axe murder", "chainsaw kill", "christmas", "christmas horror", "dead parents", "death of parent",
            "detached", "festive", "gore", "holiday", "holiday horror", "horror", "inner voice", "love story",
            "psychological", "psychological horror", "reboot", "remake", "romance", "santa", "shotgun murder",
            "slasher", "trauma", "vindictive"
        ]),
        NASTitle(name: "Iron Man 3", originalTitle: "Iron Man 3", genres: ["Action", "Aventure", "Science-Fiction"], tags: [
            "aftercreditsstinger", "america", "based on comic", "billionaire", "california", "christmas", "malibu",
            "marvel cinematic universe (mcu)", "sequel", "superhero", "tennessee", "war on terror"
        ]),
        potter("Harry Potter et la Chambre des secrets", "Harry Potter and the Chamber of Secrets"),
        potter("Harry Potter et la Coupe de feu", "Harry Potter and the Goblet of Fire"),
        potter("Harry Potter et le Prince de sang-mêlé", "Harry Potter and the Half-Blood Prince"),
        potter("Harry Potter et le Prisonnier d'Azkaban", "Harry Potter and the Prisoner of Azkaban"),
        potter("Harry Potter et les Reliques de la Mort - 1ère partie", "Harry Potter and the Deathly Hallows: Part 1"),
        potter("Harry Potter et les Reliques de la Mort - 2ème partie", "Harry Potter and the Deathly Hallows: Part 2"),
        potter("Harry Potter et l'Ordre du Phénix", "Harry Potter and the Order of the Phoenix")
    ]

    private func nasTitle(_ name: String) -> NASTitle {
        Self.nasTitles.first { $0.name == name }!
    }

    @Test("The NAS's 16 `christmas` titles: the 7 Christmas films kept, Harry Potter, Iron Man 3 and the horror out")
    func nasTable() {
        let items = Self.nasTitles.enumerated().map { index, title in
            var dto = item("nas-\(index)", title.kind, name: title.name, genres: title.genres, tags: title.tags)
            dto.originalTitle = title.originalTitle
            return dto
        }
        #expect(christmasFilter.kept(items).map(\.name) == [
            "Violent Night", "Noël à la page", "Un Noël à Ashford", "Esprit de famille", "Hawkeye",
            "L'âge de glace fête Noël", "Panique à Noël"
        ])
    }

    @Test("On the NAS, Panique à Noël is kept without any tag sign, Hawkeye by `holiday` alone")
    func nasDecidingSigns() {
        let filter = christmasFilter
        let tagOnly = { (title: NASTitle) in
            filter.keeps(name: nil, originalTitle: nil, genres: [], tags: title.tags)
        }
        // Panique à Noël: no tag sign — its family genres and its title decide.
        let panique = nasTitle("Panique à Noël")
        #expect(!tagOnly(panique))
        #expect(filter.keeps(name: panique.name, originalTitle: panique.originalTitle, genres: panique.genres, tags: panique.tags))
        #expect(filter.keeps(name: "X", originalTitle: nil, genres: panique.genres, tags: panique.tags))
        #expect(filter.keeps(name: panique.name, originalTitle: nil, genres: ["Comédie"], tags: panique.tags))
        // Hawkeye: no family genre, no title word — `holiday` is its only sign.
        let hawkeye = nasTitle("Hawkeye")
        #expect(filter.keeps(name: hawkeye.name, originalTitle: hawkeye.originalTitle, genres: hawkeye.genres, tags: hawkeye.tags))
        let withoutHoliday = hawkeye.tags.filter { $0 != "holiday" }
        #expect(!filter.keeps(name: hawkeye.name, originalTitle: hawkeye.originalTitle, genres: hawkeye.genres, tags: withoutHoliday))
    }

    @Test("Each sign on its own: a family genre, another Christmas tag, a title")
    func eachSignAlone() {
        let filter = christmasFilter
        #expect(filter.keeps(name: "Klaus", originalTitle: nil, genres: ["Familie"], tags: ["christmas"]))
        #expect(filter.keeps(name: "X", originalTitle: nil, genres: ["Action"], tags: ["christmas", "santa claus"]))
        #expect(filter.keeps(name: "X", originalTitle: nil, genres: ["Action"], tags: ["christmas", "xmas"]))
        #expect(filter.keeps(name: "X", originalTitle: nil, genres: ["Drame"], tags: ["christmas", "christmas eve"]))
        #expect(filter.keeps(name: "Un Noël à Ashford", originalTitle: nil, genres: ["Romance"], tags: ["christmas"]))
        // The bare keyword is never its own second sign.
        #expect(!filter.keeps(name: "Iron Man 3", originalTitle: nil, genres: ["Action"], tags: ["christmas", "superhero"]))
    }

    @Test("The keyword is required: `santa claus` or `christmas party` alone stays out")
    func keywordRequired() {
        let filter = christmasFilter
        // Taxi 3 carries `santa claus` but not `christmas`; Die Hard `christmas party`.
        #expect(!filter.keeps(name: "Taxi 3", originalTitle: nil, genres: ["Action", "Comédie"], tags: ["santa claus"]))
        #expect(!filter.keeps(name: "Piège de cristal", originalTitle: "Die Hard", genres: ["Action"], tags: ["christmas party"]))
        #expect(!filter.keeps(name: "Joyeux Noël", originalTitle: nil, genres: ["Familial"], tags: []))
    }

    @Test("Horror is out in its three metadata languages, whatever the other signs")
    func horrorOut() {
        let filter = christmasFilter
        let signs = ["christmas", "holiday", "santa claus"]
        for genre in ["Horror", "Horreur", "Épouvante-horreur", "epouvante", "HORROR"] {
            #expect(!filter.keeps(name: "Black Christmas", originalTitle: nil, genres: [genre, "Familial"], tags: signs))
        }
    }

    @Test("Title words and tags fold case and accents; the original title counts too")
    func foldsCaseAndAccents() {
        let filter = christmasFilter
        #expect(filter.keeps(name: "UN NOEL À LA FERME", originalTitle: nil, genres: ["Drame"], tags: ["Christmas"]))
        #expect(filter.keeps(name: "Der Weihnachtsmann", originalTitle: nil, genres: ["Drame"], tags: ["CHRISTMAS"]))
        #expect(filter.keeps(name: "Le Prince de l'Avent", originalTitle: "A Christmas Prince", genres: ["Romance"], tags: ["christmas"]))
        #expect(filter.keeps(name: "X", originalTitle: nil, genres: ["FAMILIAL"], tags: ["christmas"]))
        #expect(filter.keeps(name: "X", originalTitle: nil, genres: ["Drame"], tags: ["christmas", "Saving Christmas"]))
        #expect(!filter.keeps(name: "Le Prince de l'Avent", originalTitle: nil, genres: ["Romance"], tags: ["christmas"]))
    }

    @Test("The row is cut AFTER the filter: 20 Harry Potter newer than Violent Night leave it in")
    func capAfterFilter() async throws {
        let api = MockAPIClient()
        let potter = (0..<20).map {
            item("hp-\($0)", genres: ["Aventure", "Fantastique"], tags: Self.potterTags)
        }
        let kept = (0..<18).map { item("noel-\($0)", genres: ["Familial"], tags: ["christmas"]) }
        let violentNight = item("violent-night", genres: ["Action", "Comédie"], tags: ["christmas", "saving christmas"])
        api.stubbedTaggedItems = potter + [violentNight]
        let state = appState(api)
        let row = SeasonalThemeCatalogue.christmas.row!
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(row)
        await vm.refreshSeasonRow(using: state)
        #expect(vm.seasonRowItems.map(\.id) == ["violent-night"])

        // More kept hits than the row holds: newest first, cut at the row's size;
        // « Tout voir » (the same function at `fullLimit`) keeps them all.
        api.stubbedTaggedItems = potter + kept + [violentNight]
        await vm.refreshSeasonRow(using: state)
        #expect(vm.seasonRowItems.map(\.id) == Array(kept.prefix(SeasonRowLoader.rowLimit)).map(\.id))
        let all = try await SeasonRowLoader.items(
            for: row, limit: SeasonRowLoader.fullLimit, userId: "user1", appState: state
        )
        #expect(all.map(\.id) == (kept + [violentNight]).map(\.id))
    }

    @Test("In season, « Films de Noël » leaves every genre row, Familial and Animation included")
    func christmasKeepsGenreRows() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Animation", "Familial"]
        api.stubbedLatestItems = [item("x")]
        HomeGenrePreferences.setSelectedGenres(["Animation", "Familial"], in: defaults)
        let vm = HomeViewModel(defaults: defaults)
        vm.setSeasonRow(SeasonalThemeCatalogue.christmas.row)
        await vm.load(using: appState(api))
        #expect(vm.genreRows.map(\.genre) == ["Animation", "Familial"])
    }

    @Test("Halloween keeps its two queries with card fields, no filter")
    func halloweenUnchanged() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Horreur"]
        api.stubbedLatestItems = [item("nosferatu")]
        api.stubbedTaggedItems = [item("mercredi", .series)]
        let vm = HomeViewModel(defaults: defaults)
        let halloween = SeasonalThemeCatalogue.halloween.row!
        #expect(halloween.filter == nil)
        vm.setSeasonRow(halloween)
        await vm.refreshSeasonRow(using: appState(api))
        #expect(vm.seasonRowItems.map(\.id) == ["nosferatu", "mercredi"])
        let tagged = api.getItemsQueries.filter { $0.tags != nil }
        #expect(tagged.count == 1)
        #expect(tagged.first?.fieldSet == .card)
        #expect(tagged.first?.limit == SeasonRowLoader.rowLimit)
        #expect(api.getItemsQueries.contains { $0.genres == ["Horreur"] && $0.fieldSet == .card })
    }
}
