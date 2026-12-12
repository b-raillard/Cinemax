import Foundation
import OSLog
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "LiveTvListReader")

/// What the device learned by reading a channel list itself. Advisory: the
/// server stays the judge, so every uncertain outcome is `.serverWillCheck`.
enum LiveTvListVerdict: Sendable, Equatable {
    /// Read to its end.
    case read(channels: Int, guideAddress: String?)
    /// The device cannot settle it (server path, refusal, network, cap hit, or a
    /// 200 whose body is not a list — some providers serve the list only to
    /// players they recognise, so the server is the judge, decided 2026-12-12).
    case serverWillCheck(guideAddress: String?)
}

/// Pure rules of the device-side read — no I/O, so a table can pin them.
enum LiveTvListReadPolicy {
    /// `false` for a server path (`/config/…`, `C:\…`, `\\nas\…`) or any non
    /// http(s) address: no request is made.
    nonisolated static func mayAttempt(_ validatedAddress: String) -> Bool {
        let lower = validatedAddress.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    nonisolated static let byteCap = 8 * 1024 * 1024
    nonisolated static let timeout: TimeInterval = 10

    /// What a finished attempt means.
    nonisolated static func verdict(status: Int?, probe: M3UProbe, reachedEnd: Bool, failed: Bool) -> LiveTvListVerdict {
        if failed { return .serverWillCheck(guideAddress: probe.guideAddress) }
        if let status, !(200...299).contains(status) { return .serverWillCheck(guideAddress: nil) }
        if !reachedEnd { return .serverWillCheck(guideAddress: probe.guideAddress) }
        guard let reading = probe.reading else { return .serverWillCheck(guideAddress: nil) }
        return .read(channels: reading.channelCount, guideAddress: reading.guideAddress)
    }
}

/// Bytes in, `M3UProbe` out, with the memory bounded by `cap`: no more than
/// `cap` bytes are ever held, even for a body with no line break. A line ends
/// on `\n`, `\r` or `\r\n` — a lone-`\r` list (classic Mac line ends) read as
/// ONE line and said « 0 chaîne trouvée »; the empty line a `\r\n` then gives
/// is skipped by the probe. Flushes the last unterminated line in `finish()`,
/// decodes UTF-8, falling back to Latin-1. Pure, so it is testable without the network.
struct LiveTvListLineReader {
    private(set) var capHit = false
    private let cap: Int
    private var probe = M3UProbe()
    private var pending = [UInt8]()
    private var count = 0

    nonisolated init(cap: Int = LiveTvListReadPolicy.byteCap) { self.cap = cap }

    /// `false` once the cap is exceeded: the caller stops reading.
    @discardableResult
    nonisolated mutating func feed(_ byte: UInt8) -> Bool {
        guard !capHit else { return false }
        count += 1
        if count > cap {
            capHit = true
            pending = []
            return false
        }
        if byte == 0x0A || byte == 0x0D { flush() } else { pending.append(byte) }
        return true
    }

    /// The probe of the lines finished so far — a half-read line is never
    /// parsed. What a read that fails mid-stream still knows (the guide
    /// header of the first line).
    nonisolated var readSoFar: M3UProbe { probe }

    /// The probe after the last line (an unterminated one included).
    nonisolated mutating func finish() -> M3UProbe {
        if !capHit { flush() }
        return probe
    }

    private nonisolated mutating func flush() {
        // UTF-8, else Latin-1 (which never fails): never a crash, never a dropped line.
        let text = String(bytes: pending, encoding: .utf8) ?? String(bytes: pending, encoding: .isoLatin1) ?? ""
        probe.feed(text)
        pending.removeAll(keepingCapacity: true)
    }
}

protocol LiveTvListReading: Sendable {
    func read(_ validatedAddress: String) async -> LiveTvListVerdict
}

/// Reads a list from the device on its OWN ephemeral session: never the
/// Jellyfin client, its token or its headers (the address is a third party's).
/// Stops at `byteCap`, after `timeout`, or when the calling Task is cancelled.
/// The address is never logged — only a fixed message and the error code.
struct LiveTvListReader: LiveTvListReading {
    func read(_ validatedAddress: String) async -> LiveTvListVerdict {
        guard LiveTvListReadPolicy.mayAttempt(validatedAddress),
              let url = URL(string: validatedAddress)
        else { return .serverWillCheck(guideAddress: nil) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = LiveTvListReadPolicy.timeout
        // The whole read, not just idleness: a slow drip cannot hold it open.
        configuration.timeoutIntervalForResource = LiveTvListReadPolicy.timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.timeoutInterval = LiveTvListReadPolicy.timeout

        var probe = M3UProbe()
        var lines = LiveTvListLineReader()
        var status: Int?
        var reachedEnd = false
        var failed = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            status = (response as? HTTPURLResponse)?.statusCode
            if let status, !(200...299).contains(status) {
                return LiveTvListReadPolicy.verdict(status: status, probe: probe, reachedEnd: false, failed: false)
            }
            for try await byte in bytes {
                guard lines.feed(byte) else { break }
            }
            probe = lines.finish()
            reachedEnd = !lines.capHit
        } catch {
            failed = true
            // A timeout or a drop mid-stream keeps the guide header already read.
            probe = lines.readSoFar
            // Fixed message + code only: the error's text carries the address.
            logger.info("list read failed (code \((error as NSError).code, privacy: .public))")
        }
        return LiveTvListReadPolicy.verdict(status: status, probe: probe, reachedEnd: reachedEnd, failed: failed)
    }
}
