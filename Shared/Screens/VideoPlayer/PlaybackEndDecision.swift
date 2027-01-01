import Foundation
import CinemaxKit

/// What a `.stopped` engine event means.
///
/// libVLC 4.0 has no distinct `.ended`, so teardown, media swaps, a real
/// end-of-media and an upstream death all arrive as `.stopped`. The presenter
/// used to answer that with a single `guard … else { return }`, which lumped
/// four very different situations into one silent no-op — and one of them is a
/// defect: a stream that dies mid-film produces a clean EOF from libVLC, the
/// near-end test fails, and **nothing** runs. No retry, no stop report, no
/// alert, not even the loading spinner. Measured 95 s of a fully black player
/// that only ended when connectivity was restored by hand.
///
/// Pure and separate from the presenter for the same reason as `SeekCoalescer`:
/// `VLCStreamViewController` is a private class in a 3000-line file and cannot
/// be unit-tested, but this decision can. Locked by `PlaybackEndDecisionTests`.
enum PlaybackEndDecision: Equatable {
    /// Not a real end: teardown, a media swap, or a non-HLS stream that never
    /// opened. The presenter has other machinery that owns those.
    case ignore
    /// The media genuinely reached its end — run the end-of-playback branch.
    case ended
    /// The media stopped well short of its runtime after having really opened:
    /// the upstream died. Route to the recovery the `.error` path already has.
    case unexpectedStop
    /// An HLS stream stopped before it ever produced a demuxer: its manifest
    /// never arrived. An origin HTTP/2 RST on the playlist fetch is the
    /// measured cause, and libVLC has no playlist-level retry, so this stop
    /// is final. It is a clean `.stopped` with no `.encounteredError`, so the
    /// retry used to wait out the whole open watchdog on a frozen 0:00. Route
    /// to the retry now.
    case failedOpen
    /// The same never-opened HLS stop, but inside the media-swap window, where
    /// it could still be the OUTGOING media winding down. Ask again after this
    /// delay, with the engine's state at that moment: a swap has the new media
    /// opening by then, a failed open is still stopped.
    case recheck(after: TimeInterval)
}

/// What the VLC player does once an episode has genuinely ended.
enum EpisodeEndAction: Equatable {
    /// Hand off to the next episode (autoplay).
    case playNext
    /// « Vous avez terminé {série} » — nothing is left to play.
    case endOfSeries
    /// Close the player, no card.
    case close
    /// Nothing yet: the sleep timer has just asked for a pause and the media
    /// ran out before it landed. The end is acted on at the next play press.
    case hold
}

enum EpisodeEndPolicy {
    /// The end-of-series card means "there is no next episode", and nothing
    /// else. It used to be shown whenever a navigator existed and autoplay did
    /// not fire — so with autoplay off, or the countdown cancelled, every
    /// episode of a series ended on « Vous avez terminé {série} ».
    ///
    /// - Parameter sleepPausePending: the sleep timer paused the player and the
    ///   engine has not confirmed it. Chaining there would play the next
    ///   episode behind « Toujours là ? ».
    static func action(
        autoPlayNext: Bool, nextUpCancelled: Bool, hasNext: Bool, hasNavigator: Bool,
        sleepPausePending: Bool = false
    ) -> EpisodeEndAction {
        guard !sleepPausePending else { return .hold }
        guard hasNavigator else { return .close }
        guard hasNext else { return .endOfSeries }
        return autoPlayNext && !nextUpCancelled ? .playNext : .close
    }
}

enum PlaybackEndPolicy {
    /// How close to the runtime counts as "the end". libVLC's last position
    /// sample is not exact, so this cannot be zero.
    static let endToleranceMs: Int64 = 2000

    /// A `.stopped` this soon after play started is a media swap, not an end.
    static let minPlayDuration: TimeInterval = 1.0

    /// How far past the swap window a `.recheck` lands, so the second reading
    /// is unambiguously outside it and can never schedule a third.
    static let recheckMargin: TimeInterval = 0.25

