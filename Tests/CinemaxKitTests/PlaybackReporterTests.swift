import Testing
import Foundation
import os
import MediaPlayer
@testable import Cinemax
@testable import CinemaxKit
import JellyfinAPI

/// Tests for `PlaybackReporter` — the @MainActor sub-controller that throttles
/// per-tick progress reports to the server (one report per ten `onTick()` calls
/// from the presenter's shared 1 Hz time observer).
///
/// The reporter queues the actual API calls on its own serial chain, which
/// `drain()` awaits along with the latest keep-alive ping — no test sleeps to
/// let a report land. These tests cover
/// the pure throttle logic — network success/failure is server-side and not
/// reachable from a unit test anyway (MockAPIClient stubs return void).
@MainActor
@Suite("PlaybackReporter throttle")
struct PlaybackReporterTests {

    // NB: the `timeSource` closure — which the VLC player injects in
    // production — is the reporter's only position source. The cadence tests
    // drive position and paused state from the test through it, no AVFoundation
    // involved. The 10-tick progress throttle itself still leans on
    // integration/QA for its counter increment.

    @Test("resetTicking clears counter (nil-player path only triggers guard)")
    func resetClearsCounter() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) }
        )
        // Without a player, reportPeriodicProgress guards out — progressCount
        // always 0. This test verifies resetTicking is callable and no fire
        // happens across the reset boundary.
        for _ in 0..<9 { reporter.onTick() }
        reporter.resetTicking()
        for _ in 0..<9 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 0)
    }

    @Test("onTick no-ops when context provider returns nil")
    func noContextNoReport() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { nil }
        )

        for _ in 0..<20 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 0)
    }

    @Test("reportStart fires one reportPlaybackStart")
    func startFires() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) }
        )

        reporter.reportStart(startTime: nil)
        // `drain()` resolves once every queued report has been sent — no
        // sleep racing the scheduler on a loaded CI host.
        await reporter.drain()
        #expect(mock.startCount == 1)
    }

    @Test("reportStart no-ops when context is nil")
    func startWithoutContext() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { nil }
        )
        reporter.reportStart(startTime: nil)
        await reporter.drain()
        #expect(mock.startCount == 0)
    }

    // MARK: - Non-finite position guards
    //
    // A non-finite position (the removed AVPlayer engine read NaN before its
    // item was attached) used to trap in `Int(seconds * 10_000_000)`.

    @Test("ticks conversion is NaN/infinity-safe and clamps out-of-range values")
    func ticksConversionIsSafe() {
        #expect(PlaybackReporter.positionTicks(fromSeconds: .nan) == 0)
        #expect(PlaybackReporter.positionTicks(fromSeconds: .infinity) == 0)
        #expect(PlaybackReporter.positionTicks(fromSeconds: -.infinity) == 0)
        #expect(PlaybackReporter.positionTicks(fromSeconds: .signalingNaN) == 0)
        #expect(PlaybackReporter.positionTicks(fromSeconds: 0) == 0)
        #expect(PlaybackReporter.positionTicks(fromSeconds: 12.5) == 125_000_000)
        // Negative positions are meaningless to the server — floor at 0.
        #expect(PlaybackReporter.positionTicks(fromSeconds: -3) == 0)
        // Finite but astronomically large: the multiply itself overflows to
        // +infinity, which must clamp rather than trap.
        #expect(PlaybackReporter.positionTicks(fromSeconds: .greatestFiniteMagnitude) == Int.max)
    }

    @Test("reportStop with a NaN time source reports 0 ticks instead of trapping")
    func stopWithNaNTimeSource() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: .nan, isPaused: false) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 1)
        #expect(mock.lastStopTicks == 0)
    }

    @Test("reportBackgroundProgress with an infinite time source reports 0 ticks")
    func backgroundProgressWithInfiniteTimeSource() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: .infinity, isPaused: false) }
        )

        reporter.reportBackgroundProgress()
        await reporter.drain()
        #expect(mock.progressCount == 1)
        #expect(mock.lastProgressTicks == 0)
    }

    @Test("periodic progress with a NaN time source reports 0 ticks")
    func periodicProgressWithNaNTimeSource() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: .nan, isPaused: true) }
        )

        for _ in 0..<10 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 1)
        #expect(mock.lastProgressTicks == 0)
    }

    @Test("reportStart with a NaN startTime reports 0 ticks")
    func startWithNaNStartTime() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) }
        )

        reporter.reportStart(startTime: .nan)
        await reporter.drain()
        #expect(mock.startCount == 1)
        #expect(mock.lastStartTicks == 0)
    }

    // MARK: - Live stream lifecycle
    //
    // The server opens a live stream for every PlaybackInfo negotiation
    // (`isAutoOpenLiveStream=true`). Handing its id back on the stop report is
    // what lets the server release it — without it the resource lingers.

    @Test("reportStop carries the PlaybackInfo live stream id")
    func stopCarriesLiveStreamId() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed(liveStreamId: "ls-42")) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 1)
        #expect(mock.lastStopLiveStreamId == "ls-42")
    }

    @Test("reportStop tolerates a missing live stream id")
    func stopWithoutLiveStreamId() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 1)
        #expect(mock.lastStopLiveStreamId == nil)
    }

    @Test("reportStop reports the stop, then kills the encoding job")
    func stopThenStopEncoding() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed(liveStreamId: "ls-1")) }
        )

        reporter.reportStop()
        await reporter.drain()
        // Order matters: the server must record the resume position before we
        // tear the job down.
        #expect(mock.callOrder == ["stopped", "stopEncoding"])
    }

    @Test("stopEncoding fires even on a DirectPlay session")
    func stopEncodingIsUnconditional() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed(playMethod: .directPlay)) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopEncodingCount == 1)
    }

    // MARK: - Live TV: reports and the release of the server's live stream
    //
    // Measured on the bench (10.11): a stop carrying the `LiveStreamId` does
    // NOT release a live stream, each `POST /LiveStreams/Close` takes ONE
    // consumer away with no guard (a close too many takes someone else's), and
    // the server hands the SAME id back to every play session of a channel. So
    // a live stop goes out without the id, and exactly one close per session.
    //
    // The close goes out AT ONCE, beside the stop report, and a zap waits for
    // the close only: the server answers a live stop only once it has killed
    // the session's ffmpeg (~2 s on the bench), which a zap waiting on it paid
    // every time — and past the 3 s bound the next channel was negotiated
    // before the close had landed.

    @Test("Live: the close is sent at once, the zap waits for it only; the stop carries no position nor id, then stopEncoding")
    func liveStopClosesTheStream() async {
        let stopGate = TestLatch()
        let mock = CountingPlaybackAPI(stopGate: stopGate)
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStart(startTime: nil)
        let release = reporter.reportStop(reason: .episodeSwap)
        #expect(release != nil)
        // The stop report is held by the server (the gate): the release must
        // not wait on it.
        let clock = ContinuousClock()
        let start = clock.now
        await reporter.awaitLiveRelease(release)
        #expect(clock.now - start < .seconds(PlaybackReporter.liveReleaseTimeout - 1), "the zap waited on the stop report")
        #expect(mock.closeCount == 1, "the close went out without waiting for the stop report")
        #expect(mock.stopCount == 0, "the stop report is still held")
        #expect(mock.stopEncodingCount == 0, "stopEncoding follows the stop report")

        stopGate.open()
        await reporter.drain()
        let order = mock.callOrder
        #expect(order.filter { $0 == "stopped" }.count == 1)
        #expect(order.filter { $0 == "closeLiveStream:ls1" }.count == 1)
        #expect(order.filter { $0 == "stopEncoding" }.count == 1)
        #expect((order.firstIndex(of: "stopped") ?? .max) < (order.firstIndex(of: "stopEncoding") ?? .min),
                "stopEncoding after the stop report")
        #expect((order.firstIndex(of: "start") ?? .max) < (order.firstIndex(of: "stopped") ?? .min))
        #expect(mock.lastStopTicks == nil)
        #expect(mock.lastStopLiveStreamId == nil, "the close alone carries the id")
    }

    @Test("Live: the next session's start is not sent before the previous stop report has landed")
    func nextStartWaitsForThePreviousStop() async {
        let stopGate = TestLatch()
        let mock = CountingPlaybackAPI(stopGate: stopGate)
        nonisolated(unsafe) var current = PlaybackInfo.stubbed(playSessionId: "p1", liveStreamId: "ls1", isLive: true)
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: current) }
        )

        let release = reporter.reportStop(reason: .episodeSwap)
        await reporter.awaitLiveRelease(release)
        #expect(mock.closeCount == 1)
        // The zap has negotiated the next channel and starts it.
        current = .stubbed(playSessionId: "p2", liveStreamId: "ls2", isLive: true)
        reporter.reportStart(startTime: nil)
        stopGate.open()
        await reporter.drain()
        let order = mock.callOrder
        let stopped = order.firstIndex(of: "stopped") ?? .max
        let started = order.firstIndex(of: "start") ?? .min
        #expect(stopped < started)
    }

    @Test("Live: a stop while its own start is still in flight: one close, the start still before the stop")
    func stopDuringItsStart() async {
        let mock = CountingPlaybackAPI(startDelay: .milliseconds(150))
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) }
        )

        reporter.reportStart(startTime: nil)
        let first = reporter.reportStop(reason: .episodeSwap)
        let second = reporter.reportStop(reason: .sessionEnded)
        #expect(first == second)
        await reporter.awaitLiveRelease(first)
        #expect(mock.closeCount == 1)
        await reporter.drain()
        let order = mock.callOrder
        #expect(order.filter { $0 == "closeLiveStream:ls1" }.count == 1)
        #expect((order.firstIndex(of: "start") ?? .max) < (order.firstIndex(of: "stopped") ?? .min))
        #expect((order.firstIndex(of: "stopped") ?? .max) < (order.firstIndex(of: "stopEncoding") ?? .min))
    }

    @Test("Live without a stream id: nothing to close, the release is the stop report")
    func liveWithoutStreamIdWaitsForTheStop() async {
        let stopGate = TestLatch()
        let mock = CountingPlaybackAPI(stopGate: stopGate)
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: nil, isLive: true)) }
        )

        let release = reporter.reportStop(reason: .episodeSwap)
        #expect(release != nil)
        // While the stop report is held, the release has not finished.
        await reporter.awaitLiveRelease(release, timeout: 0)
        #expect(mock.stopCount == 0)
        let waiter = Task { @MainActor in
            await reporter.awaitLiveRelease(release, timeout: 30)
            return mock.stopCount
        }
        stopGate.open()
        #expect(await waiter.value == 1, "the release returned before the stop report landed")
        await reporter.drain()
        #expect(mock.closeCount == 0)
        #expect(mock.stopEncodingCount == 1)
    }

    @Test("Live: the start and the periodic progress carry no position")
    func liveReportsNoPosition() async {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStart(startTime: 30)
        for _ in 0..<10 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.startCount == 1)
        #expect(mock.lastStartTicks == nil)
        #expect(mock.progressCount == 1)
        #expect(mock.lastProgressTicks == nil)
    }

    @Test("Live: the background progress carries no position")
    func backgroundProgressCarriesNoPositionWhenLive() async {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportBackgroundProgress()
        await reporter.drain()
        #expect(mock.progressCount == 1)
        #expect(mock.lastProgressTicks == nil)
        #expect(mock.lastProgressPaused == true)
    }

    @Test("Not live: a live stream id on the info changes nothing — the stop carries it, no close")
    func regularStopDoesNotClose() async {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "item1", info: .stubbed(liveStreamId: "ls1")) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.callOrder == ["stopped", "stopEncoding"])
        #expect(mock.lastStopLiveStreamId == "ls1")
        #expect(mock.lastStopTicks == 420_000_000)
    }

    @Test("A channel whose source forgot isInfiniteStream is closed exactly once — the stop carries no id, keeps its position")
    func channelNotFlaggedLiveIsClosedOnce() async {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: false, isChannel: true)) },
            timeSource: { (seconds: 42, isPaused: false) }
        )
        // A swap's stop, then the teardown's: one close between them.
        reporter.reportStop(reason: .episodeSwap)
        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 1)
        #expect(mock.closeCount == 1)
        #expect(mock.lastStopLiveStreamId == nil, "the close carries the id, the stop must not")
        // The mode is `isLive`: not live, so the position is still reported.
        #expect(mock.lastStopTicks == 420_000_000)
    }

    @Test("Live: a second stop of the same session sends nothing, and hands back the release in flight")
    func aSecondStopForTheSameSessionIsSilent() async {
        // Counts.
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) }
        )
        reporter.reportStop(reason: .episodeSwap)
        reporter.reportStop(reason: .episodeSwap)
        await reporter.drain()
        #expect(mock.stopCount == 1)
        #expect(mock.closeCount == 1)

        // The second caller waits for the FIRST close.
        let gate = TestLatch()
        let held = CountingPlaybackAPI(closeGate: gate)
        let heldReporter = PlaybackReporter(
            apiClient: held,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) }
        )
        let first = heldReporter.reportStop(reason: .episodeSwap)
        let second = heldReporter.reportStop(reason: .episodeSwap)
        #expect(second != nil)
        #expect(first == second)
        let waiter = Task { @MainActor in
            await heldReporter.awaitLiveRelease(second, timeout: 30)
            return held.closeCount
        }
        #expect(await eventually { held.stopCount == 1 })
        #expect(held.closeCount == 0, "the close is held by the latch")
        gate.open()
        #expect(await waiter.value == 1, "awaitLiveRelease returned before the close landed")
        await heldReporter.drain()
        #expect(held.stopCount == 1)
        #expect(held.closeCount == 1)
    }

    @Test("Live: the closing stop after a zap's stop of the same session is silent too")
    func sessionEndAfterLatchedSwapIsSilent() async {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) }
        )
        let swap = reporter.reportStop(reason: .episodeSwap)
        let end = reporter.reportStop(reason: .sessionEnded)
        let again = reporter.reportStop(reason: .sessionEnded)
        #expect(swap == end)
        #expect(end == again)
        await reporter.drain()
        let order = mock.callOrder
        #expect(order.filter { $0 == "stopped" }.count == 1)
        #expect(order.filter { $0 == "closeLiveStream:ls1" }.count == 1)
        #expect(order.filter { $0 == "stopEncoding" }.count == 1)
        #expect((order.firstIndex(of: "stopped") ?? .max) < (order.firstIndex(of: "stopEncoding") ?? .min))
    }

    @Test("Live: a new session on the SAME stream id is released again")
    func aNewSessionOnTheSameStreamIdIsReleasedAgain() async {
        let mock = CountingPlaybackAPI()
        nonisolated(unsafe) var current = PlaybackInfo.stubbed(playSessionId: "p1", liveStreamId: "ls1", isLive: true)
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: current) }
        )

        reporter.reportStart(startTime: nil)
        reporter.reportStop(reason: .episodeSwap)
        current = .stubbed(playSessionId: "p2", liveStreamId: "ls1", isLive: true)
        reporter.reportStart(startTime: nil)
        reporter.reportStop()
        await reporter.drain()
        #expect(mock.callOrder.filter { $0 == "stopped" }.count == 2)
        #expect(mock.callOrder.filter { $0 == "closeLiveStream:ls1" }.count == 2)
    }

    @Test("Live: reportStart re-arms the release of the same session")
    func startReArmsTheLiveRelease() async {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) }
        )

        reporter.reportStop(reason: .episodeSwap)
        reporter.reportStart(startTime: nil)
        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 2)
        #expect(mock.closeCount == 2)
    }

    @Test("Live without a play session: the stream is still closed once, a new stream again")
    func liveWithoutPlaySessionStillCloses() async {
        let mock = CountingPlaybackAPI()
        nonisolated(unsafe) var current = PlaybackInfo.stubbed(playSessionId: nil, liveStreamId: "ls1", isLive: true)
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: current) }
        )

        reporter.reportStop(reason: .episodeSwap)
        reporter.reportStop()
        current = .stubbed(playSessionId: nil, liveStreamId: "ls2", isLive: true)
        reporter.reportStop()
        await reporter.drain()
        // The close runs beside its stop, so only the counts are fixed.
        let order = mock.callOrder
        #expect(order.filter { $0 == "stopped" }.count == 2)
        #expect(order.filter { $0 == "closeLiveStream:ls1" }.count == 1)
        #expect(order.filter { $0 == "closeLiveStream:ls2" }.count == 1)
        #expect(order.count == 4)
    }

    @Test("awaitLiveRelease returns once the stream is closed, and gives up at its deadline")
    func awaitLiveReleaseReturnsOnceClosed() async {
        #expect(PlaybackReporter.liveReleaseTimeout == 3)

        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) }
        )
        reporter.reportStart(startTime: nil)
        await reporter.awaitLiveRelease(reporter.reportStop(reason: .episodeSwap))
        #expect(mock.callOrder.contains("closeLiveStream:ls1"))

        // A close that never returns: back at the deadline, the close still pending.
        let gate = TestLatch()
        let hung = CountingPlaybackAPI(closeGate: gate)
        let hungReporter = PlaybackReporter(
            apiClient: hung,
            context: { .init(itemId: "ch1", info: .stubbed(liveStreamId: "ls1", isLive: true)) }
        )
        let timeout: TimeInterval = 0.2
        let clock = ContinuousClock()
        let start = clock.now
        await hungReporter.awaitLiveRelease(hungReporter.reportStop(reason: .episodeSwap), timeout: timeout)
        #expect(clock.now - start < .seconds(timeout + 1))
        #expect(hung.closeCount == 0)
        gate.open()
        await hungReporter.drain()
        #expect(hung.closeCount == 1)
    }

    @Test("awaitLiveRelease with no task returns at once")
    func awaitLiveReleaseWithoutTask() async {
        let reporter = PlaybackReporter(
            apiClient: CountingPlaybackAPI(),
            context: { .init(itemId: "item1", info: .stubbed()) }
        )
        let clock = ContinuousClock()
        let start = clock.now
        await reporter.awaitLiveRelease(nil)
        #expect(clock.now - start < .seconds(1))
    }

    // MARK: - Transcode keep-alive
    //
    // The server reaps an encoding job it believes idle. While the engine is
    // pulling segments the job stays active on its own, so the ping only earns
    // its keep while paused — and only on a transcoding session, since a
    // DirectPlay session has no job to keep alive. Net cost on ordinary
    // playback: zero requests.

    @Test("pings every 30 ticks while paused on a transcode")
    func pingFiresWhilePausedOnTranscode() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed(playMethod: .transcode)) },
            timeSource: { (seconds: 42, isPaused: true) }
        )

        for _ in 0..<60 { reporter.onTick() }
        // Two pings ride two independent detached tasks; `drain()` holds only
        // the latest, so the earlier one is polled for (bounded).
        await reporter.drain()
        await eventually { mock.pingCount >= 2 }
        #expect(mock.pingCount == 2)
    }

    @Test("never pings during active playback")
    func noPingWhilePlaying() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed(playMethod: .transcode)) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        for _ in 0..<60 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.pingCount == 0)
    }

    @Test("never pings a DirectPlay session, even paused")
    func noPingOnDirectPlay() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed(playMethod: .directPlay)) },
            timeSource: { (seconds: 42, isPaused: true) }
        )

        for _ in 0..<60 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.pingCount == 0)
    }

    @Test("resuming resets the ping counter")
    func resumeResetsPingCounter() async throws {
        let mock = CountingPlaybackAPI()
        // 20 ticks paused, one playing, 20 paused. Without the reset the 40
        // paused ticks would cross the 30-tick threshold and fire a ping.
        nonisolated(unsafe) var paused = true
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed(playMethod: .transcode)) },
            timeSource: { (seconds: 42, isPaused: paused) }
        )

        for _ in 0..<20 { reporter.onTick() }
        paused = false
        reporter.onTick()
        paused = true
        for _ in 0..<20 { reporter.onTick() }

        await reporter.drain()
        #expect(mock.pingCount == 0)
    }

    // Jellyfin keeps advancing a session's position every second until it
    // hears `IsPaused`, and other devices read that position (« Reprendre
    // ici »). On the 10 s cadence alone a pause reached the server up to 10 s
    // late, its position still running meanwhile (recette 2026-10-26).
    @Test("a play/pause flip is reported at once, and the 10 s cadence restarts from it")
    func pauseFlipReportsImmediately() async throws {
        let mock = CountingPlaybackAPI()
        nonisolated(unsafe) var paused = false
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: paused) }
        )

        for _ in 0..<3 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 0)

        paused = true
        reporter.onTick()
        await reporter.drain()
        #expect(mock.progressCount == 1)
        #expect(mock.lastProgressPaused == true)

        // The flip restarted the cadence: nine more ticks stay silent, the
        // tenth reports.
        for _ in 0..<9 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 1)
        reporter.onTick()
        await reporter.drain()
        #expect(mock.progressCount == 2)

        paused = false
        reporter.onTick()
        await reporter.drain()
        #expect(mock.progressCount == 3)
        #expect(mock.lastProgressPaused == false)
    }

    @Test("a steady state adds no report: one per ten ticks")
    func steadyStateAddsNoReport() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: true) }
        )

        for _ in 0..<30 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 3)
    }

    @Test("a pause right after the start is reported at once")
    func pauseAfterStartReportsImmediately() async throws {
        let mock = CountingPlaybackAPI()
        nonisolated(unsafe) var paused = false
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: paused) }
        )

        reporter.reportStart(startTime: 40)
        paused = true
        reporter.onTick()
        await reporter.drain()
        #expect(mock.progressCount == 1)
        #expect(mock.lastProgressPaused == true)
    }

    @Test("a finite time source still reports the real position")
    func finiteTimeSourceReportsPosition() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.lastStopTicks == 420_000_000)
    }

    // MARK: - Point de reprise tant que la reprise n'a pas eu lieu

    /// Verrouille le correctif de l'audit 2026-09-22 (B1) : fermer le lecteur
    /// pendant le spinner d'un « Reprendre » envoyait `PositionTicks = 0`, que
    /// Jellyfin enregistre — le film revenait au début et sortait de Reprendre.

    @Test("reportableSeconds : une reprise en attente l'emporte sur le moteur")
    func reportableSecondsPrefersPendingResume() {
        #expect(PlaybackReporter.reportableSeconds(engineSeconds: 0, pendingResumeSeconds: 4800) == 4800)
        #expect(PlaybackReporter.reportableSeconds(engineSeconds: 12, pendingResumeSeconds: nil) == 12)
        // Une reprise nulle, négative ou non finie n'est pas une reprise.
        #expect(PlaybackReporter.reportableSeconds(engineSeconds: 12, pendingResumeSeconds: 0) == 12)
        #expect(PlaybackReporter.reportableSeconds(engineSeconds: 12, pendingResumeSeconds: -3) == 12)
        #expect(PlaybackReporter.reportableSeconds(engineSeconds: 12, pendingResumeSeconds: .nan) == 12)
    }

    // MARK: - Une horloge remise à 0 n'est jamais rapportée (recette 2026-10-08, lot 1)

    private func held(
        ended: Int64? = nil, resume: Double? = nil, settling: Int32? = nil,
        reliable: Bool = true, lastKnown: Int32 = 0
    ) -> Double? {
        PlaybackReporter.heldPositionSeconds(
            endedAtMs: ended, pendingResumeSeconds: resume, settlingTargetMs: settling,
            engineClockReliable: reliable, lastKnownMs: lastKnown
        )
    }

    @Test("Fin naturelle : l'arrêt porte la position de fin, pas l'horloge remise à 0")
    func endedReportsWhereTheFilmEnded() {
        // Tears of Steel amené au bout depuis 52 % : `currentMs=0 stopPos=733917`.
        #expect(held(ended: 733_917, lastKnown: 380_000) == 733.917)
        // Une fin l'emporte même sur une fenêtre de seek encore ouverte.
        #expect(held(ended: 733_917, settling: 700_000) == 733.917)
        #expect(held(ended: 0) == nil)
    }

    @Test("Seek de reprise en vol : le rapport porte la cible, pas les 0,4 s lus par le moteur")
    func settlingSeekReportsItsTarget() {
        #expect(held(settling: 1_644_490) == 1644.49)
        // Un seek ramené à 0 n'a rien à protéger : l'horloge fait foi.
        #expect(held(settling: 0) == nil)
        // Une reprise pas encore envoyée passe avant.
        #expect(held(resume: 4800, settling: 12_000) == 4800)
    }

    @Test("Renégociation : l'ancien média arrêté (horloge à 0) ne fait pas rapporter 0")
    func negotiationReportsLastPlayedPosition() {
        #expect(held(reliable: false, lastKnown: 164_449) == 164.449)
        // Rien de joué (≤ 1 s) : pas de position à protéger.
        #expect(held(reliable: false, lastKnown: 800) == nil)
        // Média ouvert, rien en vol : l'horloge du moteur fait foi.
        #expect(held(reliable: true, lastKnown: 164_449) == nil)
    }

    @Test("Abandon (« Lecture impossible ») : l'horloge remise à 0 n'est plus fiable, même média « ouvert »")
    func gaveUpClockIsNotReliable() {
        // Recette 2026-12-16 (IPH2-1) : « Tronque », coupé à 59,7 s. Après
        // l'abandon `mediaConfirmedOpen` reste vrai, SwiftVLC lit 0, et
        // « Fermer » envoyait « Stopped at 0 ms ».
        #expect(!PlaybackReporter.engineClockReliable(mediaConfirmedOpen: true, rebuildNegotiating: false, gaveUp: true))
        #expect(PlaybackReporter.engineClockReliable(mediaConfirmedOpen: true, rebuildNegotiating: false, gaveUp: false))
        #expect(!PlaybackReporter.engineClockReliable(mediaConfirmedOpen: false, rebuildNegotiating: false, gaveUp: false))
        #expect(!PlaybackReporter.engineClockReliable(mediaConfirmedOpen: true, rebuildNegotiating: true, gaveUp: false))
    }

    @Test("Abandon de bout en bout : « Fermer » envoie la dernière position jouée, pas 0")
    func stopAfterGiveUpKeepsLastPlayedPosition() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 0, isPaused: true) },
            pendingResume: { PlaybackReporter.heldPositionSeconds(
                endedAtMs: nil, pendingResumeSeconds: nil, settlingTargetMs: nil,
                engineClockReliable: PlaybackReporter.engineClockReliable(
                    mediaConfirmedOpen: true, rebuildNegotiating: false, gaveUp: true
                ),
                lastKnownMs: 59_700
            ) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.lastStopTicks == 597_000_000)
    }

    @Test("Reprise abandonnée (aucune durée) : les rapports gardent 2:10, pas l'horloge repartie de 0")
    func givenUpResumeIsHeld() {
        // Recette 2026-12-17 : « Abime » rouvert sans durée, la reprise à
        // 2:10 abandonnée après 5 s de lecture (`ResumeSeekPolicy.giveUp`).
        // Le film joue alors depuis 0 : sans cette retenue, le rapport de
        // progression suivant écrivait ~0:07 sur le point de reprise.
        #expect(PlaybackReporter.heldResumeSeconds(pending: nil, givenUp: 130) == 130)
        #expect(PlaybackReporter.heldResumeSeconds(pending: 130, givenUp: nil) == 130)
        // Une nouvelle relance réarmée plus bas ne descend pas sous la reprise abandonnée.
        #expect(PlaybackReporter.heldResumeSeconds(pending: 20, givenUp: 130) == 130)
        #expect(PlaybackReporter.heldResumeSeconds(pending: nil, givenUp: nil) == nil)
        #expect(PlaybackReporter.heldResumeSeconds(pending: 0, givenUp: .nan) == nil)
        let held = PlaybackReporter.heldPositionSeconds(
            endedAtMs: nil,
            pendingResumeSeconds: PlaybackReporter.heldResumeSeconds(pending: nil, givenUp: 130),
            settlingTargetMs: nil, engineClockReliable: true, lastKnownMs: 7_000
        )
        #expect(held == 130)
    }

    @Test("Reprise abandonnée : lâchée une fois la tête de lecture revenue à elle, pas avant")
    func givenUpResumeReleasedOnceReached() {
        #expect(PlaybackReporter.givenUpResumeKept(130, playheadMs: 7_000) == 130)
        #expect(PlaybackReporter.givenUpResumeKept(130, playheadMs: 129_999) == 130)
        #expect(PlaybackReporter.givenUpResumeKept(130, playheadMs: 130_000) == nil)
        #expect(PlaybackReporter.givenUpResumeKept(130, playheadMs: 187_000) == nil)
        #expect(PlaybackReporter.givenUpResumeKept(nil, playheadMs: 0) == nil)
    }

    @Test("Reprise abandonnée de bout en bout : ✕ envoie 2:10, pas les 7 s jouées depuis 0")
    func stopAfterResumeGivenUpKeepsResume() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 7, isPaused: false) },
            pendingResume: { PlaybackReporter.heldPositionSeconds(
                endedAtMs: nil,
                pendingResumeSeconds: PlaybackReporter.heldResumeSeconds(pending: nil, givenUp: 130),
                settlingTargetMs: nil, engineClockReliable: true, lastKnownMs: 7_000
            ) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.lastStopTicks == 1_300_000_000)
    }

    @Test("Fin naturelle de bout en bout : le serveur reçoit les ticks de fin malgré une horloge à 0")
    func stopAfterEndCarriesEndTicks() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 0, isPaused: true) },
            pendingResume: { PlaybackReporter.heldPositionSeconds(
                endedAtMs: 733_000, pendingResumeSeconds: nil, settlingTargetMs: nil,
                engineClockReliable: true, lastKnownMs: 733_700
            ) }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.lastStopTicks == 7_330_000_000)
    }

    @Test("Stop avant la reprise : le serveur reçoit la position demandée, pas 0")
    func stopBeforeResumeKeepsResumePoint() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 0, isPaused: false) },
            pendingResume: { 4800 }
        )

        reporter.reportStop()
        await reporter.drain()
        #expect(mock.lastStopTicks == 48_000_000_000)
    }

    @Test("Deux stops de la même session : un seul part au serveur")
    func secondStopOfSameSessionIsDropped() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStop()
        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 1)
    }

    @Test("Un stop de changement d'épisode ne bloque pas le stop de fin de session")
    func sessionEndAfterEpisodeSwapStillGoesOut() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        // Navigation ratée : le stop `.episodeSwap` part, l'ancien épisode
        // continue, puis la fermeture doit encore rapporter sa position.
        reporter.reportStop(reason: .episodeSwap)
        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 2)
    }

    @Test("Session terminée : le battement qui continue ne rapporte plus rien, jusqu'au prochain start",
          arguments: ["ps-1", nil] as [String?])
    func ticksAfterSessionEndAreSilent(playSessionId: String?) async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock,
            context: { .init(itemId: "item1", info: .stubbed(playMethod: .transcode, playSessionId: playSessionId)) },
            timeSource: { (seconds: 90, isPaused: true) }
        )

        // La carte de fin de série reste affichée : le battement court toujours.
        reporter.reportStop()
        for _ in 0..<40 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 0)
        #expect(mock.pingCount == 0)

        reporter.reportStart(startTime: nil)
        reporter.onTick()
        await reporter.drain()
        #expect(mock.progressCount == 1)
    }

    @Test("Changement d'épisode raté : l'ancien épisode continue de rapporter sa progression")
    func ticksAfterEpisodeSwapStillReport() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStop(reason: .episodeSwap)
        for _ in 0..<10 { reporter.onTick() }
        await reporter.drain()
        #expect(mock.progressCount == 1)
    }

    // MARK: - Ordre des rapports (audit 2026-09-22, B12)

    @Test("Un start lent n'arrive jamais après le stop de la même session")
    func reportsReachTheServerInOrder() async {
        let mock = CountingPlaybackAPI(startDelay: .milliseconds(150))
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStart(startTime: nil)
        reporter.reportBackgroundProgress()
        reporter.reportStop()
        await reporter.drain()
        #expect(mock.callOrder == ["start", "progress", "stopped", "stopEncoding"])
    }

    @Test("Un stop n'attend pas un progress bloqué : il l'annule")
    func stopCancelsHungProgress() async {
        let mock = CountingPlaybackAPI(progressDelay: .seconds(20))
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        let clock = ContinuousClock()
        let start = clock.now
        reporter.reportBackgroundProgress()
        reporter.reportStop()
        await reporter.drain()
        #expect(clock.now - start < .seconds(5))
        #expect(mock.callOrder == ["stopped", "stopEncoding"])
        #expect(mock.lastStopTicks == 420_000_000)
    }

    @Test("reportStart rouvre une session terminée")
    func startReopensStoppedSession() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )

        reporter.reportStop()
        reporter.reportStart(startTime: 42)
        reporter.reportStop()
        await reporter.drain()
        #expect(mock.stopCount == 2)
    }

    // MARK: - Annonce du changement de données utilisateur

    /// Verrouille le correctif du Home périmé : la lecture était le seul
    /// producteur de changement de données utilisateur qui n'annonçait rien, si
    /// bien que l'Accueil affichait encore « 1h 44m restantes » après une
    /// lecture qui avait ramené le film à 1h 43m (mesuré sur appareil le
    /// 2026-08-14, ligne « Reprendre »).

    @Test("Fin de session : l'annonce part APRÈS le rapport au serveur")
    func sessionEndAnnouncesAfterServerReport() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) }
        )
        let witness = NotificationWitness()
        let token = NotificationCenter.default.addObserver(
            forName: .cinemaxItemUserDataChanged, object: nil, queue: nil
        ) { [mock] _ in
            witness.record(stopCountAtPost: mock.stopCount)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        reporter.reportStop()
        // The post rides its own main-actor task, launched from inside the
        // queued stop: drain the stop, then poll (bounded) for the post.
        await reporter.drain()
        await eventually { witness.count > 0 }

        #expect(witness.count == 1, "une fin de session doit annoncer exactement une fois")
        // Le cœur du test : annoncer AVANT que le serveur ait enregistré la
        // position ferait relire l'ancienne valeur à tous les consommateurs —
        // le bug que cette notification existe pour corriger, en intermittent.
        #expect(witness.stopCountAtPost == 1, "l'annonce doit suivre reportPlaybackStopped, pas le précéder")
    }

    @Test("Changement d'épisode : aucune annonce")
    func episodeSwapStaysSilent() async throws {
        let mock = CountingPlaybackAPI()
        let reporter = PlaybackReporter(
            apiClient: mock, context: { .init(itemId: "item1", info: .stubbed()) }
        )
        let witness = NotificationWitness()
        let token = NotificationCenter.default.addObserver(
            forName: .cinemaxItemUserDataChanged, object: nil, queue: nil
        ) { _ in witness.record(stopCountAtPost: 0) }
        defer { NotificationCenter.default.removeObserver(token) }

        reporter.reportStop(reason: .episodeSwap)
        // Attendre que le rapport serveur soit parti, pour que l'absence
        // d'annonce soit un vrai constat et pas une course gagnée de justesse.
        // `drain()` returns once the stop's work has run to its end. The post,
        // when there is one, rides its own main-actor task queued from that
        // work — so give the main actor one turn before asserting absence.
        await reporter.drain()
        await MainActor.run {}

        #expect(mock.stopCount == 1, "le serveur doit tout de même recevoir le stop")
        #expect(witness.count == 0, "on regarde encore : rafraîchir les rails ici coûterait une salve par épisode")
    }

    // MARK: - Secondes regardées (demande de note)

    /// Le signal dont `ReviewPromptTracker` compte les séances engagées : les
    /// secondes NON en pause, comptées sur le battement d'1 s existant.

    @Test("watchedSeconds ne compte que les ticks hors pause, et reportStart le remet à zéro")
    func watchedSecondsCountsUnpausedTicks() {
        nonisolated(unsafe) var paused = false
        let reporter = PlaybackReporter(
            apiClient: CountingPlaybackAPI(),
            context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: paused) }
        )

        for _ in 0..<5 { reporter.onTick() }
        paused = true
        for _ in 0..<3 { reporter.onTick() }
        #expect(reporter.watchedSeconds == 5)

        reporter.reportStart(startTime: nil)
        #expect(reporter.watchedSeconds == 0)
    }

    @Test("reportStop annonce la fin de séance avec ses secondes, puis les remet à zéro")
    func stopPostsWatchedSecondsThenResets() {
        let reporter = PlaybackReporter(
            apiClient: CountingPlaybackAPI(),
            context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )
        // Posted synchronously on the main actor and observed with
        // `queue: nil`, so the observer runs inside `post` — and this test
        // body has no suspension point for another test's post to slip in.
        let received = WatchedSecondsWitness()
        let token = NotificationCenter.default.addObserver(
            forName: .cinemaxPlaybackSessionEnded, object: nil, queue: nil
        ) { note in
            received.record(note.userInfo?[PlaybackReporter.watchedSecondsKey] as? Int)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        for _ in 0..<7 { reporter.onTick() }
        reporter.reportStop(reason: .episodeSwap)

        #expect(received.values == [7], "chaque épisode d'un enchaînement est sa propre séance")
        #expect(reporter.watchedSeconds == 0)
    }

    @Test("Arrière-plan après 10 min : la séance est annoncée tout de suite, une seule fois, et son stop se tait")
    func backgroundCreditsEngagedSessionOnce() {
        let reporter = PlaybackReporter(
            apiClient: CountingPlaybackAPI(),
            context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )
        // Same discipline as above: synchronous post, `queue: nil`, no
        // suspension point in this body.
        let received = WatchedSecondsWitness()
        let token = NotificationCenter.default.addObserver(
            forName: .cinemaxPlaybackSessionEnded, object: nil, queue: nil
        ) { note in
            received.record(note.userInfo?[PlaybackReporter.watchedSecondsKey] as? Int)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let engaged = ReviewPromptPolicy.minimumWatchedSeconds
        for _ in 0..<engaged { reporter.onTick() }
        reporter.creditEngagementIfQualified()
        #expect(received.values == [engaged], "l'app tuée depuis le sélecteur ne reviendra jamais fermer le lecteur")

        // Back in the foreground, still the same session: a second trip to
        // the background and the stop announce nothing more.
        reporter.onTick()
        reporter.creditEngagementIfQualified()
        reporter.reportStop(reason: .episodeSwap)
        #expect(received.values == [engaged], "une séance, un seul compte")
        #expect(reporter.watchedSeconds == 0)

        // The next episode is a new session again.
        reporter.reportStart(startTime: nil)
        for _ in 0..<3 { reporter.onTick() }
        reporter.reportStop(reason: .episodeSwap)
        #expect(received.values == [engaged, 3])
    }

    @Test("Arrière-plan avant 10 min : rien n'est annoncé, le stop compte la séance entière")
    func backgroundBelowThresholdLeavesItToTheStop() {
        let reporter = PlaybackReporter(
            apiClient: CountingPlaybackAPI(),
            context: { .init(itemId: "item1", info: .stubbed()) },
            timeSource: { (seconds: 42, isPaused: false) }
        )
        let received = WatchedSecondsWitness()
        let token = NotificationCenter.default.addObserver(
            forName: .cinemaxPlaybackSessionEnded, object: nil, queue: nil
        ) { note in
            received.record(note.userInfo?[PlaybackReporter.watchedSecondsKey] as? Int)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let short = ReviewPromptPolicy.minimumWatchedSeconds - 1
        for _ in 0..<short { reporter.onTick() }
        reporter.creditEngagementIfQualified()
        #expect(received.values.isEmpty, "la séance peut encore devenir engagée")

        for _ in 0..<5 { reporter.onTick() }
        reporter.reportStop(reason: .sessionEnded)
        #expect(received.values == [short + 5])
    }
}

/// Collects the `watchedSeconds` carried by `.cinemaxPlaybackSessionEnded`.
private final class WatchedSecondsWitness: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [Int?] = []

    func record(_ value: Int?) {
        lock.lock(); defer { lock.unlock() }
        received.append(value)
    }

    var values: [Int?] { lock.lock(); defer { lock.unlock() }; return received }
}

// MARK: - Test helpers

/// Enregistre les notifications reçues et l'état du serveur À L'INSTANT du post,
/// ce qui est la seule façon d'observer l'ordonnancement depuis un test.
private final class NotificationWitness: @unchecked Sendable {
    private let lock = NSLock()
    private var received = 0
    private var stopCount = 0

    func record(stopCountAtPost: Int) {
        lock.lock(); defer { lock.unlock() }
        received += 1
        stopCount = stopCountAtPost
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return received }
    var stopCountAtPost: Int { lock.lock(); defer { lock.unlock() }; return stopCount }
}


/// Minimal `PlaybackAPI` conformance that counts calls. Uses
/// `OSAllocatedUnfairLock` because it's async-safe (unlike `NSLock.lock/unlock`
/// which are unavailable from async contexts under Swift 6).
private final class CountingPlaybackAPI: PlaybackAPI, Sendable {
    private struct Counts {
        var start = 0
        var progress = 0
        var stop = 0
        var lastStartTicks: Int?
        var lastProgressTicks: Int?
        var lastProgressPaused: Bool?
        var lastStopTicks: Int?
        var lastStopLiveStreamId: String?
        var stopEncoding = 0
        var closeLiveStream = 0
        var ping = 0
        /// Call sequence, so a test can assert the stop report lands *before*
        /// the encoding job is killed.
        var order: [String] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: Counts())
    /// Holds the start report back, so a test can prove the stop waits for it.
    private let startDelay: Duration
    /// Holds a progress report back — CANCELLABLY, like a real request: a
    /// cancelled one records nothing.
    private let progressDelay: Duration
    /// Holds `closeLiveStream` until opened — a close that has not returned yet.
    private let closeGate: TestLatch?
    /// Holds `reportPlaybackStopped` until opened — the server still killing
    /// the session's ffmpeg before it answers a live stop. Recorded AFTER the
    /// gate, so a start that overtook the stop shows before it in `callOrder`.
    private let stopGate: TestLatch?

    init(startDelay: Duration = .zero, progressDelay: Duration = .zero, closeGate: TestLatch? = nil, stopGate: TestLatch? = nil) {
        self.startDelay = startDelay
        self.progressDelay = progressDelay
        self.closeGate = closeGate
        self.stopGate = stopGate
    }

    var startCount: Int { state.withLock { $0.start } }
    var progressCount: Int { state.withLock { $0.progress } }
    var stopCount: Int { state.withLock { $0.stop } }
    var lastStartTicks: Int? { state.withLock { $0.lastStartTicks } }
    var lastProgressTicks: Int? { state.withLock { $0.lastProgressTicks } }
    var lastProgressPaused: Bool? { state.withLock { $0.lastProgressPaused } }
    var lastStopTicks: Int? { state.withLock { $0.lastStopTicks } }
    var lastStopLiveStreamId: String? { state.withLock { $0.lastStopLiveStreamId } }
    var stopEncodingCount: Int { state.withLock { $0.stopEncoding } }
    var closeCount: Int { state.withLock { $0.closeLiveStream } }
    var pingCount: Int { state.withLock { $0.ping } }
    var callOrder: [String] { state.withLock { $0.order } }

    func reportPlaybackStart(
        itemId: String,
        mediaSourceId: String?, playSessionId: String?,
        positionTicks: Int?, playMethod: CinemaxKit.PlayMethod
    ) async {
        if startDelay > .zero { try? await Task.sleep(for: startDelay) }
        state.withLock { $0.start += 1; $0.lastStartTicks = positionTicks; $0.order.append("start") }
    }

    func reportPlaybackProgress(
        itemId: String,
        mediaSourceId: String?, playSessionId: String?,
        positionTicks: Int?, isPaused: Bool, playMethod: CinemaxKit.PlayMethod
    ) async {
        if progressDelay > .zero {
            do { try await Task.sleep(for: progressDelay) } catch { return }
        }
        state.withLock {
            $0.progress += 1
            $0.lastProgressTicks = positionTicks
            $0.lastProgressPaused = isPaused
            $0.order.append("progress")
        }
    }

    func reportPlaybackStopped(
        itemId: String,
        mediaSourceId: String?, playSessionId: String?,
        positionTicks: Int?, liveStreamId: String?
    ) async {
        if let stopGate { await stopGate.wait(timeout: .seconds(30)) }
        state.withLock {
            $0.stop += 1
            $0.lastStopTicks = positionTicks
            $0.lastStopLiveStreamId = liveStreamId
            $0.order.append("stopped")
        }
    }

    func stopEncoding(playSessionId: String) async {
        state.withLock { $0.stopEncoding += 1; $0.order.append("stopEncoding") }
    }

    func closeLiveStream(liveStreamId: String) async {
        if let closeGate { await closeGate.wait(timeout: .seconds(30)) }
        state.withLock { $0.closeLiveStream += 1; $0.order.append("closeLiveStream:\(liveStreamId)") }
    }

    func pingPlaybackSession(playSessionId: String) async {
        state.withLock { $0.ping += 1 }
    }

    func getMediaSegments(itemId: String, includeSegmentTypes: [MediaSegmentType]?) async throws -> [MediaSegmentDto] {
        []
    }
}

private extension PlaybackInfo {
    static func stubbed(
        playMethod: CinemaxKit.PlayMethod = .directStream,
        playSessionId: String? = "session1",
        liveStreamId: String? = nil,
        isLive: Bool = false,
        isChannel: Bool = false
    ) -> PlaybackInfo {
        PlaybackInfo(
            url: URL(string: "http://localhost/stream")!,
            playSessionId: playSessionId,
            mediaSourceId: "src1",
            playMethod: playMethod,
            audioTracks: [],
            subtitleTracks: [],
            selectedAudioIndex: nil,
            selectedSubtitleIndex: nil,
            authToken: nil,
            liveStreamId: liveStreamId,
            isLive: isLive,
            isChannel: isChannel
        )
    }
}

/// Audit 2026-09-22 (T5) : `NowPlayingInfoController` écarte l'enrichissement
/// d'un élément quitté (génération) — sans quoi le titre de l'épisode précédent,
/// arrivé en retard, remplaçait celui du nouveau sur l'écran verrouillé.
@MainActor
@Suite("Now Playing — génération", .serialized)
struct NowPlayingGenerationTests {
    @Test("A slow enrichment of the item just left never overwrites the new one")
    func staleEnrichmentIgnored() async {
        let api = MockAPIClient()
        let slow = TestLatch()
        api.getItemHandler = { id in
            if id == "old" { await slow.wait() }
            var item = BaseItemDto()
            item.id = id
            item.name = id == "old" ? "Ancien épisode" : "Nouvel épisode"
            return item
        }
        let controller = NowPlayingInfoController(
            apiClient: api, userId: "u",
            imageBuilder: ImageURLBuilder(serverURL: URL(string: "http://127.0.0.1:9")!),
            authToken: nil
        )
        controller.attach(itemId: "old", title: "old", durationSeconds: nil)
        controller.attach(itemId: "new", title: "new", durationSeconds: nil)
        func title() -> String? { MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String }
        #expect(await eventually { title() == "Nouvel épisode" })

        slow.open()
        for _ in 0..<20 { await Task.yield() }
        #expect(title() == "Nouvel épisode")
        controller.detach()
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
    }
}
