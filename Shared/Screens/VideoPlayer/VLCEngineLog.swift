import Foundation
import OSLog
import os
import SwiftVLC

private let logger = Logger(subsystem: "com.cinemax", category: "libVLC")

/// Routes libVLC's own log output into OSLog instead of stderr.
///
/// libVLC writes through a default *console* logger that goes straight to
/// stderr, and its volume is proportional to the number of HTTP transactions it
/// runs: a DirectPlay MKV opens one long connection and then goes quiet, while
/// an HLS transcode — what seek-heavy containers like AVI are forced into — runs
/// a full access/TLS/demux cycle per segment, every few seconds, for the whole
/// film. That is the entire reason an AVI is noisy and a 4K MKV isn't; none of
/// it comes from the app's own logging, which is event-driven and never fires on
/// the 1s tick.
///
/// Installing a log callback (`libvlc_log_set`, which is what `logStream` does
/// under the hood) *replaces and destroys* that console logger — so subscribing
/// is itself what silences stderr. Messages emitted while the instance is being
/// created still reach stderr; that's a documented libVLC limitation.
///
/// If the cost of libVLC *formatting* messages we then drop ever matters, the
/// next lever is a dedicated `VLCInstance(arguments: defaultArguments +
/// ["--verbose=0"])` injected via `Player(instance:)` — the shim's `vsnprintf`
/// runs before the level filter, so only reduced verbosity avoids it.
enum VLCEngineLog {
    /// Idempotent — the `static let` body runs once per process.
    static func installOnce() { _ = installed }

    private static let installed: Bool = {
        // The stream must be consumed for the process's lifetime: its
        // `onTermination` calls `libvlc_log_unset`, which would hand stderr back.
        //
        // Subscribed at `.debug`, not `.warning`: the core's module-selection
        // lines (`using video decoder module "videotoolbox"`) are debug-level,
        // and they are the only ground truth for whether playback runs on the
        // hardware path (videotoolbox vs avcodec, which vout, which interop).
        // The C shim formats every message before the level filter anyway (see
        // header note), so the widened subscription only adds the Swift-side
        // triage below — two `hasPrefix` checks on the fast path.
        Task.detached(priority: .utility) {
            for await entry in VLCInstance.shared.logStream(minimumLevel: .debug) {
                if entry.level >= .warning {
                    // Recorded synchronously, under a lock: these lines come by
                    // the hundred on a damaged cluster, and the stop they explain
                    // is judged on the main actor moments later.
                    if let marker = containerDamageMarker(entry.message) {
                        ContainerDamageLog.shared.record(marker)
                    }
                    let module = entry.module ?? "?"
                    let message = LogScrubber.scrubbed(entry.message)
                    if entry.level == .error {
                        logger.error("libVLC [\(module, privacy: .public)] \(message, privacy: .public)")
                    } else {
                        logger.notice("libVLC [\(module, privacy: .public)] \(message, privacy: .public)")
                    }
                    continue
                }
                // Debug / TestFlight builds only: libVLC's HTTP/2 control
                // frames on the DIRECT route — who sent the GOAWAY or the
                // RST_STREAM that cut a stream, and whether the edge answered
                // a request at all (`HEADERS`). Bulk frames are filtered out.
                if VerboseDiagnostics.isEnabled, let frame = VerboseDiagnostics.libVLCFrameLine(entry.message) {
                    let message = LogScrubber.scrubbed(frame)
                    logger.notice("libVLC h2 ▸ \(message, privacy: .public)")
                    continue
                }
                // Debug/notice tier: the input's end, then module selection.
                if isInputEndOfStream(message: entry.message) {
                    logger.notice("libVLC input ▸ end of stream")
                    Task { @MainActor in VLCEngineFacts.shared.recordInputEnd() }
                    continue
                }
                guard let selection = parseModuleSelection(entry.message) else { continue }
                // Mirror to OSLog so a Console.app capture answers "which
                // decoder ran" without the on-screen HUD. Module names are
                // plugin identifiers — nothing to scrub.
                logger.notice("libVLC module ▸ \(selection.capability, privacy: .public) = \(selection.module, privacy: .public)")
                Task { @MainActor in
                    VLCEngineFacts.shared.record(capability: selection.capability, module: selection.module)
                }
            }
        }
        return true
    }()

