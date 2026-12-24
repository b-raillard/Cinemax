import CoreImage
import Foundation
import Testing
import CinemaxKit
import JellyfinAPI
@testable import Cinemax

private typealias Arrival = LiveTvSetupLinkArrival

private let linkedId = "0123456789abcdef0123456789abcdef"
private let linkedDashed = "01234567-89AB-CDEF-0123-456789ABCDEF"
private let otherId = "ffffffffffffffffffffffffffffffff"

private func server(_ id: String, _ serverID: String?, session: Bool = true, used: TimeInterval = 0) -> Arrival.Server {
    .init(id: id, serverID: serverID, hasSession: session, lastUsedAt: Date(timeIntervalSince1970: used))
}

/// The Apple TV's setup code scanned on an iPhone / iPad: what it comes to.
@Suite("Live TV setup link — decision")
struct LiveTvSetupLinkDecisionTests {
    private func decide(
        signedIn: Bool = true, active: String? = linkedId, canManage: Bool? = true,
        others: [Arrival.Server] = [], assistantOpen: Bool = false
    ) -> Arrival.Decision {
        Arrival.decision(.init(linked: linkedId, isSignedIn: signedIn, active: active, canManage: canManage,
                               others: others, isAssistantOpen: assistantOpen))
    }

    @Test func theActiveServersManagerGoesToTheSetup() {
        #expect(decide() == .open)
        #expect(decide(active: linkedDashed) == .open)
    }

    @Test func anOpenAssistantIsLeftAlone() {
        #expect(decide(assistantOpen: true) == .stay)
        // …only by its own server's code.
        #expect(decide(active: otherId, others: [server("b", linkedId)], assistantOpen: true) == .askToSwitch(to: "b"))
    }

    @Test func unknownRightsAreReadNeverGuessed() {
        #expect(decide(canManage: nil) == .refreshAccount)
        #expect(decide(canManage: false) == .notManager)
        // An account without the right, whatever else is registered: no switch.
        #expect(decide(canManage: false, others: [server("b", linkedId)]) == .notManager)
    }

    @Test func anUnknownActiveServerIsReadNeverGuessed() {
        #expect(decide(active: nil) == .learnActiveServer)
        #expect(decide(active: "") == .learnActiveServer)
        #expect(decide(active: nil, others: [server("b", linkedId)]) == .learnActiveServer)
    }

    @Test func anotherKnownServerIsAskedFor() {
        #expect(decide(active: otherId, others: [server("b", linkedDashed)]) == .askToSwitch(to: "b"))
        // Its rights are read after the switch, not before.
        #expect(decide(active: otherId, canManage: false, others: [server("b", linkedId)]) == .askToSwitch(to: "b"))
    }

    /// Review focus 2: the LAN and the public address of ONE server.
    @Test func twoEntriesOfTheSameServer() {
        // The active one wins: nothing to ask.
        #expect(decide(others: [server("lan", linkedId, used: 99)]) == .open)
        // Neither active: the last one used with a session.
        let entries = [server("old", linkedId, used: 1), server("new", linkedDashed, used: 5),
                       server("out", linkedId, session: false, used: 9)]
        #expect(decide(active: otherId, others: entries) == .askToSwitch(to: "new"))
        #expect(decide(active: otherId, others: entries.reversed()) == .askToSwitch(to: "new"))
    }

    /// Review focus 3: a forged code, or one of a server signed out of.
    @Test func anythingElseOnlyGetsAMessage() {
        #expect(decide(active: otherId) == .signInFirst)
        #expect(decide(active: otherId, others: [server("b", linkedId, session: false)]) == .signInFirst)
        #expect(decide(active: otherId, others: [server("b", nil), server("c", otherId)]) == .signInFirst)
        #expect(decide(signedIn: false) == .signInFirst)
        #expect(decide(signedIn: false, active: nil, canManage: nil, others: [server("b", linkedId)]) == .signInFirst)
    }
}

/// The run around the decision: what is missing is read once, and the scan
/// belongs to the session it started in.
@MainActor
@Suite("Live TV setup link — run")
struct LiveTvSetupLinkRunTests {
    private let loc = LocalizationManager()

    @MainActor private final class Log {
        var opened = 0
        var asked: [String] = []
        var refreshed = 0
    }

