import Foundation
import JellyfinAPI

// MARK: - Remote control ("Play on…")
//
// The two calls that let this device drive another Jellyfin session. Both are
// plain SDK-routed requests — no hand-built URLs — so the server's base path is
// handled for us (see the `URLComponents+ServerPath` RULE in CLAUDE.md).

// The conformance is declared here rather than in the aggregate list in
// `APIClientProtocol.swift`, matching `JellyfinAPIClient+SyncPlay.swift`: a
// feature slice whose implementation lives in one file declares its own
// conformance there, so adding the slice to `APIClientProtocol` can't leave the
// real client silently non-conforming.
extension JellyfinAPIClient: RemoteControlAPI {
    /// `GET /Sessions?controllableByUserId=…&activeWithinSeconds=300`
    ///
    /// `controllableByUserId` is what makes this callable by a regular user:
    /// the server returns only sessions this account may drive, so the feature
    /// needs none of the elevated rights the unfiltered `getActiveSessions`
    /// implies. The caller still re-filters — see `RemotePlayTarget.resolve`.
    ///
    /// The 5-minute window bounds staleness explicitly rather than trusting the
    /// server's own idea of "active": a device that checked in within five
    /// minutes is realistically still there, and a stale entry costs only a
    /// no-op command the server drops.
    ///
    /// Deliberately uncached: the whole point of a target list is that it
    /// reflects which devices are awake *right now*, and a 10 s TTL would keep
    /// hiding an Apple TV the user just switched on.
    /// The sessions « Lire sur… » can target.
    ///
    /// **RULE — `cached` is for the on-SCREEN probe only, never for the sheet.**
    /// The detail screen runs this on every open purely to decide whether to
    /// DRAW the button, and the answer is almost always the same (usually
    /// empty — a session exists only while Jellyfin actually runs on the other
    /// device), so that probe takes a short TTL. The picker sheet must stay
    /// uncached: its list is what a command is sent against, so a device that
    /// slept in between has to fall out of it first — which is exactly why it
    /// re-probes on open at all (see `MediaDetailRemotePlay`).
    ///
    /// 30 s, not the usual 10: nothing here is userData, so no mutator
    /// invalidates it, and a device waking up is allowed to take half a minute
    /// to make the button appear.
    ///
    /// `cached` governs the READ only: every successful answer is stored, an
    /// uncached one included. Accueil polls this uncached every 20 s, and the
    /// fiche opened right after was asking the server the same question again
    /// (audit 2026-11-19, PN-08). An uncached caller still never reads the
    /// store, so the sheet's rule above holds.
    public func getControllableSessions(userId: String, cached: Bool = false) async throws -> [SessionInfoDto] {
        let cacheKey = "controllable-sessions-\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if cached, let hit: [SessionInfoDto] = cache.get(cacheKey) { return hit }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetSessionsParameters(
            controllableByUserID: userId,
            activeWithinSeconds: RemotePlayTarget.activityWindow(for: getServerVersion())
        )
        do {
            let response = try await client.send(Paths.getSessions(parameters: params))
            cache.set(cacheKey, value: response.value, ttl: 30, stamp: cacheStamp)
            return response.value
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// `POST /Sessions/{id}/Playing?playCommand=PlayNow`
    ///
    /// One-shot: the target starts pulling the stream from the server itself and
    /// this device is out of the loop from here on.
    public func playOnSession(
        sessionId: String,
        itemIds: [String],
        startPositionTicks: Int? = nil,
        mediaSourceId: String? = nil
    ) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.PlayParameters(
            playCommand: .playNow,
            itemIDs: itemIds,
            startPositionTicks: startPositionTicks,
            mediaSourceID: mediaSourceId
        )
        do {
            _ = try await client.send(Paths.play(sessionID: sessionId, parameters: params))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    // MARK: - Receiving side

    /// `POST /Sessions/Capabilities/Full`
    ///
    /// Declares what this device can do, which is the **only** thing that sets
    /// `SessionInfoDto.supportsRemoteControl` server-side. Without it a Cinemax
    /// session is filtered out of every picker — including this app's own, since
    /// `RemotePlayTarget.resolve` requires that flag — so "Lire sur…" could
    /// never target Cinemax on the Apple TV, the feature's main use case.
    ///
    /// **No `deviceProfile` is sent, deliberately.** The profile this app plays
    /// with depends on the item (`buildVLCDeviceProfile`, or
    /// `buildVLCTranscodeProfile` for a seek-heavy container or a channel) and
    /// this app always negotiates its own `PlaybackInfo` when playback actually
    /// starts. A profile pinned here would be a second, staler copy of
    /// that decision — the exact incoherence that makes a server pre-transcode
    /// for the wrong profile.
    ///
    /// `supportedCommands` lists only `DisplayMessage`, and that restraint is
    /// the point: advertising a `GeneralCommandType` the app doesn't execute
    /// would render a dead control in the sender's UI. Neither `Play` ("start
    /// this now") nor `Playstate` (pause / unpause / seek / stop / next /
    /// previous, honored since #176) is a `GeneralCommandType`, and neither
    /// needs a declaration: Jellyfin's `SessionManager.SendPlaystateCommand`
    /// only looks the session up (plus `AssertCanControl` on the sender), a
    /// session is `SupportsRemoteControl` exactly when `supportsMediaControl` is
    /// set and a socket controller is attached, and jellyfin-web's remote player
    /// sends Playstate without consulting `SupportedCommands` (verified against
    /// jellyfin `master` + jellyfin-web `sessionPlayer`, 2026-09-11). The
    /// `GeneralCommandType.playState` case exists in the enum but nothing on the
    /// server reads it — adding it would declare nothing. `JellyfinSocket`
    /// honors exactly what is promised here.
    /// `supportsMediaControl: false` is how the user's opt-out is expressed:
    /// re-posting with the flag cleared removes this device from every picker
    /// immediately, whereas simply not posting would leave the session's
    /// previously-declared capabilities standing until it expires.
    public func publishCapabilities(supportsMediaControl: Bool) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let body = ClientCapabilitiesDto(
            isSupportsMediaControl: supportsMediaControl,
            isSupportsPersistentIdentifier: true,
            playableMediaTypes: [.video],
            supportedCommands: supportsMediaControl ? [.displayMessage] : []
        )
        do {
            _ = try await client.send(Paths.postFullCapabilities(body))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// Sends a message to another session. See the protocol note on
    /// `RemoteControlAPI.sendMessage`: Jellyfin has no invitation primitive, so
    /// this is a notification and nothing more — it carries no join action.
    public func sendMessage(sessionId: String, header: String, text: String, timeoutMs: Int?) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        do {
            _ = try await client.send(Paths.sendMessageCommand(
                sessionID: sessionId,
                MessageCommand(header: header, text: text, timeoutMs: timeoutMs)
            ))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// The same message through the general-command route, whose free-form
    /// arguments the server hands over untouched (`/Message` keeps three).
    public func sendInvitation(
        _ invitation: SessionInvitation, sessionId: String, header: String, text: String, timeoutMs: Int
    ) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let arguments = ["Header": header, "Text": text, "TimeoutMs": String(timeoutMs)]
        do {
            _ = try await client.send(Paths.sendFullGeneralCommand(
                sessionID: sessionId,
                GeneralCommand(
                    arguments: arguments.merging(invitation.arguments) { own, _ in own }, name: .displayMessage
                )
            ))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// `POST /Sessions/{id}/Playing/Stop` — « Reprendre ici ». The receiver
    /// (`RemotePlaystateRouter` on a JellyGlass) closes its player as for any
    /// close, so its stop report and teardown run normally.
    public func stopSession(sessionId: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        do {
            _ = try await client.send(Paths.sendPlaystateCommand(sessionID: sessionId, command: "Stop"))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// The `DeviceName` this app announces to the server — what another of the
    /// user's devices prints (« Lecture reprise sur iPhone »).
    public static var sessionDeviceName: String {
        #if os(tvOS)
        "Apple TV"
        #elseif os(iOS)
        iOSDeviceName
        #else
        "Apple Device"
        #endif
    }

    /// The URL of Jellyfin's realtime `/socket`, for `JellyfinSocketHub` to
    /// connect. Returns `nil` when unauthenticated.
    ///
    /// Lives here — in the remote-control file — rather than in the SyncPlay one
    /// because remote control is the consumer that is on by default; SyncPlay
    /// inherits the same member through `RealtimeSocketAPI`. There is deliberately
    /// only ONE of these: two factories is how the app ended up able to open two
    /// sockets onto the same server-side session.
    ///
    /// Note the `setEndpointPath` base-path preservation, without which a
    /// sub-path-hosted server (`https://host/jellyfin`) gets a socket URL that 404s.
    public func makeRealtimeSocketEndpoint() -> RealtimeSocketEndpoint? {
        guard let (client, serverURL) = getConnection(),
              let token = client.accessToken else { return nil }
        guard var comps = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.setEndpointPath("/socket", preservingBasePathOf: serverURL)
        comps.scheme = (serverURL.scheme?.lowercased() == "https") ? "wss" : "ws"
        // The token is NOT in the URL: it rides in the `Authorization` header
        // of the upgrade request, like every REST call (audit 2026-09-22, S7).
        comps.queryItems = [URLQueryItem(name: "deviceId", value: deviceID)]
        guard let url = comps.url else { return nil }
        return RealtimeSocketEndpoint(
            url: url,
            token: token,
            authorization: Self.mediaBrowserAuthorization(configuration: client.configuration, token: token)
        )
    }
}
