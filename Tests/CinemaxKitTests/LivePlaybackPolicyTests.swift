import Testing
import Foundation
import UIKit
import CinemaxKit
@testable import Cinemax

@Suite("Live playback policy")
struct LivePlaybackPolicyTests {

    @Test("A paused channel resumes in place while its session holds; a long or silent pause re-opens at the live edge")
    func resumeAction() {
        // Timeshift (2026-11-29): the session keeps every segment since the
        // tune-in while the app's paused reports keep its job alive.
        #expect(LivePlaybackPolicy.pauseHoldLimit == 600)
        #expect(LivePlaybackPolicy.serverSilenceLimit == 30)
        for paused in [0, 0.2, 5, 120, 360, 599] as [TimeInterval] {
            #expect(LivePlaybackPolicy.resumeAction(pausedFor: paused, longestSilence: 1) == .resumeInPlace)
        }
        // Past the hold limit: the session may be gone.
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 600, longestSilence: 1) == .reopenAtLiveEdge)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 3600, longestSilence: 1) == .reopenAtLiveEdge)
        // An app suspended during the pause sent no ping: the bench killed the
        // session's job 57 s after its last request.
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 200, longestSilence: 29) == .resumeInPlace)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 200, longestSilence: 30) == .reopenAtLiveEdge)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 400, longestSilence: 390) == .reopenAtLiveEdge)
        // No timed pause (nothing went through `enginePause`): a plain resume.
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: nil, longestSilence: 0) == .resume)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: nil, longestSilence: 500) == .resume)
    }

    @Test("A swap leaving a session whose release is still settling waits for the rest of the settle, and only then")
    func releaseSettleWait() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let settles = now.addingTimeInterval(3.5)
        // Play pressed 1.5 s after a wake release: 3.5 s left before the stop.
        #expect(LivePlaybackPolicy.releaseSettleWait(settlesAt: settles, releasedSession: "a",
                                                     leavingSession: "a", now: now) == 3.5)
        // Settled already, or exactly at the settle: the stop goes out at once.
        #expect(LivePlaybackPolicy.releaseSettleWait(settlesAt: settles, releasedSession: "a",
                                                     leavingSession: "a", now: settles) == 0)
        #expect(LivePlaybackPolicy.releaseSettleWait(settlesAt: settles, releasedSession: "a",
                                                     leavingSession: "a", now: settles.addingTimeInterval(60)) == 0)
        // Another session (a re-open since, a zap): nothing to wait for.
        #expect(LivePlaybackPolicy.releaseSettleWait(settlesAt: settles, releasedSession: "a",
                                                     leavingSession: "b", now: now) == 0)
        // No release yet.
        #expect(LivePlaybackPolicy.releaseSettleWait(settlesAt: nil, releasedSession: nil,
                                                     leavingSession: "a", now: now) == 0)
    }

    @Test("A restart landed where it was asked, within the segment granularity; anywhere else re-opens")
    func restartLanding() {
        // Measured spread on the bench: −4.0 … +0.9 s.
        #expect(LivePlaybackPolicy.restartLanded(targetMs: 60_000, firstTickMs: 60_000))
        #expect(LivePlaybackPolicy.restartLanded(targetMs: 60_000, firstTickMs: 55_990))
        #expect(LivePlaybackPolicy.restartLanded(targetMs: 60_000, firstTickMs: 60_900))
        #expect(LivePlaybackPolicy.restartLanded(targetMs: 60_000, firstTickMs: 52_000))
        #expect(LivePlaybackPolicy.restartLanded(targetMs: 60_000, firstTickMs: 64_000))
        #expect(!LivePlaybackPolicy.restartLanded(targetMs: 60_000, firstTickMs: 51_999))
        #expect(!LivePlaybackPolicy.restartLanded(targetMs: 60_000, firstTickMs: 64_001))
        // The bench's target past the playlist: asked 1 274.6 s, opened at 8.4 s.
        #expect(!LivePlaybackPolicy.restartLanded(targetMs: 1_274_600, firstTickMs: 8_400))
    }

    @Test("The window starts after the tune-in and stops short of the edge")
    func timelineWindow() {
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 300, at: tuneIn)
        let now = tuneIn.addingTimeInterval(120)
        #expect(timeline.edgeMs(at: now) == 120_300)
        #expect(timeline.maxTargetMs(at: now) == 119_300)
        // Never before the tune-in — and never 0, libVLC's « no start time ».
        #expect(timeline.clamp(-50_000, at: now) == LiveTimeline.windowStartMs)
        #expect(timeline.clamp(0, at: now) == 1000)
        #expect(timeline.clamp(60_000, at: now) == 60_000)
        // Never past the edge.
        #expect(timeline.clamp(500_000, at: now) == 119_300)
        // A session a few hundred ms old still has a valid target.
        let fresh = tuneIn.addingTimeInterval(0.2)
        #expect(timeline.maxTargetMs(at: fresh) == LiveTimeline.windowStartMs)
        #expect(timeline.clamp(-10_000, at: fresh) == LiveTimeline.windowStartMs)
        // Offset behind live, never negative.
        #expect(timeline.offsetMs(position: 36_300, at: now) == 84_000)
        #expect(timeline.offsetMs(position: 200_000, at: now) == 0)
        _ = timeline.reposition(to: 10_000, at: now)
        #expect(timeline.progress(position: 60_150, at: now) == 0.5)
        #expect(timeline.progress(position: -5, at: now) == 0)
    }

    @Test("Past 30 min the window slides: the bar and every reposition reach 30 min behind the edge, no further")
    func timelineRewindCap() {
        #expect(LiveTimeline.rewindLimitMs == 1_800_000)
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        // A young session: the tune-in is the start, as before.
        let young = tuneIn.addingTimeInterval(20 * 60)
        #expect(timeline.barStartMs(at: young) == 0)
        #expect(timeline.clamp(0, at: young) == LiveTimeline.windowStartMs)
        #expect(timeline.positionMs(atProgress: 0.5, at: young) == 600_000)
        // 45 min in: the window is [15 min, 45 min].
        let old = tuneIn.addingTimeInterval(45 * 60)
        #expect(timeline.edgeMs(at: old) == 2_700_000)
        #expect(timeline.barStartMs(at: old) == 900_000)
        #expect(timeline.earliestTargetMs(at: old) == 900_000)
        #expect(timeline.clamp(5_000, at: old) == 900_000)
        #expect(timeline.clamp(1_000_000, at: old) == 1_000_000)
        let farBack = timeline.reposition(to: 5_000, at: old)
        #expect(farBack == 900_000)
        #expect(!timeline.followsEdge)
        // The bar maps onto the same window, both ways.
        #expect(timeline.progress(position: 900_000, at: old) == 0)
        #expect(timeline.progress(position: 1_800_000, at: old) == 0.5)
        #expect(timeline.progress(position: 5_000, at: old) == 0)
        #expect(timeline.positionMs(atProgress: 0, at: old) == 900_000)
        #expect(timeline.positionMs(atProgress: 0.5, at: old) == 1_800_000)
        #expect(timeline.positionMs(atProgress: 1, at: old) == 2_700_000)
        // The far left says 30 min behind (the badge and VoiceOver value).
        #expect(timeline.offsetMs(position: timeline.earliestTargetMs(at: old), at: old) == LiveTimeline.rewindLimitMs)
        // The bench's shorter limit (DEBUG launch argument) slides the same way.
        let short = LiveTimeline(anchorPositionMs: 0, at: tuneIn, rewindLimitMs: 120_000)
        #expect(short.earliestTargetMs(at: young) == 1_080_000)
        #expect(short.clamp(0, at: young) == 1_080_000)
    }

    @Test("A pause is not capped: paused near the edge it stays inside the window until the 10-min release; paused far back it resumes exactly")
    func timelineRewindCapAndPause() {
        #expect(LivePlaybackPolicy.pauseHoldLimit < TimeInterval(LiveTimeline.rewindLimitMs) / 1000)
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        // Paused at the edge of a 50-min session, held just short of the release.
        let pausedAt = tuneIn.addingTimeInterval(50 * 60)
        let picture = timeline.maxTargetMs(at: pausedAt)
        timeline.notePause()
        let resumeAt = pausedAt.addingTimeInterval(LivePlaybackPolicy.pauseHoldLimit - 1)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: LivePlaybackPolicy.pauseHoldLimit - 1, longestSilence: 1) == .resumeInPlace)
        #expect(picture >= timeline.earliestTargetMs(at: resumeAt))
        #expect(timeline.resume(at: picture, at: resumeAt) == picture)
        // Paused 25 min behind, held 9 min: 34 min behind, outside the window —
        // the resume still restarts at the paused picture (only the 10-min
        // release bounds a pause).
        var behind = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let backAt = tuneIn.addingTimeInterval(50 * 60)
        let paused = behind.reposition(to: 3_000_000 - 1_500_000, at: backAt)
        behind.notePause()
        let later = backAt.addingTimeInterval(9 * 60)
        #expect(paused < behind.earliestTargetMs(at: later))
        #expect(behind.resume(at: paused, at: later) == paused)
    }

    @Test("« Live » is a state: the session opens there, a pause or a step back leaves it, « Direct » comes back")
    func timelineLiveState() {
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        var now = tuneIn.addingTimeInterval(60)
        // Opened at the edge: live, the bar full — even ~3 s behind its own
        // aim, where a restart at the edge shows its picture.
        #expect(timeline.isAtLiveEdge(position: 57_000, at: now))
        #expect(timeline.progress(position: 57_000, at: now) == 1)
        // A pause leaves it — the badge then says how far behind.
        timeline.notePause()
        #expect(!timeline.isAtLiveEdge(position: 59_000, at: now))
        // « Direct »: back to following the edge, aimed just short of it.
        now = now.addingTimeInterval(30)
        #expect(timeline.returnToLive(at: now) == 89_000)
        #expect(timeline.isAtLiveEdge(position: 87_500, at: now))
        // A step back of 10 s is behind…
        #expect(timeline.reposition(to: 77_000, at: now) == 77_000)
        #expect(!timeline.isAtLiveEdge(position: 77_000, at: now))
        // …and a step forward clamped to the edge is live again.
        #expect(timeline.reposition(to: 97_000, at: now) == 89_000)
        #expect(timeline.isAtLiveEdge(position: 88_000, at: now))
        // A stream that fell far behind (a stall) never claims to be live.
        #expect(!timeline.isAtLiveEdge(position: 79_999, at: now))
        #expect(timeline.progress(position: 45_000, at: now) == 0.5)
    }

    @Test("A +10 clamped at one date and committed 0.3 s later still returns to the edge")
    func edgeSnapAcrossTheCommitDelay() {
        // Review 29/11, I1: `SeekMachine` clamps a ±N when pressed and commits
        // it `commitDelay` later; compared at the second date the clamped
        // target was always short of the moving edge.
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let pressed = tuneIn.addingTimeInterval(120)
        timeline.notePause()
        let clampedAtPress = timeline.clamp(500_000, at: pressed)          // the +10 at the edge
        let committed = pressed.addingTimeInterval(0.3) // SeekMachine.commitDelay
        let target = timeline.reposition(to: clampedAtPress, at: committed)
        #expect(timeline.isAtLiveEdge(position: target, at: committed))
        #expect(target == timeline.maxTargetMs(at: committed))              // snapped to the edge
        // −10 then +10, the −10 landed up to 3 s early: still the edge
        // (`edgeSnapSlackMs`); a −10 from the edge never snaps.
        timeline.notePause()
        #expect(timeline.reposition(to: timeline.maxTargetMs(at: committed) - 3_900, at: committed)
            == timeline.maxTargetMs(at: committed))
        #expect(timeline.followsEdge)
        let back = timeline.maxTargetMs(at: committed) - 10_000
        #expect(timeline.reposition(to: back, at: committed) == back)
        #expect(!timeline.followsEdge)
    }

    @Test("Untouched watching that drifts behind is re-based while it follows the edge; a stall or a viewer behind is not")
    func driftIsRebasedOnlyWhileFollowingSteadily() {
        // Review 29/11, I3 (measured: ~+2 s in 18 min untouched).
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let now = tuneIn.addingTimeInterval(1800)
        // 3.5 s behind after 30 min, the playhead moved 9.9 s in 10 s: re-based.
        let rebased = timeline.followPlayhead(position: 1_796_500, advancedMs: 9_900, over: 10, at: now)
        #expect(rebased)
        #expect(timeline.offsetMs(position: 1_796_500, at: now) == LiveTimeline.rebasedOffsetMs)
        #expect(timeline.isAtLiveEdge(position: 1_796_500, at: now))
        // Small jitter (≤ 3 s) is left alone.
        var jitter = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let jitterRebased = jitter.followPlayhead(position: 1_797_500, advancedMs: 10_000, over: 10, at: now)
        #expect(!jitterRebased)
        // A stalled playhead is never re-based: the drift guard must see it.
        var stalled = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let stalledRebased = stalled.followPlayhead(position: 1_780_000, advancedMs: 2_000, over: 10, at: now)
        #expect(!stalledRebased)
        #expect(!stalled.isAtLiveEdge(position: 1_780_000, at: now.addingTimeInterval(10)))
        // A viewer behind the edge keeps his offset.
        var behind = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        behind.notePause()
        let behindRebased = behind.followPlayhead(position: 1_700_000, advancedMs: 10_000, over: 10, at: now)
        #expect(!behindRebased)
        #expect(behind.offsetMs(position: 1_700_000, at: now) == 100_000)
    }

    @Test("A re-base never resets the session's age: the old-session edge re-open still fires")
    func rebaseKeepsTheSessionAge() {
        // Review 29/11, N3.
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let later = tuneIn.addingTimeInterval(1_790)
        let rebased = timeline.followPlayhead(position: 1_786_000, advancedMs: 10_000, over: 10, at: later)
        #expect(rebased)
        #expect(timeline.sessionStartDate == tuneIn)
        #expect(timeline.edgeReopens(at: tuneIn.addingTimeInterval(1_800)))
    }

    @Test("A stall that recovered far behind is never re-based: the badge shows the lag")
    func recoveredStallIsNotRebased() {
        // Review 29/11, N4: a 20–30 s stall, then steady playback again.
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let now = tuneIn.addingTimeInterval(600)
        let rebased = timeline.followPlayhead(position: 575_000, advancedMs: 10_000, over: 10, at: now)
        #expect(!rebased)
        #expect(!timeline.isAtLiveEdge(position: 575_000, at: now))
        // At the cap it still absorbs; one millisecond past, it does not.
        var atCap = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let capped = atCap.followPlayhead(position: 600_000 - LiveTimeline.rebaseMaxOffsetMs,
                                          advancedMs: 10_000, over: 10, at: now)
        #expect(capped)
        var pastCap = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let past = pastCap.followPlayhead(position: 600_000 - LiveTimeline.rebaseMaxOffsetMs - 1,
                                          advancedMs: 10_000, over: 10, at: now)
        #expect(!past)
    }

    @Test("A resume restarts exactly at the paused picture, never snapped ahead to the edge")
    func resumeIsExact() {
        // Review 29/11, N5: a 2 s pause at the edge resumed up to 4 s ahead,
        // and in a session over 30 min re-opened (the window lost).
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        var timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        let pausedAt = tuneIn.addingTimeInterval(2_400)          // 40 min in
        let paused: Int32 = 2_398_500                             // at the edge
        timeline.notePause()
        let resumedAt = pausedAt.addingTimeInterval(2)
        let target = timeline.resume(at: paused, at: resumedAt)
        #expect(target == paused)                                 // not ahead
        #expect(!timeline.followsEdge)                            // no old-session re-open
        #expect(timeline.edgeReopens(at: resumedAt))              // (old enough, yet no re-open)
        // A move the viewer makes to the same place does snap.
        var moved = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        #expect(moved.reposition(to: paused, at: resumedAt) == moved.maxTargetMs(at: resumedAt))
        // A resume never lands past the window either.
        var late = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        #expect(late.resume(at: 9_999_999, at: resumedAt) == late.maxTargetMs(at: resumedAt))
    }

    @Test("Back to the edge of a session older than half an hour re-opens instead of restarting")
    func edgeOfAnOldSessionReopens() {
        let tuneIn = Date(timeIntervalSince1970: 1_000_000)
        let timeline = LiveTimeline(anchorPositionMs: 0, at: tuneIn)
        #expect(LiveTimeline.edgeRestartAgeLimit == 1800)
        #expect(!timeline.edgeReopens(at: tuneIn.addingTimeInterval(60)))
        #expect(!timeline.edgeReopens(at: tuneIn.addingTimeInterval(1799)))
        #expect(timeline.edgeReopens(at: tuneIn.addingTimeInterval(1800)))
        #expect(timeline.edgeReopens(at: tuneIn.addingTimeInterval(3600)))
    }

    @Test("The badge behind live reads the offset, never a film clock")
    func offsetText() {
        #expect(LivePlaybackPolicy.offsetText(84_000) == "−1:24")
        #expect(LivePlaybackPolicy.offsetText(9_400) == "−0:09")
        #expect(LivePlaybackPolicy.offsetText(-3) == "−0:00")
        #expect(LivePlaybackPolicy.offsetText(3_725_000) == "−1:02:05")
    }

    @Test("A failure renegotiates once, then gives up; in-flight signals are ignored")
    func failureAction() {
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: false, alertShowing: false) == .renegotiate)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: true, reopenInFlight: false, alertShowing: false) == .giveUp)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: true, alertShowing: false) == .ignore)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: true, reopenInFlight: true, alertShowing: false) == .ignore)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: true, reopenInFlight: false, alertShowing: true) == .ignore)
    }

    /// libVLC's live start skips up to two segments from the playlist's
    /// start: only an explicit start time turns the 4-segment wait into lead
    /// (bench 30/11). A restart brings its own start time; a film none.
    @Test("A fresh open of a channel starts at its session's first second; a restart and a film get no such start")
    func freshOpenStart() {
        #expect(LivePlaybackPolicy.freshOpenStartSeconds(isLive: true, isRestart: false) == 1)
        #expect(LivePlaybackPolicy.freshOpenStartSeconds(isLive: true, isRestart: true) == nil)
        #expect(LivePlaybackPolicy.freshOpenStartSeconds(isLive: false, isRestart: false) == nil)
        #expect(LivePlaybackPolicy.freshOpenStartSeconds(isLive: false, isRestart: true) == nil)
        // Never 0: `:start-time=0` is « no start time » to libVLC.
        #expect(LivePlaybackPolicy.freshOpenStartSeconds(isLive: true, isRestart: false) == Double(LiveTimeline.windowStartMs) / 1000)
    }

    /// Four 5 s segments took up to 14.2 s to a first picture on a real
    /// channel (bench 30/11); the regular 15 s leash would fire on a slow one,
    /// and its re-negotiation restarts the whole wait.
    @Test("A channel's first open gets a longer leash than a film's; a film's is unchanged")
    func liveFirstOpenTimeout() {
        #expect(LivePlaybackPolicy.firstOpenTimeout(isLive: true, regular: 15) == 25)
        #expect(LivePlaybackPolicy.firstOpenTimeout(isLive: false, regular: 15) == 15)
        // Never shorter than the regular leash.
        #expect(LivePlaybackPolicy.firstOpenTimeout(isLive: true, regular: 40) == 40)
        // The leash follows the wait: `liveMinSegments` segments of a 5 s
        // GOP must fit, so raising the constant without the leash fails here.
        #expect(LivePlaybackPolicy.liveFirstOpenTimeout >= Double(PlaybackNegotiationPolicy.liveMinSegments) * 5)
    }

    @Test("Programme progress is nil outside its window or without a guide")
    func programProgress() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(95 * 60)
        let mid = start.addingTimeInterval(47.5 * 60)
        let progress = LivePlaybackPolicy.programProgress(start: start, end: end, now: mid)
        #expect(progress != nil)
        #expect(abs((progress ?? -1) - 0.5) < 0.001)
        #expect(LivePlaybackPolicy.programProgress(start: nil, end: end, now: mid) == nil)
        #expect(LivePlaybackPolicy.programProgress(start: start, end: nil, now: mid) == nil)
        #expect(LivePlaybackPolicy.programProgress(start: start, end: end, now: start.addingTimeInterval(-1)) == nil)
        #expect(LivePlaybackPolicy.programProgress(start: start, end: end, now: end.addingTimeInterval(1)) == nil)
        #expect(LivePlaybackPolicy.programProgress(start: end, end: start, now: mid) == nil)
        #expect(LivePlaybackPolicy.programProgress(start: start, end: start, now: start) == nil)
        // Both bounds are inclusive: 0 at the start, 1 at the end.
        #expect(LivePlaybackPolicy.programProgress(start: start, end: end, now: start) == 0)
        #expect(LivePlaybackPolicy.programProgress(start: start, end: end, now: end) == 1)
    }

    @Test("A live stream reports no position")
    func reportedPosition() {
        #expect(LivePlaybackPolicy.reportedPositionTicks(isLive: true, ticks: 5) == nil)
        #expect(LivePlaybackPolicy.reportedPositionTicks(isLive: false, ticks: 5) == 5)
    }

    @Test("A channel keeps the bar and ±N of its window, hides a film's clock, speed, chapters, « Passer », next-up; a film hides nothing")
    func liveHidesTheFilmControls() {
        let live = LivePlaybackPolicy.hiddenControls(isLive: true)
        #expect(live == [.time, .speed, .chapters, .skipSegment, .nextUp])
        #expect(!live.contains(.scrub))
        #expect(!live.contains(.skipBack))
        #expect(!live.contains(.skipForward))
        #expect(LivePlaybackPolicy.hiddenControls(isLive: false).isEmpty)
    }

    @Test("The programme is re-read at its end, shortly while the cache may serve an ended one, every minute without a guide")
    func programmeRefreshDelay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(LivePlaybackPolicy.programmeRefreshDelay(programEnd: nil, now: now) == 60)
        #expect(LivePlaybackPolicy.programmeRefreshDelay(programEnd: now.addingTimeInterval(600), now: now) == 601)
        #expect(LivePlaybackPolicy.programmeRefreshDelay(programEnd: now, now: now) == 15)
        #expect(LivePlaybackPolicy.programmeRefreshDelay(programEnd: now.addingTimeInterval(-30), now: now) == 15)
        #expect(LivePlaybackPolicy.programmeRefreshDelay(programEnd: now.addingTimeInterval(-75), now: now) == 15)
        // Ended longer ago than the cache can explain (an offline read keeps
        // the last list): back to the minute cadence, not a 15 s poll for ever.
        #expect(LivePlaybackPolicy.programmeRefreshDelay(programEnd: now.addingTimeInterval(-76), now: now) == 60)
    }

    @Test("A restart that fails before its first tick is the restart's, never the channel's")
    func restartFailureIsAbandoned() {
        // Review 29/11, I2: an `.error` of a restart spent the re-negotiation
        // or raised « La chaîne ne répond plus ».
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: false,
                                                 alertShowing: false, restartInFlight: true) == .abandonRestart)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: true, reopenInFlight: false,
                                                 alertShowing: false, restartInFlight: true) == .abandonRestart)
        // In-flight signals still win: a swap or the alert owns the screen.
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: true,
                                                 alertShowing: false, restartInFlight: true) == .ignore)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: false,
                                                 alertShowing: true, restartInFlight: true) == .ignore)
        // No restart on its way: unchanged.
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: false,
                                                 alertShowing: false, restartInFlight: false) == .renegotiate)
    }

    @Test("A programme title is never shown past its end")
    func programmeTitleWindow() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(LivePlaybackPolicy.programmeTitle("Sintel", end: now.addingTimeInterval(1), now: now) == "Sintel")
        #expect(LivePlaybackPolicy.programmeTitle("Sintel", end: nil, now: now) == "Sintel")
        #expect(LivePlaybackPolicy.programmeTitle("Sintel", end: now, now: now) == nil)
        #expect(LivePlaybackPolicy.programmeTitle("Sintel", end: now.addingTimeInterval(-1), now: now) == nil)
        #expect(LivePlaybackPolicy.programmeTitle(nil, end: now.addingTimeInterval(60), now: now) == nil)
        #expect(LivePlaybackPolicy.programmeTitle("  ", end: nil, now: now) == nil)
    }

    #if os(tvOS)
    @Test("Hidden HUD on a channel: up / down zap, left / right only reveal, select reveals the info bar")
    func hiddenHUDArrowsZapOnLive() {
        func intent(_ type: UIPress.PressType?, _ key: UIKeyboardHIDUsage? = nil, live: Bool) -> HiddenHUDIntent? {
            VLCStreamPresenter.hiddenHUDIntent(pressType: type, keyCode: key, isLive: live)
        }
        // A channel — the remote…
        #expect(intent(.upArrow, live: true) == .zapPrevious)
        #expect(intent(.downArrow, live: true) == .zapNext)
        #expect(intent(.leftArrow, live: true) == .revealOnly)
        #expect(intent(.rightArrow, live: true) == .revealOnly)
        #expect(intent(.select, live: true) == .revealWithChannels)
        // …and the hardware keyboard (the simulator) say the same.
        #expect(intent(nil, .keyboardUpArrow, live: true) == .zapPrevious)
        #expect(intent(nil, .keyboardDownArrow, live: true) == .zapNext)
        #expect(intent(nil, .keyboardLeftArrow, live: true) == .revealOnly)
        #expect(intent(nil, .keyboardRightArrow, live: true) == .revealOnly)
        #expect(intent(nil, .keyboardReturnOrEnter, live: true) == .revealWithChannels)
        #expect(intent(nil, .keypadEnter, live: true) == .revealWithChannels)
        // « En pause » on screen: select resumes, the arrows are unchanged.
        #expect(VLCStreamPresenter.hiddenHUDIntent(pressType: .select, keyCode: nil, isLive: true, livePause: true) == .playPause)
        #expect(VLCStreamPresenter.hiddenHUDIntent(pressType: .leftArrow, keyCode: nil, isLive: true, livePause: true) == .revealOnly)
        #expect(VLCStreamPresenter.hiddenHUDIntent(pressType: .upArrow, keyCode: nil, isLive: true, livePause: true) == .zapPrevious)
        // The space bar is the keyboard's play/pause key, channel or not.
        #expect(intent(nil, .keyboardSpacebar, live: true) == .playPause)
        // A film: unchanged.
        #expect(intent(.select, live: false) == .playPause)
        #expect(intent(.upArrow, live: false) == .revealOnly)
        #expect(intent(.downArrow, live: false) == .revealOnly)
        #expect(intent(.leftArrow, live: false) == .skipBack)
        #expect(intent(.rightArrow, live: false) == .skipForward)
        #expect(intent(nil, .keyboardReturnOrEnter, live: false) == .playPause)
        #expect(intent(nil, .keyboardSpacebar, live: false) == .playPause)
        #expect(intent(nil, .keyboardDownArrow, live: false) == .revealOnly)
        // Still a whitelist: a press it does not know wakes nothing (Menu,
        // Escape, the simulator's stray 2041), on a channel or not.
        for live in [false, true] {
            #expect(intent(.menu, live: live) == nil)
            #expect(intent(.playPause, live: live) == nil)
            #expect(intent(nil, .keyboardEscape, live: live) == nil)
            #expect(intent(UIPress.PressType(rawValue: 2041), live: live) == nil)
            #expect(intent(nil, nil, live: live) == nil)
        }
    }
    #endif
}

