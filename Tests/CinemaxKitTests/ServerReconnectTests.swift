import Foundation
import Get
import JellyfinAPI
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
@Suite("Serveur absent — l'état, l'attente et le retour")
struct ServerAbsenceTests {
    private struct EndOfTest: Error {}

    /// Everything the owner does, in order; its waits end at once, and the
    /// loop with them after `waits`. Kept alive by its own closures: a loop
    /// may still run when the test ends.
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
        /// Holds the tests of the server.
        var testLatch: TestLatch?
        /// Whether a press's patience runs out at once.
        var isImpatient = false
        private(set) var waited: [Duration] = []
        private(set) var hasEnded = false
        let page = UUID()

        init(answers: [Bool], loads: [Bool] = [true], waits: Int = 0) {
            self.answers = answers
            self.loads = loads
            self.waits = waits
        }

        lazy var absence = makeAbsence()

        private func makeAbsence() -> ServerAbsence {
            let absence = ServerAbsence(
                chooseRoute: { [self] in events.append("route") },
                isServerReady: { [self] in
                    events.append("test")
                    await testLatch?.wait()
                    return answers.count > 1 ? answers.removeFirst() : answers[0]
                },
                sleep: { [self] delay in
                    guard waited.count < waits else {
                        hasEnded = true
                        throw EndOfTest()
                    }
                    waited.append(delay)
                    onWait?(waited.count)
                    if waited.count == endlessWait { try await Task.sleep(for: .seconds(3600)) }
                },
                pause: { [self] delay in
                    guard delay == ServerAbsence.pressPatience, isImpatient else {
                        return try await Task.sleep(for: .seconds(3600))
                    }
                },
                refreshPages: { [self] isFresh in events.append(isFresh ? "refresh hidden" : "refresh") }
            )
            absence.announceRefusal = { [self] in events.append("toast") }
            return absence
        }

        func enter(_ session: String = "A|u", reach: NetworkReach = .lanCapable, foreground: Bool = true) {
            absence.enter(.init(session: session, reach: reach, isInForeground: foreground)) { [self] in mayTest }
        }

        func reload() async -> Bool {
            events.append("reload")
            return loads.count > 1 ? loads.removeFirst() : loads[0]
        }

        func strand() { absence.strand(page) { [self] in await reload() } }

        /// A request that failed, and the test that confirms it.
        func fail() async {
            absence.requestFailed()
            await absence.confirmation?.value
        }

