import Foundation

/// The HUD controls a live channel has no use for (`LivePlaybackPolicy.hiddenControls`).
enum PlayerControl: CaseIterable, Sendable {
    case scrub, time, skipBack, skipForward, speed, chapters, skipSegment, nextUp
}

/// The pure decisions of a live TV channel's playback. The presenter keeps the
/// effects (the re-open, the alert); this is what it asks. Locked by
/// `LivePlaybackPolicyTests`.
enum LivePlaybackPolicy {
    /// How long a paused channel keeps its play session for an in-place
    /// resume (timeshift, owner 2026-11-29). The server keeps every segment
    /// since the tune-in for as long as the session lives, and the paused
    /// reports + pings the app already sends keep its job alive: measured
    /// 600 s (curl, Jellyfin 10.11) and, in the app, 2 min ×3 and 6 min ×3 on
    /// the bench (`docs/rules/live-tv.md`). Past it the resume re-opens at the
    /// live edge, as every resume did before timeshift.
    static let pauseHoldLimit: TimeInterval = 600
    /// The longest the app may have been SILENT during the pause (no
    /// heartbeat: an app suspended in the background sends no ping). Measured
    /// in the app (iPad simulator, 10.11, 29/11): suspended 3 s into a pause,
    /// the session's job was killed 57 s after its last request (« Transcoding
    /// kill timer stopped »), and the restart 7 min later landed in a NEW
    /// 6 s playlist, 18 s from its target. Past this the session may be gone,
    /// so the resume re-opens at the live edge.
    static let serverSilenceLimit: TimeInterval = 30

    enum ResumeAction: Equatable {
        /// Plain engine resume: nothing was paused through `enginePause`.
        case resume
        /// Restart the SAME play session's stream at the paused position
        /// (`LiveTimeline`): no server call; picture back in ~0.4–2.6 s in the
        /// first half hour of the session, slower as it ages (3.1–4.7 s at 45 min).
        case resumeInPlace
        /// A fresh negotiation at the live edge — the session may be gone.
        case reopenAtLiveEdge
    }

    /// A timed pause resumes in place while the session can be trusted to
    /// still hold it: shorter than `pauseHoldLimit`, and never silent for
    /// `serverSilenceLimit` or more. `nil` (no timed pause) resumes.
    static func resumeAction(pausedFor seconds: TimeInterval?, longestSilence: TimeInterval) -> ResumeAction {
        guard let seconds else { return .resume }
        if seconds >= pauseHoldLimit || longestSilence >= serverSilenceLimit { return .reopenAtLiveEdge }
        return .resumeInPlace
    }

    /// How long a live swap must still wait before stopping the session it
    /// leaves: a release during the pause (engine stopped, stop and close
    /// delayed until `settlesAt`) of THAT session is still settling. A play
    /// press at a wake re-opens within that window; stopping at once is the
    /// race the delay exists for. 0 once settled, or for another session.
    static func releaseSettleWait(settlesAt: Date?, releasedSession: String?,
                                  leavingSession: String?, now: Date) -> TimeInterval {
        guard let settlesAt, releasedSession == leavingSession else { return 0 }
        return max(0, settlesAt.timeIntervalSince(now))
    }

    /// How far, either way, the first tick of a restart may sit from the
    /// position it was asked for and still be that position (67 restarts on
    /// the bench, 29/11: −4.0 … +0.9 s — the 2 s segment granularity). A
    /// restart the playlist no longer holds lands somewhere else entirely
    /// (a target past its end opened 1 266 s away, playing live with a
    /// negative length): the session is not what the timeline believes, and
    /// the player re-opens at the live edge instead.
    static let restartEarlyToleranceMs: Int32 = 8000
    static let restartLateToleranceMs: Int32 = 4000

    static func restartLanded(targetMs: Int32, firstTickMs: Int32) -> Bool {
        let delta = Int(firstTickMs) - Int(targetMs)
        return delta >= -Int(restartEarlyToleranceMs) && delta <= Int(restartLateToleranceMs)
    }

    enum FailureAction: Equatable { case ignore, renegotiate, giveUp, abandonRestart }

