import Testing
import Foundation
import JellyfinAPI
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

    /// Jellyfin's own rule (`M3uParser`, 10.11 and 12.x): an address makes a
    /// channel only after a `#EXTINF:` with text, one address per entry, and
    /// only a stream address. Bare addresses made « 2 chaînes trouvées » on a
    /// list the server read as EMPTY (bench, 16/12).
    @Test func onlyEntriesTheServerKeepsAreCounted() {
        #expect(M3UProbe.read("#EXTM3U\nhttp://h/a\nhttp://h/b\n") == .init(channelCount: 0, guideAddress: nil))
        #expect(M3UProbe.read("#EXTM3U\n#EXTINF\nhttp://h/a\n")?.channelCount == 0)          // no colon
        #expect(M3UProbe.read("#EXTM3U\n#EXTINF:  \nhttp://h/a\n")?.channelCount == 0)       // nothing after it
        #expect(M3UProbe.read("#EXTINF:-1,A\n#EXTINF:\nhttp://h/a\n")?.channelCount == 0)    // an empty one disarms
        #expect(M3UProbe.read("#EXTINF:-1,A\n#EXTVLCOPT:x=y\nhttp://h/a\n")?.channelCount == 1)
        #expect(M3UProbe.read("#EXTINF:-1,A\nhttp://h/a\nhttp://h/b\n")?.channelCount == 1) // one address per entry
        #expect(M3UProbe.read("#EXTINF:-1,A\n/srv/tv/a.ts\n#EXTINF:-1,B\nudp://@239.0.0.1:1234\n#EXTINF:-1,C\nRTSP://cam/1\n")?
            .channelCount == 2)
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
        #expect(LiveTvListReadPolicy.verdict(status: 200, probe: html, reachedEnd: true, failed: false) == .serverWillCheck(guideAddress: nil))
        // Owner 12/12: a 200 that is not a list (HTML, empty) no longer blocks the step.
        #expect(LiveTvListReadPolicy.verdict(status: 200, probe: M3UProbe(), reachedEnd: true, failed: false) == .serverWillCheck(guideAddress: nil))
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
        #expect(outcome == .added(id: api.createdLiveTvSourceIds.first))
        #expect(api.createdLiveTvSourceIds.count == 1)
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

@Suite("Live TV setup: flow")
struct LiveTvSetupFlowTests {
    @Test func happyPathReachesDoneComplete() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.read(channels: 12, guideAddress: nil))
        #expect(flow.step == .guide)
        flow.guideChosen(.address)
        #expect(flow.step == .summary)
        flow.sourceWasAdded()
        flow.finished(.complete)
        #expect(flow.step == .done)
        #expect(flow.result == .complete)
    }

    @Test func serverWillCheckAdvances() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.serverWillCheck(guideAddress: nil))
        #expect(flow.step == .guide)
    }

    @Test func verdictGuideAddressPrefillsButNeverOverwrites() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.read(channels: 3, guideAddress: "https://g/x.xml"))
        #expect(flow.guideAddress == "https://g/x.xml")
        #expect(flow.guideWasFoundInList)

        var typed = LiveTvSetupFlow()
        typed.guideAddress = "https://mine/y.xml"
        typed.channelsChecked(.read(channels: 3, guideAddress: "https://g/x.xml"))
        #expect(typed.guideAddress == "https://mine/y.xml")
    }

    @Test func backIsLockedOnceTheSourceWasAdded() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.read(channels: 1, guideAddress: nil))
        #expect(flow.canGoBack)
        flow.sourceWasAdded()
        #expect(!flow.canGoBack)
        flow.back()
        #expect(flow.step == .guide)
        flow.guideChosen(.address)
        #expect(flow.canGoBack)
        flow.back()
        #expect(flow.step == .guide)
    }

    @Test func backWalksTheStepsWhenNothingWasAdded() {
        var flow = LiveTvSetupFlow()
        flow.back()
        #expect(flow.step == .channels)
        #expect(!flow.canGoBack)
        flow.channelsChecked(.read(channels: 1, guideAddress: nil))
        flow.guideChosen(.none)
        flow.back()
        #expect(flow.step == .guide)
        flow.back()
        #expect(flow.step == .channels)
    }

    @Test func pendingWorkFollowsTheSource() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.read(channels: 1, guideAddress: nil))
        flow.guideChosen(.address)
        #expect(flow.pendingWork == (true, true))
        flow.sourceWasAdded()
        #expect(flow.pendingWork == (false, true))
        flow.finished(.complete)
        #expect(flow.pendingWork == (false, false))
    }

    @Test func guideFailedStaysOnSummary() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.read(channels: 1, guideAddress: nil))
        flow.guideChosen(.address)
        flow.finished(.guideFailed(message: "x"))
        #expect(flow.step == .summary)
        flow.finished(.guideStillListed(message: "y"))
        #expect(flow.step == .done)
    }

    @Test func refusedSourceReturnsToChannels() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.read(channels: 1, guideAddress: nil))
        flow.guideChosen(.none)
        flow.sourceWasRefused()
        #expect(flow.step == .channels)
        #expect(flow.verdict == nil)
        #expect(!flow.sourceAdded)
    }

    @Test func summaryMasksCredentials() {
        var flow = LiveTvSetupFlow()
        flow.address = "http://u:p@host/get.php?username=a&password=b"
        flow.guideAddress = "http://u:p@host/xmltv.php?username=a&password=b"
        for line in [flow.summaryAddress(), flow.summaryGuideAddress() ?? ""] {
            #expect(!line.contains("p@"))
            #expect(!line.contains("password"))
            #expect(!line.contains("username"))
            #expect(!line.contains("?"))
            #expect(line.contains("host"))
        }
        flow.guideChoice = .none
        #expect(flow.summaryGuideAddress() == nil)
    }
}

private struct FixedListReader: LiveTvListReading {
    let verdict: LiveTvListVerdict
    func read(_ validatedAddress: String) async -> LiveTvListVerdict { verdict }
}

private struct GatedListReader: LiveTvListReading {
    let verdict: LiveTvListVerdict
    let latch: TestLatch
    func read(_ validatedAddress: String) async -> LiveTvListVerdict {
        await latch.wait()
        return verdict
    }
}

@Suite("Live TV setup: model")
@MainActor
struct LiveTvSetupModelTests {
    private let loc = LocalizationManager()

    private func model(_ verdict: LiveTvListVerdict = .read(channels: 5, guideAddress: nil)) -> LiveTvSetupModel {
        LiveTvSetupModel(reader: FixedListReader(verdict: verdict))
    }

    /// Typed, checked, on the guide step.
    private func onGuide(_ model: LiveTvSetupModel) async {
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
    }

    private func onSummary(_ model: LiveTvSetupModel, guide: String = "https://g/x.xml") async {
        await onGuide(model)
        model.setGuideAddress(guide)
        model.chooseGuide(.address)
    }

    @Test func invalidAddressSetsProblemAndStays() {
        let model = model()
        model.setAddress("ftp://x")
        model.continueFromChannels(loc: loc)
        #expect(model.addressProblem == .unsupported)
        #expect(model.flow.step == .channels)
        #expect(!model.isChecking)
        model.setAddress("ftp://y")
        #expect(model.addressProblem == nil)
    }

    @Test func checkedListAdvancesToGuide() async {
        let model = model(.serverWillCheck(guideAddress: nil))
        await onGuide(model)
        #expect(model.flow.step == .guide)
        #expect(!model.isChecking)
    }

    @Test func aReadBodyThatIsNotAListNoLongerBlocksStepOne() async {
        // Owner 12/12: the verdict of such a body is `.serverWillCheck`; the step advances, no error.
        let model = model(.serverWillCheck(guideAddress: nil))
        await onGuide(model)
        #expect(model.flow.step == .guide)
        #expect(model.listError == nil)
        #expect(model.flow.verdict == .serverWillCheck(guideAddress: nil))
    }

    @Test func cancelledCheckNeitherAdvancesNorWritesAnError() async {
        let latch = TestLatch()
        let model = LiveTvSetupModel(reader: GatedListReader(verdict: .read(channels: 1, guideAddress: nil), latch: latch))
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        #expect(model.isChecking)
        model.back()
        #expect(!model.isChecking)
        latch.open()
        await model.checkTask?.value
        #expect(model.flow.step == .channels)
        #expect(!model.isChecking)
        #expect(model.listError == nil)
    }

    @Test func cancelAlsoStopsTheCheck() async {
        let latch = TestLatch()
        let model = LiveTvSetupModel(reader: GatedListReader(verdict: .read(channels: 1, guideAddress: nil), latch: latch))
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        model.cancel()
        latch.open()
        await model.checkTask?.value
        #expect(model.flow.step == .channels)
        #expect(!model.isChecking)
    }

    @Test func guideAddressIsValidatedOnChoice() async {
        let model = model()
        await onGuide(model)
        model.setGuideAddress("nope")
        model.chooseGuide(.address)
        #expect(model.guideAddressProblem == .unsupported)
        #expect(model.flow.step == .guide)
        model.setGuideAddress("https://g/x.xml")
        #expect(model.guideAddressProblem == nil)
        model.chooseGuide(.address)
        #expect(model.flow.step == .summary)
    }