    /// Where playback WAS when libVLC reported `.stopped` — the position
    /// `decide` must judge, which is not what the engine's clock says by then.
    ///
    /// libVLC may zero its clock on stop, and a seek that runs straight into
    /// EOF stops before its first time tick at the new position. Measured
    /// 2026-09-27 (« Le Rouge et le Noir » ép. 2, a seek to the end, clamped to
    /// `lengthMs − 250`): EOF 0.3 s after the seek, then `.stopped` with
    /// `currentMs=0` — read as "stopped 41 min short", i.e. a stream failure.
    /// The retry reopened 5 s before the end; on the simulator those 5 s ran
    /// out into a normal end, but on the Apple TV the episode replayed its last
    /// seconds in a loop, never ending, each reopen renewing the retry.
    ///
    /// So: a seek still settling says where the engine was going — its target
    /// is the position, whatever the clock or the pre-seek playhead say (a seek
    /// BACK from the end must not read as an end). Otherwise the last real
    /// playhead the ticks saw, unless the clock still holds a later one.
    static func stopPositionMs(
        engineMs: Int32,
        lastKnownMs: Int32,
        settlingSeekTargetMs: Int32?
    ) -> Int64 {
        if let target = settlingSeekTargetMs { return Int64(target) }
        return Int64(max(engineMs, lastKnownMs))
    }

    /// - Parameters:
    ///   - secondsSincePlayStart: time since the CURRENT media's `play()`, or
    ///     nil while a fresh open is still on its way to `play()`: every stop
    ///     in that gap belongs to the media being replaced.
    ///   - isAdaptiveStream: the media is an HLS playlist (forced transcode).
    ///   - engineStopped: the engine is in a terminal state. Always true for a
    ///     `.stopped` event; a `.recheck` passes the engine's state at that time.
    ///   - isLive: a live TV channel. It has no end, so a stop is never `.ended`:
    ///     libVLC reports a length that GROWS with the live HLS playlist, which
    ///     makes "near the end" true at every instant (and a length of 0 says
    ///     nothing either way). An opened live stream that stops is an upstream
    ///     death — `.unexpectedStop`; the teardown, swap and never-opened
    ///     guards above still apply unchanged.
    static func decide(
        isTearingDown: Bool,
        secondsSincePlayStart: TimeInterval?,
        currentMs: Int64,
        lengthMs: Int64,
        mediaConfirmedOpen: Bool,
        isAdaptiveStream: Bool = false,
        engineStopped: Bool = true,
        isLive: Bool = false
    ) -> PlaybackEndDecision {
        // Teardown is owned elsewhere, and an engine that is opening or playing
        // again has not stopped, whatever the event that got us here said.
        guard !isTearingDown, engineStopped else { return .ignore }
        // The new media's play() has not been issued yet: this stop is the
        // outgoing media's. The failed attempt's own trailing `.stopped`, which
        // follows its `.encounteredError` once the retry has begun, lands here
        // and is not handled a second time.
        guard let secondsSincePlayStart else { return .ignore }
        // An HLS stream that never opened has failed for good: libVLC does not
        // retry a manifest. Only the swap window keeps it ambiguous.
        if !mediaConfirmedOpen, isAdaptiveStream {
            if secondsSincePlayStart > minPlayDuration { return .failedOpen }
            return .recheck(after: minPlayDuration - secondsSincePlayStart + recheckMargin)
        }
        // Media swaps must stay silent.
        guard secondsSincePlayStart > minPlayDuration else { return .ignore }
        // A live stream never ends (see `isLive`): no length test, whatever
        // length libVLC reports.
        if isLive { return mediaConfirmedOpen ? .unexpectedStop : .ignore }
        // Without a runtime we cannot call an arrest premature — say nothing
        // rather than guess. This also covers a non-HLS stream that never
        // opened, whose recovery belongs to the open watchdog.
        guard lengthMs > 0 else { return .ignore }
        if currentMs >= lengthMs - endToleranceMs { return .ended }
        // Short of the end on a stream that really opened: the upstream died.
        // `mediaConfirmedOpen` is the same gate the loading spinner uses, and
        // it is what keeps this from double-handling a stream that never
        // produced a demuxer.
        return mediaConfirmedOpen ? .unexpectedStop : .ignore
    }
}

// MARK: - Retry after a playback failure

