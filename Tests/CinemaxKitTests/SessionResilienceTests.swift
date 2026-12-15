import Testing
import Foundation
import JellyfinAPI
@testable import CinemaxKit
@testable import Cinemax

/// Confirm-before-logout: a single ambiguous 401 must NOT disconnect a user
/// whose token is still valid. Only a server-CONFIRMED `.invalid` logs out.
@MainActor
@Suite("Session resilience")
struct SessionResilienceTests {

    private func makeAuthedState(_ api: MockAPIClient, _ kc: MockKeychain) -> AppState {
        kc.savedSession = UserSession(userID: "user1", username: "U", accessToken: "tok", serverID: "s")
        kc.savedAccessToken = "tok"
        let app = AppState(apiClient: api, keychain: kc)
        app.isAuthenticated = true
        app.currentUserId = "user1"
        return app
    }

    @Test("Confirmed-invalid token logs the user out")
    func invalidLogsOut() async {
        let api = MockAPIClient(); api.stubbedValidity = .invalid
        let kc = MockKeychain()
        let app = makeAuthedState(api, kc)

        await app.handlePossibleSessionExpiry()

        #expect(app.isAuthenticated == false)
        #expect(kc.savedSession == nil)        // logout() → keychain.clearAll()
    }

    /// Multi-server semantics, locked deliberately: an expired session lands the
    /// user on THIS server's `LoginScreen`, never back on `ServerSetupScreen`,
    /// and it must not touch any other registered server's credentials.
    @Test("Session expiry keeps hasServer and spares the other servers")
    func sessionExpiryKeepsServerAndOthers() async {
        let api = MockAPIClient(); api.stubbedValidity = .invalid
        let kc = MockKeychain()
        let active = ServerEntry(
            name: "A", url: URL(string: "https://a.local")!,
            accessToken: "tok", userId: "user1", username: "U"
        )
        let other = ServerEntry(
            name: "B", url: URL(string: "https://b.local")!,
            accessToken: "other-tok", userId: "user2", username: "V"
        )
        kc.savedServers = [active, other]
        kc.savedActiveServerId = active.id

        let app = makeAuthedState(api, kc)
        app.loadServersFromKeychain()
        app.hasServer = true
        app.serverURL = active.url

        await app.handlePossibleSessionExpiry()

        #expect(app.isAuthenticated == false)
        #expect(app.hasServer)                                     // LoginScreen, not server setup
        #expect(app.serverURL == active.url)
        #expect(app.servers.first { $0.id == active.id }?.accessToken == nil)
        #expect(app.servers.first { $0.id == other.id }?.accessToken == "other-tok")
    }

    @Test("Valid token keeps the session (spurious 401 ignored)")
    func validKeepsSession() async {
        let api = MockAPIClient(); api.stubbedValidity = .valid
        let app = makeAuthedState(api, MockKeychain())

        await app.handlePossibleSessionExpiry()

        #expect(app.isAuthenticated == true)
    }

    @Test("Indeterminate (network) keeps the session")
    func indeterminateKeepsSession() async {
        let api = MockAPIClient(); api.stubbedValidity = .indeterminate
        let app = makeAuthedState(api, MockKeychain())

        await app.handlePossibleSessionExpiry()

        #expect(app.isAuthenticated == true)
    }

    @Test("Offline → never log out, never even probe")
    func offlineGate() async {
        let api = MockAPIClient(); api.stubbedValidity = .invalid
        let app = makeAuthedState(api, MockKeychain())
        app.isOnlineProvider = { false }

        await app.handlePossibleSessionExpiry()

        #expect(app.isAuthenticated == true)
        #expect(api.validateSessionCallCount == 0)
    }

    @Test("Concurrent triggers collapse into one probe (debounce)")
    func debounce() async {
        let api = MockAPIClient()
        api.stubbedValidity = .valid
        api.validateSessionDelayMs = 200      // keep the first cycle in-flight
        let app = makeAuthedState(api, MockKeychain())

        async let a: Void = app.handlePossibleSessionExpiry()
        async let b: Void = app.handlePossibleSessionExpiry()
        _ = await (a, b)

        #expect(api.validateSessionCallCount == 1)
    }
}