        func ended() async -> Bool { await eventually { self.hasEnded } }
    }

    /// Films shown, then the Home it replaces gone: the decor still stays out of
    /// the sign on screen.
    @Test func aPageThatLeavesKeepsTheOtherSignsPlace() {
        let absence = Bench(answers: [true]).absence
        let home = UUID(), films = UUID()
        let place = CGRect(x: 1500, y: 260, width: 390, height: 94)
        absence.placeSign(CGRect(x: 1500, y: 160, width: 390, height: 94), by: home)
        absence.placeSign(place, by: films)
        absence.placeSign(nil, by: home)
        #expect(absence.signFrame == place)
        absence.placeSign(nil, by: films)
        #expect(absence.signFrame == nil)
    }

    // MARK: Up

    @Test("A failed request says nothing by itself: the test must fail too")
    func raisedByTwoWitnesses() async {
        let slow = Bench(answers: [true])
        slow.enter()
        await slow.fail()
        #expect(!slow.absence.isAway, "the server answers the test: it is only slow")

        let gone = Bench(answers: [false])
        gone.enter()
        await gone.fail()
        #expect(gone.absence.isAway)
        #expect(gone.events == ["route", "test"])
    }

    @Test("Ten requests that fail together cost one test")
    func oneTestForAll() async {
        let bench = Bench(answers: [false])
        bench.enter()
        for _ in 0..<10 { bench.absence.requestFailed() }
        await bench.absence.confirmation?.value
        await bench.fail()
        #expect(bench.events == ["route", "test"])
    }

    @Test("Nothing is sent nor said over a player, during a sign-in, or in the background")
    func silentWhereItMust() async {
        let player = Bench(answers: [false])
        player.enter()
        player.mayTest = false
        await player.fail()
        #expect(player.events.isEmpty)
        #expect(!player.absence.isAway)

        let background = Bench(answers: [false])
        background.enter(foreground: false)
        await background.fail()
        #expect(background.events.isEmpty)
    }

    @Test("A player that opens during the test: its answer raises nothing")
    func playerOpensDuringTheTest() async {
        let bench = Bench(answers: [false])
        bench.testLatch = TestLatch()
        bench.enter()
        bench.absence.requestFailed()
        #expect(await eventually { bench.events.contains("test") })
        bench.mayTest = false
        bench.testLatch?.open()
        await bench.absence.confirmation?.value
        #expect(!bench.absence.isAway)
    }

    // MARK: Down

    @Test("The server answers: « de retour », and the pages refresh once")
    func returnsByItself() async {
        let bench = Bench(answers: [false, false, false, true], waits: 6)
        bench.enter()
        await bench.fail()
        #expect(await eventually { bench.absence.isBack })
        #expect(!bench.absence.isAway)
        #expect(bench.waited == [3, 5, 10].map { Duration.seconds($0) })
        #expect(bench.events.filter { $0 == "refresh" }.count == 1)
        #expect(bench.absence.returns == 1)
    }

    @Test("A request that gets its answer is as good as a test")
    func returnsOnAnAnswer() async {
        let bench = Bench(answers: [false])
        bench.enter()
        bench.absence.requestAnswered()
        #expect(bench.events.isEmpty, "it was not away")
        await bench.fail()
        bench.absence.requestAnswered()
        #expect(!bench.absence.isAway)
        #expect(bench.absence.isBack)
        #expect(bench.events.last == "refresh")
    }

    @Test("Another server, another account, signed out: nothing is known of it", arguments: ["B|u", "A|v", "-|-"])
    func anotherSessionForgets(session: String) async {
        let bench = Bench(answers: [false])
        bench.enter()
        await bench.fail()
        bench.enter(session)
        #expect(!bench.absence.isAway)
        #expect(!bench.absence.isBack)
        #expect(!bench.events.contains("refresh"))
    }

    @Test("The account changes during the test: the answer is about another one")
    func anotherSessionDuringTheTest() async {
        let bench = Bench(answers: [false])
        bench.testLatch = TestLatch()
        bench.enter()
        bench.absence.requestFailed()
        let confirmation = bench.absence.confirmation
        #expect(await eventually { bench.events.contains("test") })
        bench.enter("A|v")
        bench.testLatch?.open()
        await confirmation?.value
        #expect(!bench.absence.isAway)
    }

    // MARK: The wait of an error page

    @Test("An error page is reloaded once the server answers")
    func errorPageComesBack() async {
        let bench = Bench(answers: [true], loads: [true], waits: 1)
        bench.enter()
        bench.strand()
        #expect(await bench.ended())
        #expect(bench.events == ["route", "test", "reload"])
        #expect(!bench.absence.isAway && !bench.absence.isBack, "it was never said to be away")
    }

    @Test("A server that answers the test but not the page is not hammered")
    func failedReloadsKeepSpacingOut() async {
        let bench = Bench(answers: [true], loads: [false], waits: 6)
        bench.enter()
        bench.strand()
        #expect(await bench.ended())
        #expect(bench.waited == [3, 5, 10, 20, 30, 30].map { Duration.seconds($0) })
        #expect(bench.events.filter { $0 == "reload" }.count == 6)
    }

    @Test("In the background: no wait, no test")
    func nothingInTheBackground() async {
        let bench = Bench(answers: [false], waits: 3)
        bench.enter(foreground: false)
        bench.strand()
        #expect(bench.absence.schedule.testsDone == 0)
        #expect(bench.waited.isEmpty)
        #expect(bench.events.isEmpty)
    }

    @Test("No test while a player or a sign-in uses the connection")
    func waitsForThePlayer() async {
        let bench = Bench(answers: [true], waits: 3)
        bench.mayTest = false
        bench.onWait = { [unowned bench] count in if count == 3 { bench.mayTest = true } }
        bench.enter()
        bench.strand()
        #expect(await bench.ended())
        #expect(bench.events == ["route", "test", "reload"])
    }

    @Test("The page left the screen during a wait: nothing more is sent, and it starts over next time")
    func leavingStopsEverything() async {
        let bench = Bench(answers: [false], waits: 10)
        bench.endlessWait = 4
        bench.enter()
        bench.strand()
        // Its tests failed: the server is away, and that alone keeps the wait.
        #expect(await eventually { bench.waited.count == 4 })
        #expect(bench.absence.isAway)

        let left = Bench(answers: [true], loads: [false], waits: 10)
        left.endlessWait = 4
        left.enter()
        left.strand()
        #expect(await eventually { left.waited.count == 4 })
        left.absence.release(left.page)
        #expect(left.absence.schedule.testsDone == 0)
        #expect(left.events.filter { $0 == "test" }.count == 3)
    }

    // MARK: A page that shows the state

    @Test("Réglages opens: a test at once, then one every 30 s; the server is there and nothing changes")
    func watchedAndThere() async {
        let bench = Bench(answers: [true], waits: 3)
        bench.enter()
        bench.absence.watch(bench.page)
        #expect(await bench.ended())
        #expect(bench.events == ["test", "test", "test", "test"])
        #expect(bench.waited == Array(repeating: ServerAbsence.watchInterval, count: 3))
        #expect(bench.absence.sign == nil)
        #expect(bench.absence.returns == 0)
    }

    @Test("One failed test, then an answer: slow, not away")
    func watchedAndSlow() async {
        let bench = Bench(answers: [false, true], waits: 1)
        bench.endlessWait = 1
        bench.enter()
        bench.absence.watch(bench.page)
        #expect(await eventually { bench.waited.count == 1 })
        await bench.absence.confirmation?.value
        #expect(bench.events == ["test", "route", "test"])
        #expect(!bench.absence.isAway)
    }

    @Test("Two failed tests: away. Its wait then does the asking, and the return is said once")
    func watchedAndGone() async {
        let bench = Bench(answers: [false, false, false, true], waits: 3)
        bench.endlessWait = 1
        bench.enter()
        bench.absence.watch(bench.page)
        #expect(await eventually { bench.absence.isBack })
        #expect(bench.waited == [ServerAbsence.watchInterval, .seconds(3), .seconds(5)])
        #expect(bench.events == ["test", "route", "test", "route", "test", "route", "test", "refresh"])
    }

    @Test("Away already: the page adds no test of its own")
    func watchedWhileAway() async {
        let bench = Bench(answers: [false], waits: 3)
        bench.endlessWait = 1
        bench.enter()
        await bench.fail()
        #expect(await eventually { bench.waited.count == 1 })
        bench.absence.watch(bench.page)
        #expect(await bench.ended())
        // Its failed request, then the wait for the return: none at 30 s.
        #expect(bench.events == ["route", "test"])
    }

    @Test("Two pages on screen, one wait; it stops with the last of them, and starts again with a test")
    func oneWatchForTwoPages() async {
        let bench = Bench(answers: [true], waits: 5)
        bench.endlessWait = 1
        let list = UUID()
        bench.enter()
        bench.absence.watch(list)
        bench.absence.watch(bench.page)
        #expect(await eventually { bench.waited.count == 1 })
        bench.absence.unwatch(list)
        #expect(bench.absence.watching != nil)
        bench.absence.unwatch(bench.page)
        #expect(bench.absence.watching == nil)
        #expect(bench.events == ["test"])

        bench.endlessWait = 2
        bench.absence.watch(bench.page)
        #expect(await eventually { bench.waited.count == 2 })
        #expect(bench.events == ["test", "test"])
    }

    @Test("A page that leaves during its test: the answer says nothing")
    func leavesDuringTheTest() async {
        let bench = Bench(answers: [false])
        bench.testLatch = TestLatch()
        bench.enter()
        bench.absence.watch(bench.page)
        #expect(await eventually { bench.events == ["test"] })
        let watching = bench.absence.watching
        bench.absence.unwatch(bench.page)
        bench.testLatch?.open()
        await watching?.value
        #expect(bench.absence.confirmation == nil)
        #expect(!bench.absence.isAway)
    }

    @Test("Back in the foreground, or on another server: tested at once")
    func watchedAgain() async {
        let bench = Bench(answers: [true], waits: 9)
        bench.endlessWait = 1
        bench.enter()
        bench.absence.watch(bench.page)
        #expect(await eventually { bench.waited.count == 1 })
        bench.enter(foreground: false)
        #expect(bench.absence.watching == nil)
        bench.endlessWait = 2
        bench.enter()
        #expect(await eventually { bench.waited.count == 2 })
        bench.endlessWait = 3
        bench.enter("B|u")
        #expect(await eventually { bench.waited.count == 3 })
        #expect(bench.events == ["test", "test", "test"])
    }

    @Test("Nothing over a player or a sign-in, nor without a network")
    func watchesInSilence() async {
        let player = Bench(answers: [false], waits: 3)
        player.mayTest = false
        player.enter()
        player.absence.watch(player.page)
        #expect(await player.ended())
        #expect(player.events.isEmpty)

        let offline = Bench(answers: [false], waits: 3)
        offline.enter(reach: .offline)
        offline.absence.watch(offline.page)
        #expect(await offline.ended())
        #expect(offline.events.isEmpty)
        #expect(!offline.absence.isAway)
    }

    // MARK: « Réessayer »

    @Test("On the sign, « Réessayer » tests the server and cuts the long wait: the first step again")
    func retryOnTheSign() async {
        let bench = Bench(answers: [false], waits: 6)
        bench.endlessWait = 5
        bench.enter()
        await bench.fail()
        #expect(await eventually { bench.waited.count == 5 })
        bench.endlessWait = 6
        bench.absence.retryNow()
        #expect(await eventually { bench.waited.count == 6 })
        #expect(bench.waited.suffix(2) == [.seconds(30), .seconds(3)])
        #expect(bench.absence.isAway)
        bench.answers = [true]
        bench.absence.retryNow()
        #expect(await eventually { bench.absence.isBack })
        #expect(bench.events.last == "refresh")
    }

    @Test("On an error page it reloads that page, never twice, and only the hidden pages are behind")
    func retryOnAnErrorPage() async {
        let bench = Bench(answers: [false], loads: [true])
        bench.enter()
        await bench.fail()
        let latch = TestLatch()
        let reload: ServerAbsence.Reload = { await latch.wait(); return await bench.reload() }
        bench.absence.retryNow(reload)
        bench.absence.retryNow(reload)
        #expect(bench.absence.isRetrying)
        // The page's own requests are answered meanwhile: no refresh on top.
        bench.absence.requestAnswered()
        #expect(bench.absence.isAway)
        latch.open()
        #expect(await eventually { !bench.absence.isRetrying })
        #expect(bench.events.filter { $0 == "reload" }.count == 1)
        #expect(bench.events.suffix(2) == ["reload", "refresh hidden"])
        #expect(!bench.absence.isAway)
    }

    // MARK: A press

    @Test("The server is there: a press opens at once, with no test")
    func pressOpens() {
        let bench = Bench(answers: [false])
        bench.enter()
        var opened = 0
        bench.absence.open { opened += 1 }
        #expect(opened == 1)
        #expect(bench.events.isEmpty)
    }

    @Test("Away: the press asks the server first — it is back, or the toast says it is not")
    func pressAsksFirst() async {
        let bench = Bench(answers: [false, false, true])
        bench.enter()
        await bench.fail()
        var opened = 0
        bench.absence.open { opened += 1 }
        bench.absence.open { opened += 1 }
        _ = await bench.absence.press?.value
        #expect(opened == 0)
        #expect(bench.events.filter { $0 == "toast" }.count == 1, "the second press waits for the first")

        bench.absence.open { opened += 1 }
        _ = await bench.absence.press?.value
        #expect(await eventually { opened == 1 })
        #expect(!bench.absence.isAway)
    }

    @Test("Two that wait for the same answer both get it, for one test and one toast")
    func pressesShareTheAnswer() async {
        let bench = Bench(answers: [false])
        bench.enter()
        #expect(await bench.absence.admits(), "the server is there: nothing is asked")
        await bench.fail()
        let tests = bench.events.filter { $0 == "test" }.count
        async let first = bench.absence.admits()
        async let second = bench.absence.admits()
        let answers = await [first, second]
        #expect(answers == [false, false])
        #expect(bench.events.filter { $0 == "test" }.count == tests + 1)
        #expect(bench.events.filter { $0 == "toast" }.count == 1)
    }

    @Test("A server that keeps silent does not hold the press")
    func pressIsBounded() async {
        let bench = Bench(answers: [false])
        bench.enter()
        await bench.fail()
        bench.isImpatient = true
        bench.testLatch = TestLatch()
        var opened = 0
        bench.absence.open { opened += 1 }
        #expect(await eventually { bench.events.last == "test" })
        // The test ends when it is given up on, as a request does.
        bench.testLatch?.open()
        _ = await bench.absence.press?.value
        #expect(opened == 0)
        #expect(bench.events.last == "toast")
    }

    @Test("No network at all: the press asks nobody")
    func pressOffline() async {
        let bench = Bench(answers: [false])
        bench.enter(reach: .offline)
        await bench.fail()
        #expect(bench.absence.isOffline)
        let tests = bench.events.filter { $0 == "test" }.count
        bench.absence.open {}
        _ = await bench.absence.press?.value
        #expect(bench.events.last == "toast")
        #expect(bench.events.filter { $0 == "test" }.count == tests)
    }
}

