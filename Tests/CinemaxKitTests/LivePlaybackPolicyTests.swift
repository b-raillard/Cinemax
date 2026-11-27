import Testing
import Foundation
#if os(tvOS)
import UIKit
#endif
@testable import Cinemax

@Suite("Live playback policy")
struct LivePlaybackPolicyTests {

    @Test("Every resume of a paused channel re-opens at the live edge; no timed pause resumes")
    func resumeAction() {
        // libVLC's in-place resume of a live HLS stream replays seconds
        // already seen (bench 2026-11-27): no pause is short enough to keep.
        #expect(LivePlaybackPolicy.pauseHoldLimit == 0)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 0) == .reopenAtLiveEdge)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 0.2) == .reopenAtLiveEdge)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 5) == .reopenAtLiveEdge)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 10) == .reopenAtLiveEdge)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 600) == .reopenAtLiveEdge)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: nil) == .resume)
    }

    @Test("A failure renegotiates once, then gives up; in-flight signals are ignored")
    func failureAction() {
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: false, alertShowing: false) == .renegotiate)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: true, reopenInFlight: false, alertShowing: false) == .giveUp)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: false, reopenInFlight: true, alertShowing: false) == .ignore)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: true, reopenInFlight: true, alertShowing: false) == .ignore)
        #expect(LivePlaybackPolicy.failureAction(didRenegotiate: true, reopenInFlight: false, alertShowing: true) == .ignore)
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

    @Test("A channel hides every seek control, a film none")
    func liveHidesTheSeekControls() {
        let live = LivePlaybackPolicy.hiddenControls(isLive: true)
        #expect(live == [.scrub, .time, .skipBack, .skipForward, .speed, .chapters, .skipSegment, .nextUp])
        #expect(live.count == 8)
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

    @Test("A channel always opens in VLC, whatever the engine setting")
    func aChannelOpensInVLC() {
        #expect(PlayerEngineChoice.presenterEngine(forceNative: true, isLive: true, openedAsChannel: false) == .vlc)
        #expect(PlayerEngineChoice.presenterEngine(forceNative: true, isLive: false, openedAsChannel: true) == .vlc)
        #expect(PlayerEngineChoice.presenterEngine(forceNative: true, isLive: false, openedAsChannel: false) == .native)
        #expect(PlayerEngineChoice.presenterEngine(forceNative: false, isLive: false, openedAsChannel: false) == .vlc)
        #expect(PlayerEngineChoice.negotiationEngine(forceNative: true) == .native)
        // Not a channel: the presenter is the engine the setting negotiated with.
        for forceNative in [false, true] {
            #expect(PlayerEngineChoice.presenterEngine(forceNative: forceNative, isLive: false, openedAsChannel: false)
                == PlayerEngineChoice.negotiationEngine(forceNative: forceNative))
        }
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
