import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - iOS Episode Card

#if os(iOS)

/// iOS episode card used in the season's horizontal episode carousel.
/// Equatable so re-renders triggered by unrelated parent state (e.g.
/// season switching, similar-items load) skip this card when its episode
/// payload hasn't changed.
struct MediaDetailEpisodeCard: View, Equatable {
    let episode: BaseItemDto
    let epPrev: EpisodeRef?
    let epNext: EpisodeRef?
    let epNavigator: EpisodeNavigator?
    /// `MediaDetailViewModel.navigationRevision` — stands in for the navigator
    /// in `==`, which cannot compare a closure.
    let navigationRevision: Int
    let episodeTitleFontSize: CGFloat
    let spoilers: EpisodeSpoilers
    let marks: CardEpisodeMarks
    let onSelectOverview: (EpisodeOverviewItem) -> Void
    let onRevealSynopsis: (String) -> Void
    let onToggleWatched: (BaseItemDto) -> Void

    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

    // Equatable ignores the navigator + onSelect closures — same prev/next id
    // and same payload should short-circuit re-render.
    //
    // `MainActor.assumeIsolated` because SwiftUI's view diff calls `==` on the
    // main actor; without it, reading the non-Sendable `BaseItemDto` payload
    // from a `nonisolated` context emits warnings.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.episode.id == rhs.episode.id
                && lhs.episode.name == rhs.episode.name
                && lhs.episode.overview == rhs.episode.overview
                && lhs.episode.indexNumber == rhs.episode.indexNumber
                && lhs.episode.runTimeTicks == rhs.episode.runTimeTicks
                && lhs.episode.userData?.playbackPositionTicks == rhs.episode.userData?.playbackPositionTicks
                && lhs.episode.userData?.isPlayed == rhs.episode.userData?.isPlayed
                && lhs.episode.premiereDate == rhs.episode.premiereDate
                && lhs.epPrev?.id == rhs.epPrev?.id
                && lhs.epNext?.id == rhs.epNext?.id
                && lhs.navigationRevision == rhs.navigationRevision
                && lhs.episodeTitleFontSize == rhs.episodeTitleFontSize
                && lhs.spoilers == rhs.spoilers
        }
    }

    var body: some View {
        // A fixed-width card in a horizontal carousel — layout-bound, see
        // `CinemaDynamicType`. The full synopsis is one tap away in
        // `EpisodeOverviewSheet`, which scales all the way up.
        cardBody.layoutBoundDynamicType()
    }

    @ViewBuilder
    private var cardBody: some View {
        if let id = episode.id {
            let overview = episode.overview.flatMap { $0.isEmpty ? nil : $0 }
            let isPlayed = episode.userData?.isPlayed ?? false
            // VoiceOver label for the play zone — episode number + title, with
            // the watched state appended when played.
            let playAccessibility: String = {
                var parts: [String] = []
                if let num = episode.indexNumber { parts.append(loc.localized("detail.episode", num)) }
                if let name = episode.name { parts.append(name) }
                if isPlayed { parts.append(loc.localized("accessibility.episode.watched")) }
                return parts.joined(separator: ", ")
            }()
            let resume = MediaDetailEpisodeResume(episode)
            let stillURL = appState.imageBuilder.episodeStillURL(episode, spoilers: spoilers, maxWidth: 600)

            VStack(alignment: .leading, spacing: 8) {
                // Image + overlays
                PlayLink(
                    itemId: id, title: episode.name ?? "", startTime: resume.startSeconds,
                    previousEpisode: epPrev, nextEpisode: epNext,
                    episodeNavigator: epNavigator
                ) {
                    Color.clear
                        .aspectRatio(16/9, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            CinemaLazyImage(url: stillURL, fallbackIcon: "play.circle")
                                // One loader per address — see the RULE in `docs/rules/media-detail.md`.
                                .id(stillURL)
                        }
                        .overlay(alignment: .bottom) {
                            if let p = resume.progress {
                                ProgressBarView(progress: p, height: 3, trackColor: CinemaColor.onSurface.opacity(0.25))
                                    .padding(.horizontal, 6).padding(.bottom, 6)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if isPlayed {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: CinemaScale.pt(28), weight: .semibold))
                                    .foregroundStyle(CinemaColor.onSurface, CinemaColor.surface.opacity(0.85))
                                    .padding(10)
                                    .accessibilityHidden(true)
                            }
                        }
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.medium))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playAccessibility)
                .mediaCardContextMenu(
                    item: episode, artwork: .wideURL(stillURL),
                    navigation: CardPlaybackNavigation(previous: epPrev, next: epNext, navigator: epNavigator),
                    episode: marks
                )

                // Info below image
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: CinemaSpacing.spacing2) {
                        if let num = episode.indexNumber {
                            Text(loc.localized("detail.episode", num))
                                .font(CinemaFont.label(.medium))
                                .foregroundStyle(CinemaColor.onSurfaceVariant)
                        }
                        Spacer(minLength: 0)
                        Button {
                            onToggleWatched(episode)
                        } label: {
                            Image(systemName: isPlayed ? "checkmark.circle.fill" : "checkmark.circle")
                                .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                                .foregroundStyle(isPlayed ? themeManager.accent : CinemaColor.onSurfaceVariant)
                                // The symbol alone made it « Selected », watched or not.
                                .accessibilityHidden(true)
                        }
                        .buttonStyle(.plain)
                        .sensoryFeedback(.selection, trigger: isPlayed)
                        .accessibilityLabel(loc.localized(isPlayed ? "detail.watched.remove" : "detail.watched.add"))
                    }
                    Text(episode.name ?? "")
                        .font(.system(size: episodeTitleFontSize, weight: .bold))
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(2)

                    MediaDetailEpisodeMetadataLine(episode: episode)

                    if overview != nil, spoilers.hidesSynopsis {
                        HiddenSynopsis(font: CinemaFont.dynamicBodyLayoutBound) { onRevealSynopsis(id) }
                            .padding(.top, 2)
                    } else if let ov = overview {
                        Text(ov)
                            .font(CinemaFont.dynamicBodyLayoutBound)
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .lineLimit(3)
                            .padding(.top, 2)
                        Button {
                            onSelectOverview(EpisodeOverviewItem(id: id, title: episode.name ?? "", overview: ov))
                        } label: {
                            Text(loc.localized("detail.seeMore"))
                                .font(CinemaFont.label(.medium))
                                .foregroundStyle(themeManager.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

#endif
