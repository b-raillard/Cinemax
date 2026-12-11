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

// MARK: - Guides

@Suite("Live TV guide channel matcher")
struct GuideChannelMatcherTests {
    private func channels(
        tuner: [(String, String, String?)], guide: [(String, String)], mapped: Set<String> = []
    ) -> LiveTvGuideChannels {
        LiveTvGuideChannels(
            tunerChannels: tuner.map { .init(id: $0.0, name: $0.1, linkedGuideChannelId: $0.2) },
            guideChannels: guide.map { .init(id: $0.0, name: $0.1) },
            mappedTunerChannelIds: mapped)
    }

    private func linked(_ tunerName: String, to guideNames: [String]) -> String? {
        let options = channels(tuner: [("t", tunerName, nil)],
                               guide: guideNames.enumerated().map { ("g\($0.offset)", $0.element) })
        return GuideChannelMatcher.links(for: options).first.flatMap { link in
            guideNames[Int(link.guideChannelId.dropFirst()) ?? 0]
        }
    }

    @Test("the owner's names match their guide's (measured cases)")
    func ownersCases() {
        #expect(linked("TF1 (1080p)", to: ["TF1"]) == "TF1")
        #expect(linked("M6 HD (1080p)", to: ["M6"]) == "M6")
        #expect(linked("1295685361 13eme Rue (1080p)", to: ["13ème rue"]) == "13ème rue")
        #expect(linked("Canal J (1080p)", to: ["Canal J"]) == "Canal J")
        #expect(linked("Cine+ Classic (1080p)", to: ["Ciné+ Classic"]) == "Ciné+ Classic")
        #expect(linked("Alerte a Malibu", to: ["TF1", "M6"]) == nil)
        #expect(linked("France 3 (1080p)", to: ["France 3 Lorraine"]) == nil)
    }

    @Test("the server's channel number: exact name first, then without one leading number")
    func leadingNumber() {
        #expect(linked("1 Banc Direct", to: ["Banc Direct (1080p)"]) == "Banc Direct (1080p)")
        #expect(linked("2 Banc Ciné", to: ["Banc Cine"]) == "Banc Cine")
        // An exact match wins over the stripped name.
        #expect(linked("20 Minutes TV", to: ["Minutes TV", "20 Minutes TV"]) == "20 Minutes TV")
        #expect(linked("20 Minutes TV", to: ["20 Minutes TV"]) == "20 Minutes TV")
        // Only a number FOLLOWED by whitespace is a prefix.
        #expect(linked("13eme Rue", to: ["eme Rue"]) == nil)
        #expect(GuideChannelMatcher.withoutLeadingNumber("1 Banc Direct") == "Banc Direct")
        #expect(GuideChannelMatcher.withoutLeadingNumber("6ter") == nil)
        #expect(GuideChannelMatcher.withoutLeadingNumber("12  ") == nil)
    }

    @Test("several server channels may share one guide channel")
    func sharedGuideChannel() {
        let options = channels(tuner: [("hd", "M6 HD (1080p)", nil), ("sd", "M6 SD", nil), ("n", "5 M6", nil)],
                               guide: [("m6.fr", "M6")])
        #expect(GuideChannelMatcher.links(for: options).map(\.guideChannelId) == ["m6.fr", "m6.fr", "m6.fr"])
    }

    @Test("normalization: digits run, brackets, diacritics, hd / sd, kept characters")
    func normalization() {
        #expect(GuideChannelMatcher.normalized("1295685361 13eme Rue (1080p)") == "13emerue")
        #expect(GuideChannelMatcher.normalized("Ciné+ Classic") == "cine+classic")
        #expect(GuideChannelMatcher.normalized("Arte [FR] HD") == "arte")
        #expect(GuideChannelMatcher.normalized("SD") == "")
        // A short number is not the server's prefix: kept (a known limit).
        #expect(GuideChannelMatcher.normalized("1 Banc Direct") == "1bancdirect")
        #expect(GuideChannelMatcher.normalized("12345 Chaîne") == "12345chaine")
    }

    @Test("never an empty name, the first of two equal names, never over a link the server holds")
    func rules() {
        let options = channels(
            tuner: [("a", "(1080p)", nil), ("b", "TF1", nil), ("c", "M6", "m6.fr"), ("d", "Arte", nil)],
            guide: [("x", "[x]"), ("tf1.fr", "TF1"), ("tf1.be", "TF1 HD"), ("m6.be", "M6"), ("arte.fr", "Arte")],
            mapped: ["d"])
        let links = GuideChannelMatcher.links(for: options)
        #expect(links == [GuideChannelMatcher.Link(tunerChannelId: "b", guideChannelId: "tf1.fr")])
        #expect(GuideChannelMatcher.alreadyLinkedCount(options) == 2)
    }
}

@Suite("Live TV guide refresh reading")
struct GuideRefreshReadingTests {
    private let before = Date(timeIntervalSince1970: 1_000)
    private let after = Date(timeIntervalSince1970: 2_000)

    @Test("idle before it ran is waiting; running; idle after a seen run or a newer end is finished")
    func phases() {
        typealias R = LiveTvGuideRefreshReading
        #expect(R.phase(isRunning: false, percent: nil, last: .init(end: before, result: .completed),
                        baselineEnd: before, sawRunning: false) == .waiting)
        #expect(R.phase(isRunning: true, percent: nil, last: .init(end: before, result: .completed),
                        baselineEnd: before, sawRunning: false) == .running(percent: nil))
        #expect(R.phase(isRunning: true, percent: 42, last: .init(end: nil, result: nil),
                        baselineEnd: nil, sawRunning: true) == .running(percent: 42))
        #expect(R.phase(isRunning: false, percent: nil, last: .init(end: after, result: .completed),
                        baselineEnd: before, sawRunning: false) == .finished(succeeded: true))
        #expect(R.phase(isRunning: false, percent: nil, last: .init(end: before, result: .failed),
                        baselineEnd: before, sawRunning: true) == .finished(succeeded: false))
        // A cancelled end is a requeue in the making (each link POST does it).
        #expect(R.phase(isRunning: false, percent: nil, last: .init(end: after, result: .cancelled),
                        baselineEnd: before, sawRunning: true) == .waiting)
    }
}

@Suite("Live TV admin guides")
@MainActor
struct AdminLiveTvGuideTests {
    private let loc = LocalizationManager()