/// A client on a local stub that answers as told — the hook that feeds
/// `ServerAbsence`, through the real `JellyfinClient`.
@Suite("Serveur absent — ce que disent les requêtes")
struct ServerOutcomeHookTests {
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func append(_ value: Bool) { lock.withLock { values.append(value) } }
        var all: [Bool] { lock.withLock { values } }
    }

    @Test("Nobody there is told each time, an answer once, a refusal never")
    func outcomes() {
        let api = JellyfinAPIClient()
        let told = Told()
        api.setOnServerOutcome { told.append($0) }
        api.reconnect(url: URL(string: "http://127.0.0.1:9")!, accessToken: "t")
        let client = api.getConnection()?.client

        api.noteOutcome(nil, of: client)
        #expect(told.all.isEmpty, "nothing was wrong")
        api.noteOutcome(URLError(.cannotConnectToHost), of: client)
        api.noteOutcome(APIError.unacceptableStatusCode(503), of: client)
        #expect(told.all == [false, false])
        api.noteOutcome(APIError.unacceptableStatusCode(404), of: client)
        api.noteOutcome(URLError(.cancelled), of: client)
        #expect(told.all == [false, false])
        api.noteOutcome(nil, of: client)
        api.noteOutcome(nil, of: client)
        #expect(told.all == [false, false, true])
    }

    @Test("A late answer of the previous server says nothing of this one")
    func previousConnection() {
        let api = JellyfinAPIClient()
        let told = Told()
        api.setOnServerOutcome { told.append($0) }
        api.reconnect(url: URL(string: "http://127.0.0.1:9")!, accessToken: "t")
        let previous = api.getConnection()?.client
        api.reconnect(url: URL(string: "http://127.0.0.1:10")!, accessToken: "t")
        api.noteOutcome(URLError(.timedOut), of: previous)
        #expect(told.all.isEmpty)
    }

    @Test("A refused connection reaches the hook through the real client")
    func refusedConnection() async {
        let api = JellyfinAPIClient()
        let told = Told()
        api.setOnServerOutcome { told.append($0) }
        // Port 9 (discard): nobody listens on the test machine.
        api.reconnect(url: URL(string: "http://127.0.0.1:9")!, accessToken: "t")
        _ = try? await api.getItem(userId: "u", itemId: "i")
        #expect(told.all.first == false)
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

    /// The fiche stays through an outage — but only what it may show.
    @Test("An open fiche stays when nobody answers; not once the age cap has moved")
    func detailKeptUnderItsCap() async {
        let api = MockAPIClient()
        api.getItemHandler = { _ in
            if api.shouldThrow { throw api.stubbedError }
            return BaseItemDto(id: "movie-1", name: "Film", officialRating: "R", type: .movie)
        }
        let appState = AppState.forTesting(api: api)
        let defaults = UserDefaults.isolatedForTesting()
        let vm = MediaDetailViewModel(itemId: "movie-1", itemType: .movie)
        vm.defaults = defaults
        let loc = LocalizationManager()
        await vm.load(using: appState, loc: loc)
        #expect(!vm.isAgeRestricted)

        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        await vm.load(using: appState, loc: loc)
        #expect(vm.loadFailure == nil, "the same cap: the fiche stays")
        #expect(vm.item?.id == "movie-1")
        #expect(!vm.isAgeRestricted && !vm.isLoading)

        defaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        await vm.load(using: appState, loc: loc)
        #expect(vm.isAgeRestricted, "above the new cap: closed, not playable")
        #expect(!vm.isLoading)
    }

    /// The title itself passes; its rows were read under another cap.
    @Test("Under another cap, a fiche whose title passes gives way to the error page")
    func detailUnderAnotherCap() async {
        let api = MockAPIClient()
        api.getItemHandler = { _ in
            if api.shouldThrow { throw api.stubbedError }
            return BaseItemDto(id: "movie-1", name: "Film", officialRating: "G", type: .movie)
        }
        let appState = AppState.forTesting(api: api)
        let defaults = UserDefaults.isolatedForTesting()
        let vm = MediaDetailViewModel(itemId: "movie-1", itemType: .movie)
        vm.defaults = defaults
        let loc = LocalizationManager()
        await vm.load(using: appState, loc: loc)
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        defaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        await vm.load(using: appState, loc: loc)
        #expect(!vm.isAgeRestricted)
        #expect(vm.loadFailure != nil)
    }

    @Test("The cap changes while a fiche's failing request is out: its rows do not stay")
    func detailCappedMeanwhile() async {
        let api = MockAPIClient()
        api.getItemHandler = { _ in
            await api.listGate?.wait()
            if api.shouldThrow { throw api.stubbedError }
            return BaseItemDto(id: "movie-1", name: "Film", officialRating: "G", type: .movie)
        }
        let appState = AppState.forTesting(api: api)
        let vm = MediaDetailViewModel(itemId: "movie-1", itemType: .movie)
        let defaults = UserDefaults.isolatedForTesting()
        vm.defaults = defaults
        let loc = LocalizationManager()
        await vm.load(using: appState, loc: loc)
        api.holdLists()
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        let late = Task { await vm.load(using: appState, loc: loc) }
        #expect(await eventually { vm.isLoading })
        defaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        api.listGate?.open()
        await late.value
        #expect(vm.loadFailure != nil)
    }

    @Test("Films stays when nobody answers, its grid and its place too; not under another age cap")
    func libraryKeptUnderItsCap() async {
        let api = MockAPIClient()
        api.stubbedItems = (0..<3).map { BaseItemDto(id: "m\($0)", name: "Film \($0)", type: .movie) }
        let appState = AppState.forTesting(api: api)
        appState.settingsDefaults = UserDefaults.isolatedForTesting()
        let vm = MediaLibraryViewModel(itemType: .movie)
        let loc = LocalizationManager()
        await vm.reload(using: appState, loc: loc)
        vm.sortFilter.show4KOnly = true
        await vm.applyFilter(using: appState)
        #expect(vm.hasPresentedContent)
        #expect(!vm.filteredLoader.items.isEmpty)
        let shown = vm.filteredLoader.items.map(\.id)

        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        await vm.reload(using: appState, loc: loc)
        #expect(vm.loadFailure == nil && vm.filteredFailure == nil)
        #expect(vm.heroItem != nil)
        #expect(vm.filteredLoader.items.map(\.id) == shown)
        #expect(!vm.isLoading)

        // A server that answers no is not away: today's error page.
        api.stubbedError = APIError.unacceptableStatusCode(500)
        await vm.reload(using: appState, loc: loc)
        #expect(vm.loadFailure != nil)

        api.shouldThrow = false
        await vm.reload(using: appState, loc: loc)
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        appState.settingsDefaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        await vm.reload(using: appState, loc: loc)
        #expect(vm.heroItem == nil && vm.itemsByGenre.isEmpty && vm.filteredLoader.items.isEmpty)
        #expect(vm.loadFailure != nil)
    }
}

