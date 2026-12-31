import Foundation

/// The one reading of an inbound link, whatever carried it.
///
/// Two carriers reach `AppState.handleDeepLink`:
/// - the custom scheme `cinemax://item/{id}` / `cinemax://home`, emitted by the
///   app's own extensions (widget posters, tvOS Top Shelf). Any app can
///   register the same scheme, so it is never trusted with more than
///   navigation — see the "never add a play verb" RULE;
/// - Universal Links `https://<host>/item/{id}` / `https://<host>/home`, which
///   iOS delivers only after verifying the host's `apple-app-site-association`
///   against this app's Team ID, so a link shared outside the app (Messages,
///   Handoff, Spotlight) cannot be hijacked by another app.
///
/// Both map onto the SAME two destinations, deliberately: the Universal Link
/// form is a safer carrier, not a richer one. The item id goes through
/// `AppState.isValidItemId` for both, so a malformed link is dropped before it
/// can drive a lookup with attacker-controlled path text.
///
/// The app answers to two custom schemes, read exactly alike: `cinemax://`
/// (what the extensions emit) and `jellyglass://` (the product's name). One
/// route has the custom form ONLY: `live-tv-setup/{serverId}`, the QR code of
/// the Apple TV's Live TV setup assistant (`liveTvSetupURL`). It names a server
/// by its public Jellyfin id and carries nothing else — no address, no account,
/// no token — and, like the rest, it only navigates (`LiveTvSetupLinkArrival`).
nonisolated enum DeepLinkRoute: Equatable {
    case item(id: String)
    case home
    /// The Live TV setup of that server (`serverId` in `canonicalServerId` form).
    case liveTvSetup(serverId: String)

    /// The Universal Links host the iOS entitlement names (`applinks:`). One
    /// constant on purpose: the AASA lives at that host's root, and the
    /// entitlement in `project.yml` must carry the same value.
    static let universalLinkHost = "b-raillard.github.io"

    static let customScheme = "cinemax"
    /// The product's own spelling (owner, 12/12): the QR code's scheme.
    static let productScheme = "jellyglass"
    static let liveTvSetupVerb = "live-tv-setup"

    /// A Jellyfin server id in ONE form — 32 lowercase hex digits — so two
    /// spellings of the same id compare equal; nil when it is not one
    /// (`AppState.isValidItemId`'s rule: hex or GUID, never the nil id).
    static func canonicalServerId(_ id: String?) -> String? {
        guard let id, AppState.isValidItemId(id) else { return nil }
        return id.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// The one builder of the QR code's link: the server's id, nothing else.
    /// nil without a well-formed id — then there is no code to show.
    static func liveTvSetupURL(serverId: String?) -> URL? {
        guard let id = canonicalServerId(serverId) else { return nil }
        return URL(string: "\(productScheme)://\(liveTvSetupVerb)/\(id)")
    }

    static func parse(_ url: URL, isValidItemId: (String) -> Bool) -> DeepLinkRoute? {
        // Host and path are case-folded where DNS and Apple do: the scheme and
        // host are case-insensitive, the path is not — but `item` / `home` are
        // ours, so a capitalised segment is a malformed link, not a variant.
        let scheme = url.scheme?.lowercased()
        let segments: [String]
        switch scheme {
        case customScheme, productScheme:
            // `cinemax://item/<id>` — the verb is the HOST of the custom form.
            guard let verb = url.host()?.lowercased() else { return nil }
            segments = [verb] + url.pathComponents.filter { $0 != "/" }
        case "https":
            guard url.host()?.lowercased() == universalLinkHost else { return nil }
            segments = url.pathComponents.filter { $0 != "/" }
        default:
            return nil
        }

        switch segments.count {
        case 1 where segments[0] == "home":
            return .home
        case 2 where segments[0] == "item":
            let id = segments[1]
            return isValidItemId(id) ? .item(id: id) : nil
        case 2 where segments[0] == liveTvSetupVerb && scheme != "https":
            return canonicalServerId(segments[1]).map { .liveTvSetup(serverId: $0) }
        default:
            // Extra segments, a bare `/item`, an unknown verb: dropped rather
            // than guessed at. Query and fragment are simply never read.
            return nil
        }
    }
}