    private func options() -> LiveTvGuideChannels {
        LiveTvGuideChannels(
            tunerChannels: [
                .init(id: "m3u_1", name: "TF1 (1080p)", linkedGuideChannelId: nil),
                .init(id: "m3u_2", name: "M6 HD (1080p)", linkedGuideChannelId: nil),
                .init(id: "m3u_3", name: "Arte", linkedGuideChannelId: "arte.fr"),
                .init(id: "m3u_4", name: "Alerte a Malibu", linkedGuideChannelId: nil)
            ],
            guideChannels: [.init(id: "tf1.fr", name: "TF1"), .init(id: "m6.fr", name: "M6"), .init(id: "arte.fr", name: "Arte")],
            mappedTunerChannelIds: [])
    }

    @Test("an add links by name, counts the server's own links, then follows the refresh to its end")
    func addLinksAndFollows() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = options()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", lastExecutionResult: TaskResult(endTimeUtc: Date(timeIntervalSince1970: 1)), state: .idle)]
        api.stubbedTaskReads = [
            TaskInfo(id: "guide", key: "RefreshGuide", state: .running),
            TaskInfo(currentProgressPercentage: 50, id: "guide", key: "RefreshGuide", state: .running),
            TaskInfo(id: "guide", key: "RefreshGuide",
                     lastExecutionResult: TaskResult(endTimeUtc: Date(timeIntervalSince1970: 2), status: .completed), state: .idle)
        ]
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        let ended = OutcomeBox()
        vm.onGuideRefreshEnded = { outcome in ended.value = outcome }

        vm.beginAddGuide()
        vm.draftGuideAddress = "guide.example.com/epg.xml"
        #expect(await vm.addGuide(using: api, loc: loc) == false)
        #expect(vm.guideAddressProblem == .unsupported)
        #expect(api.addedLiveTvGuideURLs.isEmpty)

