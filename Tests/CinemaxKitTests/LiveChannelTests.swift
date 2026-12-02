import Testing
import Foundation
import JellyfinAPI
@testable import CinemaxKit
@testable import Cinemax

@Suite("Live channels")
struct LiveChannelTests {
    private func channel(_ id: String, _ name: String = "", number: String? = nil) -> LiveChannel {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = name.isEmpty ? id : name
        dto.channelNumber = number
        return LiveChannel(dto: dto)
    }

    @Test func mapsDto() {
        let start = Date(timeIntervalSince1970: 1_000)
        let end = Date(timeIntervalSince1970: 2_000)
        var program = BaseItemDto()
        program.name = "Journal"
        program.startDate = start
        program.endDate = end
        var dto = BaseItemDto()
        dto.id = "c1"
        dto.name = "Banc Direct"
        dto.channelNumber = "12"
        dto.imageTags = ["Primary": "tag1"]
        var userData = UserItemDataDto(key: "c1")
        userData.isFavorite = true
        dto.userData = userData
        dto.currentProgram = program
        let mapped = LiveChannel(dto: dto)
        #expect(mapped.id == "c1")
        #expect(mapped.name == "Banc Direct")
        #expect(mapped.number == "12")
        #expect(mapped.logoTag == "tag1")
        #expect(mapped.isFavorite)
        #expect(mapped.programTitle == "Journal")
        #expect(mapped.programStart == start)
        #expect(mapped.programEnd == end)
    }

    @Test func mapsChannelWithoutGuide() {
        let mapped = channel("c1", "Banc Direct")
        #expect(mapped.programTitle == nil)
        #expect(mapped.programStart == nil)
        #expect(mapped.programEnd == nil)
        #expect(!mapped.isFavorite)
    }

    @Test func navigatorWraps() throws {
        let channels = [channel("a"), channel("b"), channel("c")]
        let built = LiveChannelNavigation.build(for: "c", in: channels)
        #expect(built.previous?.id == "b")
        #expect(built.next?.id == "a")
        let around = try #require(built.navigator?("a"))
        #expect(around.0?.id == "c")
        #expect(around.1?.id == "b")
    }

    @Test func singleChannelHasNoNeighbours() {
        let built = LiveChannelNavigation.build(for: "a", in: [channel("a")])
        #expect(built.previous == nil)
        #expect(built.next == nil)
        #expect(built.navigator != nil)
    }

    @Test func unknownChannel() {
        let built = LiveChannelNavigation.build(for: "zzz", in: [channel("a")])
        #expect(built.previous == nil)
        #expect(built.next == nil)
        #expect(built.navigator == nil)
    }

    /// Where n quick presses land: each one starts from the channel the
    /// player is HEADING to (the previous press's target), not from the one
    /// still on screen — `zapTarget` folded over the presses.
    private func landing(after presses: [Bool], from start: String, in channels: [LiveChannel]) throws -> String {
        let navigator = try #require(LiveChannelNavigation.build(for: start, in: channels).navigator)
        return presses.reduce(start) { heading, forward in
            LiveChannelNavigation.zapTarget(from: heading, forward: forward, navigator: navigator)?.id ?? heading
        }
    }

    @Test func rapidPressesAdvanceFromTheHeadingChannel() throws {
        let five = ["a", "b", "c", "d", "e"].map { channel($0) }
        // Five « next » in a row end on the fifth channel after « a », wrapping.
        #expect(try landing(after: Array(repeating: true, count: 5), from: "a", in: five) == "a")
        #expect(try landing(after: Array(repeating: true, count: 4), from: "a", in: five) == "e")
        #expect(try landing(after: Array(repeating: true, count: 7), from: "c", in: five) == "e")
        #expect(try landing(after: [false, false], from: "a", in: five) == "d")
        #expect(try landing(after: [true, true, false], from: "a", in: five) == "b")
        // The bench: two channels, three quick « next » end on the other one.
        let two = [channel("1"), channel("2")]
        #expect(try landing(after: [true, true, true], from: "1", in: two) == "2")
        #expect(try landing(after: [true, true], from: "1", in: two) == "1")
        // A lone channel has nowhere to go.
        let one = try #require(LiveChannelNavigation.build(for: "a", in: [channel("a")]).navigator)
        #expect(LiveChannelNavigation.zapTarget(from: "a", forward: true, navigator: one) == nil)
        #expect(LiveChannelNavigation.zapTarget(from: "a", forward: false, navigator: one) == nil)
    }