    /// Parses the core's module-selection lines:
    /// `using video decoder module "videotoolbox"` → `("video decoder", "videotoolbox")`
    /// `no vout display modules matched` → `("vout display", "∅")`
    /// Anything else → nil. Pure + static for unit testing.
    static func parseModuleSelection(_ message: String) -> (capability: String, module: String)? {
        if message.hasPrefix("using ") {
            guard let quoteStart = message.firstIndex(of: "\"") else { return nil }
            let head = message[message.index(message.startIndex, offsetBy: "using ".count)..<quoteStart]
            guard head.hasSuffix("module ") else { return nil }
            let capability = head.dropLast("module ".count).trimmingCharacters(in: .whitespaces)
            let tail = message[message.index(after: quoteStart)...]
            guard let quoteEnd = tail.firstIndex(of: "\"") else { return nil }
            let module = String(tail[..<quoteEnd])
            guard !capability.isEmpty, !module.isEmpty, isTrackedCapability(capability) else { return nil }
            return (capability, module)
        }
        if message.hasPrefix("no "), message.hasSuffix(" modules matched") {
            let capability = String(message.dropFirst("no ".count).dropLast(" modules matched".count))
            guard !capability.isEmpty, isTrackedCapability(capability) else { return nil }
            return (capability, "∅")
        }
        return nil
    }

    /// libVLC's `prefetch` stream filter — the only reader of the network
    /// access, so the only one whose silence explains `readBytes` — logs this
    /// debug line once it has read the input's last byte. The ground truth
    /// `FeedStallPolicy` needs (see its RULE). Matched on the exact text
    /// ALONE: this static libVLC 4.0 build reports every message under the
    /// umbrella module `"libvlc"` (run on the simulator 2026-10-05, same
    /// finding as SwiftVLC's `LogNoiseFilter`), so a `"prefetch"` test never
    /// matched; and `msg_Dbg(stream, "end of stream")` in `prefetch.c` is the
    /// only emitter of that exact text in the libVLC tree. It also fires at
    /// OPEN when the MKV demuxer reads its index at the end of the file — the
    /// policy's "until `readBytes` grows again" absorbs that. Pure + static.
    static func isInputEndOfStream(message: String) -> Bool {
        message == "end of stream"
    }

    /// The Matroska demuxer's « this container is broken here » lines, as a
    /// short label, or nil. They are what libVLC wrote on the owner's Apple TV
    /// (Wakfu S1E5, 2026-11-30) and on the bench fixture « Abime » (a Cluster
    /// header overwritten) right before its reads jumped to the end of the file
    /// and playback stopped at the same place three times. ERROR / WARNING
    /// level (measured: `E` and `Df` in the simulator's log), so they reach the
    /// callback above without verbose diagnostics. Deliberately NOT « Dummy
    /// element found … skipping it »: an element id libVLC does not know is
    /// also what a valid file with a newer element looks like. Matched on the
    /// text alone — every message comes under the module `"libvlc"` (see
    /// `isInputEndOfStream`). Read by `DamagedFilePolicy` through
    /// `ContainerDamageLog`. Pure + static.
    static func containerDamageMarker(_ message: String) -> String? {
        if message.hasPrefix("Dummy Element at unexpected position") { return "unexpected-element" }
        if message.hasPrefix("Dummy element too large or misplaced") { return "misplaced-element" }
        if message.hasPrefix("This element is outside its known parent") { return "outside-parent" }
        return nil
    }