        vm.draftGuideAddress = "  https://guide.example.com/epg.xml.gz?key=s3cret "
        #expect(await vm.addGuide(using: api, loc: loc))
        #expect(api.addedLiveTvGuideURLs == ["https://guide.example.com/epg.xml.gz?key=s3cret"])
        #expect(api.linkedGuideChannels.map(\.tunerChannelId) == ["m3u_1", "m3u_2"])
        #expect(api.linkedGuideChannels.map(\.guideChannelId) == ["tf1.fr", "m6.fr"])
        #expect(vm.guideLinkResult == .init(linked: 3, total: 4))
        #expect(vm.guides.map(\.displayAddress) == ["https://guide.example.com/epg.xml.gz"])
        #expect(!vm.showAddGuideSheet)
        #expect(!vm.isAddingGuide)
        // Idle when the add ended: started, then watched until it ran and ended.
        #expect(api.startedTaskIds == ["guide"])
        await vm.guideRefreshTask?.value
        #expect(ended.value == .completed)
        #expect(vm.guideRefresh == nil)
        #expect(vm.guideLinkResult == .init(linked: 3, total: 4))
    }

    /// The French table itself (the app's language setting is never touched).
    private func french(_ key: String) -> String {
        guard let path = Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil,
                                          forLocalization: "fr"),
              let table = NSDictionary(contentsOfFile: path) as? [String: String] else { return key }
        return table[key] ?? key
    }

    private func frenchNote(_ result: AdminLiveTvViewModel.GuideLinkResult, refreshing: Bool = false) -> String {
        AdminLiveTvViewModel.guideLinkMessage(result, refreshing: refreshing, languageCode: "fr", table: french)
    }

    @Test("the link note, in French: nothing matched, one, many, loading, failures — never « relier »")
    func linkMessage() {
        #expect(frenchNote(.init(linked: 0, total: 228))
                == "Aucune chaîne de ce guide ne correspond à vos chaînes.")
        #expect(frenchNote(.init(linked: 1, total: 228))
                == "1 chaîne sur 228 a un programme dans ce guide.")
        #expect(frenchNote(.init(linked: 93, total: 228), refreshing: true)
                == "93 chaînes sur 228 ont un programme dans ce guide. Le guide se charge, cela peut prendre plusieurs minutes.")
        #expect(frenchNote(.init(linked: 90, total: 228, failed: 3))
                == "90 chaînes sur 228 ont un programme dans ce guide. "
                + "3 chaînes n'ont pas reçu leurs programmes : « Actualiser les programmes » réessaie.")
        #expect(frenchNote(.init(linked: 90, total: 228, failed: 1))
                == "90 chaînes sur 228 ont un programme dans ce guide. "
                + "1 chaîne n'a pas reçu ses programmes : « Actualiser les programmes » réessaie.")
        // Every link refused is a failure, never « nothing matched ».
        #expect(frenchNote(.init(linked: 0, total: 228, failed: 93))
                == "Guide ajouté, mais ses programmes n'ont pas pu être associés à vos chaînes. "
                + "Réessayez avec « Actualiser les programmes ».")
        #expect(frenchNote(.init(unreadable: true, afterAdd: false))
                == "Les programmes de ce guide n'ont pas pu être associés à vos chaînes. "
                + "Réessayez avec « Actualiser les programmes ».")
        // The words « Relier les chaînes » are gone from every guide string.
        for key in ["admin.liveTv.guide.refreshProgrammes", "admin.liveTv.guide.actions.hint",
                    "admin.liveTv.guide.add.addressHint", "admin.liveTv.guide.add.linking",
                    "admin.liveTv.guide.linked", "admin.liveTv.guide.linked.one",
                    "admin.liveTv.guide.someFailed", "admin.liveTv.guide.someFailed.one",
                    "admin.liveTv.guide.linkFailed", "admin.liveTv.guide.linkFailed.added",
                    "admin.liveTv.guide.reading", "admin.liveTv.guide.coverage", "admin.liveTv.guide.coverage.one"] {
            let text = french(key)
            #expect(text != key, "\(key)")
            #expect(!text.localizedCaseInsensitiveContains("reli") && !text.localizedCaseInsensitiveContains("liaison"), "\(key)")
        }
        #expect(french("admin.liveTv.guide.refreshProgrammes") == "Actualiser les programmes")
    }

    @Test("the status line under the guides, in French: singular at 0 and 1, hidden without a guide or a channel")
    func coverageMessage() {
        func line(_ airing: Int, _ total: Int, hasGuide: Bool = true) -> String? {
            AdminLiveTvViewModel.guideCoverageMessage(
                hasGuide: hasGuide, coverage: LiveTvGuideCoverage(airing: airing, total: total),
                languageCode: "fr", table: french)
        }
        #expect(line(0, 228) == "0 chaîne sur 228 a un programme en ce moment.")
        #expect(line(1, 228) == "1 chaîne sur 228 a un programme en ce moment.")
        #expect(line(93, 228) == "93 chaînes sur 228 ont un programme en ce moment.")
        #expect(line(93, 228, hasGuide: false) == nil)
        #expect(line(0, 0) == nil)
    }

    @Test("the progress line counts from 1 and never past the total")
    func progressIsOneBased() {
        let loc = LocalizationManager()
        let format = loc.localized("admin.liveTv.guide.add.linking")
        #expect(AdminLiveTvViewModel.guideAddProgress(.linking(done: 1, total: 93), loc: loc)
                == String(format: format, 1, 93))
        #expect(AdminLiveTvViewModel.guideAddProgress(.linking(done: 0, total: 93), loc: loc)
                == String(format: format, 1, 93))
        #expect(AdminLiveTvViewModel.guideAddProgress(.linking(done: 95, total: 93), loc: loc)
                == String(format: format, 93, 93))
        #expect(AdminLiveTvViewModel.guideAddProgress(.adding, loc: loc) == nil)
        #expect(french("admin.liveTv.guide.add.linking") == "Association des programmes : %1$d sur %2$d")
    }

    @Test("an add reports link 1 of N first and N of N last")
    func addReportsOneBasedSteps() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = options()
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        let steps = StepBox()
        api.onLinkGuideChannel = { @MainActor in steps.values.append(vm.guideAddStep) }
        vm.draftGuideAddress = "/config/livetv/guide.xml"
        #expect(await vm.addGuide(using: api, loc: loc))
        #expect(steps.values == [.linking(done: 1, total: 2), .linking(done: 2, total: 2)])
    }

    @Test("a channel read that fails for another reason KEEPS the guide and says the linking failed")
    func otherFailureKeepsTheGuide() async {
        let api = MockAPIClient()
        api.guideChannelsError = URLError(.timedOut)
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        vm.beginAddGuide()
        vm.draftGuideAddress = "https://guide.example.com/huge.xml.gz"
        #expect(await vm.addGuide(using: api, loc: loc))
        #expect(api.removedLiveTvGuideIds.isEmpty)
        #expect(vm.guides.map(\.id) == ["guide-1"])
        #expect(vm.guideLinkResult == .init(unreadable: true, afterAdd: true))
        #expect(!vm.showAddGuideSheet)
        #expect(vm.addGuideErrorMessage == nil)
    }

    @Test("links the server refuses are counted as failed, not as « nothing matched »")
    func refusedLinksAreFailures() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = options()
        api.failingGuideLinkTunerIds = ["m3u_1", "m3u_2"]
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        vm.draftGuideAddress = "/config/livetv/guide.xml"
        #expect(await vm.addGuide(using: api, loc: loc))
        // Arte was already linked by the server.
        #expect(vm.guideLinkResult == .init(linked: 1, total: 4, failed: 2))
    }

    @Test("« Actualiser les programmes » reads the channels again, posts the links and starts the refresh")
    func relink() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = options()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running),
                                TaskInfo(id: "guide", key: "RefreshGuide",
                                         lastExecutionResult: TaskResult(status: .completed), state: .idle)]
        let guide = LiveTvGuide(id: "g", type: "xmltv", path: "/config/livetv/guide.xml")
        api.stubbedLiveTvGuides = [guide]
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        await vm.relinkGuide(guide, using: api)
        #expect(api.linkedGuideChannels.map(\.guideId) == ["g", "g"])
        #expect(vm.guideLinkResult == .init(linked: 3, total: 4, afterAdd: false))
        #expect(vm.relinkingGuideId == nil)
        #expect(api.startedTaskIds == ["guide"])
        await vm.guideRefreshTask?.value

        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        await vm.relinkGuide(guide, using: api)
        #expect(vm.guideLinkResult == .init(unreadable: true, afterAdd: false))
        #expect(api.removedLiveTvGuideIds.isEmpty)
        // An unreadable guide gets its note and no refresh: nothing started, nothing watched.
        #expect(api.startedTaskIds == ["guide"])
        #expect(vm.guideRefreshTask == nil)
    }

    @Test("nothing matching keeps the guide; a running refresh is not started twice")
    func noMatchKeepsTheGuide() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = LiveTvGuideChannels(
            tunerChannels: [.init(id: "m3u_1", name: "Alerte a Malibu", linkedGuideChannelId: nil)],
            guideChannels: [.init(id: "tf1.fr", name: "TF1")], mappedTunerChannelIds: [])
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide",
                                         lastExecutionResult: TaskResult(status: .completed), state: .idle)]
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        vm.draftGuideAddress = "/config/livetv/guide.xml"
        #expect(await vm.addGuide(using: api, loc: loc))
        #expect(api.linkedGuideChannels.isEmpty)
        #expect(vm.guideLinkResult == .init(linked: 0, total: 1))
        #expect(api.removedLiveTvGuideIds.isEmpty)
        #expect(api.startedTaskIds.isEmpty)
        await vm.guideRefreshTask?.value
        #expect(vm.guideLinkResult == .init(linked: 0, total: 1))
    }

    @Test("a guide the server cannot read is taken back off and the form keeps its message")
    func unreadableIsRolledBack() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        vm.beginAddGuide()
        vm.draftGuideAddress = "http://nowhere.example/epg.xml"
        #expect(await vm.addGuide(using: api, loc: loc) == false)
        #expect(api.removedLiveTvGuideIds == ["guide-1"])
        #expect(vm.guides.isEmpty)
        #expect(vm.addGuideErrorMessage == loc.localized("admin.liveTv.guide.add.unreadable"))
        #expect(vm.showAddGuideSheet)
        #expect(vm.guideLinkResult == nil)
    }

    @Test("a refresh already running is shown when the screen loads; an idle one is not watched")
    func loadResumesARunningRefresh() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)]
        api.stubbedLiveTvGuides = [LiveTvGuide(id: "g", type: "xmltv", path: "http://u:p@host/epg.xml?token=x")]
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let idle = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        await idle.load(using: api, loc: loc)
        #expect(idle.guideRefreshTask == nil)
        #expect(idle.guides.map(AdminLiveTvViewModel.guideTitle) == ["http://•••@host/epg.xml"])

        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide",
                                         lastExecutionResult: TaskResult(status: .failed), state: .idle)]
        let running = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        let ended = OutcomeBox()
        running.onGuideRefreshEnded = { outcome in ended.value = outcome }
        await running.load(using: api, loc: loc)
        await running.guideRefreshTask?.value
        #expect(ended.value == .failed)
        #expect(api.startedTaskIds.isEmpty)
    }

    @Test("a guide list that fails does not blank the sources")
    func guidesFailureKeepsSources() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)]
        api.liveTvGuidesError = MockError.genericFailure
        let vm = AdminLiveTvViewModel()
        await vm.load(using: api, loc: loc)
        #expect(vm.sources.count == 1)
        #expect(vm.errorMessage == nil)
        #expect(vm.guidesErrorMessage != nil)
    }
}