/// The pages without a hero, one account and one cap at a time.
@MainActor
@Suite("Serveur absent — les pages gardent ce qu'elles montrent")
struct KeptPagesTests {
    private let api = MockAPIClient()
    private let appState: AppState

    init() {
        api.stubbedItems = (0..<3).map { BaseItemDto(id: "m\($0)", name: "Film \($0)", type: .movie) }
        appState = AppState.forTesting(api: api)
        appState.settingsDefaults = UserDefaults.isolatedForTesting()
    }

    /// Loaded, then nobody there, then a refusal, then nobody there under
    /// another cap.
    private func check(load: @MainActor () async -> Void, shown: @MainActor () -> Int) async {
        await load()
        #expect(shown() == 3)
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        await load()
        #expect(shown() == 3, "nobody there: the page stays")
        appState.settingsDefaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        await load()
        #expect(shown() == 0, "read without that cap")

        api.shouldThrow = false
        await load()
        #expect(shown() == 3)
        api.shouldThrow = true
        api.stubbedError = APIError.unacceptableStatusCode(500)
        await load()
        #expect(shown() == 0, "the server is there and refuses: the error page")
    }

    @Test func favourites() async {
        let vm = FavoritesViewModel()
        await check { await vm.load(using: appState) } shown: { vm.loader.items.count }
        #expect(vm.loadFailed && !vm.isLoading)
    }