    private func makeApp(serverID: String? = linkedId, admin: Bool? = true) throws -> AppState {
        let active = ServerEntry(id: "a", name: "A", url: URL(string: "https://a.local")!, serverID: serverID,
                                 accessToken: "tok", userId: "u1")
        let other = ServerEntry(id: "b", name: "B", url: URL(string: "https://b.local")!, serverID: otherId,
                                accessToken: "tok", userId: "u2")
        let keychain = MockKeychain()
        try keychain.saveServers([active, other])
        keychain.saveActiveServerId("a")
        let app = AppState(apiClient: MockAPIClient(), keychain: keychain)
        app.settingsDefaults = .isolatedForTesting()
        app.loadServersFromKeychain()
        app.serverURL = active.url
        app.isAuthenticated = true
        app.currentUserId = "u1"
        if let admin { app.currentUser = user("u1", admin: admin) }
        return app
    }

    private func user(_ id: String, admin: Bool) -> UserDto {
        var policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
        policy.isAdministrator = admin
        policy.enableLiveTvManagement = admin
        var user = UserDto()
        user.id = id
        user.policy = policy
        return user
    }

    private func scan(_ id: String, _ app: AppState, _ log: Log, toasts: ToastCenter,
                      nav: SettingsNavCoordinator = .init(), refresh: @escaping @MainActor () async -> Void = {}) async {
        await LiveTvSetupLinkRun(
            appState: app, settingsNav: nav, toasts: toasts, loc: loc,
            refreshAccount: { log.refreshed += 1; await refresh() },
            ask: { log.asked.append($0.id) }, open: { log.opened += 1 }
        ).run(id)
    }

    @Test func aManagerGoesStraightToTheSetup() async throws {
        let app = try makeApp(), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts)
        #expect(log.opened == 1)
        #expect(log.refreshed == 0)
        #expect(toasts.current == nil)
    }

    /// A cold launch: the account's rights arrive after the scan.
    @Test func rightsNotReadYetAreWaitedFor() async throws {
        let app = try makeApp(admin: nil), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts) { app.currentUser = user("u1", admin: true) }
        #expect(log.refreshed == 1)
        #expect(log.opened == 1)
    }

    /// Offline: said now — never an assistant opening by itself minutes later.
    @Test func rightsThatCannotBeReadEndTheScan() async throws {
        let app = try makeApp(admin: nil), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts)
        #expect(log.refreshed == 1)
        #expect(log.opened == 0)
        #expect(toasts.current?.title == loc.localized("error.network"))
    }

    @Test func anotherAccountMeanwhileEndsTheScanInSilence() async throws {
        let app = try makeApp(admin: nil), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts) {
            app.currentUserId = "u3"
            app.currentUser = user("u3", admin: true)
        }
        #expect(log.opened == 0)
        #expect(toasts.current == nil)
    }

    @Test func aMissingServerIdIsLearntOnceAndKept() async throws {
        let app = try makeApp(serverID: nil), log = Log(), toasts = ToastCenter()
        app.publicPing = { _ in .online(name: "A", version: "10.11.0", serverID: linkedDashed) }
        await scan(linkedId, app, log, toasts: toasts)
        #expect(log.opened == 1)
        #expect(app.servers.first { $0.id == "a" }?.serverID == linkedDashed)

        let deaf = try makeApp(serverID: nil)
        deaf.publicPing = { _ in .offline }
        await scan(linkedId, deaf, log, toasts: toasts)
        #expect(log.opened == 1)
        #expect(log.asked.isEmpty)
        #expect(toasts.current?.title == loc.localized("error.network"))
    }

    @Test func refusalsAreSentences() async throws {
        let log = Log(), toasts = ToastCenter()
        await scan(linkedId, try makeApp(admin: false), log, toasts: toasts)
        #expect(toasts.current?.title == loc.localized("liveTvLink.notManager"))
        await scan(String(repeating: "a", count: 32), try makeApp(), log, toasts: toasts)
        #expect(toasts.current?.title == loc.localized("liveTvLink.signInFirst"))
        #expect(log.opened == 0)
        #expect(log.asked.isEmpty)
    }

    @Test func anotherServerIsOnlyAskedFor() async throws {
        let app = try makeApp(), log = Log(), toasts = ToastCenter()
        await scan(otherId, app, log, toasts: toasts)
        #expect(log.asked == ["b"])
        #expect(log.opened == 0)
        #expect(app.activeServerId == "a")
    }

    #if os(iOS)
    @Test func theLinkIsKeptForTheRootAndEachScanIsNew() throws {
        let app = try makeApp()
        let url = try #require(DeepLinkRoute.liveTvSetupURL(serverId: linkedDashed))
        app.handleDeepLink(url)
        let first = try #require(app.pendingLiveTvSetupLink)
        #expect(first.serverId == linkedId)
        app.handleDeepLink(url)
        #expect(app.pendingLiveTvSetupLink != first)
        #expect(app.pendingDeepLinkItemId == nil)
        #expect(app.pendingDeepLinkTabId == nil)
    }
    #else
    @Test func theAppleTVDoesNothingWithTheLink() throws {
        let app = try makeApp()
        app.handleDeepLink(try #require(DeepLinkRoute.liveTvSetupURL(serverId: linkedId)))
        #expect(app.pendingLiveTvSetupLink == nil)
        #expect(app.pendingDeepLinkTabId == nil)
    }
    #endif
}

