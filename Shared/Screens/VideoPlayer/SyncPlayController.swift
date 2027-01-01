import Foundation
import CinemaxKit
import OSLog

private let syncLogger = Logger(subsystem: "com.cinemax", category: "SyncPlay")

/// Drives a SyncPlay ("Regarder ensemble") session: owns the current group, the
/// subscription to the shared realtime socket, the client↔server clock offset,
/// and the bridge to whatever player surface is on screen.
///
/// When `isInGroup`, the presenter routes the user's play / pause / seek through
/// this controller (which hits the REST endpoint) instead of applying them
/// locally; the server echoes the command back over the socket and *that* echo
/// is what moves the playhead, so every participant stays in lockstep.
///
/// **What the protocol does and does not give us**, because two pieces of UI
/// depend on knowing the difference:
/// - Who is in the group: yes (`participants`, usernames).
/// - What the group is watching: yes, but only over the socket
///   (`PlayQueue`) — `GET /SyncPlay/List` returns `GroupInfoDto`, which carries
///   no item at all. A group's title is therefore unknowable until you join.
/// - Per-participant transport state: **no**. `GroupStateUpdate` is
///   `{ State, Reason }`: it says the group is waiting, never who for. Any
///   "waiting for Paul" would be inventing that name, so the UI says "waiting
///   for a participant".
@MainActor
@Observable
final class SyncPlayController {
    static let shared = SyncPlayController()

    // MARK: Observable state

    private(set) var group: SyncPlayGroup?
    private(set) var participants: [String] = []
    /// Group-level transport state. Drives the "waiting" affordance.
    private(set) var groupState: SyncPlayGroupState = .idle
    /// The item the group is watching, learned from `PlayQueue`.
    private(set) var currentItemId: String?
    /// The title the group has just made this device open (`onQueueChanged`) —
    /// never one queued from here. What is up on a fiche gives way to it.
    private(set) var openingItemId: String?
    /// The group was on another title before that one: it moved, this device
    /// did not just join. Its fiche says so (« Le groupe passe à … »).
    @ObservationIgnored private(set) var movedToAnotherTitle = false
    /// How many titles the group has made this device open. A playback keeps
    /// the count it was asked at: once it has moved on, the group wants another
    /// title, and that playback neither speaks for this device nor, on its way
    /// out, leaves the group. A count, not the item id: A → B → A is two moves.
    @ObservationIgnored private(set) var titleCount = 0
    /// The queue ENTRY the group is on. Quoted back in every `Ready` /
    /// `Buffering` report: Jellyfin matches a report against this, so sending
    /// `nil` — which this client always did — means the report names no entry,
    /// the participant is never counted ready, and the group sits in `Waiting`
    /// with a black screen and no explanation.
    @ObservationIgnored private(set) var currentPlaylistItemId: String?

    var isInGroup: Bool { group != nil }
    var groupName: String? { group?.name }
    /// The group is held while a participant finishes buffering. Everyone's
    /// picture is frozen; this is what lets the player say so instead of
    /// looking broken.
    var isWaitingForParticipants: Bool { isInGroup && groupState == .waiting }

    // MARK: Dependencies (set on activation)

    @ObservationIgnored private var api: (any SyncPlayAPI)?
    @ObservationIgnored private var loc: LocalizationManager?
    @ObservationIgnored private var toast: ToastCenter?
    /// The signed-in user's Jellyfin username. Read by the player HUD so the
    /// viewer's own chip says "You" rather than showing them their own name.
    @ObservationIgnored private(set) var currentUserName: String?
    /// An item this client itself just queued. The server echoes `PlayQueue`
    /// back to the sender like every other participant, and announcing our own
    /// echo would ask the app to open what it is already opening.
    @ObservationIgnored private var selfQueuedItemId: String?

    // MARK: Socket + clock

    /// Our handle on the app's single realtime socket. `JellyfinSocketHub` owns
    /// the connection; remote control subscribes to the same one.
    @ObservationIgnored private var subscription: UUID?
    @ObservationIgnored private var socketTask: Task<Void, Never>?
    /// Estimated `serverClock - localClock`, in seconds. A command's server
    /// `When` maps to local time via `When - clockOffset`.
    @ObservationIgnored private var clockOffset: TimeInterval = 0
    @ObservationIgnored private var scheduledCommandTask: Task<Void, Never>?
    /// A re-join in progress after the socket came back — see `socketDidReconnect`.
    @ObservationIgnored private var rejoin: Rejoin?
    @ObservationIgnored private var rejoinWatchdog: Task<Void, Never>?
    /// The re-join's `Join` request while it is out. A `Leave` waits for it:
    /// landing first, it would be undone by the `Join` behind it, and a
    /// session re-joined with nobody left to report `Ready` holds the group.
    @ObservationIgnored private var rejoinRequest: Task<Void, Never>?
    /// How long a re-join may take to hear the group's queue, then to report
    /// `Ready`, before this participant leaves rather than hold the group.
    /// `var` for the tests only.
    static var rejoinDeadline: Duration = .seconds(15)

