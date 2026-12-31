import Foundation
import Testing
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

// « Prochainement »: whose next episode is asked, what the rail draws, how
// often Seerr is asked, and what Réglages says of it.

private func series(
    _ id: String, tmdb: Int? = 1, status: String? = "Continuing", episodes: Int = 10, unwatched: Int = 10,
    favourite: Bool = false
) -> BaseItemDto {
    var item = BaseItemDto(id: id, name: "Série \(id)", type: .series)
    item.status = status
    item.providerIDs = tmdb.map { ["Tmdb": "\($0)"] }
    item.recursiveItemCount = episodes
    item.backdropImageTags = ["tag-\(id)"]
    var data = UserItemDataDto(key: id)
    data.unplayedItemCount = unwatched
    data.isFavorite = favourite
    data.isPlayed = false
    item.userData = data
    return item
}

private func day(_ raw: String) -> Date {
    // swiftlint:disable:next force_try
    try! Date.ISO8601FormatStyle(timeZone: .current).year().month().day().parse(raw)
}

private func serverEpisode(
    _ id: String, of series: String, season: Int = 1, number: Int, last: Int? = nil, on date: String?,
    location: LocationType = .virtual
) -> BaseItemDto {
    var item = BaseItemDto(id: id, type: .episode)
    item.seriesID = series
    item.seriesName = "Série \(series)"
    item.parentIndexNumber = season
    item.indexNumber = number
    item.indexNumberEnd = last
    item.premiereDate = date.map(day)
    item.locationType = location
    return item
}

private func announced(_ series: String, season: Int = 1, number: Int, on date: String) -> BaseItemDto {
    var item = BaseItemDto(id: series, name: "Série \(series)", type: .series)
    item.backdropImageTags = ["tag"]
    let next = SeerrNextEpisode(seasonNumber: season, episodeNumber: number, airDate: date)
    return UpcomingEpisodes.episode(next, of: item) ?? BaseItemDto()
}

// MARK: - Decoding

@Suite("Seerr next episode")
struct SeerrNextEpisodeDecodingTests {
    private func decode(_ json: String) throws -> SeerrTVDetails {
        try JSONDecoder().decode(SeerrTVDetails.self, from: Data(json.utf8))
    }

    @Test("the next episode is read, its extra fields ignored")
    func read() throws {
        let tv = try decode("""
        {"id":84773,"name":"Les Anneaux de pouvoir","status":"Returning Series","seasons":[],
         "nextEpisodeToAir":{"id":6000001,"name":"Épisode 3","airDate":"2027-01-03","episodeNumber":3,
                             "overview":"","productionCode":"","seasonNumber":3,"showId":84773,
                             "voteAverage":0,"stillPath":null}}
        """)
        #expect(tv.nextEpisodeToAir == SeerrNextEpisode(seasonNumber: 3, episodeNumber: 3, airDate: "2027-01-03"))
    }

    @Test("none announced, announced without a date, or unreadable: the series still decodes")
    func absent() throws {
        #expect(try decode(#"{"id":1,"name":"A","seasons":[]}"#).nextEpisodeToAir == nil)
        #expect(try decode(#"{"id":1,"name":"A","seasons":[],"nextEpisodeToAir":null}"#).nextEpisodeToAir == nil)
        let undated = try decode(
            #"{"id":1,"name":"A","seasons":[],"nextEpisodeToAir":{"seasonNumber":2,"episodeNumber":1,"airDate":null}}"#)
        #expect(undated.nextEpisodeToAir == SeerrNextEpisode(seasonNumber: 2, episodeNumber: 1, airDate: nil))
        #expect(try decode(#"{"id":1,"name":"A","seasons":[],"nextEpisodeToAir":"?"}"#).name == "A")
    }
}

// MARK: - Followed series

@Suite("Prochainement: followed series")
struct UpcomingFollowedTests {
    @Test("started, under way or favourite; not ended; with a TMDb id")
    func followed() {
        let library = [
            series("started", unwatched: 9), series("finished", unwatched: 0), series("favourite", favourite: true),
            series("underway"), series("untouched"), series("ended", status: "Ended", unwatched: 3),
            series("nameless", tmdb: nil, unwatched: 3), series("noStatus", status: nil, unwatched: 3)
        ]
        let kept = UpcomingEpisodes.followed(library, resumeSeriesIds: ["underway"]).compactMap(\.id)
        #expect(kept == ["started", "finished", "favourite", "underway", "noStatus"])
    }

