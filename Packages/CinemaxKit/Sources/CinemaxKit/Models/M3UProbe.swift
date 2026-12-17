import Foundation

/// A streaming reading of an M3U list: how many channels it holds (unique stream
/// addresses) and the guide address its header announces. Fed line by line so a
/// caller can stop early on a huge list; no I/O, no state outside the value.
///
/// The count follows Jellyfin's own parser (`M3uParser.GetChannelsAsync`, 10.11
/// and 12.x): an address makes a channel only after a `#EXTINF:` line with
/// something after the colon, and only a stream address (http, https, rtsp,
/// rtp, udp — the filter 10.11.11 and 12.x apply; 10.11.0 also took a file
/// path). Bare addresses with no `#EXTINF:` make NO channel on the server.
public struct M3UProbe: Sendable, Equatable {
    public struct Reading: Sendable, Equatable {
        /// Unique stream addresses.
        public let channelCount: Int
        /// First http(s) value of `url-tvg` / `x-tvg-url`.
        public let guideAddress: String?

        public init(channelCount: Int, guideAddress: String?) {
            self.channelCount = channelCount
            self.guideAddress = guideAddress
        }
    }

    private var fedLines = 0
    private var sawHeader = false
    private var sawInfo = false
    /// A `#EXTINF:` with text is waiting for its address (the server's `extInf`).
    private var pendingInfo = false
    private var streams = Set<String>()
    public private(set) var guideAddress: String?

    public init() {}

    /// One line of the list, without its line break. Order matters.
    public mutating func feed(_ line: String) {
        defer { fedLines += 1 }
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if fedLines == 0, text.hasPrefix("\u{FEFF}") {
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return }
        if text.hasPrefix("#") {
            if fedLines == 0, text.lowercased().hasPrefix("#extm3u") {
                sawHeader = true
                guideAddress = Self.guide(inHeader: text)
            } else if text.lowercased().hasPrefix("#extinf") {
                sawInfo = true
                // Only `#EXTINF:` arms an entry, and only with text after the
                // colon; an empty one disarms it. Other `#` lines do neither.
                if text.lowercased().hasPrefix("#extinf:") {
                    pendingInfo = !text.dropFirst(8).trimmingCharacters(in: .whitespaces).isEmpty
                }
            }
            return
        }
        guard pendingInfo else { return }
        pendingInfo = false
        if Self.isStreamAddress(text) { streams.insert(text) }
    }

    private static let streamSchemes = ["http://", "https://", "rtsp://", "rtp://", "udp://"]

    private static func isStreamAddress(_ text: String) -> Bool {
        let lower = text.lowercased()
        return streamSchemes.contains { lower.hasPrefix($0) }
    }

    /// `nil` = what was fed is not a list (no `#EXTM3U` first line and no `#EXTINF`).
    public var reading: Reading? {
        guard sawHeader || sawInfo else { return nil }
        return Reading(channelCount: streams.count, guideAddress: guideAddress)
    }

    public static func read(_ text: String) -> Reading? {
        var probe = Self()
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .forEach { probe.feed(String($0)) }
        return probe.reading
    }

    private static let guideAttributes = ["url-tvg", "x-tvg-url"]

    private static func guide(inHeader header: String) -> String? {
        for name in guideAttributes {
            guard let value = attribute(name, in: header) else { continue }
            for part in value.split(separator: ",") {
                guard case .success(let address) = LiveTvSourceAddress.validated(String(part)) else { continue }
                let lower = address.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return address }
            }
        }
        return nil
    }

    /// The value of `name="…"`, the name matched case-insensitively.
    private static func attribute(_ name: String, in header: String) -> String? {
        guard let key = header.range(of: name + "=\"", options: .caseInsensitive),
              let end = header[key.upperBound...].firstIndex(of: "\"")
        else { return nil }
        return String(header[key.upperBound..<end])
    }
}