    @Test func history() async {
        let vm = WatchedHistoryViewModel()
        await check { await vm.load(using: appState) } shown: { vm.loader.items.count }
        #expect(vm.loadFailed && !vm.isLoading)
    }

    @Test func collections() async {
        let vm = FolderBrowseViewModel()
        await check { await vm.load(source: .collections, using: appState) } shown: {
            if case .loaded(let folders) = vm.state { folders.count } else { 0 }
        }
    }

    @Test func playlist() async {
        api.stubbedPlaylistItems = api.stubbedItems
        let vm = PlaylistDetailViewModel()
        await check { await vm.load(playlistId: "p", using: appState) } shown: { vm.isLoaded ? vm.items.count : 0 }
    }

    @Test("« Tout voir » of the season: gone titles go, an away server keeps them")
    func season() async {
        let row = SeasonalThemeCatalogue.halloween.row!
        api.stubbedTaggedItems = api.stubbedItems
        let vm = SeasonCollectionViewModel()
        await check { await vm.load(row, using: appState) } shown: { vm.items.count }

        api.shouldThrow = false
        await vm.load(row, using: appState)
        #expect(vm.items.count == 3)
        // An answer, and it is « nothing »: not a failure.
        api.stubbedTaggedItems = []
        await vm.load(row, using: appState)
        #expect(vm.items.isEmpty)
    }