    private enum Rejoin {
        /// `Join` sent; the server's `PlayQueue` has not come back yet.
        case awaitingQueue
        /// Seeking to the group's position; `Ready` goes out when it settles.
        case seeking
    }

    // MARK: Playback bridge (injected by the presenter)

    /// The player surface's transport hooks. All `@MainActor` — the controller
    /// only ever calls them on the main actor. They call the engine directly
    /// (never re-emit), so applying an inbound command can't loop back out.
    struct PlaybackBridge {
        let play: @MainActor () -> Void
        let pause: @MainActor () -> Void
        let seekMs: @MainActor (Int) -> Void
        let positionMs: @MainActor () -> Int
        /// Server `Stop` handling. v1: pause in place (don't tear down).
        let stop: @MainActor () -> Void
        /// Where the playhead is GOING: the target of a seek still in flight,
        /// else the live position. `positionMs` stays the position actually
        /// reached (what `Ready` must report); this one answers "would a seek
        /// to X move anything?". `nil` falls back to `positionMs`.
        var headingMs: (@MainActor () -> Int)?
        /// The title up here, or the one previous / next is already opening.
        var itemId: (@MainActor () -> String)?
    }

    /// A `Pause` / `Unpause` carrying a position the player already holds (or
    /// is already seeking to) within this distance fires no engine seek. Both
    /// used to seek unconditionally — two engine seeks per participant per
    /// pause/resume cycle, and on resume a picture that jumped back by the
    /// latency (0.4 s measured, see `reportSeekSettled`). A `Seek` command
    /// always seeks (audit 2026-11-19, PL-15).
    nonisolated static let transportSeekToleranceMs = 500

    nonisolated static func transportNeedsSeek(targetMs: Int, headingMs: Int) -> Bool {
        abs(targetMs - headingMs) > transportSeekToleranceMs
    }

    @ObservationIgnored private var bridge: PlaybackBridge?
    /// The position of the last command received with no player yet (a `Seek`
    /// while the film was on its way), newer than the queue's.
    @ObservationIgnored private var missedPositionTicks: Int?

    /// How long after applying a remote command the engine's own state changes
    /// are treated as that command's echo rather than as the user's doing.
    ///
    /// This used to be a `defer`-reset boolean around the synchronous bridge
    /// calls — which suppressed nothing, because the engine reports buffering
    /// and readiness *asynchronously*, long after the `defer` had already put
    /// the flag back. A window is the honest shape: the echo arrives later, so
    /// the guard has to still be up later.
    private static let remoteEchoWindow: TimeInterval = 1.0
    @ObservationIgnored private var remoteEchoUntil: Date = .distantPast

    /// True while an inbound command's echo is still expected — lets the
    /// presenter suppress the buffering/ready reports the command induces.
    var isApplyingRemoteCommand: Bool { Date() < remoteEchoUntil }

    /// Notified whenever the session's shape changes — participants, group
    /// state, membership — so a UIKit HUD can repaint without observation.
    @ObservationIgnored var onSessionChanged: (@MainActor () -> Void)?

    /// Notified when the group's queue names an item, with its position in
    /// ticks. This is how a participant learns **what to open**; nothing else
    /// tells them.
    @ObservationIgnored var onQueueChanged: (@MainActor (String, Int) -> Void)?

    private init() {}

    private static let ticksPerMillisecond = 10_000

    /// One permanent trace line per session event.
    ///
    /// A Watch Together session is invisible from the outside: when it stalls,
    /// the only symptom is a picture that never starts, which is
    /// indistinguishable from a stream that failed to open. Without a trace a
    /// remote log cannot even answer *did the group leave `Waiting`?* — the
    /// first question any report of "rien ne se passe" raises. Same reasoning as
    /// the `CINEMAX-AUDIO` line, and the same discipline: names and ids only,
    /// never a URL and never a token. Internal so the player's leave
    /// confirmation (#175) traces under the same prefix.
    func trace(_ message: String) {
        syncLogger.notice("CINEMAX-SYNCPLAY ▸ \(message, privacy: .public)")
    }

    // MARK: - Group lifecycle (driven by the UI)

