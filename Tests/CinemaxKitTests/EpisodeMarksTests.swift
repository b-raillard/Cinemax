import Foundation
import Testing
import JellyfinAPI
@testable import Cinemax
@testable import CinemaxKit

/// Two seasons of three and a third of two, plus one special.
private func refs(specials: Bool = false) -> [EpisodeReference] {
    let counts: [(season: Int, episodes: Int)] = [(1, 3), (2, 3), (3, 2)]
    let regular = counts.flatMap { entry -> [EpisodeReference] in
        let season: Int = entry.season
        return (1...entry.episodes).map { number in
            let id = "s\(season)e\(number)"
            return EpisodeReference(id: id, name: "", season: season)
        }
    }
    return (specials ? [EpisodeReference(id: "sp1", name: "", season: 0)] : []) + regular
}

private let seasons: [(id: String, number: Int?)] = [("S0", 0), ("S1", 1), ("S2", 2), ("S3", 3)]

@Suite("« J'ai tout vu jusqu'ici »: the plan")
struct WatchedUpToPlanTests {
    private func plan(
        _ id: String, in all: [EpisodeReference] = refs(), watched: Set<String> = [],
        seasons list: [(id: String, number: Int?)] = seasons
    ) -> WatchedUpToPlan? {
        WatchedUpToPlan(upTo: id, in: all, seasons: list, watched: watched)
    }

    @Test("Previous seasons first, then the season's episodes, the chosen one last")
    func order() throws {
        let plan = try #require(plan("s3e2"))
        #expect(plan.steps == [
            .season(id: "S1", episodeIds: ["s1e1", "s1e2", "s1e3"]),
            .season(id: "S2", episodeIds: ["s2e1", "s2e2", "s2e3"]),
            .episode(id: "s3e1"), .episode(id: "s3e2")
        ])
        #expect(plan.changedCount == 8)
        #expect(plan.needsConfirmation)
    }

    @Test("What follows the chosen episode, and the specials, are left alone")
    func leavesTheRest() throws {
        let marked = try #require(plan("s2e2", in: refs(specials: true))).steps.flatMap(\.episodeIds)
        #expect(marked == ["s1e1", "s1e2", "s1e3", "s2e1", "s2e2"])
    }

    @Test("A special, an unknown episode, an episode without a season: no plan")
    func refused() {
        #expect(plan("sp1", in: refs(specials: true)) == nil)
        #expect(plan("nope") == nil)
        #expect(plan("x", in: refs() + [EpisodeReference(id: "x", name: "", season: nil)]) == nil)
    }

    @Test("Episodes already watched keep their date: only the others are sent")
    func watchedOnesAreSkipped() throws {
        let plan = try #require(plan("s2e2", watched: ["s1e1", "s2e1"]))
        #expect(plan.steps == [.episode(id: "s1e2"), .episode(id: "s1e3"), .episode(id: "s2e2")])
        #expect(plan.changedCount == 3)
    }

    @Test("The chosen episode is stamped even when watched: « À suivre » follows it")
    func chosenIsAlwaysStamped() throws {
        let before: Set<String> = ["s1e1", "s1e2", "s1e3", "s2e1"]
        let seen = try #require(plan("s2e1", watched: before))
        #expect(seen.steps == [.episode(id: "s2e1")])
        #expect(seen.changedCount == 0)
        #expect(!seen.needsConfirmation)
        #expect(try #require(plan("s2e2", watched: before)).changedCount == 1)
    }

    @Test("Two season entries with one number: episode by episode")
    func ambiguousSeason() throws {
        let twice = seasons + [("S1-bis", 1)]
        let steps = try #require(plan("s2e1", seasons: twice)).steps
        #expect(steps == ["s1e1", "s1e2", "s1e3", "s2e1"].map { .episode(id: $0) })
    }

    @Test("Dates strictly increase, a second apart, the last one is now")
    func dates() throws {
        let plan = try #require(plan("s3e2"))
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(plan.steps.indices.map { plan.date(ofStep: $0, now: now).timeIntervalSince1970 } == [997, 998, 999, 1_000])
    }

    @Test("A season is marked at once only when the server's list is exactly the one meant")
    func seasonCascade() {
        let meant = ["a", "b"]
        func list(_ ids: String...) -> [EpisodeReference] { ids.map { EpisodeReference(id: $0, name: "") } }
        #expect(WatchedUpToPlan.marksSeasonAtOnce(meant: meant, serverList: list("b", "a")))
        #expect(!WatchedUpToPlan.marksSeasonAtOnce(meant: meant, serverList: list("a", "b", "special")))
        #expect(!WatchedUpToPlan.marksSeasonAtOnce(meant: meant, serverList: list("a")))
        #expect(!WatchedUpToPlan.marksSeasonAtOnce(meant: meant, serverList: nil))
    }

    @Test("The season's button says what its episodes allow")
    func seasonChoices() {
        #expect(SeasonMarkChoices.make([]) == .watched)
        #expect(SeasonMarkChoices.make([(false, 0), (false, 0)]) == .watched)
        #expect(SeasonMarkChoices.make([(true, 0), (true, 0)]) == .unwatched)
        #expect(SeasonMarkChoices.make([(true, 0), (false, 0)]) == .both)
        #expect(SeasonMarkChoices.make([(false, 500)]) == .both)
    }
}