    /// Asked without a cap, answered once a child has the device: neither the
    /// answer nor, when nobody answered, the old content may stay.
    private func checkLate(load: @escaping @MainActor () async -> Void, shown: @MainActor () -> Int) async {
        for isAway in [false, true] {
            api.shouldThrow = false
            appState.settingsDefaults.set(0, forKey: SettingsKey.privacyMaxContentAge)
            await load()
            #expect(shown() == 3)
            api.holdLists()
            let late = Task { await load() }
            #expect(await eventually { api.isHeldAtGate })
            appState.settingsDefaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
            api.shouldThrow = isAway
            api.stubbedError = URLError(.cannotConnectToHost)
            api.listGate?.open()
            api.listGate = nil
            await late.value
            #expect(shown() == 0, "\(isAway ? "nobody answered" : "a late answer")")
        }
    }

    @Test func person() async {
        api.stubbedPersonItems = api.stubbedItems
        let vm = PersonDetailViewModel()
        let seerr = PersonDetailSeerrModel()
        let loc = LocalizationManager()
        await check {
            await vm.load(personId: "p", force: true, seerr: seerr, using: appState, loc: loc)
        } shown: { vm.errorMessage == nil ? vm.movies.count : 0 }
    }

    @Test("A page that answers late, for another age cap")
    func lateAnswers() async {
        let folder = FolderBrowseViewModel()
        await checkLate { await folder.load(source: .collections, using: appState) } shown: {
            if case .loaded(let folders) = folder.state { folders.count } else { 0 }
        }
        await folder.loadIfNeeded(source: .collections, using: appState)
        api.shouldThrow = false
        await folder.loadIfNeeded(source: .collections, using: appState)
        #expect(folder.isLoaded, "asked again when next seen")

        api.stubbedPlaylistItems = api.stubbedItems
        let playlist = PlaylistDetailViewModel()
        await checkLate { await playlist.load(playlistId: "p", using: appState) } shown: {
            playlist.isLoaded ? playlist.items.count : 0
        }
    }