    @Test func titleWithAndWithoutNumber() {
        #expect(LiveChannelNavigation.title(for: channel("c1", "Banc Direct", number: "12")) == "12 · Banc Direct")
        #expect(LiveChannelNavigation.title(for: channel("c1", "Banc Direct")) == "Banc Direct")
    }
}

/// Administration → TV en direct: what an M3U address may be, the body a new
/// source is posted with, and how a server entry becomes a row.
@Suite("Live TV sources")
struct LiveTvSourceTests {
    @Test("an http(s) address with a host, or an absolute server path, is accepted and trimmed")
    func acceptedAddresses() {
        #expect(LiveTvSourceAddress.validated("  http://iptv.example.com/list.m3u \n") == .success("http://iptv.example.com/list.m3u"))
        #expect(LiveTvSourceAddress.validated("HTTPS://host:8080/a.m3u8?token=x") == .success("HTTPS://host:8080/a.m3u8?token=x"))
        #expect(LiveTvSourceAddress.validated("/config/livetv/test.m3u") == .success("/config/livetv/test.m3u"))
        #expect(LiveTvSourceAddress.validated(#"C:\TV\list.m3u"#) == .success(#"C:\TV\list.m3u"#))
        #expect(LiveTvSourceAddress.validated("d:/tv/list.m3u") == .success("d:/tv/list.m3u"))
        #expect(LiveTvSourceAddress.validated(#"\\nas\tv\list.m3u"#) == .success(#"\\nas\tv\list.m3u"#))
    }

    @Test("blank, relative, host-less and non-http addresses are refused")
    func refusedAddresses() {
        #expect(LiveTvSourceAddress.validated("") == .failure(.empty))
        #expect(LiveTvSourceAddress.validated("   \n") == .failure(.empty))
        for raw in ["list.m3u", "iptv.example.com/list.m3u", "http://", "https:///list.m3u",
                    "ftp://host/list.m3u", "file:///config/list.m3u", "rtsp://cam/stream",
                    "/", "//host/list.m3u", "C:", "C:list.m3u", #"\\"#] {
            #expect(LiveTvSourceAddress.validated(raw) == .failure(.unsupported), "\(raw)")
        }
    }

