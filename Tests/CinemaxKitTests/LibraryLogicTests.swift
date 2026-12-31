import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

// MARK: - LibrarySortFilterState

@Suite("LibrarySortFilterState")
struct LibrarySortFilterStateTests {

    @Test("expandedYears expands each selected decade into its 10 years, sorted")
    func expandedYearsTwoDecades() {
        var state = LibrarySortFilterState()
        state.selectedDecades = [2000, 1980] // insertion order must not matter

        let years = state.expandedYears
        #expect(years == Array(1980...1989) + Array(2000...2009))
        #expect(years?.count == 20)
    }

    @Test("expandedYears is nil when no decade is selected")
    func expandedYearsEmpty() {
        let state = LibrarySortFilterState()
        #expect(state.selectedDecades.isEmpty)
        #expect(state.expandedYears == nil)
    }

    /// The Apple TV sort pill reads its label here: a sort offered without its
    /// own label showed « Date d'ajout » while the grid was sorted by length.
    @Test("each sort offered has its own label, « Durée » included")
    func sortLabels() {
        #expect(LibrarySortOption.labelKey(for: .runtime) == "sort.runtime")
        let labels = LibrarySortOption.all.map { LibrarySortOption.labelKey(for: $0.value) }
        #expect(labels == LibrarySortOption.all.map(\.labelKey))
        #expect(Set(labels).count == LibrarySortOption.all.count)
        #expect(LibrarySortOption.labelKey(for: LibrarySortFilterState().sortBy) == "sort.dateAdded")
    }

    @Test("default state is neither filtered nor non-default")
    func defaultState() {
        let state = LibrarySortFilterState()
        #expect(!state.isFiltered)
        #expect(!state.isNonDefault)
    }

    @Test("sort-only changes flip isNonDefault but not isFiltered")
    func sortOnlyChanges() {
        var state = LibrarySortFilterState()
        state.sortBy = .sortName
        #expect(!state.isFiltered)
        #expect(state.isNonDefault)

        state = LibrarySortFilterState()
        state.sortAscending = true
        #expect(!state.isFiltered)
        #expect(state.isNonDefault)
    }

    @Test("each server-side filter counts and filters; a rating is one, a language is one whatever its codes")
    func activeFilterCount() {
        var state = LibrarySortFilterState()
        #expect(state.activeFilterCount == 0)
        #expect(state.mediaFilter == ItemMediaFilter())

        state.show4KOnly = true
        #expect(state.activeFilterCount == 1)
        state.minRating = 6
        state.minRating = 8
        #expect(state.activeFilterCount == 2)
        state.audioLanguages["fr"] = ["fre", "fra"]
        state.subtitleLanguages["fr"] = ["fre"]
        state.subtitleLanguages["en"] = ["eng"]
        #expect(state.activeFilterCount == 5)
        #expect(state.isFiltered && state.isNonDefault)
        state.selectedGenres = ["Action", "Drame"]
        state.selectedDecades = [1990]
        state.showUnwatchedOnly = true
        #expect(state.activeFilterCount == 9)
    }

    @Test("genre / unwatched / decade filters flip both isFiltered and isNonDefault")
    func filterChanges() {
        var state = LibrarySortFilterState()
        state.selectedGenres = ["Action"]
        #expect(state.isFiltered)
        #expect(state.isNonDefault)

        state = LibrarySortFilterState()
        state.showUnwatchedOnly = true
        #expect(state.isFiltered)
        #expect(state.isNonDefault)

        state = LibrarySortFilterState()
        state.selectedDecades = [1990]
        #expect(state.isFiltered)
        #expect(state.isNonDefault)
    }
}

// MARK: - LibraryFilterChoices

@Suite("Library filter choices")
struct LibraryFilterChoicesTests {
    @Test("4K: films everywhere, series and mixed libraries from Jellyfin 12, an unknown version is an old one")
    func offers4K() {
        let old = ServerVersion(10, 11, 11), new = ServerVersion(12)
        #expect([nil, old, new].allSatisfy { LibraryFilterChoices.offers4K(itemType: .movie, version: $0) })
        for kind in [BaseItemKind.series, nil] {
            #expect(!LibraryFilterChoices.offers4K(itemType: kind, version: nil))
            #expect(!LibraryFilterChoices.offers4K(itemType: kind, version: old))
            #expect(LibraryFilterChoices.offers4K(itemType: kind, version: new))
        }
    }

