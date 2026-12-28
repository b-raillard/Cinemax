import Testing
import Foundation
@testable import CinemaxKit

@Suite("APICache TTL")
struct APICacheTests {

    @Test("get returns the value before the TTL expires")
    func valueVisibleBeforeExpiry() {
        let cache = APICache()
        cache.set("key.alpha", value: 42, ttl: 10)

        let hit: Int? = cache.get("key.alpha")
        #expect(hit == 42)
    }

    @Test("get returns nil after the TTL expires")
    func valueExpiresAfterTTL() async {
        let cache = APICache()
        cache.set("key.beta", value: "hello", ttl: 0.05) // 50 ms
        try? await Task.sleep(for: .milliseconds(120))

        let miss: String? = cache.get("key.beta")
        #expect(miss == nil)
    }

    @Test("Type-mismatched get returns nil")
    func typeMismatchReturnsNil() {
        let cache = APICache()
        cache.set("key.gamma", value: 42, ttl: 10)

        let miss: String? = cache.get("key.gamma")
        #expect(miss == nil)
    }

    @Test("invalidate(prefix:) drops matching entries only")
    func invalidatePrefixScopesCorrectly() {
        let cache = APICache()
        cache.set("home.resume", value: [1, 2, 3], ttl: 60)
        cache.set("home.latest", value: [4, 5], ttl: 60)
        cache.set("library.items", value: ["movie"], ttl: 60)

        cache.invalidate(prefix: "home.")

        let resume: [Int]? = cache.get("home.resume")
        let latest: [Int]? = cache.get("home.latest")
        let library: [String]? = cache.get("library.items")
        #expect(resume == nil)
        #expect(latest == nil)
        #expect(library == ["movie"])
    }

    /// Locks the sweep that `markItemPlayed` / `markItemUnplayed` /
    /// `reportPlaybackStopped` perform. Those three mutators each iterate
    /// `JellyfinAPIClient.userDataCachePrefixes` rather than repeating literals,
    /// so this test drives the **same symbol they do**: the three userData-bearing
    /// payloads (`episodes-<seasonId>-<userId>`, `seasons-<seriesId>-<userId>`,
    /// `nextup-<seriesId>-<userId>`, seeded here with their live key shapes) must
    /// all be dropped, while the unrelated long-TTL caches survive.
    ///
    /// Dropping a prefix from that list — the plausible regression, since it is
    /// now the single place the sweep is defined — fails this test. The mutators
    /// themselves can't be exercised directly: each returns early at
    /// `guard let client = getClient()`, so reaching the invalidation needs a
    /// live server. The shared symbol is what makes this the real contract
    /// rather than a restatement of it.
    @Test("Every prefix in userDataCachePrefixes is swept, and only those")
    func userDataCachePrefixesSweepEverySeriesScopedPayload() {
        let cache = APICache()
        cache.set("episodes-season1-user1", value: ["ep1", "ep2"], ttl: 10)
        cache.set("seasons-series1-user1", value: ["s1", "s2"], ttl: 10)
        cache.set("nextup-series1-user1", value: ["ep3"], ttl: 10)
        // Unrelated caches the mutators deliberately leave alone.
        cache.set("genres-user1-movie", value: ["Action"], ttl: 300)
        cache.set("similar-item1-user1-12", value: ["other"], ttl: 300)

        for prefix in JellyfinAPIClient.userDataCachePrefixes {
            cache.invalidate(prefix: prefix)
        }

        let episodes: [String]? = cache.get("episodes-season1-user1")
        let seasons: [String]? = cache.get("seasons-series1-user1")
        let nextUp: [String]? = cache.get("nextup-series1-user1")
        let genres: [String]? = cache.get("genres-user1-movie")
        let similar: [String]? = cache.get("similar-item1-user1-12")
        #expect(episodes == nil)
        #expect(seasons == nil)
        #expect(nextUp == nil)
        #expect(genres == ["Action"])
        #expect(similar == ["other"])
    }

