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

/// Whether the server is there, for the whole app: the ONE outage state, the
/// ONE wait for its return, and what every page says and does meanwhile.
///
/// Raised by a request that failed because nobody was there (`ServerOutage`,
/// told by the API client: `ServerAPI.setOnServerOutcome`) AND a light test
/// that fails too — never by a slow server, a refusal or a cancelled load.
/// Lowered by the first test, or the first request, that gets an answer: the
/// pages then refresh through `.cinemaxShouldRefreshCatalogue`.
///
/// Told where the app stands by `ServerAbsenceRunner`, mounted at the root.
@MainActor @Observable
final class ServerAbsence {
    static let shared = ServerAbsence()

    typealias Reload = @MainActor () async -> Bool

    /// What the pages show (`serverAbsenceSign`).
    enum Sign: Equatable {
        case away, offline, back

        var titleKey: String {
            switch self {
            case .away: "outage.title"
            case .offline: "outage.offline.title"
            case .back: "outage.back"
            }
        }
    }

    var sign: Sign? {
        if isAway { return isOffline ? .offline : .away }
        return isBack ? .back : nil
    }

    static func refusalKey(isOffline: Bool) -> String { isOffline ? "outage.toast.offline" : "outage.toast" }

    /// Where the sign stands on screen: the season's near decor stays out.
    private(set) var signFrame: CGRect?
    @ObservationIgnored private var signPage: UUID?

    /// `nil`: this page shows the sign no more. A page that leaves speaks after
    /// the one that takes its place, and takes away its own sign only.
    func placeSign(_ frame: CGRect?, by page: UUID) {
        guard frame != nil || signPage == page else { return }
        signPage = page
        if signFrame != frame { signFrame = frame }
    }

    /// Nobody answers.
    private(set) var isAway = false
    /// « Serveur de retour », for a few seconds.
    private(set) var isBack = false
    /// The device itself has no network.
    private(set) var isOffline = false
    /// « Réessayer » is at work.
    private(set) var isRetrying = false
    /// Moves with each return, for the pages that listen to no notification.
    private(set) var returns = 0

    @ObservationIgnored private(set) var schedule = ServerReconnectSchedule()
    /// The error pages on screen: each one's reload, `true` when it loaded.
    @ObservationIgnored private var strandedPages: [UUID: Reload] = [:]
    @ObservationIgnored private var situation: ServerReconnectSchedule.Situation?
    /// Not while a player or a sign-in is using the connection.
    @ObservationIgnored private var mayTest: @MainActor () -> Bool = { false }
    /// Says « lecture impossible » — the root's toast.
    @ObservationIgnored var announceRefusal: @MainActor () -> Void = {}

    @ObservationIgnored private var loop: Task<Void, Never>?
    /// The wait before the next test, which « Réessayer » cuts short.
    @ObservationIgnored private var wait: Task<Void, any Error>?
    /// The test that confirms a failed request.
    @ObservationIgnored private(set) var confirmation: Task<Void, Never>?
    /// The test of a press (`open`).
    @ObservationIgnored private(set) var press: Task<Bool, Never>?
    @ObservationIgnored private var backSign: Task<Void, Never>?
    /// The pages on screen that say whether the server is there.
    @ObservationIgnored private var watchers: Set<UUID> = []
    @ObservationIgnored private(set) var watching: Task<Void, Never>?

    /// Between two tests for a page that shows the state.
    static let watchInterval: Duration = .seconds(30)
    /// How long a press may wait for the server's answer.
    static let pressPatience: Duration = .milliseconds(2500)
    private static let backDuration: Duration = .seconds(3)

    private let isServerReady: @MainActor () async -> Bool
    private let chooseRoute: @MainActor () async -> Void
    private let sleep: @MainActor (Duration) async throws -> Void
    /// The two short delays, apart from the spaced wait.
    private let pause: @MainActor (Duration) async throws -> Void
    private let refreshPages: @MainActor (_ visiblePageIsFresh: Bool) -> Void