    /// A live failure gets ONE fresh negotiation (a channel's stream URL is
    /// session-bound, retrying the same one is pointless), then gives up.
    /// `.ignore` while a re-open is already in flight or the alert is up:
    /// the abandoned stream's own trailing stop must not count as a second
    /// failure. A failure of a RESTART still on its way (timeshift: an
    /// `.error`, a never-opened stop) is the restart's, not the channel's:
    /// it ends as its timeout and its mis-landing do (`.abandonRestart` — a
    /// re-open at the live edge, or a release when paused), never spending
    /// the re-negotiation nor raising « La chaîne ne répond plus ».
    static func failureAction(didRenegotiate: Bool, reopenInFlight: Bool, alertShowing: Bool,
                              restartInFlight: Bool = false) -> FailureAction {
        if reopenInFlight || alertShowing { return .ignore }
        if restartInFlight { return .abandonRestart }
        return didRenegotiate ? .giveUp : .renegotiate
    }

    /// Where a FRESH open of a channel starts (`:start-time`, seconds): the
    /// first segment of its session — the open, a zap, every re-open. libVLC's
    /// own live start never buffers the last listed segment and skips up to
    /// two from the playlist's start (`BufferingLogic.cpp`,
    /// `getLiveStartSegmentNumber`), so with a 4-segment start it played with
    /// 3 segments of lead, as with 3: the extra segment was pure delay. Asked
    /// to start at the session's first second, it plays with all four
    /// (bench 30/11: lead at the first tick 7.1 s against 5.5 s on 2 s
    /// segments, 19.4–19.9 s against 14.6 s on 5 s). 1 s, not 0: `:start-time=0`
    /// is « no start time » to libVLC (`LiveTimeline.windowStartMs`). `nil`
    /// for anything else — a film, and a timeshift restart, which sets its
    /// own start time (`restartLive`).
    static func freshOpenStartSeconds(isLive: Bool, isRestart: Bool) -> Double? {
        guard isLive, !isRestart else { return nil }
        return Double(LiveTimeline.windowStartMs) / 1000
    }

    /// The open watchdog's first leash for a CHANNEL. A channel's first
    /// picture waits for `PlaybackNegotiationPolicy.liveMinSegments` encoded
    /// segments, each one source GOP long: measured with 4 on the bench
    /// (30/11), 4.3–5.1 s on 2 s segments, 10.3–11.0 s on 5 s ones and
    /// 12.0–14.2 s on « Alerte à Malibu » (5 s, a real upstream) — while the
    /// slowest Malibu open with 3 segments already took 13.8 s, so ≈ 19–20 s
    /// with one more, extrapolated (its slowest clean segment interval was
    /// 6.5 s). The regular 15 s would fire on such an open, and the
    /// re-negotiation it triggers restarts the whole wait (5 / 5 at 5
    /// segments: never opened). 25 s keeps ~5 s above that estimate. Films
    /// keep their 15 s and their retry 30 s; a channel's re-negotiated open
    /// gets 25 s again (`reopenLive` clears `didRetry`), so a channel that
    /// never answers alerts after 2 × 25 s. Ceiling: four segments of one GOP
    /// each must exist within 25 s — 4 × GOP ≤ 25 s, i.e. GOP ≤ 6.25 s, for a
    /// source with no backlog; with an upstream backlog the server reads at
    /// once (the bench: two segments), ≈ 2 × GOP + 0.5 s ≤ 25 s, i.e. GOP up
    /// to ≈ 12 s. A longer GOP never opens.
    static let liveFirstOpenTimeout: TimeInterval = 25

    static func firstOpenTimeout(isLive: Bool, regular: TimeInterval) -> TimeInterval {
        isLive ? max(regular, liveFirstOpenTimeout) : regular
    }

    /// 0…1, or nil without a guide or outside the programme's window (a stale
    /// guide must show no bar rather than a full or negative one).
    static func programProgress(start: Date?, end: Date?, now: Date) -> Double? {
        guard let start, let end, end > start, now >= start, now <= end else { return nil }
        return now.timeIntervalSince(start) / end.timeIntervalSince(start)
    }

    /// A channel keeps its scrub bar and ±N (the timeshift window, tune-in →
    /// live edge); it has no film clock (the badge says « EN DIRECT » or how
    /// far behind), no speed, no chapters, no « Passer », no next-up card.
    /// ONE set, read by the HUD in both of its layouts, so neither can show
    /// what the other hides.
    static func hiddenControls(isLive: Bool) -> Set<PlayerControl> {
        isLive ? [.time, .speed, .chapters, .skipSegment, .nextUp] : []
    }