@Suite("Live TV guides linked automatically after a source change")
@MainActor
struct GuideAutoLinkTests {
    private let loc = LocalizationManager()

    private func options() -> LiveTvGuideChannels {
        LiveTvGuideChannels(
            tunerChannels: [
                .init(id: "m3u_1", name: "TF1 (1080p)", linkedGuideChannelId: nil),
                .init(id: "m3u_2", name: "M6 HD (1080p)", linkedGuideChannelId: nil),
                .init(id: "m3u_3", name: "Arte", linkedGuideChannelId: "arte.fr")
            ],
            guideChannels: [.init(id: "tf1.fr", name: "TF1"), .init(id: "m6.fr", name: "M6"), .init(id: "arte.fr", name: "Arte")],
            mappedTunerChannelIds: [])
    }

    private func source(_ id: String) -> LiveTvSource {
        LiveTvSource(id: id, kind: .m3u, url: "/\(id).m3u", friendlyName: nil, tunerCount: 0)
    }

    private func guide(_ id: String) -> LiveTvGuide {
        LiveTvGuide(id: id, type: "xmltv", path: "/config/livetv/\(id).xml")
    }

    @Test("a source add links EVERY listed guide, then starts the refresh once")
    func sourceAddLinksEveryGuide() async {
        let api = MockAPIClient()
        api.stubbedLiveTvGuides = [guide("g1"), guide("g2")]
        api.stubbedGuideChannels = options()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero, guideRefreshPollInterval: .zero)
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/new.m3u"
        #expect(await vm.add(using: api, loc: loc))
        await vm.autoLinkTask?.value
        #expect(api.guideChannelsReadIds == ["g1", "g2"])
        #expect(api.linkedGuideChannels.map(\.guideId) == ["g1", "g1", "g2", "g2"])
        #expect(vm.guideLinkResult == .init(linked: 3, total: 3, afterAdd: false))
        #expect(!vm.isGuideBusy)
        #expect(vm.relinkingGuideId == nil)
        #expect(api.startedTaskIds == ["guide"])
        await vm.guideRefreshTask?.value
    }

    @Test("a source removal links every listed guide; removing the LAST source links nothing")
    func sourceRemovalLinksEveryGuide() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [source("a"), source("b")]
        api.stubbedLiveTvGuides = [guide("g")]
        api.stubbedGuideChannels = options()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero, guideRefreshPollInterval: .zero)
        await vm.load(using: api, loc: loc)
        #expect(await vm.remove(vm.sources[0], using: api, loc: loc))
        await vm.autoLinkTask?.value
        #expect(api.removedLiveTvSourceIds == ["a"])
        #expect(api.guideChannelsReadIds == ["g"])
        #expect(vm.guideLinkResult == .init(linked: 3, total: 3, afterAdd: false))

        // No source left: nothing to link, nothing read.
        #expect(await vm.remove(vm.sources[0], using: api, loc: loc))
        await vm.autoLinkTask?.value
        #expect(api.guideChannelsReadIds == ["g"])
    }

    @Test("opening the screen (or pulling to refresh) never reads the mapping options")
    func loadNeverLinks() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [source("a")]
        api.stubbedLiveTvGuides = [guide("g")]
        api.stubbedGuideChannels = options()
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        await vm.load(using: api, loc: loc)
        await vm.load(using: api, loc: loc)
        #expect(vm.autoLinkTask == nil)
        #expect(api.guideChannelsReadIds.isEmpty)
        #expect(api.linkedGuideChannels.isEmpty)
        #expect(vm.guideLinkResult == nil)
    }

    @Test("a linking that fails after a source change leaves the change in place and says so")
    func failureKeepsTheSourceChange() async {
        for error: Error in [URLError(.timedOut), JellyfinError.liveTvGuideUnreadable] {
            let api = MockAPIClient()
            api.stubbedLiveTvSources = [source("a"), source("b")]
            api.stubbedLiveTvGuides = [guide("g")]
            api.guideChannelsError = error
            api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
            let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero, guideRefreshPollInterval: .zero)
            await vm.load(using: api, loc: loc)

            vm.beginAdd()
            vm.draftAddress = "/config/livetv/new.m3u"
            #expect(await vm.add(using: api, loc: loc), "\(error)")
            await vm.autoLinkTask?.value
            #expect(vm.sources.count == 3, "\(error)")
            // No guide read: no refresh started for it, like the manual run.
            #expect(api.startedTaskIds.isEmpty, "\(error)")
            #expect(vm.guideLinkResult == .init(unreadable: true, afterAdd: false), "\(error)")
            #expect(vm.guideLinkResult.map { AdminLiveTvViewModel.guideLinkMessage($0, refreshing: false, loc: loc) }
                    == loc.localized("admin.liveTv.guide.linkFailed"))

            #expect(await vm.remove(vm.sources[0], using: api, loc: loc), "\(error)")
            await vm.autoLinkTask?.value
            #expect(api.removedLiveTvSourceIds == ["a"], "\(error)")
            // Only the removal's own start.
            #expect(api.startedTaskIds == ["guide"], "\(error)")
            #expect(!vm.sources.map(\.id).contains("a"), "\(error)")
            // Never undone, never the guide taken off.
            #expect(api.removedLiveTvGuideIds.isEmpty, "\(error)")
            #expect(vm.guides.map(\.id) == ["g"], "\(error)")
            #expect(vm.guideLinkResult == .init(unreadable: true, afterAdd: false), "\(error)")
            #expect(!vm.isGuideBusy)
        }
    }

    @Test("a session change during the automatic run stops it silently: no further POST, no note")
    func sessionChangeStopsTheRun() async {
        let api = MockAPIClient()
        api.stubbedLiveTvGuides = [guide("g")]
        api.stubbedGuideChannels = options()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero, guideRefreshPollInterval: .zero)
        let session = AutoLinkSessionBox()
        vm.currentSession = { session.value }
        api.onLinkGuideChannel = { @MainActor in session.value = "s1|u2" }   // another account signs in
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/new.m3u"
        #expect(await vm.add(using: api, loc: loc))
        await vm.autoLinkTask?.value
        #expect(api.linkedGuideChannels.count == 1)
        #expect(vm.guideLinkResult == nil)
        #expect(api.startedTaskIds.isEmpty)
        #expect(!vm.isGuideBusy)
    }

    @Test("several guides, one note: a failed linking stays visible over a later success")
    func failureWinsTheNote() {
        typealias Result = AdminLiveTvViewModel.GuideLinkResult
        let success = Result(linked: 3, total: 3, afterAdd: false)
        let unreadable = Result(unreadable: true, afterAdd: false)
        let refused = Result(linked: 0, total: 3, failed: 2, afterAdd: false)
        #expect(AdminLiveTvViewModel.reportedResult(nil, then: success) == success)
        #expect(AdminLiveTvViewModel.reportedResult(unreadable, then: success) == unreadable)
        #expect(AdminLiveTvViewModel.reportedResult(refused, then: success) == refused)
        #expect(AdminLiveTvViewModel.reportedResult(success, then: unreadable) == unreadable)
        // A partial failure stays visible; a later « nothing matched » never hides a success.
        let partial = Result(linked: 2, total: 3, failed: 1, afterAdd: false)
        let noMatch = Result(linked: 0, total: 3, afterAdd: false)
        #expect(AdminLiveTvViewModel.reportedResult(partial, then: success) == partial)
        #expect(AdminLiveTvViewModel.reportedResult(success, then: partial) == partial)
        #expect(AdminLiveTvViewModel.reportedResult(success, then: noMatch) == success)
        #expect(AdminLiveTvViewModel.reportedResult(noMatch, then: success) == success)
    }

    /// Awaits the automatic run to its end, a restarted or deferred one included.
    private func drain(_ vm: AdminLiveTvViewModel) async {
        while let task = vm.autoLinkTask {
            await task.value
            if vm.autoLinkTask == task { return }
        }
    }

    /// A view model on one source and the given guides, loaded, with a session box.
    private func loaded(_ api: MockAPIClient, guides: [String], session: AutoLinkSessionBox? = nil) async -> AdminLiveTvViewModel {
        api.stubbedLiveTvSources = [source("a")]
        api.stubbedLiveTvGuides = guides.map(guide)
        api.stubbedGuideChannels = options()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero, guideRefreshPollInterval: .zero)
        if let session { vm.currentSession = { session.value } }
        await vm.load(using: api, loc: loc)
        return vm
    }

    @Test("the session is read when the source change is made: a switch before the run starts drops it")
    func sessionCapturedAtCallTime() async {
        let api = MockAPIClient()
        let session = AutoLinkSessionBox()
        let vm = await loaded(api, guides: ["g"], session: session)
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/new.m3u"
        #expect(await vm.add(using: api, loc: loc))
        session.value = "s2|u2"                       // another account, before the run got going
        await vm.autoLinkTask?.value
        #expect(api.guideChannelsReadIds.isEmpty)
        #expect(api.linkedGuideChannels.isEmpty)
        #expect(vm.guideLinkResult == nil)

        // Deferred behind a guide add, then a switch: dropped when it would start.
        session.value = "s1|u1"
        let addToken = vm.guideLinker.beginGuideAdd()
        vm.linkGuidesAfterSourceChange(using: api)
        await vm.autoLinkTask?.value                  // parked: an add is in flight
        session.value = "s2|u2"
        vm.guideLinker.endGuideAdd(addToken)          // the pending run starts… and is dropped
        await vm.autoLinkTask?.value
        #expect(api.guideChannelsReadIds.isEmpty)
        #expect(!vm.isGuideBusy)
    }

    @Test("a second source change mid-run cancels the first and runs once after it: one refresh start")
    func secondChangeCancelsAndRestarts() async {
        let api = MockAPIClient()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let vm = await loaded(api, guides: ["g"])
        let fired = AutoLinkFlag()
        api.onLinkGuideChannel = { @MainActor in
            guard !fired.value else { return }
            fired.value = true
            vm.linkGuidesAfterSourceChange(using: api)   // the second change, during the first POST
        }
        vm.linkGuidesAfterSourceChange(using: api)
        await drain(vm)
        #expect(api.guideChannelsReadIds == ["g", "g"])
        // The first run stopped after the POST in flight; the second posted both.
        #expect(api.linkedGuideChannels.map(\.tunerChannelId) == ["m3u_1", "m3u_1", "m3u_2"])
        #expect(api.startedTaskIds == ["guide"])
        #expect(vm.guideLinkResult == .init(linked: 3, total: 3, afterAdd: false))
        await vm.guideRefreshTask?.value
    }

    @Test("a source change during a guide add, or during « Actualiser les programmes », runs once that ends")
    func deferredBehindAGuideOperation() async {
        // Behind a guide add.
        let api = MockAPIClient()
        let vm = await loaded(api, guides: ["g0"])
        let fired = AutoLinkFlag()
        api.onLinkGuideChannel = { @MainActor in
            guard !fired.value else { return }
            fired.value = true
            vm.linkGuidesAfterSourceChange(using: api)
        }
        vm.beginAddGuide()
        vm.draftGuideAddress = "/config/livetv/new.xml"
        #expect(await vm.addGuide(using: api, loc: loc))
        await drain(vm)
        #expect(api.guideChannelsReadIds == ["guide-1", "g0"])
        #expect(!vm.isGuideBusy)

        // Behind a manual run.
        let manualAPI = MockAPIClient()
        let manual = await loaded(manualAPI, guides: ["g1", "g2"])
        let manualFired = AutoLinkFlag()
        manualAPI.onLinkGuideChannel = { @MainActor in
            guard !manualFired.value else { return }
            manualFired.value = true
            manual.linkGuidesAfterSourceChange(using: manualAPI)
        }
        await manual.relinkGuide(guide("g1"), using: manualAPI)
        await drain(manual)
        #expect(manualAPI.guideChannelsReadIds == ["g1", "g1", "g2"])
        #expect(!manual.isGuideBusy)
    }

    @Test("a guide removed while it is linked gives no note and starts no refresh; the store is re-read")
    func guideRemovedMidRun() async {
        let api = MockAPIClient()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let vm = await loaded(api, guides: ["g"])
        let ended = OutcomeBox()
        vm.onGuideRefreshEnded = { outcome in ended.value = outcome }
        api.onLinkGuideChannel = { @MainActor in api.stubbedLiveTvGuides = [] }   // removed on the web
        vm.linkGuidesAfterSourceChange(using: api)
        await vm.autoLinkTask?.value
        #expect(vm.guideLinkResult == nil)
        #expect(api.startedTaskIds.isEmpty)
        #expect(ended.value == .notSeen)
    }

    @Test("nothing posted (every channel already linked): no refresh started, the store re-read at once")
    func nothingPostedStartsNoRefresh() async {
        let api = MockAPIClient()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let vm = await loaded(api, guides: ["g"])
        api.stubbedGuideChannels = LiveTvGuideChannels(
            tunerChannels: [.init(id: "m3u_3", name: "Arte", linkedGuideChannelId: "arte.fr")],
            guideChannels: [.init(id: "arte.fr", name: "Arte")], mappedTunerChannelIds: [])
        let ended = OutcomeBox()
        vm.onGuideRefreshEnded = { outcome in ended.value = outcome }
        vm.linkGuidesAfterSourceChange(using: api)
        await vm.autoLinkTask?.value
        #expect(api.linkedGuideChannels.isEmpty)
        #expect(api.startedTaskIds.isEmpty)
        #expect(vm.guideRefreshTask == nil)
        #expect(ended.value == .notSeen)                   // the status line's re-read
        #expect(vm.guideLinkResult == .init(linked: 1, total: 1, afterAdd: false))

        // The same for « Actualiser les programmes ».
        ended.value = nil
        await vm.relinkGuide(guide("g"), using: api)
        #expect(api.startedTaskIds.isEmpty)
        #expect(ended.value == .notSeen)
    }

    @Test("one guide unreadable, one linked: exactly one refresh start, and the failure stays in the note")
    func mixedGuidesStartOnce() async {
        let api = MockAPIClient()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let vm = await loaded(api, guides: ["g1", "g2"])
        api.unreadableGuideIds = ["g1"]
        vm.linkGuidesAfterSourceChange(using: api)
        await vm.autoLinkTask?.value
        #expect(api.guideChannelsReadIds == ["g1", "g2"])
        #expect(api.linkedGuideChannels.map(\.guideId) == ["g2", "g2"])
        #expect(api.startedTaskIds == ["guide"])
        #expect(vm.guideLinkResult == .init(unreadable: true, afterAdd: false))
        await vm.guideRefreshTask?.value
    }

    @Test("a run started by an earlier visit keeps a new screen busy and shows its note there")
    func runOutlivesTheScreen() async {
        let api = MockAPIClient()
        let store = LiveTvStore()
        let first = await loaded(api, guides: ["g"])
        first.guideLinker = store.guideLinker
        let second = AdminLiveTvViewModel()
        second.guideLinker = store.guideLinker
        let seen = AutoLinkFlag()
        api.onLinkGuideChannel = { @MainActor in seen.value = second.isGuideBusy }
        first.linkGuidesAfterSourceChange(using: api)
        await first.autoLinkTask?.value
        #expect(seen.value)                                        // busy on the screen shown again
        #expect(second.guideLinkResult == .init(linked: 3, total: 3, afterAdd: false))
        // A sign-out drops it whole.
        store.reset()
        #expect(second.guideLinkResult == nil)
        #expect(!second.isGuideBusy)
    }

    @Test("a guide add that outlives its session writes no note and leaves the new session's busy flag alone")
    func guideAddAcrossAReset() async {
        let api = MockAPIClient()
        let store = LiveTvStore()
        let vm = await loaded(api, guides: [])
        vm.guideLinker = store.guideLinker
        let newSessionAdd = TokenBox()
        api.onLinkGuideChannel = { @MainActor in
            guard newSessionAdd.value == nil else { return }
            store.reset()                                                   // account switch mid-add
            newSessionAdd.value = store.guideLinker.beginGuideAdd()        // the new session's own add
        }
        vm.beginAddGuide()
        vm.draftGuideAddress = "/config/livetv/guide.xml"
        #expect(await vm.addGuide(using: api, loc: loc))
        #expect(store.guideLinker.result == nil)                 // no note in the new session
        #expect(store.guideLinker.isGuideAddInFlight)            // its add still holds the flag
        if let token = newSessionAdd.value { store.guideLinker.endGuideAdd(token) }
        #expect(!store.guideLinker.isGuideAddInFlight)
    }

    @Test("the status line hides without a source, before the store's channel list catches up")
    func coverageNeedsASource() async {
        let api = MockAPIClient()
        let vm = await loaded(api, guides: ["g"])
        #expect(vm.showsGuideCoverage)
        #expect(await vm.remove(vm.sources[0], using: api, loc: loc))
        #expect(!vm.showsGuideCoverage)
    }
}