    init(
        chooseRoute: @escaping @MainActor () async -> Void = {
            await ServerRouteController.shared.evaluate(.retry)
        },
        isServerReady: @escaping @MainActor () async -> Bool = {
            guard let url = ServerRouteController.shared.activeDialURL else { return false }
            return await ServerReachability.isReady(url: url)
        },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        pause: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        refreshPages: @escaping @MainActor (Bool) -> Void = { visiblePageIsFresh in
            NotificationCenter.default.post(
                name: .cinemaxShouldRefreshCatalogue, object: nil,
                userInfo: [ServerAbsence.visiblePageIsFreshKey: visiblePageIsFresh])
        }
    ) {
        self.chooseRoute = chooseRoute
        self.isServerReady = isServerReady
        self.sleep = sleep
        self.pause = pause
        self.refreshPages = refreshPages
    }

    // MARK: Where the app stands

    func enter(_ now: ServerReconnectSchedule.Situation, mayTest: @escaping @MainActor () -> Bool) {
        self.mayTest = mayTest
        guard now != situation else { return }
        if let situation, situation.session != now.session { forget() }
        situation = now
        if isOffline != (now.reach == .offline) { isOffline.toggle() }
        schedule.enter(now)
        loop?.cancel()
        loop = nil
        updateLoop()
        watching?.cancel()
        watching = nil
        updateWatch()
    }

    /// Another server, another account, signed out: what was known says nothing
    /// about the next one.
    private func forget() {
        confirmation?.cancel()
        confirmation = nil
        press?.cancel()
        press = nil
        backSign?.cancel()
        if isAway { isAway = false }
        if isBack { isBack = false }
    }

    // MARK: What the requests say

    /// A request found nobody. A test confirms before anything is said.
    func requestFailed() {
        guard !isAway, !isRetrying, confirmation == nil, situation?.isInForeground == true, mayTest() else { return }
        confirmation = Task {
            let isReady = await test()
            guard !Task.isCancelled else { return }
            confirmation = nil
            guard !isReady, situation?.isInForeground == true, mayTest() else { return }
            goAway()
        }
    }

    /// A request got its answer.
    func requestAnswered() {
        guard isAway, !isRetrying else { return }
        comeBack()
    }

    private func goAway() {
        guard !isAway else { return }
        backSign?.cancel()
        if isBack { isBack = false }
        isAway = true
        updateLoop()
    }

    /// `visiblePageIsFresh`: the page on screen has just loaded.
    private func comeBack(visiblePageIsFresh: Bool = false) {
        guard isAway else { return }
        isAway = false
        isBack = true
        returns &+= 1
        schedule.startOver()
        updateLoop()
        backSign = Task {
            try? await pause(Self.backDuration)
            guard !Task.isCancelled else { return }
            isBack = false
        }
        refreshPages(visiblePageIsFresh)
    }

    /// LAN or Internet, decided again at each test: the address that was in
    /// use may not be the one that comes back.
    private func test() async -> Bool {
        await chooseRoute()
        guard !Task.isCancelled else { return false }
        return await isServerReady()
    }

    // MARK: A page that shows the state

    /// This page says whether the server is there: with nothing on it that
    /// asks the server, only a test can prove it wrong.
    func watch(_ page: UUID) {
        watchers.insert(page)
        updateWatch()
    }

    /// It left the screen.
    func unwatch(_ page: UUID) {
        watchers.remove(page)
        updateWatch()
    }

    private func updateWatch() {
        guard situation?.isInForeground == true, !watchers.isEmpty else {
            watching?.cancel()
            watching = nil
            return
        }
        guard watching == nil else { return }
        watching = Task { await keepWatching() }
    }