@MainActor
@Suite("Fiche: marking several episodes")
struct EpisodeMarksViewModelTests {
    private func episode(_ id: String, season: String? = nil, played: Bool = false, ticks: Int = 0) -> BaseItemDto {
        var dto = BaseItemDto()
        dto.id = id
        dto.seasonID = season
        dto.type = .episode
        var data = UserItemDataDto(itemID: id, key: id)
        data.isPlayed = played
        data.playbackPositionTicks = ticks
        dto.userData = data
        return dto
    }

    /// The series' fiche on its third season; the server's list of a season
    /// holds one more episode for the ids in `crowded`.
    private func fiche(crowded: Set<String> = []) async -> (MediaDetailViewModel, MockAPIClient, AppState) {
        let api = MockAPIClient()
        api.getItemHandler = { id in
            var series = BaseItemDto()
            series.id = id
            series.type = .series
            return series
        }
        api.getSeriesEpisodeRefsHandler = { _ in refs() }
        api.getEpisodeRefsHandler = { season in
            refs().filter { "S\($0.season ?? 0)" == season } + (crowded.contains(season) ? [EpisodeReference(id: "sp1", name: "")] : [])
        }
        let appState = AppState.forTesting(api: api)
        let vm = MediaDetailViewModel(itemId: "series-1", itemType: .series)
        await vm.load(using: appState, loc: LocalizationManager())
        vm.seasons = seasons.map { season in
            var dto = BaseItemDto()
            dto.id = season.id
            dto.indexNumber = season.number
            return dto
        }
        vm.episodes = [episode("s3e1", season: "S3"), episode("s3e2", season: "S3")]
        return (vm, api, appState)
    }

    @Test("Marks go out in order, dated, the chosen episode last")
    func marksInOrder() async throws {
        let (vm, api, appState) = await fiche()
        let plan = try #require(try await vm.watchedUpToPlan(for: "s3e2", using: appState))
        await vm.markWatched(plan, using: appState, toast: ToastCenter(), loc: LocalizationManager(), now: Date(timeIntervalSince1970: 100))
        #expect(api.markPlayedCalls == ["S1", "S2", "s3e1", "s3e2"])
        #expect(api.markPlayedDates.map { $0?.timeIntervalSince1970 } == [97, 98, 99, 100])
    }

    @Test("A season whose server list holds something else is marked episode by episode")
    func crowdedSeason() async throws {
        let (vm, api, appState) = await fiche(crowded: ["S1"])
        let plan = try #require(try await vm.watchedUpToPlan(for: "s2e1", using: appState))
        await vm.markWatched(plan, using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == ["s1e1", "s1e2", "s1e3", "s2e1"])
    }

    @Test("A failure stops the marks and claims nothing it did not do")
    func partialFailure() async throws {
        let (vm, api, appState) = await fiche()
        let plan = try #require(try await vm.watchedUpToPlan(for: "s3e2", using: appState))
        api.markPlayedFailingId = "s3e2"
        let nextUpReads = api.getNextUpCallCount
        await vm.markWatched(plan, using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == ["S1", "S2", "s3e1"])
        #expect(vm.episodes.map { $0.userData?.isPlayed } == [true, false])
        #expect(api.getNextUpCallCount == nextUpReads + 1, "the page re-reads the server")
    }