    @Test func guideFailsThenIsFixedAndAddedAgain() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let model = model()
        await onSummary(model)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.result == .guideFailed(message: loc.localized("admin.liveTv.guide.add.unreadable")))
        #expect(model.flow.step == .summary)
        #expect(model.flow.sourceAdded)

        model.back()
        #expect(model.flow.step == .guide)
        model.setGuideAddress("https://g/fixed.xml")
        model.chooseGuide(.address)
        api.guideChannelsError = nil
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.result == .complete)
        #expect(model.flow.step == .done)
        #expect(api.addedLiveTvSources.count == 1)
        #expect(api.addedLiveTvGuideURLs.count == 2)
        #expect(!model.isAdding)
    }

    @Test func stillListedGuideEndsTheFlowAndNothingRunsAgain() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        api.removeLiveTvGuideError = JellyfinError.liveTvGuideUnreadable
        let model = model()
        await onSummary(model)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.result == .guideStillListed(message: loc.localized("admin.liveTv.guide.add.unreadableStillListed")))
        #expect(model.flow.step == .done)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(api.addedLiveTvSources.count == 1)
        #expect(api.addedLiveTvGuideURLs.count == 1)
    }

    @Test func refusedSourceReturnsToChannelsWithAnError() async {
        let api = MockAPIClient()
        api.addLiveTvSourceError = JellyfinError.liveTvSourceUnreadable
        let model = model()
        await onSummary(model)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.step == .channels)
        #expect(model.listError == loc.localized("admin.liveTv.add.unreadable"))
        #expect(!model.flow.sourceAdded)
        #expect(api.addedLiveTvGuideURLs.isEmpty)
    }

    @Test func withoutGuideMakesNoGuideCall() async {
        let api = MockAPIClient()
        let model = model()
        await onGuide(model)
        model.chooseGuide(.none)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.result == .channelsOnly)
        #expect(model.flow.step == .done)
        #expect(api.addedLiveTvGuideURLs.isEmpty)
        #expect(api.addedLiveTvSources.count == 1)
    }

    @Test func continueWithoutGuideAfterAFailedGuide() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let model = model()
        await onSummary(model)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        model.continueWithoutGuide()
        #expect(model.flow.result == .channelsOnly)
        #expect(model.flow.step == .done)
    }

    @Test func sourceFieldsAreLockedOnceAdded() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let model = model()
        await onSummary(model)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        model.setAddress("https://other/list.m3u")
        model.setName("Other")
        model.setTunerCount(9)
        #expect(model.flow.address == "https://h/list.m3u")
        #expect(model.flow.name.isEmpty)
        #expect(model.flow.tunerCount == 0)
    }

    @Test func nothingMovesWhileTheAddRuns() async {
        let api = MockAPIClient()
        let sourceGate = TestLatch()
        let guideGate = TestLatch()
        api.addLiveTvSourceGate = sourceGate
        api.addLiveTvGuideGate = guideGate
        let model = model()
        await onSummary(model)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        let run = Task { await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc) }
        #expect(await eventually { api.addedLiveTvSources.count == 1 })
        #expect(model.isAdding)
        // Every mutator is ignored while the source call is suspended.
        model.back()
        model.setGuideAddress("https://other/z.xml")
        model.setAddress("https://other/list.m3u")
        model.chooseGuide(.none)
        model.continueWithoutGuide()
        model.continueFromChannels(loc: loc)
        #expect(model.flow.step == .summary)
        #expect(model.flow.guideChoice == .address)
        #expect(model.flow.address == "https://h/list.m3u")
        sourceGate.open()
        #expect(await eventually { api.addedLiveTvGuideURLs.count == 1 })
        model.back()
        #expect(model.flow.step == .summary)
        guideGate.open()
        await run.value
        #expect(api.addedLiveTvGuideURLs == ["https://g/x.xml"])
        #expect(model.flow.result == .complete)
        #expect(model.flow.step == .done)
        #expect(!model.isAdding)
    }

    @Test func aRetryStartsWithoutTheStaleResultOrErrors() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let model = model()
        await onSummary(model)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.result != nil)
        let gate = TestLatch()
        api.addLiveTvGuideGate = gate
        api.guideChannelsError = nil
        let run = Task { await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc) }
        #expect(await eventually { api.addedLiveTvGuideURLs.count == 2 })
        #expect(model.flow.result == nil)
        gate.open()
        await run.value
        #expect(model.flow.result == .complete)
    }

    @Test func aSourceTheServerCalledInvalidReturnsToChannels() async {
        // Reachable through the public API: the address is editable on the
        // guide step, after the channels step validated it.
        let api = MockAPIClient()
        let model = model()
        await onGuide(model)
        model.setAddress("ftp://nope")
        model.setGuideAddress("https://g/x.xml")
        model.chooseGuide(.address)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.step == .channels)
        #expect(model.addressProblem == .unsupported)
        #expect(api.addedLiveTvSources.isEmpty)
    }

    @Test func aGuideTheServerCalledInvalidReturnsToTheGuideStep() async {
        let api = MockAPIClient()
        let model = model()
        await onSummary(model)
        model.setGuideAddress("ftp://nope")
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.step == .guide)
        #expect(model.guideAddressProblem == .unsupported)
        #expect(model.flow.result == nil)
        #expect(api.addedLiveTvGuideURLs.isEmpty)
        #expect(api.addedLiveTvSources.count == 1)
    }
}

@Suite("Live TV setup: texts")
@MainActor
struct LiveTvSetupTextsTests {
    static let keys = [
        "admin.liveTv.setup.start", "admin.liveTv.setup.step",
        "admin.liveTv.setup.channels.title", "admin.liveTv.setup.channels.body",
        "admin.liveTv.setup.channels.body.tv", "admin.liveTv.setup.paste",
        "admin.liveTv.setup.continue", "admin.liveTv.setup.checking",
        "admin.liveTv.setup.found", "admin.liveTv.setup.found.one",
        "admin.liveTv.setup.serverWillCheck",
        "admin.liveTv.setup.advanced", "admin.liveTv.setup.guide.title",
        "admin.liveTv.setup.guide.body", "admin.liveTv.setup.guide.found",
        "admin.liveTv.setup.guide.none", "admin.liveTv.setup.summary.title",
        "admin.liveTv.setup.summary.noGuide", "admin.liveTv.setup.addAll",
        "admin.liveTv.setup.addGuideOnly", "admin.liveTv.setup.adding",
        "admin.liveTv.setup.partial.title", "admin.liveTv.setup.partial.continue",
        "admin.liveTv.setup.done.title", "admin.liveTv.setup.done.body",
        "admin.liveTv.setup.done.close",
        "admin.liveTv.setup.checkingChannels", "admin.liveTv.setup.noChannels",
        "admin.liveTv.setup.noChannels.title", "admin.liveTv.setup.noChannels.stillListed",
    ]

    @Test func everyKeyResolvesInEveryLanguage() {
        for language in AppLanguage.supported {
            let bundle = Bundle.localizedBundle(for: language)
            for key in Self.keys {
                #expect(bundle.localizedString(forKey: key, value: nil, table: nil) != key, "\(language): \(key)")
            }
        }
    }

    /// « 0 chaîne trouvée » / « 1 chaîne trouvée »: French puts 0 and 1 in the
    /// singular. Read from the fr table with the app's one rule, never by
    /// switching the app language (a write to `UserDefaults.standard`).
    @Test func frenchCountIsSingularAtZeroAndOne() throws {
        let bundle = Bundle.localizedBundle(for: "fr")
        func found(_ count: Int) -> String {
            let key = LocalizationManager.usesSingular(count, languageCode: "fr")
                ? "admin.liveTv.setup.found.one" : "admin.liveTv.setup.found"
            return String(format: bundle.localizedString(forKey: key, value: nil, table: nil), count)
        }
        #expect(found(1).contains("1 chaîne trouvée"))
        #expect(found(0).contains("0 chaîne trouvée"))
        #expect(found(2) == "2 chaînes trouvées")
    }

    @Test func beginSetupOnlyWhenNothingIsConfigured() async {
        let api = MockAPIClient()
        let loc = LocalizationManager()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        // Still loading: not « nothing configured » yet.
        vm.beginSetup()
        #expect(!vm.showSetupAssistant)
        await vm.load(using: api, loc: loc)
        vm.isAdding = true
        vm.beginSetup()
        #expect(!vm.showSetupAssistant)
        vm.isAdding = false
        vm.beginSetup()
        #expect(vm.showSetupAssistant)

        let configured = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        api.stubbedLiveTvSources = [LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)]
        await configured.load(using: api, loc: loc)
        configured.beginSetup()
        #expect(!configured.showSetupAssistant)
    }

    /// Back from a partial result, a new guide choice drops the stale
    /// `.guideFailed`: the summary shows « Ajouter le guide », not the partial block.
    @Test func reChoosingTheGuideClearsAFailedResult() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.serverWillCheck(guideAddress: nil))
        flow.guideChosen(.address)
        flow.sourceWasAdded()
        flow.finished(.guideFailed(message: "x"))
        flow.back()
        #expect(flow.step == .guide)
        flow.guideChosen(.address)
        #expect(flow.step == .summary)
        #expect(flow.result == nil)
        #expect(flow.pendingWork == (addSource: false, addGuide: true))
    }

    /// The summary's main button: « Tout ajouter », « Ajouter le guide » once the
    /// list is on the server, « Continuer sans guide » when nothing is left to add.
    @Test func summaryButtonFollowsThePendingWork() {
        let loc = LocalizationManager()
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.serverWillCheck(guideAddress: nil))
        flow.guideChosen(.address)
        #expect(LiveTvSetupFlow.summaryButtonKey(flow.pendingWork) == "admin.liveTv.setup.addAll")
        flow.sourceWasAdded()
        #expect(LiveTvSetupFlow.summaryButtonKey(flow.pendingWork) == "admin.liveTv.setup.addGuideOnly")
        flow.back()
        flow.guideChosen(.none)
        #expect(LiveTvSetupFlow.summaryButtonKey(flow.pendingWork) == "admin.liveTv.setup.partial.continue")
        #expect(loc.localized("admin.liveTv.setup.partial.continue") != "admin.liveTv.setup.partial.continue")
    }

    /// The header « Étape n sur 3 »; none on the done page.
    @Test func stepNumbers() {
        #expect(LiveTvSetupFlow.Step.channels.number == 1)
        #expect(LiveTvSetupFlow.Step.guide.number == 2)
        #expect(LiveTvSetupFlow.Step.summary.number == 3)
        #expect(LiveTvSetupFlow.Step.done.number == nil)
    }
}

@Suite("Live TV setup: leaving the sheet")
@MainActor
struct LiveTvSetupDismissTests {
    /// Same rule as the sibling forms: a swipe never throws away what was
    /// typed, nor leaves an add running — and the done page always closes.
    @Test func swipeIsRefusedOnceTypedOrWhileAdding() {
        var flow = LiveTvSetupFlow()
        #expect(!flow.refusesSwipeDismiss(isAdding: false))
        #expect(flow.refusesSwipeDismiss(isAdding: true))
        flow.address = "/config/livetv/a.m3u"
        #expect(flow.refusesSwipeDismiss(isAdding: false))
        flow.address = ""
        flow.name = "Box"
        #expect(flow.refusesSwipeDismiss(isAdding: false))
        flow.name = ""
        flow.guideAddress = "/g.xml"
        #expect(flow.refusesSwipeDismiss(isAdding: false))
        flow.channelsChecked(.serverWillCheck(guideAddress: nil))
        flow.guideChosen(.address)
        flow.sourceWasAdded()
        flow.finished(.complete)
        #expect(flow.step == .done)
        #expect(!flow.refusesSwipeDismiss(isAdding: false))
    }

    /// English follows the area's American « program » (`admin.liveTv.guide.*`).
    @Test func englishSaysProgram() {
        let en = Bundle.localizedBundle(for: "en")
        for key in LiveTvSetupTextsTests.keys {
            let value = en.localizedString(forKey: key, value: nil, table: nil)
            #expect(!value.lowercased().contains("programme"), "\(key): \(value)")
        }
    }
}

@Suite("Live TV setup: tvOS pages")
struct LiveTvSetupTVBackTests {
    /// Menu on the Apple TV assistant: never while an add runs, one step back
    /// where the flow allows it, otherwise the assistant closes.
    @Test func menuFollowsTheStep() {
        #expect(LiveTvSetupTVBack.action(step: .summary, canGoBack: true, isAdding: true) == .ignore)
        #expect(LiveTvSetupTVBack.action(step: .guide, canGoBack: false, isAdding: true) == .ignore)
        #expect(LiveTvSetupTVBack.action(step: .channels, canGoBack: false, isAdding: false) == .closeAssistant)
        #expect(LiveTvSetupTVBack.action(step: .done, canGoBack: false, isAdding: false) == .closeAssistant)
        #expect(LiveTvSetupTVBack.action(step: .summary, canGoBack: true, isAdding: false) == .stepBack)
        #expect(LiveTvSetupTVBack.action(step: .guide, canGoBack: true, isAdding: false) == .stepBack)
        // The list is on the server: the channels step is locked, Menu closes.
        #expect(LiveTvSetupTVBack.action(step: .guide, canGoBack: false, isAdding: false) == .closeAssistant)
    }

