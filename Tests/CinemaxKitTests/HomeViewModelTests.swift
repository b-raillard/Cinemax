import Testing
import Foundation
import Get
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

/// Free function so it can be called from the non-isolated `@Sendable`
/// `getEpisodesHandler` closure without crossing actor boundaries.
private func makeSeasonEpisode(id: String, name: String) -> BaseItemDto {
    var ep = BaseItemDto()
    ep.id = id
    ep.name = name
    return ep
}

@MainActor
@Suite("HomeViewModel")
struct HomeViewModelTests {

    private func makeItem(name: String) -> BaseItemDto {
        var item = BaseItemDto()
        item.name = name
        return item
    }

    // MARK: - Loading

    @Test("load() without userId returns early without fetching")
    func loadWithoutUserIdIsNoop() async {
        let api = MockAPIClient()
        let appState = AppState.forTesting(api: api, userId: nil)
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: appState)

        // isLoading stays true (no userId → early return before setting false)
        #expect(vm.resumeItems.isEmpty)
        #expect(vm.latestItems.isEmpty)
    }

    @Test("A non-admin's « En direct » query names them as controllableByUserId and keeps the others' sessions")
    func liveRowQueriesSessionsAsControllable() async {
        let api = MockAPIClient()
        var admin = SessionInfoDto()
        admin.id = "s-admin"
        admin.userID = "admin"
        admin.userName = "Bastien"
        var playing = BaseItemDto()
        playing.id = "ep1"
        playing.name = "Pilot"
        admin.nowPlayingItem = playing
        api.stubbedActiveSessions = [admin]

        let appState = AppState.forTesting(api: api, userId: "wife")
        var user = UserDto()
        user.id = "wife"
        user.name = "Marie"
        var policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
        policy.enableRemoteControlOfOtherUsers = true
        user.policy = policy
        appState.currentUser = user
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.refreshLiveRow(using: appState)

        // The bare query would have come back holding only "wife" herself,
        // which the filter below then drops — the row showed nobody.
        #expect(api.activeSessionsQueries == ["wife"])
        #expect(vm.activeSessions.map(\.id) == ["s-admin"])
    }

    @Test("Without « Voir En direct » the /Sessions request is not even sent")
    func liveRowSkipsSessionsWithoutPermission() async {
        let api = MockAPIClient()
        let appState = AppState.forTesting(api: api, userId: "wife")
        var user = UserDto()
        user.id = "wife"
        user.policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
        appState.currentUser = user
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.refreshLiveRow(using: appState)

        #expect(api.activeSessionsQueries.isEmpty)
        #expect(vm.activeSessions.isEmpty)
    }

    /// An account granted « Voir En direct », another account playing.
    private func makeLiveRowFixture() -> (MockAPIClient, AppState) {
        let api = MockAPIClient()
        var other = SessionInfoDto()
        other.id = "s-lea"
        other.userID = "lea"
        other.userName = "Léa"
        var playing = BaseItemDto()
        playing.id = "ep1"
        playing.name = "L'hiver vient"
        other.nowPlayingItem = playing
        api.stubbedActiveSessions = [other]
        let appState = AppState.forTesting(api: api, userId: "bastien")
        var user = UserDto()
        user.id = "bastien"
        user.name = "Bastien"
        var policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
        policy.enableRemoteControlOfOtherUsers = true
        user.policy = policy
        appState.currentUser = user
        return (api, appState)
    }

    // « En direct » showed someone at launch and on arriving on Accueil, and
    // vanished on every pull-to-refresh (owner, 2026-11-20). Measured on the
    // simulator against the bench, a real playing session: SwiftUI cancels
    // the refresh's own task ~10 ms after it starts, every request then fails
    // « annulé », and `try? … ?? []` turned that failure into « nobody is
    // watching » — on a row `reload()` had already emptied up front.

    @Test("A failed « En direct » fetch keeps the row — a failure is not « nobody is watching »")
    func liveRowFailureKeepsWhatIsOnScreen() async {
        let (api, appState) = makeLiveRowFixture()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        await vm.refreshLiveRow(using: appState)
        #expect(vm.activeSessions.map(\.id) == ["s-lea"])

        api.activeSessionsError = URLError(.cancelled)
        await vm.refreshLiveRow(using: appState)

        #expect(vm.activeSessions.map(\.id) == ["s-lea"])
    }

    @Test("Ratings that cannot be read keep the row too; without a cap a title with no id stays")
    func liveRowAndTheAgeCap() async {
        let (api, appState) = makeLiveRowFixture()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        api.stubbedActiveSessions[0].nowPlayingItem?.id = nil
        await vm.refreshLiveRow(using: appState)
        #expect(vm.activeSessions.map(\.id) == ["s-lea"])

        api.titlesPassingAgeCapHandler = { _ in throw URLError(.timedOut) }
        await vm.refreshLiveRow(using: appState)
        #expect(vm.activeSessions.map(\.id) == ["s-lea"])

        api.titlesPassingAgeCapHandler = { _ in [] }
        await vm.refreshLiveRow(using: appState)
        #expect(vm.activeSessions.isEmpty)
    }

    @Test("Before the account is known, « En direct » asks nothing and writes nothing")
    func liveRowUnknownAccountWritesNothing() async {
        let (api, appState) = makeLiveRowFixture()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        await vm.refreshLiveRow(using: appState)
        let asked = api.activeSessionsQueries.count

        // Launch: the first load runs before `refreshCurrentUser` has answered
        // (measured: admin=false, policy unknown) — that is « don't know yet »,
        // not « may not see anyone ».
        appState.currentUser = nil
        await vm.refreshLiveRow(using: appState)

        #expect(api.activeSessionsQueries.count == asked)
        #expect(vm.activeSessions.map(\.id) == ["s-lea"])
    }

    @Test("A reload whose /Sessions fails keeps the row instead of emptying it")
    func reloadKeepsTheLiveRowOnFailure() async {
        let (api, appState) = makeLiveRowFixture()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        await vm.load(using: appState)
        #expect(vm.activeSessions.map(\.id) == ["s-lea"])

        api.activeSessionsError = URLError(.timedOut)
        await vm.reload(using: appState)
        await vm.reloadTask?.value

        #expect(vm.activeSessions.map(\.id) == ["s-lea"])
    }

    @Test("A reload returns once the top rails are back, phase 2 still filling in")
    func reloadReturnsAfterPhaseOne() async {
        let (api, appState) = makeLiveRowFixture()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        await vm.load(using: appState)
        #expect(vm.activeSessions.map(\.id) == ["s-lea"], "pré-condition")

        api.stubbedResumeItems = [makeItem(name: "Inception")]
        api.stubbedActiveSessions[0].id = "s-lea-2"
        let gate = TestLatch()
        api.activeSessionsGate = gate
        // The pull's spinner: it must not wait for « En direct » (held open).
        await vm.reload(using: appState)

        #expect(vm.resumeItems.map(\.name) == ["Inception"])
        #expect(!vm.isLoading)
        #expect(!vm.isFullyLoaded)
        #expect(vm.activeSessions.map(\.id) == ["s-lea"])

        gate.open()
        await vm.reloadTask?.value
        #expect(vm.isFullyLoaded)
        #expect(vm.activeSessions.map(\.id) == ["s-lea-2"])
    }

    @Test("A reload survives the cancellation of the task that asked for it")
    func reloadSurvivesItsCallersCancellation() async {
        let (api, appState) = makeLiveRowFixture()
        api.stubbedActiveSessions[0].id = "s-lea-2"
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        // What a pull-to-refresh does: SwiftUI cancels the refresh task right
        // after it starts. The reload must run to its end regardless.
        let refresh = Task { @MainActor in await vm.reload(using: appState) }
        refresh.cancel()
        await refresh.value
        await vm.reloadTask?.value

        #expect(vm.activeSessions.map(\.id) == ["s-lea-2"])
    }

    @Test("Recently Added leads with shows that got new episodes, then new titles")
    func recentlyAddedMergesBothSources() async {
        let shows = [makeItem(name: "Arrow"), makeItem(name: "Severance")]
        let titles = [makeItem(name: "Dune"), makeItem(name: "Sinners")]

        let merged = HomeViewModel.mergeRecentlyAdded(
            showsWithNewEpisodes: shows, newTitles: titles
        )

        // A long-owned show that just got a season carries its OWN (old)
        // creation date, so it can only be surfaced by leading — sorting the
        // union by date would bury it.
        #expect(merged.map(\.name) == ["Arrow", "Severance", "Dune", "Sinners"])
    }

    @Test("A show present in both sources appears once, keeping its lead position")
    func recentlyAddedDedupesAcrossSources() async {
        var arrow = makeItem(name: "Arrow")
        arrow.id = "series-arrow"
        var arrowAgain = makeItem(name: "Arrow")
        arrowAgain.id = "series-arrow"
        var dune = makeItem(name: "Dune")
        dune.id = "movie-dune"

        let merged = HomeViewModel.mergeRecentlyAdded(
            showsWithNewEpisodes: [arrow], newTitles: [arrowAgain, dune]
        )

        #expect(merged.map(\.name) == ["Arrow", "Dune"])
    }

    @Test("New-episode shows are capped so an active TV library can't fill the row")
    func recentlyAddedCapsEpisodeShows() async {
        // The crowding this split exists to fix: episodes arrive far faster
        // than new titles, so an uncapped second source would recreate it.
        let shows = (0..<20).map { idx -> BaseItemDto in
            var item = makeItem(name: "Show \(idx)")
            item.id = "show-\(idx)"
            return item
        }
        let titles = (0..<20).map { idx -> BaseItemDto in
            var item = makeItem(name: "Title \(idx)")
            item.id = "title-\(idx)"
            return item
        }

        let merged = HomeViewModel.mergeRecentlyAdded(
            showsWithNewEpisodes: shows, newTitles: titles
        )

        #expect(merged.count == HomeViewModel.recentlyAddedLimit)
        #expect(merged.prefix(HomeViewModel.newEpisodeShowsLimit).allSatisfy { $0.name?.hasPrefix("Show") == true })
        #expect(merged.dropFirst(HomeViewModel.newEpisodeShowsLimit).allSatisfy { $0.name?.hasPrefix("Title") == true })
    }

    @Test("One failing source still populates Recently Added from the other")
    func recentlyAddedSurvivesOneSourceFailing() async {
        let api = MockAPIClient()
        api.seriesWithRecentEpisodesShouldThrow = true
        api.stubbedLatestItems = [makeItem(name: "Dune")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.latestItems.count == 1)
    }

    @Test("Recently Added asks for movies and series by date added — never raw episodes")
    func recentlyAddedQueriesMoviesAndSeriesByDateAdded() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        // The row must not be a bare `/Items/Latest`: unscoped, that endpoint
        // scans raw items — episodes included — and groups them under their
        // series, so one show's back-catalogue import filled the whole scan and
        // collapsed into a SINGLE card, leaving the row looking empty while
        // faithfully reporting the newest items. The wrapper that expressed that
        // query was deleted (2026-09-10), so the rule is now structural: what is
        // asserted below is the shape the row DOES use.
        let recentlyAdded = api.getItemsQueries.first {
            $0.includeItemTypes == [.movie, .series] && $0.isFavorite == nil
        }
        #expect(recentlyAdded != nil)
        #expect(recentlyAdded?.sortBy == [.dateCreated])
        #expect(recentlyAdded?.sortOrder == [.descending])
        #expect(recentlyAdded?.limit == 20)
        // Episodes must not be requestable into this row at all — excluding them
        // by type is what makes the row's contents independent of how many
        // episodes happened to land recently.
        #expect(recentlyAdded?.includeItemTypes?.contains(.episode) == false)
    }

    @Test("load() populates resumeItems and latestItems from API")
    func loadPopulatesItems() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(name: "Inception"), makeItem(name: "Interstellar")]
        api.stubbedLatestItems = [makeItem(name: "Dune")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.resumeItems.count == 2)
        #expect(vm.latestItems.count == 1)
        #expect(!vm.isLoading)
    }

    @Test("heroItem is set to first resumeItem when available")
    func heroItemFromResumeItems() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(name: "Featured")]
        api.stubbedLatestItems = [makeItem(name: "Latest")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.heroItem?.name == "Featured")
    }

    @Test("heroItem falls back to latestItems when resumeItems is empty")
    func heroItemFallsBackToLatest() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = []
        api.stubbedLatestItems = [makeItem(name: "Latest")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.heroItem?.name == "Latest")
    }

    @Test("load() populates nextUpItems from the global Next Up endpoint")
    func loadPopulatesNextUp() async {
        let api = MockAPIClient()
        api.stubbedNextUpItems = [makeItem(name: "S01E02"), makeItem(name: "S03E01")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.nextUpItems.count == 2)
        #expect(!vm.isLoading)
    }

    @Test("load() builds Next Up episode navigation with prev/next refs")
    func loadBuildsNextUpNavigation() async {
        let api = MockAPIClient()
        // Next Up surfaces episode 2 of a three-episode season.
        var nextUp = BaseItemDto()
        nextUp.id = "ep-2"
        nextUp.name = "Episode 2"
        nextUp.type = .episode
        nextUp.seasonID = "season-1"
        nextUp.seriesID = "series-1"
        api.stubbedNextUpItems = [nextUp]
        api.getEpisodesHandler = { seasonId in
            guard seasonId == "season-1" else { return [] }
            return [
                makeSeasonEpisode(id: "ep-1", name: "Episode 1"),
                makeSeasonEpisode(id: "ep-2", name: "Episode 2"),
                makeSeasonEpisode(id: "ep-3", name: "Episode 3"),
            ]
        }
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        let nav = vm.nextUpNavigation["ep-2"]
        #expect(nav != nil)
        #expect(nav?.previous?.id == "ep-1")
        #expect(nav?.next?.id == "ep-3")
        #expect(nav?.navigator != nil)
    }

    // MARK: - Défaut G : une carte arrivée par un rafraîchissement de niveau 2

    /// Trouvé en recette adversariale (« Menus contextuels `M1` »), avec
    /// contrôle apparié sur appareil : le même épisode, sur la même carte de
    /// « Reprendre », donnait **3** boutons de transport lancé par appui simple
    /// et **5** lancé depuis le menu contextuel — et **5** par appui simple une
    /// fois l'Accueil rechargé en entier.
    ///
    /// `load()` construit les deux cartes de navigation en une passe ; tout ce
    /// qui entre dans un rail APRÈS, via `refreshUserDataRails`, n'en avait
    /// aucune. Or c'est le chemin ordinaire : finir un épisode poste la
    /// notification de niveau 2, les rails se refetchent, et la carte
    /// fraîchement arrivée est précisément celle que l'utilisateur touche
    /// ensuite. Un navigateur nul ne coûte pas que deux boutons — il coupe
    /// aussi l'enchaînement automatique et la carte de fin de série.
    @Test("Une carte entrée dans « Reprendre » par le niveau 2 reçoit sa navigation")
    func tierTwoRefreshFillsMissingResumeNavigation() async {
        let api = MockAPIClient()
        api.getEpisodesHandler = { seasonId in
            guard seasonId == "season-1" else { return [] }
            return [
                makeSeasonEpisode(id: "ep-1", name: "Episode 1"),
                makeSeasonEpisode(id: "ep-2", name: "Episode 2"),
                makeSeasonEpisode(id: "ep-3", name: "Episode 3"),
            ]
        }
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)

        // Chargement initial : le rail est vide, donc aucune navigation.
        await vm.load(using: appState)
        #expect(vm.resumeNavigation.isEmpty)

        // L'épisode arrive dans « Reprendre » — exactement ce que produit un
        // arrêt de lecture, qui poste la notification de niveau 2.
        var ep = BaseItemDto()
        ep.id = "ep-2"
        ep.name = "Episode 2"
        ep.type = .episode
        ep.seasonID = "season-1"
        ep.seriesID = "series-1"
        api.stubbedResumeItems = [ep]

        await vm.refreshUserDataRails(using: appState)

        let nav = vm.resumeNavigation["ep-2"]
        let prev = nav?.previous?.id
        let next = nav?.next?.id
        #expect(nav != nil, "la carte fraîchement arrivée doit porter sa navigation")
        #expect(prev == "ep-1")
        #expect(next == "ep-3")
        #expect(nav?.navigator != nil, "sans navigateur, ni enchaînement ni carte de fin")
    }

    @Test("Carte sur le dernier épisode d'une saison : le suivant ouvre la saison suivante")
    func railCardCrossesTheSeasonBoundary() async {
        let api = MockAPIClient()
        api.getSeriesEpisodeRefsHandler = { _ in
            [EpisodeReference(id: "s1e1", name: "S1E1", season: 1),
             EpisodeReference(id: "s1e2", name: "S1E2", season: 1),
             EpisodeReference(id: "s2e1", name: "S2E1", season: 2)]
        }
        var ep = BaseItemDto()
        ep.id = "s1e2"
        ep.type = .episode
        ep.seasonID = "season-1"
        ep.seriesID = "series-1"
        api.stubbedResumeItems = [ep]
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        let next = vm.resumeNavigation["s1e2"]?.next?.id
        #expect(next == "s2e1", "sinon : fin de lecture automatique et carte de fin de série à chaque saison")
        #expect(api.getSeriesEpisodeRefsCallCount == 1)
        #expect(api.getEpisodesCallCount == 0)
    }

    @Test("Le rail « À suivre » est couvert de la même façon")
    func tierTwoRefreshFillsMissingNextUpNavigation() async {
        let api = MockAPIClient()
        api.getEpisodesHandler = { seasonId in
            seasonId == "season-9" ? [
                makeSeasonEpisode(id: "e1", name: "E1"),
                makeSeasonEpisode(id: "e2", name: "E2"),
            ] : []
        }
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)
        await vm.load(using: appState)

        var ep = BaseItemDto()
        ep.id = "e1"
        ep.type = .episode
        ep.seasonID = "season-9"
        ep.seriesID = "series-9"
        api.stubbedNextUpItems = [ep]

        await vm.refreshUserDataRails(using: appState, showNextUp: true, showFavorites: true)

        let nav = vm.nextUpNavigation["e1"]
        let next = nav?.next?.id
        #expect(nav != nil)
        #expect(next == "e2")
    }

    /// Le remplissage est volontairement borné aux entrées MANQUANTES : une
    /// entrée existante reste valable (la navigation dépend de la liste des
    /// épisodes de la saison, pas des données utilisateur de la carte), donc
    /// re-dériver toute la carte à chaque bascule « vu » de l'application
    /// re-demanderait chaque saison pour rien.
    @Test("Rien de nouveau dans les rails : aucune requête d'épisodes")
    func tierTwoRefreshIssuesNoRequestWhenNothingIsMissing() async {
        let api = MockAPIClient()
        var ep = BaseItemDto()
        ep.id = "ep-2"
        ep.type = .episode
        ep.seasonID = "season-1"
        ep.seriesID = "series-1"
        api.stubbedResumeItems = [ep]
        api.getEpisodesHandler = { _ in
            [makeSeasonEpisode(id: "ep-1", name: "E1"), makeSeasonEpisode(id: "ep-2", name: "E2")]
        }
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)

        await vm.load(using: appState)
        #expect(vm.resumeNavigation["ep-2"] != nil, "pré-condition : la navigation existe déjà")
        // La navigation passe par `getEpisodeRefs` (charge utile allégée), pas
        // par `getEpisodes` : les deux compteurs sont suivis pour que ce test ne
        // devienne pas vide si un chemin repassait à la version complète.
        let before = api.getEpisodeRefsCallCount

        await vm.refreshUserDataRails(using: appState)

        #expect(api.getEpisodeRefsCallCount == before, "aucune saison re-demandée")
        #expect(api.getEpisodesCallCount == 0, "la navigation n'utilise jamais la version complète")
    }

    @Test("Next Up fetch failure leaves nextUpItems empty without failing the load")
    func nextUpFailureIsIsolated() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.nextUpItems.isEmpty)
        #expect(!vm.isLoading)
    }

    @Test("API failures leave collections empty and set isLoading false")
    func apiFailureLeavesCollectionsEmpty() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.resumeItems.isEmpty)
        #expect(vm.latestItems.isEmpty)
        #expect(!vm.isLoading)
    }

    // MARK: - Serveur injoignable ≠ bibliothèque vide (audit 2026-09-22, U1)

    @Test("Every phase-1 source failing sets loadFailure and skips phase 2")
    func totalFailureIsReported() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.loadFailure != nil)
        #expect(!vm.isLoading)
        #expect(vm.isFullyLoaded, "the screen must leave the skeleton to show the error")
    }

    @Test("One source answering keeps loadFailure nil (an empty server, not an unreachable one)")
    func partialFailureIsNotReported() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        // The second Recently Added source still answers (with nothing).
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.load(using: AppState.forTesting(api: api))

        #expect(vm.loadFailure == nil)
    }

    @Test("A successful reload clears a previous loadFailure")
    func successfulReloadClearsFailure() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)
        await vm.load(using: appState)
        #expect(vm.loadFailure != nil, "pré-condition")

        api.shouldThrow = false
        api.seriesWithRecentEpisodesShouldThrow = false
        await vm.reload(using: appState)

        #expect(vm.loadFailure == nil)
    }

    // MARK: - Changement d'identité (audit 2026-09-22, B13)

    @Test("A load for another account clears the previous rails, even when it fails")
    func identityChangeClearsRails() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(name: "Inception")]
        api.stubbedLatestItems = [makeItem(name: "Dune")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)
        await vm.load(using: appState)
        #expect(vm.resumeItems.count == 1, "pré-condition")

        appState.currentUserId = "user2"
        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        await vm.reload(using: appState)

        #expect(vm.resumeItems.isEmpty)
        #expect(vm.latestItems.isEmpty)
        #expect(vm.heroItem == nil)
        #expect(vm.loadFailure != nil, "an empty Home now shows the error state")
    }

    @Test("A reload for the same account keeps its rails when a source fails")
    func sameIdentityKeepsRails() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(name: "Inception")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)
        await vm.load(using: appState)

        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        await vm.reload(using: appState)

        #expect(vm.resumeItems.count == 1)
    }

    // MARK: - Héros recalculé après une lecture (audit 2026-09-22, B7)

    @Test("The tier-2 refresh re-derives the hero from the refreshed resume rail")
    func tierTwoRefreshUpdatesHero() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(name: "Before")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)
        await vm.load(using: appState)
        #expect(vm.heroItem?.name == "Before", "pré-condition")

        api.stubbedResumeItems = [makeItem(name: "After")]
        await vm.refreshUserDataRails(using: appState, showNextUp: false, showFavorites: false)

        #expect(vm.heroItem?.name == "After")
    }

    // MARK: - Targeted userData refresh

    @Test("refreshUserDataRails re-fetches only resume/nextUp/favorites, not genre/latest")
    func refreshUserDataRailsIsTargeted() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(name: "Resuming")]
        api.stubbedNextUpItems = [makeItem(name: "NextUp")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())

        await vm.refreshUserDataRails(using: AppState.forTesting(api: api), showNextUp: true, showFavorites: true)

        // Hit exactly the three userData rails, once each.
        #expect(api.getResumeItemsCallCount == 1)
        #expect(api.getNextUpEpisodesCallCount == 1)
        #expect(api.favoriteFetchCount == 1)
        // Left the heavy catalogue fetches untouched — genres, and the
        // "Recently Added" query, which since the row stopped being a bare
        // `/Items/Latest` is a `[.movie, .series]` `getItems`. It must be told
        // apart from the FAVORITES rail, which queries the same two kinds and
        // legitimately runs here — hence `isFavorite == nil`, the same
        // discriminator the full-load test uses.
        #expect(api.getGenresCallCount == 0)
        #expect(api.getItemsQueries.contains {
            $0.includeItemTypes == [.movie, .series] && $0.isFavorite == nil
        } == false)
        // And the rails reflect server truth.
        #expect(vm.resumeItems.count == 1)
        #expect(vm.nextUpItems.count == 1)
    }

    // MARK: - Genre retry (stale-index regression)
    //
    // `retryGenre` suspends on the fetch; `genreRows` can be emptied or
    // reordered meanwhile (pull-to-refresh, a genre-selection change, another
    // retry chip). Reusing the pre-await index crashed with "Index out of
    // range" or wrote into the wrong row.

    @Test("retryGenre bails silently when its row disappears during the fetch")
    func retryGenreRowRemovedMidFlight() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.genreRows = [GenreRow(genre: "Action", state: .failed),
                        GenreRow(genre: "Comedy", state: .failed)]
        // Runs while `retryGenre` is suspended — same effect as a concurrent
        // `loadGenreRows` wiping the rows.
        api.getItemsHandler = { _ in
            await MainActor.run { vm.genreRows = [] }
            return ([], 0)
        }

        await vm.retryGenre("Action", using: AppState.forTesting(api: api))

        #expect(vm.genreRows.isEmpty)
    }

    @Test("retryGenre re-resolves the index when rows shift during the fetch")
    func retryGenreIndexShiftsMidFlight() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.genreRows = [GenreRow(genre: "Action", state: .failed),
                        GenreRow(genre: "Comedy", state: .failed),
                        GenreRow(genre: "Drama", state: .failed)]
        // Drop the row ahead of the retried one: "Drama" moves from index 2 to 1
        // and the old index would now be out of bounds.
        api.getItemsHandler = { _ in
            await MainActor.run { vm.genreRows.removeFirst() }
            return ([makeSeasonEpisode(id: "d1", name: "Dramatic")], 1)
        }

        await vm.retryGenre("Drama", using: AppState.forTesting(api: api))

        #expect(vm.genreRows.map(\.genre) == ["Comedy", "Drama"])
        #expect(vm.genreRows.first(where: { $0.genre == "Drama" })?.state != .failed)
        #expect(vm.genreRows.first(where: { $0.genre == "Comedy" })?.state == .failed)
    }

    @Test("retryGenre no-ops when the genre isn't in genreRows at all")
    func retryGenreUnknownGenre() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.genreRows = [GenreRow(genre: "Action", state: .failed)]

        await vm.retryGenre("Comedy", using: AppState.forTesting(api: api))

        #expect(vm.genreRows.count == 1)
        #expect(vm.genreRows[0].state == .failed)
        #expect(api.getItemsCalls.isEmpty)
    }
}