    /// Creates a group and starts a session. The realtime subscription + clock
    /// are spun up first so we're ready for the server's `GroupJoined` echo.
    func createGroup(
        named name: String,
        api: any SyncPlayAPI,
        loc: LocalizationManager,
        toast: ToastCenter,
        currentUserName: String?
    ) async -> Bool {
        prepare(api: api, loc: loc, toast: toast, currentUserName: currentUserName)
        startSession()
        let previous = group
        do {
            try await api.syncPlayNewGroup(name: name)
            // Optimistic placeholder until the socket's GroupJoined refines it —
            // unless it came first: without its id, no re-join after a cut.
            if group == previous {
                group = SyncPlayGroup(id: "", name: name, participants: currentUserName.map { [$0] } ?? [])
                participants = group?.participants ?? []
            }
            trace("groupe créé « \(name) » — en attente de l'écho GroupJoined")
            notifySessionChanged()
            return true
        } catch {
            reportError(error)
            teardownSession()
            return false
        }
    }

    /// How long a join waits for the server's `GroupJoined` (1 s).
    private static let groupJoinedPolls = 20
    @ObservationIgnored private var isJoining = false

    /// Joins an existing group and starts a session.
    func joinGroup(
        _ target: SyncPlayGroup,
        api: any SyncPlayAPI,
        loc: LocalizationManager,
        toast: ToastCenter,
        currentUserName: String?
    ) async -> Bool {
        prepare(api: api, loc: loc, toast: toast, currentUserName: currentUserName)
        startSession()
        let session = outboundSession
        isJoining = true
        defer { isJoining = false }
        do {
            try await api.syncPlayJoinGroup(groupId: target.id)
            // `GroupJoined` says what the group is doing NOW, and comes within
            // milliseconds of this answer, before or after it. `target` is the
            // list's copy, as old as the sheet: used only if nothing comes.
            for _ in 0..<Self.groupJoinedPolls where group?.id != target.id && session == outboundSession {
                try? await Task.sleep(for: .milliseconds(50))
            }
            // Refused, or left, in the meantime: already torn down.
            guard session == outboundSession else { return false }
            if group?.id != target.id {
                group = target
                participants = target.participants
                applyState(target.state)
            }
            trace("groupe rejoint id=\(target.id) participants=\(target.participants.count)")
            notifySessionChanged()
            toast.info(loc.localized("syncplay.joined"))
            return true
        } catch {
            reportError(error)
            teardownSession()
            return false
        }
    }