    private func names(_ codes: [String], _ locale: String) -> [String] {
        LibraryFilterChoices.languages(
            codes: codes, locale: Locale(identifier: locale), unspecifiedName: "Non précisée"
        ).map(\.name)
    }

    @Test("One chip per language, whatever its codes, which are all sent back")
    func oneChipPerLanguage() {
        let languages = LibraryFilterChoices.languages(
            codes: ["fre", "eng", "fra"], locale: Locale(identifier: "fr"), unspecifiedName: "?"
        )
        #expect(languages.map(\.id) == ["en", "fr"])
        #expect(languages.map(\.codes) == [["eng"], ["fra", "fre"]])
    }

    @Test("Names in the app's language, in its order; the tracks without a language last")
    func namesAndOrder() {
        let codes = ["und", "swe", "ger", "fre", "eng", "mul", "qaa"]
        #expect(names(codes, "fr") == ["Allemand", "Anglais", "Français", "QAA", "Suédois", "Non précisée"])
        #expect(names(codes, "de") == ["Deutsch", "Englisch", "Französisch", "QAA", "Schwedisch", "Non précisée"])
    }

    @Test("Nothing to choose between: no chip at all")
    func nothingToChoose() {
        #expect(names([], "fr").isEmpty)
        #expect(names(["und"], "fr").isEmpty)
    }
}

// MARK: - Episode navigation (free functions in PlayLink.swift)

@Suite("Episode navigation")
struct EpisodeNavigationTests {

    private func makeEpisode(id: String?, name: String) -> BaseItemDto {
        var ep = BaseItemDto()
        ep.id = id
        ep.name = name
        return ep
    }

    private var episodes: [BaseItemDto] {
        [
            makeEpisode(id: "ep-1", name: "One"),
            makeEpisode(id: "ep-2", name: "Two"),
            makeEpisode(id: "ep-3", name: "Three")
        ]
    }

    @Test("first episode has no previous, last has no next, middle has both")
    func neighbors() {
        let first = buildEpisodeNavigation(for: "ep-1", in: episodes)
        #expect(first.previous == nil)
        #expect(first.next?.id == "ep-2")
        #expect(first.navigator != nil)

        let middle = buildEpisodeNavigation(for: "ep-2", in: episodes)
        #expect(middle.previous?.id == "ep-1")
        #expect(middle.next?.id == "ep-3")
        #expect(middle.navigator != nil)

        let last = buildEpisodeNavigation(for: "ep-3", in: episodes)
        #expect(last.previous?.id == "ep-2")
        #expect(last.next == nil)
        #expect(last.navigator != nil)
    }

    @Test("unknown episode id yields nils")
    func unknownID() {
        let nav = buildEpisodeNavigation(for: "nope", in: episodes)
        #expect(nav.previous == nil)
        #expect(nav.next == nil)
        #expect(nav.navigator == nil)
    }

    @Test("single-episode season yields nil/nil even for the present episode")
    func singleEpisode() {
        let only = [makeEpisode(id: "ep-1", name: "One")]
        let nav = buildEpisodeNavigation(for: "ep-1", in: only)
        #expect(nav.previous == nil)
        #expect(nav.next == nil)
        #expect(nav.navigator == nil)
    }

    @Test("precomputeEpisodeRefs skips episodes without an id")
    func precomputeSkipsNilIDs() {
        let list = [
            makeEpisode(id: "ep-1", name: "One"),
            makeEpisode(id: nil, name: "Ghost"),
            makeEpisode(id: "ep-2", name: "Two")
        ]
        let (refs, indexByID) = precomputeEpisodeRefs(list)
        #expect(refs.map(\.id) == ["ep-1", "ep-2"])
        #expect(refs.map(\.title) == ["One", "Two"])
        #expect(indexByID == ["ep-1": 0, "ep-2": 1])
    }