    /// Asks the address in use, at once then spaced out. A test that fails is
    /// one witness, like any request that found nobody. While the server is
    /// away, the wait for its return does the asking.
    private func keepWatching() async {
        while !Task.isCancelled {
            if loop == nil, confirmation == nil, !isOffline, !isRetrying, mayTest() {
                let isReady = await isServerReady()
                guard !Task.isCancelled else { return }
                if !isReady { requestFailed() }
            }
            do { try await sleep(Self.watchInterval) } catch { return }
        }
    }

    // MARK: The wait

    /// An error page is on screen: it is reloaded when the server answers.
    func strand(_ page: UUID, reload: @escaping Reload) {
        strandedPages[page] = reload
        updateLoop()
    }

    /// It left the screen, taken down by its reload or by the viewer.
    func release(_ page: UUID) {
        strandedPages[page] = nil
        updateLoop()
    }

    private func updateLoop() {
        guard situation?.isInForeground == true, isAway || !strandedPages.isEmpty else {
            guard loop != nil else { return }
            loop?.cancel()
            loop = nil
            // Left while waiting: back on the page, the first step again.
            if !isRetrying, !isReloading { schedule.startOver() }
            return
        }
        guard loop == nil else { return }
        loop = Task { await keepTrying() }
    }

    /// A stranded page is loading again after a test that passed.
    @ObservationIgnored private var isReloading = false

    /// Tests the server, spaced out, for as long as somebody needs it.
    private func keepTrying() async {
        while !Task.isCancelled {
            let delay = schedule.nextDelay()
            let wait = Task { try await sleep(delay) }
            self.wait = wait
            do {
                try await withTaskCancellationHandler { try await wait.value } onCancel: { wait.cancel() }
            } catch {
                // Cut short by « Réessayer »: a new wait, from the first step.
                if wait.isCancelled, !Task.isCancelled { continue }
                return
            }
            guard !Task.isCancelled else { return }
            guard !isRetrying, !isReloading, mayTest() else { continue }
            let isReady = await test()
            guard !Task.isCancelled, !isRetrying, mayTest() else { continue }
            guard isReady else {
                goAway()
                continue
            }
            if isAway {
                comeBack()
            } else {
                await reloadStrandedPages()
            }
        }
    }

    /// On a task of its own: a reload takes its error page down, which ends
    /// the loop that asked for it. A page that fails again finds the spacing
    /// where it was.
    private func reloadStrandedPages() async {
        let reloads = Array(strandedPages.values)
        isReloading = true
        await Task {
            var haveLoaded = true
            for reload in reloads where await !reload() { haveLoaded = false }
            if haveLoaded { schedule.startOver() }
            isReloading = false
        }.value
    }

    /// « Réessayer »: the address is chosen again and the spacing starts over.
    /// On an error page, `reload` is that page's; on the sign there is none,
    /// and the server is tested.
    func retryNow(_ reload: Reload? = nil) {
        guard !isRetrying, !isReloading else { return }
        isRetrying = true
        Task {
            let hasAnswered: Bool
            if let reload {
                await chooseRoute()
                hasAnswered = await reload()
            } else {
                hasAnswered = await test()
            }
            isRetrying = false
            schedule.startOver()
            wait?.cancel()
            if hasAnswered { comeBack(visiblePageIsFresh: reload != nil) }
        }
    }

    // MARK: A press

    /// Opens something that needs the server — a player, a title's page.
    func open(_ action: @escaping @MainActor () -> Void) {
        guard isAway else { return action() }
        guard press == nil else { return }
        let press = askForPress()
        Task { if await press.value { action() } }
    }

    /// Whether what was pressed may open. While the server is said to be away,
    /// it is asked first: the state can be half a minute old. No answer in a
    /// moment: the toast, and `false`.
    func admits() async -> Bool {
        guard isAway else { return true }
        return await (press ?? askForPress()).value
    }

    private func askForPress() -> Task<Bool, Never> {
        let task = Task {
            let isReady = isOffline ? false : await answersInTime()
            guard !Task.isCancelled else { return false }
            press = nil
            guard isReady || !isAway else {
                refuse()
                return false
            }
            comeBack()
            return true
        }
        press = task
        return task
    }