    /// Re-read delay without a guide.
    static let noGuideRefreshDelay: TimeInterval = 60
    /// Re-read delay while the channel list (cached 60 s by the client, which
    /// the provider cannot bypass) still serves a programme that has ended.
    static let endedProgrammeRetryDelay: TimeInterval = 15

    /// How long after a programme's end the client cache can still serve it
    /// (its 60 s TTL, plus a margin). Past that, an ended programme is not the
    /// cache's: the server or the read is failing (an offline read keeps the
    /// last list), and the short retry would poll for nothing.
    static let staleCacheWindow: TimeInterval = 75

    /// When to re-read the channel list for the programme on screen: once,
    /// just after its end; shortly again while the list may still answer from
    /// its cache with the ended programme; every minute when the channel has
    /// no guide, or when the ended programme outlived the cache.
    static func programmeRefreshDelay(programEnd: Date?, now: Date) -> TimeInterval {
        guard let programEnd else { return noGuideRefreshDelay }
        let remaining = programEnd.timeIntervalSince(now)
        if remaining > 0 { return remaining.rounded(.up) + 1 }
        return -remaining <= staleCacheWindow ? endedProgrammeRetryDelay : noGuideRefreshDelay
    }

    /// The programme title to show, or nil: none without a guide, and never
    /// once the programme's end has passed (a stale list must not keep it up).
    static func programmeTitle(_ title: String?, end: Date?, now: Date) -> String? {
        guard let title, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if let end, end <= now { return nil }
        return title
    }

    /// A live stream never reports a position: there is no resume point to
    /// persist, and a growing clock written back would be meaningless.
    static func reportedPositionTicks(isLive: Bool, ticks: Int?) -> Int? {
        isLive ? nil : ticks
    }

    /// The badge's text behind the live edge — « −1:24 », the offset behind
    /// live, never a film clock.
    static func offsetText(_ offsetMs: Int32) -> String {
        "−" + PlayerTimeFormat.ms(max(0, offsetMs))
    }

    /// Whether leaving the current media takes the LIVE swap mechanics
    /// (engine stopped, open loading armed, the release awaited before the
    /// next negotiation, swaps chained): a channel whose source forgot
    /// `isInfiniteStream` too — its stop closes its stream all the same (the
    /// reporter's release keys on `isLive || isChannel`). The HUD's mode
    /// stays `isLive`'s.
    static func leavesThroughLiveSwap(isLive: Bool, isChannel: Bool) -> Bool {
        isLive || isChannel
    }
}