/// Tri-state sentinel: a missing/empty `home.selectedGenres` string means
/// "never configured" (→ deterministic default prefix) while an explicit `[]`
/// means "configured, zero rows". Locks that empty-string ≠ empty-array.
@Suite("HomeGenrePreferences", .serialized)
struct HomeGenrePreferencesTests {

    private let key = SettingsKey.homeSelectedGenres

    private let defaults = UserDefaults.isolatedForTesting()

    private func clear() { defaults.removeObject(forKey: key) }

    @Test("missing key → not configured, renders the default prefix")
    func unconfiguredMissing() {
        clear(); defer { clear() }
        #expect(HomeGenrePreferences.isConfigured(in: defaults) == false)
        let available = ["Action", "Comedy", "Drama", "Fantasy", "Horror", "Mystery", "Romance"]
        #expect(HomeGenrePreferences.effectiveGenres(available: available, in: defaults)
                == Array(available.prefix(HomeGenrePreferences.defaultRowCount)))
    }

    @Test("empty-string value is still treated as unconfigured")
    func emptyStringUnconfigured() {
        clear(); defer { clear() }
        defaults.set("", forKey: key)
        #expect(HomeGenrePreferences.isConfigured(in: defaults) == false)
        #expect(HomeGenrePreferences.effectiveGenres(available: ["Action", "Comedy"], in: defaults) == ["Action", "Comedy"])
    }

    @Test("explicit empty array is configured and yields zero rows")
    func explicitEmptyArray() {
        clear(); defer { clear() }
        HomeGenrePreferences.setSelectedGenres([], in: defaults)
        #expect(HomeGenrePreferences.isConfigured(in: defaults) == true)
        #expect(HomeGenrePreferences.effectiveGenres(available: ["Action", "Comedy"], in: defaults).isEmpty)
    }

    @Test("explicit picks intersect availability and follow canonical order")
    func explicitPicks() {
        clear(); defer { clear() }
        HomeGenrePreferences.setSelectedGenres(["Horror", "Action", "Unavailable"], in: defaults)
        #expect(HomeGenrePreferences.isConfigured(in: defaults) == true)
        let available = ["Action", "Comedy", "Drama", "Horror"]
        #expect(HomeGenrePreferences.effectiveGenres(available: available, in: defaults) == ["Action", "Horror"])
    }
}

