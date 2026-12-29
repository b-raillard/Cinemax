import Foundation
import Get
import Testing
@testable import CinemaxKit
@testable import Cinemax

@Suite("Serveur absent — quelles erreurs, quel message")
struct ServerOutageTests {
    @Test(arguments: [
        URLError.Code.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
        .cannotFindHost, .timedOut, .dnsLookupFailed
    ])
    func silentServerIsAnOutage(code: URLError.Code) {
        #expect(ServerOutage(URLError(code)) == .unreachable)
    }

    @Test(arguments: [502, 503, 504, 521, 522, 523, 524, 530])
    func proxyAnsweringForAStoppedServer(status: Int) {
        #expect(ServerOutage(APIError.unacceptableStatusCode(status)) == .stopped)
    }

    /// The server answered: asking again by itself would change nothing, and a
    /// 401 has its own path.
    @Test(arguments: [400, 401, 403, 404, 429, 500, 501, 525])
    func anAnswerIsNotAnOutage(status: Int) {
        #expect(ServerOutage(APIError.unacceptableStatusCode(status)) == nil)
    }

    @Test func otherFailuresAreNotOutages() {
        #expect(ServerOutage(URLError(.cancelled)) == nil)
        #expect(ServerOutage(URLError(.userAuthenticationRequired)) == nil)
        #expect(ServerOutage(CancellationError()) == nil)
        #expect(ServerOutage(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: ""))) == nil)
        #expect(ServerOutage(JellyfinError.contentRestricted) == nil)
    }

    @MainActor
    @Test func messages() {
        let loc = LocalizationManager()
        #expect(loc.userFacingMessage(for: URLError(.timedOut)) == loc.localized("error.network"))
        #expect(loc.userFacingMessage(for: APIError.unacceptableStatusCode(502)) == loc.localized("error.serverStopped"))
        #expect(loc.userFacingMessage(for: APIError.unacceptableStatusCode(500)) == loc.localized("error.generic"))
        #expect(loc.userFacingMessage(for: APIError.unacceptableStatusCode(401)) == loc.localized("error.sessionExpired"))
        #expect(loc.userFacingMessage(for: URLError(.userAuthenticationRequired)) == loc.localized("error.sessionExpired"))
    }

