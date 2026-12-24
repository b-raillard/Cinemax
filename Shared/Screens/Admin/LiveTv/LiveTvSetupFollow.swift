import Foundation
import CinemaxKit
import OSLog

private let logger = Logger(subsystem: "com.cinemax", category: "LiveTvSetup")

/// What the source lists read one after the other say of a setup made on
/// ANOTHER device while the Apple TV shows its code. Pure.
///
/// The assistant only opens on a server with no source, so any source is new.
/// One alone is not a success: the iPhone's assistant takes a list without
/// channels back a few seconds after adding it (`LiveTvSetupChannelCheck`).
/// Over = a source AND a channel, or the same source still there a minute on.
struct LiveTvSetupFollowReading: Equatable {
    enum Verdict: Equatable {
        case keepWatching
        case finished(hasChannels: Bool)
    }

    static let grace: Duration = .seconds(60)

    /// Each source's id and when it was first read.
    private var firstSeen: [String: Duration] = [:]

    var sawSource: Bool { !firstSeen.isEmpty }

    /// One read that ANSWERED (a failed one says nothing, and is not given).
    /// `hasChannels` nil: the count could not be read, or not be trusted.
    mutating func read(sources: [String], hasChannels: Bool?, at now: Duration) -> Verdict {
        // Taken back: that source's minute is forgotten.
        firstSeen = firstSeen.filter { sources.contains($0.key) }
        for id in sources where firstSeen[id] == nil { firstSeen[id] = now }
        guard sawSource else { return .keepWatching }
        if hasChannels == true { return .finished(hasChannels: true) }
        return firstSeen.values.contains { now - $0 >= Self.grace } ? .finished(hasChannels: false) : .keepWatching
    }
}

/// The Apple TV's side of the QR code: reads the server's source list while
/// step 1 shows the code, until the setup made on the iPhone is over. The
/// caller's `.task` owns its life — leaving the step, the page or the tab and
/// going to the background cancel it; the session is checked after every read.
/// A read that fails is silent: nothing is said, nothing is logged (an error's
/// text can hold an address).
@MainActor
final class LiveTvSetupFollow {
    struct Outcome: Equatable {
        let sources: [LiveTvSource]
        let hasChannels: Bool
        /// An add ran on THIS Apple TV meanwhile (an assistant or a form since
        /// closed): it announces itself, and « depuis un autre appareil »
        /// would be false.
        let addedHere: Bool
    }

    /// What one run reads and asks.
    struct Source {
        let sources: @MainActor () async throws -> [LiveTvSource]
        let countChannels: LiveTvSetupModel.ChannelCounter
        /// An add runs on this device: its source is not another device's.
        let isAddingHere: @MainActor () -> Bool
        /// Still the session the run started in.
        let isCurrent: @MainActor () -> Bool
    }

    private var reading = LiveTvSetupFollowReading()
    private var sawAddHere = false
    private let sleep: @MainActor () async throws -> Void
    private let now: @MainActor () -> Duration

    init(sleep: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(5)) },
         now: (@MainActor () -> Duration)? = nil) {
        self.sleep = sleep
        let start = ContinuousClock.now
        self.now = now ?? { ContinuousClock.now - start }
    }

    /// nil: cancelled, another session, or — with `settling` — nothing there.
    ///
    /// `settling` is step 2: « Continuer » stops the watch, so the server is
    /// read ONCE more, and followed on only if a source is already there —
    /// the TV's own list would otherwise land beside the iPhone's.
    func run(settling: Bool, _ source: Source) async -> Outcome? {
        while !Task.isCancelled, source.isCurrent() {
            if source.isAddingHere() {
                sawAddHere = true
            } else if let sources = try? await source.sources() {
                guard !Task.isCancelled, source.isCurrent() else { return nil }
                // The add made here failed or was taken back: what comes next
                // is another device's again.
                if sources.isEmpty, !source.isAddingHere() { sawAddHere = false }
                let hasChannels = sources.isEmpty ? nil : (try? await source.countChannels()).map { $0 > 0 }
                guard !Task.isCancelled, source.isCurrent() else { return nil }
                if case .finished(let hasChannels) = reading.read(sources: sources.map(\.id), hasChannels: hasChannels,
                                                                  at: now()) {
                    logger.notice("set up from another device, channels: \(hasChannels, privacy: .public)")
                    return Outcome(sources: sources, hasChannels: hasChannels, addedHere: sawAddHere)
                }
                if settling, !reading.sawSource { return nil }
            } else if settling, !reading.sawSource {
                return nil
            }
            do { try await sleep() } catch { return nil }
        }
        return nil
    }
}