/// R1 (2026-11-27): a new playback REPLACES a presented player instead of
/// stacking on it. The UIKit dismissal / present is wiring (bench); what is
/// pure is where in the presentation chain the replaced player sits.
@Suite("Player replacement")
@MainActor
struct PlayerReplacementTests {

    @Test("No player in the chain: present from the top, as before")
    func noPlayerPresentsFromTheTop() {
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: []) == nil)
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [false]) == nil)
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [false, false, false]) == nil)
    }

    @Test("A presented player is replaced from its presenter; the root never is")
    func presentedPlayerIsReplaced() {
        // root → player (the 0.05 s inbound pair).
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [false, true]) == 1)
        // root → fiche cover → player.
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [false, false, true]) == 2)
        // The root itself is not presented: nothing to dismiss it from.
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [true]) == nil)
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [true, false]) == nil)
    }

    @Test("A player under its own alert is found, and the LOWEST of two stacked players")
    func lowestPlayerUnderItsAlert() {
        // root → player → « La chaîne ne répond plus »: dismissing from the
        // root takes both down, never a new player over the alert.
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [false, true, false]) == 1)
        // Two players already stacked (an older build's leftover): the lower
        // one goes, and the one above it with it.
        #expect(PlayerPresentation.replacedPlayerIndex(chainIsPlayer: [false, true, true]) == 1)
    }

    @Test("A dismissal waits for an overlay player still landing, bounded by the presentation deadline")
    func dismissalWaitsForALandingPlayer() {
        // A player's present is in flight: dismissing the chain under it
        // orphaned its container in the window (the dead screen, 28/11).
        #expect(PlayerPresentation.waitsForLandingPlayer(pendingWaits: 0, overlayPlayerPending: true))
        #expect(PlayerPresentation.waitsForLandingPlayer(
            pendingWaits: PlayerPresentation.pendingWaitLimit - 1, overlayPlayerPending: true))
        // Bounded: past the deadline the present counts as dropped.
        #expect(!PlayerPresentation.waitsForLandingPlayer(
            pendingWaits: PlayerPresentation.pendingWaitLimit, overlayPlayerPending: true))
        // Nothing landing: dismiss at once, as before.
        #expect(!PlayerPresentation.waitsForLandingPlayer(pendingWaits: 0, overlayPlayerPending: false))
        #expect(PlayerPresentation.pendingWaitLimit == Int(PlayerPresentation.presentationDeadline * 10))
    }

    /// The card menu of « Historique de visionnage »: SwiftUI closes that
    /// sheet before raising the player's screen, and the stream can be ready
    /// first. Refused there, the screen came up with nothing behind it.
    @Test("A screen on its way out, or the player's own not up yet, is waited for, never refused at once")
    func presentWaitsForItsScreen() {
        func step(_ waits: Int = 0, ready: Bool = true, busy: Bool = false, host: Bool = true) -> PlayerPresentation.PresentStep {
            PlayerPresentation.presentStep(pendingWaits: waits, presenterReady: ready, presenterBusy: busy, hostReady: host)
        }
        #expect(step() == .present)                       // the everyday case stays synchronous
        #expect(step(ready: false, host: false) == .wait) // the sheet is leaving
        #expect(step(host: false) == .wait)               // it left, the player's screen is not up
        #expect(step(ready: false) == .wait)
        // Bounded: past the deadline the caller is told, it never hangs.
        let last = PlayerPresentation.pendingWaitLimit
        #expect(step(last - 1, ready: false) == .wait)
        #expect(step(last, ready: false) == .refuse)
        #expect(step(last, host: false) == .refuse)
        #expect(step(last) == .present)
        // Something newer took the place: waiting would let the older request win.
        #expect(step(busy: true) == .refuse)
        #expect(step(ready: false, busy: true, host: false) == .refuse)
    }

    @Test("A replaced player owes exactly one close: its stop if reported, a release if it never loaded, nothing twice")
    func replacedPlayerOwesOneClose() {
        // Reported (its view loaded, the reporter started the session): the
        // stop report is the one close, then the teardown.
        #expect(PlayerReplacementTeardown.action(isTearingDown: false, hasReporter: true) == .stopReported)
        // Never loaded (its deferred present was dropped with the cover): no
        // reporter ever saw the info, so it is released — review I-1, where
        // it was closed ZERO times.
        #expect(PlayerReplacementTeardown.action(isTearingDown: false, hasReporter: false) == .releaseUnreported)
        // Already torn down by its own dismissal path: never a second close.
        #expect(PlayerReplacementTeardown.action(isTearingDown: true, hasReporter: true) == .none)
        #expect(PlayerReplacementTeardown.action(isTearingDown: true, hasReporter: false) == .none)
    }

    @Test("The replacement flag is set only inside its scope, and cleared on every exit")
    func replacementFlagIsScoped() {
        #expect(!PlayerPresentation.isReplacingPlayer)
        let inside = PlayerPresentation.replacing { PlayerPresentation.isReplacingPlayer }
        #expect(inside)
        #expect(!PlayerPresentation.isReplacingPlayer)
        // A nested scope (a dismissal whose completion UIKit ran
        // synchronously) leaves it cleared too, never stuck.
        PlayerPresentation.replacing { PlayerPresentation.replacing { () } }
        #expect(!PlayerPresentation.isReplacingPlayer)
    }

    @Test("A channel whose source forgot isInfiniteStream still leaves through the live swap")
    func channelWithoutInfiniteStreamSwapsAsLive() {
        #expect(LivePlaybackPolicy.leavesThroughLiveSwap(isLive: true, isChannel: true))
        #expect(LivePlaybackPolicy.leavesThroughLiveSwap(isLive: false, isChannel: true))
        #expect(LivePlaybackPolicy.leavesThroughLiveSwap(isLive: true, isChannel: false))
        #expect(!LivePlaybackPolicy.leavesThroughLiveSwap(isLive: false, isChannel: false))
    }

    @Test("Only a registered controller counts as a player")
    func registry() {
        let player = UIViewController()
        let other = UIViewController()
        PlayerPresentation.registerPlayer(player) { false }
        #expect(PlayerPresentation.isPlayer(player))
        #expect(!PlayerPresentation.isPlayer(other))
    }
}