    /// The table read against a real flow, step by step.
    @Test func menuOnARealFlow() {
        var flow = LiveTvSetupFlow()
        func action(adding: Bool = false) -> LiveTvSetupTVBack.Action {
            LiveTvSetupTVBack.action(step: flow.step, canGoBack: flow.canGoBack, isAdding: adding)
        }
        #expect(action() == .closeAssistant)
        flow.channelsChecked(.serverWillCheck(guideAddress: nil))
        #expect(action() == .stepBack)
        flow.guideChosen(.address)
        #expect(action() == .stepBack)
        #expect(action(adding: true) == .ignore)
        flow.sourceWasAdded()
        flow.finished(.guideFailed(message: "x"))
        #expect(action() == .stepBack)
        flow.back()
        #expect(flow.step == .guide)
        #expect(action() == .closeAssistant)
        flow.guideChosen(.none)
        flow.finished(.channelsOnly)
        #expect(action() == .closeAssistant)
    }

    #if os(tvOS)
    /// The assistant is a level of the sources page: its fallback parent is
    /// the list, and an account change closes it like the other pages.
    @Test @MainActor func setupPageClosesLikeTheOthers() {
        #expect(LiveTvSourcesTVPage.Page.setup.parent == .list)
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = .liveTV
        nav.liveTvSourcesPage = .setup
        nav.closeAccountScopedPages()
        #expect(nav.liveTvSourcesPage == nil)
        nav.liveTvSourcesPage = .setup
        nav.closeSubPages()
        #expect(nav.liveTvSourcesPage == nil)
    }

    /// Menu and the « ‹ TV en direct » row share ONE entry: the assistant's
    /// own decision while it holds the slot, the parent page otherwise.
    @Test @MainActor func backGoesThroughTheAssistantWhileItIsOpen() {
        let nav = SettingsNavCoordinator()
        nav.liveTvSourcesPage = .add
        nav.liveTvSourcesBack()
        #expect(nav.liveTvSourcesPage == .list)
        nav.liveTvSourcesBack()
        #expect(nav.liveTvSourcesPage == nil)

        var steps = 0
        let token = UUID()
        nav.liveTvSourcesPage = .setup
        nav.setLiveTvSetupBack(token) { steps += 1 }
        nav.liveTvSourcesBack()
        #expect(steps == 1)
        #expect(nav.liveTvSourcesPage == .setup)

        // An outgoing view's token never clears a newer view's slot.
        nav.clearLiveTvSetupBack(UUID())
        nav.liveTvSourcesBack()
        #expect(steps == 2)

        // No assistant on screen: the parent, the list.
        nav.clearLiveTvSetupBack(token)
        nav.liveTvSourcesBack()
        #expect(steps == 2)
        #expect(nav.liveTvSourcesPage == .list)
    }
    #endif
}

@Suite("Live TV setup: tvOS fix round 1")
@MainActor
struct LiveTvSetupTVFixTests {
    private let loc = LocalizationManager()

    /// The back decision applied to a REAL model: a step back through
    /// `model.back()`, the close through the closure, nothing mid-add.
    @Test func performDrivesTheModel() async {
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .serverWillCheck(guideAddress: nil)))
        var closes = 0
        LiveTvSetupTVBack.perform(on: model) { closes += 1 }
        #expect(closes == 1)
        #expect(model.flow.step == .channels)

        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        #expect(model.flow.step == .guide)
        model.setGuideAddress("https://g/x.xml")
        model.chooseGuide(.address)
        #expect(model.flow.step == .summary)
        LiveTvSetupTVBack.perform(on: model) { closes += 1 }
        #expect(model.flow.step == .guide)
        LiveTvSetupTVBack.perform(on: model) { closes += 1 }
        #expect(model.flow.step == .channels)
        #expect(closes == 1)
    }

    @Test func performIgnoresMenuDuringTheAdd() async {
        let api = MockAPIClient()
        let gate = TestLatch()
        api.addLiveTvSourceGate = gate
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .serverWillCheck(guideAddress: nil)))
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        model.chooseGuide(.none)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        let run = Task { await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc) }
        #expect(await eventually { api.addedLiveTvSources.count == 1 })
        var closes = 0
        LiveTvSetupTVBack.perform(on: model) { closes += 1 }
        #expect(closes == 0)
        #expect(model.flow.step == .summary)
        gate.open()
        await run.value
        #expect(model.flow.step == .done)
        LiveTvSetupTVBack.perform(on: model) { closes += 1 }
        #expect(closes == 1)
    }

    /// The tvOS bar is rebuilt only when the selected tab's index moves
    /// (UIKit reuses its controllers by position).
    @Test func barRebuildsOnlyWhenTheSelectedIndexMoves() {
        let five = ["home", "movies", "tvShows", "search", "settings"]
        let six = ["home", "movies", "tvShows", "livetv", "search", "settings"]
        // Inserted before the selected tab: it moves.
        #expect(MenuTabPolicy.selectedIndexMoved(old: five, new: six, selected: "settings"))
        // Accueil selected, « TV » arriving after launch: it does not move.
        #expect(!MenuTabPolicy.selectedIndexMoved(old: five, new: six, selected: "home"))
        // Appended after the selected tab: it does not move.
        #expect(!MenuTabPolicy.selectedIndexMoved(old: five, new: five + ["extra"], selected: "settings"))
        // Nothing changed.
        #expect(!MenuTabPolicy.selectedIndexMoved(old: six, new: six, selected: "livetv"))
        // A tab removed before the selected one: it moves.
        #expect(MenuTabPolicy.selectedIndexMoved(old: six, new: five, selected: "settings"))
        // The selected tab removed: the selection falls back to Accueil, which stays.
        #expect(!MenuTabPolicy.selectedIndexMoved(old: six, new: five, selected: "livetv"))
        // … unless Accueil itself moved (or is gone and the first tab moved).
        #expect(MenuTabPolicy.selectedIndexMoved(old: ["a", "home", "x"], new: ["home", "b"], selected: "x"))
        #expect(MenuTabPolicy.selectedIndexMoved(old: ["a", "b", "x"], new: ["b", "c"], selected: "x"))
    }

    #if os(tvOS)
    @Test func theBarIsHeldOnlyByTheReplayOrTheAssistant() {
        #expect(!SettingsNavCoordinator.holdsTabBar(replayingWhatsNew: false, liveTvSourcesPage: nil))
        #expect(!SettingsNavCoordinator.holdsTabBar(replayingWhatsNew: false, liveTvSourcesPage: .list))
        #expect(!SettingsNavCoordinator.holdsTabBar(replayingWhatsNew: false, liveTvSourcesPage: .add))
        #expect(!SettingsNavCoordinator.holdsTabBar(replayingWhatsNew: false, liveTvSourcesPage: .addGuide))
        #expect(SettingsNavCoordinator.holdsTabBar(replayingWhatsNew: false, liveTvSourcesPage: .setup))
        #expect(SettingsNavCoordinator.holdsTabBar(replayingWhatsNew: true, liveTvSourcesPage: nil))
    }

    /// A bar rebuilt while Réglages is open gives the focus back to the row
    /// that had it, never to one the person had left for the bar.
    @Test func aRebuiltBarOwesTheFocusToTheRowThatHadIt() {
        let nav = SettingsNavCoordinator()
        nav.rowDidFocus(.switchAccount)
        nav.rowDidFocus(nil)
        #expect(nav.rowOwedFocus == nil)
        // « TV » leaves the bar at the switch, and comes back: two rebuilds.
        nav.barWasRebuilt(focusWasInBar: false)
        nav.barWasRebuilt(focusWasInBar: false)
        #expect(nav.rowOwedFocus == .switchAccount)
        // Paid: nothing moves the focus later.
        nav.rowDidFocus(.switchAccount)
        #expect(nav.rowOwedFocus == nil)
        nav.barWasRebuilt(focusWasInBar: true)
        #expect(nav.rowOwedFocus == nil)
    }

    /// An account change / sign-out (`AppNavigation`'s handlers call
    /// `closeAccountScopedPages`) releases the hold of an open assistant.
    @Test func anAccountChangeReleasesTheHold() {
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = .liveTV
        nav.liveTvSourcesPage = .setup
        #expect(nav.holdsTabBar)
        nav.closeAccountScopedPages()
        #expect(!nav.holdsTabBar)
    }

    /// A back slot left behind (the assistant gone without clearing it) is
    /// never run once the page is not the assistant.
    @Test func aLeftoverBackSlotIsIgnoredOffTheAssistant() {
        let nav = SettingsNavCoordinator()
        var runs = 0
        nav.setLiveTvSetupBack(UUID()) { runs += 1 }
        nav.liveTvSourcesPage = .add
        nav.liveTvSourcesBack()
        #expect(runs == 0)
        #expect(nav.liveTvSourcesPage == .list)
        nav.liveTvSourcesBack()
        #expect(runs == 0)
        #expect(nav.liveTvSourcesPage == nil)
    }
    #endif
}

/// « Configurer » on the « TV » tab's empty state: the route lands in
/// Réglages → « TV en direct » with ONE pending flag, which the sources
/// screen takes once, after its first load, and turns into the assistant
/// only while nothing is configured and the account may manage.
@Suite("Live TV setup: Configure route")
@MainActor
struct LiveTvSetupConfigureRouteTests {
    /// The route only reads `AppState` to ask for the Réglages tab.
    private func makeApp() -> AppState {
        let app = AppState(apiClient: MockAPIClient(), keychain: MockKeychain())
        app.settingsDefaults = .isolatedForTesting()
        return app
    }

    @Test func theAssistantOpensOnlyWhenAllThreeHold() {
        for pending in [false, true] {
            for isEmpty in [false, true] {
                for canManage in [false, true] {
                    let opens = LiveTvSetupArrival.opensAssistant(pending: pending, isEmpty: isEmpty, canManage: canManage)
                    #expect(opens == (pending && isEmpty && canManage), "\(pending) \(isEmpty) \(canManage)")
                }
            }
        }
    }

    @Test func configureLeavesTheFlagPending() {
        let app = makeApp()
        let nav = SettingsNavCoordinator()
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        #expect(nav.pendingLiveTvSetup)
        #expect(nav.selectedCategory == .liveTV)
        #expect(app.pendingDeepLinkTabId == MenuEntry.settingsID)
        #if os(tvOS)
        // On to the sources list — the assistant is the sources page's own
        // decision after its load, and the flag alone never holds the bar.
        #expect(nav.liveTvSourcesPage == .list)
        #expect(!nav.holdsTabBar)
        #endif
    }

    /// Consumed exactly once, whatever the sources screen then decides.
    @Test func theFlagIsTakenOnce() {
        let app = makeApp()
        let nav = SettingsNavCoordinator()
        #expect(!nav.takePendingLiveTvSetup())
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        #expect(nav.takePendingLiveTvSetup())
        #expect(!nav.pendingLiveTvSetup)
        #expect(!nav.takePendingLiveTvSetup())
    }