    @Test("a series without counts is not taken for a started one")
    func noCounts() {
        var bare = series("bare")
        bare.recursiveItemCount = nil
        bare.userData?.unplayedItemCount = nil
        #expect(UpcomingEpisodes.followed([bare], resumeSeriesIds: []).isEmpty)
    }

    @Test("past the maximum, the most recently watched stay")
    func capped() {
        let library = ["a", "b", "c", "d"].map { series($0) }
        #expect(UpcomingEpisodes.capped(library, recentSeriesIds: ["d", "b", "d"], limit: 3).compactMap(\.id) == ["d", "b", "a"])
        #expect(UpcomingEpisodes.capped(library, recentSeriesIds: ["d"], limit: 4).compactMap(\.id) == ["a", "b", "c", "d"])
    }
}

// MARK: - The rail

@Suite("Prochainement: the rail")
struct UpcomingRailTests {
    private let now = day("2026-12-31").addingTimeInterval(20 * 3600)

    private func rail(server: [BaseItemDto] = [], announced: [BaseItemDto] = []) -> [BaseItemDto] {
        UpcomingEpisodes.rail(server: server, announced: announced, now: now)
    }

    @Test("a file dated ahead is not to come; a virtual episode is")
    func onlyVirtual() {
        let cards = rail(server: [
            serverEpisode("file", of: "a", number: 1, on: "2027-01-02", location: .fileSystem),
            serverEpisode("virtual", of: "b", number: 1, on: "2027-01-03")
        ])
        #expect(cards.compactMap(\.id) == ["virtual"])
    }

    @Test("one card per series, its earliest date, sorted by date")
    func onePerSeries() {
        let cards = rail(
            server: [
                serverEpisode("b5", of: "b", number: 5, on: "2027-01-09"),
                serverEpisode("b4", of: "b", number: 4, on: "2027-01-04"),
                serverEpisode("c1", of: "c", number: 1, on: "2027-01-05")
            ],
            announced: [
                announced("c", number: 1, on: "2027-01-05"), announced("b", number: 4, on: "2027-01-03"),
                announced("a", number: 7, on: "2027-01-10")
            ])
        // `b`: Seerr's date is earlier. `c`: same day, the server's own stays.
        #expect(cards.compactMap(\.id) == ["next-b", "c1", "next-a"])
    }

    @Test("today stays, yesterday goes, an undated episode never shows")
    func pastDates() {
        let cards = rail(
            server: [serverEpisode("undated", of: "u", number: 1, on: nil)],
            announced: [
                announced("today", number: 1, on: "2026-12-31"), announced("yesterday", number: 1, on: "2026-12-30")
            ])
        #expect(cards.compactMap(\.seriesID) == ["today"])
    }

    @Test("an episode the library already holds is not announced, a double file included")
    func heldAsAFile() {
        let files = [
            serverEpisode("f", of: "a", number: 2, on: "2027-01-02", location: .fileSystem),
            serverEpisode("double", of: "b", number: 1, last: 2, on: "2027-01-02", location: .fileSystem)
        ]
        #expect(rail(server: files, announced: [
            announced("a", number: 2, on: "2027-01-03"), announced("b", number: 2, on: "2027-01-03")
        ]).isEmpty)
        // Another episode, another season, another series: still to come.
        #expect(rail(server: files, announced: [announced("a", number: 3, on: "2027-01-03")]).count == 1)
        #expect(rail(server: files, announced: [announced("a", season: 2, number: 2, on: "2027-01-03")]).count == 1)
        #expect(rail(server: files, announced: [announced("c", number: 2, on: "2027-01-03")]).count == 1)
    }

    @Test("Seerr's day is printed as given, in any time zone", arguments: ["Pacific/Auckland", "America/Los_Angeles"])
    func calendarDay(zone: String) throws {
        let timeZone = try #require(TimeZone(identifier: zone))
        let next = SeerrNextEpisode(seasonNumber: 1, episodeNumber: 3, airDate: "2027-01-03")
        let date = try #require(UpcomingEpisodes.episode(next, of: series("a"), timeZone: timeZone)?.premiereDate)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        #expect(calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: 2027, month: 1, day: 3))
    }

    @Test("the card opens and illustrates the SERIES")
    func cardOfTheSeries() {
        let next = SeerrNextEpisode(seasonNumber: 1, episodeNumber: 3, airDate: "2027-01-03")
        let card = UpcomingEpisodes.episode(next, of: series("a"))
        #expect(card?.seriesID == "a")
        #expect(card?.backdropItemID == "a")
        #expect(card?.backdropImageTagValue == "tag-a")
        #expect(UpcomingEpisodes.episode(SeerrNextEpisode(seasonNumber: 1, episodeNumber: 3, airDate: ""), of: series("a")) == nil)
    }

    @Test("the label shortens, never losing the episode or the day")
    @MainActor
    func label() {
        let label = UpcomingEpisodeLabel(announced("a", number: 3, on: "2027-01-03"), loc: LocalizationManager())
        #expect(label.subtitles.count == 3)
        #expect(label.subtitles.allSatisfy { $0.hasPrefix("S01:E03 · ") && $0.contains("3") })
        #expect(label.subtitles[0].contains("2027"))
        #expect(!label.subtitles[1].contains("2027"))
        #expect(label.spoken.contains("Série a"))
        #expect(!label.spoken.contains("S01"))
    }
}