/// The app's own timeline of a channel's play session — the timeshift window
/// (owner, 2026-11-29: go back in what was received since tuning in, never
/// before, and a clear way back to the live edge).
///
/// Its clock is libVLC's: a channel's HLS session starts at segment 0 at the
/// tune-in, and libVLC's time is that session's position — also after a
/// restart of the same stream at `:start-time` (on-screen test-pattern clock
/// minus libVLC's time constant to ±0.05 s over 67 restarts on the bench).
/// libVLC's LENGTH is not used: it freezes while the playhead is behind and
/// breaks after a restart. The EDGE is the wall clock since the session's
/// first tick (`anchor`): a restart aimed there landed at the fresh-open lag
/// (bench 29/11), one aimed 3 s past it opened in 3.2–3.8 s, a shifted clock.
///
/// « At the live edge » is a STATE, not a distance: the session opens there,
/// a pause or a reposition short of the edge leaves it, « Direct » (or a
/// reposition clamped to the edge) comes back. A distance alone cannot tell:
/// a restart aimed at the edge sits 1–4 s behind its own aim once it shows a
/// picture, and untouched playback slips ~2 s in 10 min — a threshold either
/// flickers « EN DIRECT » away by itself or never lets « Direct » go. The
/// state still gives way to the clock past `driftToleranceMs`, so a stream
/// that stalled far behind never claims to be live.
struct LiveTimeline: Equatable, Sendable {
    /// `:start-time=0` is « no start time » to libVLC: it opened 3 times in
    /// 3 at its live default (132–146 s into the session). 1 ms … 2 s all
    /// landed at the session's start: the window begins 1 s in.
    static let windowStartMs: Int32 = 1000
    /// How far back the window reaches: 30 min behind the live edge, a
    /// sliding window (owner, 2026-11-29: « 30 min max »). The bar spans
    /// [edge − this, edge] once the session is older; every reposition is
    /// clamped to it. A RESUME is not (`resume`): a pause keeps its picture,
    /// bounded by the 10-min release only.
    static let rewindLimitMs: Int32 = 1_800_000
    /// How far before the computed edge a reposition aims at most.
    static let edgeMarginMs: Int32 = 1000
    /// A reposition this close to the furthest target IS a return to the
    /// edge: a ±N is clamped when pressed and committed `SeekMachine.commitDelay`
    /// (0.3 s) later, when the edge has moved on — compared at the second
    /// date, a +10 at the edge never came back to « EN DIRECT » (review
    /// 29/11). 4 s covers that delay AND a restart's early landing (down to
    /// −3 s on the bench), so −10 then +10 comes back too (seen on the
    /// iPhone: a −10 landed 0.9 s early, the +10 snapped); a −10 never falls
    /// in it.
    static let edgeSnapSlackMs: Int32 = 4000
    /// Past this behind the edge, the timeline no longer says « live ».
    static let driftToleranceMs: Int32 = 10_000
    /// Past this session age, a reposition TO THE EDGE (« Direct », a scrub
    /// to the far right, a +10 there) re-opens the channel instead of
    /// restarting the session: a restart's picture time grows with the
    /// session's age (bench soak 29/11, a restart at the edge: 2.0 s at
    /// 30 min, 4.7 s at 45 min) and it lands further behind the true edge
    /// (lag 13.4 s at 30 min, 15.6 s at 45 min, against 10.1–10.3 s for a
    /// re-open), while a re-open takes 2.2–2.3 s at any age. The window
    /// restarts with it — which also makes the next pauses fast again.
    static let edgeRestartAgeLimit: TimeInterval = 1800

    /// libVLC's time at the session's first tick, and when that tick came —
    /// re-based while the viewer follows the edge (`followPlayhead`).
    private(set) var anchorPositionMs: Int32
    private(set) var anchorDate: Date
    /// The session's first tick, never re-based: its AGE (`edgeReopens`).
    let sessionStartDate: Date
    /// The viewer follows the live edge (see the type's note).
    private(set) var followsEdge = true

    /// `rewindLimitMs`, or a shorter one a DEBUG build reads for the bench.
    let rewindLimit: Int32

    init(anchorPositionMs: Int32, at anchorDate: Date, rewindLimitMs: Int32 = Self.rewindLimitMs) {
        self.anchorPositionMs = anchorPositionMs
        self.anchorDate = anchorDate
        self.sessionStartDate = anchorDate
        self.rewindLimit = rewindLimitMs
    }

    /// The live edge in session time.
    func edgeMs(at now: Date) -> Int32 {
        Int32(clamping: Int(anchorPositionMs) + Int((now.timeIntervalSince(anchorDate) * 1000).rounded()))
    }

    /// The furthest a reposition may aim.
    func maxTargetMs(at now: Date) -> Int32 {
        max(Self.windowStartMs, edgeMs(at: now) - Self.edgeMarginMs)
    }

    /// Where the bar starts: the tune-in, or `rewindLimitMs` behind the edge.
    func barStartMs(at now: Date) -> Int32 {
        max(0, edgeMs(at: now) - rewindLimit)
    }

    /// The furthest back a reposition may aim.
    func earliestTargetMs(at now: Date) -> Int32 {
        min(max(Self.windowStartMs, barStartMs(at: now)), maxTargetMs(at: now))
    }

    /// `target` inside the window: never before its start (the tune-in, or
    /// 30 min behind the edge), never past the edge.
    func clamp(_ target: Int32, at now: Date) -> Int32 {
        min(max(target, earliestTargetMs(at: now)), maxTargetMs(at: now))
    }

    /// How far behind the edge `position` is (≥ 0).
    func offsetMs(position: Int32, at now: Date) -> Int32 {
        max(0, edgeMs(at: now) - position)
    }