/// Recette 2026-10-08, lot 4 : la reprise et « Ajouts récents ».
@MainActor
@Suite("HomeViewModel — reprise et ajouts récents")
struct HomeResumeRemovalTests {

    private func makeItem(id: String, isPlayed: Bool, positionTicks: Int) -> BaseItemDto {
        var item = BaseItemDto()
        item.id = id
        item.name = id
        item.type = .movie
        var data = UserItemDataDto(key: id)
        data.isPlayed = isPlayed
        data.playbackPositionTicks = positionTicks
        item.userData = data
        return item
    }

    // M2-12 : retirer un revisionnage de « Reprendre » effaçait son état vu.
    @Test("Retirer un titre VU de la reprise le garde vu (MarkPlayed sans date)")
    func removingAWatchedItemKeepsItWatched() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.resumeItems = [makeItem(id: "ed", isPlayed: true, positionTicks: 760_000_000)]
        await vm.removeResumeItem(vm.resumeItems[0], using: AppState.forTesting(api: api), toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == ["ed"])
        #expect(api.markUnplayedCalls.isEmpty)
        #expect(vm.resumeItems.isEmpty)
    }

    private func makeNextUpEpisode(id: String, seriesId: String) -> BaseItemDto {
        var item = BaseItemDto()
        item.id = id
        item.type = .episode
        item.seriesID = seriesId
        return item
    }

    @Test("Retirer de À suivre : la carte part, rien de l'état vu ne bouge")
    func removingFromNextUpHidesTheSeries() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.nextUpItems = [makeNextUpEpisode(id: "s2e23", seriesId: "arrow"), makeNextUpEpisode(id: "e8", seriesId: "silo")]
        await vm.removeNextUpItem(vm.nextUpItems[0], using: AppState.forTesting(api: api), toast: ToastCenter(), loc: LocalizationManager())
        #expect(vm.nextUpItems.map(\.id) == ["e8"])
        #expect(api.hideFromNextUpCalls == [["arrow", "s2e23"]])
        #expect(api.markPlayedCalls.isEmpty && api.markUnplayedCalls.isEmpty)
    }

    @Test("Retirer de À suivre en échec : la carte revient à sa place")
    func failedNextUpRemovalRestoresTheCard() async {
        let api = MockAPIClient()
        api.hideFromNextUpShouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.nextUpItems = [makeNextUpEpisode(id: "s2e23", seriesId: "arrow"), makeNextUpEpisode(id: "e8", seriesId: "silo")]
        await vm.removeNextUpItem(vm.nextUpItems[0], using: AppState.forTesting(api: api), toast: ToastCenter(), loc: LocalizationManager())
        #expect(vm.nextUpItems.map(\.id) == ["s2e23", "e8"])
    }

    // The server's next up names the episode in progress: it sat in both rails.
    @Test("Un épisode visible dans « Reprendre » n'est pas répété dans « À suivre »")
    func nextUpLeavesOutWhatResumeShows() {
        let nextUp = [
            makeNextUpEpisode(id: "started", seriesId: "chrono"),
            makeNextUpEpisode(id: "e8", seriesId: "silo"),
            makeNextUpEpisode(id: "beyond-the-resume-limit", seriesId: "arrow"),
        ]
        // Another episode of a series in « Reprendre » hides nothing.
        let resume = [
            makeItem(id: "dune", isPlayed: false, positionTicks: 10),
            makeNextUpEpisode(id: "started", seriesId: "chrono"),
            makeNextUpEpisode(id: "e2-rewatched", seriesId: "silo"),
        ]
        let atLoad = Set(resume.compactMap(\.id))
        func visible(_ resume: [BaseItemDto], hidden: Set<String>? = nil, shown: Bool = true) -> [String?] {
            HomeViewModel.visibleNextUp(nextUp, hidden: hidden ?? atLoad, resume: resume, showsResume: shown).map(\.id)
        }
        #expect(visible(resume) == ["e8", "beyond-the-resume-limit"])
        // Started since the last full load: its card stays.
        #expect(visible(resume, hidden: ["dune"]) == nextUp.map(\.id))
        // « Reprendre » switched off in Settings, or empty: nothing is a repeat.
        #expect(visible(resume, shown: false) == nextUp.map(\.id))
        #expect(visible([]) == nextUp.map(\.id))
        // Items without an id match nothing.
        #expect(HomeViewModel.visibleNextUp([BaseItemDto()], hidden: atLoad, resume: [BaseItemDto()], showsResume: true).count == 1)
    }

    private func drawnNextUp(_ vm: HomeViewModel) -> [String?] {
        HomeViewModel.visibleNextUp(
            vm.nextUpItems, hidden: vm.nextUpHiddenIds, resume: vm.resumeItems, showsResume: true
        ).map(\.id)
    }

    @Test("Retiré de « Reprendre », l'épisode revient dans « À suivre »")
    func removedFromResumeComesBackInNextUp() async {
        let api = MockAPIClient()
        let started = makeNextUpEpisode(id: "started", seriesId: "chrono")
        api.stubbedResumeItems = [started]
        api.stubbedNextUpItems = [started, makeNextUpEpisode(id: "e8", seriesId: "silo")]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)
        await vm.load(using: appState)
        #expect(drawnNextUp(vm) == ["e8"])
        await vm.removeResumeItem(vm.resumeItems[0], using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(drawnNextUp(vm) == ["started", "e8"])
    }

    // tvOS : une carte qui a le focus et qu'on retire le perd (21/12).
    @Test("Lancé depuis « À suivre », l'épisode y garde sa carte jusqu'au prochain chargement complet")
    func startedFromNextUpKeepsItsCardUntilAFullLoad() async {
        let api = MockAPIClient()
        let e8 = makeNextUpEpisode(id: "e8", seriesId: "silo")
        let started = makeNextUpEpisode(id: "started", seriesId: "chrono")
        api.stubbedResumeItems = [started]
        api.stubbedNextUpItems = [started, e8]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let appState = AppState.forTesting(api: api)
        await vm.load(using: appState)
        #expect(drawnNextUp(vm) == ["e8"])

        // e8 played part-way: the light refresh lists it in both rails.
        api.stubbedResumeItems = [e8, started]
        await vm.refreshUserDataRails(using: appState, showNextUp: true, showFavorites: false)
        #expect(vm.resumeItems.map(\.id) == ["e8", "started"])
        #expect(drawnNextUp(vm) == ["e8"])

        // One that left « Reprendre » and is started again from « À suivre ».
        api.stubbedResumeItems = [e8]
        await vm.refreshUserDataRails(using: appState, showNextUp: true, showFavorites: false)
        #expect(drawnNextUp(vm) == ["started", "e8"])
        api.stubbedResumeItems = [started, e8]
        await vm.refreshUserDataRails(using: appState, showNextUp: true, showFavorites: false)
        #expect(drawnNextUp(vm) == ["started", "e8"])

        await vm.load(using: appState)
        #expect(drawnNextUp(vm).isEmpty)
    }

    @Test("Retirer un titre non vu de la reprise efface sa progression (MarkUnplayed)")
    func removingAnUnwatchedItemClearsIt() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.resumeItems = [makeItem(id: "sintel", isPlayed: false, positionTicks: 4_870_000_000)]
        await vm.removeResumeItem(vm.resumeItems[0], using: AppState.forTesting(api: api), toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markUnplayedCalls == ["sintel"])
        #expect(api.markPlayedCalls.isEmpty)
    }

    // M2-10 : « Ajouts récents » gardait un instantané « 9 % vu » après un
    // marquage fait ailleurs, et proposait « Reprendre ».
    @Test("Le rafraîchissement userData relit la progression des cartes « Ajouts récents »")
    func userDataRefreshPatchesRecentlyAddedProgress() async {
        let api = MockAPIClient()
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.latestItems = [
            makeItem(id: "ed", isPlayed: true, positionTicks: 600_000_000),
            makeItem(id: "dune", isPlayed: false, positionTicks: 0),
        ]
        var fresh = UserItemDataDto(key: "ed")
        fresh.isPlayed = false
        fresh.playbackPositionTicks = 0
        api.stubbedItemUserData = fresh

        await vm.refreshUserDataRails(using: AppState.forTesting(api: api), showNextUp: false, showFavorites: false)

        #expect(vm.latestItems[0].userData?.playbackPositionTicks == 0)
        #expect(vm.latestItems[0].userData?.isPlayed == false)
        // Only the card showing a progress costs a request — never the row.
        #expect(api.getItemUserDataCallCount == 1)
        #expect(api.getItemsQueries.contains {
            $0.includeItemTypes == [.movie, .series] && $0.isFavorite == nil
        } == false)
    }
}