    /// Another account, a sign-out, or a route elsewhere: the request is gone.
    @Test func anAccountChangeOrAnotherRouteDropsTheFlag() {
        let app = makeApp()
        let nav = SettingsNavCoordinator()
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        nav.closeAccountScopedPages()
        #expect(!nav.pendingLiveTvSetup)
        #if os(tvOS)
        #expect(nav.liveTvSourcesPage == nil)
        #endif

        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        nav.closeSubPages()
        #expect(!nav.pendingLiveTvSetup)
    }
}

/// Fix round 1 of task 7: `AdminLiveTvViewModel.load` is latest-wins and a
/// cancelled load writes nothing; « Configurer »'s request is always taken
/// or dropped (`LiveTvSetupArrival.decision`, `categoryDidChange`).
@Suite("Live TV setup: one load at a time")
@MainActor
struct LiveTvSetupOneLoadTests {
    private let loc = LocalizationManager()

    private func source() -> LiveTvSource {
        LiveTvSource(id: "s1", kind: .m3u, url: "/config/livetv/test.m3u", friendlyName: "Banc", tunerCount: 0)
    }

    /// The Apple TV churn: two runs overlap, the FIRST fails. Its error never
    /// lands, `isLoading` stays true until the second ends, the second's
    /// list is what shows.
    @Test func anOlderFailingLoadNeverWritesOverANewerOne() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [source()]
        let first = TestLatch()
        let second = TestLatch()
        api.liveTvSourcesGates = [0: first, 1: second]
        api.liveTvSourcesErrors = [0: URLError(.timedOut)]
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)

        let run1 = Task { await vm.load(using: api, loc: loc) }
        #expect(await eventually { api.liveTvSourcesCallCount == 1 })
        let run2 = Task { await vm.load(using: api, loc: loc) }
        #expect(await eventually { api.liveTvSourcesCallCount == 2 })

        first.open()
        await run1.value
        #expect(vm.isLoading)
        #expect(vm.errorMessage == nil)
        #expect(vm.sources.isEmpty)

        second.open()
        await run2.value
        #expect(!vm.isLoading)
        #expect(vm.isLoaded)
        #expect(vm.errorMessage == nil)
        #expect(vm.sources == [source()])
        #expect(!vm.isEmpty)
    }

    /// A cancelled run — its request answered -999, or answered at all —
    /// writes no list and no error; on a model that never finished a read
    /// it KEEPS the loader (« Aucune source / Configurer la TV » is never
    /// drawn over a server nobody has read), and the request is not decided
    /// on it. A cancelled reload after a finished read: `aCancelledReloadStopsTheLoader`.
    @Test(arguments: [true, false])
    func aCancelledLoadWritesNothing(requestCancelled: Bool) async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [source()]
        let gate = TestLatch()
        api.liveTvSourcesGates = [0: gate]
        if requestCancelled { api.liveTvSourcesErrors = [0: URLError(.cancelled)] }
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)

        let run = Task { await vm.load(using: api, loc: loc) }
        #expect(await eventually { api.liveTvSourcesCallCount == 1 })
        run.cancel()
        gate.open()
        await run.value
        #expect(vm.errorMessage == nil)
        #expect(vm.sources.isEmpty)
        #expect(vm.isLoading)
        #expect(!vm.isEmpty)
        #expect(!vm.isLoaded)
        let decision = LiveTvSetupArrival.decision(.init(
            pending: true, isLoading: !vm.isLoaded, isCancelled: false,
            isEmpty: vm.isEmpty, canManage: true, isFree: true))
        #expect(decision == .leave)
    }

    @Test func cancellationIsRecognised() {
        #expect(AdminLiveTvViewModel.isCancellation(CancellationError()))
        #expect(AdminLiveTvViewModel.isCancellation(URLError(.cancelled)))
        #expect(!AdminLiveTvViewModel.isCancellation(URLError(.timedOut)))
    }

    /// Taken by the first run that finds it with no load running and that
    /// was not cancelled — whatever comes of it.
    @Test func theRequestIsTakenOrLeft() {
        func decide(pending: Bool = true, loading: Bool = false, cancelled: Bool = false,
                    empty: Bool = true, manage: Bool = true, free: Bool = true) -> LiveTvSetupArrival.Decision {
            LiveTvSetupArrival.decision(.init(pending: pending, isLoading: loading, isCancelled: cancelled,
                                              isEmpty: empty, canManage: manage, isFree: free))
        }
        #expect(decide() == .takeAndOpen)
        #expect(decide(pending: false) == .leave)
        #expect(decide(loading: true) == .leave)
        #expect(decide(cancelled: true) == .leave)
        // Taken, nothing opens: configured (or a load error), no right, a
        // form or another sheet already up.
        #expect(decide(empty: false) == .take)
        #expect(decide(manage: false) == .take)
        #expect(decide(free: false) == .take)
    }

    /// Owner's ruling (12/12): iOS « Gérer le guide » shares the route, so it
    /// carries the request too — channels being configured, the request is
    /// taken and the user stays on the sources list.
    @Test func manageGuideLandsOnTheSourcesList() {
        let app = AppState(apiClient: MockAPIClient(), keychain: MockKeychain())
        app.settingsDefaults = .isolatedForTesting()
        let nav = SettingsNavCoordinator()
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        let decision = LiveTvSetupArrival.decision(.init(
            pending: nav.pendingLiveTvSetup, isLoading: false, isCancelled: false,
            isEmpty: false, canManage: true, isFree: true))
        #expect(decision == .take)
    }

    /// A « Configurer » that finds the sources screen already up reads again
    /// before deciding: a server set up since the earlier (empty) load leaves
    /// the user on the list (seen 12/12 on the Apple TV: the stale model
    /// opened the assistant over a configured server).
    @Test func aRequestOnAnOpenScreenIsDecidedOnAFreshRead() async {
        let api = MockAPIClient()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await vm.load(using: api, loc: loc)
        #expect(vm.isEmpty)
        api.stubbedLiveTvSources = [source()]
        await vm.load(using: api, loc: loc)
        let decision = LiveTvSetupArrival.decision(.init(
            pending: true, isLoading: !vm.isLoaded, isCancelled: false,
            isEmpty: vm.isEmpty, canManage: true, isFree: true))
        #expect(decision == .take)
    }

    /// Another category (or none) drops the request; « TV en direct » keeps it.
    @Test func leavingTheCategoryDropsTheRequest() {
        let app = AppState(apiClient: MockAPIClient(), keychain: MockKeychain())
        app.settingsDefaults = .isolatedForTesting()
        let nav = SettingsNavCoordinator()
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        nav.categoryDidChange(to: .liveTV)
        #expect(nav.pendingLiveTvSetup)
        nav.categoryDidChange(to: .appearance)
        #expect(!nav.pendingLiveTvSetup)
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        nav.categoryDidChange(to: nil)
        #expect(!nav.pendingLiveTvSetup)
    }
}

/// The final whole-lot review's fixes (12/12): the Menu-during-first-load
/// request, lone-CR lists, the done page left through the bar, the cold-launch
/// bar seed, the session between the two adds, a guide header read before a
/// drop, a stale « Trouvé dans la liste », a never-loaded model's loader.
@Suite("Live TV setup: final review fixes")
@MainActor
struct LiveTvSetupFinalReviewTests {
    private let loc = LocalizationManager()

    private func lineRead(_ text: String) -> (probe: M3UProbe, capHit: Bool) {
        var reader = LiveTvListLineReader(cap: 1024)
        for byte in Array(text.utf8) where !reader.feed(byte) { break }
        let probe = reader.finish()
        return (probe, reader.capHit)
    }

    /// Classic Mac line ends (a lone CR) read exactly like LF: same count,
    /// same guide address — not one line starting with `#EXTM3U`.
    @Test func loneCarriageReturnReadsLikeLineFeed() {
        let lf = "#EXTM3U url-tvg=\"https://g/x.xml\"\n#EXTINF:-1,A\nhttp://h/a\n#EXTINF:-1,B\nhttp://h/b\n"
        let cr = lf.replacingOccurrences(of: "\n", with: "\r")
        let crlf = lf.replacingOccurrences(of: "\n", with: "\r\n")
        let expected = M3UProbe.Reading(channelCount: 2, guideAddress: "https://g/x.xml")
        #expect(lineRead(lf).probe.reading == expected)
        #expect(lineRead(cr).probe.reading == expected)
        #expect(lineRead(crlf).probe.reading == expected)
    }

    /// A read that drops mid-stream keeps the guide header it already read
    /// (complete lines only: a half-read line is never parsed).
    @Test func aDropMidReadKeepsTheGuideHeaderAlreadyRead() {
        var reader = LiveTvListLineReader(cap: 1024)
        for byte in Array("#EXTM3U url-tvg=\"https://g/x.xml\"\n#EXTINF:-1,A\nhttp://h/a\n#EXTIN".utf8) { reader.feed(byte) }
        let soFar = reader.readSoFar
        #expect(soFar.guideAddress == "https://g/x.xml")
        #expect(LiveTvListReadPolicy.verdict(status: 200, probe: soFar, reachedEnd: false, failed: true)
                == .serverWillCheck(guideAddress: "https://g/x.xml"))

