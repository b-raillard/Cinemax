import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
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