// MARK: - Back in the app after an absence

@MainActor
@Suite("Accueil — retour dans l'app")
struct HomeReturnTests {

    private func makeItem(id: String, isPlayed: Bool = false, positionTicks: Int = 0) -> BaseItemDto {
        var item = BaseItemDto()
        item.id = id
        item.name = id
        item.type = .movie
        item.userData = userData(id, isPlayed: isPlayed, positionTicks: positionTicks)
        return item
    }

    private func userData(_ id: String, isPlayed: Bool, positionTicks: Int = 0) -> UserItemDataDto {
        var data = UserItemDataDto(key: id)
        data.isPlayed = isPlayed
        data.playbackPositionTicks = positionTicks
        return data
    }

    @Test("Seul un passage en arrière-plan d'au moins 10 s compte comme une absence")
    func onlyARealAbsenceCounts() {
        #expect(!HomeReturnPolicy.isAbsence(nil))
        #expect(!HomeReturnPolicy.isAbsence(.zero))
        #expect(!HomeReturnPolicy.isAbsence(.milliseconds(9_999)))
        #expect(HomeReturnPolicy.isAbsence(.seconds(10)))
        #expect(HomeReturnPolicy.isAbsence(.seconds(3600)))
    }

    @Test("Rien n'est demandé derrière un autre onglet ni sous un lecteur")
    func waitsUntilHomeIsSeen() {
        #expect(HomeReturnPolicy.refreshesNow(isVisible: true, playerIsUp: false))
        #expect(!HomeReturnPolicy.refreshesNow(isVisible: false, playerIsUp: false))
        #expect(!HomeReturnPolicy.refreshesNow(isVisible: true, playerIsUp: true))
        #expect(!HomeReturnPolicy.refreshesNow(isVisible: false, playerIsUp: true))
    }

