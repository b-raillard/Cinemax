import Foundation
import OSLog
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "LiveTvListReader")

/// What the device learned by reading a channel list itself. Advisory: the
/// server stays the judge, so every uncertain outcome is `.serverWillCheck`.
enum LiveTvListVerdict: Sendable, Equatable {
    /// Read to its end.
    case read(channels: Int, guideAddress: String?)
    /// The device cannot settle it (server path, refusal, network, cap hit).
    case serverWillCheck(guideAddress: String?)
    /// Read to its end, and it is not a list.
    case notAList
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
        guard let reading = probe.reading else { return .notAList }
        return .read(channels: reading.channelCount, guideAddress: reading.guideAddress)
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
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.timeoutInterval = LiveTvListReadPolicy.timeout

        var probe = M3UProbe()
        var status: Int?
        var reachedEnd = false
        var failed = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            status = (response as? HTTPURLResponse)?.statusCode
            if let status, !(200...299).contains(status) {
                return LiveTvListReadPolicy.verdict(status: status, probe: probe, reachedEnd: false, failed: false)
            }
            var count = 0
            reachedEnd = true
            for try await line in bytes.lines {
                count += line.utf8.count + 1
                if count > LiveTvListReadPolicy.byteCap {
                    reachedEnd = false
                    break
                }
                probe.feed(line)
            }
        } catch {
            failed = true
            // Fixed message + code only: the error's text carries the address.
            logger.info("list read failed (code \((error as NSError).code, privacy: .public))")
        }
        return LiveTvListReadPolicy.verdict(status: status, probe: probe, reachedEnd: reachedEnd, failed: failed)
    }
}