/// What a playback failure (`.encounteredError`, an unexpected stop, a failed
/// HLS open, the open watchdog) must do — the decision half of
/// `VLCStreamPresenter.handlePlaybackError`, extracted in the #193 line after
/// `SeekMachine` so the zone every recent playback regression came from (B2,
/// B5, B9) is finally under test. The presenter keeps the effects: the proxy
/// wait, the reopen, the alert.
enum PlaybackRetryDecision: Equatable {
    /// First failure of this open: retry once. `noteDirectFailure` is true
    /// when the failed attempt went DIRECT — the presenter then pins the rest
    /// of the session to the loopback proxy (`noteDirectPlaybackFailed`).
    case retry(noteDirectFailure: Bool)
    /// A late signal of a failure already being handled: the error alert is
    /// up, or a retry is still readying the proxy. Acting on it would stack a
    /// second alert or release the server session the retry is using.
    case ignore
    /// The single retry failed too: show « Lecture impossible ».
    /// `releaseStickyProxy` is true when that last attempt went THROUGH the
    /// proxy — the next playback must try direct again rather than stay
    /// pinned to a path that just failed (`noteProxiedPlaybackFailed`).
    case giveUp(releaseStickyProxy: Bool)
    /// First failure of an open negotiated on a route that is no longer the
    /// one dialled (LAN ⇄ public): retrying would reopen the dead host, so the
    /// presenter re-negotiates on the current route — through the shared
    /// rebuild budget (`rebuildSpendingRecovery`), never `reResolveAndResume`
    /// directly, and with `didRetry` spent first.
    case rebuildOnCurrentRoute
}

enum PlaybackRetryPolicy {
    /// - Parameters:
    ///   - didRetry: this open has already spent its one retry. Renewed only by
    ///     `noteMediaOpened()` — never by `.playing` (see the RULE).
    ///   - errorAlertShowing: « Lecture impossible » is already on screen.
    ///   - retryPending: a retry token is outstanding (the retry is awaiting the
    ///     proxy and has not reached its own `play()` yet).
    ///   - usingProxy: the attempt that just failed went through the proxy.
    ///   - routeChanged: the stream was negotiated on another route than the
    ///     one dialled now (`routeChanged(negotiated:currentDial:)`).
    ///   - recoveryExhausted: a rebuild net (frozen picture, cut feed, stranded
    ///     seek) wanted to rebuild and the shared budget is spent
    ///     (`PictureStallPolicy.recoveriesLeft == 0`). That IS the bound: a
    ///     retry here would be one more re-negotiation outside it, and the
    ///     next successful open would re-arm it — so it gives up whatever
    ///     `didRetry` says, once (a second signal is `.ignore`).
    static func decide(
        didRetry: Bool,
        errorAlertShowing: Bool,
        retryPending: Bool,
        usingProxy: Bool,
        routeChanged: Bool = false,
        recoveryExhausted: Bool = false
    ) -> PlaybackRetryDecision {
        if !didRetry, !recoveryExhausted {
            if routeChanged { return .rebuildOnCurrentRoute }
            return .retry(noteDirectFailure: !usingProxy)
        }
        if errorAlertShowing || retryPending {
            return .ignore
        }
        return .giveUp(releaseStickyProxy: usingProxy)
    }

    /// Where a failure happened, for the loop guard AND the retry's resume: the
    /// position the stop was judged at (`PlaybackEndPolicy.stopPositionMs`),
    /// else the target of a seek still settling, else the last known playhead.
    /// Never the raw playhead during a settle: reopening a cue-less truncated
    /// MKV at its cut, libVLC reports the file's FIRST position (5 174 ms)
    /// while the resume seek (59 812 ms) is on its way; a stop then saved
    /// 5 174 as « where it failed » — the guard counted a new place and the
    /// next retry resumed at 5 s, replaying 55 s to the cut, for ever
    /// (measured on the bench 2026-11-24, ≈ 1 run in 3, on main too).
    static func failurePositionMs(stopPositionMs: Int64?, settlingTargetMs: Int32?, lastKnownMs: Int32) -> Int32 {
        if let stopPositionMs { return Int32(clamping: stopPositionMs) }
        if let settlingTargetMs { return settlingTargetMs }
        return lastKnownMs
    }

    /// Where the retry reopens, in seconds, or `nil` to keep the open's own
    /// resume point. A drop AFTER playback had begun (an HTTP/2 RST, a
    /// transient blip) resumes where it dropped; a failure before the first
    /// second (a fresh open that never played) keeps the original `startTime`
    /// — the playhead then reads the pre-seek 0, not a position worth keeping.
    static func resumeSeconds(lastKnownPositionMs: Int32) -> Double? {
        guard lastKnownPositionMs > 1000 else { return nil }
        return Double(lastKnownPositionMs) / 1000
    }

    /// Whether `negotiated` (the stream URL the failed open used) is on another
    /// origin than the base the client dials now. `false` when no dial is known
    /// (`currentDial == nil` — a mock, or no connection): that is never read as
    /// « the public route ».
    static func routeChanged(negotiated: URL, currentDial: URL?) -> Bool {
        guard let currentDial else { return false }
        return !ServerRoutePolicy.isSameOrigin(negotiated, currentDial)
    }