    /// The navigator is a PURE neighbor lookup — and that is enforced by its
    /// type, not by this test: `EpisodeNavigator` is non-`async` and
    /// `buildEpisodeNavigation` takes no API client, so no negotiation can
    /// happen here even by accident. It used to negotiate `PlaybackInfo` with
    /// the native AVPlayer engine's device profile (that engine is gone) — the
    /// VLC path discarded that result and re-negotiated,
    /// paying an extra `getItem` + PlaybackInfo round-trip on every episode
    /// transition AND orphaning the live stream that negotiation opened
    /// (`isAutoOpenLiveStream`, never referenced by any stop report). Each
    /// player owns its own negotiation now.
    @Test("navigator resolves a target's neighbors, nil for unknown ids")
    func navigatorResolvesTarget() {
        let nav = buildEpisodeNavigation(for: "ep-1", in: episodes).navigator

        let resolved = nav?("ep-3")
        #expect(resolved?.0?.id == "ep-2") // new previous
        #expect(resolved?.1 == nil)        // last episode → no next

        let middle = nav?("ep-2")
        #expect(middle?.0?.id == "ep-1")
        #expect(middle?.1?.id == "ep-3")

        let unknown = nav?("nope")
        #expect(unknown == nil)
    }

    // MARK: - Chaîne de la série entière (défaut du 2026-11-19)

    /// Deux saisons et un hors-série, dans l'ordre où le serveur les rend
    /// (saison 0 en tête).
    private var wholeSeries: [EpisodeReference] {
        [
            EpisodeReference(id: "sp-1", name: "Hors-série 1", season: 0),
            EpisodeReference(id: "sp-2", name: "Hors-série 2", season: 0),
            EpisodeReference(id: "s1e1", name: "S1E1", season: 1),
            EpisodeReference(id: "s1e2", name: "S1E2", season: 1),
            EpisodeReference(id: "s2e1", name: "S2E1", season: 2),
            EpisodeReference(id: "s2e2", name: "S2E2", season: 2)
        ]
    }

    /// Par le chemin « plusieurs épisodes » (`SeriesEpisodeChains`), celui de
    /// l'Accueil et de la fiche.
    private func seriesNavigation(_ id: String) -> (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?) {
        guard let pre = SeriesEpisodeChains(wholeSeries).precomputed(for: id) else { return (nil, nil, nil) }
        return buildEpisodeNavigation(for: id, refs: pre.refs, indexByID: pre.indexByID)
    }

    @Test("Le dernier épisode d'une saison a pour suivant le premier de la saison suivante")
    func seasonBoundaryIsCrossed() {
        let chain = seriesEpisodeChain(containing: "s1e2", in: wholeSeries)
        let nav = buildEpisodeNavigation(for: "s1e2", in: chain)
        #expect(nav.previous?.id == "s1e1")
        #expect(nav.next?.id == "s2e1")

        // Et le navigateur poursuit : après le passage de saison, le premier
        // épisode de la saison 2 retrouve ses deux voisins.
        let after = nav.navigator?("s2e1")
        #expect(after?.0?.id == "s1e2")
        #expect(after?.1?.id == "s2e2")
    }

    @Test("Seul le dernier épisode disponible de la série n'a pas de suivant")
    func onlyTheLastAvailableEpisodeEndsTheSeries() {
        let withoutNext = ["s1e1", "s1e2", "s2e1", "s2e2"].filter { seriesNavigation($0).next == nil }
        #expect(withoutNext == ["s2e2"])
        #expect(seriesNavigation("s2e2").navigator != nil, "sans navigateur, pas de carte de fin de série")
    }

    @Test("Les hors-série forment leur propre chaîne")
    func specialsStayApart() {
        #expect(seriesNavigation("s1e1").previous == nil, "S1E1 n'est pas précédé d'un hors-série")
        #expect(seriesNavigation("sp-2").next == nil, "le dernier hors-série n'enchaîne pas sur S1E1")
        #expect(seriesNavigation("sp-1").next?.id == "sp-2")
        #expect(SeriesEpisodeChains(wholeSeries).precomputed(for: "inconnu") == nil)
    }

