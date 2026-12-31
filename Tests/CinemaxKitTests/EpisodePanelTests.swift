import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

@Suite("Episode panel")
@MainActor
struct EpisodePanelTests {
    private nonisolated func episode(_ id: String, _ name: String? = "Titre", number: Int? = 1, minutes: Int = 10,
                         resumeAt: Int = 0, played: Bool = false, location: LocationType? = .fileSystem) -> BaseItemDto {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = name
        dto.type = .episode
        dto.indexNumber = number
        dto.locationType = location
        dto.runTimeTicks = minutes * 600_000_000
        var data = UserItemDataDto(key: id)
        data.playbackPositionTicks = resumeAt * 600_000_000
        data.isPlayed = played
        dto.userData = data
        return dto
    }

    private nonisolated func season(_ id: String, _ number: Int) -> BaseItemDto {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = "Saison \(number)"
        dto.indexNumber = number
        return dto
    }

    private func target(_ id: String = "e1", season: String? = "s1", number: Int? = 1) throws -> EpisodePanelTarget {
        var dto = episode(id)
        dto.seriesID = "series"
        dto.seasonID = season
        dto.parentIndexNumber = number
        return try #require(EpisodePanelTarget(item: dto, isLive: false))
    }

    // MARK: Who gets the button

    @Test func onlyAnEpisodeOfASeriesOffersThePanel() throws {
        var dto = episode("e1")
        #expect(EpisodePanelTarget(item: dto, isLive: false) == nil) // no series
        dto.seriesID = "series"
        #expect(EpisodePanelTarget(item: dto, isLive: false)?.seriesId == "series")
        #expect(EpisodePanelTarget(item: dto, isLive: true) == nil)
        dto.type = .movie
        #expect(EpisodePanelTarget(item: dto, isLive: false) == nil)
        #expect(EpisodePanelTarget(item: nil, isLive: false) == nil)
    }

    // MARK: Cards

    @Test func currentCardReadsThePlayheadNotTheServer() throws {
        let row = try #require(EpisodePanelRow(episode: episode("e1", resumeAt: 2), currentId: "e1", playhead: 0.5))
        #expect(row.isCurrent)
        #expect(row.detail == .current)
        #expect(row.progress == 0.5)
    }

    @Test func otherCardsSayWhatIsLeftElseTheDuration() throws {
        let started = try #require(EpisodePanelRow(episode: episode("e2", minutes: 20, resumeAt: 5), currentId: "e1", playhead: 0.5))
        #expect(started.detail == .remaining(minutes: 15))
        #expect(started.progress == 0.25)
        let fresh = try #require(EpisodePanelRow(episode: episode("e3", played: true), currentId: "e1", playhead: nil))
        #expect(fresh.detail == .runtime(minutes: 10))
        #expect(fresh.progress == nil)
        #expect(fresh.isWatched)
        let unknown = try #require(EpisodePanelRow(episode: episode("e4", minutes: 0), currentId: "e1", playhead: nil))
        #expect(unknown.detail == nil)
    }

    @Test func aMissingEpisodeHasNoCard() {
        #expect(EpisodePanelRow(episode: episode("e1", location: .virtual), currentId: "", playhead: nil) == nil)
    }

    @Test func captions() throws {
        func caption(_ dto: BaseItemDto) -> String? {
            EpisodePanelRow(episode: dto, currentId: "", playhead: nil)?.caption(unnamedFormat: "Épisode %d")
        }
        #expect(caption(episode("a", "Sintel", number: 3)) == "3. Sintel")
        #expect(caption(episode("a", "Making-of", number: nil)) == "Making-of")
        #expect(caption(episode("a", " ", number: 3)) == "Épisode 3")
        var double = episode("a", "Sintel", number: 3)
        double.indexNumberEnd = 4
        #expect(caption(double) == "3-4. Sintel")
    }

    // MARK: Picking