    @Test("Au retour : les deux rangées sont relues, les marques corrigées sur place, aucune rangée redemandée")
    func returnRefreshesRailsAndMarks() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(id: "half", positionTicks: 42)]
        api.stubbedNextUpItems = [makeItem(id: "next")]
        api.stubbedUserData = [
            "latest": userData("latest", isPlayed: true), "fav": userData("fav", isPlayed: true),
            "season": userData("season", isPlayed: true), "similar": userData("similar", isPlayed: true),
            "genre": userData("genre", isPlayed: true),
        ]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.resumeItems = [makeItem(id: "finished-elsewhere", positionTicks: 7)]
        vm.latestItems = [makeItem(id: "latest"), makeItem(id: "gone-from-server")]
        vm.favoriteItems = [makeItem(id: "fav")]
        vm.seasonRowItems = [makeItem(id: "season")]
        vm.becauseYouWatched = BecauseYouWatchedRail(
            seed: BecauseYouWatchedSeed(id: "seed", title: "Seed", kind: .movie, imageTag: nil),
            items: [makeItem(id: "similar")]
        )
        vm.genreRows = [
            GenreRow(genre: "Action", state: .items([makeItem(id: "genre")])),
            GenreRow(genre: "Drame", state: .failed),
        ]

        let read = await vm.refreshAfterAbsence(using: .forTesting(api: api))

        #expect(read)
        #expect(vm.resumeItems.map(\.id) == ["half"])
        #expect(vm.nextUpItems.map(\.id) == ["next"])
        #expect(vm.heroItem?.id == "half")
        // Same cards, same order: only the marks moved.
        #expect(vm.latestItems.map(\.id) == ["latest", "gone-from-server"])
        #expect(vm.latestItems.map(\.userData?.isPlayed) == [true, false])
        #expect(vm.favoriteItems.first?.userData?.isPlayed == true)
        #expect(vm.seasonRowItems.first?.userData?.isPlayed == true)
        #expect(vm.becauseYouWatched?.items.map(\.id) == ["similar"])
        #expect(vm.becauseYouWatched?.items.first?.userData?.isPlayed == true)
        guard case .items(let action) = vm.genreRows[0].state else {
            Issue.record("the genre row lost its cards")
            return
        }
        #expect(action.first?.userData?.isPlayed == true)
        #expect(vm.genreRows[1] == GenreRow(genre: "Drame", state: .failed))
        // One request for all the marks; no list is asked again.
        #expect(api.getUserDataRequests == [["fav", "genre", "gone-from-server", "latest", "season", "similar"]])
        #expect(api.getItemsQueries.isEmpty)
        #expect(api.getGenresCallCount == 0)
    }

    @Test("Serveur muet au retour : la page reste telle quelle, à redemander")
    func failedReturnKeepsThePage() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.resumeItems = [makeItem(id: "r", positionTicks: 7)]
        vm.nextUpItems = [makeItem(id: "n")]
        vm.latestItems = [makeItem(id: "l")]

        let read = await vm.refreshAfterAbsence(using: .forTesting(api: api))

        #expect(!read)
        #expect(vm.resumeItems.map(\.id) == ["r"])
        #expect(vm.nextUpItems.map(\.id) == ["n"])
        #expect(vm.latestItems.map(\.id) == ["l"])
        #expect(vm.loadFailure == nil)
    }

    @Test("« À suivre » seul en échec : « Reprendre » est à jour, et l'ensemble reste à redemander")
    func oneSilentRailIsAskedAgain() async {
        let api = MockAPIClient()
        api.nextUpEpisodesShouldThrow = true
        api.stubbedResumeItems = [makeItem(id: "half", positionTicks: 42)]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.nextUpItems = [makeItem(id: "n")]

        let read = await vm.refreshAfterAbsence(using: .forTesting(api: api))

        #expect(!read)
        #expect(vm.resumeItems.map(\.id) == ["half"])
        #expect(vm.nextUpItems.map(\.id) == ["n"])
    }

    @Test("Rechargement en échec sous des rangées affichées : le retour les relit quand même")
    func returnRefreshesRowsAFailedReloadLeft() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeItem(id: "before", positionTicks: 7)]
        let appState = AppState.forTesting(api: api)
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        await vm.load(using: appState)
        #expect(vm.lastLoadIsComplete)

        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        await vm.load(using: appState)
        #expect(vm.loadFailure != nil, "pré-condition : tout a échoué")
        #expect(!vm.isHomeEmpty, "pré-condition : les rangées sont restées")
        #expect(!vm.lastLoadIsComplete)

        api.shouldThrow = false
        api.stubbedResumeItems = [makeItem(id: "after", positionTicks: 9)]
        let read = await vm.refreshAfterAbsence(using: appState)

        #expect(read)
        #expect(vm.resumeItems.map(\.id) == ["after"])
    }

    @Test("Rechargement incomplet : ce qu'il remplaçait reste dû")
    func anIncompleteReloadLeavesTheRefreshOwed() async {
        #expect(HomeReturnPolicy.stillOwed(owedBefore: true, reloadIsComplete: false))
        #expect(!HomeReturnPolicy.stillOwed(owedBefore: true, reloadIsComplete: true))
        #expect(!HomeReturnPolicy.stillOwed(owedBefore: false, reloadIsComplete: false))

        // One silent rail is enough, though the page itself loaded.
        let api = MockAPIClient()
        api.nextUpEpisodesShouldThrow = true
        api.stubbedResumeItems = [makeItem(id: "r", positionTicks: 7)]
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        await vm.load(using: .forTesting(api: api))
        #expect(vm.loadFailure == nil)
        #expect(!vm.lastLoadIsComplete)
    }

    @Test("Page d'erreur : elle garde sa propre relance")
    func errorPageIsLeftAlone() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        let appState = AppState.forTesting(api: api)
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        await vm.load(using: appState)
        #expect(vm.loadFailure != nil)
        let asked = api.getResumeItemsCallCount

        let read = await vm.refreshAfterAbsence(using: appState)

        #expect(read)
        #expect(api.getResumeItemsCallCount == asked)
        #expect(vm.loadFailure != nil)
    }
}

// MARK: - Cold-start snapshot

/// Free so the `@Sendable` mock handlers could call it too.
private func makeSnapshotItem(_ id: String) -> BaseItemDto {
    var item = BaseItemDto()
    item.id = id
    item.name = id
    return item
}

@MainActor
@Suite("Home snapshot (cold-start first paint)")
struct HomeSnapshotTests {