    func isAtLiveEdge(position: Int32, at now: Date) -> Bool {
        followsEdge && offsetMs(position: position, at: now) <= Self.driftToleranceMs
    }

    /// The bar's fill, 0…1 over [`barStartMs`, edge]: full at the live edge.
    func progress(position: Int32, at now: Date) -> Float {
        if isAtLiveEdge(position: position, at: now) { return 1 }
        let start = barStartMs(at: now)
        let span = edgeMs(at: now) - start
        guard span > 0 else { return 1 }
        return min(1, max(0, Float(position - start) / Float(span)))
    }

    /// The session time a bar fill names (a drag, a scrub release) — the
    /// inverse of `progress`.
    func positionMs(atProgress progress: Float, at now: Date) -> Int32 {
        let start = barStartMs(at: now)
        let span = edgeMs(at: now) - start
        return start + Int32(Float(max(0, span)) * min(1, max(0, progress)))
    }

    /// A reposition to `target`: the clamped position to restart at. Aimed
    /// at (or clamped to) the edge, the viewer follows it again; anywhere
    /// short of it, he is behind.
    mutating func reposition(to target: Int32, at now: Date) -> Int32 {
        let clamped = clamp(target, at: now)
        let maxTarget = maxTargetMs(at: now)
        followsEdge = clamped >= maxTarget - Self.edgeSnapSlackMs
        return followsEdge ? maxTarget : clamped
    }

    /// The session is old enough that going back to the edge re-opens it
    /// (`edgeRestartAgeLimit`).
    func edgeReopens(at now: Date) -> Bool {
        now.timeIntervalSince(sessionStartDate) >= Self.edgeRestartAgeLimit
    }

    /// A resume in place: exactly `target` (clamped to the window, never
    /// snapped to the edge), and the viewer stays behind it.
    mutating func resume(at target: Int32, at now: Date) -> Int32 {
        followsEdge = false
        // Not the window's start: a picture paused behind may have slid out of
        // the last 30 min during the pause (paused at −25 min, held 9 min).
        return min(max(target, Self.windowStartMs), maxTargetMs(at: now))
    }

    /// The live edge's restart target (« Direct »).
    mutating func returnToLive(at now: Date) -> Int32 {
        reposition(to: maxTargetMs(at: now), at: now)
    }

    /// Untouched watching falls behind the wall clock: on the bench (Apple
    /// TV, 29/11, one untouched hour) the offset grew from ~1 s to ~3 s in
    /// 18 min — on track to cross `driftToleranceMs` after ~80 min and flip
    /// « EN DIRECT » to « −0:10 » with nobody touching anything (review I3).
    /// So while the viewer follows the edge and the playhead advanced
    /// STEADILY over the sample (`steadyAdvanceRatio` of the wall time), an
    /// offset past `rebaseThresholdMs` re-bases the edge on the playhead
    /// (`rebasedOffsetMs` ahead of it, the fresh-open offset). A stalled
    /// playhead is never re-based: the drift guard still sees it.
    static let rebaseThresholdMs: Int32 = 3000
    /// The re-base absorbs slow drift only. Untouched, the offset grew ~5 s
    /// in an hour with peaks ~2.4 s above its trend (bench); re-based at 3 s
    /// it never legitimately passes ~5.5 s. Past this it is a real lag (a
    /// stall that recovered late) and the badge must show it.
    static let rebaseMaxOffsetMs: Int32 = 6000
    static let rebasedOffsetMs: Int32 = 1000
    static let steadyAdvanceRatio = 0.8

    /// Returns whether the edge was re-based.
    @discardableResult
    mutating func followPlayhead(position: Int32, advancedMs: Int32, over elapsed: TimeInterval, at now: Date) -> Bool {
        guard followsEdge, elapsed > 0,
              Double(advancedMs) >= Self.steadyAdvanceRatio * elapsed * 1000,
              offsetMs(position: position, at: now) > Self.rebaseThresholdMs,
              offsetMs(position: position, at: now) <= Self.rebaseMaxOffsetMs else { return false }
        anchorPositionMs = position + Self.rebasedOffsetMs
        anchorDate = now
        return true
    }

    /// A pause leaves the edge: the session goes on without the viewer.
    mutating func notePause() {
        followsEdge = false
    }
}
