import Testing
import Foundation
@testable import Cinemax

@Suite("Live playback policy")
struct LivePlaybackPolicyTests {

    @Test("Resume in place within the pause limit, re-open at the live edge past it")
    func resumeAction() {
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 10) == .resume)
        #expect(LivePlaybackPolicy.resumeAction(pausedFor: 10.1) == .reopenAtLiveEdge)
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
    }

    @Test("A live stream reports no position")
    func reportedPosition() {
        #expect(LivePlaybackPolicy.reportedPositionTicks(isLive: true, ticks: 5) == nil)
        #expect(LivePlaybackPolicy.reportedPositionTicks(isLive: false, ticks: 5) == 5)
    }
}
