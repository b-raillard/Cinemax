import Foundation

/// An in-flight Jellyfin Quick Connect request.
///
/// Quick Connect lets a user sign in without typing credentials on the device:
/// the app initiates a request, shows the `code` to the user, and the user
/// approves that code from an already-signed-in session (web dashboard or
/// another app). The `secret` is the opaque token the app polls with and
/// ultimately exchanges for a session — it must never be shown to the user.
public struct QuickConnectRequest: Sendable, Equatable {
    /// Six-character code the user types/approves on another device.
    public let code: String
    /// Opaque polling token. Secret — never surface in the UI.
    public let secret: String

    public init(code: String, secret: String) {
        self.code = code
        self.secret = secret
    }
}

/// The server's OWN web page that approves a Quick Connect code, with the code
/// filled in — what the Apple TV's QR code opens on a phone, no app needed.
///
/// jellyfin-web is hash-routed: `<server>/web/#/quickconnect?code=123456`. A
/// phone not signed in yet is sent to the login page and comes back here with
/// the code (checked on 10.10.7, 10.11.11 and 12.0, 2026-12-28).
public enum QuickConnectWebPage {
    /// `nil` when no phone could use the link: a server older than
    /// `ServerVersion.quickConnectWebPage` (or of unknown version), an address
    /// that only means something on the device dialling it, no code.
    ///
    /// The link carries the server's address and the short-lived code, nothing
    /// else: the request's `secret` is not a parameter on purpose, and whatever
    /// credentials, query or fragment `serverURL` holds are dropped.
    public static func url(code: String, serverURL: URL, version: ServerVersion?) -> URL? {
        guard !code.isEmpty, version?.supports(.quickConnectWebPage) == true,
              var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
              components.scheme == "http" || components.scheme == "https",
              let host = components.host, isReachableFromAnotherDevice(host),
              let escaped = code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        components.user = nil
        components.password = nil
        components.query = nil
        // The final slash matters: `/web` only answers a redirect to it.
        components.setEndpointPath("/web/", preservingBasePathOf: serverURL)
        components.percentEncodedFragment = "/quickconnect?code=\(escaped)"
        return components.url
    }

    /// False for loopback and « any » addresses, and for an IPv6 link-local
    /// one: it needs a zone, which names an interface of THIS device.
    private static func isReachableFromAnotherDevice(_ host: String) -> Bool {
        let name = host.lowercased()
        guard name != "localhost", !name.hasSuffix(".localhost"), name != "0.0.0.0", name != "[::]", name != "::" else {
            return false
        }
        switch LocalNetworkAddress.kind(ofLiteral: name) {
        case .loopbackIPv4, .loopbackIPv6, .linkLocalIPv6: return false
        default: return true
        }
    }
}