        var unfinished = LiveTvListLineReader(cap: 1024)
        for byte in Array("#EXTM3U url-tvg=\"https://g/x.xml\"".utf8) { unfinished.feed(byte) }
        #expect(unfinished.readSoFar.guideAddress == nil)
    }

    /// A new list address drops a guide address FOUND in the previous list —
    /// never one the user typed, and never on a same-value write.
    @Test func aNewListDropsTheGuideFoundInTheOldOne() {
        var flow = LiveTvSetupFlow()
        flow.setListAddress("https://h/one.m3u")
        flow.channelsChecked(.read(channels: 3, guideAddress: "https://g/one.xml"))
        #expect(flow.guideAddress == "https://g/one.xml")
        flow.back()
        flow.setListAddress("https://h/one.m3u")
        #expect(flow.guideAddress == "https://g/one.xml")
        #expect(flow.guideWasFoundInList)
        flow.setListAddress("https://h/two.m3u")
        #expect(flow.guideAddress.isEmpty)
        #expect(!flow.guideWasFoundInList)
        #expect(flow.verdict == nil)

        var typed = LiveTvSetupFlow()
        typed.guideAddress = "https://g/mine.xml"
        typed.setListAddress("https://h/one.m3u")
        typed.setListAddress("https://h/two.m3u")
        #expect(typed.guideAddress == "https://g/mine.xml")
    }

    /// The model's own entry goes through the same rule.
    @Test func theModelDropsAStaleFoundGuide() async {
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .read(channels: 2, guideAddress: "https://g/one.xml")))
        model.setAddress("https://h/one.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        #expect(model.flow.guideWasFoundInList)
        model.back()
        model.setAddress("https://h/two.m3u")
        #expect(model.flow.guideAddress.isEmpty)
        #expect(!model.flow.guideWasFoundInList)
    }

    /// The session changed while the list was being added: the guide add is
    /// never made, and nothing is written into the new session's screen.
    @Test func aSessionChangeBetweenTheTwoAddsStopsTheChain() async {
        let api = MockAPIClient()
        let gate = TestLatch()
        api.addLiveTvSourceGate = gate
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .read(channels: 5, guideAddress: nil)))
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        model.setGuideAddress("https://g/x.xml")
        model.chooseGuide(.address)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        let session = SessionBox("server|bench")
        viewModel.currentSession = { session.value }
        let run = Task { await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc) }
        #expect(await eventually { api.addedLiveTvSources.count == 1 })
        session.value = "server|lea"
        gate.open()
        await run.value
        #expect(api.addedLiveTvGuideURLs.isEmpty)
        #expect(model.flow.result == nil)
        #expect(model.flow.step == .summary)
        #expect(!model.isAdding)
    }

    /// A cancelled reload AFTER a finished read stops the loader (the iOS
    /// pull on the empty list): the empty state comes back.
    @Test func aCancelledReloadStopsTheLoader() async {
        let api = MockAPIClient()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await vm.load(using: api, loc: loc)
        #expect(vm.isEmpty)
        let gate = TestLatch()
        api.liveTvSourcesGates = [1: gate]
        let run = Task { await vm.load(using: api, loc: loc) }
        #expect(await eventually { api.liveTvSourcesCallCount == 2 })
        run.cancel()
        gate.open()
        await run.value
        #expect(!vm.isLoading)
        #expect(vm.isEmpty)
    }

    /// The cold-launch seed (`[]` → the first tabs) never rebuilds the bar.
    @Test func theColdLaunchSeedNeverRebuildsTheBar() {
        #expect(!MenuTabPolicy.selectedIndexMoved(old: [], new: ["home", "search", "settings"], selected: "home"))
        #expect(!MenuTabPolicy.selectedIndexMoved(old: [], new: ["home", "search", "settings"], selected: "settings"))
    }

    #if os(tvOS)
    /// Menu during the sources page's first load takes the page to nil while
    /// the category stays: the pending « Configurer » goes with it, or the
    /// next visit would open the assistant unprompted.
    @Test func menuDuringTheFirstLoadDropsTheRequest() {
        let app = AppState(apiClient: MockAPIClient(), keychain: MockKeychain())
        app.settingsDefaults = .isolatedForTesting()
        let nav = SettingsNavCoordinator()
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        #expect(nav.liveTvSourcesPage == .list)
        #expect(nav.pendingLiveTvSetup)
        nav.liveTvSourcesBack()
        #expect(nav.liveTvSourcesPage == nil)
        #expect(!nav.pendingLiveTvSetup)
        #expect(nav.selectedCategory == .liveTV)
    }

    /// The assistant's content gone with the flow done and the page still
    /// `.setup` (left through the bar): it closes, so the hold ends and
    /// « TV » arrives. Mid-flow, or once the page moved on, nothing.
    @Test func theDonePageLeftThroughTheBarCloses() {
        #expect(LiveTvSetupTVBack.closesOnDisappear(step: .done, page: .setup))
        #expect(!LiveTvSetupTVBack.closesOnDisappear(step: .done, page: .list))
        #expect(!LiveTvSetupTVBack.closesOnDisappear(step: .done, page: nil))
        for step in [LiveTvSetupFlow.Step.channels, .guide, .summary] {
            #expect(!LiveTvSetupTVBack.closesOnDisappear(step: step, page: .setup))
        }
    }
    #endif
}

/// The server accepted the list but yields no channel from it (an HTML page
/// is accepted as an M3U tuner by Jellyfin 10.11 — bench, 13/12): the
/// assistant takes back the tuner IT created and says so at step 1. The
/// emptiness is asserted only after the guide refresh that follows the add
/// has COMPLETED (measured: the channels of a valid list are listed by then).
@Suite("Live TV setup: no channel after the add")
@MainActor
struct LiveTvSetupNoChannelTests {
    private let loc = LocalizationManager()
    private static let before = Date(timeIntervalSince1970: 1)
    private static let after = Date(timeIntervalSince1970: 2)
    private static let later = Date(timeIntervalSince1970: 3)

    private static func task(_ state: TaskState, end: Date? = before,
                             _ status: TaskCompletionStatus? = .completed) -> TaskInfo {
        TaskInfo(id: "guide", key: "RefreshGuide",
                 lastExecutionResult: end.map { TaskResult(endTimeUtc: $0, status: status) }, state: state)
    }

    private static func read(_ state: TaskState, end: Date? = before,
                             _ status: LiveTvGuideRefreshReading.LastResult? = .completed) -> LiveTvSetupChannelCheck.TaskRead {
        LiveTvSetupChannelCheck.TaskRead(isRunning: state == .running, end: end, result: status)
    }

    /// The bench's server: a refresh `baseline` before the add, then `reads`.
    private func api(baseline: TaskState = .idle, reads: [TaskInfo]) -> MockAPIClient {
        let api = MockAPIClient()
        api.stubbedTasks = [Self.task(baseline)]
        api.stubbedTaskReads = reads
        return api
    }