    /// Where a route rebuild reopens, in ms: where playback dropped, else the
    /// open's own resume point (`startTime`, seconds) — a fresh open that
    /// failed before its first second must not lose a resume for a 0.
    static func rebuildFromMs(lastKnownPositionMs: Int32, startTime: Double?) -> Int32 {
        if let resume = resumeSeconds(lastKnownPositionMs: lastKnownPositionMs) {
            return Int32((resume * 1000).rounded())
        }
        guard let startTime, startTime.isFinite, startTime > 0 else { return 0 }
        return Int32(min((startTime * 1000).rounded(), Double(Int32.max)))
    }

    /// Where a rebuild NET (frozen picture, relay failover, feed escalation)
    /// and the wake re-resolve reopen, in ms: the position the viewer is held
    /// at (`PlaybackReporter.heldPositionSeconds` — a resume seek not sent yet,
    /// a seek still settling, the last position while the clock is not to be
    /// trusted), else the clock. Never the clock FIRST: a rebuilt media that
    /// stalls again before its first time tick reads 0 with its resume seek
    /// still pending, and a second rebuild from that 0 restarted the film from
    /// the beginning (owner's iPad, 2026-11-21, DirectStream through a
    /// Cloudflare tunnel). Not `lastKnownPositionMs` as a fallback: a user
    /// seek back to the start that never landed leaves it at the old position.
    static func netRebuildFromMs(heldSeconds: Double?, clockMs: Int32) -> Int32 {
        if let heldSeconds, heldSeconds.isFinite, heldSeconds > 0 {
            return Int32(min((heldSeconds * 1000).rounded(), Double(Int32.max)))
        }
        return max(clockMs, 0)
    }

    /// What to do with a media that opens AFTER playback gave up, behind
    /// « Lecture impossible » (A46, 2026-12-31).
    enum LateOpen: Equatable { case keep, rebuild, stayGivenUp }

    /// The last attempt's request timed out as the watchdog gave up; libVLC
    /// then asks again by itself, through an access that cannot seek, and reads
    /// the file from byte 0. A server back 1 to 30 s later answered THAT: the
    /// alert left, the film restarted from the beginning, the resume seek did
    /// nothing, and the reports wrote 0 over the resume point. So a late open
    /// plays on only when it is where the viewer was: nothing held (`heldMs`,
    /// a first open from the start) — on a stream that cannot seek, a rebuild
    /// is still better while one is left. `canRebuild`: the budget of every
    /// net that rebuilds, so a server that always answers late cannot loop.
    static func lateOpen(heldMs: Int32, isSeekable: Bool, canRebuild: Bool) -> LateOpen {
        if heldMs <= 1000, isSeekable || !canRebuild { return .keep }
        return canRebuild ? .rebuild : .stayGivenUp
    }
}

// MARK: - Retries at the same place

/// Bounds the retries a failure gets AT ONE PLACE in the film. `didRetry` is
/// renewed by every confirmed open (`noteMediaOpened()`), which is right for a
/// drop that comes back later in the film — and unbounded for one that comes
/// back where it was: a truncated file whose container still announces the
/// full length reopens fine, stops again at the same second, and retried for
/// ever with no alert (audit PL-04, measured 2026-11-20 on a 10-minute film
/// cut at 59 s: 6 retries in 150 s, the last minute replayed in a loop).
/// Pure; the presenter asks it only when the decision is a retry. Locked by
/// `RetryLoopGuardTests`.
struct RetryLoopGuard: Equatable {
    /// Two failures closer than this are the same place.
    static let samePlaceMs: Int64 = 5_000
    /// Retries allowed at one place before giving up — two, so a network that
    /// drops twice in a row still recovers on its own.
    static let retriesPerPlace = 2

    private(set) var placeMs: Int64?
    private(set) var retries = 0

    /// Notes a failure about to be retried at `positionMs`; true when this
    /// place has spent its retries and the presenter must give up instead.
    /// A PAUSED player is never counted: its position cannot move, so two
    /// cuts during one long pause are not a loop.
    mutating func isSpent(at positionMs: Int64, paused: Bool) -> Bool {
        guard !paused else { return false }
        if let placeMs, abs(positionMs - placeMs) <= Self.samePlaceMs {
            retries += 1
        } else {
            placeMs = positionMs
            retries = 1
        }
        return retries > Self.retriesPerPlace
    }
}