    @Test func lateSeason() async {
        api.stubbedTaggedItems = api.stubbedItems
        let vm = SeasonCollectionViewModel()
        await checkLate { await vm.load(SeasonalThemeCatalogue.halloween.row!, using: appState) } shown: { vm.items.count }
    }

    @Test func latePerson() async {
        api.stubbedPersonItems = api.stubbedItems
        let vm = PersonDetailViewModel()
        let seerr = PersonDetailSeerrModel()
        let loc = LocalizationManager()
        await checkLate {
            await vm.load(personId: "p", force: true, seerr: seerr, using: appState, loc: loc)
        } shown: { vm.movies.count }
    }

    @Test func lateGrids() async {
        let favourites = FavoritesViewModel()
        await checkLate { await favourites.load(using: appState) } shown: { favourites.loader.items.count }
        let history = WatchedHistoryViewModel()
        await checkLate { await history.load(using: appState) } shown: { history.loader.items.count }
    }

    @Test func lateLibrary() async {
        api.stubbedTotalCount = 3
        let vm = MediaLibraryViewModel(itemType: .movie)
        let loc = LocalizationManager()
        await checkLate { await vm.reload(using: appState, loc: loc) } shown: {
            vm.hasPresentedContent || vm.heroItem != nil ? vm.totalCount : 0
        }
    }