// MARK: - Asking Seerr

/// Answers `/tv/{id}` by id, and counts.
private final class TVTransport: SeerrTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Int] = []
    private var inFlight = 0
    private var peak = 0
    private var dates: [Int: String]
    private var status = 200
    private var isUnreachable = false

    init(_ dates: [Int: String]) { self.dates = dates }

    var tvCalls: [Int] { lock.withLock { asked } }
    var peakInFlight: Int { lock.withLock { peak } }
    func set(_ date: String?, for id: Int) { lock.withLock { dates[id] = date } }
    func fail(status: Int) { lock.withLock { self.status = status } }
    func goDown(_ down: Bool = true) { lock.withLock { isUnreachable = down } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let parts = url.path.split(separator: "/")
        if lock.withLock({ isUnreachable }) { throw URLError(.cannotConnectToHost) }
        var status = 200
        let body: String
        if parts.contains("tv"), let id = parts.last.flatMap({ Int($0) }) {
            let date = lock.withLock { () -> String? in
                asked.append(id)
                inFlight += 1
                peak = max(peak, inFlight)
                status = self.status
                return dates[id]
            }
            await Task.yield()
            lock.withLock { inFlight -= 1 }
            let next = date.map { #","nextEpisodeToAir":{"seasonNumber":1,"episodeNumber":3,"airDate":"\#($0)"}"# } ?? ""
            body = #"{"id":\#(id),"name":"TV","seasons":[]\#(next)}"#
        } else if parts.contains("public") {
            body = #"{"mediaServerType":2}"#
        } else {
            body = #"{"id":7,"permissions":32,"jellyfinUserId":"A","displayName":"Alice"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])
        return (Data(body.utf8), response ?? HTTPURLResponse())
    }
}

@MainActor
@Suite("Prochainement: asking Seerr")
struct UpcomingEpisodesModelTests {
    private func bench(
        _ library: [BaseItemDto], dates: [Int: String]
    ) async -> (model: UpcomingEpisodesModel, api: MockAPIClient, session: SeerrSession, seerr: TVTransport, app: AppState) {
        let api = MockAPIClient()
        api.stubbedSeriesProgress = library
        let transport = TVTransport(dates)
        let (app, session) = await seerrBench(api: api, transport: transport)
        let model = UpcomingEpisodesModel()
        model.seerr = session
        model.allowsSeerr = { session.isVisible(proAllows: true, isOnline: true) }
        model.deadline = { try await Task.sleep(for: .seconds(30)) }
        return (model, api, session, transport, app)
    }

    @Test("one call per followed series, then none while the answers are fresh")
    func cache() async {
        let b = await bench(
            [series("a", tmdb: 1, unwatched: 9), series("b", tmdb: 2, unwatched: 9), series("no", tmdb: 3)],
            dates: [1: "2027-01-03"])
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).compactMap(\.seriesID) == ["a"])
        #expect(Set(b.seerr.tvCalls) == [1, 2])

        // « Nothing announced » (`b`) is an answer too.
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == 2)

        // Hours later, everything is asked again.
        b.seerr.set("2027-01-10", for: 2)
        b.session.now = { Date().addingTimeInterval(UpcomingEpisodes.answerLifetime + 1) }
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == 4)
        #expect(b.model.episodes(for: b.session.snapshot()).compactMap(\.seriesID) == ["a", "b"])
    }

    @Test("a bounded number of series, a bounded number at once")
    func bounds() async {
        let library = (1...60).map { (id: Int) in series("s\(id)", tmdb: id, unwatched: 9) }
        let b = await bench(library, dates: [:])
        b.api.stubbedLastPlayedItems = [serverEpisode("e", of: "s60", number: 1, on: nil, location: .fileSystem)]
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == UpcomingEpisodes.maxSeries)
        #expect(b.api.getItemsQueries.map(\.filters) == [[.isPlayed]])
        #expect(b.seerr.tvCalls.contains(60), "the one just watched is asked")
        #expect(b.seerr.peakInFlight <= UpcomingEpisodes.maxConcurrentLookups)
    }

    @Test("a refusal or a Seerr that is down leaves the rail as it was")
    func failureKeepsTheRail() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        let later = Date().addingTimeInterval(UpcomingEpisodes.answerLifetime + 1)
        b.session.now = { later }
        b.seerr.fail(status: 500)
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)

        b.seerr.goDown()
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.session.isDown)
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)
        // Down: not even Jellyfin is asked.
        let asked = b.api.getSeriesProgressCallCount
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.api.getSeriesProgressCallCount == asked)

        b.api.shouldThrow = true
        b.session.noteAnswered()
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)
    }

    @Test("nothing is asked while Seerr may not be; asked once it may")
    func gate() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        b.model.allowsSeerr = { false }
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.api.getSeriesProgressCallCount == 0)
        #expect(b.seerr.tvCalls.isEmpty)

        b.model.allowsSeerr = { true }
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.seerr.tvCalls == [1])
        // Offline again: what is drawn stays.
        b.model.allowsSeerr = { false }
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)
    }

    @Test("switched off, the rail forgets; another account never sees it")
    func clearAndAccount() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        b.model.load(using: b.api, userId: "A")
        await b.model.settle()
        let old = b.session.snapshot()
        b.session.reset()
        #expect(b.model.episodes(for: b.session.snapshot()).isEmpty)
        #expect(b.session.nextEpisodes.isEmpty)
        #expect(b.model.episodes(for: old).count == 1)
        b.model.clear()
        #expect(b.model.episodes(for: old).isEmpty)
    }

    @Test("an answer landing after the account moved is dropped")
    func staleAnswer() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        let old = b.session.snapshot()
        b.model.load(using: b.api, userId: "A")
        b.session.reset()
        await b.model.settle()
        #expect(b.model.episodes(for: old).isEmpty)
        #expect(b.session.nextEpisodes.isEmpty)
    }
}