@MainActor
private final class AutoLinkSessionBox {
    var value: String? = "s1|u1"
}

@MainActor
private final class AutoLinkFlag {
    var value = false
}

@MainActor
private final class TokenBox {
    var value: Int?
}

@Suite("Live TV guide payloads")
struct LiveTvGuidePayloadTests {
    /// `GET /LiveTv/ChannelMappingOptions?providerId=` as jf-bench (10.11.0)
    /// answered it on 10/12, plus one explicit mapping and one id-less entry.
    @Test("mapping options: the server's own link, an explicit mapping, id-less entries dropped")
    func mappingOptions() throws {
        let json = #"""
        {"TunerChannels":[
          {"Name":"1 Banc Direct","ProviderChannelName":"Banc Direct","ProviderChannelId":"banc.direct",
           "Id":"m3u_b59059d832006be906755e3c69d49014613ccbf54698d133c19ff402e9674642"},
          {"Name":"2 Banc Ciné","Id":"m3u_b59059d832006be906755e3c69d49014d8d2f65f1b29814ca867845ec4c081ba"},
          {"Name":"3 Sans id"}],
         "ProviderChannels":[{"Name":"Banc Direct","Id":"banc.direct"},{"Name":"Banc Ciné","Id":"banc.cine"},{"Name":"x"}],
         "Mappings":[{"Name":"m3u_b59059d832006be906755e3c69d49014d8d2f65f1b29814ca867845ec4c081ba","Value":"banc.cine"}],
         "ProviderName":"XmlTV"}
        """#
        let dto = try JSONDecoder().decode(ChannelMappingOptionsDto.self, from: Data(json.utf8))
        let options = LiveTvGuideChannels(options: dto)
        #expect(options.tunerChannels.map(\.name) == ["1 Banc Direct", "2 Banc Ciné"])
        #expect(options.tunerChannels.first?.linkedGuideChannelId == "banc.direct")
        #expect(options.guideChannels.map(\.id) == ["banc.direct", "banc.cine"])
        #expect(options.mappedTunerChannelIds == ["m3u_b59059d832006be906755e3c69d49014d8d2f65f1b29814ca867845ec4c081ba"])
        // Both already fed by the server: nothing is posted.
        #expect(GuideChannelMatcher.links(for: options).isEmpty)
        #expect(GuideChannelMatcher.alreadyLinkedCount(options) == 2)
    }

    @Test("the livetv configuration yields the guides' id, type and path only, whatever the tuners hold")
    func configuration() throws {
        let json = #"""
        {"TunerHosts":[{"Id":5}],
         "ListingProviders":[
          {"Id":"8a924c26220a463cb56f86e49870734c","Type":"xmltv","Path":"/config/livetv/guide.xml",
           "EnabledTuners":[],"EnableAllTuners":true,"ChannelMappings":[]},
          {"Id":"sd","Type":"SchedulesDirect","Username":"bob","Password":"s3cret"},
          {"Type":"xmltv","Path":"/no-id.xml"}]}
        """#
        let guides = try LiveTvGuide.list(fromLiveTvConfiguration: Data(json.utf8))
        #expect(guides == [
            LiveTvGuide(id: "8a924c26220a463cb56f86e49870734c", type: "xmltv", path: "/config/livetv/guide.xml"),
            LiveTvGuide(id: "sd", type: "SchedulesDirect", path: "")
        ])
        #expect(AdminLiveTvViewModel.guideTitle(guides[1]) == "SchedulesDirect")
    }
}

@Suite("Live TV admin guide refresh without a guide")
@MainActor
struct AdminLiveTvNoGuideRefreshTests {
    @Test("a source add runs the guide task on a server with no guide: no guide line, a silent end")
    func sourceAddWithoutGuide() async {
        let api = MockAPIClient()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide",
                                         lastExecutionResult: TaskResult(status: .completed), state: .idle)]
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        let ended = OutcomeBox()
        vm.onGuideRefreshEnded = { outcome in ended.value = outcome }
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/test.m3u"
        #expect(await vm.add(using: api, loc: LocalizationManager()))
        #expect(!vm.showsGuideRefresh)
        await vm.guideRefreshTask?.value
        #expect(ended.value == .notSeen)
    }

    @Test("a guide removal's refresh ends — caches dropped — even once the screen's view model is gone")
    func watchOutlivesTheScreen() async {
        let api = MockAPIClient()
        api.stubbedLiveTvGuides = [LiveTvGuide(id: "g", type: "xmltv", path: "/config/livetv/guide.xml")]
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running),
                                TaskInfo(id: "guide", key: "RefreshGuide",
                                         lastExecutionResult: TaskResult(status: .completed), state: .idle)]
        let monitor = LiveTvGuideRefreshMonitor(pollInterval: .zero)
        let ended = OutcomeBox()
        var screen: AdminLiveTvViewModel? = AdminLiveTvViewModel()
        screen?.guideMonitor = monitor
        screen?.onGuideRefreshEnded = { outcome in ended.value = outcome }
        #expect(await screen?.removeGuide(api.stubbedLiveTvGuides[0], using: api, loc: LocalizationManager()) == true)
        let watch = monitor.task
        screen = nil                                      // the admin screen left mid-refresh
        await watch?.value
        // The last guide is gone: nothing is announced, but the end ran.
        #expect(ended.value == .notSeen)
        #expect(!monitor.isWatching)
    }

    @Test("a screen shown again joins the watch in progress instead of starting a second one")
    func secondScreenJoinsTheWatch() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)]
        api.stubbedLiveTvGuides = [LiveTvGuide(id: "g", type: "xmltv", path: "/g.xml")]
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        let monitor = LiveTvGuideRefreshMonitor(pollInterval: .seconds(3600))
        let first = AdminLiveTvViewModel()
        first.guideMonitor = monitor
        await first.load(using: api, loc: LocalizationManager())
        let watch = monitor.task
        #expect(watch != nil)
        let second = AdminLiveTvViewModel()
        second.guideMonitor = monitor
        await second.load(using: api, loc: LocalizationManager())
        await second.followGuideRefresh(.start, using: api)
        #expect(monitor.task == watch)
        #expect(api.startedTaskIds.isEmpty)
        watch?.cancel()
    }
}

@Suite("Live TV guide refresh watch and the session")
@MainActor
struct GuideRefreshSessionTests {
    private func running() -> TaskInfo { TaskInfo(id: "guide", key: "RefreshGuide", state: .running) }

    @Test("a reset (sign-out, account or server switch) drops the watch: no further read, no end")
    func resetDropsTheWatch() async {
        let api = MockAPIClient()
        api.stubbedTaskReads = [running(),
                                TaskInfo(id: "guide", key: "RefreshGuide",
                                         lastExecutionResult: TaskResult(status: .completed), state: .idle)]
        let store = LiveTvStore()
        let ended = OutcomeBox()
        store.guideRefresh.watch(.init(taskId: "guide", baselineEnd: nil, sawRunning: true, announces: true,
                                       session: "s1|u1"),
                                 using: api, onEnded: { outcome in ended.value = outcome })
        let watch = store.guideRefresh.task
        store.reset()
        let readsAtReset = api.scheduledTaskReadCount
        await watch?.value
        #expect(api.scheduledTaskReadCount == readsAtReset)
        #expect(ended.value == nil)
        #expect(!store.guideRefresh.isWatching)
        #expect(store.guideRefresh.phase == nil)

        // A watch after the reset is a fresh one, not a join of the old.
        store.guideRefresh.watch(.init(taskId: "guide", baselineEnd: nil, sawRunning: false, announces: false,
                                       session: "s2|u2"),
                                 using: api, onEnded: nil)
        #expect(store.guideRefresh.task != nil)
        #expect(store.guideRefresh.task != watch)
        #expect(store.guideRefresh.phase == .waiting)
        store.reset()
    }

    @Test("the watch stops by itself, silently, once the session it started in is gone")
    func sessionChangeStopsTheWatch() async {
        let api = MockAPIClient()
        api.stubbedTaskReads = [running()]
        let monitor = LiveTvGuideRefreshMonitor(pollInterval: .zero)
        let session = SessionBox()
        let ended = OutcomeBox()
        monitor.watch(.init(taskId: "guide", baselineEnd: nil, sawRunning: true, announces: true, session: "s1|u1"),
                      using: api, currentSession: { session.value }, onEnded: { outcome in ended.value = outcome })
        let watch = monitor.task
        session.value = "s1|u2"                          // another account signed in
        await watch?.value
        #expect(ended.value == nil)
        #expect(!monitor.isWatching)
    }

    @Test("the same task in another session is a new watch, never a join")
    func anotherSessionDoesNotJoin() {
        let api = MockAPIClient()
        api.stubbedTaskReads = [running()]
        let monitor = LiveTvGuideRefreshMonitor(pollInterval: .seconds(3600))
        monitor.watch(.init(taskId: "guide", baselineEnd: nil, sawRunning: true, announces: true, session: "a|1"),
                      using: api, onEnded: nil)
        let first = monitor.task
        monitor.watch(.init(taskId: "guide", baselineEnd: nil, sawRunning: true, announces: true, session: "b|1"),
                      using: api, onEnded: nil)
        #expect(monitor.task != first)
        monitor.cancel()
        #expect(!monitor.isWatching)
    }
}

@Suite("Live TV guide add: the server's verdict and the closed form")
@MainActor
struct GuideAddVerdictTests {
    private let loc = LocalizationManager()

    /// jf-bench 10.11.0, 10/12: an address that refuses → 500 in 20 ms; one
    /// that never answers → 500 after the server's 100 s. The server ANSWERED.
    @Test("an HTTP error from the mapping-options read is the server's verdict: unreadable (401 excepted)")
    func statusClassifier() {
        var notified = 0
        func unreadable(_ error: Error) -> Bool {
            if case JellyfinError.liveTvGuideUnreadable = error { true } else { false }
        }
        for status in [500, 404, 400] {
            #expect(unreadable(JellyfinAPIClient.guideChannelsError(status: status) { _ in notified += 1 }), "\(status)")
        }
        // A proxy giving up (Cloudflare 524, nginx 504) is no verdict: never « unreadable ».
        for status in [524, 504, 502, 503, 408, 429, 520, 530, 418] {
            #expect(!unreadable(JellyfinAPIClient.guideChannelsError(status: status) { _ in notified += 1 }), "\(status)")
        }
        #expect(notified == 0)
        let unauthorized = JellyfinAPIClient.guideChannelsError(status: 401) { _ in notified += 1 }
        #expect({ if case JellyfinError.unauthorized = unauthorized { true } else { false } }())
        #expect(notified == 1)
        // Longer than the server's own 100 s read of an address that hangs.
        #expect(JellyfinAPIClient.guideChannelsTimeout > 100)
    }

    @Test("the server answered with an error: the guide is removed and NO refresh is started or watched")
    func serverVerdictRollsBackWithoutRefresh() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinAPIClient.guideChannelsError(status: 500) { _ in }
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        vm.beginAddGuide()
        vm.draftGuideAddress = "http://10.255.255.1/x.xml"
        #expect(await vm.addGuide(using: api, loc: loc) == false)
        #expect(api.removedLiveTvGuideIds == ["guide-1"])
        #expect(vm.guides.isEmpty)
        #expect(vm.guideRefreshTask == nil)
        #expect(api.startedTaskIds.isEmpty)
        #expect(vm.guideLinkResult == nil)
    }

    @Test("the rollback's own removal fails: the form says the guide is STILL listed")
    func failedRollbackSaysStillListed() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinAPIClient.guideChannelsError(status: 500) { _ in }
        api.removeLiveTvGuideError = MockError.genericFailure
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        vm.draftGuideAddress = "http://10.255.255.1/x.xml"
        #expect(await vm.addGuide(using: api, loc: loc) == false)
        #expect(vm.guides.map(\.id) == ["guide-1"])
        #expect(vm.addGuideErrorMessage == loc.localized("admin.liveTv.guide.add.unreadableStillListed"))
    }

    @Test("no verdict (no answer, or a proxy's 524 / 504): the guide is kept, « added but not linked »")
    func noAnswerKeepsTheGuide() async {
        let proxyErrors: [Error] = [524, 504].map { JellyfinAPIClient.guideChannelsError(status: $0) { _ in } }
        let clientErrors: [Error] = [URLError(.networkConnectionLost), URLError(.cancelled), URLError(.timedOut)]
        for error in proxyErrors + clientErrors {
            let api = MockAPIClient()
            api.guideChannelsError = error
            let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
            vm.draftGuideAddress = "/config/livetv/guide.xml"
            #expect(await vm.addGuide(using: api, loc: loc), "\(error)")
            #expect(api.removedLiveTvGuideIds.isEmpty)
            #expect(vm.guideLinkResult == .init(unreadable: true, afterAdd: true))
        }
    }

    @Test("a form closed while its add runs gets EVERY outcome as a toast")
    func closedFormToastsEveryOutcome() async {
        // Success, the form closed mid-add (« Annuler » during the links).
        let api = MockAPIClient()
        api.stubbedGuideChannels = LiveTvGuideChannels(
            tunerChannels: [.init(id: "m3u_1", name: "TF1 (1080p)", linkedGuideChannelId: nil)],
            guideChannels: [.init(id: "tf1.fr", name: "TF1")], mappedTunerChannelIds: [])
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        api.onLinkGuideChannel = { @MainActor in vm.closeAddGuideForm() }
        vm.beginAddGuide()
        vm.draftGuideAddress = "/config/livetv/guide.xml"
        let ok = await vm.addGuide(using: api, loc: loc)
        #expect(ok)
        #expect(vm.addGuideFormClosedEarly)
        let toasts = ToastCenter()
        AdminLiveTvViewModel.announceGuideAdd(ok: ok, viewModel: vm, toasts: toasts, loc: loc)
        #expect(toasts.current?.level == .success)
        #expect(toasts.current?.title == loc.localized("admin.liveTv.guide.added"))
        #expect(toasts.current?.message == AdminLiveTvViewModel.guideLinkMessage(.init(linked: 1, total: 1),
                                                                                 refreshing: false, loc: loc))

        // « Added but not linked » is an error toast, never silent.
        vm.guideLinkResult = .init(unreadable: true, afterAdd: true)
        AdminLiveTvViewModel.announceGuideAdd(ok: true, viewModel: vm, toasts: toasts, loc: loc)
        #expect(toasts.current?.level == .error)
        #expect(toasts.current?.title == loc.localized("admin.liveTv.guide.linkFailed.added"))

        // A failed add: its error.
        vm.addGuideErrorMessage = loc.localized("admin.liveTv.guide.add.unreadable")
        AdminLiveTvViewModel.announceGuideAdd(ok: false, viewModel: vm, toasts: toasts, loc: loc)
        #expect(toasts.current?.level == .error)
        #expect(toasts.current?.title == loc.localized("admin.liveTv.guide.add.unreadable"))
        toasts.dismiss()

        // A form left open is not marked: its outcome shows in the form / list.
        vm.beginAddGuide()
        #expect(!vm.addGuideFormClosedEarly)
    }
}

@MainActor
private final class SessionBox {
    var value: String? = "s1|u1"
}

/// Collects the refresh's outcome from the view model's closure.
@MainActor
private final class OutcomeBox {
    var value: AdminLiveTvViewModel.GuideRefreshOutcome?
}

/// Collects the add's progress, one value per link POST.
@MainActor
private final class StepBox {
    var values: [AdminLiveTvViewModel.GuideAddStep?] = []
}