    @Test func lateHome() async {
        api.stubbedLatestItems = api.stubbedItems
        let vm = HomeViewModel(defaults: appState.settingsDefaults)
        await checkLate { await vm.load(using: appState) } shown: { vm.latestItems.count }
    }

    @Test("Back to the first page: the list stays until it answers, the newest call wins")
    func loaderReload() async {
        let loader = PaginatedLoader<Int>(pageSize: 2) { String($0) }
        await loader.loadMore { _ in ([1, 2], 4) }
        await loader.loadMore { _ in ([3, 4], 4) }
        let latch = TestLatch()
        var hasAsked = false
        let old = Task {
            await loader.reload(keepsOn: { _ in true }) { _ in
                hasAsked = true
                await latch.wait()
                return ([9], 1)
            }
        }
        #expect(await eventually { hasAsked })
        #expect(loader.items == [1, 2, 3, 4])
        await loader.reload(keepsOn: { _ in true }) { start in
            #expect(start == 0)
            return ([5, 6], 3)
        }
        latch.open()
        await old.value
        #expect(loader.items == [5, 6])
        #expect(!loader.hasLoadedAll && !loader.isLoadingMore)
        await loader.loadMore { start in
            #expect(start == 2)
            return ([7], 0)
        }
        #expect(loader.items == [5, 6, 7])
        #expect(loader.hasLoadedAll)
    }
}

@MainActor
@Suite("Contenu gardé — pour qui il a été lu")
struct ContentScopeTests {
    @Test func anotherAccountOrCapEmptiesThePage() {
        let appState = AppState.forTesting(api: MockAPIClient())
        let defaults = UserDefaults.isolatedForTesting()
        var loads = ContentLoads()
        func leavesAnother() -> Bool { loads.begin(ContentScope(appState, defaults: defaults)).replacesAnother }
        #expect(!leavesAnother(), "nothing was on screen")
        #expect(!leavesAnother())
        defaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        #expect(leavesAnother())
        #expect(!leavesAnother())
        appState.currentUserId = "another"
        #expect(leavesAnother())
    }

    @Test func whatALoadEndsOn() {
        let appState = AppState.forTesting(api: MockAPIClient())
        let defaults = UserDefaults.isolatedForTesting()
        let asked = ContentScope(appState, defaults: defaults)
        defaults.set(10, forKey: SettingsKey.privacyMaxContentAge)
        let capped = ContentScope(appState, defaults: defaults)
        let nobody = URLError(.cannotConnectToHost), refusal = APIError.unacceptableStatusCode(500)
        var loads = ContentLoads()
        let old = loads.begin(asked)
        #expect(loads.verdict(of: old, now: asked) == .show)
        #expect(loads.verdict(of: old, failure: nobody, now: asked) == .keep)
        #expect(loads.verdict(of: old, failure: nobody, hasContent: false, now: asked) == .fail)
        #expect(loads.verdict(of: old, failure: refusal, now: asked) == .fail)
        #expect(loads.verdict(of: old, now: capped) == .clear)
        #expect(loads.verdict(of: old, failure: nobody, now: capped) == .clear)
        let newest = loads.begin(asked)
        #expect(loads.verdict(of: old, now: asked) == .drop)
        #expect(loads.verdict(of: old, failure: nobody, now: capped) == .drop)
        #expect(loads.verdict(of: newest, now: asked) == .show)
    }
}
