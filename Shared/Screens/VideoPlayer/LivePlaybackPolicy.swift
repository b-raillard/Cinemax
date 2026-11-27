import Foundation

/// The pure decisions of a live TV channel's playback. The presenter keeps the
/// effects (the re-open, the alert); this is what it asks. Locked by
/// `LivePlaybackPolicyTests`.
enum LivePlaybackPolicy {
    /// How long a live stream may stay paused before resuming means « go to
    /// the live edge » rather than « continue ». The server's live buffer is
    /// short: past this, the paused position has aged out of it, and resuming
    /// there would stall or jump unpredictably.
    static let pauseHoldLimit: TimeInterval = 10

    enum ResumeAction: Equatable { case resume, reopenAtLiveEdge }

    /// A pause within the limit (or of unknown length) resumes in place; a
    /// longer one re-opens the channel so the viewer lands on what is on air.
    static func resumeAction(pausedFor seconds: TimeInterval?) -> ResumeAction {
        guard let seconds, seconds > pauseHoldLimit else { return .resume }
        return .reopenAtLiveEdge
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

    /// A live stream never reports a position: there is no resume point to
    /// persist, and a growing clock written back would be meaningless.
    static func reportedPositionTicks(isLive: Bool, ticks: Int?) -> Int? {
        isLive ? nil : ticks
    }
}