    @Test("One episode marked: « Lecture » moves to the episode after it")
    func oneMarkMovesNextUp() async throws {
        let (vm, api, appState) = await fiche()
        api.stubbedNextUp = episode("s3e2")
        try await vm.setEpisodeWatched(vm.episodes[0], played: true, using: appState)
        #expect(vm.nextUpEpisode?.id == "s3e2")
        api.stubbedNextUp = nil
        try await vm.setEpisodeWatched(vm.episodes[1], played: true, using: appState)
        #expect(vm.nextUpEpisode == nil, "« nothing next up » is an answer")
        api.nextUpShouldThrow = true
        vm.nextUpEpisode = episode("s3e1")
        try await vm.setEpisodeWatched(vm.episodes[1], played: false, using: appState)
        #expect(vm.nextUpEpisode?.id == "s3e1", "a failed read changes nothing")
    }

    /// The server keeps the date an episode already carries unless it is sent
    /// one, and « next up » follows the most recent date (recipe 2026-12-31, A2).
    @Test("An episode started earlier is marked with today's date, a new one with the server's")
    func oneMarkIsDated() async throws {
        let (vm, api, appState) = await fiche()
        vm.episodes[0].userData?.lastPlayedDate = nil
        try await vm.setEpisodeWatched(vm.episodes[0], played: true, using: appState)
        #expect(api.markPlayedDates == [nil])

        vm.episodes[0].userData?.lastPlayedDate = Date(timeIntervalSince1970: 100)
        try await vm.setEpisodeWatched(vm.episodes[0], played: true, using: appState)
        let sent = try #require(api.markPlayedDates.compactMap { $0 }.last)
        #expect(abs(sent.timeIntervalSinceNow) < 60)
    }

    /// A dated mark on the SEASON would replace the day every other episode was
    /// really watched: only its last episode is dated, and only when the server
    /// would otherwise have kept an older date.
    @Test("A season whose last episode was started earlier: that one is dated too")
    func seasonEndIsDated() async throws {
        let (vm, api, appState) = await fiche()
        vm.episodes[1].userData?.lastPlayedDate = Date(timeIntervalSince1970: 100)
        await vm.markSeason(seasonId: "S3", played: true, using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == ["S3", "s3e2"])
        #expect(api.markPlayedDates.first == .some(nil))
        let sent = try #require(api.markPlayedDates.compactMap { $0 }.last)
        #expect(sent > .now.addingTimeInterval(-60))
    }

    /// The season is named before its episodes arrive, and a failed request
    /// leaves the old ones: marking it wrote on the season still on screen.
    @Test("A season marked while another one's episodes are on screen leaves those alone")
    func staleEpisodesAreNotTheSeasons() async {
        let (vm, api, appState) = await fiche()
        vm.episodes[1].userData?.lastPlayedDate = Date(timeIntervalSince1970: 100)
        vm.episodes[1].userData?.playbackPositionTicks = 500
        api.getEpisodesHandler = { _ in throw URLError(.timedOut) }
        await vm.selectSeason("S2", seriesId: "series-1", using: appState)
        #expect(vm.selectedSeasonId == "S2" && vm.episodes.map(\.id) == ["s3e1", "s3e2"])

        await vm.markSeason(seasonId: "S2", played: true, using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == ["S2"])
        #expect(vm.episodes.allSatisfy { $0.userData?.isPlayed == false })
        #expect(vm.episodes[1].userData?.playbackPositionTicks == 500)
    }

    /// The mark pressed before the season's list has arrived: its last episode
    /// kept its old date, and « next up » came back into the season.
    @Test("A season marked before its episodes are on screen: its last one is dated all the same")
    func seasonEndIsDatedBeforeItsEpisodesShow() async throws {
        let (vm, api, appState) = await fiche()
        var last = episode("s2e2", season: "S2", ticks: 500)
        last.userData?.lastPlayedDate = Date(timeIntervalSince1970: 100)
        let season = [episode("s2e1", season: "S2"), last, episode("sp1", season: "S0")]
        api.getEpisodesHandler = { _ in season }

        await vm.markSeason(seasonId: "S2", played: true, using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == ["S2", "s2e2"])
        #expect(api.markPlayedDates.first == .some(nil))
        let sent = try #require(api.markPlayedDates.compactMap { $0 }.last)
        #expect(abs(sent.timeIntervalSinceNow) < 60)
    }

    @Test("A special listed after a season's last episode is not that season's end")
    func aSpecialDoesNotEndTheSeason() async {
        let (vm, api, appState) = await fiche()
        vm.episodes.append(episode("sp1", season: "S0"))
        for index in vm.episodes.indices { vm.episodes[index].userData?.lastPlayedDate = Date(timeIntervalSince1970: 100) }
        await vm.markSeason(seasonId: "S3", played: true, using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == ["S3", "s3e2"])
    }