    /// Which capabilities are worth surfacing. Video-side selections plus the
    /// demuxer and every decoder tier; deliberately not audio filters/outputs
    /// (chatty, and the audio path is not what stutter diagnosis needs).
    static func isTrackedCapability(_ capability: String) -> Bool {
        if capability.hasPrefix("vout window") { return false } // windowing noise, not rendering
        return capability.hasPrefix("video") || capability.hasPrefix("vout")
            || capability == "demux" || capability.contains("decoder") || capability.contains("interop")
    }

    /// Compact per-capability label for the stats HUD line.
    static func shortLabel(for capability: String) -> String {
        switch capability {
        case "video decoder": "vdec"
        case "audio decoder": "adec"
        case "spu decoder": "sdec"
        case "decoder device": "dev"
        case "vout display": "vout"
        case "glinterop": "interop"
        case "video converter": "vconv"
        case "video filter": "vfilt"
        default: capability
        }
    }

    // Token scrubbing lives in `LogScrubber` (Shared/Diagnostics), the SSOT
    // shared with the diagnostics export — never re-implement it here.
}

/// The engine facts the log stream has learned about the CURRENT media: which
/// module libVLC actually selected per capability (hardware `videotoolbox` vs
/// software `avcodec` decode, which vout, whether a CPU converter was inserted).
/// Rendered as the `Modules` line of the player's stats HUD; reset by
/// `VLCStreamPresenter.beginOpenLoading()` at every fresh open so facts from
/// the previous media can't linger. Plain stored state, tick-repainted by
/// `refreshStats` — no @Observable needed.
@MainActor
final class VLCEngineFacts {
    static let shared = VLCEngineFacts()
    private init() {}

    private(set) var modules: [String: String] = [:]

    func record(capability: String, module: String) {
        modules[capability] = module
    }

    func reset() {
        modules = [:]
    }

    /// How many times libVLC has reported reaching the end of its input.
    /// Monotonic and never reset — `FeedStallPolicy` reads a CHANGE in it, so
    /// a reset racing a late report could otherwise swallow the next one.
    private(set) var inputEndReports = 0

    func recordInputEnd() {
        inputEndReports += 1
    }

    /// Fixed presentation order — decode chain first, render chain last —
    /// then any untabled capability alphabetically.
    private static let displayOrder = [
        "demux", "video decoder", "decoder device", "audio decoder", "spu decoder",
        "vout display", "glinterop", "video converter", "video filter",
    ]

    var summary: String? {
        guard !modules.isEmpty else { return nil }
        let ordered = Self.displayOrder.compactMap { cap in
            modules[cap].map { (cap, $0) }
        }
        let rest = modules.keys
            .filter { !Self.displayOrder.contains($0) }
            .sorted()
            .map { ($0, modules[$0]!) }
        return (ordered + rest)
            .map { "\(VLCEngineLog.shortLabel(for: $0.0)) \($0.1)" }
            .joined(separator: " · ")
    }
}

/// When libVLC last reported each container-damage marker
/// (`VLCEngineLog.containerDamageMarker`). Written from the log stream's
/// detached task, read on the main actor by the give-up branch of
/// `VLCStreamPresenter.handlePlaybackError` — hence a lock rather than a hop
/// per line (they arrive by the hundred). Never reset: the reader asks for the
/// markers seen SINCE the failed attempt's `play()`, so a marker from another
/// media or an earlier attempt cannot be mistaken for this one's.
final class ContainerDamageLog: Sendable {
    static let shared = ContainerDamageLog()

    /// What the reader gets: the markers seen in the period, and the latest.
    struct Seen: Equatable {
        /// Marker labels, sorted — for the diagnostics line.
        var markers: [String]
        var lastAt: Date
    }

    private let lastSeen = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])

    func record(_ marker: String, at date: Date = Date()) {
        lastSeen.withLock { $0[marker] = date }
    }

    /// The markers last reported at or after `start`; nil when none was.
    func seen(since start: Date) -> Seen? {
        let recent = lastSeen.withLock { $0.filter { $0.value >= start } }
        guard let lastAt = recent.values.max() else { return nil }
        return Seen(markers: recent.keys.sorted(), lastAt: lastAt)
    }
}