    private let series = [
        EpisodeReference(id: "sp", name: "Bonus", season: 0),
        EpisodeReference(id: "sp2", name: "Bonus 2", season: 0),
        EpisodeReference(id: "e1", name: "Un", season: 1),
        EpisodeReference(id: "e2", name: "Deux", season: 1),
        EpisodeReference(id: "f1", name: "Trois", season: 2)
    ]

    private func row(_ id: String, current: String = "e1") throws -> EpisodePanelRow {
        try #require(EpisodePanelRow(episode: episode(id), currentId: current, playhead: nil))
    }

    @Test func theEpisodeOnScreenOnlyCloses() throws {
        guard case .closeOnly = EpisodePanelPick.decide(try row("e1"), current: nil, series: series, season: []) else {
            Issue.record("expected closeOnly"); return
        }
    }

    @Test func thePlayersNavigatorStaysWhileItKnowsTheEpisode() throws {
        let own: EpisodeNavigator = { $0 == "e2" ? (EpisodeRef(id: "playlist", title: ""), nil) : nil }
        guard case .play(let ref, let navigator, _) = EpisodePanelPick.decide(
            try row("e2"), current: own, series: series, season: []) else { Issue.record("expected play"); return }
        #expect(ref.id == "e2")
        #expect(navigator("e2")?.0?.id == "playlist")
    }

    @Test func anotherSeasonGetsTheSeriesChainAroundIt() throws {
        let own: EpisodeNavigator = { _ in nil }
        guard case .play(_, let navigator, _) = EpisodePanelPick.decide(
            try row("f1"), current: own, series: series, season: []) else { Issue.record("expected play"); return }
        #expect(navigator("f1")?.0?.id == "e2")
        #expect(navigator("f1")?.1 == nil)
        #expect(navigator("e1")?.0 == nil) // the specials are another chain
    }

    @Test func aSpecialGetsTheSpecials() throws {
        guard case .play(_, let navigator, _) = EpisodePanelPick.decide(
            try row("sp"), current: { _ in nil }, series: series, season: []) else { Issue.record("expected play"); return }
        #expect(navigator("sp")?.1?.id == "sp2")
        #expect(navigator("e1") == nil)
    }

    @Test func withoutTheSeriesTheSeasonOnScreenIsTheChain() throws {
        let season = [EpisodeReference(id: "f1", name: "a"), EpisodeReference(id: "f2", name: "b")]
        guard case .play(_, let navigator, _) = EpisodePanelPick.decide(
            try row("f1"), current: { _ in nil }, series: [], season: season) else { Issue.record("expected play"); return }
        #expect(navigator("f1")?.1?.id == "f2")
        guard case .play(_, let alone, _) = EpisodePanelPick.decide(
            try row("f1"), current: nil, series: [], season: []) else { Issue.record("expected play"); return }
        #expect(alone("f1") != nil) // still navigable, with nothing around
    }

    /// What the card says is what a pick does: « 15 min restantes » opens at 5:00.
    @Test func aPickResumesWhereItsCardSays() throws {
        func start(_ dto: BaseItemDto) throws -> Double? {
            let row = try #require(EpisodePanelRow(episode: dto, currentId: "e1", playhead: nil))
            guard case .play(_, _, let startSeconds) = EpisodePanelPick.decide(
                row, current: nil, series: series, season: []) else { Issue.record("expected play"); return nil }
            return startSeconds
        }
        #expect(try start(episode("e2", minutes: 20, resumeAt: 5)) == 300)
        #expect(try start(episode("e2")) == nil)
        #expect(try start(episode("e2", played: true)) == nil)
        // `CardPlayTargetResolver.isResumable`: a rewatch stopped part-way.
        #expect(try start(episode("e2", minutes: 20, resumeAt: 5, played: true)) == 300)
    }

    // MARK: Loading

