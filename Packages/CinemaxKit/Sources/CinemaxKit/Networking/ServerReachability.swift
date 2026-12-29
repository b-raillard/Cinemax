import Foundation
import OSLog

private let logger = Logger(subsystem: "com.cinemax", category: "Servers")

/// Result of a lightweight, unauthenticated server probe.
public enum PingResult: Sendable, Equatable {
    /// Reachable. `name` / `version` are opportunistic — the server list uses
    /// them to self-heal entries whose metadata is stale or was never fetched.
    case online(name: String?, version: String?, serverID: String?)
    case offline
}

/// Standalone reachability probe for a registered (possibly NON-active) server.
///
/// **RULE — this must never touch the shared session machinery.** It hits the
/// *unauthenticated* `GET /System/Info/Public` on its own `URLSession`, with no
/// auth header and no `JellyfinAPIClient` involvement, so:
/// - a 401 is structurally impossible → `notifyIfUnauthorized` /
///   `.cinemaxSessionExpired` can never fire from here, and a dead or
///   misconfigured secondary server can't log the user out of the ACTIVE one;
/// - the active client's base URL / token are never reconfigured by a probe.
///
/// Bounded by a short timeout with `waitsForConnectivity = false` so pinging N
/// servers on screen load can never block first paint.
public enum ServerReachability {

    /// Short leash: this drives a status dot, not a user-visible operation.
    public static let probeTimeout: TimeInterval = 4

    public static func ping(url: URL, session: URLSession? = nil) async -> PingResult {
        guard let answer = await publicInfo(url: url, session: session) else { return .offline }
        return .online(name: answer.info?.serverName, version: answer.info?.version, serverID: answer.info?.serverID)
    }

    /// Whether the server can serve a page again — stricter than `ping`, which
    /// only drives a status dot. See `PublicSystemInfoLite.canServe`.
    public static func isReady(url: URL, session: URLSession? = nil) async -> Bool {
        await publicInfo(url: url, session: session)?.info?.canServe ?? false
    }

    /// The probe's one request. `nil`: no 2xx answer. `info` is `nil` when the
    /// body is not a Jellyfin one.
    private static func publicInfo(url: URL, session: URLSession?) async -> PublicInfoAnswer? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // Preserve a reverse-proxy base path — assigning `path` directly would
        // drop `/jellyfin` and 404 every sub-path-hosted server.
        components.setEndpointPath("/System/Info/Public", preservingBasePathOf: url)
        components.query = nil
        components.fragment = nil
        guard let endpoint = components.url else { return nil }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = probeTimeout
        // This request IS the liveness check — a cached 200 would paint a green
        // dot on a server that is already dead. Belt-and-braces with the
        // session's `urlCache = nil` (an injected test session, or a future
        // config change, must not be able to re-introduce a cached answer).
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await (session ?? probeSession).data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            return PublicInfoAnswer(info: try? JSONDecoder().decode(PublicSystemInfoLite.self, from: data))
        } catch {
            return nil
        }
    }

    private struct PublicInfoAnswer {
        let info: PublicSystemInfoLite?
    }

    /// Minimal shape of `/System/Info/Public` — decoded opportunistically, so a
    /// server that omits either field still reports `.online`.
    struct PublicSystemInfoLite: Decodable {
        let serverName: String?
        let version: String?
        let serverID: String?
        let isSetUp: Bool?

        private enum CodingKeys: String, CodingKey {
            case serverName = "ServerName"
            case version = "Version"
            case serverID = "Id"
            case isSetUp = "StartupWizardCompleted"
        }

        /// An `Id`, so that a proxy's own « back soon » page answering 200 is
        /// not taken for the server; and not the small server Jellyfin 10.11+
        /// runs while it starts, which answers this one route with the real
        /// `Id` but `StartupWizardCompleted: false`, and 503 everywhere else
        /// (`SetupServer.cs`). A server someone is signed in to has long been
        /// set up.
        var canServe: Bool {
            serverID?.isEmpty == false && isSetUp != false
        }
    }

    /// Dedicated session: `URLSession.shared`'s 60 s default would let a
    /// black-holed host hold a status dot spinning long after the user left.
    ///
    /// `urlCache = nil` + `reloadIgnoringLocalCacheData`: `.ephemeral` still
    /// installs an in-memory `URLCache`, and `/System/Info/Public` is exactly
    /// the kind of static response a server (or a reverse proxy in front of it)
    /// will mark cacheable — a replayed 200 would then keep the status dot
    /// green long after the host went down, which defeats the whole probe.
    private static let probeSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = probeTimeout
        configuration.timeoutIntervalForResource = probeTimeout
        configuration.waitsForConnectivity = false
        configuration.allowsCellularAccess = true
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Same explicit certificate approval as every other session: without it
        // a self-signed server's status dot would read « injoignable » on a
        // server the app is otherwise happily talking to.
        return URLSession(configuration: configuration, delegate: ServerTrustDelegate.shared, delegateQueue: nil)
    }()
}