    /// « Si je regarde Arrow à nouveau, j'ai envie que mes épisodes
    /// s'enchaînent » : une série sans « à suivre » s'ouvre sur son premier
    /// épisode normal, jamais sur un hors-série listé avant lui.
    @Test("Une série revue s'ouvre sur le premier épisode de la première saison")
    func rewatchOpensOnTheFirstRegularEpisode() {
        #expect(seriesOpeningEpisode(in: wholeSeries)?.id == "s1e1")
        #expect(seriesNavigation("s1e1").next?.id == "s1e2")
        let onlySpecials = [EpisodeReference(id: "sp-1", name: "", season: 0)]
        #expect(seriesOpeningEpisode(in: onlySpecials)?.id == "sp-1")
        #expect(seriesOpeningEpisode(in: []) == nil)
    }

    @Test("Les saisons sont chaînées par numéro, l'ordre du serveur gardé dans la saison")
    func chainIsOrderedBySeasonNumber() {
        let shuffled = [
            EpisodeReference(id: "s2e1", name: "", season: 2),
            EpisodeReference(id: "s1e1", name: "", season: 1),
            EpisodeReference(id: "s2e2", name: "", season: 2),
            EpisodeReference(id: "s1e2", name: "", season: 1)
        ]
        #expect(seriesEpisodeChain(containing: "s2e2", in: shuffled).map(\.id) == ["s1e1", "s1e2", "s2e1", "s2e2"])
        #expect(seriesEpisodeChain(containing: "inconnu", in: shuffled).isEmpty)
    }
}

// MARK: - MediaLibraryViewModel load resilience
//
// Regression coverage for the tab-switch bug: cancelling a library load (by
// switching tabs mid-skeleton) must NOT paint the blocking error screen, real
// failures still must, and `hasLoaded` must latch only on success so Retry /
// the next visit actually re-fetch.

@MainActor
@Suite("MediaLibraryViewModel load resilience")
struct MediaLibraryViewModelTests {

    private func makeItem(id: String) -> BaseItemDto {
        var item = BaseItemDto()
        item.id = id
        item.name = "Item \(id)"
        return item
    }

    @Test("URLError.cancelled (tab switch) never surfaces a blocking error")
    func urlCancellationDoesNotSurface() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = URLError(.cancelled)
        let vm = MediaLibraryViewModel(itemType: .movie)

        await vm.reload(using: AppState.forTesting(api: api), loc: LocalizationManager())