/// The code the Apple TV shows: read back by the system's own detector, at
/// its size and at a third of it (a phone far from the TV).
@Suite("Live TV setup link — QR code")
struct LiveTvSetupQRCodeTests {
    private let payload = "jellyglass://live-tv-setup/\(linkedId)"

    private func decoded(_ image: CGImage, scale: CGFloat = 1) -> [String] {
        let ciImage = CIImage(cgImage: image).transformed(by: .init(scaleX: scale, y: scale))
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: ciImage) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    @Test func itReadsBackAtItsSizeAndFarAway() throws {
        #expect(DeepLinkRoute.liveTvSetupURL(serverId: linkedId)?.absoluteString == payload)
        let image = try #require(QRCodeImage.make(payload, pixelsPerModule: 24))
        #expect(decoded(image) == [payload])
        #expect(decoded(image, scale: 1.0 / 3) == [payload])
    }

    /// Whole pixels per module, the 4-module quiet zone white all around.
    @Test func itsGeometry() throws {
        let modules = try #require(QRCodeImage.modules(payload))
        #expect(modules.count == 33)
        #expect(modules.allSatisfy { $0.count == 33 })
        // The corner patterns: 7 dark modules along the first row, then light.
        #expect(modules[0][0..<7].allSatisfy { $0 })
        #expect(!modules[0][7])
        // None at the bottom right: the code is neither flipped nor turned.
        #expect(!(modules[32][26..<33].allSatisfy { $0 }))
        let image = try #require(QRCodeImage.make(payload, pixelsPerModule: 24))
        #expect(image.width == (33 + 2 * QRCodeImage.quietZone) * 24)
        #expect(image.height == image.width)
        let data = try #require(image.dataProvider?.data as Data?)
        let quiet = QRCodeImage.quietZone * 24
        #expect(data.prefix(quiet * image.bytesPerRow).allSatisfy { $0 == 255 })
        #expect(data[quiet * image.bytesPerRow + quiet] == 0)
        #expect(Set(data).isSubset(of: [0, 255]))
    }
}

// MARK: - The Apple TV follows

@Suite("Live TV setup follow — reading")
struct LiveTvSetupFollowReadingTests {
    @Test func aSourceWithAChannelIsASetup() {
        var reading = LiveTvSetupFollowReading()
        #expect(reading.read(sources: [], hasChannels: nil, at: .zero) == .keepWatching)
        #expect(reading.read(sources: ["s"], hasChannels: false, at: .seconds(5)) == .keepWatching)
        #expect(reading.read(sources: ["s"], hasChannels: true, at: .seconds(10)) == .finished(hasChannels: true))
    }

    /// The iPhone takes a list without channels back: not a success, and the
    /// next list starts its own minute.
    @Test func aListTakenBackIsForgotten() {
        var reading = LiveTvSetupFollowReading()
        #expect(reading.read(sources: ["bad"], hasChannels: false, at: .zero) == .keepWatching)
        #expect(reading.sawSource)
        #expect(reading.read(sources: [], hasChannels: nil, at: .seconds(5)) == .keepWatching)
        #expect(!reading.sawSource)
        #expect(reading.read(sources: ["good"], hasChannels: false, at: .seconds(61)) == .keepWatching)
        #expect(reading.read(sources: ["good"], hasChannels: false, at: .seconds(120)) == .keepWatching)
        #expect(reading.read(sources: ["good"], hasChannels: false, at: .seconds(121)) == .finished(hasChannels: false))
        // Taken back, the SAME id added again: a new minute too.
        var again = LiveTvSetupFollowReading()
        _ = again.read(sources: ["s"], hasChannels: nil, at: .zero)
        _ = again.read(sources: [], hasChannels: nil, at: .seconds(5))
        #expect(again.read(sources: ["s"], hasChannels: nil, at: .seconds(65)) == .keepWatching)
    }

