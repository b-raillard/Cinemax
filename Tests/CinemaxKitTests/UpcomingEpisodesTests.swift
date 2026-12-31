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

// MARK: - Which series

@Suite("Prochainement: which series are announced")
struct UpcomingScopeTests {
    @Test("absent or unknown, the choice is « Toutes »")
    func stored() {
        #expect(UpcomingScope(stored: SettingsKey.Default.homeUpcomingScope) == .all)
        #expect(UpcomingScope(stored: "") == .all)
        #expect(UpcomingScope(stored: "someday") == .all)
        #expect(UpcomingScope(stored: "all") == .all)
        #expect(UpcomingScope(stored: "followed") == .followed)
    }

    @Test("« Toutes »: every running series with a TMDb id, the followed ones first; « Suivies »: those alone")
    func bothScopes() {
        let library = [
            series("untouched", tmdb: 1), series("started", tmdb: 2, unwatched: 9), series("ended", tmdb: 3, status: "Ended", favourite: true),
            series("nameless", tmdb: nil), series("underway", tmdb: 4), series("noStatus", tmdb: 5, status: nil)
        ]
        func ids(_ scope: UpcomingScope) -> [String] {
            UpcomingEpisodes.candidates(library, scope: scope, resumeSeriesIds: ["underway"]).compactMap(\.id)
        }
        #expect(ids(.all) == ["started", "underway", "untouched", "noStatus"])
        #expect(ids(.followed) == ["started", "underway"])
    }

    @Test("« Toutes » does not announce twice a series held in two libraries: the followed copy stays")
    func twoCopies() {
        let library = [series("copy", tmdb: 1), series("watched", tmdb: 1, unwatched: 9), series("b1", tmdb: 2), series("b2", tmdb: 2)]
        #expect(UpcomingEpisodes.candidates(library, scope: .all, resumeSeriesIds: []).compactMap(\.id) == ["watched", "b1"])
    }

