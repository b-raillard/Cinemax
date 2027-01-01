import Foundation
import OSLog

private let socketLogger = Logger(subsystem: "com.cinemax", category: "JellyfinSocket")

// MARK: - Unified message

/// Everything this app consumes from Jellyfin's realtime `/socket`, in one
/// vocabulary.
///
/// It used to be two — `SyncPlaySocketMessage` and `RemoteSessionMessage`, each
/// with its own actor parsing its own subset of the same frames. They were not
/// variants of one idea; they were the *same* idea written twice, which is
/// exactly what made running both at once a defect rather than a feature.
public enum JellyfinSocketMessage: Sendable, Equatable {
    /// SyncPlay transport echo — the thing that actually moves every
    /// participant's playhead.
    case syncPlayCommand(SyncPlayCommand)
    /// SyncPlay group membership / queue change.
    case syncPlayGroupUpdate(SyncPlayGroupUpdate)
    /// Inbound "play this now" from another client's « Lire sur… » picker.
    case play(RemotePlayRequest)
    /// Inbound `DisplayMessage` general command.
    case displayMessage(RemoteDisplayMessage)
    /// Inbound transport command (pause / unpause / seek / stop / next /
    /// previous) from another client's remote-control UI.
    case playstate(RemotePlaystateCommand)
    /// The signed-in account's own user record changed server-side — in
    /// practice, an administrator editing its policy.
    ///
    /// Carries nothing: the payload is a full `UserDto` this layer has no
    /// business decoding, and the only useful reaction is to re-read the user
    /// through the normal path. Announcing the fact is the whole job.
    case userUpdated
    /// The connection is up again after a drop, or after the hub rebuilt it on
    /// another route (`JellyfinSocketHub.repoint`). Nothing sent meanwhile was
    /// delivered — and Jellyfin REMOVES a session from its SyncPlay group the
    /// moment its socket closes (`WebSocketController.OnConnectionClosed` →
    /// `SessionManager.CloseIfNeededAsync` → `SyncPlayManager.OnSessionEnded`;
    /// traced on 10.11.0, 2026-11-19: the others get `UserLeft` at once, and
    /// the returning socket hears nothing until it re-joins). The socket
    /// yields this on the first frame of EVERY connection; the hub swallows
    /// the session's first one, so a consumer only ever sees a RE-connection.
    case reconnected
}

// MARK: - Socket

