import Foundation
import CinemaxKit

// MARK: - Stream URLs (pure)

extension VLCStreamPresenter {
    /// libVLC can't reliably inject arbitrary HTTP headers across versions, so
    /// when a URL libVLC opens must carry the account token, it rides Jellyfin's
    /// `ApiKey` query param instead of the `Authorization: MediaBrowser Token=…`
    /// header AVURLAsset uses. Stream opens decide THAT through `streamURL`.
    ///
    /// `ApiKey`, never `api_key`: the latter is a legacy spelling that Jellyfin
    /// 12.0 rejects by default (`EnableLegacyAuthorization = false`), while
    /// `ApiKey` is read unconditionally on every server since 10.8. It is also
    /// the spelling the server itself appends to every `TranscodingUrl`, hence
    /// the case-insensitive presence test — comparing against `api_key` alone
    /// sent the forced-transcode URL out with the token under both names.
    nonisolated static func authedURL(_ url: URL, token: String?) -> URL {
        guard let token, !token.isEmpty, !carriesApiKey(url),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "ApiKey", value: token))
        comps.queryItems = items
        return comps.url ?? url
    }

    /// Whether `url` already names a token in its query, under either spelling.
    nonisolated static func carriesApiKey(_ url: URL) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.contains { item in
            let name = item.name.lowercased()
            return name == "apikey" || name == "api_key"
        }
    }

    /// Whether the stream `target` is on a host:port whose (self-signed)
    /// certificate the user pinned. libVLC has no per-connection trust hook,
    /// so such a stream opened DIRECT always fails; the loopback proxy's
    /// URLSession honours `ServerTrustDelegate`. Only an `https` target can
    /// carry a pin. Pure, so the decision is testable (`VLCPinnedHostProxyTests`).
    nonisolated static func targetIsPinned(_ target: URL, isPinned: (String) -> Bool) -> Bool {
        guard target.scheme?.lowercased() == "https",
              let key = ServerCertificateTrust.trustKey(for: target) else { return false }
        return isPinned(key)
    }

    /// The URL a stream open hands on — to libVLC directly, or to the loopback
    /// proxy as its origin target. The ONE place that decides whether the
    /// account token rides the query string (#184):
    ///
    /// | route  | first open        | retry after a failure |
    /// |--------|-------------------|-----------------------|
    /// | direct | no token          | `ApiKey`              |
    /// | proxy  | no token (header) | no token (header)     |
    ///
    /// - DirectPlay `/Videos/{id}/stream` carries no `[Authorize]` on any server
    ///   the app supports (`VideosController`, 10.9 → 12.0; streamed anonymously
    ///   on 10.11.11), so the token there did nothing but land in reverse-proxy
    ///   and CDN access logs.
    /// - A DIRECT retry puts it back, so a future server that adds `[Authorize]`
    ///   to that route costs one failed attempt, never a dead playback.
    /// - Through the proxy the token never needs to be in the URL: the proxy
    ///   sends it to the origin as an `Authorization` header, retry included.
    /// - A forced-transcode `TranscodingUrl` arrives with the server's OWN
    ///   `ApiKey` (and `authToken == nil`): untouched on every row, never doubled.
    nonisolated static func streamURL(_ url: URL, token: String?, isRetry: Bool, viaProxy: Bool) -> URL {
        guard isRetry, !viaProxy else { return url }
        return authedURL(url, token: token)
    }
}