    private func api() -> MockAPIClient {
        let api = MockAPIClient()
        api.getSeasonsHandler = { _ in [self.season("s1", 1), self.season("s2", 2)] }
        api.getEpisodesHandler = { season in
            season == "s1" ? [self.episode("e1"), self.episode("e2", number: 2)]
                : [self.episode("f1"), self.episode("f2", number: 2, location: .virtual)]
        }
        api.getSeriesEpisodeRefsHandler = { _ in self.series }
        return api
    }

    @Test func opensOnTheSeasonOfTheEpisodeOnScreen() async throws {
        let loader = EpisodePanelLoader(api: api(), userId: "u")
        loader.open(try target())
        #expect(loader.phase == .loading)
        #expect(loader.selectedSeasonId == "s1")
        await loader.seasonTask?.value
        await loader.seriesTask?.value
        #expect(loader.phase == .list)
        #expect(loader.rows(playhead: nil).map(\.id) == ["e1", "e2"])
        #expect(loader.rows(playhead: nil).first?.isCurrent == true)
        #expect(loader.seasons.map(\.id) == ["s1", "s2"])
        #expect(loader.seriesRefs.count == series.count)
    }

    @Test func anEpisodeWithoutSeasonIdFindsItsSeasonByNumber() async throws {
        let loader = EpisodePanelLoader(api: api(), userId: "u")
        loader.open(try target("f1", season: nil, number: 2))
        await loader.seriesTask?.value
        #expect(loader.selectedSeasonId == "s2")
        await loader.seasonTask?.value
        #expect(loader.rows(playhead: nil).map(\.id) == ["f1"]) // f2 is missing
    }

    @Test func aFailedSeasonSaysSoAndRetries() async throws {
        let api = api()
        let good = api.getEpisodesHandler
        api.getEpisodesHandler = { _ in throw URLError(.timedOut) }
        let loader = EpisodePanelLoader(api: api, userId: "u")
        loader.open(try target())
        await loader.seasonTask?.value
        #expect(loader.phase == .failed)
        api.getEpisodesHandler = good
        loader.retry()
        #expect(loader.phase == .loading)
        await loader.seasonTask?.value
        #expect(loader.phase == .list)
    }

    /// The episode left has moved since: its old card would open it where it
    /// stood before.
    @Test func anotherEpisodeOnScreenForgetsTheHeldCards() async throws {
        let api = api()
        let loader = EpisodePanelLoader(api: api, userId: "u")
        loader.open(try target("e1"))
        await loader.seasonTask?.value
        await loader.seriesTask?.value
        // The same episode: what is held shows at once.
        loader.open(try target("e1"))
        #expect(loader.phase == .list)

        api.getEpisodesHandler = { _ in [self.episode("e1", minutes: 20, resumeAt: 5), self.episode("e2", number: 2)] }
        loader.open(try target("e2"))
        #expect(loader.phase == .loading)
        #expect(loader.rows(playhead: nil).isEmpty)
        #expect(loader.seasons.count == 2, "the seasons do not move")
        await loader.seasonTask?.value
        #expect(loader.rows(playhead: nil).first?.resumeSeconds == 300)
    }

    @Test func aSeasonWithNothingToPlayIsEmpty() async throws {
        let api = api()
        api.getEpisodesHandler = { _ in [self.episode("x", location: .virtual)] }
        let loader = EpisodePanelLoader(api: api, userId: "u")
        loader.open(try target())
        await loader.seasonTask?.value
        #expect(loader.phase == .empty)
    }

    @Test func aSeasonLeftBehindNeverLandsOnTheNext() async throws {
        let api = api()
        let latch = TestLatch()
        api.getEpisodesHandler = { season in
            if season == "s1" { await latch.wait(); throw URLError(.timedOut) }
            return [self.episode("f1")]
        }
        let loader = EpisodePanelLoader(api: api, userId: "u")
        loader.open(try target())
        let first = loader.seasonTask
        loader.select(seasonId: "s2")
        await loader.seasonTask?.value
        latch.open()
        await first?.value
        #expect(loader.phase == .list)
        #expect(loader.rows(playhead: nil).map(\.id) == ["f1"])
    }
}