    /// « Back » = a Jellyfin that serves its pages: not a proxy's 200, nor the
    /// small server Jellyfin answers with while it starts.
    @Test(arguments: [
        (#"{"Id":"S","Version":"10.11.0","StartupWizardCompleted":true}"#, true),
        (#"{"Id":"S","Version":"10.8.0"}"#, true),
        (#"{"Id":"S","Version":"10.11.0","StartupWizardCompleted":false}"#, false),
        (#"{"status":"back soon"}"#, false),
        (#"{"Id":""}"#, false)
    ])
    func readiness(body: String, isReady: Bool) throws {
        let info = try JSONDecoder().decode(ServerReachability.PublicSystemInfoLite.self, from: Data(body.utf8))
        #expect(info.canServe == isReady)
    }
}

@Suite("Reconnexion — espacement des essais")
struct ServerReconnectScheduleTests {
    private func situation(
        _ session: String = "A|u", reach: NetworkReach = .lanCapable, foreground: Bool = true
    ) -> ServerReconnectSchedule.Situation {
        .init(session: session, reach: reach, isInForeground: foreground)
    }

    private func delays(_ schedule: inout ServerReconnectSchedule, _ count: Int) -> [Duration] {
        (0..<count).map { _ in schedule.nextDelay() }
    }

    @Test func slowsDownThenHolds() {
        var schedule = ServerReconnectSchedule()
        schedule.enter(situation())
        #expect(delays(&schedule, 7) == [3, 5, 10, 20, 30, 30, 30].map { Duration.seconds($0) })
    }

    /// The error page comes back after a reload that failed: no fresh start.
    @Test func sameSituationKeepsTheSpacing() {
        var schedule = ServerReconnectSchedule()
        schedule.enter(situation())
        _ = delays(&schedule, 3)
        schedule.enter(situation())
        #expect(schedule.nextDelay() == .seconds(20))
    }

    @Test func startOverGoesBackToTheFirstStep() {
        var schedule = ServerReconnectSchedule()
        schedule.enter(situation())
        _ = delays(&schedule, 4)
        schedule.startOver()
        #expect(schedule.nextDelay() == .seconds(3))
    }

    @Test func networkBackTestsAtOnceAndOnce() {
        var schedule = ServerReconnectSchedule()
        schedule.enter(situation())
        _ = delays(&schedule, 5)
        schedule.enter(situation(reach: .offline))
        #expect(schedule.nextDelay() == .seconds(3), "losing the network is no reason to hurry")
        schedule.enter(situation())
        #expect(delays(&schedule, 2) == [.zero, .seconds(3)])
    }

    @Test func anotherNetworkTestsAtOnce() {
        var schedule = ServerReconnectSchedule()
        schedule.enter(situation(reach: .cellularOnly))
        schedule.enter(situation(reach: .lanCapable))
        #expect(schedule.nextDelay() == .zero)
    }

    @Test func returnToTheAppTestsAtOnce() {
        var schedule = ServerReconnectSchedule()
        schedule.enter(situation())
        _ = delays(&schedule, 5)
        schedule.enter(situation(foreground: false))
        schedule.enter(situation())
        #expect(delays(&schedule, 2) == [.zero, .seconds(3)])
    }

    @Test func anotherServerOrAccountStartsOver() {
        var schedule = ServerReconnectSchedule()
        schedule.enter(situation("A|u"))
        _ = delays(&schedule, 5)
        schedule.enter(situation("B|u"))
        #expect(schedule.nextDelay() == .seconds(3))
    }
}

@MainActor
@Suite("Reconnexion — la page revient seule")
struct ServerReconnectorTests {
    private struct EndOfTest: Error {}

    /// Everything the reconnector does, in order; its waits end at once, and
    /// the loop with them after `waits`.
    @MainActor private final class Bench {
        var events: [String] = []
        /// What each test of the server answers; the last one stands.
        var answers: [Bool]
        /// Whether each reload loads the page; the last one stands.
        var loads: [Bool]
        var waits: Int
        var mayTest = true
        var onWait: ((Int) -> Void)?
        /// This wait lasts until it is cancelled; the others end at once.
        var endlessWait: Int?
        private(set) var waited: [Duration] = []

        init(answers: [Bool], loads: [Bool] = [true], waits: Int) {
            self.answers = answers
            self.loads = loads
            self.waits = waits
        }

        lazy var reconnector = ServerReconnector(
            chooseRoute: { [unowned self] in events.append("route") },
            isServerReady: { [unowned self] in
                events.append("test")
                return answers.count > 1 ? answers.removeFirst() : answers[0]
            },
            sleep: { [unowned self] delay in
                guard waited.count < waits else { throw EndOfTest() }
                waited.append(delay)
                onWait?(waited.count)
                if waited.count == endlessWait { try await untilCancelled() }
            }
        )

        private func untilCancelled() async throws {
            try await Task.sleep(for: .seconds(3600))
        }

        func reload() async -> Bool {
            events.append("reload")
            return loads.count > 1 ? loads.removeFirst() : loads[0]
        }

        func keepTrying(foreground: Bool = true) async {
            await reconnector.keepTrying(
                in: .init(session: "A|u", reach: .lanCapable, isInForeground: foreground),
                mayTest: { mayTest }, reload: { [self] in await reload() }
            )
        }
    }

    @Test("The page is reloaded only once the server answers, its address chosen again each time")
    func reloadsOnceTheServerAnswers() async {
        let bench = Bench(answers: [false, false, true], waits: 3)
        await bench.keepTrying()
        #expect(bench.waited == [.seconds(3), .seconds(5), .seconds(10)])
        #expect(bench.events == ["route", "test", "route", "test", "route", "test", "reload"])
        #expect(!bench.reconnector.isReloading)
    }

    @Test("A server that answers the test but not the page is not hammered")
    func failedReloadsKeepSpacingOut() async {
        let bench = Bench(answers: [true], loads: [false], waits: 6)
        await bench.keepTrying()
        #expect(bench.waited == [3, 5, 10, 20, 30, 30].map { Duration.seconds($0) })
        #expect(bench.events.filter { $0 == "reload" }.count == 6)
    }

    @Test("In the background: no wait, no test")
    func nothingInTheBackground() async {
        let bench = Bench(answers: [true], waits: 3)
        await bench.keepTrying(foreground: false)
        #expect(bench.waited.isEmpty)
        #expect(bench.events.isEmpty)
    }

    @Test("No test while a player or a sign-in uses the connection")
    func waitsForThePlayer() async {
        let bench = Bench(answers: [true], waits: 3)
        bench.mayTest = false
        bench.onWait = { [unowned bench] count in if count == 3 { bench.mayTest = true } }
        await bench.keepTrying()
        #expect(bench.events == ["route", "test", "reload"])
    }

    @Test("The page left the screen during a wait: nothing is sent, and it starts over next time")
    func leavingStopsEverything() async {
        let bench = Bench(answers: [false], waits: 10)
        let task = Task { await bench.keepTrying() }
        bench.onWait = { count in if count == 4 { task.cancel() } }
        await task.value
        #expect(bench.events.filter { $0 == "test" }.count == 3)

        let left = Bench(answers: [false], waits: 4)
        await left.keepTrying()
        #expect(left.reconnector.schedule.testsDone == 0)
    }

    @Test("« Réessayer » that fails cuts the long wait under way: the first step again")
    func retryCutsTheWaitUnderWay() async {
        let bench = Bench(answers: [false], loads: [false], waits: 6)
        bench.endlessWait = 5
        let task = Task { await bench.keepTrying() }
        #expect(await eventually { bench.waited.count == 5 })
        bench.reconnector.retryNow { await bench.reload() }
        #expect(await eventually { bench.waited.count == 6 })
        #expect(bench.waited.suffix(2) == [.seconds(30), .seconds(3)])
        task.cancel()
        await task.value
    }

    @Test("« Réessayer » chooses the address again, starts the spacing over, and never loads twice")
    func retryNow() async {
        let bench = Bench(answers: [false], loads: [false], waits: 4)
        let latch = TestLatch()
        let reload: @MainActor () async -> Bool = {
            await latch.wait()
            return await bench.reload()
        }
        // Pressed during the fourth wait, twice.
        bench.onWait = { [unowned bench] count in
            guard count == 4 else { return }
            bench.reconnector.retryNow(reload)
            bench.reconnector.retryNow(reload)
        }
        await bench.keepTrying()
        #expect(bench.reconnector.isReloading)
        #expect(bench.events.filter { $0 == "test" }.count == 3, "no test during the reload")

        latch.open()
        #expect(await eventually { !bench.reconnector.isReloading })
        #expect(bench.events.filter { $0 == "reload" }.count == 1)
        #expect(bench.events.suffix(2) == ["route", "reload"])
        #expect(bench.reconnector.schedule.testsDone == 0)
    }
}

@MainActor
@Suite("Reconnexion — la cause de l'erreur reste connue des pages")
struct ReconnectFailureKindTests {
    @Test func library() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        let appState = AppState.forTesting(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        await vm.reload(using: appState, loc: LocalizationManager())
        #expect(vm.loadFailure.flatMap { ServerOutage($0) } == .unreachable)
        #expect(!vm.hasPresentedContent, "nothing was shown: the page comes back through its skeleton")

        api.shouldThrow = false
        await vm.reload(using: appState, loc: LocalizationManager())
        #expect(vm.loadFailure == nil)
    }

    /// The page loaded, then the server went away: the grid of a filter that got
    /// no answer must not say that nothing matches it.
    @Test func filteredGrid() async {
        let api = MockAPIClient()
        let appState = AppState.forTesting(api: api)
        let vm = MediaLibraryViewModel(itemType: .movie)
        await vm.reload(using: appState, loc: LocalizationManager())
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        vm.sortFilter.show4KOnly = true
        await vm.applyFilter(using: appState)
        #expect(vm.filteredLoader.items.isEmpty)
        #expect(vm.filteredFailure.flatMap { ServerOutage($0) } == .unreachable)
        #expect(vm.loadFailure == nil, "the hero and the rows stay as they are")

        // Back: the same filter, still on, and a real answer — empty or not.
        api.shouldThrow = false
        await vm.reload(using: appState, loc: LocalizationManager())
        #expect(vm.sortFilter.show4KOnly)
        #expect(vm.filteredFailure == nil)
        #expect(vm.filteredLoader.hasLoadedAll)
    }

    @Test func detail() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        api.stubbedError = APIError.unacceptableStatusCode(503)
        let appState = AppState.forTesting(api: api)
        let vm = MediaDetailViewModel(itemId: "movie-1", itemType: .movie)
        await vm.load(using: appState, loc: LocalizationManager())
        #expect(vm.loadFailure.flatMap { ServerOutage($0) } == .stopped)

        api.shouldThrow = false
        await vm.load(using: appState, loc: LocalizationManager())
        #expect(vm.loadFailure == nil)
    }
}
