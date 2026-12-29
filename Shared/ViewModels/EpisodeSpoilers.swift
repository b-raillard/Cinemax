import Foundation
import CinemaxKit
import JellyfinAPI

/// « Masquer les spoilers » (`SettingsKey.detailHideSpoilers`): what an episode
/// not watched yet — not started or in progress alike — must not show. Its
/// number and its title always stay. The decision is `EpisodeSpoilerRule`, the
/// Apple TV shelf's and the widgets' too.
struct EpisodeSpoilers: Equatable, Sendable {
    /// Its own photo gives way to the series' picture (`episodeStillURL`).
    let hidesPhoto: Bool
    /// « Résumé masqué », until the user reveals this one episode.
    let hidesSynopsis: Bool

    static let none = Self(hidesPhoto: false, hidesSynopsis: false)

    static func hides(type: BaseItemKind?, isPlayed: Bool, enabled: Bool) -> Bool {
        EpisodeSpoilerRule.hides(isEpisode: type == .episode, isPlayed: isPlayed, enabled: enabled)
    }

    static func make(for item: BaseItemDto, enabled: Bool, isRevealed: Bool = false) -> Self {
        guard hides(type: item.type, isPlayed: item.userData?.isPlayed ?? false, enabled: enabled) else { return .none }
        return Self(hidesPhoto: true, hidesSynopsis: !isRevealed)
    }
}

extension ImageURLBuilder {
    /// An episode's picture: its own photo, or its series' backdrop when the
    /// photo would give the plot away. `nil` for a series without one — the
    /// card's icon then, never the photo.
    func episodeStillURL(_ episode: BaseItemDto, spoilers: EpisodeSpoilers, maxWidth: Int) -> URL? {
        guard let id = episode.id else { return nil }
        guard spoilers.hidesPhoto else {
            return imageURL(itemId: id, imageType: .primary, maxWidth: maxWidth, tag: episode.primaryImageTagValue)
        }
        guard let series = episode.parentBackdropItemID, let tag = episode.parentBackdropImageTags?.first else { return nil }
        return imageURL(itemId: series, imageType: .backdrop, maxWidth: maxWidth, tag: tag)
    }
}
