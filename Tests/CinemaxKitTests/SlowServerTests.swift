import Foundation
import Testing
@testable import CinemaxKit
@testable import Cinemax

@MainActor
@Suite("Serveur lent — quand le dire")
struct SlowServerWaitTests {
    /// A clock moved by hand; a wait ends at once unless it is cut.
    @MainActor private final class Bench {
        var now = ContinuousClock.now
        var slept: [Duration] = []
        /// How far each wait gets before the page leaves the screen; past them, to its end.
        var cuts: [Duration] = []

        lazy var wait = SlowServerWait(
            now: { [self] in now },
            sleep: { [self] duration in
                slept.append(duration)
                guard cuts.isEmpty else {
                    now += cuts.removeFirst()
                    throw CancellationError()
                }
                now += duration
            }
        )
    }

    @Test func saidAfterThePatience() async {
        let bench = Bench()
        #expect(!bench.wait.isLong)
        await bench.wait.run()
        #expect(bench.wait.isLong)
        #expect(bench.slept == [SlowServerWait.patience])
    }

    @Test func aPageLeftAndSeenAgainGoesOnFromTheSameStart() async {
        let bench = Bench()
        bench.cuts = [.seconds(4)]
        await bench.wait.run()
        #expect(!bench.wait.isLong)
        bench.now += .seconds(3)
        await bench.wait.run()
        #expect(bench.wait.isLong)
        #expect(bench.slept == [.seconds(10), .seconds(3)])
    }

    @Test func seenAgainPastThePatienceSaysItAtOnce() async {
        let bench = Bench()
        bench.cuts = [.seconds(4)]
        await bench.wait.run()
        bench.now += .seconds(20)
        await bench.wait.run()
        #expect(bench.wait.isLong)
        #expect(bench.slept.count == 1, "nothing left to wait for")
    }

    /// The page seen again: neither a second wait nor a second announcement.
    @Test func saidOnce() async {
        let bench = Bench()
        await bench.wait.run()
        await bench.wait.run()
        #expect(bench.slept.count == 1)
    }

    /// Time away from the app is not the server's.
    @Test func leavingTheAppCountsFromZero() async {
        let bench = Bench()
        await bench.wait.run()
        bench.wait.startOver()
        #expect(!bench.wait.isLong)
        await bench.wait.run()
        #expect(bench.slept == [.seconds(10), .seconds(10)])
    }
}

@Suite("Réglages — l'état du serveur")
struct ServerPresenceTests {
    /// Without a network of its own, the device cannot speak for the server.
    @Test(arguments: [
        (true, false, ServerPresence.online, "settings.state.online"),
        (true, true, .away, "settings.state.away"),
        (false, false, .offline, "server.offline"),
        (false, true, .offline, "server.offline")
    ])
    func state(isOnline: Bool, isAway: Bool, expected: ServerPresence, key: String) {
        let presence = ServerPresence(isOnline: isOnline, isAway: isAway)
        #expect(presence == expected)
        #expect(presence.titleKey == key)
    }

    @Test func greenOnlyWhenThere() {
        #expect(ServerPresence.online.color == CinemaColor.success)
        #expect(ServerPresence.away.color != CinemaColor.success)
        #expect(ServerPresence.offline.color != CinemaColor.success)
    }
}