    /// Owner, 02/12: an M3U address may carry credentials in its query
    /// (`?username=…&password=…`) or its user info. Shown without them;
    /// the stored and sent value is untouched.
    @Test("a source address is shown without its query, fragment or credentials")
    func displayedAddressHidesSecrets() {
        // No query: unchanged.
        #expect(LiveTvSourceAddress.displayed("http://iptv.example.com/list.m3u") == "http://iptv.example.com/list.m3u")
        // Everything from « ? » on is hidden, « ? » included.
        #expect(LiveTvSourceAddress.displayed("http://host:8080/get.php?username=bob&password=s3cret&type=m3u_plus")
                == "http://host:8080/get.php")
        #expect(LiveTvSourceAddress.displayed("https://host/list.m3u?") == "https://host/list.m3u")
        // A fragment too, and a query after it does not survive either.
        #expect(LiveTvSourceAddress.displayed("https://host/list.m3u#token=abc") == "https://host/list.m3u")
        #expect(LiveTvSourceAddress.displayed("https://host/list.m3u#a?b=c") == "https://host/list.m3u")
        // User info is masked, the host kept.
        #expect(LiveTvSourceAddress.displayed("http://bob:s3cret@host:8080/list.m3u?x=1") == "http://•••@host:8080/list.m3u")
        #expect(LiveTvSourceAddress.displayed("http://bob@host/list.m3u") == "http://•••@host/list.m3u")
        // Any scheme, a one-letter one included.
        #expect(LiveTvSourceAddress.displayed("x://u:p@h/?password=1") == "x://•••@h/")
        // A password with an unencoded « / » or « ? »: everything up to the
        // LAST « @ » is hidden; when « ? » comes before the « @ » the address
        // cannot be read safely and only the scheme is left (hide more).
        #expect(LiveTvSourceAddress.displayed("http://u:pa/ss@host/l") == "http://•••@host/l")
        #expect(LiveTvSourceAddress.displayed("http://u:p?ss@host/l?x=1") == "http://•••")
        #expect(LiveTvSourceAddress.displayed("http://host/get.php?username=a@b.c&password=x") == "http://•••")
        // No scheme: user info still masked.
        #expect(LiveTvSourceAddress.displayed("user:pass@host/l") == "•••@host/l")
        #expect(LiveTvSourceAddress.displayed("user:pass@host/l?password=x") == "•••@host/l")
        // A « :// » inside the query is not a scheme.
        #expect(LiveTvSourceAddress.displayed("host/get?password=x&r=http://y") == "host/get")
        // An « @ » in a URL's path reads like user info: hidden too (hide more, never less).
        #expect(LiveTvSourceAddress.displayed("http://host/a@b.m3u") == "http://•••@b.m3u")
        // A server path stays readable, « @ » included.
        #expect(LiveTvSourceAddress.displayed("/config/user@box.m3u") == "/config/user@box.m3u")
        // A server path is a file name: shown whole, « ? » and « # » included.
        #expect(LiveTvSourceAddress.displayed("/config/livetv/what?.m3u") == "/config/livetv/what?.m3u")
        #expect(LiveTvSourceAddress.displayed(#"\\?\C:\TV\list.m3u"#) == #"\\?\C:\TV\list.m3u"#)
        #expect(LiveTvSourceAddress.displayed(##"C:\TV\#1.m3u"##) == ##"C:\TV\#1.m3u"##)
        // Malformed strings come back safely, still without a query.
        #expect(LiveTvSourceAddress.displayed("") == "")
        #expect(LiveTvSourceAddress.displayed("?password=x") == "")
        #expect(LiveTvSourceAddress.displayed("iptv.example.com/list?password=x") == "iptv.example.com/list")
        #expect(LiveTvSourceAddress.displayed("http://") == "http://")
        #expect(LiveTvSourceAddress.displayed("http://@") == "http://•••@")
        #expect(LiveTvSourceAddress.displayed("ht tp://%%%?a=b") == "ht tp://%%%")
    }

    @Test("a row reads its name, or the shown address, never the raw one")
    func rowsUseTheShownAddress() {
        let named = LiveTvSource(id: "a", kind: .m3u, url: "http://h/l.m3u?password=x", friendlyName: "Banc", tunerCount: 0)
        #expect(named.displayAddress == "http://h/l.m3u")
        #expect(named.displayName == "Banc")
        let unnamed = LiveTvSource(id: "b", kind: .m3u, url: "http://u:p@h/l.m3u?password=x", friendlyName: nil, tunerCount: 0)
        #expect(unnamed.displayName == "http://•••@h/l.m3u")
        #expect(unnamed.url == "http://u:p@h/l.m3u?password=x")
    }

    @Test("a new M3U source is posted with every field explicit, on the server's defaults, without an id")
    func m3uBodyIsExplicit() {
        let body = LiveTvSourceRequest.m3u(url: "/config/livetv/test.m3u", name: "  Banc  ", tunerCount: 2)
        #expect(body.type == "m3u")
        #expect(body.url == "/config/livetv/test.m3u")
        #expect(body.friendlyName == "Banc")
        #expect(body.tunerCount == 2)
        #expect(body.id == nil)
        #expect(body.fallbackMaxStreamingBitrate == 30_000_000)
        #expect(body.allowStreamSharing == true)
        #expect(body.isIgnoreDts == true)
        #expect(body.isReadAtNativeFramerate == false)
        #expect(body.allowHWTranscoding == true)
        #expect(body.allowFmp4TranscodingContainer == false)
        #expect(body.enableStreamLooping == false)
        #expect(body.isImportFavoritesOnly == false)
        #expect(LiveTvSourceRequest.m3u(url: "/a.m3u", name: "   ", tunerCount: 0).friendlyName == nil)
        #expect(LiveTvSourceRequest.m3u(url: "/a.m3u", name: nil, tunerCount: -3).tunerCount == 0)
    }

    @Test("a server entry becomes a row; one without an id is dropped, a blank name reads as none")
    func sourceFromHost() {
        let m3u = LiveTvSource(host: TunerHostInfo(friendlyName: "Banc test", id: "864b", tunerCount: 0,
                                                   type: "m3u", url: "/config/livetv/test.m3u"))
        #expect(m3u == LiveTvSource(id: "864b", kind: .m3u, url: "/config/livetv/test.m3u",
                                    friendlyName: "Banc test", tunerCount: 0))
        let hdhr = LiveTvSource(host: TunerHostInfo(friendlyName: " ", id: "h1", type: "hdhomerun", url: "192.168.1.20"))
        #expect(hdhr?.kind == .hdHomeRun)
        #expect(hdhr?.friendlyName == nil)
        #expect(LiveTvSource(host: TunerHostInfo(id: "x", type: "satip"))?.kind == .other("satip"))
        #expect(LiveTvSource(host: TunerHostInfo(type: "m3u", url: "/a.m3u")) == nil)
        #expect(LiveTvSource(host: TunerHostInfo(id: "", type: "m3u")) == nil)
    }
}

