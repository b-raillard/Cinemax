import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - Shared episode resume point

/// Where an episode card says the episode was left — its progress bar — and
/// where a press on it opens: one reading, so the two cannot disagree.
struct MediaDetailEpisodeResume: Equatable {
    /// `nil` = from the beginning.
    let startSeconds: Double?
    let progress: Double?

    init(_ episode: BaseItemDto) {
        let ticks = episode.userData?.playbackPositionTicks ?? 0
        startSeconds = CardPlayTargetResolver.resumeSeconds(positionTicks: ticks)
        if startSeconds != nil, let total = episode.runTimeTicks, total > 0 {
            progress = min(1, Double(ticks) / Double(total))
        } else {
            progress = nil
        }
    }
}

// MARK: - Shared Episode Metadata Line

/// Small secondary-text line under an episode title combining "X min remaining"
/// (or runtime) with the air date. Renders nothing when no field is available.
/// iOS draws it under its episode card; the tvOS card prints `summary(of:)`, so
/// both surfaces carry the same copy.
struct MediaDetailEpisodeMetadataLine: View {
    let episode: BaseItemDto
    @Environment(LocalizationManager.self) private var loc
    @AppStorage(SettingsKey.detailShowQualityBadges) private var showQualityBadges: Bool = SettingsKey.Default.detailShowQualityBadges

    /// « 6 min restantes • 8 mai 2011 », or the runtime when it is not in progress.
    @MainActor
    static func summary(of episode: BaseItemDto, loc: LocalizationManager) -> String? {
        let runtimeText: String? = {
            // Prefer "X remaining" while in-progress (a rewatch included — see
            // `CardPlayTargetResolver.isResumable`), otherwise total runtime.
            if let position = episode.userData?.playbackPositionTicks,
               let total = episode.runTimeTicks,
               CardPlayTargetResolver.isResumable(positionTicks: position), total > position {
                let remainingMinutes = (total - position).jellyfinMinutes
                if remainingMinutes <= 0 { return nil }
                return loc.remainingTime(minutes: remainingMinutes)
            }
            if let runtime = episode.runTimeTicks, runtime > 0 {
                return loc.localized("detail.runtime.min", runtime.jellyfinMinutes)
            }
            return nil
        }()

        let dateText: String? = episode.premiereDate.map {
            $0.formatted(.dateTime.month(.abbreviated).day().year().locale(loc.locale))
        }

        let parts: [String] = [runtimeText, dateText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var body: some View {
        if let summary = Self.summary(of: episode, loc: loc) {
            Text(summary)
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .rollingNumber(episode.userData?.playbackPositionTicks)
        }

        // The episode's picture (« 4K · Dolby Vision »), on its own line: a
        // season often mixes qualities, and the row under Play only describes
        // the next episode. Same setting as the badges it complements.
        if showQualityBadges, let quality = MediaQualityBadges.episodeVideoSummary(for: episode) {
            Text(quality)
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurface)
        }
    }
}