        #expect(vm.errorMessage == nil)
    }

    @Test("Swift CancellationError likewise never surfaces an error")
    func swiftCancellationDoesNotSurface() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = CancellationError()
        let vm = MediaLibraryViewModel(itemType: .movie)

        await vm.reload(using: AppState.forTesting(api: api), loc: LocalizationManager())

        #expect(vm.errorMessage == nil)
    }

    @Test("A genuine error surfaces the blocking error message")
    func realErrorSurfaces() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = MockError.genericFailure
        let vm = MediaLibraryViewModel(itemType: .movie)

        await vm.reload(using: AppState.forTesting(api: api), loc: LocalizationManager())

        #expect(vm.errorMessage != nil)
        #expect(!vm.isLoading)
    }

    @Test("A clean load populates content and clears the loading flag")
    func successLoads() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action", "Drama"]
        api.stubbedItems = [makeItem(id: "m1"), makeItem(id: "m2")]
        api.stubbedTotalCount = 42
        let vm = MediaLibraryViewModel(itemType: .movie)

        await vm.reload(using: AppState.forTesting(api: api), loc: LocalizationManager())

        #expect(vm.errorMessage == nil)
        #expect(!vm.isLoading)
        #expect(vm.totalCount == 42)
        #expect(vm.genres == ["Action", "Drama"])
        #expect(vm.heroItem != nil)
    }

    @Test("A failed first load doesn't latch — the next visit re-fetches")
    func failedLoadDoesNotLatch() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        let appState = AppState.forTesting(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)

        // First attempt fails. If `loadInitial` wrongly latched `hasLoaded` at
        // load *start* (the old bug), the recovery below would be a silent no-op.
        await vm.loadInitial(using: appState, loc: LocalizationManager())
        #expect(vm.errorMessage != nil)

        // Server recovers — a second loadInitial must actually re-fetch.
        api.shouldThrow = false
        api.stubbedGenres = ["Action"]
        api.stubbedItems = [makeItem(id: "m1")]
        api.stubbedTotalCount = 7
        await vm.loadInitial(using: appState, loc: LocalizationManager())

        #expect(vm.errorMessage == nil)
        #expect(vm.totalCount == 7)
    }

    @Test("A successful load latches — a second loadInitial is a no-op")
    func successfulLoadLatches() async {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action"]
        api.stubbedItems = [makeItem(id: "m1")]
        api.stubbedTotalCount = 7
        let appState = AppState.forTesting(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)

        await vm.loadInitial(using: appState, loc: LocalizationManager())
        #expect(vm.totalCount == 7)

        // Change the stubbed data; a latched loadInitial must NOT re-fetch it
        // (prevents the hero re-randomizing on every tab switch).
        api.stubbedTotalCount = 999
        await vm.loadInitial(using: appState, loc: LocalizationManager())

        #expect(vm.totalCount == 7)
    }

    // MARK: The filters that need the server (4K, rating, languages)

    @Test("Every page of the grid carries the whole filter: next page, letter anchor, refresh in place")
    func everyPageCarriesTheFilter() async {
        let api = MockAPIClient()
        api.stubbedItems = (0..<40).map { makeItem(id: "m\($0)") }
        api.stubbedTotalCount = 80
        let appState = AppState.forTesting(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.show4KOnly = true
        vm.sortFilter.minRating = 7
        vm.sortFilter.selectedDecades = [1990]
        vm.sortFilter.audioLanguages = ["fr": ["fre", "fra"]]
        vm.sortFilter.subtitleLanguages = ["en": ["eng"]]

        await vm.applyFilter(using: appState)
        await vm.loadMoreFiltered(using: appState)
        await vm.refreshUserData(using: appState)
        await vm.anchorGrid(atLetter: "M", using: appState)

        let wanted = ItemMediaFilter(
            years: Array(1990...1999), is4K: true, minCommunityRating: 7,
            audioLanguages: ["fra", "fre"], subtitleLanguages: ["eng"]
        )
        #expect(api.mediaFilters.count >= 4)
        #expect(api.mediaFilters.allSatisfy { $0 == wanted })
        #expect(api.lastNameAnchor == "M")
    }

    @Test("The languages are asked for the library on screen, and an unknown version is learned first")
    func languagesAreScoped() async {
        let api = MockAPIClient()
        api.versionTaughtByServerInfo = ServerVersion(12)
        api.stubbedMediaLanguages = MediaLanguageCodes(audio: ["fre"], subtitles: ["eng"])
        let appState = AppState.forTesting(api: api)
        let vm = MediaLibraryViewModel(itemType: .series, parentId: "anime")

        vm.loadLanguageCodes(using: appState)
        await vm.languageCodesTask?.value

        #expect(api.knownServerVersion() == ServerVersion(12))
        #expect(api.mediaLanguagesCalls.map(\.parentId) == ["anime"])
        #expect(api.mediaLanguagesCalls.map(\.includeItemTypes) == [[.series]])
        #expect(vm.languageCodes == api.stubbedMediaLanguages)
    }

    @Test("A sheet opened again before the answer joins the read; a failure keeps the list already there")
    func languagesReadOnce() async throws {
        let api = MockAPIClient()
        api.learnedVersion = ServerVersion(12)
        api.stubbedMediaLanguages = MediaLanguageCodes(audio: ["fre"])
        let gate = TestLatch()
        api.mediaLanguagesGate = gate
        let appState = AppState.forTesting(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)

        vm.loadLanguageCodes(using: appState)
        let read = try #require(vm.languageCodesTask)
        vm.loadLanguageCodes(using: appState)
        gate.open()
        await read.value
        #expect(api.mediaLanguagesCalls.count == 1)
        #expect(vm.languageCodes.audio == ["fre"])

        api.mediaLanguagesShouldThrow = true
        vm.loadLanguageCodes(using: appState)
        await vm.languageCodesTask?.value
        #expect(api.mediaLanguagesCalls.count == 2)
        #expect(vm.languageCodes.audio == ["fre"])
        #expect(vm.errorMessage == nil)
    }

    @Test("A library whose kinds are not known asks for no language")
    func untypedLibraryAsksNothing() {
        let api = MockAPIClient()
        let vm = MediaLibraryViewModel(itemType: nil, parentId: "misc")
        vm.loadLanguageCodes(using: AppState.forTesting(api: api))
        #expect(vm.languageCodesTask == nil)
    }

    // MARK: A page opened on a genre (iPad sidebar, search tiles)

    private func genrePage() -> (api: MockAPIClient, appState: AppState, vm: MediaLibraryViewModel) {
        let api = MockAPIClient()
        api.stubbedGenres = ["Action", "Drama"]
        api.stubbedItems = [makeItem(id: "m1")]
        api.stubbedTotalCount = 42
        let vm = MediaLibraryViewModel(itemType: .movie)
        vm.sortFilter.selectedGenres = ["Drama"]
        return (api, AppState.forTesting(api: api), vm)
    }

    @Test("Opened on a genre, only the genre list is asked for: no hero, no rows, no collections")
    func genrePageSkipsTheOverview() async {
        let (api, appState, vm) = genrePage()

        await vm.loadInitial(using: appState, loc: LocalizationManager())
        // The grid is what shows: asking again, or a pull on it, skips as well.
        await vm.loadOverviewIfNeeded(using: appState, loc: LocalizationManager())
        #expect(vm.genres == ["Action", "Drama"])
        #expect(vm.hasPresentedContent)
        #expect(!vm.isLoading)
        #expect(api.getGenresCallCount == 1)
        #expect(api.getItemsQueries.isEmpty)
        #expect(api.libraryCollectionsRequestedIds.isEmpty)

        // One query, the grid's own first page.
        await vm.reload(using: appState, loc: LocalizationManager())
        #expect(api.getItemsQueries.map(\.genres) == [["Drama"]])
    }

    @Test("Its filter removed, the hero and the rows load, once")
    func genrePageLoadsTheOverviewOnceUnfiltered() async {
        let (api, appState, vm) = genrePage()
        await vm.loadInitial(using: appState, loc: LocalizationManager())

        vm.showOverview()
        // Apple TV's hero page asks for its rows on attach: they are the
        // overview's to load, not a second fan-out.
        await vm.reloadGenreItems(using: appState)
        #expect(api.getItemsQueries.isEmpty)

        await vm.loadOverviewIfNeeded(using: appState, loc: LocalizationManager())
        #expect(vm.heroItem != nil)
        #expect(vm.totalCount == 42)
        #expect(Set(vm.itemsByGenre.keys) == ["Action", "Drama"])
        #expect(vm.firstShownGenre == vm.genres.first)
        #expect(api.getItemsQueries.count == 3)

        await vm.loadOverviewIfNeeded(using: appState, loc: LocalizationManager())
        await vm.reloadGenreItems(using: appState)
        #expect(api.getItemsQueries.count == 3)

        // A filter chosen, then lifted: never one query per genre for it.
        vm.sortFilter.minRating = 7
        await vm.reloadGenreItems(using: appState)
        vm.sortFilter.minRating = nil
        await vm.reloadGenreItems(using: appState)
        #expect(api.getItemsQueries.count == 3)

        // The sort does change the rows.
        vm.sortFilter.sortAscending.toggle()
        await vm.reloadGenreItems(using: appState)
        #expect(api.getItemsQueries.count == 5)

        // An empty genre draws no row: the next one is the first shown.
        vm.itemsByGenre[vm.genres[0]] = []
        #expect(vm.firstShownGenre == vm.genres[1])
    }

    @Test("The filter removed while a refresh made under it is still out: the overview loads after it")
    func genrePageOverviewFollowsAFilteredRefresh() async {
        let (api, appState, vm) = genrePage()
        await vm.loadInitial(using: appState, loc: LocalizationManager())
        let gridPage = TestLatch()
        let items = [makeItem(id: "m1")]
        api.getItemsHandler = { startIndex in
            if startIndex != nil { await gridPage.wait() }
            return (items: items, totalCount: 42)
        }
        let refresh = Task { await vm.reload(using: appState, loc: LocalizationManager()) }
        await eventually { api.getItemsQueries.count == 1 }

        vm.showOverview()
        let overview = Task { await vm.loadOverviewIfNeeded(using: appState, loc: LocalizationManager()) }
        await Task.yield()
        #expect(vm.heroItem == nil)
        gridPage.open()
        await refresh.value
        await overview.value

        #expect(vm.heroItem != nil)
        #expect(!vm.isOverviewPending)
        #expect(!vm.isLoading)
    }

    @Test("A failed overview is asked for again, never latched")
    func genrePageOverviewFailureRetries() async {
        let (api, appState, vm) = genrePage()
        await vm.loadInitial(using: appState, loc: LocalizationManager())
        vm.showOverview()

        api.shouldThrow = true
        await vm.loadOverviewIfNeeded(using: appState, loc: LocalizationManager())
        #expect(vm.errorMessage != nil)

        api.shouldThrow = false
        await vm.loadOverviewIfNeeded(using: appState, loc: LocalizationManager())
        #expect(vm.errorMessage == nil)
        #expect(vm.heroItem != nil)
    }

    @Test("A page already showing its hero refreshes it under a filter, as before")
    func filteredReloadKeepsRefreshingALoadedOverview() async {
        let (api, appState, vm) = genrePage()
        vm.sortFilter = LibrarySortFilterState()
        await vm.loadInitial(using: appState, loc: LocalizationManager())

        vm.sortFilter.selectedGenres = ["Drama"]
        api.stubbedTotalCount = 43
        await vm.reload(using: appState, loc: LocalizationManager())
        #expect(vm.totalCount == 43)
    }
}