/// Best-effort server-side session revocation for a registered server.
///
/// Used when the user deletes a server entry or signs out: the device's session
/// should disappear from the Jellyfin dashboard, not linger. Like
/// `ServerReachability` this is **standalone** — a hand-built request on its own
/// `URLSession`, never the shared `JellyfinAPIClient` — so revoking a *secondary*
/// server can't reconfigure the active client or feed the 401 machinery.
///
/// The request mirrors the auth discipline documented in
/// `JellyfinAPIClient+SyncPlay.swift`: `MediaBrowser` authorization header,
/// `setEndpointPath` to preserve a reverse-proxy base path, bounded timeout.
/// The result is deliberately **ignored** — the local entry is dropped either
/// way; a server that is offline or has already revoked the token must not block
/// or fail the user's action.
public enum ServerSessionRevoker {

    public static let requestTimeout: TimeInterval = 6

    public static func revoke(
        url: URL,
        accessToken: String,
        deviceId: String,
        session: URLSession? = nil
    ) async {
        guard let request = makeRequest(url: url, accessToken: accessToken, deviceId: deviceId) else { return }
        do {
            _ = try await (session ?? revokeSession).data(for: request)
        } catch {
            // Best effort by design — the entry is removed locally regardless.
            logger.debug("Session revoke failed for \(redactedURL(request.url ?? url), privacy: .public)")
        }
    }

    /// `POST /Sessions/Logout` authenticated BY the token being revoked: the
    /// server revokes exactly `User.GetToken()`, for any user.
    ///
    /// It used to be `DELETE /Devices?id=<deviceId>`, which is wrong twice over
    /// (read in Jellyfin 10.9.11 and master): `DevicesController` requires an
    /// administrator, so a regular account's logout was refused and nothing was
    /// ever revoked; and it revokes EVERY token issued to that device id, all
    /// users together — with several remembered accounts, an administrator
    /// signing out would have signed the whole household out.
    ///
    /// Known server-side effect, unavoidable: revoking a token ends every LIVE
    /// session of the device id (`SessionManager.Logout(Device)` →
    /// `ReportSessionEnded` on all sessions of that DeviceId), so the active
    /// account's realtime socket drops and reconnects through its own back-off.
    static func makeRequest(url: URL, accessToken: String, deviceId: String) -> URLRequest? {
        guard !accessToken.isEmpty, !deviceId.isEmpty else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.setEndpointPath("/Sessions/Logout", preservingBasePathOf: url)
        components.fragment = nil
        components.queryItems = nil
        guard let endpoint = components.url else { return nil }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(authorizationHeader(accessToken: accessToken, deviceId: deviceId),
                         forHTTPHeaderField: "Authorization")
        request.timeoutInterval = requestTimeout
        return request
    }

    /// Same `MediaBrowser` header the SDK builds, assembled here from explicit
    /// values because the target server is not (necessarily) the one the shared
    /// client is pointed at — reading the client's configuration would revoke
    /// against the wrong server.
    static func authorizationHeader(accessToken: String, deviceId: String) -> String {
        let fields = [
            "DeviceId": deviceId,
            "Device": deviceName,
            "Client": "JellyGlass",
            "Version": appVersion,
            "Token": accessToken
        ]
        let joined = fields.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
        return "MediaBrowser \(joined)"
    }