    /// Back in the app: another device may have moved everything the user has
    /// watched, so the rails and single items are swept too — not the catalogue.
    @Test("invalidateUserDataCaches sweeps what carries a position, and nothing else")
    func returnSweepsEveryUserDataPayload() {
        let client = JellyfinAPIClient()
        let swept = ["resume-user1-20", "item-item1-user1", "episodes-s1-user1", "seasons-s1-user1", "nextup-s1-user1"]
        let kept = ["genres-user1-movie", "similar-item1-user1-12"]
        for key in swept + kept { client.cache.set(key, value: key, ttl: 300) }

        client.invalidateUserDataCaches()

        for key in swept { #expect((client.cache.get(key) as String?) == nil) }
        for key in kept { #expect((client.cache.get(key) as String?) == key) }
    }

    @Test("clear() removes all entries")
    func clearRemovesAll() {
        let cache = APICache()
        cache.set("a", value: 1, ttl: 60)
        cache.set("b", value: 2, ttl: 60)

        cache.clear()

        let a: Int? = cache.get("a")
        let b: Int? = cache.get("b")
        #expect(a == nil)
        #expect(b == nil)
    }

    @Test("set sweeps already-expired entries so the store stays bounded")
    func setSweepsExpiredEntries() async {
        let cache = APICache()
        cache.set("stale.a", value: 1, ttl: 0.02) // 20 ms
        cache.set("stale.b", value: 2, ttl: 0.02)
        #expect(cache.storedKeyCount == 2)

        try? await Task.sleep(for: .milliseconds(60))

        // Both keys are now expired; the next write must physically drop them,
        // leaving only the fresh entry — not merely hide them on read.
        cache.set("fresh", value: 3, ttl: 60)
        #expect(cache.storedKeyCount == 1)

        let fresh: Int? = cache.get("fresh")
        #expect(fresh == 3)
    }

    @Test("Set overwrites an existing entry with the newer TTL")
    func setOverwritesExisting() async {
        let cache = APICache()
        cache.set("key.delta", value: 1, ttl: 0.05)
        cache.set("key.delta", value: 99, ttl: 10) // extends TTL

        try? await Task.sleep(for: .milliseconds(120))

        let hit: Int? = cache.get("key.delta")
        #expect(hit == 99)
    }

    // MARK: - Stale-write guard (audit 2026-09-22)

    @Test("a fetch that began before a sweep does not re-cache the swept value")
    func sweepRefusesInFlightWrite() {
        let cache = APICache()
        let stale = cache.stamp()                        // the fetch starts here
        cache.invalidate(prefix: "item-1")               // a mutation lands meanwhile
        cache.set("item-1-u", value: 1, ttl: 60, stamp: stale)   // pre-mutation answer
        let after: Int? = cache.get("item-1-u")
        #expect(after == nil)
        // The next fetch, started after the sweep, is cached normally.
        let fresh = cache.stamp()
        cache.set("item-1-u", value: 2, ttl: 60, stamp: fresh)
        let hit: Int? = cache.get("item-1-u")
        #expect(hit == 2)
    }

    @Test("the refresh raised by a mutation cannot launder the stale answer, in either landing order")
    func concurrentFetchesAroundASweep() {
        // R1 starts, the toggle sweeps, the toggle's own refresh R2 starts.
        for staleLandsFirst in [true, false] {
            let cache = APICache()
            let r1 = cache.stamp()
            cache.invalidate(prefix: "episodes-")
            let r2 = cache.stamp()
            if staleLandsFirst {
                cache.set("episodes-s-u", value: 1, ttl: 60, stamp: r1)
                cache.set("episodes-s-u", value: 2, ttl: 60, stamp: r2)
            } else {
                cache.set("episodes-s-u", value: 2, ttl: 60, stamp: r2)
                cache.set("episodes-s-u", value: 1, ttl: 60, stamp: r1)
            }
            let hit: Int? = cache.get("episodes-s-u")
            #expect(hit == 2, "stale answer landed first: \(staleLandsFirst)")
        }
    }

    @Test("a sweep of another prefix does not block the write")
    func unrelatedSweepKeepsWrite() {
        let cache = APICache()
        let stamp = cache.stamp()
        cache.invalidate(prefix: "episodes-")
        cache.set("seasons-9-u", value: 3, ttl: 60, stamp: stamp)
        let hit: Int? = cache.get("seasons-9-u")
        #expect(hit == 3)
    }

    @Test("clear() also refuses a write whose fetch predates it")
    func clearRefusesInFlightWrite() {
        let cache = APICache()
        let stamp = cache.stamp()
        cache.clear()
        cache.set("genres-u", value: 4, ttl: 60, stamp: stamp)
        let hit: Int? = cache.get("genres-u")
        #expect(hit == nil)
    }

    @Test("a caller arriving after a sweep does not join the stale in-flight fetch", .timeLimit(.minutes(1)))
    func sweepDetachesInFlight() async throws {
        let cache = APICache()
        let counter = CallCounter()
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        // Holds the stale fetch in flight until the fresh one has returned —
        // the window the test is about, held open rather than guessed.
        let releaseStale = TestLatch()
        let stale = Task {
            try await cache.coalesce(key: "item-5-u") {
                await counter.increment()
                signal.yield()                     // registered AND running
                await releaseStale.wait()
                return 1
            }
        }
        for await _ in started { break }
        cache.invalidate(prefix: "item-5")
        let fresh = try await cache.coalesce(key: "item-5-u") {
            await counter.increment()
            return 2
        }
        releaseStale.open()
        #expect(fresh == 2)
        #expect(try await stale.value == 1)
        #expect(await counter.count == 2)
    }

    // MARK: - Single-flight coalescing

    /// Counts how many times a coalesced operation actually executed. An actor
    /// so concurrent callers can bump it without a data race.
    private actor CallCounter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    private struct StubError: Error {}

    @Test("coalesce runs the operation once for concurrent callers and delivers the result to both")
    func coalesceRunsOnceForConcurrentCallers() async throws {
        let cache = APICache()
        let counter = CallCounter()

        // Two callers race on the SAME key. The winner registers its in-flight
        // task synchronously (under the lock, before any await), so the loser
        // always joins it instead of firing a second operation.
        async let first: Int = cache.coalesce(key: "flight.item") {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(80))
            return 7
        }
        async let second: Int = cache.coalesce(key: "flight.item") {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(80))
            return 7
        }

        let (a, b) = try await (first, second)
        #expect(a == 7)
        #expect(b == 7)
        let runs = await counter.count
        #expect(runs == 1)
    }