/// The TV tab's guide data: a programme read from the server, how long a
/// programme answer may be cached, the guide's horizon, and the favourite
/// write's cache invalidation.
@Suite("Live programmes")
struct LiveProgrammeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func mapsDto() {
        let start = Date(timeIntervalSince1970: 1_000)
        let end = Date(timeIntervalSince1970: 2_000)
        var dto = BaseItemDto()
        dto.id = "p1"
        dto.channelID = "c1"
        dto.name = "Journal"
        dto.overview = "Les titres du jour."
        dto.startDate = start
        dto.endDate = end
        dto.isMovie = true
        dto.isNews = true
        dto.imageTags = ["Primary": "t"]
        let programme = LiveProgramme(dto: dto)
        #expect(programme.id == "p1")
        #expect(programme.channelId == "c1")
        #expect(programme.title == "Journal")
        #expect(programme.overview == "Les titres du jour.")
        #expect(programme.start == start)
        #expect(programme.end == end)
        #expect(programme.imageTag == "t")
        #expect(programme.categories == [.movies, .news])
    }

    @Test func mapsNoFlags() {
        var dto = BaseItemDto()
        dto.id = "p1"
        dto.channelID = "c1"
        let programme = LiveProgramme(dto: dto)
        #expect(programme.categories.isEmpty)
        #expect(programme.imageTag == nil)
        #expect(programme.title == "")
        #expect(LiveProgramme(dto: BaseItemDto()).id == "")
        #expect(LiveProgramme(dto: BaseItemDto()).channelId == "")
    }

    @Test func categoryRowOrder() {
        #expect(LiveProgramme.Category.allCases == [.movies, .sports, .kids, .news])
    }

    @Test func ttlStopsAtTheEarliestEnd() {
        let ttl = LiveTvCachePolicy.ttl
        #expect(ttl([now + 20, now + 600], now) == 20)
        #expect(ttl([now + 600, now + 61], now) == 60)
        #expect(ttl([now + 30, now - 1], now) == 0)
        #expect(ttl([now], now) == 0)
        #expect(ttl([], now) == 60)
        #expect(ttl([nil], now) == 60)
        #expect(ttl([nil, now + 20, nil], now) == 20)
        #expect(LiveTvCachePolicy.ceiling == 60)
    }

    private func paris() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
        return calendar
    }

    private func date(_ calendar: Calendar, _ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s)))
    }

    @Test func endOfTomorrow() throws {
        let calendar = try paris()
        let lateEvening = try date(calendar, 2026, 11, 28, 23, 30)
        let expected = try date(calendar, 2026, 11, 29, 23, 59, 59).addingTimeInterval(0.999)
        #expect(abs(LiveTvCachePolicy.endOfTomorrow(now: lateEvening, calendar: calendar)
            .timeIntervalSince(expected)) < 0.0005)

        // The day before the spring-forward change (Paris, 28/03/2027): the
        // horizon is the local end of that 23-hour day, not now + 48 h.
        let beforeDST = try date(calendar, 2027, 3, 27, 10, 0)
        let expectedDST = try date(calendar, 2027, 3, 28, 23, 59, 59).addingTimeInterval(0.999)
        #expect(abs(LiveTvCachePolicy.endOfTomorrow(now: beforeDST, calendar: calendar)
            .timeIntervalSince(expectedDST)) < 0.0005)
    }

    @Test func favoriteWriteDropsTheChannelList() {
        let prefixes = JellyfinAPIClient.favoriteInvalidationPrefixes(itemId: "c1")
        #expect(prefixes.contains("livetv-channels-"))
        #expect(prefixes.contains("item-c1-"))
        #expect(prefixes == ["resume-", "item-c1-", "livetv-channels-"])
        // The guide's keys stay out of the stop-report sweep, like the channel list.
        for key in ["livetv-airing-u1", "livetv-programs-c1-u1"] {
            #expect(!JellyfinAPIClient.userDataCachePrefixes.contains { key.hasPrefix($0) })
        }
    }

    @Test func emptyListIsNotCached() {
        #expect(!LiveTvCachePolicy.cachesChannelList(count: 0))
        #expect(LiveTvCachePolicy.cachesChannelList(count: 1))
    }
}

