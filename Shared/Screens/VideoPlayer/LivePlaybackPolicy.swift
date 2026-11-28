import Foundation

/// The HUD controls a live channel has no use for (`LivePlaybackPolicy.hiddenControls`).
enum PlayerControl: CaseIterable, Sendable {
    case scrub, time, skipBack, skipForward, speed, chapters, skipSegment, nextUp
}

/// The pure decisions of a live TV channel's playback. The presenter keeps the
/// effects (the re-open, the alert); this is what it asks. Locked by
/// `LivePlaybackPolicyTests`.
enum LivePlaybackPolicy {
    /// How long a live stream may stay paused and still resume IN PLACE.
    /// **0: every resume of a channel re-opens at the live edge** (bench
    /// 2026-11-27, 2 runs of 2): libVLC does not resume a live HLS stream in
    /// place — at the unpause it rebuilds its demux and decoders and restarts
    /// earlier in the playlist, so a 5 s pause brought back a picture ~4–8.5 s
    /// OLDER than the paused frame (the viewer re-watched what he had seen,
    /// and ended further behind live than the pause itself). A ~2.3 s re-open
    /// at the live edge is better than replaying 8 s. Raise it here, and only
    /// here, once an in-place resume is measured to hold its position.
    static let pauseHoldLimit: TimeInterval = 0

    enum ResumeAction: Equatable { case resume, reopenAtLiveEdge }

    /// A pause shorter than `pauseHoldLimit` resumes in place; any other —
    /// with the limit at 0, every pause — re-opens the channel so the viewer
    /// lands on what is on air. `nil` (no timed pause: nothing was paused
    /// through `enginePause`) resumes, which is what the engine would do.
    static func resumeAction(pausedFor seconds: TimeInterval?) -> ResumeAction {
        guard let seconds else { return .resume }
        return seconds < pauseHoldLimit ? .resume : .reopenAtLiveEdge
    }

    enum FailureAction: Equatable { case ignore, renegotiate, giveUp }

    /// A live failure gets ONE fresh negotiation (a channel's stream URL is
    /// session-bound, retrying the same one is pointless), then gives up.
    /// `.ignore` while a re-open is already in flight or the alert is up:
    /// the abandoned stream's own trailing stop must not count as a second failure.
    static func failureAction(didRenegotiate: Bool, reopenInFlight: Bool, alertShowing: Bool) -> FailureAction {
        if reopenInFlight || alertShowing { return .ignore }
        return didRenegotiate ? .giveUp : .renegotiate
    }

    /// 0…1, or nil without a guide or outside the programme's window (a stale
    /// guide must show no bar rather than a full or negative one).
    static func programProgress(start: Date?, end: Date?, now: Date) -> Double? {
        guard let start, let end, end > start, now >= start, now <= end else { return nil }
        return now.timeIntervalSince(start) / end.timeIntervalSince(start)
    }

    /// A channel has no timeline: no scrub bar, no clock, no ±N, no speed, no
    /// chapters, no « Passer », no next-up card. ONE set, read by the HUD in
    /// both of its layouts, so neither can show what the other hides.
    static func hiddenControls(isLive: Bool) -> Set<PlayerControl> {
        isLive ? Set(PlayerControl.allCases) : []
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