// MARK: - A damaged file

/// Why `handlePlaybackError` gave up — the input `DamagedFilePolicy` needs.
enum PlaybackGiveUpReason: Equatable {
    /// The one retry of an open failed too (or a retry was impossible).
    case retryFailed
    /// `RetryLoopGuard` spent: the third failure within 5 s of the same place,
    /// counted on `.retry` decisions — so each reopen between them had
    /// renewed `didRetry`, i.e. was confirmed open (`noteMediaOpened`).
    case samePlace
    /// A rebuild net (frozen picture, cut feed, stranded seek) found the
    /// shared budget spent.
    case recoveryExhausted
}

/// Which alert a give-up shows.
enum PlaybackFailureVerdict: Equatable {
    /// « Lecture impossible », unchanged.
    case generic
    /// « Fichier endommagé » at `positionMs`, with « Reprendre plus loin »
    /// reopening at `resumeFromMs` — nil when that would be past the end, the
    /// length is unknown or the player is in a Watch Together group, and then
    /// the button is not offered.
    case damagedFile(positionMs: Int64, resumeFromMs: Int64?)
}

/// Whether a give-up is a DAMAGED FILE rather than a generic failure (owner's
/// Apple TV 2026-11-30, Wakfu S1E5: a direct-stream MKV damaged near 4 min 50,
/// libVLC's Matroska demuxer lost its way there, read on to the end of the
/// file, and every reopen stopped at the same second — « Lecture impossible »
/// on a healthy network). The verdict needs BOTH:
/// - the same-place give-up: three failures in a row at one place, the reopens
///   between them confirmed open — tied to a place, the transport answering
///   (and the failed attempt's own `mediaConfirmedOpen` is checked again);
/// - a container-damage marker (`VLCEngineLog.containerDamageMarker`) in the
///   failed attempt, within `markerWindow` of the failure.
/// Either alone is something else: a truncated file stops at the same place
/// with no marker; a damaged cluster libVLC resyncs past logs markers and plays
/// on. Pure; locked by `DamagedFilePolicyTests`.
enum DamagedFilePolicy {
    /// How long before the failure a marker still explains it. Measured on the
    /// bench (« Abime »): 8.5 s between the marker and the stop on a first pass
    /// — the 8 s `:network-caching` buffer playing out — and 1.0–1.1 s on each
    /// reopen. 30 s covers the buffer with room, and the presenter also only
    /// counts markers seen since the failed attempt's own `play()`.
    static let markerWindow: TimeInterval = 30
    /// « Reprendre plus loin » reopens this far past the failure.
    static let resumeSkipMs: Int64 = 30_000
    /// The resume seek is clamped to `length − 5 s` (`onEngineTimeChanged`): a
    /// target past that would not land further on.
    static let endMarginMs: Int64 = 5_000

    /// - Parameters:
    ///   - transportAnswered: the failed attempt was confirmed open
    ///     (`mediaConfirmedOpen`) — a stream that never opened is a transport
    ///     failure whatever libVLC logged.
    ///   - secondsSinceDamageMarker: age of the latest marker seen during the
    ///     failed attempt, or nil when there was none.
    ///   - positionMs: where it failed (`failurePositionMs`).
    ///   - lengthMs: the media's length, 0 when unknown.
    ///   - inGroup: the player is in a Watch Together group. The message
    ///     stands, « Reprendre plus loin » does not: a solo jump desynchronises
    ///     the group — the invariant of `userEngineSeek` (a seek in a group is
    ///     a request to the server) and `handleStrandedSeek` (no solo rebuild).
    static func verdict(
        reason: PlaybackGiveUpReason,
        transportAnswered: Bool,
        secondsSinceDamageMarker: TimeInterval?,
        positionMs: Int64,
        lengthMs: Int64,
        inGroup: Bool = false
    ) -> PlaybackFailureVerdict {
        guard reason == .samePlace, transportAnswered,
              let age = secondsSinceDamageMarker, age >= 0, age <= markerWindow
        else { return .generic }
        return .damagedFile(
            positionMs: max(0, positionMs),
            resumeFromMs: inGroup ? nil : resumeFurtherMs(failureMs: positionMs, lengthMs: lengthMs)
        )
    }

    /// Where « Reprendre plus loin » reopens, in ms, or nil when that is past
    /// the end (or the length is unknown): the button is then not offered.
    static func resumeFurtherMs(failureMs: Int64, lengthMs: Int64) -> Int64? {
        guard lengthMs > 0 else { return nil }
        let target = max(0, failureMs) + resumeSkipMs
        return target < lengthMs - endMarginMs ? target : nil
    }
}