    /// Typed, read (`verdict`), the guide chosen or not, on the summary.
    private func summary(_ verdict: LiveTvListVerdict = .serverWillCheck(guideAddress: nil),
                         guide: Bool = true, limit: Int = 6) async -> LiveTvSetupModel {
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: verdict),
                                     channelCheckInterval: .zero, channelCheckLimit: limit)
        model.setAddress("http://127.0.0.1:8096/web/index.html")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        if guide {
            model.setGuideAddress("https://g/x.xml")
            model.chooseGuide(.address)
        } else {
            model.chooseGuide(.none)
        }
        return model
    }

    // MARK: Pure

    @Test func theVerdictTable() {
        typealias Check = LiveTvSetupChannelCheck
        let idle = Check.Baseline(end: Self.before, wasRunning: false)
        let running = Check.Baseline(end: Self.before, wasRunning: true)
        let ended = Self.read(.idle, end: Self.after)
        let seen = Check.RunSeen(endBefore: Self.before)
        // A channel at any time: found, at once.
        #expect(Check.verdict(count: 2, task: Self.read(.running), baseline: idle, seenRun: seen) == .found)
        #expect(Check.verdict(count: 1, task: nil, baseline: idle, seenRun: nil) == .found)
        #expect(Check.verdict(count: 1, task: ended, baseline: running, seenRun: nil) == .found)
        // Still running, or nothing read: wait.
        #expect(Check.verdict(count: 0, task: Self.read(.running), baseline: idle, seenRun: seen) == .keepWaiting)
        #expect(Check.verdict(count: 0, task: nil, baseline: idle, seenRun: seen) == .keepWaiting)
        // A run SEEN running after the add, then completed, zero channel: none.
        #expect(Check.verdict(count: 0, task: ended, baseline: idle, seenRun: seen) == .none)
        // A new end never seen running (another refresh may have ended between
        // the baseline read and the POST — review I-2a): cannot be told.
        #expect(Check.verdict(count: 0, task: ended, baseline: idle, seenRun: nil) == .undetermined)
        // The end is the one read while that run was seen: not its end yet.
        #expect(Check.verdict(count: 0, task: ended, baseline: idle,
                              seenRun: Check.RunSeen(endBefore: Self.after)) == .undetermined)
        // A run going at the add (I-2b): never « none », seen or not.
        #expect(Check.verdict(count: 0, task: ended, baseline: running, seenRun: nil) == .undetermined)
        #expect(Check.verdict(count: 0, task: ended, baseline: running, seenRun: seen) == .undetermined)
        // The old end, a cancelled end (a new run follows), no end: wait.
        #expect(Check.verdict(count: 0, task: Self.read(.idle), baseline: idle, seenRun: seen) == .keepWaiting)
        #expect(Check.verdict(count: 0, task: Self.read(.idle, end: Self.after, .cancelled), baseline: idle,
                              seenRun: seen) == .keepWaiting)
        #expect(Check.verdict(count: 0, task: Self.read(.idle, end: Self.after, .cancelled), baseline: running,
                              seenRun: nil) == .keepWaiting)
        #expect(Check.verdict(count: 0, task: Self.read(.idle, end: nil, nil), baseline: idle,
                              seenRun: seen) == .keepWaiting)
        // The count unreadable at the end: never « none », and no wait for the bound.
        #expect(Check.verdict(count: nil, task: ended, baseline: idle, seenRun: seen) == .undetermined)
        // Unreadable while the run goes on: wait.
        #expect(Check.verdict(count: nil, task: Self.read(.running), baseline: idle, seenRun: seen) == .keepWaiting)
        // A failed run proves nothing: undetermined, at once.
        #expect(Check.verdict(count: 0, task: Self.read(.idle, end: Self.after, .failed), baseline: idle,
                              seenRun: seen) == .undetermined)
    }

    /// The task's states as the check reads them (review M-4).
    @Test func theTaskReadMapsTheServerStates() {
        typealias Read = LiveTvSetupChannelCheck.TaskRead
        #expect(Read(TaskInfo(id: "g", key: "RefreshGuide", state: .cancelling)).isRunning)
        #expect(Read(TaskInfo(id: "g", key: "RefreshGuide", state: .running)).isRunning)
        #expect(!Read(TaskInfo(id: "g", key: "RefreshGuide", state: .idle)).isRunning)
        let aborted = Read(Self.task(.idle, end: Self.after, .aborted))
        #expect(aborted.result == .failed)
        #expect(aborted.end == Self.after)
        #expect(Read(Self.task(.idle, end: Self.after, .cancelled)).result == .cancelled)
        #expect(Read(Self.task(.idle, end: Self.after, .completed)).result == .completed)
        #expect(Read(TaskInfo(id: "g", key: "RefreshGuide", state: .idle)).result == nil)
    }

    /// The done page of a list kept without channels is not « La TV est prête ».
    @Test func theNoChannelEndingIsNotReady() {
        var flow = LiveTvSetupFlow()
        flow.channelsChecked(.serverWillCheck(guideAddress: nil))
        flow.guideChosen(.none)
        flow.sourceWasAdded()
        flow.finished(.noChannels(message: "m"))
        #expect(flow.step == .done)
        #expect(flow.endsWithoutChannels)
        #expect(flow.doneTitleKey == "admin.liveTv.setup.noChannels.title")
        #expect(flow.doneIconName == "exclamationmark.triangle.fill")
        // « La TV est prête » only once the server listed a channel.
        var ready = LiveTvSetupFlow()
        ready.finished(.channelsOnly)
        #expect(ready.doneTitleKey == "admin.liveTv.setup.unconfirmed.title")
        #expect(ready.doneBodyKey == "admin.liveTv.setup.unconfirmed.body")
        ready.channelsWereFound()
        #expect(ready.doneTitleKey == "admin.liveTv.setup.done.title")
        #expect(ready.doneBodyKey == "admin.liveTv.setup.done.body")
        #expect(ready.doneIconName == "checkmark.circle.fill")
        #expect(!flow.refusesSwipeDismiss(isAdding: false))
        #expect(flow.pendingWork == (false, false))
    }

    // MARK: The model against the bench's sequence

    /// The HTML page of the bench: accepted, refresh completed, zero channel.
    /// The tuner the assistant created — and only it — is removed; step 1
    /// says so with the address kept and editable; no guide was added.
    @Test func anEmptyListIsTakenBackAndStepOneSaysSo() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let other = LiveTvSource(id: "other", kind: .m3u, url: "/other.m3u", friendlyName: nil, tunerCount: 0)
        api.stubbedLiveTvSources = [other]
        let model = await summary()
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.step == .channels)
        #expect(model.listError == loc.localized("admin.liveTv.setup.noChannels"))
        #expect(api.removedLiveTvSourceIds == api.createdLiveTvSourceIds)
        #expect(api.removedLiveTvSourceIds.count == 1)
        #expect(api.stubbedLiveTvSources == [other])
        #expect(api.addedLiveTvGuideURLs.isEmpty)
        #expect(!model.flow.sourceAdded)
        #expect(model.flow.address == "http://127.0.0.1:8096/web/index.html")
        #expect(!viewModel.didAddSource)
        #expect(viewModel.sources == [other])
        #expect(!model.isAdding)
        #expect(!model.isCheckingChannels)
        // Step 1 again: editable, nothing to go back to, Menu closes (tvOS).
        #expect(!model.flow.canGoBack)
        #expect(LiveTvSetupTVBack.action(step: model.flow.step, canGoBack: model.flow.canGoBack,
                                         isAdding: model.isAdding) == .closeAssistant)
        model.setAddress("http://127.0.0.1/fixed.m3u")
        #expect(model.flow.address == "http://127.0.0.1/fixed.m3u")
        #expect(model.listError == nil)
    }

    /// The valid list: its channels show while the refresh runs — found, the
    /// guide is added, « La TV est prête ». « Recherche des chaînes… » shows
    /// during the check only.
    @Test func channelsFoundGoOnToTheGuide() async {
        let api = api(reads: [Self.task(.running)])
        let model = await summary()
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        var answers = [0, 2]
        var checkingSeen = false
        await model.addEverything(viewModel: viewModel, using: api, countChannels: {
            checkingSeen = checkingSeen || model.isCheckingChannels
            return answers.removeFirst()
        }, loc: loc)
        #expect(checkingSeen)
        #expect(!model.isCheckingChannels)
        #expect(model.flow.result == .complete)
        #expect(model.flow.doneTitleKey == "admin.liveTv.setup.done.title")
        #expect(model.flow.step == .done)
        #expect(api.removedLiveTvSourceIds.isEmpty)
        #expect(api.addedLiveTvGuideURLs == ["https://g/x.xml"])
    }

    /// A list the device read WITH entries is checked too: the bench served
    /// the app two channels and the server an empty list (16/12) — « La TV est
    /// prête » on a server with no channel. Taken back like any empty list.
    @Test func aListTheDeviceReadIsCheckedToo() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let model = await summary(.read(channels: 2, guideAddress: nil), guide: false)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.step == .channels)
        #expect(model.listError == loc.localized("admin.liveTv.setup.noChannels"))
        #expect(api.removedLiveTvSourceIds == api.createdLiveTvSourceIds)
        #expect(api.removedLiveTvSourceIds.count == 1)
    }

    /// A big or slow list the device read: the server lists nothing before
    /// the bound. The source is KEPT and nothing says it failed — but never
    /// « La TV est prête » either: « Liste ajoutée », the server still reading.
    @Test func aSlowListTheDeviceReadIsKeptUnconfirmed() async {
        let api = api(reads: [Self.task(.running)])
        let model = await summary(.read(channels: 400, guideAddress: nil), guide: false, limit: 3)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.result == .channelsOnly)
        #expect(model.flow.step == .done)
        #expect(model.flow.doneTitleKey == "admin.liveTv.setup.unconfirmed.title")
        #expect(model.listError == nil)
        #expect(api.removedLiveTvSourceIds.isEmpty)
        #expect(viewModel.didAddSource)
    }

    /// « 0 chaîne trouvée » by the device IS checked.
    @Test func aListReadWithNoEntryIsChecked() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let model = await summary(.read(channels: 0, guideAddress: nil), guide: false)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.step == .channels)
        #expect(api.removedLiveTvSourceIds.count == 1)
    }

    /// A failed refresh says nothing about the list: the source kept, « Liste ajoutée ».
    @Test func aFailedRefreshNeverSaysEmpty() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after, .failed)])
        let model = await summary(guide: false)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.result == .channelsOnly)
        #expect(model.flow.doneTitleKey == "admin.liveTv.setup.unconfirmed.title")
        #expect(api.removedLiveTvSourceIds.isEmpty)
    }

    /// A cancelled end (the guide add or a link POST re-queues the refresh) is not the end.
    @Test func aCancelledEndIsNotTheEnd() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after, .cancelled),
                              Self.task(.running), Self.task(.idle, end: Self.later)])
        let model = await summary(guide: false)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(api.scheduledTaskReadCount >= 4)
        #expect(model.flow.step == .channels)
        #expect(api.removedLiveTvSourceIds.count == 1)
    }

    /// No end within the bound: never « none » — the source kept, « Liste ajoutée ».
    @Test func noEndWithinTheBoundKeepsTheSource() async {
        let api = api(reads: [Self.task(.running)])
        let model = await summary(guide: false, limit: 3)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        var counts = 0
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { counts += 1; return 0 }, loc: loc)
        #expect(counts == 3)
        #expect(model.flow.result == .channelsOnly)
        #expect(model.flow.doneTitleKey == "admin.liveTv.setup.unconfirmed.title")
        #expect(api.removedLiveTvSourceIds.isEmpty)
    }

    /// The count unreadable (no user, an untrusted account, a refused
    /// read): never « none », and « Liste ajoutée » as soon as the run completed
    /// — not after the bound.
    @Test func anUnreadableCountNeverSaysEmpty() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let model = await summary(guide: false, limit: 30)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        var counts = 0
        await model.addEverything(viewModel: viewModel, using: api, countChannels: {
            counts += 1
            throw JellyfinError.notConnected
        }, loc: loc)
        #expect(counts == 2)
        #expect(model.flow.result == .channelsOnly)
        #expect(model.flow.doneTitleKey == "admin.liveTv.setup.unconfirmed.title")
        #expect(api.removedLiveTvSourceIds.isEmpty)
    }

    /// Only an account with Live TV access and no age cap stands for the
    /// server's list; the others' counter throws without a request.
    @Test func whoseCountIsTrusted() async {
        #expect(LiveTvSetupModel.trustsChannelCount(policyAllowsLiveTv: true, ageCapped: false))
        #expect(!LiveTvSetupModel.trustsChannelCount(policyAllowsLiveTv: true, ageCapped: true))
        #expect(!LiveTvSetupModel.trustsChannelCount(policyAllowsLiveTv: false, ageCapped: false))
        #expect(!LiveTvSetupModel.trustsChannelCount(policyAllowsLiveTv: nil, ageCapped: false))
        let api = MockAPIClient()
        let untrusted = LiveTvSetupModel.channelCounter(api, userId: "u", trusted: false)
        let noUser = LiveTvSetupModel.channelCounter(api, userId: nil, trusted: true)
        #expect((try? await untrusted()) == nil)
        #expect((try? await noUser()) == nil)
        #expect(api.liveChannelsCallCount == 0)
        api.stubbedLiveChannels = [LiveChannel(dto: BaseItemDto(id: "c", name: "C"))]
        #expect((try? await LiveTvSetupModel.channelCounter(api, userId: "u", trusted: true)()) == 1)
        #expect(api.liveChannelsInvalidationCount == 1)
    }

    /// No `RefreshGuide` task to follow: no check at all — and so nothing
    /// confirmed: « Liste ajoutée », never « La TV est prête ».
    @Test func noRefreshTaskMeansNoCheck() async {
        let api = MockAPIClient()
        let model = await summary(guide: false)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        var counts = 0
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { counts += 1; return 0 }, loc: loc)
        #expect(counts == 0)
        #expect(model.flow.result == .channelsOnly)
        #expect(model.flow.doneTitleKey == "admin.liveTv.setup.unconfirmed.title")
    }

    /// A refresh already running at the add: its end may be its own, not the
    /// add's — never « none », seen running or not (review I-2b).
    @Test func aRunGoingAtTheAddNeverSaysNone() async {
        let going = api(baseline: .running, reads: [Self.task(.idle, end: Self.after)])
        let model = await summary(guide: false, limit: 3)
        await model.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero), using: going,
                                  countChannels: { 0 }, loc: loc)
        #expect(model.flow.result == .channelsOnly)
        #expect(going.removedLiveTvSourceIds.isEmpty)

        // Still running (or cancelling) at the first look, then completed.
        let seen = api(baseline: .running, reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let second = await summary(guide: false, limit: 3)
        await second.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero), using: seen,
                                   countChannels: { 0 }, loc: loc)
        #expect(second.flow.result == .channelsOnly)
        #expect(seen.removedLiveTvSourceIds.isEmpty)
    }

    /// An idle refresh at the baseline read, a new completed end at the first
    /// look, never seen running: another refresh (the daily one, the web) may
    /// have ended while the POST ran — a VALID tuner must not be taken back
    /// (review I-2a): « Liste ajoutée », at once (no wait for the deadline).
    /// A run seen running AFTER such an end (its end read while it ran), then
    /// completed with a later end: that one is the add's — none.
    @Test func aNewEndNeverSeenRunningIsNotTheAdds() async {
        let window = api(reads: [Self.task(.idle, end: Self.after)])
        let model = await summary(guide: false, limit: 30)
        var counts = 0
        await model.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero), using: window,
                                  countChannels: { counts += 1; return 0 }, loc: loc)
        #expect(counts == 1)
        #expect(model.flow.result == .channelsOnly)
        #expect(window.removedLiveTvSourceIds.isEmpty)

        let thenOurs = api(reads: [Self.task(.running, end: Self.after), Self.task(.idle, end: Self.later)])
        let second = await summary(guide: false, limit: 6)
        await second.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero), using: thenOurs,
                                   countChannels: { 0 }, loc: loc)
        #expect(second.flow.step == .channels)
        #expect(thenOurs.removedLiveTvSourceIds.count == 1)
    }

    /// The bound is a DEADLINE, not a number of reads: a read that never
    /// answers (a stalling proxy) ends at it — « Liste ajoutée », nothing
    /// removed, the add over (review I-1). No sleep: both are latches.
    @Test func aStalledReadEndsAtTheDeadline() async {
        let api = api(reads: [Self.task(.running)])
        let stalled = TestLatch()
        let deadline = TestLatch()
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .serverWillCheck(guideAddress: nil)),
                                     channelCheckInterval: .zero, channelCheckLimit: 1000,
                                     channelCheckDeadline: { await deadline.wait() })
        model.setAddress("http://127.0.0.1:8096/web/index.html")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        model.chooseGuide(.none)
        var counts = 0
        let run = Task {
            await model.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero), using: api,
                                      countChannels: {
                                          counts += 1
                                          await stalled.wait()
                                          return 0
                                      }, loc: loc)
        }
        #expect(await eventually { counts == 1 })
        #expect(model.isCheckingChannels)
        deadline.open()
        await run.value
        #expect(model.flow.result == .channelsOnly)
        #expect(api.removedLiveTvSourceIds.isEmpty)
        #expect(!model.isAdding)
        #expect(!model.isCheckingChannels)
        stalled.open()
    }

    /// The decisive zero is read twice (review M-5): a second read that finds
    /// a channel goes on; one that fails says nothing.
    @Test func theDecisiveZeroIsReadAgain() async {
        let recovering = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let model = await summary(guide: false)
        var answers = [0, 0, 2]
        await model.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero), using: recovering,
                                  countChannels: { answers.removeFirst() }, loc: loc)
        #expect(model.flow.result == .channelsOnly)
        #expect(recovering.removedLiveTvSourceIds.isEmpty)

        let failing = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let second = await summary(guide: false)
        var calls = 0
        await second.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero), using: failing,
                                   countChannels: {
                                       calls += 1
                                       if calls == 3 { throw JellyfinError.notConnected }
                                       return 0
                                   }, loc: loc)
        #expect(calls == 3)
        #expect(second.flow.result == .channelsOnly)
        #expect(failing.removedLiveTvSourceIds.isEmpty)
    }

    /// The removal fails: the source stays, the end page says so (no « La TV
    /// est prête »), « Terminé » leads to the sources list. No guide is added.
    @Test func aFailedRemovalEndsOnTheSourcesList() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        api.removeLiveTvSourceError = JellyfinError.notConnected
        let model = await summary()
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(model.flow.step == .done)
        #expect(model.flow.result == .noChannels(message: loc.localized("admin.liveTv.setup.noChannels.stillListed")))
        #expect(model.flow.sourceAdded)
        #expect(!viewModel.didAddSource)
        #expect(api.addedLiveTvGuideURLs.isEmpty)
        #expect(LiveTvSetupTVBack.action(step: model.flow.step, canGoBack: model.flow.canGoBack,
                                         isAdding: false) == .closeAssistant)
    }

    /// No id in the server's answer: the tuner is never guessed — kept, said so.
    @Test func aMissingIdIsNeverGuessed() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        api.addLiveTvSourceAnswersNoId = true
        let model = await summary(guide: false)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        await model.addEverything(viewModel: viewModel, using: api, countChannels: { 0 }, loc: loc)
        #expect(api.removedLiveTvSourceIds.isEmpty)
        #expect(model.flow.result == .noChannels(message: loc.localized("admin.liveTv.setup.noChannels.stillListed")))
    }

    /// Signed out, or another account or server, during the check: nothing is
    /// removed and nothing lands in the flow.
    @Test func aSessionChangeDuringTheCheckWritesNothing() async {
        let api = api(reads: [Self.task(.running), Self.task(.idle, end: Self.after)])
        let model = await summary(guide: false)
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        let session = SessionBox("server|bench")
        viewModel.currentSession = { session.value }
        var counts = 0
        await model.addEverything(viewModel: viewModel, using: api, countChannels: {
            counts += 1
            session.value = "server|lea"
            return 0
        }, loc: loc)
        // The poll stops at the change: no further read on the old client (I-3).
        #expect(counts == 1)
        #expect(api.scheduledTaskReadCount == 1)
        #expect(api.removedLiveTvSourceIds.isEmpty)
        #expect(model.flow.step == .summary)
        #expect(model.flow.result == nil)
        #expect(model.listError == nil)
        #expect(!model.isAdding)
        #expect(!model.isCheckingChannels)
    }

    // MARK: The view model's entry

    @Test func withdrawingTheCreatedSource() async {
        let api = MockAPIClient()
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        _ = await viewModel.addSource(address: "https://h/a.m3u", name: "", tunerCount: 0, using: api, loc: loc)
        #expect(viewModel.didAddSource)
        let id = api.createdLiveTvSourceIds.first ?? ""
        #expect(await viewModel.withdrawSetupSource(id: id, using: api, loc: loc, stillCurrent: { true }))
        #expect(api.removedLiveTvSourceIds == [id])
        #expect(!viewModel.didAddSource)
        #expect(viewModel.sources.isEmpty)

        api.removeLiveTvSourceError = JellyfinError.notConnected
        #expect(!(await viewModel.withdrawSetupSource(id: "x", using: api, loc: loc, stillCurrent: { true })))
    }

    /// The session changed while the DELETE ran: removed, but nothing written
    /// into the screen — no note cleared, no reload (review I-3).
    @Test func aWithdrawalOutlivingItsSessionWritesNothing() async {
        let api = MockAPIClient()
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        _ = await viewModel.addSource(address: "https://h/a.m3u", name: "", tunerCount: 0, using: api, loc: loc)
        let loads = api.liveTvSourcesCallCount
        let id = api.createdLiveTvSourceIds.first ?? ""
        #expect(await viewModel.withdrawSetupSource(id: id, using: api, loc: loc, stillCurrent: { false }))
        #expect(api.removedLiveTvSourceIds == [id])
        #expect(viewModel.didAddSource)
        #expect(api.liveTvSourcesCallCount == loads)
    }

    #if os(tvOS)
    /// Back at step 1 the page is still the assistant: the bar stays held and
    /// a tab change keeps it; the done page of a kept source closes on
    /// leaving through the bar, like any done page.
    @Test func theTvOSEndingsKeepTheRulesOfTheirStep() {
        #expect(SettingsNavCoordinator.holdsTabBar(replayingWhatsNew: false, liveTvSourcesPage: .setup))
        #expect(!LiveTvSetupTVBack.closesOnDisappear(step: .channels, page: .setup))
        #expect(LiveTvSetupTVBack.closesOnDisappear(step: .done, page: .setup))
    }
    #endif
}