    /// A private directory per test: suites run in parallel, and the real
    /// Caches directory must never be touched by a test.
    private func makeStore() -> HomeSnapshotStore {
        HomeSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("HomeSnapshotTests-\(UUID().uuidString)", isDirectory: true))
    }

    /// The snapshot is keyed by the ACTIVE server, which only a hydrated
    /// registry provides — same construction as `SearchViewModelHistoryTests`.
    private func makeAppState(api: MockAPIClient, serverId: String = "srv") -> AppState {
        let keychain = MockKeychain()
        keychain.savedServers = [
            ServerEntry(id: serverId, name: "NAS", url: URL(string: "https://a.local")!,
                        accessToken: "tok", userId: "user1")
        ]
        keychain.savedActiveServerId = serverId
        let appState = AppState(apiClient: api, keychain: keychain)
        appState.loadServersFromKeychain()
        appState.currentUserId = "user1"
        return appState
    }

    @Test("A snapshot round-trips, per server + user + content-age cap")
    func storeRoundTrips() {
        let store = makeStore()
        let snapshot = HomeSnapshot(resumeItems: [makeSnapshotItem("r")], latestItems: [makeSnapshotItem("l")])
        store.save(snapshot, serverId: "srv", userId: "user1", maxContentAge: 0)

        #expect(store.load(serverId: "srv", userId: "user1", maxContentAge: 0) == snapshot)
        #expect(store.load(serverId: "srv", userId: "user2", maxContentAge: 0) == nil)
        #expect(store.load(serverId: "srv", userId: "user1", maxContentAge: 12) == nil,
                "a different cap must never read another cap's rails")
        #expect(store.load(serverId: "other", userId: "user1", maxContentAge: 0) == nil)
    }

    @Test("A library's file is its own: neither Home's nor another library's, and it goes with the server")
    func librarySeparation() {
        let store = makeStore()
        let films = LibrarySnapshot.page(itemType: .movie, parentId: nil)
        let snapshot = LibrarySnapshot(
            heroItem: makeSnapshotItem("h"), totalCount: 12, genres: ["Drama"],
            itemsByGenre: ["Drama": [makeSnapshotItem("d")]], collections: [makeSnapshotItem("c")])
        store.save(snapshot, serverId: "srv", userId: "user1", maxContentAge: 0, page: films)
        func library(_ page: String, user: String = "user1", cap: Int = 0) -> LibrarySnapshot? {
            store.load(LibrarySnapshot.self, serverId: "srv", userId: user, maxContentAge: cap, page: page)
        }
        #expect(library(films) == snapshot)
        #expect(library(LibrarySnapshot.page(itemType: .series, parentId: nil)) == nil)
        #expect(library(LibrarySnapshot.page(itemType: .movie, parentId: "view")) == nil)
        #expect(library(films, user: "user2") == nil)
        #expect(library(films, cap: 10) == nil)
        #expect(store.load(serverId: "srv", userId: "user1", maxContentAge: 0) == nil, "Home has none")
        store.clear(serverId: "srv")
        #expect(library(films) == nil)
    }

    private func libraryAPI(hero: String) -> MockAPIClient {
        let api = MockAPIClient()
        api.stubbedItems = [makeSnapshotItem(hero)]
        api.stubbedGenres = ["Drama"]
        return api
    }

    @Test("Films opens on its last known page when nobody answers; the first answer replaces it whole")
    func libraryShownInAnOutage() async {
        let store = makeStore()
        let api = libraryAPI(hero: "old")
        let appState = makeAppState(api: api)
        appState.settingsDefaults = UserDefaults.isolatedForTesting()
        let loc = LocalizationManager()
        let first = MediaLibraryViewModel(itemType: .movie, snapshotStore: store)
        await first.loadInitial(using: appState, loc: loc)
        await first.snapshotSave?.value
        store.clear(serverId: "none")   // waits for the queued save

        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        let cold = MediaLibraryViewModel(itemType: .movie, snapshotStore: store)
        await cold.loadInitial(using: appState, loc: loc)
        #expect(cold.isShowingSnapshot && cold.hasPresentedContent && !cold.isLoading)
        #expect(cold.loadFailure == nil)
        #expect(cold.heroItem?.id == "old")
        #expect(cold.itemsByGenre["Drama"]?.map(\.id) == ["old"])
        #expect(cold.snapshotSave == nil, "never saved again from itself")

        // Another library has none: the error page.
        let series = MediaLibraryViewModel(itemType: .series, snapshotStore: store)
        await series.loadInitial(using: appState, loc: loc)
        #expect(!series.hasPresentedContent && series.loadFailure != nil)

        // The server is there and refuses: not the time for an old page.
        api.stubbedError = APIError.unacceptableStatusCode(500)
        await cold.reload(using: appState, loc: loc)
        #expect(cold.heroItem == nil && cold.loadFailure != nil)

        api.shouldThrow = false
        api.stubbedItems = [makeSnapshotItem("new")]
        api.stubbedGenres = ["Comedy"]
        await cold.reload(using: appState, loc: loc)
        #expect(!cold.isShowingSnapshot)
        #expect(cold.heroItem?.id == "new")
        #expect(cold.itemsByGenre.keys.sorted() == ["Comedy"])
    }

    @Test("A page with a hole in it is not kept: a row of genre, or the collections, unanswered")
    func partialLibraryNotSaved() async {
        for failsOnGenre in [true, false] {
            let store = makeStore()
            let api = libraryAPI(hero: "h")
            if failsOnGenre { api.genreItemsShouldThrow = true } else { api.libraryCollectionsShouldThrow = true }
            let appState = makeAppState(api: api)
            appState.settingsDefaults = UserDefaults.isolatedForTesting()
            let vm = MediaLibraryViewModel(itemType: .movie, snapshotStore: store)
            await vm.loadInitial(using: appState, loc: LocalizationManager())
            await vm.snapshotSave?.value
            store.clear(serverId: "none")   // waits for the queued save
            #expect(vm.heroItem?.id == "h")
            #expect(store.load(
                LibrarySnapshot.self, serverId: "srv", userId: "user1", maxContentAge: 0,
                page: LibrarySnapshot.page(itemType: .movie, parentId: nil)) == nil)
        }
    }

    @Test("A snapshot of another format version is ignored")
    func otherVersionIgnored() {
        let store = makeStore()
        var snapshot = HomeSnapshot(resumeItems: [makeSnapshotItem("r")])
        snapshot.version = HomeSnapshot.currentVersion + 1
        store.save(snapshot, serverId: "srv", userId: "user1", maxContentAge: 0)

        #expect(store.load(serverId: "srv", userId: "user1", maxContentAge: 0) == nil)
    }

    @Test("Clearing a server removes its files only")
    func clearIsPerServer() {
        let store = makeStore()
        let snapshot = HomeSnapshot(resumeItems: [makeSnapshotItem("r")])
        store.save(snapshot, serverId: "A", userId: "user1", maxContentAge: 0)
        store.save(snapshot, serverId: "A", userId: "user2", maxContentAge: 12)
        store.save(snapshot, serverId: "AB", userId: "user1", maxContentAge: 0)

        store.clear(serverId: "A")

        #expect(store.load(serverId: "A", userId: "user1", maxContentAge: 0) == nil)
        #expect(store.load(serverId: "A", userId: "user2", maxContentAge: 12) == nil)
        #expect(store.load(serverId: "AB", userId: "user1", maxContentAge: 0) == snapshot,
                "a server whose id merely STARTS with the cleared one is untouched")
    }

    @Test("A cold load paints the snapshot while phase 1 is in flight, then phase 1 replaces it")
    func coldLoadPaintsSnapshotThenReplacesIt() async {
        let store = makeStore()
        store.save(HomeSnapshot(resumeItems: [makeSnapshotItem("old")], favoriteItems: [makeSnapshotItem("fav-old")]),
                   serverId: "srv", userId: "user1", maxContentAge: 0)
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeSnapshotItem("new")]
        let gate = TestLatch()
        api.resumeGate = gate
        let vm = HomeViewModel(defaults: .isolatedForTesting(), snapshotStore: store)

        let load = Task { await vm.load(using: makeAppState(api: api)) }

        let painted = await eventually { vm.resumeItems.map(\.id) == ["old"] }
        #expect(painted, "the snapshot must paint before phase 1 answers")
        #expect(vm.isShowingSnapshot)
        #expect(vm.isLoading == false, "the skeleton drops on the snapshot")
        #expect(vm.heroItem?.id == "old")

        gate.open()
        await load.value

        #expect(vm.resumeItems.map(\.id) == ["new"])
        #expect(vm.favoriteItems.isEmpty, "nothing read from disk outlives phase 1")
        #expect(vm.isShowingSnapshot == false)
        let saved = await eventually {
            store.load(serverId: "srv", userId: "user1", maxContentAge: 0)?.resumeItems.map(\.id) == ["new"]
        }
        #expect(saved, "a clean phase 1 becomes the next cold start's snapshot")
    }

    @Test("Leaving Home during its very first load does not empty it for good")
    func leavingDuringTheFirstLoad() async {
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeSnapshotItem("film")]
        let gate = TestLatch()
        api.resumeGate = gate
        let vm = HomeViewModel(defaults: .isolatedForTesting(), snapshotStore: makeStore())
        let appState = makeAppState(api: api)

        // The page's `.task`, which SwiftUI cancels on a tab switch.
        let page = Task { await vm.loadInitial(using: appState) }
        let asked = await eventually { api.getResumeItemsCallCount == 1 }
        #expect(asked)
        page.cancel()
        gate.open()
        await page.value

        // Back on the page: the same load, never a second one.
        await vm.loadInitial(using: appState)
        #expect(vm.resumeItems.map(\.id) == ["film"])
        #expect(vm.heroItem?.id == "film")
        #expect(vm.loadFailure == nil)
        #expect(api.getResumeItemsCallCount == 1)
    }

    @Test("A phase 1 failing everywhere drops the snapshot for the error state")
    func totalFailureDropsSnapshot() async {
        let store = makeStore()
        store.save(HomeSnapshot(resumeItems: [makeSnapshotItem("old")]),
                   serverId: "srv", userId: "user1", maxContentAge: 0)
        let api = MockAPIClient()
        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        let gate = TestLatch()
        api.resumeGate = gate
        let vm = HomeViewModel(defaults: .isolatedForTesting(), snapshotStore: store)

        let load = Task { await vm.load(using: makeAppState(api: api)) }
        let painted = await eventually { vm.isShowingSnapshot }
        #expect(painted)

        gate.open()
        await load.value

        #expect(vm.resumeItems.isEmpty)
        #expect(vm.heroItem == nil)
        #expect(vm.loadFailure != nil, "a server that answers no shows the error, not yesterday's Home")
    }

    /// Fails as fast as a refused connection does: before the disk is read.
    @Test("Nobody there: the last known Home stays, is not saved again, and the first real answer replaces it whole")
    func outageKeepsSnapshot() async {
        let store = makeStore()
        let known = HomeSnapshot(resumeItems: [makeSnapshotItem("old")], favoriteItems: [makeSnapshotItem("fav-old")])
        store.save(known, serverId: "srv", userId: "user1", maxContentAge: 0)
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        api.seriesWithRecentEpisodesShouldThrow = true
        let appState = makeAppState(api: api)
        let vm = HomeViewModel(defaults: .isolatedForTesting(), snapshotStore: store)

        await vm.load(using: appState)
        #expect(vm.resumeItems.map(\.id) == ["old"])
        #expect(vm.heroItem?.id == "old")
        #expect(vm.isShowingSnapshot)
        #expect(!vm.isLoading && !vm.isHomeEmpty)
        #expect(vm.loadFailure != nil, "it did fail: the refresh of the return is owed")

        // A second failure, then two rails that would refresh alone: no change.
        await vm.reload(using: appState)
        #expect(vm.favoriteItems.map(\.id) == ["fav-old"])
        #expect(await vm.refreshAfterAbsence(using: appState))
        store.clear(serverId: "another")
        #expect(store.load(serverId: "srv", userId: "user1", maxContentAge: 0) == known)

        api.shouldThrow = false
        api.stubbedResumeItems = [makeSnapshotItem("new")]
        await vm.reload(using: appState)
        #expect(vm.resumeItems.map(\.id) == ["new"])
        #expect(vm.favoriteItems.isEmpty, "nothing read from disk outlives the first real answer")
        #expect(!vm.isShowingSnapshot)
        #expect(vm.loadFailure == nil)
    }

    /// A child is handed the device while the server is away: what was read
    /// without a cap must not stay, wherever it came from.
    @Test("The age cap changes, then nobody answers: what another cap let through goes", arguments: [true, false])
    func capChangeDuringAnOutage(fromDisk: Bool) async {
        let store = makeStore()
        store.save(HomeSnapshot(resumeItems: [makeSnapshotItem("adult")], nextUpItems: [makeSnapshotItem("adult-next")]),
                   serverId: "srv", userId: "user1", maxContentAge: 0)
        store.save(HomeSnapshot(resumeItems: [makeSnapshotItem("child")]),
                   serverId: "srv", userId: "user1", maxContentAge: 10)
        let api = MockAPIClient()
        api.stubbedError = URLError(.cannotConnectToHost)
        api.stubbedResumeItems = [makeSnapshotItem("adult")]
        api.shouldThrow = fromDisk
        api.seriesWithRecentEpisodesShouldThrow = fromDisk
        let appState = makeAppState(api: api)
        let defaults = UserDefaults.isolatedForTesting()
        let vm = HomeViewModel(defaults: defaults, snapshotStore: store)
        await vm.load(using: appState)
        #expect(vm.resumeItems.map(\.id) == ["adult"])

        api.shouldThrow = true
        api.seriesWithRecentEpisodesShouldThrow = true
        defaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        await vm.reload(using: appState)
        #expect(vm.resumeItems.map(\.id) == ["child"], "that cap's own last known Home")
        #expect(vm.heroItem?.id == "child")
        #expect(vm.nextUpItems.isEmpty)

        // A cap that has none: the error page.
        defaults.set(6, forKey: SettingsKey.privacyMaxContentAge)
        await vm.reload(using: appState)
        #expect(vm.isHomeEmpty)
        #expect(vm.loadFailure != nil)
    }

    @Test("Nobody there and no known Home: the error page")
    func outageWithoutSnapshot() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        api.seriesWithRecentEpisodesShouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting(), snapshotStore: makeStore())
        await vm.load(using: makeAppState(api: api))
        #expect(vm.isHomeEmpty)
        #expect(vm.loadFailure.flatMap { ServerOutage($0) } == .unreachable)
    }

    @Test("One rail that failed: the snapshot on disk stays, never replaced by a short one")
    func partialFailureKeepsTheSavedSnapshot() async {
        let store = makeStore()
        let saved = HomeSnapshot(resumeItems: [makeSnapshotItem("old")], nextUpItems: [makeSnapshotItem("next-old")])
        store.save(saved, serverId: "srv", userId: "user1", maxContentAge: 0)
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeSnapshotItem("new")]
        api.nextUpEpisodesShouldThrow = true
        let vm = HomeViewModel(defaults: .isolatedForTesting(), snapshotStore: store)

        await vm.load(using: makeAppState(api: api))

        #expect(vm.resumeItems.map(\.id) == ["new"])
        // Waits for any save already queued.
        store.clear(serverId: "another")
        #expect(store.load(serverId: "srv", userId: "user1", maxContentAge: 0) == saved)
    }

    @Test("No active server, no snapshot: the test-host path never touches the disk")
    func noActiveServerNoSnapshot() async {
        let store = makeStore()
        let api = MockAPIClient()
        api.stubbedResumeItems = [makeSnapshotItem("new")]
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "user1"
        let vm = HomeViewModel(defaults: .isolatedForTesting(), snapshotStore: store)

        await vm.load(using: appState)

        #expect(vm.resumeItems.map(\.id) == ["new"])
        let files = (try? FileManager.default.contentsOfDirectory(atPath: store.directory?.path ?? "")) ?? []
        #expect(files.isEmpty)
    }
}