// MARK: - « À suivre » : l'épisode après le dernier regardé

/// Relevé sur le serveur du propriétaire le 2026-11-19 (12.4) : Arrow, saisons
/// 4 à 8 vues, S02E19–22 regardés dans la semaine, S02E23 non vu. Le serveur ne
/// proposait rien (il lit « après le PLUS AVANCÉ jamais vu »), et son option
/// `enableRewatching` proposait S03E13, le prochain épisode DÉJÀ vu.
@Suite("À suivre — correction par la dernière lecture")
struct NextUpCorrectionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func play(_ series: String, _ episode: String, daysAgo: Double) -> RecentPlay {
        RecentPlay(seriesId: series, episodeId: episode, playedAt: now.addingTimeInterval(-daysAgo * 86_400))
    }
    private let arrow = [
        EpisodeReference(id: "s2e22", name: "", season: 2),
        EpisodeReference(id: "s2e23", name: "", season: 2),
        EpisodeReference(id: "s3e1", name: "", season: 3),
        EpisodeReference(id: "sp1", name: "", season: 0)
    ]

    @Test("L'épisode qui suit, à travers les saisons ; rien après le dernier ni après un hors-série")
    func successorFollowsTheChain() {
        #expect(SeriesEpisodeOrder.successor(of: "s2e22", in: arrow)?.id == "s2e23")
        #expect(SeriesEpisodeOrder.successor(of: "s2e23", in: arrow)?.id == "s3e1")
        #expect(SeriesEpisodeOrder.successor(of: "s3e1", in: arrow) == nil)
        #expect(SeriesEpisodeOrder.successor(of: "sp1", in: arrow) == nil)
        #expect(SeriesEpisodeOrder.successor(of: "inconnu", in: arrow) == nil)
    }

    /// Undated, the server keeps the day the episode was started and « next up »
    /// stays behind it — from the fiche as from a card's menu (A2, 2026-12-31).
    @Test("Une marque « vu » porte la date du jour pour un épisode déjà daté, et pour lui seul")
    func markDate() {
        let earlier = now.addingTimeInterval(-86_400)
        #expect(NextUpCorrection.markDate(for: .episode, lastPlayed: earlier, now: now) == now)
        #expect(NextUpCorrection.markDate(for: .episode, lastPlayed: nil, now: now) == nil, "l'horloge du serveur")
        #expect(NextUpCorrection.markDate(for: .series, lastPlayed: earlier, now: now) == nil,
                "une date sur une série écraserait celle de chaque épisode")
        #expect(NextUpCorrection.markDate(for: .movie, lastPlayed: earlier, now: now) == nil)
    }

    @Test("Une lecture par série, la plus récente, dans les 30 jours")
    func lastPlaysKeepsTheMostRecentPerSeriesInsideTheWindow() {
        let plays = [
            play("arrow", "s2e22", daysAgo: 1), play("arrow", "s2e21", daysAgo: 1.1),
            play("silo", "e7", daysAgo: 29), play("vieux", "e1", daysAgo: 31)
        ]
        let last = NextUpCorrection.lastPlays(plays, now: now)
        #expect(last.map(\.episodeId) == ["s2e22", "e7"])
    }

    @Test("Au plus douze séries corrigées par chargement")
    func lastPlaysIsBounded() {
        let plays = (0..<30).map { play("serie-\($0)", "e", daysAgo: Double($0) / 10) }
        #expect(NextUpCorrection.lastPlays(plays, now: now).count == NextUpCorrection.maxSeries)
    }

    @Test("Arrow revient avec S02E23 ; une série suivie dans l'ordre n'est pas touchée")
    func planCorrectsOnlyWhatDiffers() {
        let last = [play("arrow", "s2e22", daysAgo: 1), play("gabby", "s7e2", daysAgo: 0.2), play("fini", "e10", daysAgo: 2)]
        let plan = NextUpCorrection.plan(
            lastPlays: last,
            // « fini » : sa dernière lecture était le dernier épisode, pas de suivant.
            successors: ["arrow": "s2e23", "gabby": "s7e3"],
            serverNextUp: ["gabby": "s7e3", "autre": "x"]
        )
        #expect(plan.corrected == [.init(seriesId: "arrow", episodeId: "s2e23")])
    }

    @Test("Le serveur nomme un autre épisode : la dernière lecture l'emporte")
    func planOverridesADifferentServerAnswer() {
        let plan = NextUpCorrection.plan(
            lastPlays: [play("s", "s1e5", daysAgo: 1)], successors: ["s": "s1e6"], serverNextUp: ["s": "s4e1"]
        )
        #expect(plan.corrected.map(\.episodeId) == ["s1e6"])
    }
}