/// A `URLSessionWebSocketTask` client for Jellyfin's realtime `/socket`.
///
/// **RULE — one socket per session, and this type is how that rule is kept.**
/// Jellyfin keys a session on device + client + user, so two concurrent
/// `/socket` connections from this app are the *same* session server-side and
/// every message is delivered twice. Remote control and Watch Together used to
/// own a socket each and could only coexist because Watch Together was behind a
/// compile-time kill-switch. Nothing opens a socket directly any more: both go
/// through `JellyfinSocketHub`, which owns exactly one of these and fans its
/// messages out.
///
/// Lifecycle:
///   1. `start()` opens the socket and begins a receive loop.
///   2. The server sends `ForceKeepAlive` with a timeout; we reply `KeepAlive`
///      every `timeout / 2` seconds to keep the connection alive.
///   3. On a drop we reconnect with bounded exponential backoff (up to ~30 s).
///   4. `stop()` tears everything down and finishes the stream.
public actor JellyfinSocket {
    private let endpoint: RealtimeSocketEndpoint
    private let session: URLSession
    private let stream: AsyncStream<JellyfinSocketMessage>
    private let continuation: AsyncStream<JellyfinSocketMessage>.Continuation

    private var task: URLSessionWebSocketTask?
    private var connectTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var isStopped = false
    private var reconnectAttempts = 0
    /// Authentication mode of the upgrade request — see `RealtimeSocketAuth`.
    /// Header first; the `ApiKey` query item only once the header was refused,
    /// and for the rest of this socket's life.
    private var usingQueryAuth = false
    private var headerEverWorked = false
    private var failedHeaderAttempts = 0

    public init(endpoint: RealtimeSocketEndpoint) {
        self.endpoint = endpoint
        // `wss://` to a self-signed server needs the same explicit approval as
        // every REST call, or « Lire sur… » and Watch Together would be the two
        // features that stayed broken after the user trusted the certificate.
        //
        // Ephemeral and cache-less like every other authenticated session the
        // app owns: `.default` persisted cookies (a reverse proxy's SSO cookie,
        // for one) and a disk `URLCache` for a connection that carries the token.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        self.session = URLSession(
            configuration: configuration,
            delegate: ServerTrustDelegate.shared,
            delegateQueue: nil
        )
        let (s, c) = AsyncStream<JellyfinSocketMessage>.makeStream()
        self.stream = s
        self.continuation = c
    }

    /// The message stream. `AsyncStream` of a `Sendable` element is itself
    /// `Sendable`, and `stream` is an immutable `let`, so this is safe to read
    /// without hopping onto the actor.
    public nonisolated var messages: AsyncStream<JellyfinSocketMessage> { stream }

    public func start() {
        guard connectTask == nil, !isStopped else { return }
        connectTask = Task { await self.connectLoop() }
    }

    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        keepAliveTask?.cancel(); keepAliveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connectTask?.cancel(); connectTask = nil
        session.invalidateAndCancel()
        continuation.finish()
    }

    // MARK: - Connection loop

    private func connectLoop() async {
        while !isStopped {
            let ws = session.webSocketTask(with: endpoint.request(queryAuth: usingQueryAuth))
            task = ws
            ws.resume()
            var receivedFrame = false
            do {
                while !isStopped {
                    let frame = try await ws.receive()
                    // A successful frame means the connection is healthy again —
                    // reset the backoff so a long-lived session that drops once
                    // reconnects fast rather than inheriting an old penalty.
                    reconnectAttempts = 0
                    if !receivedFrame {
                        receivedFrame = true
                        if !usingQueryAuth { headerEverWorked = true }
                        // One line per connection: which authentication the
                        // server accepted is otherwise invisible.
                        socketLogger.info("Socket connected (auth: \(self.usingQueryAuth ? "ApiKey query" : "header", privacy: .public))")
                        continuation.yield(.reconnected)
                    }
                    handleFrame(frame)
                }
            } catch {
                if !isStopped {
                    socketLogger.debug("Socket dropped: \(error.localizedDescription, privacy: .public)")
                }
            }
            keepAliveTask?.cancel(); keepAliveTask = nil
            task = nil
            if isStopped { break }
            // Only an upgrade the SERVER answered counts against the header:
            // an attempt that never reached it (offline launch, an Apple TV
            // waking before its Wi-Fi) says nothing about authentication, and
            // counting it would put the token back in the URL for nothing.
            if !usingQueryAuth, !receivedFrame, let status = (ws.response as? HTTPURLResponse)?.statusCode {
                failedHeaderAttempts += 1
                if RealtimeSocketAuth.shouldFallBackToQuery(
                    usingQuery: usingQueryAuth,
                    headerEverWorked: headerEverWorked,
                    statusCode: status,
                    failedHeaderAttempts: failedHeaderAttempts
                ) {
                    usingQueryAuth = true
                    socketLogger.notice("Socket: header authentication refused (status \(status, privacy: .public)) — falling back to the ApiKey query item")
                    continue   // retry now, no backoff: nothing is wrong with the network
                }
            }
            reconnectAttempts += 1
            let delay = min(30.0, pow(2.0, Double(min(reconnectAttempts, 5))))
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        continuation.finish()
    }

    // MARK: - Frame handling

    private func handleFrame(_ frame: URLSessionWebSocketTask.Message) {
        let data: Data
        switch frame {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["MessageType"] as? String else { return }

        switch type {
        case "ForceKeepAlive":
            let seconds = (obj["Data"] as? NSNumber)?.doubleValue ?? 60
            startKeepAlive(interval: max(1, seconds / 2))
        case "KeepAlive":
            break // server echo — nothing to do
        case "SyncPlayCommand":
            if let d = obj["Data"] as? [String: Any], let cmd = Self.parseCommand(d) {
                continuation.yield(.syncPlayCommand(cmd))
            }
        case "SyncPlayGroupUpdate":
            if let d = obj["Data"] as? [String: Any] {
                continuation.yield(.syncPlayGroupUpdate(Self.parseGroupUpdate(d)))
            }
        case "Play":
            if let d = obj["Data"] as? [String: Any], let request = Self.parsePlay(d) {
                continuation.yield(.play(request))
            }
        case "UserUpdated":
            // Jellyfin pushes this to the account's own sessions when its user
            // record is saved. `AppState.currentUser` — and therefore every
            // permission gate read from `policy` — is a cache nothing else
            // refreshes for the life of the process, so without this an admin
            // granting or withdrawing Watch Together / « En direct » reached a
            // running client only at the next launch.
            continuation.yield(.userUpdated)
        case "GeneralCommand":
            if let d = obj["Data"] as? [String: Any], let message = Self.parseDisplayMessage(d) {
                continuation.yield(.displayMessage(message))
            }
        case "Playstate":
            if let d = obj["Data"] as? [String: Any], let command = Self.parsePlaystate(d) {
                continuation.yield(.playstate(command))
            }
        default:
            // `UserDataChanged`, `LibraryChanged`, `Sessions`, … —
            // deliberately unhandled. Adding a case here is how a new consumer
            // joins, not by opening a second socket.
            break
        }
    }

    // MARK: - Parsing (pure + static, so it is unit testable without a live socket)

    static func parseCommand(_ d: [String: Any]) -> SyncPlayCommand? {
        guard let raw = d["Command"] as? String,
              let kind = SyncPlayCommand.Kind(rawValue: raw) else { return nil }
        return SyncPlayCommand(
            command: kind,
            positionTicks: (d["PositionTicks"] as? NSNumber)?.intValue,
            when: (d["When"] as? String).flatMap(SyncPlayDateParser.date(from:)),
            emittedAt: (d["EmittedAt"] as? String).flatMap(SyncPlayDateParser.date(from:)),
            playlistItemId: d["PlaylistItemId"] as? String
        )
    }

    static func parseGroupUpdate(_ d: [String: Any]) -> SyncPlayGroupUpdate {
        let rawType = d["Type"] as? String ?? ""
        let groupId = d["GroupId"] as? String
        var group: SyncPlayGroup?
        var userName: String?
        var state: String?
        var playlist: [String] = []
        var playlistItemIds: [String] = []
        var playingItemIndex: Int?
        var startPositionTicks: Int?
        var isPlaying: Bool?

        let inner = d["Data"]
        if let dict = inner as? [String: Any] {
            state = dict["State"] as? String
            // GroupJoined / GroupLeft carry a GroupInfoDto; decode it if the
            // shape matches (has a group id / name).
            if dict["GroupId"] != nil || dict["GroupName"] != nil,
               let blob = try? JSONSerialization.data(withJSONObject: dict) {
                group = try? JSONDecoder().decode(SyncPlayGroup.self, from: blob)
            }
            // PlayQueue — the update that says WHAT the group is watching.
            // The payload is `PlayQueueUpdate`: the queue lives under
            // `Playlist` as `SyncPlayQueueItem { ItemId, PlaylistItemId }`,
            // never a bare `ItemIds` array.
            if let items = dict["Playlist"] as? [[String: Any]] {
                // Kept positionally aligned — `PlayingItemIndex` addresses both
                // lists, so an entry dropped from one must drop from the other.
                let entries = items.compactMap { entry -> (String, String)? in
                    guard let itemId = entry["ItemId"] as? String, !itemId.isEmpty else { return nil }
                    return (itemId, entry["PlaylistItemId"] as? String ?? "")
                }
                playlist = entries.map(\.0)
                playlistItemIds = entries.map(\.1)
            }
            playingItemIndex = (dict["PlayingItemIndex"] as? NSNumber)?.intValue
            startPositionTicks = (dict["StartPositionTicks"] as? NSNumber)?.intValue
            isPlaying = (dict["IsPlaying"] as? NSNumber)?.boolValue
        } else if let s = inner as? String {
            userName = s // UserJoined / UserLeft → bare username
        }

        return SyncPlayGroupUpdate(
            type: SyncPlayGroupUpdate.Kind(rawValue: rawType),
            rawType: rawType,
            groupId: groupId,
            group: group,
            userName: userName,
            state: state,
            playlist: playlist,
            playlistItemIds: playlistItemIds,
            playingItemIndex: playingItemIndex,
            startPositionTicks: startPositionTicks,
            isPlaying: isPlaying
        )
    }

    static func parsePlay(_ d: [String: Any]) -> RemotePlayRequest? {
        guard let ids = d["ItemIds"] as? [String], !ids.isEmpty else { return nil }
        return RemotePlayRequest(
            itemIds: ids,
            playCommand: d["PlayCommand"] as? String ?? "",
            startPositionTicks: (d["StartPositionTicks"] as? NSNumber)?.intValue,
            mediaSourceId: d["MediaSourceId"] as? String
        )
    }

    static func parseDisplayMessage(_ d: [String: Any]) -> RemoteDisplayMessage? {
        guard let name = d["Name"] as? String,
              name.caseInsensitiveCompare("DisplayMessage") == .orderedSame else { return nil }
        // `Arguments` is a string→string map in Jellyfin's `GeneralCommand`.
        guard let arguments = d["Arguments"] as? [String: Any] else { return nil }
        guard let text = (arguments["Text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        let header = (arguments["Header"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return RemoteDisplayMessage(
            header: (header?.isEmpty == false) ? header : nil, text: text,
            timeoutMs: (arguments["TimeoutMs"] as? String).flatMap(Int.init),
            invitation: SessionInvitation(arguments: arguments)
        )
    }

    /// `Playstate` → `{ Command, SeekPositionTicks, ControllingUserId }`
    /// (`PlaystateRequest`). Matched case-insensitively: jellyfin-web posts
    /// `stop` / `nextTrack` / `seek` in camel case, and while the server
    /// forwards the enum's own spelling today, nothing promises it. Returns
    /// `nil` for anything the app does not execute (`Rewind`, `FastForward`,
    /// an unknown future value) and for a `Seek` with no usable target — a
    /// seek to a guessed 0 would restart the film.
    static func parsePlaystate(_ d: [String: Any]) -> RemotePlaystateCommand? {
        guard let raw = d["Command"] as? String,
              let kind = RemotePlaystateCommand.Kind.allCases.first(where: {
                  $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame
              }) else { return nil }
        guard kind == .seek else { return RemotePlaystateCommand(kind: kind) }
        guard let ticks = (d["SeekPositionTicks"] as? NSNumber)?.intValue, ticks >= 0 else { return nil }
        return RemotePlaystateCommand(kind: .seek, seekPositionTicks: ticks)
    }

    // MARK: - Keep-alive

    private func startKeepAlive(interval: TimeInterval) {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.sendKeepAlive()
            }
        }
    }

    private func sendKeepAlive() async {
        guard let task, !isStopped else { return }
        try? await task.send(.string(#"{"MessageType":"KeepAlive","Data":""}"#))
    }
}

// MARK: - Hub

/// Owns the app's **single** realtime socket and fans its messages out to every
/// consumer that asks for them.
///
/// This exists because of the one-socket rule above. Remote control (always on
/// by default) and Watch Together (on only during a session) both need the same
/// `/socket`, they come and go independently, and neither may assume it is
/// alone. The hub reference-counts: the socket opens on the first subscriber
/// and closes when the last one leaves, so a device with Watch Together idle
/// costs exactly what it costs today.
///
/// A subscriber that asks for a **different** endpoint than the live one — a
/// server switch, a re-login that mints a new token — rebuilds the socket for
/// everybody, which is correct: the old one points at a session that no longer
/// exists.
public actor JellyfinSocketHub {
    public static let shared = JellyfinSocketHub()

    /// A consumer's handle. Hold the `id` to unsubscribe; iterate `messages`.
    public struct Subscription: Sendable {
        public let id: UUID
        public let messages: AsyncStream<JellyfinSocketMessage>
    }

    private var socket: JellyfinSocket?
    private(set) var activeEndpoint: RealtimeSocketEndpoint?
    private var pump: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<JellyfinSocketMessage>.Continuation] = [:]
    /// Whether this session's socket has delivered a first frame yet — what
    /// tells a first connection (swallowed) from a re-connection (announced).
    /// Survives `repoint` (same session, new route), reset by any other rebuild.
    private var hasConnected = false

    init() {}

    /// Number of live consumers. Test seam — and the thing the one-socket rule
    /// is actually about.
    public var subscriberCount: Int { subscribers.count }

    public func subscribe(endpoint: RealtimeSocketEndpoint) -> Subscription {
        let id = UUID()
        let (stream, continuation) = AsyncStream<JellyfinSocketMessage>.makeStream()
        subscribers[id] = continuation
        ensureSocket(endpoint: endpoint)
        return Subscription(id: id, messages: stream)
    }

    public func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.finish()
        if subscribers.isEmpty { teardown() }
    }

    /// Test seam: identity of the live socket instance (nil when none).
    var activeSocketIdentity: ObjectIdentifier? { socket.map(ObjectIdentifier.init) }

    /// Moves the live socket onto a new dial endpoint — the route changed (LAN
    /// <-> public) but the session did not, so the subscribers stay. A no-op with
    /// no subscriber or no socket (the next `subscribe` builds on the endpoint it
    /// is handed) and when the endpoint is the one already in use. Synchronous on
    /// the actor, so it cannot interleave with `subscribe` / `unsubscribe`.
    public func repoint(endpoint: RealtimeSocketEndpoint) {
        guard !subscribers.isEmpty, socket != nil, let activeEndpoint,
              !activeEndpoint.isSameConnection(as: endpoint) else { return }
        ensureSocket(endpoint: endpoint, sameSession: true)
    }

    // MARK: - Private

    private func ensureSocket(endpoint: RealtimeSocketEndpoint, sameSession: Bool = false) {
        // Explicit identity (socket URL + token), never the tokenised URL it
        // used to be — see `RealtimeSocketEndpoint.isSameConnection`.
        if let activeEndpoint, activeEndpoint.isSameConnection(as: endpoint), socket != nil { return }
        // Close-before-open, and the ordering is load-bearing: a detached
        // `stop()` leaves the outgoing `URLSessionWebSocketTask` resumed and
        // connected until it wins its hop, so for that window the app holds TWO
        // `/socket` connections against the same server-side session — the exact
        // condition this hub exists to make impossible. The pump awaits the
        // closer before starting.
        //
        // `teardown` stays synchronous on purpose: making it `async` would open
        // a suspension point inside `ensureSocket`, letting two concurrent
        // `subscribe` calls both pass the `activeEndpoint` check and both build a
        // socket — trading one race for a worse one.
        let closing = teardown()
        if !sameSession { hasConnected = false }
        let socket = JellyfinSocket(endpoint: endpoint)
        self.socket = socket
        self.activeEndpoint = endpoint
        pump = Task { [weak self] in
            await closing.value
            await socket.start()
            for await message in socket.messages {
                await self?.broadcast(message)
            }
        }
    }

    /// Internal rather than private so the tests can feed it what a socket yields.
    func broadcast(_ message: JellyfinSocketMessage) {
        if message == .reconnected, !hasConnected {
            hasConnected = true
            return
        }
        for continuation in subscribers.values {
            continuation.yield(message)
        }
    }

    /// Drops the socket but NOT the subscribers — an endpoint change rebuilds under
    /// them and they keep receiving, which is what makes a server switch
    /// invisible to a consumer that is still interested.
    @discardableResult
    private func teardown() -> Task<Void, Never> {
        pump?.cancel()
        pump = nil
        let outgoing = socket
        socket = nil
        activeEndpoint = nil
        return Task { await outgoing?.stop() }
    }
}