    @Test("A refused mark puts the episode back, its position included, and is reported")
    func refusedMark() async {
        let (vm, api, appState) = await fiche()
        vm.episodes = [episode("s3e1", ticks: 500)]
        api.markPlayedFailingId = "s3e1"
        await #expect(throws: (any Error).self) {
            try await vm.setEpisodeWatched(vm.episodes[0], played: true, using: appState)
        }
        #expect(vm.episodes[0].userData?.isPlayed == false)
        #expect(vm.episodes[0].userData?.playbackPositionTicks == 500)
    }

    @Test("The season both ways", arguments: [true, false])
    func season(played: Bool) async {
        let (vm, api, appState) = await fiche()
        await vm.markSeason(seasonId: "S3", played: played, using: appState, toast: ToastCenter(), loc: LocalizationManager())
        #expect(api.markPlayedCalls == (played ? ["S3"] : []))
        #expect(api.markUnplayedCalls == (played ? [] : ["S3"]))
        #expect(vm.episodes.allSatisfy { $0.userData?.isPlayed == played })
    }
}

@MainActor
@Suite("Hidden spoilers")
struct EpisodeSpoilersTests {
    private func item(_ type: BaseItemKind = .episode, played: Bool? = false, ticks: Int = 0) -> BaseItemDto {
        var dto = BaseItemDto()
        dto.id = "e1"
        dto.type = type
        dto.imageTags = ["Primary": "photo"]
        dto.parentBackdropItemID = "series"
        dto.parentBackdropImageTags = ["back"]
        if let played {
            var data = UserItemDataDto(itemID: "e1", key: "e1")
            data.isPlayed = played
            data.playbackPositionTicks = ticks
            dto.userData = data
        }
        return dto
    }

    private let builder = ImageURLBuilder(serverURL: URL(string: "https://host/jellyfin")!)

    @Test("Off, nothing is hidden; on, an episode not watched, started or not")
    func policy() {
        #expect(EpisodeSpoilers.make(for: item(), enabled: false) == .none)
        #expect(EpisodeSpoilers.make(for: item(), enabled: true) == EpisodeSpoilers(hidesPhoto: true, hidesSynopsis: true))
        #expect(EpisodeSpoilers.make(for: item(ticks: 9), enabled: true).hidesSynopsis)
        #expect(EpisodeSpoilers.make(for: item(played: nil), enabled: true).hidesPhoto)
        #expect(EpisodeSpoilers.make(for: item(played: true, ticks: 9), enabled: true) == .none)
        #expect(EpisodeSpoilers.make(for: item(.series), enabled: true) == .none)
        #expect(EpisodeSpoilers.make(for: item(.movie), enabled: true) == .none)
    }

    @Test("Revealing one synopsis leaves its photo hidden")
    func reveal() {
        #expect(EpisodeSpoilers.make(for: item(), enabled: true, isRevealed: true)
            == EpisodeSpoilers(hidesPhoto: true, hidesSynopsis: false))
    }

    @Test("The picture: the photo, the series' backdrop, or none — never the photo when hidden")
    func picture() throws {
        let hidden = EpisodeSpoilers.make(for: item(), enabled: true)
        let shown = try #require(builder.episodeStillURL(item(), spoilers: .none, maxWidth: 600)).absoluteString
        #expect(shown.contains("/Items/e1/Images/Primary"))
        let back = try #require(builder.episodeStillURL(item(), spoilers: hidden, maxWidth: 600)).absoluteString
        #expect(back.contains("/Items/series/Images/Backdrop"))
        var bare = item()
        bare.parentBackdropItemID = nil
        bare.parentBackdropImageTags = nil
        #expect(builder.episodeStillURL(bare, spoilers: hidden, maxWidth: 600) == nil)
    }

    @Test("The player's « Épisodes » cards follow the same rule")
    func playerPanel() throws {
        let row = try #require(EpisodePanelRow(episode: item(), currentId: "", playhead: nil))
        #expect(row.imageURL(builder, hidesSpoilers: false)?.path.contains("Primary") == true)
        #expect(row.imageURL(builder, hidesSpoilers: true)?.path.contains("series/Images/Backdrop") == true)
        let seen = try #require(EpisodePanelRow(episode: item(played: true), currentId: "", playhead: nil))
        #expect(seen.imageURL(builder, hidesSpoilers: true)?.path.contains("Primary") == true)
    }
}
