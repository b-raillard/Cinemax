import Foundation
import JellyfinAPI

/// One source of channels on the server — an entry of `TunerHosts` in the
/// server's `livetv` configuration. A scalars-only `Sendable` value, never the
/// SDK's `TunerHostInfo`, so the admin view model (main actor) can hold it
/// without a region transfer.
public struct LiveTvSource: Sendable, Equatable, Identifiable {
    /// What kind of source it is. `other` keeps the server's own type name,
    /// which is a product name (« satip »…), not a wire enum to translate.
    public enum Kind: Sendable, Equatable {
        case m3u
        case hdHomeRun
        case other(String)
    }

    public let id: String
    public let kind: Kind
    /// The list's address or server path (M3U), or the tuner's address (HDHomeRun).
    public let url: String
    /// `nil` when the server holds no name — the list then shows the address.
    public let friendlyName: String?
    /// How many channels the server may open at once. 0 = no limit (Jellyfin's meaning).
    public let tunerCount: Int

    public init(id: String, kind: Kind, url: String, friendlyName: String?, tunerCount: Int) {
        self.id = id
        self.kind = kind
        self.url = url
        self.friendlyName = friendlyName
        self.tunerCount = tunerCount
    }

    /// `url` as it is shown (`LiveTvSourceAddress.displayed`): never print
    /// `url` itself.
    public var displayAddress: String { LiveTvSourceAddress.displayed(url) }
    /// The row's title: the name, else the shown address.
    public var displayName: String { friendlyName ?? displayAddress }

    /// `nil` for an entry carrying no id: the removal addresses a source by id,
    /// so a row without one could never be removed.
    public init?(host: TunerHostInfo) {
        guard let id = host.id, !id.isEmpty else { return nil }
        let name = host.friendlyName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            id: id,
            kind: Self.kind(of: host.type),
            url: host.url ?? "",
            friendlyName: (name?.isEmpty ?? true) ? nil : name,
            tunerCount: max(0, host.tunerCount ?? 0)
        )
    }

    static func kind(of type: String?) -> Kind {
        switch type?.lowercased() {
        case "m3u": .m3u
        case "hdhomerun": .hdHomeRun
        default: .other(type ?? "")
        }
    }
}

/// The body of `POST /LiveTv/TunerHosts` for a new M3U list.
///
/// Every field is sent explicitly. « Read at native frame rate » is OFF and
/// hardware transcoding ON — the server's own defaults, and the configuration
/// the live player was measured on (zap ≈ 2.3 s, `docs/rules/live-tv.md`).
/// The web dashboard's form sends the reverse for a new tuner; native-rate
/// reading (ffmpeg `-re`) keeps the server from filling the first segments
/// faster than real time, so it was not copied. NOT measured either way on a
/// source added from the app.
/// No `Id`: the dashboard sends one only to UPDATE an existing source.
public enum LiveTvSourceRequest {
    public static func m3u(url: String, name: String?, tunerCount: Int) -> TunerHostInfo {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return TunerHostInfo(
            allowFmp4TranscodingContainer: false,
            allowHWTranscoding: true,
            allowStreamSharing: true,
            deviceID: nil,
            enableStreamLooping: false,
            fallbackMaxStreamingBitrate: 30_000_000,
            friendlyName: (trimmedName?.isEmpty ?? true) ? nil : trimmedName,
            isIgnoreDts: true,
            isImportFavoritesOnly: false,
            isReadAtNativeFramerate: false,
            tunerCount: max(0, tunerCount),
            type: "m3u",
            url: url,
            userAgent: nil
        )
    }
}

/// What an M3U address typed by an administrator may be: an `http(s)://`
/// address, or an absolute path ON THE SERVER — a POSIX path (`/config/…`),
/// a Windows drive path (`C:\…`) or a network share (`\\nas\…`), since the
/// server opens anything that is not `http…` as a file. Pure.
public enum LiveTvSourceAddress {
    public enum Problem: Error, Sendable, Equatable {
        /// Nothing but whitespace.
        case empty
        /// Neither an `http(s)://` address with a host nor an absolute path.
        case unsupported
    }

    /// The address as the app SHOWS it — rows, the removal dialog, VoiceOver
    /// (owner, 02/12): an M3U provider's address often carries the account in
    /// its query (`get.php?username=…&password=…`) or its user info. Display
    /// only: the stored and sent value is never this. When in doubt, hide
    /// more, never less:
    /// - an absolute server path is a FILE name and is shown whole (« ? »,
    ///   « # » and « @ » are legal there; `\\?\` is a Windows long-path prefix);
    /// - otherwise everything up to the LAST « @ » after the scheme (any
    ///   scheme, or none) is user info and becomes `•••` — a password may hold
    ///   an unencoded « / », and an « @ » in a path is hidden with it;
    /// - then everything from the first « ? » or « # » on is dropped; and if
    ///   one comes BEFORE that « @ » (a « ? » in the password, or an « @ » in
    ///   the query) nothing past the scheme can be read safely: `scheme://•••`.
    /// Credentials carried in the PATH (Xtream's `/live/user/pass/…`) are not
    /// recognised — a known limit. Never fails: a malformed string is cut the
    /// same way.
    public static func displayed(_ raw: String) -> String {
        // A scheme only when nothing before its « :// » is a path, query or
        // user-info character: a « :// » inside a query is not one.
        let schemeEnd = raw.range(of: "://")
            .flatMap { sep in raw[..<sep.lowerBound].contains { "/?#@".contains($0) } ? nil : sep.upperBound }
        // A one-letter scheme (`x://`) is not a drive path (`C:/`).
        if schemeEnd == nil, isAbsolutePath(raw) { return raw }
        let authorityStart = schemeEnd ?? raw.startIndex
        let head = String(raw[..<authorityStart])
        let rest = raw[authorityStart...]
        let cut = rest.firstIndex { $0 == "?" || $0 == "#" }
        guard let at = rest.lastIndex(of: "@") else {
            return head + String(rest[..<(cut ?? rest.endIndex)])
        }
        if let cut, cut < at { return head + "•••" }
        let tail = rest[rest.index(after: at)...]
        let tailCut = tail.firstIndex { $0 == "?" || $0 == "#" } ?? tail.endIndex
        return head + "•••@" + String(tail[..<tailCut])
    }

    /// The address to send, trimmed, or why it cannot be sent.
    public static func validated(_ raw: String) -> Result<String, Problem> {
        let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return .failure(.empty) }
        return isWebAddress(address) || isAbsolutePath(address) ? .success(address) : .failure(.unsupported)
    }

    private static func isWebAddress(_ address: String) -> Bool {
        guard let components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { return false }
        return true
    }

    private static func isAbsolutePath(_ address: String) -> Bool {
        let chars = Array(address)
        if chars.first == "/" { return chars.count > 1 && chars[1] != "/" }
        if address.hasPrefix("\\\\") { return chars.count > 2 }
        // `C:\…` or `C:/…`
        return chars.count > 3 && chars[0].isASCII && chars[0].isLetter && chars[1] == ":"
            && (chars[2] == "\\" || chars[2] == "/")
    }
}