    /// Sets the group's queue to a single item (the creator, at Play time).
    func setQueue(itemId: String, startPositionTicks: Int) async {
        guard let api else { return }
        selfQueuedItemId = itemId
        do {
            try await api.syncPlaySetNewQueue(itemIds: [itemId], startPositionTicks: startPositionTicks)
        } catch {
            syncLogger.error("SyncPlay setQueue failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Leaves the group and tears the session down (user-initiated).
    func leaveGroup() {
        let api = self.api
        let loc = self.loc
        let toast = self.toast
        let pendingJoin = rejoinRequest
        teardownSession()
        Task { await Self.tellServerWeLeft(api, after: pendingJoin) }
        if let loc, let toast { toast.info(loc.localized("syncplay.left")) }
    }

    /// Home's card is asked again once the server has ANSWERED: its list still
    /// names the viewer until then, and « Vous y êtes » stayed up to the next
    /// 20 s poll.
    private static func tellServerWeLeft(_ api: (any SyncPlayAPI)?, after pendingJoin: Task<Void, Never>?) async {
        await pendingJoin?.value
        try? await api?.syncPlayLeaveGroup()
        NotificationCenter.default.post(name: .cinemaxLiveSessionsChanged, object: nil)
    }

    /// The session this group belonged to is gone — logout, server switch, user
    /// switch. Tears down locally and deliberately does **not** call
    /// `syncPlayLeaveGroup`: the client has already been repointed, so the REST
    /// call would land on the wrong server.
    ///
    /// Without it, a switch from server A to server B leaves this controller
    /// subscribed while the hub rebuilds its socket against B — so B's transport
    /// commands get applied to a group that lives on A.
    func sessionDidEnd() {
        guard isInGroup || subscription != nil else { return }
        teardownSession()
    }

    /// The presenter's teardown, whoever closed the player. `titleCount`: the
    /// one it was opened at. Closed because the group moved to another title,
    /// the group is kept: that title's player is on its way.
    func playerDidClose(openedAt titleCount: Int) {
        guard titleCount == self.titleCount else { return }
        unbindPlayback()
        playbackDidDismiss()
    }

    /// This device's player is gone, or will never come. v1 ties
    /// the group's lifetime to the player: closing playback leaves. A USER
    /// close has already been confirmed by then (« Quitter la séance ? »,
    /// `SyncPlayLeaveConfirmation`, #175); a system close — error, end of
    /// media — is deliberately not asked about.
    func playbackDidDismiss() {
        guard isInGroup else { return }
        leaveGroup()
    }

    // MARK: - Playback bridge

    /// Binds a player surface. Called **unconditionally** when a player opens,
    /// not only when a group already exists.
    ///
    /// It used to be guarded on `isInGroup` and run once, at open — so a player
    /// that was already running when the user joined a group never received the
    /// bridge at all: the group formed server-side, the transport stayed local,
    /// nothing synchronised, and no error was raised anywhere. Binding always
    /// and letting the group's absence be the no-op removes the whole class of
    /// ordering bug, and is what makes joining from an open player possible.
    ///
    /// `titleCount`: see `playerDidClose`. A player that comes up after the
    /// group moved on is about to be closed: bound, it would answer the group
    /// for a title it does not show.
    func bindPlayback(_ bridge: PlaybackBridge, openedAt titleCount: Int) {
        guard titleCount == self.titleCount else { return }
        self.bridge = bridge
        if let ticks = missedPositionTicks {
            missedPositionTicks = nil
            bridge.seekMs(ticks / Self.ticksPerMillisecond)
        }
        notifySessionChanged()
    }

    func unbindPlayback() {
        bridge = nil
        scheduledCommandTask?.cancel()
        scheduledCommandTask = nil
    }

    // MARK: - Outbound (user actions → server; the echo applies locally)

    func userDidPlay() {
        guard isInGroup, let api else { return }
        enqueueOutbound("Unpause") { try await api.syncPlayUnpause() }
    }

    func userDidPause() {
        guard isInGroup, let api else { return }
        enqueueOutbound("Pause") { try await api.syncPlayPause() }
    }

    func userDidSeek(toMs ms: Int) {
        guard isInGroup, let api else { return }
        let ticks = max(0, ms) * Self.ticksPerMillisecond
        enqueueOutbound("Seek") { try await api.syncPlaySeek(positionTicks: ticks) }
    }

    // MARK: - Buffering / ready reporting

    func reportBuffering() {
        guard isInGroup, !isApplyingRemoteCommand, let api, let bridge else { return }
        let ticks = max(0, bridge.positionMs()) * Self.ticksPerMillisecond
        let entry = currentPlaylistItemId
        sendReport("Buffering") { try await api.syncPlayBuffering(positionTicks: ticks, isPlaying: false, playlistItemId: entry) }
    }

    /// - `opened`: the film has just opened — never the echo of a command, even
    ///   one received during the opening, and said only once.
    func reportReady(isPlaying: Bool, opened: Bool = false) {
        guard isInGroup, opened || !isApplyingRemoteCommand, let api, let bridge else { return }
        let ticks = max(0, bridge.positionMs()) * Self.ticksPerMillisecond
        let entry = currentPlaylistItemId
        // The entry id is what the server matches the report against. Logged
        // because sending none is invisible from the outside and stalls the
        // whole group in `Waiting`.
        trace("Ready envoyé position=\(ticks) lecture=\(isPlaying) entrée=\(entry ?? "AUCUNE")")
        sendReport("Ready") { try await api.syncPlayReady(positionTicks: ticks, isPlaying: isPlaying, playlistItemId: entry) }
    }

    /// A seek has settled: frames are flowing again at the new position.
    ///
    /// **RULE — a seek MUST re-announce readiness, and this report is
    /// deliberately NOT gated on `isApplyingRemoteCommand`.** A seek is what
    /// puts the whole group into `Waiting` server-side, and the server leaves
    /// that state only when every participant reports ready again. The only two
    /// callers of `reportReady` were engine state transitions (`.playing` /
    /// `.paused` in `VLCStreamPresenter`) — and libVLC emits **no** state change
    /// when a seek settles on an already-open stream, so nothing ever fired.
    /// Measured on device 2026-09-06: after one ±10 s seek both clients went
    /// `Playing → Waiting` in the same millisecond, neither sent `Ready` again,
    /// and a full-screen "En attente d'un participant" veil stood for at least
    /// 7 min 41 s over a picture playing normally — ended by tearing the players
    /// down, not by the app. It survived the other participant leaving.
    ///
    /// The echo guard exists to stop an inbound command's *engine* echo looping
    /// back out. Applying it here would defeat the purpose: an inbound `Seek` is
    /// precisely the command that raises the window, and a fast settle would
    /// land inside its 1 s and be swallowed, leaving the group waiting for ever.
    /// The measured case settled at +2.3 s and squeaked through — luck, not
    /// design.
    ///
    /// **What replaces the echo guard is `groupState == .waiting`, and it is
    /// load-bearing, not a tidy-up.** Reporting on every settle instead — the
    /// first shape of this fix — closed a feedback loop, measured on device the
    /// same day: `Ready` at 220.067 s → the server answers `Unpause` at
    /// 219.697 s → that seeks backwards → settles → `Ready` again → … every
    /// 0.6 s, for ever, the picture jerking back 0.4 s each time. A group that
    /// is already `Playing` is waiting on nobody, so there is nothing to
    /// announce; only a group in `Waiting` is holding for this report. That is
    /// also exactly the protocol: a seek drives the group to `Waiting`, each
    /// participant answers `Ready`, and the server unpauses when all have.
    /// `SyncPlaySeekSettleReadyTests` locks every half.
    func reportSeekSettled(isPlaying: Bool) {
        guard isInGroup, groupState == .waiting, let api, let bridge else { return }
        let ticks = max(0, bridge.positionMs()) * Self.ticksPerMillisecond
        let entry = currentPlaylistItemId
        if rejoin == .seeking {
            rejoin = nil
            rejoinWatchdog?.cancel(); rejoinWatchdog = nil
        }
        trace("calage terminé — Ready réémis position=\(ticks) lecture=\(isPlaying) entrée=\(entry ?? "AUCUNE")")
        sendReport("Ready") { try await api.syncPlayReady(positionTicks: ticks, isPlaying: isPlaying, playlistItemId: entry) }
    }

    /// The last outbound TRANSPORT command in flight. Each new one waits for
    /// it, so the server receives pause / seek / unpause in the order the user
    /// acted — three independent tasks could land in any order (audit
    /// 2026-09-22, low). A failure is logged, where `try?` dropped it.
    ///
    /// Only the transport commands queue. `Ready` / `Buffering` are state
    /// REPORTS the group is waiting on: queued behind a request stalled for
    /// the session's 30–60 s, they would hold every participant in `Waiting`,
    /// the very state the SyncPlay RULEs exist to end — and the server would
    /// date their position at the send, not at the report. They go out at
    /// once (`sendReport`), as before, only now with the failure logged.
    @ObservationIgnored private var outboundTail: Task<Void, Never>?
    /// Bumped by `teardownSession`: a command queued for a group that has
    /// since been left (or a server switched away from) is dropped instead of
    /// reaching the next group or the next server.
    @ObservationIgnored private var outboundSession = 0

    private func enqueueOutbound(_ label: String, _ command: @escaping @Sendable () async throws -> Void) {
        let previous = outboundTail
        let session = outboundSession
        outboundTail = Task { [weak self] in
            await previous?.value
            guard let self, self.outboundSession == session else { return }
            do {
                try await command()
            } catch {
                syncLogger.error("SyncPlay: \(label, privacy: .public) failed — \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func sendReport(_ label: String, _ report: @escaping @Sendable () async throws -> Void) {
        Task {
            do {
                try await report()
            } catch {
                syncLogger.error("SyncPlay: \(label, privacy: .public) failed — \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Test seam: waits for every outbound command queued so far.
    func drainOutbound() async {
        await outboundTail?.value
    }

    // MARK: - Session plumbing

    private func prepare(
        api: any SyncPlayAPI,
        loc: LocalizationManager,
        toast: ToastCenter,
        currentUserName: String?
    ) {
        self.api = api
        self.loc = loc
        self.toast = toast
        self.currentUserName = currentUserName
    }

    private func startSession() {
        startSocket()
        Task { await self.sampleClock() }
    }

    private func startSocket() {
        guard let api, let endpoint = api.makeRealtimeSocketEndpoint() else {
            syncLogger.error("SyncPlay: no realtime socket endpoint (not connected?)")
            return
        }
        socketTask?.cancel()
        let previous = subscription
        subscription = nil

        socketTask = Task { @MainActor [weak self] in
            let handle = await JellyfinSocketHub.shared.subscribe(endpoint: endpoint)
            // Re-check AFTER the hop. `teardownSession` cancels this task, but
            // it cannot unsubscribe a handle that did not exist yet — and since
            // `self` is a process singleton, a `weak self` guard can never fail
            // here, so cancellation is the only signal there is. Without this,
            // a group whose creation fails fast (offline) leaves an orphan
            // subscription that keeps `subscribers` non-empty forever: the hub
            // then never closes the socket, and a WebSocket carrying the OLD
            // server's token survives logout for the life of the process.
            guard !Task.isCancelled, self != nil else {
                await JellyfinSocketHub.shared.unsubscribe(handle.id)
                return
            }
            // Bind weakly — a strong local held across the loop's awaits would
            // pin the controller for the stream's whole life and make the
            // `[weak self]` capture inert.
            self?.subscription = handle.id
            // Release the previous handle only once the new one is in hand:
            // dropping it first can empty the hub and close the shared socket,
            // which then reopens a beat later — a flap of the one connection
            // remote control is also using.
            if let previous { await JellyfinSocketHub.shared.unsubscribe(previous) }
            for await message in handle.messages {
                guard let self else { return }
                self.handle(message)
            }
        }
    }

    private func teardownSession() {
        outboundSession &+= 1
        rejoin = nil
        rejoinWatchdog?.cancel(); rejoinWatchdog = nil
        rejoinRequest = nil
        group = nil
        participants = []
        groupState = .idle
        currentItemId = nil
        openingItemId = nil
        movedToAnotherTitle = false
        missedPositionTicks = nil
        currentPlaylistItemId = nil
        selfQueuedItemId = nil
        scheduledCommandTask?.cancel(); scheduledCommandTask = nil
        socketTask?.cancel(); socketTask = nil
        if let subscription {
            // Drops only OUR subscription; the hub keeps the socket up for
            // remote control, which is on by default.
            Task { await JellyfinSocketHub.shared.unsubscribe(subscription) }
        }
        subscription = nil
        clockOffset = 0
        remoteEchoUntil = .distantPast
        notifySessionChanged()
    }

    private func notifySessionChanged() {
        onSessionChanged?()
    }

    private func reportError(_ error: Error) {
        syncLogger.error("SyncPlay error: \(error.localizedDescription, privacy: .public)")
        guard let loc, let toast else { return }
        toast.error(loc.localized("syncplay.error"), message: loc.userFacingMessage(for: error))
    }

    // MARK: - Clock offset

    /// Averages a few `GetUtcTime` round-trips (NTP-style) to estimate the
    /// server↔client offset. ~100 ms accuracy is plenty for v1.
    private func sampleClock() async {
        guard let api else { return }
        var samples: [TimeInterval] = []
        for _ in 0..<3 {
            let t0 = Date()
            guard let utc = try? await api.syncPlayGetUtcTime() else { continue }
            let t3 = Date()
            // offset = ((serverRecv - t0) + (serverTrans - t3)) / 2
            let offset = (utc.requestReceptionTime.timeIntervalSince(t0)
                          + utc.responseTransmissionTime.timeIntervalSince(t3)) / 2
            samples.append(offset)
        }
        guard !samples.isEmpty else { return }
        clockOffset = samples.reduce(0, +) / Double(samples.count)
        syncLogger.debug("SyncPlay clock offset ≈ \(String(format: "%.0f", self.clockOffset * 1000)) ms")
    }

    // MARK: - Inbound handling

    /// The hub delivers every frame to every consumer, so remote-control
    /// traffic arrives here too and is ignored — `RemoteControlListener` owns
    /// that half.
    private func handle(_ message: JellyfinSocketMessage) {
        switch message {
        case .syncPlayCommand(let command): schedule(command)
        case .syncPlayGroupUpdate(let update): apply(update)
        case .reconnected: socketDidReconnect()
        case .play, .displayMessage, .playstate, .userUpdated: break
        }
    }

    // MARK: - Re-join after a socket drop

    /// The socket is back. Jellyfin dropped this session from the group when
    /// the socket closed (see `JellyfinSocketMessage.reconnected`), and every
    /// Pause / Seek / Unpause of the gap is lost — the player kept its own
    /// position under a HUD still showing the group (audit 2026-11-19, PL-13).
    ///
    /// Re-joining is the server's own recovery, traced on 10.11.0: `Join`
    /// answers `GroupJoined` + `PlayQueue` (the group's CURRENT position), puts
    /// the whole group in `Waiting`, and holds it there until this session
    /// reports `Ready` from that position. So the re-join must finish what it
    /// starts — `applyRejoinQueue` seeks and the settle reports — or leave: a
    /// member that re-joined and stays mute freezes everyone (`rejoinDeadline`).
    ///
    /// Internal rather than private so the tests can drive it as the hub does.
    func socketDidReconnect() {
        // The optimistic `""` id of a group still being created names nothing.
        // One re-join at a time — but a `Join` that FAILED leaves the state
        // armed with no request out, and a later reconnection may try again.
        guard let api, let group, !group.id.isEmpty,
              rejoin == nil || (rejoin == .awaitingQueue && rejoinRequest == nil) else { return }
        trace("socket rétabli — retour dans le groupe id=\(group.id)")
        rejoin = .awaitingQueue
        armRejoinWatchdog()
        let session = outboundSession
        rejoinRequest = Task { [weak self] in
            // The offset was sampled once, on another connection (and perhaps
            // another route): sample it again before any `When` is scheduled.
            await self?.sampleClock()
            // The user may have left meanwhile (player closed): a `Join` sent
            // now would put the session back with nobody to report `Ready`.
            guard let self, self.outboundSession == session, self.rejoin == .awaitingQueue else { return }
            do {
                try await api.syncPlayJoinGroup(groupId: group.id)
            } catch {
                syncLogger.error("SyncPlay: re-join failed — \(error.localizedDescription, privacy: .public)")
                // Left armed: a later reconnection tries again, and without
                // one the deadline leaves the group — never a participant
                // shown in a group the server no longer counts it in.
                guard self.outboundSession == session else { return }
                self.rejoinRequest = nil
            }
        }
    }

    /// The `PlayQueue` answering a re-join. Returns whether it consumed the update.
    private func applyRejoinQueue(changed: Bool, ticks: Int) -> Bool {
        guard rejoin == .awaitingQueue else { return false }
        guard let bridge, !changed else {
            // No player on screen (the lobby), or the group moved to another
            // title meanwhile: nothing to line up. The ordinary queue handling
            // opens the title, and its player's `Ready` ends the handshake.
            rejoin = nil
            rejoinWatchdog?.cancel(); rejoinWatchdog = nil
            return false
        }
        rejoin = .seeking
        trace("retour dans le groupe : calage sur \(ticks)")
        lineUp(bridge, onTicks: ticks)
        return true
    }

    /// Takes a player already on the group's title to the group's position;
    /// the settle reports `Ready`.
    private func lineUp(_ bridge: PlaybackBridge, onTicks ticks: Int) {
        // The server is in `Waiting` on us — it says so only after a `Ready`.
        groupState = .waiting
        remoteEchoUntil = Date().addingTimeInterval(Self.remoteEchoWindow)
        // The seek alone, in whatever state the player is: `SeekMachine` reports
        // a settle (→ `reportSeekSettled` → `Ready`) when the playhead moves
        // again, or at once when already paused. Pausing FIRST was tried and
        // never reported (simulator, 2026-11-19): the transition to `.paused`
        // closes the settle window through `endSettleInPause`, which leaves the
        // `Ready` to the `.paused` handler — silent inside the echo window.
        // The server accepts a `Ready` from a player still running up to a
        // second ahead of its position (traced), then sends `Unpause`.
        bridge.seekMs(ticks / Self.ticksPerMillisecond)
        notifySessionChanged()
    }

    private func armRejoinWatchdog() {
        rejoinWatchdog?.cancel()
        rejoinWatchdog = Task { [weak self] in
            try? await Task.sleep(for: Self.rejoinDeadline)
            guard !Task.isCancelled, let self, self.rejoin != nil else { return }
            self.abandonRejoin("délai dépassé")
        }
    }

    /// Leaves the group — server side too, the `Join` may have landed — so the
    /// others are not held in `Waiting` by a member that cannot answer.
    private func abandonRejoin(_ reason: String) {
        trace("retour dans le groupe abandonné : \(reason)")
        let api = self.api
        let wasIn = isInGroup
        let loc = self.loc
        let toast = self.toast
        let pendingJoin = rejoinRequest
        teardownSession()
        Task { await Self.tellServerWeLeft(api, after: pendingJoin) }
        if wasIn, let loc, let toast { toast.info(loc.localized("syncplay.groupEnded")) }
    }

    private func schedule(_ command: SyncPlayCommand) {
        scheduledCommandTask?.cancel()
        let offset = clockOffset
        scheduledCommandTask = Task { @MainActor [weak self] in
            if let when = command.when {
                let target = when.addingTimeInterval(-offset)
                let delay = target.timeIntervalSinceNow
                if delay > 0 {
                    // Cap the wait so a bogus far-future timestamp can't wedge us.
                    try? await Task.sleep(nanoseconds: UInt64(min(delay, 30) * 1_000_000_000))
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.applyCommand(command)
        }
    }

    /// Applies one inbound transport command. Internal rather than private so
    /// the tests can drive the echo window the way the socket does.
    func applyCommand(_ command: SyncPlayCommand) {
        guard let bridge else {
            // Where the group is now: the player being opened starts there.
            if isInGroup, command.command != .stop, let ticks = command.positionTicks { missedPositionTicks = ticks }
            trace("commande \(command.command.rawValue) reçue sans lecteur lié — position gardée")
            return
        }
        trace("commande appliquée : \(command.command.rawValue) position=\(command.positionTicks.map(String.init) ?? "—")")
        // Raise the echo window BEFORE touching the engine: its state-change
        // events arrive asynchronously, after this function has returned.
        remoteEchoUntil = Date().addingTimeInterval(Self.remoteEchoWindow)

        switch command.command {
        case .unpause:
            seekIfAway(command.positionTicks, bridge: bridge)
            bridge.play()
        case .pause:
            bridge.pause()
            seekIfAway(command.positionTicks, bridge: bridge)
        case .seek:
            if let ticks = command.positionTicks { bridge.seekMs(ticks / Self.ticksPerMillisecond) }
        case .stop:
            bridge.stop()
        }
    }

    /// `Pause` / `Unpause` only — see `transportSeekToleranceMs`.
    private func seekIfAway(_ ticks: Int?, bridge: PlaybackBridge) {
        guard let ticks else { return }
        let targetMs = ticks / Self.ticksPerMillisecond
        let headingMs = bridge.headingMs?() ?? bridge.positionMs()
        guard Self.transportNeedsSeek(targetMs: targetMs, headingMs: headingMs) else {
            trace("déjà en place (écart \(abs(targetMs - headingMs)) ms) — pas de calage")
            return
        }
        bridge.seekMs(targetMs)
    }

    /// Internal rather than private so the tests can feed it what the socket delivers.
    func apply(_ update: SyncPlayGroupUpdate) {
        switch update.type {
        case .groupJoined:
            if let g = update.group {
                group = g
                participants = g.participants
                applyState(g.state)
            }
            notifySessionChanged()
        case .userJoined:
            if let name = update.userName, !participants.contains(name) {
                participants.append(name)
                notifySessionChanged()
            }
        case .userLeft:
            if let name = update.userName {
                participants.removeAll { $0 == name }
                notifySessionChanged()
            }
        case .stateUpdate:
            applyState(update.state)
            notifySessionChanged()
        case .playQueue:
            applyQueue(update)
        case .groupLeft, .notInGroup, .groupDoesNotExist:
            handleServerRemoval(message: "syncplay.groupEnded")
        case .libraryAccessDenied:
            // The group is watching something this account cannot see. Saying
            // so is the whole value: the alternative is a session that joins
            // and then shows nothing, with no reason given.
            handleServerRemoval(message: "syncplay.libraryAccessDenied")
        case .none:
            break
        }
    }

    /// Applies the group's transport state. Internal rather than private so the
    /// tests can put the controller in the states the socket produces.
    func applyState(_ raw: String?) {
        guard let raw, let parsed = SyncPlayGroupState(rawValue: raw) else {
            if let raw { trace("état de groupe inconnu « \(raw) » — ignoré") }
            return
        }
        guard parsed != groupState else { return }
        trace("état du groupe : \(groupState.rawValue) → \(parsed.rawValue)")
        groupState = parsed
    }

    /// The `PlayQueue` update — the only thing that says what the group is
    /// watching. Dropping it is what left a joiner synchronised to nothing.
    private func applyQueue(_ update: SyncPlayGroupUpdate) {
        guard let itemId = update.playingItemId else {
            trace("PlayQueue reçu SANS élément lisible — le joueur ne saura pas quoi ouvrir")
            return
        }
        let ticks = max(0, update.startPositionTicks ?? 0)
        let changed = itemId != currentItemId
        let moved = changed && currentItemId != nil
        if changed {
            // Both are about the title left.
            missedPositionTicks = nil
            scheduledCommandTask?.cancel(); scheduledCommandTask = nil
        }
        currentItemId = itemId
        currentPlaylistItemId = update.playingPlaylistItemId.flatMap { $0.isEmpty ? nil : $0 }
        trace("PlayQueue : item=\(itemId) entrée=\(currentPlaylistItemId ?? "aucune") position=\(ticks) lecture=\(update.isPlaying.map(String.init) ?? "?")")
        if let isPlaying = update.isPlaying {
            groupState = isPlaying ? .playing : .paused
        }
        notifySessionChanged()

        if applyRejoinQueue(changed: changed, ticks: ticks) { return }

        // Never our own echo, which would double-open what the creator is
        // already opening. Forgotten even when it changes nothing: kept, it
        // would swallow someone else's return to that title later.
        let isOurs = selfQueuedItemId == itemId
        if isOurs { selfQueuedItemId = nil }
        // Announce only a genuine change of item: the server re-sends the queue
        // on several unrelated events, and re-opening the media the user is
        // already watching would restart it under them.
        guard changed, !isOurs else { return }
        // This player got there first (next episode, here and in the group).
        if let bridge, bridge.itemId?() == itemId {
            trace("le lecteur est déjà sur ce titre : calage sur \(ticks)")
            lineUp(bridge, onTicks: ticks)
            return
        }
        // The player up, if any, is closed by the opening of the new title
        // (`PlayerPresentation.dismissPresentations`), some moments later. Let
        // go NOW: its `Ready` would name the new queue entry from a position in
        // the old film, and the group's next commands would move that one.
        if bridge != nil { trace("le groupe change de titre : le lecteur lui cède la place") }
        unbindPlayback()
        titleCount += 1
        movedToAnotherTitle = moved
        openingItemId = itemId
        onQueueChanged?(itemId, ticks)
    }

    /// The server removed us (group disbanded, kicked, we left elsewhere, or
    /// the library is out of reach).
    private func handleServerRemoval(message key: String) {
        let wasIn = isInGroup || isJoining
        teardownSession()
        if wasIn, let loc, let toast {
            toast.info(loc.localized(key))
        }
    }
}
