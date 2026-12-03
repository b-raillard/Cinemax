import Foundation
import CinemaxKit

/// Which audio track the VLC engine should open a media on.
///
/// Jellyfin hands us a default (`MediaSourceInfo.defaultAudioStreamIndex`),
/// derived from the file's own `IsDefault` flag and the account's audio-language
/// preference. This policy can steer the default away from codecs listed in
/// `silentCodecs` — a list that is EMPTY since 2026-11-30.
///
/// History: libVLC on Apple played TrueHD silent, and applying the server's
/// default verbatim opened « Hunger Games : La Révolte - partie 2 » on its
/// English TrueHD Atmos track while a working French DTS-HD track sat next to
/// it (measured 2026-08-31), so `truehd` / `mlp` were refused as the default.
/// Since 2026-11-30 a TrueHD track is audible — the engine plays it at
/// 48001/48000 so `scaletempo` regroups its 40-frame blocks
/// (`TrueHDTempoPolicy`) — and the owner made it an ordinary track again,
/// eligible as the default through the language cascade (`TrackDefaultsPolicy`).
/// With the account not yet loaded the cascade keeps the server's pick, which
/// can now be a TrueHD track where this policy used to replace it.
/// The mechanism stays, empty, for a codec that would ever again be known to
/// play silent.
///
/// Pure and unit-tested (`AudioTrackPolicyTests`), like `SeekCoalescer` and
/// `PlaybackEndPolicy` — the presenter keeps ownership of the engine call.
enum AudioTrackPolicy {

    /// Codecs known to play SILENT on this engine, never chosen as the default
    /// while another track exists. Empty: TrueHD / MLP left it on 2026-11-30
    /// when they became audible (`TrueHDTempoPolicy`).
    ///
    /// Deliberately **not** a general "codecs we dislike" list: only a codec
    /// that cannot produce sound belongs here. DTS-HD, EAC3 and AC3 decode fine
    /// and must never be added.
    /// With the set empty, `isAudible` is always true and the replacement code
    /// below never runs (kept, untested — delete it next time this file moves).
    static let silentCodecs: Set<String> = []

    /// A track we have no reason to believe is silent. An unknown or absent
    /// codec counts as audible: the server not reporting one is not evidence of
    /// a problem, and refusing on that basis would break ordinary files.
    static func isAudible(_ track: MediaTrackInfo) -> Bool {
        guard let codec = track.codec?.trimmingCharacters(in: .whitespaces).lowercased(),
              !codec.isEmpty else { return true }
        return !silentCodecs.contains(codec)
    }

    /// The ordinal-within-type to hand the engine, or `nil` to leave the
    /// engine's own pick alone (the server named no default, or named one this
    /// media source doesn't contain — both were already no-ops before).
    ///
    /// When the server's default is silent, the replacement **keeps the
    /// language** where it can: on an English-TrueHD + English-AC3 + French-AC3
    /// file, dropping to "the first audible track" would switch the user's
    /// language as a side effect of a codec problem. Only when no audible track
    /// shares the language does it fall through to the first audible one — which
    /// is the case in the report above, where French DTS-HD is the only
    /// alternative and is exactly what the user wanted.
    ///
    /// A source whose tracks are *all* silent keeps the server's choice: there
    /// is nothing better to offer, and second-guessing it would only make the
    /// selection differ from what every other client shows.
    static func defaultOrdinal(tracks: [MediaTrackInfo], serverDefaultId: Int?) -> Int? {
        guard let serverDefaultId,
              let serverOrdinal = tracks.firstIndex(where: { $0.id == serverDefaultId })
        else { return nil }

        if isAudible(tracks[serverOrdinal]) { return serverOrdinal }
        return audibleReplacementOrdinal(for: serverOrdinal, in: tracks) ?? serverOrdinal
    }

    /// The audible track to offer in place of the one at `ordinal`, or `nil`
    /// when the source carries no other audible track. Keeps the language
    /// where an audible track shares it, else falls through to the first
    /// audible one.
    ///
    /// Shared by `defaultOrdinal` and `TrackDefaultsPolicy`'s file-default step,
    /// so both steer the default away from the same track the same way.
    static func audibleReplacementOrdinal(for ordinal: Int, in tracks: [MediaTrackInfo]) -> Int? {
        guard tracks.indices.contains(ordinal) else { return nil }
        if let wanted = normalized(tracks[ordinal].language),
           let sameLanguage = tracks.indices.first(where: {
               $0 != ordinal && isAudible(tracks[$0]) && normalized(tracks[$0].language) == wanted
           }) {
            return sameLanguage
        }
        return tracks.indices.first(where: { $0 != ordinal && isAudible(tracks[$0]) })
    }

    /// Primary subtag, lowercased — servers report `fre`, `fr`, `fr-FR` for the
    /// same thing. Same normalization as `RemoteImageCatalog`.
    static func normalized(_ code: String?) -> String? {
        guard let code else { return nil }
        let primary = code.split(separator: "-").first.map(String.init) ?? code
        let trimmed = primary.trimmingCharacters(in: .whitespaces).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}
