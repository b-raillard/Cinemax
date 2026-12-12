import Testing
import Foundation
@testable import CinemaxKit
@testable import Cinemax

@Suite("Live TV setup: M3U probe")
struct LiveTvSetupM3UProbeTests {
    @Test func countsUniqueStreamAddresses() {
        let r = M3UProbe.read("#EXTM3U\n#EXTINF:-1,Un\nhttp://h/a\n#EXTINF:-1,Deux\nhttp://h/b\n#EXTINF:-1,Bis\nhttp://h/a\n")
        #expect(r == .init(channelCount: 2, guideAddress: nil))
    }

    @Test func readsGuideHeaderBothSpellings() {
        #expect(M3UProbe.read("#EXTM3U url-tvg=\"https://g/x.xml\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == "https://g/x.xml")
        #expect(M3UProbe.read("#EXTM3U x-tvg-url=\"https://g/y.xml.gz\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == "https://g/y.xml.gz")
    }

    @Test func guideHeaderTakesFirstWebAddress() {
        #expect(M3UProbe.read("#EXTM3U url-tvg=\"guide.xml,https://g/1.xml,https://g/2.xml\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == "https://g/1.xml")
        #expect(M3UProbe.read("#EXTM3U url-tvg=\"/config/guide.xml\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == nil)
    }

    @Test func toleratesBomCrlfAndCase() {
        #expect(M3UProbe.read("\u{FEFF}#extm3u URL-TVG=\"https://g/x.xml\"\r\n#EXTINF:-1,A\r\nhttp://h/a\r\n") == .init(channelCount: 1, guideAddress: "https://g/x.xml"))
    }

    @Test func htmlOrEmptyIsNotAList() {
        #expect(M3UProbe.read("<!DOCTYPE html><html>…") == nil)
        #expect(M3UProbe.read("") == nil)
    }

    @Test func headerlessListStillCounts() {
        #expect(M3UProbe.read("#EXTINF:-1,A\nhttp://h/a\n")?.channelCount == 1)
    }

    @Test func headerOnlyIsAnEmptyList() {
        #expect(M3UProbe.read("#EXTM3U\n") == .init(channelCount: 0, guideAddress: nil))
    }

    @Test func guideAddressAvailableAfterHeaderOnly() {
        var p = M3UProbe()
        p.feed("#EXTM3U url-tvg=\"https://g/x.xml\"")
        #expect(p.guideAddress == "https://g/x.xml")
    }
}

@Suite("Live TV setup: list verdict")
struct LiveTvSetupListVerdictTests {
    @Test func serverPathsAreNeverRequested() {
        #expect(!LiveTvListReadPolicy.mayAttempt("/config/livetv/list.m3u"))
        #expect(!LiveTvListReadPolicy.mayAttempt("C:\\tv\\list.m3u"))
        #expect(!LiveTvListReadPolicy.mayAttempt("\\\\nas\\tv\\list.m3u"))
        #expect(LiveTvListReadPolicy.mayAttempt("https://host/list.m3u"))
    }

    @Test func verdictTable() {
        var list = M3UProbe()
        ["#EXTM3U url-tvg=\"https://g/x.xml\"", "#EXTINF:-1,A", "http://h/a"].forEach { list.feed($0) }
        var html = M3UProbe()
        html.feed("<html>")
        #expect(LiveTvListReadPolicy.verdict(status: 200, probe: list, reachedEnd: true, failed: false) == .read(channels: 1, guideAddress: "https://g/x.xml"))
        #expect(LiveTvListReadPolicy.verdict(status: 200, probe: list, reachedEnd: false, failed: false) == .serverWillCheck(guideAddress: "https://g/x.xml"))
        #expect(LiveTvListReadPolicy.verdict(status: 200, probe: html, reachedEnd: true, failed: false) == .notAList)
        #expect(LiveTvListReadPolicy.verdict(status: 404, probe: html, reachedEnd: true, failed: false) == .serverWillCheck(guideAddress: nil))
        #expect(LiveTvListReadPolicy.verdict(status: 401, probe: M3UProbe(), reachedEnd: true, failed: false) == .serverWillCheck(guideAddress: nil))
        #expect(LiveTvListReadPolicy.verdict(status: nil, probe: M3UProbe(), reachedEnd: false, failed: true) == .serverWillCheck(guideAddress: nil))
        #expect(LiveTvListReadPolicy.verdict(status: 200, probe: list, reachedEnd: false, failed: true) == .serverWillCheck(guideAddress: "https://g/x.xml"))
    }

    @Test func capAndTimeoutValues() {
        #expect(LiveTvListReadPolicy.byteCap == 8_388_608)
        #expect(LiveTvListReadPolicy.timeout == 10)
    }

    @Test func readerSkipsServerPathWithoutNetwork() async {
        #expect(await LiveTvListReader().read("/config/livetv/list.m3u") == .serverWillCheck(guideAddress: nil))
    }
}
