import Foundation
import JellyfinAPI
import CinemaxKit

extension BaseItemDto {
    /// Resolve which item ID to use for backdrop image lookup. Episodes fall back
    /// to their parent's backdrop, then the series; everything else uses its own ID.
    var backdropItemID: String? {
        parentBackdropItemID ?? seriesID ?? id
    }

    /// Cache-busting tag for the primary (poster) image. The poster URL is
    /// otherwise identical across metadata/poster edits, so Nuke serves a stale
    /// image forever (until reinstall). Pass this as `ImageURLBuilder`'s `tag:`.
    var primaryImageTagValue: String? { imageTags?["Primary"] }

    /// Cache-busting tag for the backdrop, mirroring `backdropItemID`'s
    /// parent-first resolution (parent backdrop wins, then the item's own).
    var backdropImageTagValue: String? {
        if parentBackdropItemID != nil { return parentBackdropImageTags?.first }
        return backdropImageTags?.first
    }

    /// True only when Jellyfin reports an actual backdrop tag (own or parent's).
    /// Use this to decide between rendering a `CinemaLazyImage` backdrop vs the
    /// `BackdropFallbackView`. `backdropItemID` always returns non-nil for items
    /// with an `id`, so it can't be used as an availability check.
    var hasBackdropImage: Bool {
        if let tags = backdropImageTags, !tags.isEmpty { return true }
        if let parentTags = parentBackdropImageTags, !parentTags.isEmpty { return true }
        return false
    }

    /// Cache-busting tag for the title logo — the artwork most providers ship
    /// with the title already set in the work's own typeface.
    var logoImageTagValue: String? { imageTags?["Logo"] }

    /// True only when the server actually holds a logo. Most libraries do not,
    /// so every logo call site needs a text fallback rather than a placeholder.
    var hasLogoImage: Bool { logoImageTagValue?.isEmpty == false }

    /// "S01:E02 - Deux hommes morts" — the line the « À suivre » and
    /// « Reprendre » rails print under a series title. `nil` for anything that
    /// is not an episode, and for an episode carrying neither numbers nor a
    /// name. Single-sourced so the « En direct » row can say the same thing
    /// about what someone is watching as the rails say about what you are.
    var episodeLabel: String? {
        guard type == .episode else { return nil }
        var label = seasonEpisodeCode ?? ""
        if let name, !name.isEmpty {
            label = label.isEmpty ? name : "\(label) - \(name)"
        }
        return label.isEmpty ? nil : label
    }

    /// « S01:E02 » alone — `episodeLabel`'s code, also the opening screen's
    /// eyebrow beside the series. `nil` without both numbers.
    var seasonEpisodeCode: String? {
        guard type == .episode, let season = parentIndexNumber, let ep = indexNumber else { return nil }
        return String(format: "S%02d:E%02d", season, ep)
    }

    /// Home's hero title: an episode's is its SERIES, as on the cards —
    /// « ÉPISODE 2 » alone said nothing. Its own name without a series name.
    var heroTitle: String {
        if type == .episode, let seriesName, !seriesName.isEmpty { return seriesName }
        return name ?? ""
    }

    /// The episode part of the hero's small line: `episodeLabel`, or the code
    /// alone when `heroTitle` already prints the episode's name. `nil` for
    /// anything but an episode.
    var heroEpisodeLine: String? {
        seriesName?.isEmpty == false ? episodeLabel : seasonEpisodeCode
    }

    /// What VoiceOver says for a card of the « Reprendre » / « À suivre » rails
    /// and for the buttons of Home's hero:
    /// « Andor, saison 1, épisode 2, Deux hommes morts » for an episode, the
    /// title alone otherwise. The rails drew the series and « S01:E02 » but
    /// announced only one of the two — Next Up the series, Continue Watching
    /// the episode's bare name — and a spoken « S01:E02 » is letters and
    /// digits anyway (audit §5, lot 9). `localize` resolves the format key.
    func spokenCardLabel(localize: (String) -> String) -> String {
        guard type == .episode else { return name ?? "" }
        let series = seriesName ?? ""
        let title = name ?? ""
        if let season = parentIndexNumber, let episode = indexNumber {
            // Trimmed: a missing series or title leaves its comma behind.
            return String(format: localize("accessibility.episodeCard"), series, season, episode, title)
                .trimmingCharacters(in: CharacterSet(charactersIn: ", "))
        }
        return [series, title].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