    /// What was asked for cannot open.
    func refuse() { announceRefusal() }

    private func answersInTime() async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await self.isServerReady() }
            group.addTask {
                try? await self.pause(Self.pressPatience)
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }

    // MARK: The refresh of a return

    nonisolated static let visiblePageIsFreshKey = "visiblePageIsFresh"

    /// Whether the page on screen may skip this refresh: it has just loaded,
    /// and only the hidden ones are behind.
    static func visiblePageIsFresh(_ note: Notification) -> Bool {
        note.userInfo?[visiblePageIsFreshKey] as? Bool == true
    }

    /// Whether this refresh is that of a return: what is on screen may be
    /// behind, the catalogue did not change.
    static func isReturn(_ note: Notification) -> Bool {
        note.userInfo?[visiblePageIsFreshKey] != nil
    }
}

/// Tells `ServerAbsence` where the app stands: which session, which network,
/// foreground or not. Mounted once, at the root; draws nothing.
struct ServerAbsenceRunner: View {
    @Environment(AppState.self) private var appState
    @Environment(NetworkMonitor.self) private var network
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.scenePhase) private var scenePhase

    private var situation: ServerReconnectSchedule.Situation {
        ServerReconnectSchedule.Situation(
            session: "\(appState.activeServerId ?? "-")|\(appState.currentUserId ?? "-")",
            reach: network.reach,
            isInForeground: scenePhase != .background
        )
    }

    var body: some View {
        let absence = ServerAbsence.shared
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: situation, initial: true) { _, now in
                absence.enter(now) { [appState] in
                    appState.isAuthenticated && !appState.isSignInInFlight
                        && !RemotePlaystateRouter.shared.hasActivePlayer
                }
            }
            // Once when it appears, once when the server is back: here, not in
            // the sign, which every page on screen draws.
            .onChange(of: absence.sign) { old, new in
                guard let new, old != new else { return }
                AccessibilityNotification.Announcement(loc.localized(new.titleKey)).post()
            }
            // The launch never got the account: Réglages loads nothing that
            // would ask for it, and hid what depends on the rights.
            .onChange(of: absence.returns) { appState.ensureCurrentUserKnown() }
    }
}

extension View {
    /// For a page that shows whether the server is there: tested now, then
    /// every `ServerAbsence.watchInterval` while this page is on screen.
    func watchesServer() -> some View { modifier(ServerWatch()) }
}

private struct ServerWatch: ViewModifier {
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { ServerAbsence.shared.watch(id) }
            .onDisappear { ServerAbsence.shared.unwatch(id) }
    }
}

/// The error state of a page fed by the server: `ErrorStateView`, which also
/// comes back by itself when the reason is that the server is not there
/// (`ServerOutage`). While it is ON SCREEN, `ServerAbsence` reloads it once the
/// server answers. Any other failure only has « Réessayer ».
struct ServerErrorView: View {
    let failure: any Error
    /// Loads the page again; `true` when it loaded.
    let reload: ServerAbsence.Reload

    @Environment(LocalizationManager.self) private var loc
    @State private var id = UUID()

    private var isOutage: Bool { ServerOutage(failure) != nil }

    var body: some View {
        ErrorStateView(
            message: loc.userFacingMessage(for: failure),
            retryTitle: loc.localized("action.retry"),
            // The cloud claims a cause: only when the server was not there.
            illustration: isOutage ? .offline : nil,
            note: isOutage ? loc.localized("error.keepsTrying") : nil
        ) {
            ServerAbsence.shared.retryNow(reload)
        }
        .onChange(of: isOutage, initial: true) { _, isOutage in
            if isOutage {
                ServerAbsence.shared.strand(id, reload: reload)
            } else {
                ServerAbsence.shared.release(id)
            }
        }
        .onAppear { if isOutage { ServerAbsence.shared.strand(id, reload: reload) } }
        .onDisappear { ServerAbsence.shared.release(id) }
    }
}