    @Test("coalesce propagates a thrown error to every in-flight caller")
    func coalescePropagatesErrorToAll() async {
        let cache = APICache()
        let counter = CallCounter()
        let op: @Sendable () async throws -> Int = {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(50))
            throw StubError()
        }

        async let first: Int = cache.coalesce(key: "flight.err", operation: op)
        async let second: Int = cache.coalesce(key: "flight.err", operation: op)

        var firstThrew = false
        var secondThrew = false
        do { _ = try await first } catch { firstThrew = true }
        do { _ = try await second } catch { secondThrew = true }

        #expect(firstThrew)
        #expect(secondThrew)
        let runs = await counter.count
        #expect(runs == 1)
    }

    @Test("A failed coalesce does not poison the key — a later call re-executes")
    func coalesceDoesNotPoisonAfterFailure() async throws {
        let cache = APICache()
        let counter = CallCounter()

        do {
            _ = try await cache.coalesce(key: "flight.retry") { () async throws -> Int in
                await counter.increment()
                throw StubError()
            }
            Issue.record("expected the first coalesce to throw")
        } catch {
            // expected — the in-flight entry must be dropped on failure.
        }

        // A subsequent call for the same key must run a fresh operation (proving
        // the failed task was removed, not cached), not re-serve the error.
        let value: Int = try await cache.coalesce(key: "flight.retry") { () async throws -> Int in
            await counter.increment()
            return 99
        }
        #expect(value == 99)
        let runs = await counter.count
        #expect(runs == 2)
    }
}