// MARK: - Rebuild in progress

/// The one rebuild that re-negotiates a fresh PlaybackInfo for the current
/// item (`VLCStreamPresenter.reResolveAndResume` — wake, picture / feed stall
/// net, stranded user seek): one at a time, and while it negotiates it OWNS
/// the recovery. Pure for the same reason as `PlaybackRetryPolicy`; the
/// presenter keeps the negotiation and its effects. Locked by
/// `ReResolveGateTests`.
struct ReResolveGate {
    /// What a FAILED negotiation does next.
    enum NegotiationFailure: Equatable {
        /// To the error path (retry, then « Lecture impossible »): the
        /// rebuild superseded a retry — that was the one allowed attempt — or
        /// it is a stranded seek's, whose media is neither stopped nor
        /// reopening, so the open watchdog (which reads the OLD media's time
        /// and length) would do nothing and leave the spinner turning for ever.
        case surfaceError
        /// Leave it to the open watchdog. `markStopped`: nothing plays, so the
        /// presenter blanks the old media's time and length for the watchdog
        /// to see it, and puts the spinner up rather than a still frame.
        case armWatchdog(markStopped: Bool)
    }

    private(set) var isNegotiating = false

    /// Starts a negotiation; false if one is already running (one-shot).
    mutating func begin() -> Bool {
        guard !isNegotiating else { return false }
        isNegotiating = true
        return true
    }

    /// The negotiation is over — succeeded (the new media is handed to the
    /// engine in the same main-actor turn, so its own first engine event,
    /// delivered on a later one, is judged normally), failed, or superseded.
    mutating func end() {
        isNegotiating = false
    }

    /// Whether an engine failure (`.error`, `.encounteredError`, a stop short
    /// of the end) may reach `handlePlaybackError`. Not while a rebuild
    /// negotiates: the old engine winding down is not a second failure, and a
    /// retry would race the rebuild — two `play(media)` against one player.
    var admitsEngineFailure: Bool { !isNegotiating }

    /// - Parameters:
    ///   - supersededRetry: the rebuild cleared a pending error retry.
    ///   - surfacingFailure: a stranded seek's rebuild.
    ///   - engineStopped: the old engine is stopped, stopping, idle or in
    ///     error — including an error this gate kept from the error path.
    /// A negotiation that FAILED is asked once more when the base the client
    /// dials is no longer the one it started on: the request went to a route
    /// that was being abandoned. Same route ⇒ the failure is the answer.
    static func renegotiatesAfterFailure(dialAtStart: URL?, dialNow: URL?) -> Bool {
        dialAtStart != dialNow
    }

    /// The old engine's clock over a negotiation, judged by `carriedOnMs`.
    struct OldClock {
        var atStartMs: Int32
        var lastTickMs: Int32
        var picturesShown: UInt64
        var elapsed: TimeInterval
        var rate: Float
    }

    /// Where the new media opens when the old one went on playing its buffer
    /// while the server answered: the last position SEEN, not the one the
    /// rebuild started from — the film jumped back 6 to 15 s (2027-01-01).
    ///
    /// Only a clock that proves itself: it stood where the rebuild started
    /// (a resume not landed, a wake, a seek in flight do not), it moved no
    /// faster than the time elapsed, pictures were really shown for it (a
    /// wedged decoder's clock climbs over a still one), and it is short of the
    /// end. Anything else opens at `resumeMs`, as before.
    static func carriedOnMs(from resumeMs: Int32, clock: OldClock, lengthMs: Int32) -> Int32 {
        let advance = Double(clock.lastTickMs) - Double(resumeMs)
        guard advance > 0,
              abs(Double(clock.atStartMs) - Double(resumeMs)) <= 1_000,
              advance <= clock.elapsed * 1000 * Double(clock.rate) + 1_000,
              Double(clock.picturesShown) >= advance / 1000 * 10,
              lengthMs <= 0 || clock.lastTickMs < lengthMs - 10_000
        else { return resumeMs }
        return clock.lastTickMs
    }

    static func onNegotiationFailed(
        supersededRetry: Bool,
        surfacingFailure: Bool,
        engineStopped: Bool
    ) -> NegotiationFailure {
        if supersededRetry || surfacingFailure { return .surfaceError }
        return .armWatchdog(markStopped: engineStopped)
    }
}