    @Test("past the maximum: the followed, most recent first, then the others")
    func capKeepsTheFollowed() {
        let library = [
            series("x", tmdb: 1), series("favourite", tmdb: 2, favourite: true), series("old", tmdb: 3, unwatched: 9),
            series("y", tmdb: 4), series("recent", tmdb: 5, unwatched: 9)
        ]
        let all = UpcomingEpisodes.candidates(library, scope: .all, resumeSeriesIds: [])
        #expect(UpcomingEpisodes.capped(all, recentSeriesIds: ["recent", "old"], limit: 4).compactMap(\.id)
            == ["recent", "old", "favourite", "x"])
    }

    @Test("the choice is offered only with the row on and its dates from Seerr")
    func offered() {
        #expect(UpcomingScope.isOffered(rowIsOn: true, source: .seerr))
        #expect(!UpcomingScope.isOffered(rowIsOn: false, source: .seerr))
        #expect(!UpcomingScope.isOffered(rowIsOn: true, source: .needsSeerr))
        #expect(!UpcomingScope.isOffered(rowIsOn: true, source: .server))
    }

    @Test("the line says which series; without Seerr the choice changes nothing")
    func caption() {
        #expect(UpcomingSource.seerr.helpKey(scope: .all) != UpcomingSource.seerr.helpKey(scope: .followed))
        for source in [UpcomingSource.needsSeerr, .server] {
            #expect(source.helpKey(scope: .all) == source.helpKey(scope: .followed))
        }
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

// MARK: - When a series is asked again

/// 2026-12-31, 12:00 UTC: the clock of every test below that needs one.
private let noon = Date(timeIntervalSince1970: 1_798_718_400)
private let day: TimeInterval = 86_400

@Suite("Prochainement: when Seerr is asked again")
struct UpcomingScheduleTests {
    private let paris = TimeZone(identifier: "Europe/Paris") ?? .gmt

    private func next(_ date: String?) -> SeerrNextEpisode { .init(seasonNumber: 1, episodeNumber: 3, airDate: date) }
    private func at(_ iso: String) -> Date { (try? Date(iso, strategy: .iso8601)) ?? .distantPast }
    private func isDue(_ answer: UpcomingEpisodes.Answer?, _ now: Date, _ zone: TimeZone? = nil) -> Bool {
        UpcomingEpisodes.isDue(answer, now: now, timeZone: zone ?? paris)
    }

    @Test("never asked: now")
    func missing() { #expect(isDue(nil, noon)) }

    @Test("dated ahead, or nothing announced: seven days after the answer")
    func week() {
        for episode in [next("2027-03-01"), next(nil), nil] {
            let answer = UpcomingEpisodes.Answer(episode: episode, askedAt: noon)
            #expect(!isDue(answer, noon))
            #expect(!isDue(answer, noon + 7 * day - 1))
            #expect(isDue(answer, noon + 7 * day))
        }
    }

    @Test("the air date has passed since the answer: once, from the next midnight of the device")
    func passed() {
        let answer = UpcomingEpisodes.Answer(episode: next("2027-01-02"), askedAt: noon)
        #expect(!isDue(answer, at("2027-01-02T22:59:59Z")), "still the 2nd in Paris")
        #expect(isDue(answer, at("2027-01-02T23:00:00Z")))
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")
        #expect(!isDue(answer, at("2027-01-03T07:59:59Z"), losAngeles))
        #expect(isDue(answer, at("2027-01-03T08:00:00Z"), losAngeles))
        // Asked today for today's episode: tonight, not in a week.
        #expect(isDue(.init(episode: next("2026-12-31"), askedAt: noon), at("2026-12-31T23:00:00Z")))
    }

    @Test("still nothing new: daily up to fourteen days after the air date, then weekly")
    func justAired() {
        for answer in [
            UpcomingEpisodes.Answer(episode: next("2026-12-20"), askedAt: noon),
            .init(episode: nil, askedAt: noon, lastAirDate: "2026-12-20"),
            .init(episode: next(nil), askedAt: noon, lastAirDate: "2026-12-20")
        ] {
            #expect(!isDue(answer, noon + day - 1))
            #expect(isDue(answer, noon + day))
        }
        // Aired on the 17th: the 31st is its fourteenth day, the last daily one.
        let thirteenth = UpcomingEpisodes.Answer(episode: nil, askedAt: noon - day, lastAirDate: "2026-12-17")
        #expect(isDue(thirteenth, noon))
        let fourteenth = UpcomingEpisodes.Answer(episode: nil, askedAt: noon, lastAirDate: "2026-12-17")
        #expect(!isDue(fourteenth, noon + 7 * day - 1))
        #expect(isDue(fourteenth, noon + 7 * day))
    }

    @Test("an answer from a clock ahead of this one is not believed")
    func clockAhead() {
        let answer = UpcomingEpisodes.Answer(episode: next("2027-03-01"), askedAt: noon + 30 * day)
        #expect(isDue(answer, noon))
        // A few seconds between two devices are nothing.
        #expect(!isDue(.init(episode: next("2027-03-01"), askedAt: noon + 20), noon))
    }

    @Test("a refusal waits its own delay, whatever the date says")
    func refused() {
        let hour = UpcomingEpisodes.Answer(episode: next("2026-12-01"), askedAt: noon, retryHours: 1)
        #expect(!isDue(hour, noon + 3_599))
        #expect(isDue(hour, noon + 3_600))
        let tomorrow = UpcomingEpisodes.Answer(episode: nil, askedAt: noon, retryHours: 24)
        #expect(!isDue(tomorrow, noon + day - 1))
        #expect(isDue(tomorrow, noon + day))
    }

    @Test("« nothing » after a date keeps the day it aired; a date withdrawn ahead of time does not count")
    func keepsTheAirDate() {
        func after(_ previous: UpcomingEpisodes.Answer?, _ episode: SeerrNextEpisode?) -> UpcomingEpisodes.Answer {
            UpcomingEpisodes.answer(.next(episode), after: previous, anyAnswered: true, now: noon, timeZone: paris)
        }
        let aired = after(.init(episode: next("2026-12-30"), askedAt: noon - 7 * day), nil)
        #expect(aired == .init(episode: nil, askedAt: noon, lastAirDate: "2026-12-30"))
        #expect(after(aired, nil).lastAirDate == "2026-12-30")
        #expect(after(aired, next(nil)).lastAirDate == "2026-12-30")
        #expect(after(aired, next("2027-01-06")).lastAirDate == nil)
        #expect(after(.init(episode: next("2026-12-31"), askedAt: noon - day), nil).lastAirDate == "2026-12-31")
        #expect(after(.init(episode: next("2027-02-01"), askedAt: noon - day), nil).lastAirDate == nil)
        #expect(after(nil, nil) == .init(episode: nil, askedAt: noon))
    }

    @Test("unknown to Seerr: nothing announced. Refused: the last answer stays, asked in an hour, then in a day")
    func unknownAndRefused() {
        let known = UpcomingEpisodes.Answer(episode: next("2027-01-06"), askedAt: noon - 7 * day)
        func after(_ outcome: UpcomingEpisodes.Outcome, _ previous: UpcomingEpisodes.Answer?, any: Bool) -> UpcomingEpisodes.Answer {
            UpcomingEpisodes.answer(outcome, after: previous, anyAnswered: any, now: noon, timeZone: paris)
        }
        #expect(after(.next(nil), known, any: true) == .init(episode: nil, askedAt: noon))
        #expect(after(.refused, known, any: true) == .init(episode: known.episode, askedAt: noon, retryHours: 24))
        let first = after(.refused, nil, any: false)
        #expect(first == .init(episode: nil, askedAt: noon, retryHours: 1))
        let second = after(.refused, first, any: false)
        #expect(second.retryHours == 24)
        #expect(after(.refused, second, any: false).retryHours == 7 * 24)
        #expect(after(.next(nil), first, any: true).retryHours == nil)
    }
}

@Suite("Prochainement: the account's copy")
struct UpcomingAccountCopyTests {
    private func answer(_ date: String?, _ asked: Date, last: String? = nil, retry: Int? = nil) -> UpcomingEpisodes.Answer {
        .init(episode: date.map { .init(seasonNumber: 2, episodeNumber: 4, airDate: $0) }, askedAt: asked, lastAirDate: last, retryHours: retry)
    }

    @Test("per series the latest answer wins, whichever side it is on; one from the future counts as a week old")
    func merge() {
        let old = answer("2027-01-01", noon - day), new = answer("2027-01-08", noon), future = answer("2028-01-01", noon + 30 * day)
        #expect(UpcomingEpisodes.merged([1: old, 2: new], [1: new, 2: old, 3: old], now: noon) == [1: new, 2: new, 3: old])
        #expect(UpcomingEpisodes.merged([1: old], [1: future, 2: future], now: noon) == [1: old, 2: answer("2028-01-01", noon - 7 * day)])
        #expect(UpcomingEpisodes.merged([1: future], [1: old], now: noon) == [1: old])
    }

    @Test("not renewed for sixty days: dropped; past the cap, the oldest go")
    func pruning() {
        let kept = answer(nil, noon - 60 * day), stale = answer(nil, noon - 60 * day - 1)
        #expect(UpcomingEpisodes.merged([1: kept, 2: stale], [:], now: noon) == [1: kept])
        let many = Dictionary(uniqueKeysWithValues: (0...UpcomingEpisodes.maxAnswers).map { ($0, answer(nil, noon - Double($0))) })
        let capped = UpcomingEpisodes.merged(many, [:], now: noon)
        #expect(capped.count == UpcomingEpisodes.maxAnswers)
        #expect(capped[UpcomingEpisodes.maxAnswers] == nil)
        // A wrong clock pins nothing: under the cap it goes before the others.
        let pinned = many.merging([-1: answer(nil, noon + 900 * day)]) { $1 }
        #expect(UpcomingEpisodes.merged(pinned, [:], now: noon)[-1] == nil)
    }

    @Test("written compact, read back whole; ids, numbers and dates only")
    func coding() throws {
        let answers = [1399: answer("2027-01-08", noon), 7: answer(nil, noon, last: "2026-12-30"), 8: answer(nil, noon, retry: 24)]
        let value = try #require(UpcomingAccountCopy.encode(answers))
        #expect(value == #"{"1399":{"d":"2027-01-08","e":4,"s":2,"t":1798718400},"7":{"l":"2026-12-30","t":1798718400},"8":{"r":24,"t":1798718400}}"#)
        #expect(UpcomingAccountCopy.decode(value) == answers)
    }

    @Test("missing or unreadable: an empty copy")
    func corrupt() {
        for value in [nil, "", "not json", "[]", #"{"1":3}"#] { #expect(UpcomingAccountCopy.decode(value).isEmpty) }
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
    private var statuses: [Int: Int] = [:]
    private var isUnreachable = false
    private var latch: TestLatch?
    private var heldFrom: (id: Int, latch: TestLatch)?

    init(_ dates: [Int: String]) { self.dates = dates }

    var tvCalls: [Int] { lock.withLock { asked } }
    var peakInFlight: Int { lock.withLock { peak } }
    func set(_ date: String?, for id: Int) { lock.withLock { dates[id] = date } }
    func fail(status: Int) { lock.withLock { self.status = status } }
    func fail(status: Int, for id: Int) { lock.withLock { statuses[id] = status } }
    /// Every `/tv` answer waits for `latch`.
    func hold(_ latch: TestLatch) { lock.withLock { self.latch = latch } }
    /// The `/tv` answers of the ids from `id` on wait for `latch`.
    func hold(_ latch: TestLatch, from id: Int) { lock.withLock { heldFrom = (id, latch) } }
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
                status = statuses[id] ?? self.status
                return dates[id]
            }
            await Task.yield()
            let held = lock.withLock { heldFrom.flatMap { id >= $0.id ? $0.latch : nil } ?? latch }
            if let held { await held.wait() }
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
    private static let accountKey = "A|\(UpcomingAccountCopy.preferencesId)|\(UpcomingAccountCopy.client)"
    private typealias Bench = (model: UpcomingEpisodesModel, api: MockAPIClient, session: SeerrSession, seerr: TVTransport, app: AppState)

    private func load(_ b: Bench, _ scope: UpcomingScope = .all) async {
        b.model.load(using: b.api, userId: "A", scope: scope)
        await b.model.settle()
    }
    private func shown(_ b: Bench) -> [String] { b.model.episodes(for: b.session.snapshot()).compactMap(\.seriesID) }
    private func account(_ b: Bench) -> [Int: UpcomingEpisodes.Answer] {
        UpcomingAccountCopy.decode(b.api.displayPreferences[Self.accountKey]?.customPrefs?[UpcomingAccountCopy.preferenceKey])
    }
    private func writes(_ b: Bench) -> Int {
        b.api.updateDisplayPreferencesCalls.count { $0.id == UpcomingAccountCopy.preferencesId }
    }
    private func reads(_ b: Bench) -> Int { b.api.displayPreferencesReads.count { $0 == UpcomingAccountCopy.preferencesId } }

    private func bench(
        _ library: [BaseItemDto], dates: [Int: String], store: HomeSnapshotStore = HomeSnapshotStore(directory: nil),
        account: String? = nil
    ) async -> (model: UpcomingEpisodesModel, api: MockAPIClient, session: SeerrSession, seerr: TVTransport, app: AppState) {
        let api = MockAPIClient()
        api.displayPreferences[Self.accountKey] = account.map {
            DisplayPreferencesDto(customPrefs: [UpcomingAccountCopy.preferenceKey: $0])
        }
        api.stubbedSeriesProgress = library
        let transport = TVTransport(dates)
        let (app, session) = await seerrBench(api: api, transport: transport, snapshotStore: store)
        let model = UpcomingEpisodesModel()
        model.seerr = session
        session.now = { noon }
        model.allowsSeerr = { session.isVisible(proAllows: true, isOnline: true) }
        model.deadline = { try await Task.sleep(for: .seconds(30)) }
        return (model, api, session, transport, app)
    }

    @Test("one call per followed series, then none while the answers are fresh")
    func cache() async {
        let b = await bench(
            [series("a", tmdb: 1, unwatched: 9), series("b", tmdb: 2, unwatched: 9), series("no", tmdb: 3)],
            dates: [1: "2027-01-03"])
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).compactMap(\.seriesID) == ["a"])
        #expect(Set(b.seerr.tvCalls) == [1, 2])

        // « Nothing announced » (`b`) is an answer too.
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == 2)

        // A week later, everything is asked again.
        b.seerr.set("2027-01-10", for: 2)
        b.session.now = { noon + 7 * day }
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == 4)
        #expect(b.model.episodes(for: b.session.snapshot()).compactMap(\.seriesID) == ["a", "b"])
    }

    @Test("a bounded number of series, a bounded number at once")
    func bounds() async {
        let library = (1...(UpcomingEpisodes.maxSeries + 20)).map { (id: Int) in series("s\(id)", tmdb: id, unwatched: 9) }
        let b = await bench(library, dates: [:])
        b.api.stubbedLastPlayedItems = [serverEpisode("e", of: "s\(library.count)", number: 1, on: nil, location: .fileSystem)]
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == UpcomingEpisodes.maxSeries)
        #expect(b.api.getItemsQueries.map(\.filters) == [[.isPlayed]])
        #expect(b.seerr.tvCalls.contains(library.count), "the one just watched is asked")
        #expect(b.seerr.peakInFlight <= UpcomingEpisodes.maxConcurrentLookups)
    }

    @Test("the choice moves: only what is not known yet is asked, and nothing to narrow")
    func scopeMoves() async {
        let library = [series("a", tmdb: 1, unwatched: 9), series("b", tmdb: 2), series("c", tmdb: 3)]
        let b = await bench(library, dates: [1: "2027-01-03", 2: "2027-01-04"])
        func shown() -> [String] { b.model.episodes(for: b.session.snapshot()).compactMap(\.seriesID) }
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(shown() == ["a"])
        #expect(b.seerr.tvCalls == [1])

        b.model.load(using: b.api, userId: "A", scope: .all)
        await b.model.settle()
        #expect(shown() == ["a", "b"])
        #expect(b.seerr.tvCalls.sorted() == [1, 2, 3])

        // Narrowed at once, before anything is awaited — and back.
        b.model.load(using: b.api, userId: "A", scope: .followed)
        #expect(shown() == ["a"])
        await b.model.settle()
        b.model.load(using: b.api, userId: "A", scope: .all)
        #expect(shown() == ["a", "b"])
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == 3)
    }

    @Test("the choice is followed while Seerr may not be asked, or does not answer")
    func scopeMovesWithoutSeerr() async {
        let b = await bench([series("a", tmdb: 1, unwatched: 9), series("b", tmdb: 2)], dates: [1: "2027-01-03", 2: "2027-01-04"])
        b.model.load(using: b.api, userId: "A", scope: .all)
        await b.model.settle()
        b.session.noteUnreachable()
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).compactMap(\.seriesID) == ["a"])
        b.model.allowsSeerr = { false }
        b.model.load(using: b.api, userId: "A", scope: .all)
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).count == 2)
        #expect(b.seerr.tvCalls.count == 2)
    }

    @Test("a refusal or a Seerr that is down leaves the rail as it was")
    func failureKeepsTheRail() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        let later = noon + 7 * day
        b.session.now = { later }
        b.seerr.fail(status: 503)
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)

        b.seerr.goDown()
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.session.isDown)
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)
        // Down: not even Jellyfin is asked.
        let asked = b.api.getSeriesProgressCallCount
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.api.getSeriesProgressCallCount == asked)

        b.api.shouldThrow = true
        b.session.noteAnswered()
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)
    }

    @Test("nothing is asked while Seerr may not be; asked once it may")
    func gate() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        b.model.allowsSeerr = { false }
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.api.getSeriesProgressCallCount == 0)
        #expect(b.seerr.tvCalls.isEmpty)

        b.model.allowsSeerr = { true }
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.seerr.tvCalls == [1])
        // Offline again: what is drawn stays.
        b.model.allowsSeerr = { false }
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        #expect(b.model.episodes(for: b.session.snapshot()).count == 1)
    }

    @Test("switched off, the rail forgets; another account never sees it")
    func clearAndAccount() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        b.model.load(using: b.api, userId: "A", scope: .followed)
        await b.model.settle()
        let old = b.session.snapshot()
        b.session.reset()
        #expect(b.model.episodes(for: b.session.snapshot()).isEmpty)
        #expect(b.session.nextEpisodes.isEmpty)
        #expect(b.model.episodes(for: old).count == 1)
        b.model.clear()
        #expect(b.model.episodes(for: old).isEmpty)
    }

    /// A folder of its own, and what it holds once the queued saves landed.
    private func makeStore() -> (store: HomeSnapshotStore, files: () -> [String]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("upcoming-\(UUID().uuidString)", isDirectory: true)
        let store = HomeSnapshotStore(directory: folder)
        return (store, {
            store.clear(serverId: "nobody")   // waits for the queue
            return (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        })
    }

    @Test("the next launch draws what the last one learnt, asking nothing; a week later it draws, then asks")
    func relaunch() async throws {
        let (store, files) = makeStore()
        let library = [series("a", tmdb: 1, unwatched: 9), series("b", tmdb: 2)]
        let first = await bench(library, dates: [1: "2027-01-03", 2: "2027-01-04"], store: store)
        first.model.load(using: first.api, userId: "A", scope: .all)
        await first.model.settle()
        #expect(files() == ["S1_A_0_upcoming.json"])
        let kept = try String(contentsOf: #require(store.directory).appendingPathComponent("S1_A_0_upcoming.json"), encoding: .utf8)
        #expect(!kept.contains("abc") && !kept.contains("http"), "no session, no address")

        let second = await bench(library, dates: [1: "2027-01-03", 2: "2027-01-04"], store: store)
        second.model.load(using: second.api, userId: "A", scope: .all)
        await second.model.settle()
        #expect(second.model.episodes(for: second.session.snapshot()).compactMap(\.seriesID) == ["a", "b"])
        #expect(second.seerr.tvCalls.isEmpty)

        // The old answers are on screen while Seerr is asked again.
        let third = await bench(library, dates: [:], store: store)
        third.session.now = { noon + 7 * day }
        let latch = TestLatch()
        third.seerr.hold(latch)
        third.model.load(using: third.api, userId: "A", scope: .all)
        await eventually { third.model.episodes(for: third.session.snapshot()).count == 2 }
        #expect(third.model.episodes(for: third.session.snapshot()).count == 2)
        latch.open()
        await third.model.settle()
        #expect(third.seerr.tvCalls.sorted() == [1, 2])
        #expect(third.model.episodes(for: third.session.snapshot()).isEmpty)
    }

    @Test("signed out of Seerr, or the account removed: the file goes")
    func signedOut() async {
        for forget in [true, false] {
            let (store, files) = makeStore()
            let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"], store: store)
            b.model.load(using: b.api, userId: "A", scope: .all)
            await b.model.settle()
            #expect(files().count == 1)
            if forget { b.session.forgetAccount("S1|A") } else { await b.session.signOut() }
            #expect(files().isEmpty)
        }
    }

    @Test("a sign-out during a load leaves no file behind")
    func signedOutMidway() async {
        let (store, files) = makeStore()
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"], store: store)
        let latch = TestLatch()
        b.seerr.hold(latch)
        b.model.load(using: b.api, userId: "A", scope: .all)
        await eventually { !b.seerr.tvCalls.isEmpty }
        await b.session.signOut()
        latch.open()
        await b.model.settle()
        #expect(files().isEmpty)
    }

    // MARK: The account's copy

    @Test("the first device asks Seerr and writes once; the next ones read, and ask nothing")
    func shared() async {
        let library = [series("a", tmdb: 1, unwatched: 9), series("b", tmdb: 2), series("c", tmdb: 3)]
        let phone = await bench(library, dates: [1: "2027-01-03", 2: "2027-01-04"])
        await load(phone)
        #expect(phone.seerr.tvCalls.count == 3)
        #expect(writes(phone) == 1)
        #expect(account(phone).keys.sorted() == [1, 2, 3])

        // Nothing due: the account's copy is not even read.
        let read = reads(phone)
        await load(phone)
        #expect(reads(phone) == read)
        #expect(writes(phone) == 1)

        let copy = phone.api.displayPreferences[Self.accountKey]?.customPrefs?[UpcomingAccountCopy.preferenceKey]
        for scope in UpcomingScope.allCases {
            let tablet = await bench(library, dates: [:], account: copy)
            await load(tablet, scope)
            #expect(shown(tablet) == (scope == .all ? ["a", "b"] : ["a"]))
            #expect(tablet.seerr.tvCalls.isEmpty)
            #expect(reads(tablet) == 1)
            #expect(writes(tablet) == 0)
        }
    }

    @Test("a date that passed: that series alone is asked, and the others' answers stay in the copy")
    func onePassed() async {
        let library = [series("a", tmdb: 1), series("b", tmdb: 2)]
        let b = await bench(library, dates: [1: "2027-01-01", 2: "2027-01-20"])
        await load(b)
        // Another device wrote a series this one does not have.
        var other = account(b)
        other[9] = .init(episode: nil, askedAt: noon)
        b.api.displayPreferences[Self.accountKey]?.customPrefs?[UpcomingAccountCopy.preferenceKey] = UpcomingAccountCopy.encode(other)
        b.session.now = { noon + 2 * day }
        b.seerr.set("2027-01-08", for: 1)
        await load(b)
        #expect(b.seerr.tvCalls.sorted() == [1, 1, 2])
        #expect(writes(b) == 2)
        #expect(account(b)[1]?.episode?.airDate == "2027-01-08")
        #expect(account(b).keys.sorted() == [1, 2, 9])
    }

    @Test("a copy that is corrupt, silent or refuses the write: the device goes on alone, once")
    func accountUnusable() async {
        let library = [series("a", tmdb: 1)]
        let corrupt = await bench(library, dates: [1: "2027-01-03"], account: "not json")
        await load(corrupt)
        #expect(shown(corrupt) == ["a"])
        #expect(account(corrupt).count == 1, "mended by the write")

        let silent = await bench(library, dates: [1: "2027-01-03"])
        silent.model.accountTimeout = .milliseconds(1)
        silent.api.onGetDisplayPreferences = { try? await Task.sleep(for: .seconds(60)) }
        silent.model.load(using: silent.api, userId: "A", scope: .all)
        await eventually { shown(silent) == ["a"] }
        #expect(shown(silent) == ["a"])
        silent.model.clear()

        let refused = await bench(library, dates: [1: "2027-01-03"])
        refused.api.failingUpdateUserIds = ["A"]
        await load(refused)
        await load(refused)
        #expect(shown(refused) == ["a"])
        #expect(refused.seerr.tvCalls == [1])
        #expect(writes(refused) == 0)
        #expect(reads(refused) == 2, "one before asking, one before writing, none after")
    }

    @Test("signing out of Seerr leaves the account's copy to the other devices; without Seerr it is not read")
    func signOutKeepsTheCopy() async {
        let b = await bench([series("a", tmdb: 1)], dates: [1: "2027-01-03"])
        await load(b)
        await b.session.signOut()
        #expect(account(b).count == 1)
        let read = reads(b)
        b.session.now = { noon + 30 * day }
        await load(b)
        #expect(reads(b) == read)
    }

    @Test("unknown to Seerr (404), or refused as a real one does (500): not asked again at every load")
    func unknownSeries() async {
        let b = await bench([series("a", tmdb: 1), series("b", tmdb: 2), series("c", tmdb: 3)], dates: [1: "2027-01-20"])
        b.seerr.fail(status: 404, for: 2)
        b.seerr.fail(status: 500, for: 3)
        await load(b)
        await load(b)
        #expect(b.seerr.tvCalls.sorted() == [1, 2, 3])
        #expect(!b.session.isDown)
        b.session.now = { noon + day }
        await load(b)
        #expect(b.seerr.tvCalls.sorted() == [1, 2, 3, 3])
        b.session.now = { noon + 7 * day }
        await load(b)
        #expect(b.seerr.tvCalls.sorted() == [1, 1, 2, 2, 3, 3], "refused twice: weekly from the second time")
        b.session.now = { noon + 8 * day }
        await load(b)
        #expect(b.seerr.tvCalls.sorted() == [1, 1, 2, 2, 3, 3, 3])
    }

    @Test("every series refused — Seerr without TMDb: nothing is lost, asked again in an hour")
    func everythingRefused() async {
        let b = await bench([series("a", tmdb: 1), series("b", tmdb: 2)], dates: [1: "2027-01-20", 2: "2027-01-21"])
        await load(b)
        b.session.now = { noon + 7 * day }
        b.seerr.fail(status: 500)
        await load(b)
        await load(b)
        #expect(b.seerr.tvCalls.count == 4)
        #expect(shown(b) == ["a", "b"])
        b.session.now = { noon + 7 * day + 3_600 }
        b.seerr.fail(status: 200)
        await load(b)
        #expect(b.seerr.tvCalls.count == 6)
    }

    @Test("a first load interrupted draws nothing partial, and what it learnt is not asked again")
    func interrupted() async {
        let library = (1...8).map { (id: Int) in series("s\(id)", tmdb: id) }
        let b = await bench(library, dates: Dictionary(uniqueKeysWithValues: (1...8).map { ($0, "2027-01-0\($0)") }))
        let gate = TestLatch(), later = TestLatch()
        b.seerr.hold(gate)
        b.seerr.hold(later, from: 6)
        b.model.load(using: b.api, userId: "A", scope: .all)
        await eventually { b.seerr.tvCalls.count == 5 }
        gate.open()
        await eventually { b.seerr.tvCalls.count == 8 }
        b.api.seriesProgressGate = TestLatch()
        b.model.load(using: b.api, userId: "A", scope: .all)
        await eventually { b.session.nextEpisodes.count == 5 }
        #expect(shown(b).isEmpty)
        b.api.seriesProgressGate?.open()
        await eventually { b.seerr.tvCalls.count == 11 }
        #expect(shown(b).isEmpty, "five of eight known: nothing yet")
        later.open()
        await b.model.settle()
        #expect(shown(b).count == 8)
        #expect(b.seerr.tvCalls.count == 11)
    }

    @Test("a rail on screen is replaced once: a load cutting the pass short shows none of what it learnt")
    func replacedOnce() async {
        let library = (1...8).map { (id: Int) in series("s\(id)", tmdb: id) }
        let b = await bench(library, dates: Dictionary(uniqueKeysWithValues: (1...8).map { ($0, "2027-02-0\($0)") }))
        await load(b)
        func rail() -> [String] {
            UpcomingEpisodes.rail(server: [], announced: b.model.episodes(for: b.session.snapshot()), now: b.session.now()).compactMap(\.seriesID)
        }
        let before = b.model.episodes(for: b.session.snapshot())
        #expect(rail() == ["s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8"])
        // A week later the account's copy has moved 8, and Seerr moves the rest.
        var copy = account(b)
        copy[8] = .init(episode: .init(seasonNumber: 1, episodeNumber: 1, airDate: "2027-01-10"), askedAt: noon + 6 * day)
        b.api.displayPreferences[Self.accountKey]?.customPrefs?[UpcomingAccountCopy.preferenceKey] = UpcomingAccountCopy.encode(copy)
        for id in 1...7 { b.seerr.set("2027-03-1\(9 - id)", for: id) }
        b.session.now = { noon + 7 * day }
        let first = TestLatch(), rest = TestLatch()
        b.seerr.hold(first)
        b.seerr.hold(rest, from: 6)
        b.model.load(using: b.api, userId: "A", scope: .all)
        await eventually { b.seerr.tvCalls.count == 13 }
        first.open()
        await eventually { b.seerr.tvCalls.count == 15 }
        let progress = b.api.getSeriesProgressCallCount
        b.model.load(using: b.api, userId: "A", scope: .all)
        await eventually { b.api.getSeriesProgressCallCount > progress && b.seerr.tvCalls.count == 17 }
        #expect(b.session.nextEpisodes[8]?.episode?.airDate == "2027-01-10")
        #expect(b.model.episodes(for: b.session.snapshot()) == before)
        rest.open()
        await b.model.settle()
        #expect(rail() == ["s8", "s7", "s6", "s5", "s4", "s3", "s2", "s1"])
        #expect(b.seerr.tvCalls.count == 17)
    }

    // MARK: Forced from Réglages → Debug

    private func force(_ b: Bench, _ scope: UpcomingScope = .all, reconnect: @escaping @MainActor () async -> Void = {}) {
        b.model.forceRefresh(using: b.api, userId: "A", scope: scope, reconnect: reconnect)
    }

    @Test("forced: every series is asked, due or refused or not, the account's copy only for the one write")
    func forcedAsksEverything() async {
        let b = await bench([series("a", tmdb: 1, unwatched: 9), series("b", tmdb: 2), series("c", tmdb: 3)], dates: [1: "2027-01-20", 2: "2027-01-21"])
        b.seerr.fail(status: 500, for: 3)
        await load(b)
        #expect((reads(b), writes(b)) == (2, 1))
        b.seerr.set("2027-01-10", for: 2)
        b.seerr.fail(status: 200, for: 3)
        force(b)
        #expect(b.model.refresh == .running)
        await b.model.settle()
        #expect(b.model.refresh == .idle)
        #expect(b.seerr.tvCalls.sorted() == [1, 1, 2, 2, 3, 3])
        #expect((reads(b), writes(b)) == (3, 2), "the read a write starts with, no other")
        #expect(account(b)[2]?.episode?.airDate == "2027-01-10")
        #expect(account(b)[3]?.retryHours == nil)
        // The scope chosen, and no more.
        force(b, .followed)
        await b.model.settle()
        #expect(b.seerr.tvCalls.count == 7)
    }

    @Test("forced: the old rail stands until the end, whatever Home loads or is pressed meanwhile")
    func forcedReplacesOnce() async {
        let b = await bench([series("a", tmdb: 1), series("b", tmdb: 2)], dates: [1: "2027-01-20", 2: "2027-01-21"])
        await load(b)
        let before = b.model.episodes(for: b.session.snapshot())
        b.seerr.set("2027-02-20", for: 1)
        let latch = TestLatch()
        b.seerr.hold(latch, from: 2)
        force(b)
        await eventually { b.session.nextEpisodes.count == 2 && b.seerr.tvCalls.count == 4 }
        force(b)
        b.model.load(using: b.api, userId: "A", scope: .all)
        #expect(b.model.refresh == .running)
        #expect(b.model.episodes(for: b.session.snapshot()) == before)
        latch.open()
        await b.model.settle()
        #expect(b.model.refresh == .idle)
        #expect(b.seerr.tvCalls.count == 4)
        #expect(writes(b) == 2)
        #expect(b.model.episodes(for: b.session.snapshot()) != before)
    }

    @Test("forced, Seerr down: the old answers stay, it says so, and the next press tries Seerr first")
    func forcedFailure() async {
        let b = await bench([series("a", tmdb: 1)], dates: [1: "2027-01-20"])
        await load(b)
        let known = b.session.nextEpisodes
        b.seerr.goDown()
        force(b)
        await b.model.settle()
        #expect(b.model.refresh == .failed)
        #expect(b.session.isDown)
        #expect(b.session.nextEpisodes == known)
        #expect(shown(b) == ["a"])
        #expect(writes(b) == 1)
        var hasReconnected = false
        force(b) { hasReconnected = true }
        await b.model.settle()
        #expect(hasReconnected)
        #expect(b.model.refresh == .failed)

        // Refused for every series: nothing new was learnt either.
        let refused = await bench([series("a", tmdb: 1)], dates: [1: "2027-01-20"])
        await load(refused)
        refused.seerr.fail(status: 500)
        force(refused)
        await refused.model.settle()
        #expect(refused.model.refresh == .failed)
        #expect(shown(refused) == ["a"])
    }

    @Test("forced: the new answer wins over one dated by a clock slightly ahead, here and in the account's copy")
    func forcedBeatsAClockAhead() async {
        let ahead = UpcomingAccountCopy.encode([1: .init(
            episode: .init(seasonNumber: 1, episodeNumber: 3, airDate: "2027-01-20"), askedAt: noon + 200)])
        let b = await bench([series("a", tmdb: 1)], dates: [1: "2027-02-01"], account: ahead)
        await load(b)
        #expect(b.seerr.tvCalls.isEmpty)
        force(b)
        await b.model.settle()
        #expect(b.session.nextEpisodes[1]?.episode?.airDate == "2027-02-01")
        #expect(account(b)[1]?.episode?.airDate == "2027-02-01")
    }

    @Test("forced and failed: a visit to Home does not hide it, an answer from Seerr does")
    func forcedFailureStands() async {
        let b = await bench([series("a", tmdb: 1)], dates: [1: "2027-01-20"])
        await load(b)
        b.seerr.goDown()
        force(b)
        await b.model.settle()
        // Seerr still down, then back with nothing due: it was asked nothing.
        await load(b)
        #expect(b.model.refresh == .failed)
        b.seerr.goDown(false)
        b.session.now = { noon + 3600 }
        await load(b)
        #expect(b.seerr.tvCalls.count == 1)
        #expect(b.model.refresh == .failed)

        b.session.now = { noon + 8 * day }
        await load(b)
        #expect(b.seerr.tvCalls.count == 2)
        #expect(b.model.refresh == .idle)
    }

    @Test("switched off, or another scope chosen, while it runs: it no longer says it is running")
    func forcedCutShort() async {
        let b = await bench([series("a", tmdb: 1, unwatched: 9)], dates: [1: "2027-01-20"])
        let latch = TestLatch()
        b.seerr.hold(latch)
        force(b)
        b.model.load(using: b.api, userId: "A", scope: .followed)
        #expect(b.model.refresh == .idle)
        force(b)
        b.model.clear()
        #expect(b.model.refresh == .idle)
        latch.open()
    }

    @Test("what the Debug row says, and when it can be pressed")
    func refreshStatus() {
        func status(
            on: Bool = true, _ source: UpcomingSource = .seerr, _ refresh: UpcomingEpisodesModel.Refresh = .idle,
            _ answers: [Int: UpcomingEpisodes.Answer] = [:]
        ) -> UpcomingRefreshStatus {
            .of(rowIsOn: on, source: source, scope: .all, refresh: refresh, answers: answers)
        }
        #expect(status(on: false) == .off)
        #expect(status(.needsSeerr) == .notSeerr(helpKey: "settings.help.homeUpcoming.needsSeerr"))
        #expect(status(.seerr, .running) == .running)
        #expect(status(.seerr, .failed) == .failed)
        #expect(status() == .none)
        let answers: [Int: UpcomingEpisodes.Answer] = [
            1: .init(episode: nil, askedAt: noon - day), 2: .init(episode: nil, askedAt: noon), 3: .init(episode: nil, askedAt: noon + 5, retryHours: 24)
        ]
        #expect(status(.seerr, .idle, answers) == .answered(2, latest: noon))
        for idle in [status(on: false), status(.server), status(.seerr, .running)] { #expect(!idle.canRefresh) }
        for ready in [status(.seerr, .failed), status(), status(.seerr, .idle, answers)] { #expect(ready.canRefresh) }
    }

    @Test("an answer landing after the account moved is dropped")
    func staleAnswer() async {
        let b = await bench([series("a", unwatched: 9)], dates: [1: "2027-01-03"])
        let old = b.session.snapshot()
        b.model.load(using: b.api, userId: "A", scope: .followed)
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