/// The ONE channel order (`LiveChannelOrder`, applied by `getLiveTvChannels`):
/// favourites first, then the others, each by number then name — never the
/// server's play-history promotion (bench acceptance, finding F1).
@Suite("Live channel order")
struct LiveChannelOrderTests {
    private func channel(
        _ id: String, _ name: String? = nil, number: String?, favourite: Bool = false, played: Bool = false
    ) -> LiveChannel {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = name ?? id
        dto.channelNumber = number
        if favourite || played {
            var userData = UserItemDataDto(key: id)
            userData.isFavorite = favourite
            if played {
                userData.playCount = 3
                userData.isPlayed = true
                userData.lastPlayedDate = Date(timeIntervalSince1970: 1_800_000_000)
            }
            dto.userData = userData
        }
        return LiveChannel(dto: dto)
    }

    private func ids(_ channels: [LiveChannel]) -> [String] {
        LiveChannelOrder.sorted(channels).map(\.id)
    }

    @Test func favouritesFirstEachGroupByNumber() {
        let channels = [channel("c3", number: "3"), channel("c4", number: "4", favourite: true),
                        channel("c1", number: "1"), channel("c9", number: "9", favourite: true),
                        channel("c2", number: "2")]
        #expect(ids(channels) == ["c4", "c9", "c1", "c2", "c3"])
    }

    @Test func numbersCompareNumerically() {
        let channels = [channel("c10", number: "10"), channel("c2", number: "2"), channel("c40", number: "40"),
                        channel("c5.10", number: "5.10"), channel("c5.9", number: "5.9"), channel("c1", number: "1")]
        #expect(ids(channels) == ["c1", "c2", "c5.9", "c5.10", "c10", "c40"])
    }

    @Test func noNumberComesAfterTheNumbered() {
        let channels = [channel("none", "Aaa", number: nil), channel("blank", "Bbb", number: "  "),
                        channel("c7", "Zzz", number: "7"),
                        channel("favNone", "Aaa", number: nil, favourite: true),
                        channel("fav12", "Zzz", number: "12", favourite: true)]
        #expect(ids(channels) == ["fav12", "favNone", "c7", "none", "blank"])
    }

    @Test func tiesGoByNameThenId() {
        let channels = [channel("b", "Banc Ciné", number: "5"), channel("a", "banc cine", number: "5"),
                        channel("x", "Écran", number: nil), channel("y", "Divers", number: nil),
                        channel("z", "Alpha", number: "5")]
        #expect(ids(channels) == ["z", "a", "b", "y", "x"])
    }

    /// The server's answer seen on the bench after a few zaps (4★, then the
    /// played 1, 2, 3, 5, 40, 39, then the never-played): a played channel
    /// without a star sits at its number.
    @Test func playHistoryIsIrrelevant() {
        let server = [channel("c4", number: "4", favourite: true),
                      channel("c1", number: "1", played: true), channel("c2", number: "2", played: true),
                      channel("c3", number: "3", played: true), channel("c5", number: "5", played: true),
                      channel("c40", number: "40", played: true), channel("c39", number: "39", played: true),
                      channel("c6", number: "6"), channel("c7", number: "7")]
        #expect(ids(server) == ["c4", "c1", "c2", "c3", "c5", "c6", "c7", "c39", "c40"])
        let neverPlayed = server.map { channel($0.id, number: $0.number, favourite: $0.isFavorite) }
        #expect(ids(neverPlayed) == ids(server))
        #expect(ids(server.reversed()) == ids(server))
    }
}