    /// The count unreadable, or not to be trusted (a capped account): the
    /// same source a minute on is enough.
    @Test func anUnknownCountWaitsAMinute() {
        var reading = LiveTvSetupFollowReading()
        #expect(reading.read(sources: ["s"], hasChannels: nil, at: .seconds(10)) == .keepWatching)
        #expect(reading.read(sources: ["s"], hasChannels: nil, at: .seconds(69)) == .keepWatching)
        #expect(reading.read(sources: ["s"], hasChannels: nil, at: .seconds(70)) == .finished(hasChannels: false))
    }
}

@MainActor
@Suite("Live TV setup follow — run")
struct LiveTvSetupFollowRunTests {
    private let source = LiveTvSource(id: "s", kind: .m3u, url: "http://h/l.m3u", friendlyName: nil, tunerCount: 0)

    /// The server, the clock and the rest of the app, scripted per turn: a
    /// turn is one read then one 5 s wait. `script` runs before each read.
    @MainActor private final class Bench {
        var sources: [LiveTvSource] = []
        var channels = 0
        var fails = false
        var isAdding = false
        var isCurrent = true
        var turn = 0
        var reads = 0
        var counts = 0
        let lastTurn: Int
        let script: (Bench, Int) -> Void

        init(lastTurn: Int = 40, _ script: @escaping (Bench, Int) -> Void) {
            self.lastTurn = lastTurn
            self.script = script
            script(self, 0)
        }

        func follow() -> LiveTvSetupFollow {
            LiveTvSetupFollow(sleep: {
                self.turn += 1
                if self.turn > self.lastTurn { throw CancellationError() }
                self.script(self, self.turn)
            }, now: { .seconds(5 * self.turn) })
        }

        var source: LiveTvSetupFollow.Source {
            .init(sources: {
                self.reads += 1
                if self.fails { throw URLError(.timedOut) }
                return self.sources
            }, countChannels: {
                self.counts += 1
                return self.channels
            }, isAddingHere: { self.isAdding }, isCurrent: { self.isCurrent })
        }
    }

    @Test func itEndsWithTheIPhonesSetup() async {
        let bench = Bench { bench, turn in
            if turn == 2 { bench.sources = [source] }
            if turn == 3 { bench.channels = 2 }
        }
        let outcome = await bench.follow().run(settling: false, bench.source)
        #expect(outcome == .init(sources: [source], hasChannels: true, addedHere: false))
        #expect(bench.turn == 3)
        // Nothing listed: the channels are not even asked for.
        #expect(bench.counts == 2)
    }

    /// Reads that fail say nothing — neither an end nor a list taken back.
    @Test func failedReadsAreSkipped() async {
        let bench = Bench { bench, turn in
            bench.sources = [source]
            bench.fails = (1..<12).contains(turn)
        }
        let outcome = await bench.follow().run(settling: false, bench.source)
        #expect(outcome?.hasChannels == false)
        // Seen at 0 s, still there at 60 s: the minute ran through the failures.
        #expect(bench.turn == 12)
    }

    /// Review focus 5: this Apple TV's own add is never read as another
    /// device's — no read during it, and no « autre appareil » after it.
    @Test func anAddMadeHereIsNotAnotherDevices() async {
        let bench = Bench { bench, turn in
            bench.isAdding = turn < 3
            bench.sources = [source]
            bench.channels = 1
        }
        let outcome = await bench.follow().run(settling: false, bench.source)
        #expect(outcome?.addedHere == true)
        #expect(bench.reads == 1)
    }

    /// …but one that FAILED here leaves the next setup to the iPhone, which is
    /// then announced.
    @Test func aFailedAddMadeHereDoesNotSilenceTheIPhones() async {
        let bench = Bench { bench, turn in
            bench.isAdding = turn < 2
            if turn == 4 { bench.sources = [source]; bench.channels = 1 }
        }
        let outcome = await bench.follow().run(settling: false, bench.source)
        #expect(outcome == .init(sources: [source], hasChannels: true, addedHere: false))
    }

    /// Another account or server meanwhile: the answer is not this server's.
    @Test func anotherSessionEndsIt() async {
        let bench = Bench { bench, turn in
            bench.sources = [source]
            bench.channels = 1
            bench.isCurrent = false
        }
        #expect(await bench.follow().run(settling: false, bench.source) == nil)
        #expect(bench.reads == 0)
        // …and one that changes DURING the read.
        let late = Bench { bench, _ in bench.sources = [source]; bench.channels = 1 }
        let outcome = await late.follow().run(settling: false, .init(
            sources: { late.isCurrent = false; return late.sources }, countChannels: late.source.countChannels,
            isAddingHere: { false }, isCurrent: { late.isCurrent }))
        #expect(outcome == nil)
        #expect(late.counts == 0)
    }