// MARK: - « Reprendre ici » (spec 2026-10-24)

@MainActor
@Suite("Accueil — Reprendre ici")
struct HomeResumeHereTests {
    private func tvSession(canStop: Bool = true) -> SessionInfoDto {
        var session = SessionInfoDto()
        session.id = "s-tv"
        session.userID = "user1"
        session.deviceID = "device-tv"
        session.deviceName = "Apple TV"
        session.isSupportsRemoteControl = canStop
        session.nowPlayingItem = BaseItemDto(id: "movie-1")
        var state = PlayerStateInfo()
        state.positionTicks = 25_330_000_000
        state.isPaused = true
        session.playState = state
        return session
    }

    private func setup(allowed: Bool, canStop: Bool = true) -> (HomeViewModel, AppState, MockAPIClient) {
        let api = MockAPIClient()
        api.stubbedControllableSessions = [tvSession(canStop: canStop)]
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "user1"
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        vm.allowsElsewhere = { allowed }
        return (vm, appState, api)
    }

    @Test("Pro: the item playing on the Apple TV is known; free: nothing is asked")
    func gate() async {
        let (pro, proState, proAPI) = setup(allowed: true)
        await pro.refreshElsewhere(using: proState)
        #expect(pro.elsewhere["movie-1"]?.deviceName == "Apple TV")
        #expect(proAPI.controllableSessionsCallCount == 1)

        let (free, freeState, freeAPI) = setup(allowed: false)
        await free.refreshElsewhere(using: freeState)
        #expect(free.elsewhere.isEmpty)
        #expect(freeAPI.controllableSessionsCallCount == 0)
    }

    @Test("Handing off tells the source, then stops it — once — and the pill does not come back")
    func handOff() async throws {
        let (vm, appState, api) = setup(allowed: true)
        await vm.refreshElsewhere(using: appState)
        let entry = try #require(vm.elsewhere["movie-1"])

        vm.handOff(entry, using: appState, message: "Lecture reprise sur iPhone")
        vm.handOff(entry, using: appState, message: "Lecture reprise sur iPhone")
        #expect(vm.elsewhere.isEmpty)
        await eventually { api.handoffCalls.count == 2 }
        #expect(api.handoffCalls == ["message:s-tv:Lecture reprise sur iPhone", "stop:s-tv"])

        // The cached probe still lists the source: it stays hidden.
        await vm.refreshElsewhere(using: appState)
        #expect(vm.elsewhere.isEmpty)
    }

    @Test("Once playback ends here, a film taken back by the other device shows its pill at once")
    func takenBackShowsAtOnce() async throws {
        // Phone → TV → phone within a minute: the TV, back on Accueil, kept
        // hiding the pill for the rest of its 60 s memory (YOU-2, 2026-10-25).
        let (vm, appState, _) = setup(allowed: true)
        await vm.refreshElsewhere(using: appState)
        let entry = try #require(vm.elsewhere["movie-1"])
        vm.handOff(entry, using: appState, message: "x")
        await vm.refreshElsewhere(using: appState)
        #expect(vm.elsewhere.isEmpty)

        vm.forgetHandOffs()
        await vm.refreshElsewhere(using: appState)
        #expect(vm.elsewhere["movie-1"] != nil)
    }

    @Test("A film playing elsewhere but not yet in « Reprendre » reloads that row, and only then")
    func missingFromResumeReloadsTheRow() async {
        // Jellyfin lists a film in Resume only past 5 % of it: one started on
        // the TV moments ago was playing with no card to carry its pill
        // (integration report 2026-10-25, OBS-1).
        let (vm, appState, api) = setup(allowed: true)
        api.stubbedResumeItems = [BaseItemDto(id: "movie-1")]
        await vm.refreshElsewhere(using: appState)
        #expect(api.getResumeItemsCallCount == 1)
        #expect(vm.resumeItems.map(\.id) == ["movie-1"])

        // Already in the row: the probe asks nothing more.
        await vm.refreshElsewhere(using: appState)
        #expect(api.getResumeItemsCallCount == 1)
    }

