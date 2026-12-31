import Foundation

/// Domain errors surfaced by `JellyfinAPIClient`. Conforms to `LocalizedError` so that
/// `error.localizedDescription` is meaningful when surfaced in the UI.
public enum JellyfinError: LocalizedError, Sendable {
    case notConnected
    case authenticationFailed
    case playbackFailed(String)
    /// A structured HTTP 401 surfaced from a raw (non-`Get`) request path —
    /// notably the raw PlaybackInfo POST. Carrying it as its own case lets
    /// `JellyfinAPIClient.isUnauthorized` match it precisely instead of
    /// string-sniffing a `playbackFailed("… 401")` message.
    case unauthorized
    /// The server refused a self-service credential change — in practice, a
    /// wrong current password.
    ///
    /// Distinct from `.unauthorized`, which means the SESSION is invalid and
    /// feeds the expiry coordinator. Conflating the two would sign a user out
    /// for mistyping their own password.
    case invalidCredentials
    /// A record the client holds is missing the id an operation addresses it
    /// by — a playlist entry with no `playlistItemID`, say. Refusing beats
    /// acting on the wrong occurrence.
    case malformedRecord
    /// The item (or, for an episode, its series) is above the Privacy &
    /// Security age cap. Raised by `getPlaybackInfo` BEFORE any stream is
    /// negotiated, so every playback path — a Home rail card, a context menu,
    /// the next episode, a retry — is refused the same way the fiche refuses.
    case contentRestricted
    /// The server could not read the channel list it was asked to add (a
    /// missing file answers 404, an unreachable address 500 — measured on
    /// 10.11): it reads the list DURING `POST /LiveTv/TunerHosts` and saves
    /// nothing when that fails.
    case liveTvSourceUnreadable
    /// The server could not read the programme guide it was asked to add: a
    /// missing file answers 404 to the add itself (`validateListings`), an
    /// unreachable address is SAVED and only its channel read answers 500
    /// (measured on 10.11) — the app then removes the guide it just added.
    case liveTvGuideUnreadable
    /// HTTP 403 on an action the account has no right to (subtitle search).
    /// The session itself is fine, unlike `.unauthorized`.
    case forbidden

    public var errorDescription: String? {
        switch self {
        case .notConnected:            "Not connected to a server"
        case .authenticationFailed:    "Authentication failed"
        case .playbackFailed(let reason): "Playback failed: \(reason)"
        case .unauthorized:            "Session expired"
        case .invalidCredentials:      "The current password is incorrect"
        case .malformedRecord:         "This entry is missing the identifier the server needs"
        case .contentRestricted:       "This title is above the age limit set on this device"
        case .liveTvSourceUnreadable:  "The server could not read this channel list"
        case .liveTvGuideUnreadable:   "The server could not read this programme guide"
        case .forbidden:               "This account is not allowed to do this"
        }
    }
}