    /// Step 2: one read, followed on only when a list is already there.
    @Test func afterContinueTheServerIsReadOnceMore() async {
        let empty = Bench { _, _ in }
        #expect(await empty.follow().run(settling: true, empty.source) == nil)
        #expect(empty.reads == 1)

        let failing = Bench { bench, _ in bench.fails = true }
        #expect(await failing.follow().run(settling: true, failing.source) == nil)
        #expect(failing.reads == 1)

        let added = Bench { bench, turn in
            bench.sources = [source]
            bench.channels = turn >= 1 ? 2 : 0
        }
        #expect(await added.follow().run(settling: true, added.source)?.hasChannels == true)

        // Taken back by the iPhone: this assistant goes on.
        let takenBack = Bench { bench, turn in bench.sources = turn == 0 ? [source] : [] }
        #expect(await takenBack.follow().run(settling: true, takenBack.source) == nil)
        #expect(takenBack.reads == 2)
    }

    /// Leaving the step cancels it; coming back, the minute has not restarted.
    @Test func itStopsWithItsTaskAndRemembers() async {
        let bench = Bench(lastTurn: 5) { bench, _ in bench.sources = [source] }
        let follow = bench.follow()
        #expect(await follow.run(settling: false, bench.source) == nil)
        bench.turn = 12
        #expect(await follow.run(settling: false, bench.source)?.hasChannels == false)

        let cancelled = Bench { bench, _ in bench.sources = [source]; bench.channels = 1 }
        let task = Task { await cancelled.follow().run(settling: false, cancelled.source) }
        task.cancel()
        #expect(await task.value == nil)
        #expect(cancelled.reads == 0)
    }

    // MARK: The guide that follows the list

    /// The iPhone takes an unreadable guide back: its row goes too. A read that
    /// fails meanwhile neither clears the list nor says anything.
    @Test func aGuideTakenBackLeavesTheList() async throws {
        let api = MockAPIClient()
        let guide = try await api.addLiveTvXmltvGuide(url: "http://h/bad.xml")
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        var waits = 0, shown: [Int] = []
        await vm.followGuideAddedElsewhere(using: api, settle: 3) {
            waits += 1
            shown.append(vm.guides.count)
            api.liveTvGuidesError = waits == 1 ? URLError(.timedOut) : nil
            if waits == 2 { try await api.removeLiveTvGuide(id: guide.id) }
        }
        #expect(shown == [1, 1, 0])
        #expect(vm.guides.isEmpty)
        #expect(vm.guidesErrorMessage == nil)
    }

    @Test func aGuideAddedAfterTheListShowsByItself() async {
        let api = MockAPIClient()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        var waits = 0
        var reread: [Int] = []
        vm.onGuideRefreshEnded = { _ in await MainActor.run { reread.append(waits) } }
        await vm.followGuideAddedElsewhere(using: api, settle: 2) {
            waits += 1
            if waits == 3 { _ = try await api.addLiveTvXmltvGuide(url: "http://h/g.xml") }
        }
        #expect(vm.guides.count == 1)
        // Its refresh may be over already: read at once, then once more at the
        // end — and no « Le guide se charge… » while no run is going.
        #expect(reread == [3, 5])
        #expect(api.scheduledTasksCallCount == 2)
        #expect(vm.guideRefresh == nil)
    }

    @Test func aSetupWithoutAGuideStopsAsking() async {
        let api = MockAPIClient()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        var waits = 0
        await vm.followGuideAddedElsewhere(using: api, limit: 4) { waits += 1 }
        #expect(waits == 3)
        #expect(api.scheduledTasksCallCount == 0)

        // Another session: nothing more is asked.
        var session: String? = "a"
        vm.currentSession = { session }
        waits = 0
        await vm.followGuideAddedElsewhere(using: api) { waits += 1; session = "b" }
        #expect(waits == 1)
    }

    #if os(tvOS)
    @Test func theCoordinatorKnowsTheAddsMadeHere() {
        let nav = SettingsNavCoordinator()
        #expect(!nav.isAddingLiveTvHere)
        let form = nav.beginLiveTvFormAdd(), assistant = nav.beginLiveTvSetupAdd()
        nav.endLiveTvFormAdd(form)
        #expect(nav.isAddingLiveTvHere)
        nav.endLiveTvSetupAdd(assistant)
        #expect(!nav.isAddingLiveTvHere)
        // Neither an add nor an awaited guide outlives its account.
        _ = nav.beginLiveTvFormAdd()
        nav.awaitsGuideFromElsewhere = true
        nav.closeAccountScopedPages()
        #expect(!nav.isAddingLiveTvHere)
        #expect(!nav.awaitsGuideFromElsewhere)
    }
    #endif
}
