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

    private func lineRead(_ text: String, cap: Int = 1024) -> (probe: M3UProbe, capHit: Bool) {
        var reader = LiveTvListLineReader(cap: cap)
        for byte in Array(text.utf8) where !reader.feed(byte) { break }
        let probe = reader.finish()
        return (probe, reader.capHit)
    }

    @Test func newlineFreeBodyStopsAtTheCapAndCountsNothing() {
        let result = lineRead(String(repeating: "x", count: 100), cap: 16)
        #expect(result.capHit)
        #expect(result.probe.reading == nil)
        let verdict = LiveTvListReadPolicy.verdict(status: 200, probe: result.probe, reachedEnd: !result.capHit, failed: false)
        #expect(verdict == .serverWillCheck(guideAddress: nil))
    }

    @Test func crlfReadsLikeLf() {
        let lf = "#EXTM3U\n#EXTINF:-1,A\nhttp://h/a\n#EXTINF:-1,B\nhttp://h/b\n"
        let crlf = lf.replacingOccurrences(of: "\n", with: "\r\n")
        #expect(lineRead(crlf).probe.reading == lineRead(lf).probe.reading)
        #expect(lineRead(crlf).probe.reading?.channelCount == 2)
    }

    @Test func lastLineWithoutNewlineCounts() {
        #expect(lineRead("#EXTM3U\n#EXTINF:-1,A\nhttp://h/a").probe.reading?.channelCount == 1)
    }

    @Test func listExactlyUnderTheCapReachesItsEnd() {
        let text = "#EXTM3U\n#EXTINF:-1,A\nhttp://h/a\n"
        let exact = lineRead(text, cap: text.utf8.count)
        #expect(!exact.capHit)
        #expect(exact.probe.reading?.channelCount == 1)
        #expect(lineRead(text, cap: text.utf8.count - 1).capHit)
    }

    @Test func invalidUtf8DoesNotCrash() {
        var reader = LiveTvListLineReader(cap: 64)
        for byte: UInt8 in [0xFF, 0xFE, 0x0A, 0xC3] { reader.feed(byte) }
        #expect(reader.finish().reading == nil)
    }

    @Test func capAndTimeoutValues() {
        #expect(LiveTvListReadPolicy.byteCap == 8_388_608)
        #expect(LiveTvListReadPolicy.timeout == 10)
    }

    @Test func readerSkipsServerPathWithoutNetwork() async {
        #expect(await LiveTvListReader().read("/config/livetv/list.m3u") == .serverWillCheck(guideAddress: nil))
    }
}

@Suite("Live TV setup: view model entry points")
@MainActor
struct LiveTvSetupEntryPointTests {
    private func vm() -> AdminLiveTvViewModel {
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        vm.showAddSheet = true
        vm.draftAddress = "sentinel-address"
        vm.draftName = "sentinel-name"
        vm.draftTunerCount = 7
        vm.showAddGuideSheet = true
        vm.draftGuideAddress = "sentinel-guide"
        return vm
    }

    private func draftsUntouched(_ vm: AdminLiveTvViewModel) -> Bool {
        vm.showAddSheet && vm.draftAddress == "sentinel-address" && vm.draftName == "sentinel-name"
            && vm.draftTunerCount == 7 && vm.addressProblem == nil && vm.addErrorMessage == nil
            && vm.showAddGuideSheet && vm.draftGuideAddress == "sentinel-guide"
            && vm.guideAddressProblem == nil && vm.addGuideErrorMessage == nil
    }

    @Test func addSourceByValueLeavesTheFormAlone() async {
        let api = MockAPIClient()
        let vm = vm()
        let outcome = await vm.addSource(address: "https://h/list.m3u", name: "Box", tunerCount: 3,
                                         using: api, loc: LocalizationManager())
        #expect(outcome == .added)
        #expect(api.addedLiveTvSources.count == 1)
        #expect(api.addedLiveTvSources.first?.url == "https://h/list.m3u")
        #expect(api.addedLiveTvSources.first?.name == "Box")
        #expect(api.addedLiveTvSources.first?.tunerCount == 3)
        #expect(vm.didAddSource)
        #expect(!vm.isAdding)
        #expect(draftsUntouched(vm))
    }

    @Test func addSourceUnreadableIsRefused() async {
        let api = MockAPIClient()
        api.addLiveTvSourceError = JellyfinError.liveTvSourceUnreadable
        let vm = vm()
        let loc = LocalizationManager()
        let outcome = await vm.addSource(address: "https://h/list.m3u", name: "", tunerCount: 0, using: api, loc: loc)
        #expect(outcome == .refused(message: loc.localized("admin.liveTv.add.unreadable")))
        #expect(!vm.didAddSource)
        #expect(draftsUntouched(vm))
    }

    @Test func addSourceInvalidAddressCallsNothing() async {
        let api = MockAPIClient()
        let vm = vm()
        let outcome = await vm.addSource(address: "ftp://x", name: "", tunerCount: 0, using: api, loc: LocalizationManager())
        #expect(outcome == .invalid(.unsupported))
        #expect(api.addedLiveTvSources.isEmpty)
        #expect(draftsUntouched(vm))
    }

    @Test func addGuideByValueLeavesTheFormAlone() async {
        let api = MockAPIClient()
        let vm = vm()
        let outcome = await vm.addGuide(address: "https://g/x.xml", using: api, loc: LocalizationManager())
        #expect(outcome == .added)
        #expect(api.addedLiveTvGuideURLs == ["https://g/x.xml"])
        #expect(!vm.isAddingGuide)
        #expect(draftsUntouched(vm))
    }

    @Test func addGuideInvalidAddressCallsNothing() async {
        let api = MockAPIClient()
        let vm = vm()
        let outcome = await vm.addGuide(address: "ftp://x", using: api, loc: LocalizationManager())
        #expect(outcome == .invalid(.unsupported))
        #expect(api.addedLiveTvGuideURLs.isEmpty)
        #expect(draftsUntouched(vm))
    }

    @Test func unreadableGuideIsRolledBack() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let vm = vm()
        let loc = LocalizationManager()
        let outcome = await vm.addGuide(address: "https://g/x.xml", using: api, loc: loc)
        #expect(outcome == .failed(message: loc.localized("admin.liveTv.guide.add.unreadable"), stillListed: false))
        #expect(api.removedLiveTvGuideIds.count == 1)
        #expect(draftsUntouched(vm))
    }

    @Test func unreadableGuideWhoseRollbackFailsIsStillListed() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        api.removeLiveTvGuideError = JellyfinError.liveTvGuideUnreadable
        let vm = vm()
        let loc = LocalizationManager()
        let outcome = await vm.addGuide(address: "https://g/x.xml", using: api, loc: loc)
        #expect(outcome == .failed(message: loc.localized("admin.liveTv.guide.add.unreadableStillListed"), stillListed: true))
        #expect(draftsUntouched(vm))
    }
}
