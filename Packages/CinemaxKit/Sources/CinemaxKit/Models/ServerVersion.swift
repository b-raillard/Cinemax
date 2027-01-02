import Foundation

/// A parsed Jellyfin server version, ordered numerically.
///
/// Exists because feature gating had no home: `ServerInfo.version` was stored
/// but never *read* to decide anything, so the one version-dependent call in
/// the app (`getCollections`' 12.0 reverse lookup) probed the new endpoint on
/// every server and ate a 404 round-trip on older ones. Anything that depends
/// on a server capability should ask this type instead.
///
/// String comparison is not an option — `"10.9" > "10.10"` lexicographically —
/// so every component is compared as an integer.
public struct ServerVersion: Sendable, Equatable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let build: Int

    public init(_ major: Int, _ minor: Int = 0, _ patch: Int = 0, _ build: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.build = build
    }

    /// Parses a version reported by `/System/Info/Public`. Accepts the 2-to-4
    /// component forms Jellyfin emits (`10.10`, `10.10.7`, `10.8.13.0`), an
    /// optional `v` prefix, and any pre-release / build suffix (`10.11.0-rc1`),
    /// which is truncated rather than rejected — a release candidate carries the
    /// capabilities of its release, and refusing to parse it would silently
    /// disable every gated feature for testers.
    ///
    /// Returns `nil` only when no leading integer can be read at all, so callers
    /// can treat `nil` as "unknown server" and stay on the conservative path.
    public init?(_ raw: String) {
        var text = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.first == "v" || text.first == "V" { text = text.dropFirst() }
        // Stop at the first character that is neither a digit nor a separator,
        // which drops `-rc1` / `+build` suffixes without special-casing them.
        let core = text.prefix { $0.isNumber || $0 == "." }

        var values: [Int] = []
        for component in core.split(separator: ".", omittingEmptySubsequences: false) {
            // Break rather than fail: a trailing empty component (left behind by
            // a stripped suffix, e.g. `10.10.` from `10.10.beta`) must not throw
            // away the components already read.
            guard values.count < 4, let value = Int(component) else { break }
            values.append(value)
        }

        guard let major = values.first else { return nil }
        self.major = major
        self.minor = values.count > 1 ? values[1] : 0
        self.patch = values.count > 2 ? values[2] : 0
        self.build = values.count > 3 ? values[3] : 0
    }

    public static func < (lhs: ServerVersion, rhs: ServerVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch, lhs.build) < (rhs.major, rhs.minor, rhs.patch, rhs.build)
    }

    public var description: String { "\(major).\(minor).\(patch).\(build)" }
}

// MARK: - Capability thresholds

public extension ServerVersion {
    /// Minimum server version exposing `GET /UserItems/{id}/UserData`, the
    /// lightweight per-item userData read used instead of re-fetching a whole
    /// `BaseItemDto` after playback.
    static let itemUserDataEndpoint = ServerVersion(10, 10)

    /// Minimum server version exposing `GET /MediaSegments/{itemId}`, the route
    /// behind Skip Intro / Skip Credits. It shipped in 10.10 along with the
    /// media-segments subsystem; a 10.9 server has no such route and answers
    /// 404 for every item, i.e. one failed request plus one log line per
    /// playback. Gated rather than left to degrade: the caller's own answer for
    /// "this item has no segments" is an empty list, so refusing to ask is
    /// byte-identical to the 404's outcome and costs nothing.
    static let mediaSegments = ServerVersion(10, 10)

    /// Minimum server version exposing `GET /Items/{id}/Collections`, the
    /// reverse lookup behind the "Included In" feature (jellyfin#15516). It
    /// shipped in 12.0 — the release that follows 10.11; there is no 10.12 —
    /// so a `10.x` server answers 404 and must take the TMDb-id fallback in
    /// `getCollections` without a round-trip.
    static let collectionsReverseLookup = ServerVersion(12, 0, 0)

    /// Minimum server version on which `GET /Items?includeItemTypes=BoxSet&
    /// parentId=<library>` returns the collections whose MEMBERS live in that
    /// library (the server resolves it through `linkedChildAncestorIds`,
    /// 12.0). On 10.x the same query silently DROPS `parentId` for BoxSets
    /// and answers with every collection on the server — so below this
    /// version the library-scoped query must not be issued at all: it would
    /// not degrade, it would put the whole catalogue's collections under
    /// every library, including a series library that holds none.
    static let libraryScopedCollections = ServerVersion(12, 0, 0)

    /// First server version on which `NetworkConfiguration.enableUPnP` is
    /// DEAD: 12.0 marks it `[Obsolete("No longer supported")]` and forwards no
    /// port, so the admin toggle is a control that silently does nothing there.
    /// A threshold read the other way round from the rest of this list — the
    /// feature exists BELOW it — so its gate is `version < upnpPortForwarding`
    /// on a KNOWN version, and an unknown version hides the row (the usual
    /// "unknown means unsupported" discipline, which here means "don't offer a
    /// switch we can't promise does anything").
    static let upnpPortForwarding = ServerVersion(12, 0, 0)

    /// First server whose web client has a `#/quickconnect` page that reads
    /// `?code=` and returns to it after a sign-in (jellyfin-web v10.9.0). 10.8
    /// has another address and ignores the code, so no link is offered there.
    static let quickConnectWebPage = ServerVersion(10, 9)

    /// First server that filters `/Items` by audio and subtitle language and
    /// lists a library's languages in `/Items/Filters2`. Below it both
    /// parameters are IGNORED — every title comes back — so the filter must
    /// not be offered, and the list is not asked for.
    static let mediaLanguageFilters = ServerVersion(12, 0, 0)

    /// First server whose `is4K` looks inside a folder: a series answers for
    /// its episodes. Before, only the title's own width is tested, and a series
    /// has none.
    static let seriesResolutionFilter = ServerVersion(12, 0, 0)

    /// First server that lets go of a device whose connection fell silent —
    /// switched off, out of the network — a minute after. Before, its session
    /// says « controllable » for as long as the server runs.
    static let dropsLostConnections = ServerVersion(12, 0, 0)

    /// Whether this server is at least `required`. Reads better at call sites
    /// than a bare `>=` against a constant whose meaning isn't obvious.
    func supports(_ required: ServerVersion) -> Bool { self >= required }
}
