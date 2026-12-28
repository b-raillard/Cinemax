import Testing
@testable import Cinemax

/// The sleep timer across an episode change: 30 min set over 22 min episodes
/// never fired while every change re-armed it.
@Suite("Sleep timer — episode change and firing")
struct SleepTimerPolicyTests {
    private func rearms(automatic: Bool, leavingLive: Bool = false, running: Bool = true) -> Bool {
        SleepTimerPolicy.rearmsOnItemChange(isAutomatic: automatic, leavingLive: leavingLive, isRunning: running)
    }

    @Test("the next episode starts by itself: the timer keeps counting")
    func automaticKeeps() {
        #expect(!rearms(automatic: true))
    }

    @Test("the viewer chose the episode: a new count")
    func chosenRearms() {
        #expect(rearms(automatic: false))
        #expect(rearms(automatic: false, running: false))
    }

    @Test("a channel zap never re-arms it")
    func zapKeeps() {
        for running in [true, false] {
            #expect(!rearms(automatic: false, leavingLive: true, running: running))
        }
    }

    @Test("already fired, and playback went on: the next automatic change arms a new one")
    func spentTimerIsArmedAgain() {
        // Fired in the background (no prompt), then resumed from the lock
        // screen: without this the timer stayed off for the rest of the session.
        #expect(rearms(automatic: true, running: false))
    }

    @Test("it fires at zero, not before")
    func firesAtZero() {
        #expect(!SleepTimerPolicy.fires(remaining: 1, isOpening: false))
        #expect(SleepTimerPolicy.fires(remaining: 0, isOpening: false))
    }

    @Test("out of time while a media opens: it waits for it, then fires")
    func waitsForTheOpening() {
        #expect(!SleepTimerPolicy.fires(remaining: 0, isOpening: true))
        #expect(!SleepTimerPolicy.fires(remaining: -4, isOpening: true))
        #expect(SleepTimerPolicy.fires(remaining: -5, isOpening: false))
    }

    @Test("back in the app: a dead or long-asleep engine is rebuilt, never an end the timer holds")
    func returnKeepsAHeldEnd() {
        #expect(SleepTimerPolicy.rebuildsOnReturn(engineStopped: true, sleptLong: false, endHeld: false))
        #expect(SleepTimerPolicy.rebuildsOnReturn(engineStopped: false, sleptLong: true, endHeld: false))
        #expect(!SleepTimerPolicy.rebuildsOnReturn(engineStopped: false, sleptLong: false, endHeld: false))
        #expect(!SleepTimerPolicy.rebuildsOnReturn(engineStopped: true, sleptLong: false, endHeld: true))
        #expect(!SleepTimerPolicy.rebuildsOnReturn(engineStopped: true, sleptLong: true, endHeld: true))
    }
}