/// An add or a removal still running when the account or the server changes
/// (TV-3, recette 16/12): the API client is ONE object repointed in place, so
/// every call made after the change goes to the NEW session. Once the session
/// has changed, the operation stops: no write reaches the new session — not
/// the rollback DELETE, not the link write, not the refresh start, not the
/// automatic linking of the new server's guides.
@Suite("Live TV admin: a session change mid-operation")
@MainActor
struct LiveTvSessionChangeTests {
    private let loc = LocalizationManager()

    private func matchingChannels() -> LiveTvGuideChannels {
        LiveTvGuideChannels(
            tunerChannels: [.init(id: "m3u_1", name: "TF1 (1080p)", linkedGuideChannelId: nil)],
            guideChannels: [.init(id: "tf1.fr", name: "TF1")],
            mappedTunerChannelIds: [])
    }

    private func viewModel(_ session: SessionBox) -> AdminLiveTvViewModel {
        let viewModel = AdminLiveTvViewModel(channelRefreshDelay: .zero, guideRefreshPollInterval: .zero)
        viewModel.currentSession = { session.value }
        return viewModel
    }

    /// The guide's channels read (up to ~100 s on a dead address) ends after
    /// the change: the links are not written and no refresh is started.
    @Test func aGuideAddDoesNotLinkInTheNextSession() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = matchingChannels()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let gate = TestLatch()
        api.guideChannelsGate = gate
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await vm.addGuide(address: "https://g/x.xml", using: api, loc: loc) }
        #expect(await eventually { api.guideChannelsReadIds.count == 1 })
        session.value = "other|lea"
        gate.open()
        _ = await run.value
        #expect(api.guideLinkWriteCount == 0)
        #expect(api.startedTaskIds.isEmpty)
    }

    /// The short form: a failure stays in the form while it is up, and comes
    /// as a toast once it was closed during the add (24/12, seen on iPhone).
    @Test func aFailedAddIsSaidOnceTheFormIsGone() async {
        for formShown in [true, false] {
            let api = MockAPIClient()
            api.addLiveTvSourceError = JellyfinError.liveTvSourceUnreadable
            let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
            let toasts = ToastCenter()
            vm.draftAddress = "https://h/list.m3u"
            let ok = await vm.add(using: api, loc: loc)
            AdminLiveTvViewModel.announceSourceAdd(ok: ok, formShown: formShown, viewModel: vm, toasts: toasts, loc: loc)
            #expect(!ok)
            #expect(vm.addErrorMessage == loc.localized("admin.liveTv.add.unreadable"))
            #expect(toasts.current?.title == (formShown ? nil : loc.localized("admin.liveTv.add.unreadable")))
        }
    }

    /// Case 3 (24/12, seen): « Source ajoutée » came up in lea's session for
    /// bench's add. An outcome is announced only in the session that asked.
    @Test func anOutcomeIsAnnouncedOnlyInItsSession() async {
        for next in ["server|bench", "server|lea", nil] {
            let api = MockAPIClient()
            let started = TestLatch(), gate = TestLatch()
            let session = SessionBox("server|bench")
            let vm = viewModel(session)
            vm.draftAddress = "https://h/list.m3u"
            var announced: [Bool] = []
            let run = Task {
                await vm.announcing({
                    let added = await vm.add(using: api, loc: loc)
                    started.open()
                    await gate.wait()
                    return added
                }, { announced.append($0) })
            }
            await started.wait()
            session.value = next
            gate.open()
            await run.value
            #expect(announced == (next == "server|bench" ? [true] : []))
        }
    }

    /// The same read answers « unreadable » after the change: the rollback
    /// DELETE would hit the new server — the guide stays where it was added,
    /// and the outcome says it is still listed.
    @Test func anUnreadableGuideIsNotRolledBackInTheNextSession() async {
        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let gate = TestLatch()
        api.guideChannelsGate = gate
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await vm.addGuide(address: "https://g/x.xml", using: api, loc: loc) }
        #expect(await eventually { api.guideChannelsReadIds.count == 1 })
        session.value = nil
        gate.open()
        let outcome = await run.value
        #expect(api.removedLiveTvGuideIds.isEmpty)
        #expect(outcome == .failed(message: loc.localized("admin.liveTv.guide.add.unreadableStillListed"),
                                   stillListed: true))
    }

    /// The change lands during the link write itself (its read and its POST go
    /// out on one client, `linkLiveTvGuideChannels`): no refresh is started
    /// on the new server afterwards.
    @Test func aChangeDuringTheLinkWriteStartsNoRefresh() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = matchingChannels()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let session = SessionBox("server|bench")
        api.onLinkGuideChannel = { @MainActor in session.value = "other|lea" }
        let vm = viewModel(session)
        _ = await vm.addGuide(address: "https://g/x.xml", using: api, loc: loc)
        #expect(api.guideLinkWriteCount == 1)
        #expect(api.startedTaskIds.isEmpty)
    }

    /// A list added in the old session: the new server's sources and guides
    /// are not read into this screen, and its guides are not linked.
    @Test func aSourceAddDoesNotLinkTheNextServersGuides() async {
        let api = MockAPIClient()
        api.stubbedLiveTvGuides = [LiveTvGuide(id: "theirs", type: "xmltv", path: "/config/livetv/guide.xml")]
        api.stubbedGuideChannels = matchingChannels()
        let gate = TestLatch()
        api.addLiveTvSourceGate = gate
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await vm.addSource(address: "https://h/a.m3u", name: "", tunerCount: 0, using: api, loc: loc) }
        #expect(await eventually { api.addedLiveTvSources.count == 1 })
        session.value = "other|lea"
        gate.open()
        _ = await run.value
        await vm.guideLinker.autoTask?.value
        #expect(api.liveTvSourcesCallCount == 0)
        #expect(api.guideChannelsReadIds.isEmpty)
        #expect(api.guideLinkWriteCount == 0)
    }

    /// A removal whose DELETE ends after the change: no refresh started and no
    /// linking on the new server.
    @Test func aRemovalStartsNothingInTheNextSession() async {
        let api = MockAPIClient()
        let source = LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)
        api.stubbedLiveTvSources = [source]
        api.stubbedLiveTvGuides = [LiveTvGuide(id: "theirs", type: "xmltv", path: "/config/livetv/guide.xml")]
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let gate = TestLatch()
        api.removeLiveTvSourceGate = gate
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await vm.remove(source, using: api, loc: loc) }
        #expect(await eventually { api.removedLiveTvSourceIds == ["a"] })
        session.value = "other|lea"
        gate.open()
        _ = await run.value
        await vm.guideLinker.autoTask?.value
        #expect(api.startedTaskIds.isEmpty)
        #expect(api.guideLinkWriteCount == 0)
    }

    /// The refresh is started by a READ then a WRITE: the change landing
    /// during the read (the guide add's follow-up, a removal's own start)
    /// starts nothing on the new server — the task id is the same everywhere.
    @Test func noRefreshStartAfterTheTaskReadOfAGuideAdd() async {
        let api = MockAPIClient()
        api.stubbedGuideChannels = matchingChannels()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let gate = TestLatch()
        api.scheduledTasksGates = [0: gate]
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await vm.addGuide(address: "https://g/x.xml", using: api, loc: loc) }
        #expect(await eventually { api.scheduledTasksCallCount == 1 })
        session.value = "other|lea"
        gate.open()
        _ = await run.value
        #expect(api.guideLinkWriteCount == 1)
        #expect(api.startedTaskIds.isEmpty)
    }

    @Test func noRefreshStartAfterTheTaskReadOfARemoval() async {
        let api = MockAPIClient()
        let source = LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)
        api.stubbedLiveTvSources = [source]
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let gate = TestLatch()
        api.scheduledTasksGates = [0: gate]
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await vm.remove(source, using: api, loc: loc) }
        #expect(await eventually { api.scheduledTasksCallCount == 1 })
        session.value = "other|lea"
        gate.open()
        _ = await run.value
        #expect(api.startedTaskIds.isEmpty)
    }

    /// The assistant reads the refresh task before its list add: a change
    /// during that read adds no list to the new server.
    @Test func theAssistantAddsNoListAfterItsBaselineRead() async {
        let api = MockAPIClient()
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        let gate = TestLatch()
        api.scheduledTasksGates = [0: gate]
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .read(channels: 2, guideAddress: nil)))
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        model.chooseGuide(.none)
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await model.addEverything(viewModel: vm, using: api, countChannels: { 2 }, loc: loc) }
        #expect(await eventually { api.scheduledTasksCallCount == 1 })
        session.value = nil
        gate.open()
        await run.value
        #expect(api.addedLiveTvSources.isEmpty)
        #expect(model.flow.result == nil)
    }

    /// The assistant's guide add outlives the session: « La TV est prête »
    /// never lands on the flow.
    @Test func theAssistantWritesNoResultAfterTheGuideAdd() async {
        let api = MockAPIClient()
        let gate = TestLatch()
        api.addLiveTvGuideGate = gate
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .read(channels: 2, guideAddress: nil)))
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        model.setGuideAddress("https://g/x.xml")
        model.chooseGuide(.address)
        let session = SessionBox("server|bench")
        let vm = viewModel(session)
        let run = Task { await model.addEverything(viewModel: vm, using: api, countChannels: { 2 }, loc: loc) }
        #expect(await eventually { api.addedLiveTvGuideURLs.count == 1 })
        session.value = "other|lea"
        gate.open()
        await run.value
        #expect(model.flow.result == nil)
        #expect(api.guideChannelsReadIds.isEmpty)
    }
}