/// The precise 401 classifier — the regression this fixes is that a benign
/// error whose text merely contains "(401)" used to log the user out.
@Suite("401 classifier")
struct UnauthorizedClassifierTests {

    @Test("Structured + URL auth errors are 401")
    func positives() {
        #expect(JellyfinAPIClient.isUnauthorized(JellyfinError.unauthorized))
        #expect(JellyfinAPIClient.isUnauthorized(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorUserAuthenticationRequired)))
    }

    @Test("Non-auth errors are NOT 401 (incl. benign text containing 401)")
    func negatives() {
        #expect(!JellyfinAPIClient.isUnauthorized(JellyfinError.notConnected))
        #expect(!JellyfinAPIClient.isUnauthorized(JellyfinError.playbackFailed("PlaybackInfo returned 403")))
        // The old substring heuristic flagged this as a 401 → spurious logout.
        #expect(!JellyfinAPIClient.isUnauthorized(
            NSError(domain: "x", code: 500, userInfo: [NSLocalizedDescriptionKey: "weird (401) in text"])))
        #expect(!JellyfinAPIClient.isUnauthorized(URLError(.notConnectedToInternet)))
    }
}

/// Sweep D-2: the account re-ask after a launch with the server down. The
/// paths that DO re-ask go through `refreshCurrentUser`, which publishes the
/// session to the real shared Keychain — only the no-op paths run the method
/// here; the in-flight branch is locked on the pure guard.
@MainActor
@Suite("Current user recovery")
struct CurrentUserRecoveryTests {

    @Test("Re-asks only a signed-in session with no account and no refresh out")
    func guardDecision() {
        #expect(AppState.needsCurrentUserRecovery(signedIn: true, userKnown: false, refreshInFlight: false))
        #expect(!AppState.needsCurrentUserRecovery(signedIn: true, userKnown: true, refreshInFlight: false))
        #expect(!AppState.needsCurrentUserRecovery(signedIn: false, userKnown: false, refreshInFlight: false))
        #expect(!AppState.needsCurrentUserRecovery(signedIn: true, userKnown: false, refreshInFlight: true))
    }

    @Test("A known account or a signed-out state starts nothing")
    func noOpPaths() {
        let app = AppState(apiClient: MockAPIClient(), keychain: MockKeychain())
        #expect(app.ensureCurrentUserKnown() == nil, "signed out")
        app.isAuthenticated = true
        #expect(app.ensureCurrentUserKnown() == nil, "no user id")
        app.currentUserId = "user1"
        app.currentUser = UserDto(id: "user1", name: "U")
        #expect(app.ensureCurrentUserKnown() == nil, "account known")
    }