    @Test("A source that cannot be driven is never sent anything")
    func cannotStop() async throws {
        let (vm, appState, api) = setup(allowed: true, canStop: false)
        await vm.refreshElsewhere(using: appState)
        let entry = try #require(vm.elsewhere["movie-1"])
        // `handOff` returns before creating any task for such a source.
        vm.handOff(entry, using: appState, message: "x")
        #expect(api.handoffCalls.isEmpty)
        #expect(vm.elsewhere.isEmpty)
    }
}

/// Launch ordering (local server address): Home's load waits for the route
/// being decided before its first request, and the route owner's launch
/// refresh does not reload a Home whose load already went out on that dial.
@MainActor
@Suite("Home — route décidée avant le premier chargement")
struct HomeRouteWaitTests {
    @MainActor private final class Flag { var raised = false }

    @Test("load() parks before its first request until the route is applied")
    func loadWaitsForTheRoute() async {
        let api = MockAPIClient()
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = "user1"
        let vm = HomeViewModel(defaults: .isolatedForTesting())
        let route = TestLatch()
        let entered = Flag()
        vm.awaitRoute = {
            entered.raised = true
            await route.wait()
        }
        let lan = URL(string: "https://192.168.1.10:8920")!

        let loading = Task { await vm.load(using: appState) }
        #expect(await eventually { entered.raised })
        #expect(api.getResumeItemsCallCount == 0, "no request before the route")
        #expect(vm.loadsAwaitingRoute == 1)
        // The launch refresh lands while the load is parked: it will go out
        // on the new route anyway — no second load.
        #expect(!vm.needsRouteReload(currentDial: lan))

        api.setDialURL(lan)
        route.open()
        await loading.value

        #expect(api.getResumeItemsCallCount == 1)
        #expect(vm.loadsAwaitingRoute == 0)
        #expect(!vm.needsRouteReload(currentDial: lan), "at home: loaded once, on the LAN")
        #expect(vm.needsRouteReload(currentDial: nil), "a load that went out on another dial is reloaded")
    }
}

/// The content that replaces Home's / the library's skeleton rises in once,
/// right after the swap — a lazy row re-created later by scrolling must not.
@Suite("ContentReveal")
struct ContentRevealTests {
    @Test("reveals only within the window after the skeleton left")
    func contentRevealOnlyWithinWindow() {
        let t = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(!ContentReveal.shouldAnimate(now: t, revealStartedAt: nil))
        #expect(ContentReveal.shouldAnimate(now: t.addingTimeInterval(0.2), revealStartedAt: t))
        #expect(!ContentReveal.shouldAnimate(now: t.addingTimeInterval(1.5), revealStartedAt: t))
    }

    /// The block's FIRST frame must already be hidden, from body: hiding it in
    /// `onAppear` and un-hiding it in the same tick is a no-op SwiftUI never
    /// animates (final review 2026-11-14).
    @Test("a block starts hidden only until it has played, inside the window, motion on")
    func revealStartsHiddenOnlyBeforeItHasPlayed() {
        let t = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(ContentReveal.startsHidden(revealed: false, motionEnabled: true, now: t.addingTimeInterval(0.1), revealStartedAt: t))
        #expect(!ContentReveal.startsHidden(revealed: true, motionEnabled: true, now: t.addingTimeInterval(0.1), revealStartedAt: t))
        #expect(!ContentReveal.startsHidden(revealed: false, motionEnabled: false, now: t.addingTimeInterval(0.1), revealStartedAt: t))
        #expect(!ContentReveal.startsHidden(revealed: false, motionEnabled: true, now: t.addingTimeInterval(5), revealStartedAt: t))
    }

    @Test("the clock stamps only the skeleton's visible → hidden edge")
    @MainActor
    func clockStampsOnlyTheLeavingEdge() {
        let t = Date(timeIntervalSinceReferenceDate: 1_000)
        let clock = ContentRevealClock()
        clock.noteSkeleton(visible: false, motionEnabled: true, now: t)
        #expect(clock.startedAt == nil)              // never shown: nothing to reveal
        clock.noteSkeleton(visible: true, motionEnabled: true, now: t)
        clock.noteSkeleton(visible: false, motionEnabled: true, now: t.addingTimeInterval(2))
        #expect(clock.startedAt == t.addingTimeInterval(2))
        clock.noteSkeleton(visible: false, motionEnabled: true, now: t.addingTimeInterval(9))
        #expect(clock.startedAt == t.addingTimeInterval(2))  // body re-evaluated: no re-stamp
        clock.noteSkeleton(visible: true, motionEnabled: false, now: t.addingTimeInterval(10))
        clock.noteSkeleton(visible: false, motionEnabled: false, now: t.addingTimeInterval(11))
        #expect(clock.startedAt == nil)              // motion off: no reveal
    }
}

// MARK: - tvOS focus when a rail card goes

/// Un épisode terminé quitte sa rangée pendant qu'il a le focus : tvOS ne lui
/// donne pas de successeur (OK mort, ou focus sur le bandeau — 22/12).
@Suite("Home card focus")
struct HomeCardFocusPolicyTests {
    private typealias Card = HomeCardRails.Card

    /// "e8@silo" is an episode of silo, "dune" a film.
    private func rail(_ cards: String) -> [Card] {
        cards.split(separator: " ").map { card in
            let parts = card.split(separator: "@").map(String.init)
            return Card(id: parts[0], seriesId: parts.count > 1 ? parts[1] : nil)
        }
    }

    private func rails(resume: String = "", nextUp: String = "") -> HomeCardRails {
        HomeCardRails(resume: rail(resume), nextUp: rail(nextUp))
    }

    private func destination(
        _ rail: HomeCardFocus.Rail, _ id: String, from old: HomeCardRails, to new: HomeCardRails
    ) -> HomeCardFocusPolicy.Destination? {
        HomeCardFocusPolicy.destination(leaving: HomeCardFocus(rail: rail, itemId: id), from: old, to: new)
    }

    private func card(_ rail: HomeCardFocus.Rail, _ id: String) -> HomeCardFocusPolicy.Destination {
        .card(HomeCardFocus(rail: rail, itemId: id))
    }

    @Test("La carte est toujours là : le focus n'est pas touché, même si la rangée a changé")
    func cardStillThere() {
        let old = rails(resume: "dune", nextUp: "e1@arrow e8@silo")
        #expect(destination(.nextUp, "e8", from: old, to: rails(nextUp: "e8@silo e2@arrow")) == nil)
        // Its twin of the other rail leaving is not its business.
        let both = rails(resume: "e8@silo", nextUp: "e8@silo")
        #expect(destination(.nextUp, "e8", from: both, to: rails(nextUp: "e8@silo")) == nil)
        // A card that was not in the rail either.
        #expect(destination(.nextUp, "gone", from: old, to: rails()) == nil)
    }

    @Test("À suivre : l'épisode suivant de la série, où que le serveur l'ait rangé")
    func nextEpisodeOfTheSeries() {
        let old = rails(nextUp: "e1@arrow e3@fargo e8@silo")
        #expect(destination(.nextUp, "e8", from: old, to: rails(nextUp: "e1@arrow e3@fargo e9@silo")) == card(.nextUp, "e9"))
        #expect(destination(.nextUp, "e8", from: old, to: rails(nextUp: "e9@silo e1@arrow e3@fargo")) == card(.nextUp, "e9"))
    }

    @Test("Reprendre après un enchaînement : l'épisode laissé en cours")
    func chainedEpisodeInResume() {
        let old = rails(resume: "dune e1@silo heat")
        #expect(destination(.resume, "e1", from: old, to: rails(resume: "e2@silo dune heat")) == card(.resume, "e2"))
    }

    @Test("Sans épisode suivant : la carte d'après, sinon celle d'avant")
    func neighbour() {
        let old = rails(resume: "dune heat alien", nextUp: "e1@arrow e8@silo")
        #expect(destination(.resume, "heat", from: old, to: rails(resume: "dune alien")) == card(.resume, "alien"))
        #expect(destination(.resume, "alien", from: old, to: rails(resume: "dune heat")) == card(.resume, "heat"))
        #expect(destination(.nextUp, "e8", from: old, to: rails(nextUp: "e1@arrow")) == card(.nextUp, "e1"))
        // Two films are not « the same series » for having none.
        #expect(destination(.resume, "dune", from: old, to: rails(resume: "new heat alien")) == card(.resume, "heat"))
        // Nothing left of the old rail: its new first card.
        #expect(destination(.resume, "dune", from: old, to: rails(resume: "new other")) == card(.resume, "new"))
    }

    @Test("Rangée vidée : l'autre rangée, sinon le bouton du bandeau")
    func emptiedRail() {
        let old = rails(resume: "dune", nextUp: "e8@silo")
        #expect(destination(.resume, "dune", from: old, to: rails(nextUp: "e8@silo")) == card(.nextUp, "e8"))
        #expect(destination(.nextUp, "e8", from: old, to: rails(resume: "dune")) == card(.resume, "dune"))
        #expect(destination(.resume, "dune", from: old, to: rails()) == .hero)
    }

    @Test("Un même épisode a une identité par rangée ; sans id, aucune carte")
    func railIdentities() {
        var item = BaseItemDto()
        item.id = "e8"
        item.seriesID = "silo"
        #expect(item.resumeCard != item.nextUpCard)
        #expect(BaseItemDto().resumeCard == nil)
        #expect(HomeCardRails(resume: [item, BaseItemDto()], nextUp: []) == rails(resume: "e8@silo"))
    }
}