/// Recette 16/12 (ATV2-1, ATV2-2): the assistant open in Réglages while the
/// user acts from the « TV » tab. « Configurer » during an add goes back to
/// the assistant as it is; « Retirer du menu » closes it (it holds the bar);
/// an add that ends with the assistant gone says its outcome in a toast.
@Suite("Live TV setup: the assistant seen from the TV tab")
@MainActor
struct LiveTvSetupFromTheTabTests {
    private let loc = LocalizationManager()

    #if os(tvOS)
    private func makeApp() -> AppState {
        let app = AppState(apiClient: MockAPIClient(), keychain: MockKeychain())
        app.settingsDefaults = .isolatedForTesting()
        return app
    }

    @Test func configureGoesBackToTheAssistantOnlyWhileItAdds() {
        typealias Nav = SettingsNavCoordinator
        #expect(Nav.configureReturnsToSetup(page: .setup, isAdding: true))
        #expect(!Nav.configureReturnsToSetup(page: .setup, isAdding: false))
        for page in [LiveTvSourcesTVPage.Page.list, .add, .addGuide] {
            #expect(!Nav.configureReturnsToSetup(page: page, isAdding: true))
        }
        #expect(!Nav.configureReturnsToSetup(page: nil, isAdding: true))
    }

    /// The add runs: « Configurer » brings Réglages forward on the assistant,
    /// raises no request (a reload would race the add's own), keeps the bar
    /// held. Once the add has ended, the usual route.
    @Test func configureDuringAnAddKeepsTheAssistant() {
        let app = makeApp()
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = .liveTV
        nav.liveTvSourcesPage = .setup
        let token = nav.beginLiveTvSetupAdd()
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        #expect(nav.liveTvSourcesPage == .setup)
        #expect(!nav.pendingLiveTvSetup)
        #expect(nav.selectedCategory == .liveTV)
        #expect(app.pendingDeepLinkTabId == MenuEntry.settingsID)
        #expect(nav.holdsTabBar)

        nav.endLiveTvSetupAdd(token)
        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)
        #expect(nav.liveTvSourcesPage == .list)
        #expect(nav.pendingLiveTvSetup)
    }

    /// An account change drops the add's mark; the old add's end clears
    /// nothing of a newer one.
    @Test func theAddMarkBelongsToItsSession() {
        let nav = SettingsNavCoordinator()
        let old = nav.beginLiveTvSetupAdd()
        nav.closeAccountScopedPages()
        nav.liveTvSourcesPage = .setup
        #expect(!nav.configureReturnsToSetup)
        let new = nav.beginLiveTvSetupAdd()
        nav.endLiveTvSetupAdd(old)
        #expect(nav.configureReturnsToSetup)
        nav.endLiveTvSetupAdd(new)
        #expect(!nav.configureReturnsToSetup)
    }

    /// Case 4 (24/12, seen): « Retirer du menu » during an add rebuilds the
    /// bar, hence Réglages; a second assistant opened there is not the one
    /// that adds — the first add's failure was shown by neither.
    @Test func anotherAssistantDoesNotShowTheFirstOnesOutcome() {
        let nav = SettingsNavCoordinator()
        nav.liveTvSourcesPage = .setup
        let first = UUID()
        nav.setLiveTvSetupBack(first) {}
        #expect(nav.showsLiveTvSetup(first))
        // On another tab, still open: it shows its outcome on the return.
        #expect(!nav.liveTvSetupIsOffScreen(first))
        nav.clearLiveTvSetupBack(first)
        #expect(nav.showsLiveTvSetup(first))
        #expect(nav.liveTvSetupIsOffScreen(first))

        nav.closeLiveTvSetupForRemoval()
        #expect(!nav.showsLiveTvSetup(first))
        nav.liveTvSourcesPage = .setup
        let second = UUID()
        nav.setLiveTvSetupBack(second) {}
        #expect(!nav.showsLiveTvSetup(first))
        #expect(nav.showsLiveTvSetup(second))
    }

    /// The bar rebuilt during an add draws a new page on the same `.add`: the
    /// first page's failure is not shown there (24/12, seen) — nor on another tab.
    @Test func aRebuiltFormDoesNotShowTheFirstOnesOutcome() {
        let nav = SettingsNavCoordinator()
        let first = UUID(), second = UUID()
        nav.liveTvSourcesPage = .add
        nav.liveTvFormAppeared(first, .add)
        #expect(nav.showsLiveTvForm(first, .add))
        #expect(!nav.showsLiveTvForm(first, .addGuide))
        // Another tab, before the rebuilt page is drawn.
        nav.liveTvFormDisappeared(first, .add)
        #expect(!nav.showsLiveTvForm(first, .add))
        nav.liveTvFormAppeared(second, .add)
        // A late disappearance never clears the newer page's claim.
        nav.liveTvFormDisappeared(first, .add)
        #expect(!nav.showsLiveTvForm(first, .add))
        #expect(nav.showsLiveTvForm(second, .add))
        // Menu left the form.
        nav.liveTvSourcesPage = .list
        #expect(!nav.showsLiveTvForm(second, .add))
    }

    /// « Retirer du menu »: the assistant closes onto the sources list, so the
    /// hold ends and « TV » leaves the bar; no other page is touched.
    @Test func removingTheTabClosesTheAssistant() {
        let nav = SettingsNavCoordinator()
        nav.liveTvSourcesPage = .setup
        #expect(nav.holdsTabBar)
        nav.closeLiveTvSetupForRemoval()
        #expect(nav.liveTvSourcesPage == .list)
        #expect(!nav.holdsTabBar)
        for page in [LiveTvSourcesTVPage.Page.list, .add, .addGuide] {
            nav.liveTvSourcesPage = page
            nav.closeLiveTvSetupForRemoval()
            #expect(nav.liveTvSourcesPage == page)
        }
    }
    #endif

    private func onSummary(guide: String?) async -> LiveTvSetupModel {
        let model = LiveTvSetupModel(reader: FixedListReader(verdict: .read(channels: 2, guideAddress: nil)))
        model.setAddress("https://h/list.m3u")
        model.continueFromChannels(loc: loc)
        await model.checkTask?.value
        if let guide {
            model.setGuideAddress(guide)
            model.chooseGuide(.address)
        } else {
            model.chooseGuide(.none)
        }
        return model
    }

    /// The toast an add's end gives when the assistant is gone: the
    /// assistant's own texts, an error for every partial or failed end.
    @Test func theOutcomeToastSaysWhatTheAssistantWouldHave() async {
        #expect(LiveTvSetupModel().outcomeToast(loc: loc) == nil)

        let complete = await onSummary(guide: "https://g/x.xml")
        await complete.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero),
                                     using: MockAPIClient(), countChannels: { 0 }, loc: loc)
        #expect(complete.outcomeToast(loc: loc)
                == .init(isError: false, title: loc.localized(complete.flow.doneTitleKey), message: nil))

        let api = MockAPIClient()
        api.guideChannelsError = JellyfinError.liveTvGuideUnreadable
        let partial = await onSummary(guide: "https://g/x.xml")
        await partial.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero),
                                    using: api, countChannels: { 0 }, loc: loc)
        #expect(partial.outcomeToast(loc: loc)
                == .init(isError: true, title: loc.localized("admin.liveTv.setup.partial.title"),
                         message: loc.localized("admin.liveTv.guide.add.unreadable")))

        let refusing = MockAPIClient()
        refusing.addLiveTvSourceError = JellyfinError.liveTvSourceUnreadable
        let refused = await onSummary(guide: nil)
        await refused.addEverything(viewModel: AdminLiveTvViewModel(channelRefreshDelay: .zero),
                                    using: refusing, countChannels: { 0 }, loc: loc)
        #expect(refused.outcomeToast(loc: loc)
                == .init(isError: true, title: loc.localized("admin.liveTv.add.unreadable"), message: nil))
    }
}

/// A session a test can switch under a running add.
@MainActor
private final class SessionBox {
    var value: String?
    init(_ value: String?) { self.value = value }
}
