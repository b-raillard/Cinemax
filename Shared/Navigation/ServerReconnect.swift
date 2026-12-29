import CinemaxKit
import SwiftUI

/// When the next automatic test of a silent server is due. Pure.
///
/// A few seconds at first (a server that restarts, a Wi-Fi that hiccups), then
/// slower, never slower than the last step: whoever is waiting in front of the
/// page gets it back within half a minute of the server's return.
struct ServerReconnectSchedule: Equatable {
    static let steps: [Duration] = [.seconds(3), .seconds(5), .seconds(10), .seconds(20), .seconds(30)]

    /// What decides whether, and how soon, the app tries.
    struct Situation: Equatable {
        /// Server and account: the wait for one says nothing about another.
        var session: String
        var reach: NetworkReach
        var isInForeground: Bool
    }

    /// Tests spent since the last fresh start — a page that loaded,
    /// « Réessayer », another server or account, a return.
    private(set) var testsDone = 0
    private var isDueNow = false
    private var situation: Situation?

    /// Records where the app stands. Back in the foreground or back on a
    /// network, the next test is due at once; any other server or account
    /// starts from the first step.
    mutating func enter(_ now: Situation) {
        defer { situation = now }
        guard let before = situation, before != now else { return }
        startOver()
        let isBack = !before.isInForeground && now.isInForeground
        let networkMoved = before.reach != now.reach && now.reach != .offline
        isDueNow = before.session == now.session && (isBack || networkMoved)
    }

    /// The wait before the next test, which it counts.
    mutating func nextDelay() -> Duration {
        if isDueNow {
            isDueNow = false
            return .zero
        }
        let delay = Self.steps[min(testsDone, Self.steps.count - 1)]
        testsDone += 1
        return delay
    }

    /// Back to the first step. A test already due stays due.
    mutating func startOver() {
        testsDone = 0
    }
}

/// Brings ONE page back when its server answers again. Held by the page, not
/// by its error view (`ServerErrorView`): a reload takes that view down, and a
/// reload that fails must find the spacing where it was.
@MainActor
final class ServerReconnector {
    private(set) var schedule = ServerReconnectSchedule()
    /// The page is reloading — asked by the viewer or by a test.
    private(set) var isReloading = false
    /// The wait before the next test, which « Réessayer » cuts short.
    private var wait: Task<Void, any Error>?

    private let isServerReady: @MainActor () async -> Bool
    private let chooseRoute: @MainActor () async -> Void
    private let sleep: @MainActor (Duration) async throws -> Void

    init(
        chooseRoute: @escaping @MainActor () async -> Void = {
            await ServerRouteController.shared.evaluate(.retry)
        },
        isServerReady: @escaping @MainActor () async -> Bool = {
            guard let url = ServerRouteController.shared.activeDialURL else { return false }
            return await ServerReachability.isReady(url: url)
        },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.chooseRoute = chooseRoute
        self.isServerReady = isServerReady
        self.sleep = sleep
    }

    /// Tests the server, spaced out, and reloads the page once it answers.
    /// Runs until cancelled: by the page leaving the screen, by the reload
    /// taking the error view down, or by a new situation. It goes on after a
    /// reload that failed — a failure as quick as a refusal may never have
    /// taken the view down, and nothing else would start the wait again.
    /// `mayTest`: not while a player or a sign-in is using the connection.
    func keepTrying(
        in situation: ServerReconnectSchedule.Situation,
        mayTest: @MainActor () -> Bool,
        reload: @escaping @MainActor () async -> Bool
    ) async {
        schedule.enter(situation)
        guard situation.isInForeground else { return }
        while !Task.isCancelled {
            let delay = schedule.nextDelay()
            let wait = Task { try await sleep(delay) }
            self.wait = wait
            do {
                try await withTaskCancellationHandler { try await wait.value } onCancel: { wait.cancel() }
            } catch {
                // Cut short by « Réessayer »: a new wait, from the first step.
                if wait.isCancelled, !Task.isCancelled { continue }
                // Left while waiting: back on the page, the first step again.
                if !isReloading { schedule.startOver() }
                return
            }
            guard !Task.isCancelled else { return }
            guard !isReloading, mayTest() else { continue }
            // LAN or Internet, decided again at each test: the address that
            // was in use may not be the one that comes back.
            await chooseRoute()
            guard !Task.isCancelled, await isServerReady() else { continue }
            guard !Task.isCancelled, !isReloading, mayTest() else { continue }
            await run(reload).value
        }
    }

    /// « Réessayer »: the address is chosen again, the page reloads, and the
    /// spacing starts over if that fails — the wait under way included, which
    /// a failure too quick to take the error view down would leave running.
    func retryNow(_ reload: @escaping @MainActor () async -> Bool) {
        guard !isReloading else { return }
        run(startsOver: true) { [chooseRoute] in
            await chooseRoute()
            return await reload()
        }
    }

    /// `reload` says whether the page loaded: if not, the spacing goes on from
    /// where it was. On a task of its own, never the error view's: the reload
    /// takes that view down, and would cancel itself.
    @discardableResult
    private func run(
        startsOver: Bool = false, _ reload: @escaping @MainActor () async -> Bool
    ) -> Task<Void, Never> {
        isReloading = true
        return Task {
            let hasLoaded = await reload()
            if hasLoaded || startsOver { schedule.startOver() }
            isReloading = false
            if startsOver { wait?.cancel() }
        }
    }
}

/// The error state of a page fed by the server: `ErrorStateView`, which also
/// comes back by itself when the reason is that the server is not there
/// (`ServerOutage`). While it is ON SCREEN and the app in the foreground, a
/// light test is sent, spaced out (`ServerReconnectSchedule`), and the page
/// reloads once the server answers. Any other failure only has « Réessayer ».
struct ServerErrorView: View {
    let failure: any Error
    let reconnector: ServerReconnector
    /// Loads the page again; `true` when it loaded.
    let reload: @MainActor () async -> Bool

    @Environment(AppState.self) private var appState
    @Environment(NetworkMonitor.self) private var network
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.scenePhase) private var scenePhase

    private var outage: ServerOutage? { ServerOutage(failure) }

    /// `nil`: a failure that waiting would not mend.
    private var situation: ServerReconnectSchedule.Situation? {
        guard outage != nil else { return nil }
        return ServerReconnectSchedule.Situation(
            session: "\(appState.activeServerId ?? "-")|\(appState.currentUserId ?? "-")",
            reach: network.reach,
            isInForeground: scenePhase != .background
        )
    }

    var body: some View {
        ErrorStateView(
            message: loc.userFacingMessage(for: failure),
            retryTitle: loc.localized("action.retry"),
            // The cloud claims a cause: only when the server was not there.
            illustration: outage == nil ? nil : .offline,
            note: outage == nil ? nil : loc.localized("error.keepsTrying")
        ) {
            reconnector.retryNow(reload)
        }
        .task(id: situation) {
            guard let situation else { return }
            await reconnector.keepTrying(in: situation, mayTest: {
                !appState.isSignInInFlight && !RemotePlaystateRouter.shared.hasActivePlayer
            }, reload: reload)
        }
    }
}
