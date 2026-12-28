import Foundation
import Observation
import OSLog
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "Auth")

@MainActor @Observable
final class LoginViewModel {
    var username: String = ""
    var password: String = ""
    var isAuthenticating = false
    var errorMessage: String?
    var showSuccess = false
    /// `true` when this model signs in an ADDITIONAL account of the active
    /// server (Quick Connect from the profile picker) rather than the session
    /// of the login screen.
    var addsAccount = false

    // MARK: - Quick Connect

    /// `true` once we've confirmed the server has Quick Connect enabled — the
    /// affordance stays hidden until then so we never offer a dead flow.
    var quickConnectEnabled = false
    /// Non-nil while a Quick Connect request is in flight; drives the sheet.
    var quickConnectCode: String?
    var quickConnectError: String?
    /// The server the code was asked of, as its IDENTITY (`AppState.serverURL`),
    /// never the LAN address being dialled: see `quickConnectPageURL`.
    private var quickConnectServer: (url: URL, version: ServerVersion?)?
    /// The server's web page approving the code on screen — the Apple TV's QR
    /// code. Derived from that code, so the two can never disagree; gone with
    /// it, and as soon as the flow has failed (an expired code included).
    var quickConnectPageURL: URL? {
        guard quickConnectError == nil, let code = quickConnectCode, let server = quickConnectServer else { return nil }
        return QuickConnectWebPage.url(code: code, serverURL: server.url, version: server.version)
    }
    /// Readable (not writable) outside the type so a test can await the poll
    /// loop's exit after a cancel instead of sleeping.
    private(set) var quickConnectTask: Task<Void, Never>?

    /// Consecutive failed polls tolerated before the flow gives up. At the ~3 s
    /// cadence that is ~15 s of *continuous* failure — long enough to ride out a
    /// Wi-Fi blip on an Apple TV (this flow's primary platform, where the code is
    /// on screen and the user is waiting on another device) without leaving a
    /// genuinely unreachable server polling forever. Any successful poll resets it.
    ///
    /// `nonisolated` (Sendable `Int`) so `@Sendable` closures — the test mock's
    /// poll handler — can read it without crossing the main actor; see the
    /// documented escape hatch in CLAUDE.md.
    nonisolated static let quickConnectFailureBudget = 5

    /// Poll cadence. Stored rather than a constant purely so tests can shrink it;
    /// every production path uses the 3 s default.
    var quickConnectPollInterval: Duration = .seconds(3)

    /// Probes Quick Connect availability once when the login screen appears.
    /// Silent on failure — a missing/old server just keeps the button hidden.
    func checkQuickConnect(using appState: AppState) async {
        quickConnectEnabled = (try? await appState.apiClient.isQuickConnectEnabled()) ?? false
    }