@Suite("À suivre — séries retirées")
struct NextUpHiddenListTests {
    @Test("Une série retirée revient dès que son épisode à suivre change")
    func hiddenUntilTheNextUpEpisodeChanges() {
        var list = NextUpHiddenList()
        list.hide(seriesId: "arrow", episodeId: "s2e23")
        #expect(list.hides(seriesId: "arrow", episodeId: "s2e23"))
        #expect(!list.hides(seriesId: "arrow", episodeId: "s3e1"), "un épisode regardé depuis : la série revient")
        #expect(!list.hides(seriesId: "silo", episodeId: "s2e23"))
        #expect(!list.hides(seriesId: nil, episodeId: "s2e23"))
    }

    @Test("La liste survit à l'aller-retour dans les préférences du compte")
    func roundTripsThroughDisplayPreferences() {
        var list = NextUpHiddenList()
        list.hide(seriesId: "arrow", episodeId: "s2e23")
        list.hide(seriesId: "silo", episodeId: "s1e8")
        var dto = DisplayPreferencesDto()
        dto.customPrefs = ["autre": "gardé"]
        let written = list.merged(into: dto)
        #expect(written.customPrefs?["autre"] == "gardé")
        #expect(NextUpHiddenList(written) == list)
        #expect(NextUpHiddenList(storedValue: "pas du json").entries.isEmpty)
        #expect(NextUpHiddenList(nil).entries.isEmpty)
    }

    @Test("Liste bornée : les plus anciens retraits sortent les premiers")
    func capacityDropsTheOldest() {
        var list = NextUpHiddenList()
        for index in 0...NextUpHiddenList.capacity { list.hide(seriesId: "s\(index)", episodeId: "e") }
        #expect(list.entries.count == NextUpHiddenList.capacity)
        #expect(!list.hides(seriesId: "s0", episodeId: "e"))
        #expect(list.hides(seriesId: "s\(NextUpHiddenList.capacity)", episodeId: "e"))
    }
}