// MARK: - What Réglages says

@Suite("Prochainement: the line in Réglages")
struct UpcomingSourceTests {
    private let on = SeerrUserConfig(isEnabled: true, url: URL(string: "http://h:5055"))

    private func of(
        capped: Bool = false, pro: Bool = true, _ config: SeerrUserConfig?, _ connection: SeerrSession.Connection
    ) -> UpcomingSource {
        .of(ageCapped: capped, proAllows: pro, config: config, connection: connection)
    }

    @Test("the dates come from Seerr once it is set up, even while it does not answer")
    func usable() throws {
        let user = try JSONDecoder().decode(SeerrUser.self, from: Data(#"{"id":7,"permissions":32}"#.utf8))
        #expect(of(on, .connected(user)) == .seerr)
        #expect(of(on, .unavailable) == .seerr)
    }

    @Test("not set up, off for the account, not signed in, no Pro: Seerr is what is missing")
    func missing() {
        #expect(of(SeerrUserConfig(isEnabled: true, url: nil), .unavailable) == .needsSeerr)
        #expect(of(SeerrUserConfig(isEnabled: false, url: on.url), .unavailable) == .needsSeerr)
        #expect(of(on, .notConnected) == .needsSeerr)
        #expect(of(on, .notLinked) == .needsSeerr)
        #expect(of(on, .keyRefused) == .needsSeerr)
        #expect(of(pro: false, on, .unavailable) == .needsSeerr)
        #expect(of(pro: false, nil, .unavailable) == .needsSeerr)
    }

    @Test("a capped account never hears of Seerr; nor one not read yet")
    func capped() {
        #expect(of(capped: true, on, .unavailable) == .server)
        #expect(of(capped: true, pro: false, nil, .unavailable) == .server)
        #expect(of(nil, .unavailable) == .server)
    }
}