    private static var deviceName: String {
        #if os(tvOS)
        "Apple TV"
        #elseif os(iOS)
        "iPhone"
        #else
        "Apple Device"
        #endif
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    /// Own session for the same reason `ServerReachability` keeps one: bounded
    /// timeouts, and never the app-wide shared pool. `urlCache = nil` because
    /// this request carries the account's `MediaBrowser Token=…` header — the
    /// same at-rest discipline as `JellyfinAPIClient.sessionConfiguration(acceptLanguage:)`.
    private static let revokeSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        // Same explicit certificate approval as every other session: without it
        // a self-signed server's status dot would read « injoignable » on a
        // server the app is otherwise happily talking to.
        return URLSession(configuration: configuration, delegate: ServerTrustDelegate.shared, delegateQueue: nil)
    }()
}

/// Checks a token against a server the shared client is NOT pointed at.
///
/// A multi-server switch used to repoint the shared `JellyfinAPIClient` at the
/// target first and validate afterwards, so for as long as the check took —
/// up to the 30 s request timeout on a slow box — every screen still on the
/// previous server issued its requests to the TARGET, with the previous
/// server's user id, and a 401 landing in that window fed the session-expiry
/// coordinator against the wrong server. The refused case then had to put the
/// client back, and forgot the learned `ServerVersion` doing so (audit
/// 2026-09-22, B4 / B10). Validating here, off-client, leaves the shared client
/// untouched until the switch is known to succeed.
///
/// Same discipline as `ServerSessionRevoker`: its own bounded, cache-less
/// session, an explicit `MediaBrowser` header, the reverse-proxy base path
/// preserved, and NO `notifyIfUnauthorized` — a 401 here is the answer being
/// asked for, not a sign the ACTIVE session expired.
public enum ServerSessionValidator {

    /// Longer than the revoke: a switch waits on this answer, and a slow but
    /// healthy server must not be reported unreachable.
    public static let requestTimeout: TimeInterval = 15

    public static func validate(
        url: URL,
        accessToken: String,
        deviceId: String,
        session: URLSession? = nil
    ) async -> SessionValidity {
        guard !accessToken.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .indeterminate }
        components.setEndpointPath("/Users/Me", preservingBasePathOf: url)
        components.query = nil
        components.fragment = nil
        guard let endpoint = components.url else { return .indeterminate }

        var request = URLRequest(url: endpoint)
        request.setValue(ServerSessionRevoker.authorizationHeader(accessToken: accessToken, deviceId: deviceId),
                         forHTTPHeaderField: "Authorization")
        request.timeoutInterval = requestTimeout
        do {
            let (data, response) = try await (session ?? validateSession).data(for: request)
            return classify(statusCode: (response as? HTTPURLResponse)?.statusCode, body: data)
        } catch {
            return .indeterminate
        }
    }

    /// The same reading `JellyfinAPIClient.validateSession` gives the shared
    /// client: only an authoritative 401 is `.invalid`, and a 2xx is `.valid`
    /// only when it is a user — the shared client DECODES a `UserDto` there,
    /// and a status alone is not enough: URLSession follows redirects, so an
    /// SSO proxy's login page or a captive portal answers 200 with HTML, and a
    /// switch would commit onto a server that answers nothing useful.
    static func classify(statusCode: Int?, body: Data) -> SessionValidity {
        guard let statusCode else { return .indeterminate }
        if (200..<300).contains(statusCode) { return isUserPayload(body) ? .valid : .indeterminate }
        if statusCode == 401 { return .invalid }
        return .indeterminate
    }

    /// A JSON object carrying a non-empty `Id` — the one field of `UserDto`
    /// every supported server sends.
    static func isUserPayload(_ body: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let id = object["Id"] as? String else { return false }
        return !id.isEmpty
    }

    private static let validateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: ServerTrustDelegate.shared, delegateQueue: nil)
    }()
}