    /// Counts the `getUserByID` calls a handler saw (the mock's handler is `@Sendable`).
    private final class UserRequestCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        @discardableResult func increment() -> Int { lock.withLock { value += 1; return value } }
    }

    /// Signed in on server `S1` as `A`, with no account fetched yet and no
    /// server info — the state a launch with the server down leaves.
    private func launchedWithServerDown(_ api: MockAPIClient) -> (AppState, MockKeychain) {
        let keychain = MockKeychain()
        keychain.savedServers = [ServerEntry(
            id: "S1", name: "Maison", url: URL(string: "http://localhost:8096")!, serverID: "srv",
            accessToken: "tokA", userId: "A", username: "A",
            lastUsedAt: Date(timeIntervalSince1970: 1_000))]
        keychain.savedActiveServerId = "S1"
        let app = AppState(apiClient: api, keychain: keychain)
        app.settingsDefaults = .isolatedForTesting()
        app.loadServersFromKeychain()
        app.serverURL = URL(string: "http://localhost:8096")!
        app.hasServer = true
        app.isAuthenticated = true
        app.accessToken = "tokA"
        app.currentUserId = "A"
        return (app, keychain)
    }

    private nonisolated static func answer(for id: String) -> UserDto {
        var user = UserDto()
        user.id = id
        user.name = "Alice"
        return user
    }

    @Test("Two callers in the same turn start ONE user request")
    func sameTurnStartsOne() async {
        let api = MockAPIClient()
        let counter = UserRequestCounter()
        let gate = TestLatch()
        api.getUserByIDHandler = { id in
            counter.increment()
            await gate.wait()
            return CurrentUserRecoveryTests.answer(for: id)
        }
        let (app, _) = launchedWithServerDown(api)
        await preservingSharedSession {
            let first = app.ensureCurrentUserKnown()
            let second = app.ensureCurrentUserKnown()
            #expect(first != nil)
            #expect(second == nil, "the recovery is registered in the guard's own turn")
            #expect(await eventually { counter.count == 1 })
            gate.open()
            await first?.value
            #expect(counter.count == 1)
            #expect(app.currentUser?.id == "A")
        }
    }

    @Test("A call while a refresh is in flight starts none")
    func inFlightRefreshStartsNone() async {
        let api = MockAPIClient()
        let counter = UserRequestCounter()
        let gate = TestLatch()
        api.getUserByIDHandler = { id in
            counter.increment()
            await gate.wait()
            return CurrentUserRecoveryTests.answer(for: id)
        }
        let (app, _) = launchedWithServerDown(api)
        await preservingSharedSession {
            let refresh = Task { await app.refreshCurrentUser() }
            #expect(await eventually { counter.count == 1 })
            #expect(app.ensureCurrentUserKnown() == nil, "a refresh is already out")
            gate.open()
            await refresh.value
            #expect(counter.count == 1)
        }
    }

    @Test("After a failed refresh the counter is back to 0 and a later call re-asks")
    func failedRefreshThenRetry() async {
        let api = MockAPIClient()
        let counter = UserRequestCounter()
        api.getUserByIDHandler = { id in
            if counter.increment() == 1 { throw URLError(.cannotConnectToHost) }
            return CurrentUserRecoveryTests.answer(for: id)
        }
        let (app, _) = launchedWithServerDown(api)
        await preservingSharedSession {
            await app.ensureCurrentUserKnown()?.value
            #expect(counter.count == 1)
            #expect(app.currentUser == nil, "the failed answer leaves the account unknown")
            // A stuck counter or recovery would make this return nil.
            let retry = app.ensureCurrentUserKnown()
            #expect(retry != nil)
            await retry?.value
            #expect(counter.count == 2)
            #expect(app.currentUser?.id == "A")
        }
    }

    @Test("The server info is refilled when empty")
    func refillsServerInfo() async {
        let api = MockAPIClient()
        api.getUserByIDHandler = { id in CurrentUserRecoveryTests.answer(for: id) }
        let (app, _) = launchedWithServerDown(api)
        #expect(app.serverInfo == nil)
        await preservingSharedSession {
            await app.ensureCurrentUserKnown()?.value
        }
        #expect(app.serverInfo?.name == api.stubbedServerInfo.name)
    }

    @Test("The server info is NOT written when the active server changed during the request")
    func serverInfoNotWrittenAfterServerChange() async {
        let api = MockAPIClient()
        let gate = TestLatch()
        let counter = UserRequestCounter()
        api.getUserByIDHandler = { id in
            counter.increment()
            await gate.wait()
            return CurrentUserRecoveryTests.answer(for: id)
        }
        let (app, keychain) = launchedWithServerDown(api)
        await preservingSharedSession {
            let task = app.ensureCurrentUserKnown()
            #expect(await eventually { counter.count == 1 })
            // The active server moves while the account request is out.
            keychain.savedActiveServerId = "S2"
            app.loadServersFromKeychain()
            #expect(app.activeServerId == "S2")
            gate.open()
            await task?.value
        }
        #expect(app.serverInfo == nil, "another server's info must not land")
    }
}
