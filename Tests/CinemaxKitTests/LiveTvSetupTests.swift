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