    /// Initiates a Quick Connect request and polls until the user approves the
    /// code from another signed-in session, then completes the session exactly
    /// like the password path.
    func startQuickConnect(using appState: AppState, loc: LocalizationManager) {
        quickConnectError = nil
        quickConnectTask?.cancel()
        let pollInterval = quickConnectPollInterval
        quickConnectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let server = appState.serverURL.map { (url: $0, version: appState.apiClient.knownServerVersion()) }
                let request = try await appState.apiClient.initiateQuickConnect()
                self.quickConnectServer = server
                self.quickConnectCode = request.code
                // Beside the poll: the digits are up, the page follows.
                async let _: Void = self.learnQuickConnectServerVersion(using: appState)

                // Poll ~every 3s until authorized or cancelled. The server
                // expires unapproved requests on its own; we stop on cancel.
                //
                // A transient poll failure must NOT end the flow: the code stays
                // on screen, so an exited Task looks identical to "waiting" while
                // approval can never complete. Each poll catches its own error and
                // keeps going until `quickConnectFailureBudget` CONSECUTIVE
                // failures — only then does it rethrow into the terminal state.
                var consecutiveFailures = 0
                while !Task.isCancelled {
                    try await Task.sleep(for: pollInterval)
                    if Task.isCancelled { return }
                    let authorized: Bool
                    do {
                        authorized = try await appState.apiClient.quickConnectAuthorized(secret: request.secret)
                    } catch is CancellationError {
                        return
                    } catch {
                        consecutiveFailures += 1
                        logger.error("Quick Connect poll failed (\(consecutiveFailures, privacy: .public)/\(Self.quickConnectFailureBudget, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                        if consecutiveFailures >= Self.quickConnectFailureBudget { throw error }
                        continue   // re-checks Task.isCancelled at the loop head
                    }
                    consecutiveFailures = 0
                    guard authorized else { continue }

                    // Held: a route change must not rebuild the client under
                    // the exchange (it would fail with `CancellationError`).
                    try await appState.withSignInHold {
                        let session = try await appState.apiClient.authenticateWithQuickConnect(secret: request.secret)
                        await self.completeSession(session, using: appState)
                    }
                    return
                }
            } catch is CancellationError {
                // User dismissed the sheet — nothing to surface.
            } catch {
                // A cancelled URLSession surfaces as `URLError.cancelled`, not
                // `CancellationError` — never surface an error the user caused by
                // dismissing the sheet.
                guard !Task.isCancelled else { return }
                logger.error("Quick Connect failed: \(error.localizedDescription, privacy: .public)")
                self.quickConnectError = loc.userFacingMessage(for: error)
            }
        }
    }

    /// The version decides whether the page exists. It is unknown when the
    /// launch's own `fetchServerInfo` failed or is still out — a session that
    /// expired at launch lands on the login screen in that state.
    private func learnQuickConnectServerVersion(using appState: AppState) async {
        guard let server = quickConnectServer, server.version == nil,
              (try? await appState.apiClient.fetchServerInfo()) != nil,
              !Task.isCancelled, appState.serverURL == server.url, quickConnectServer?.url == server.url else { return }
        quickConnectServer = (url: server.url, version: appState.apiClient.knownServerVersion())
    }

    func cancelQuickConnect() {
        quickConnectTask?.cancel()
        quickConnectTask = nil
        quickConnectCode = nil
        quickConnectError = nil
    }

    /// Shared post-authentication wiring used by both the password and Quick
    /// Connect paths: persist the session, hydrate the user, flip authenticated.
    private func completeSession(_ session: UserSession, using appState: AppState) async {
        // Adding an account to the server the app is ON (multi-account,
        // Quick Connect from « Qui regarde ? »): one path, `AppState.addAccount`
        // — it writes the mirror, remembers or replaces, and reloads.
        if addsAccount {
            await appState.addAccount(session: session)
            quickConnectCode = nil
            showSuccess = true
            return
        }
        do {
            // All THREE legacy-mirror items are written together here, so the
            // trio can never describe two different servers. This is the write
            // that commits an add: `ServerSetupViewModel.connect` deliberately
            // skips `server_url` while `isAddingServer`, because until this
            // point the mirror must keep pointing at the server the user is
            // still signed in to.
            if let url = appState.serverURL {
                try appState.keychain.saveServerURL(url)
            }
            try appState.keychain.saveAccessToken(session.accessToken)
            try appState.keychain.saveUserSession(session)
        } catch {
            logger.error("Saving session failed: \(error.localizedDescription, privacy: .public)")
        }
        appState.accessToken = session.accessToken
        appState.currentUserId = session.userID
        // Record this server in the multi-server registry and mark it active
        // (dedups on the normalized URL, so re-logging into a known server
        // updates its entry in place rather than adding a duplicate). Covers
        // first-ever login, add-server login and re-login after expiry.
        appState.upsertActiveEntry(session: session)
        password = ""
        quickConnectCode = nil
        showSuccess = true
        await appState.refreshCurrentUser()
        // Brief dwell so the success animation reads before navigating away.
        // Skipped entirely when Motion Effects is off — the app toggle or the
        // system's Reduce Motion — capped at 0.4s otherwise (was a fixed 1s
        // that made every sign-in feel sluggish).
        if MotionEffects.isEnabledNow {
            try? await Task.sleep(for: .milliseconds(400))
        }
        appState.isAuthenticated = true
    }

    func authenticate(using appState: AppState, loc: LocalizationManager) async {
        guard !username.trimmingCharacters(in: .whitespaces).isEmpty else {
            errorMessage = loc.localized("login.usernameRequired")
            return
        }

        isAuthenticating = true
        errorMessage = nil
        // Held until the session is complete: a route change must not rebuild
        // the client under the exchange. The release runs one route
        // evaluation, which routes the session just established (LAN first).
        appState.beginSignIn()
        defer { appState.endSignIn() }

        do {
            let session = try await appState.apiClient.authenticate(
                username: username,
                password: password
            )
            // Hydrate admin flag + full user before flipping isAuthenticated,
            // so Settings (and the admin "Edit metadata" button on MediaDetail)
            // renders correctly from first paint instead of flashing non-admin
            // UI and then swapping.
            await completeSession(session, using: appState)
        } catch {
            logger.error("Authentication failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = loc.userFacingMessage(for: error)
        }

        isAuthenticating = false
    }
}
