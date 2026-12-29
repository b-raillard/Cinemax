import SwiftUI
import CinemaxKit
import JellyfinAPI

#if os(tvOS)

// MARK: - A series' first row

/// « Épisodes »: the season's episodes in a row, the season choice on the
/// title's line. One focus section, entered on the episode to watch — so Down
/// from any action reaches the episodes, past the season pills, which are one
/// Up away.
struct MediaDetailTVEpisodes: View {
    let seasons: [BaseItemDto]
    let selectedSeasonId: String?
    let missingSeasons: MissingSection<SeerrMissingSeason>
    let slots: [MediaDetailEpisodeSlot]
    /// See `MediaDetailOpeningEpisode`.
    let openingEpisodeId: String?
    let seasonSwapCount: Int
    let onSelectSeason: (String) -> Void
    let onRequestMissingSeason: (SeerrMissingSeason) -> Void
    let onSelectOverview: (EpisodeOverviewItem) -> Void
    let stillURL: (SeerrMissingEpisode) -> URL?
    /// Opens the report of the missing episodes; nil when the account may not.
    let onReport: (() -> Void)?
    let navigation: (String) -> Neighbours
    /// `MediaDetailViewModel.navigationRevision` (see `MediaDetailEpisodeTVCard`).
    let navigationRevision: Int

    /// What the player needs to go from this episode to the ones around it.
    struct Neighbours {
        let previous: EpisodeRef?
        let next: EpisodeRef?
        let navigator: EpisodeNavigator?
    }

    @Environment(LocalizationManager.self) private var loc
    @FocusState private var focusedEpisodeId: String?
    /// Where the focus was in the row: coming back finds the same episode.
    @State private var lastEpisodeId: String?

    /// Brings a card to the page's column: the scroll view spans the content
    /// width, its cards start at `pagePadding`.
    private static let columnAnchor = UnitPoint(
        x: CinemaTVLayout.pagePadding / (CinemaTVLayout.contentWidth - CinemaTVLayout.wideCardWidth), y: 0.5)
    private static let cardSpacing: CGFloat = 30

    private var entryEpisodeId: String? {
        if let lastEpisodeId, slots.contains(where: { $0.episodeId == lastEpisodeId }) { return lastEpisodeId }
        return openingEpisodeId
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                HStack(spacing: CinemaSpacing.spacing4) {
                    Text(loc.localized("detail.episodes"))
                        .font(CinemaFont.headline(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    if seasons.count > 1 {
                        MediaDetailTVSeasonPills(
                            seasons: seasons, selectedSeasonId: selectedSeasonId, missingSeasons: missingSeasons,
                            onSelect: onSelectSeason, onRequestMissing: onRequestMissingSeason)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, CinemaTVLayout.pagePadding)

                ScrollView(.horizontal, showsIndicators: false) {
                    // Lazy: a season of several hundred episodes would hold as
                    // many decoded stills. The page's own stack is a plain one.
                    LazyHStack(alignment: .top, spacing: Self.cardSpacing) {
                        ForEach(slots) { slot in
                            card(slot).frame(width: CinemaTVLayout.wideCardWidth)
                        }
                    }
                    .padding(.horizontal, CinemaTVLayout.pagePadding)
                }
                .scrollClipDisabled()
                // On the scroll view, not on its cards: `reveal` runs as the
                // slide starts and would aim at the shifted ones.
                .listSwapSlide(trigger: seasonSwapCount)
                // From the pills, Down enters on the same card as from the
                // actions — not on whichever stands under the pill.
                .defaultFocus($focusedEpisodeId, entryEpisodeId, priority: .userInitiated)
                .focusSection()
            }
            .onAppear { reveal(proxy) }
            .onChange(of: seasonSwapCount) { _, _ in
                lastEpisodeId = nil
                reveal(proxy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: focusedEpisodeId) { _, id in
            if let id { lastEpisodeId = id }
        }
        .defaultFocus($focusedEpisodeId, entryEpisodeId, priority: .userInitiated)
        .focusSection()
    }

    /// The row opens ON its episode: a lazy row cannot hand the focus to a card
    /// it has not built.
    private func reveal(_ proxy: ScrollViewProxy) {
        guard let openingEpisodeId, let slot = slots.first(where: { $0.episodeId == openingEpisodeId }) else { return }
        proxy.scrollTo(slot.id, anchor: Self.columnAnchor)
    }

    @ViewBuilder
    private func card(_ slot: MediaDetailEpisodeSlot) -> some View {
        switch slot {
        case .owned(let episode):
            let nav = navigation(episode.id ?? "")
            MediaDetailEpisodeTVCard(
                episode: episode,
                epPrev: nav.previous, epNext: nav.next, epNavigator: nav.navigator,
                navigationRevision: navigationRevision,
                onSelectOverview: onSelectOverview,
                focus: $focusedEpisodeId
            )
            .equatable()
        case .missing(let episode):
            MediaDetailMissingEpisodeTVCard(
                episode: episode, stillURL: stillURL(episode),
                onReport: episode.isReported ? nil : onReport)
                .focused($focusedEpisodeId, equals: slot.episodeId)
        }
    }
}

private extension MediaDetailEpisodeSlot {
    /// What the row's focus is keyed on: the item id for an owned episode.
    var episodeId: String {
        switch self {
        case .owned(let episode): episode.id ?? ""
        case .missing(let episode): episode.id
        }
    }
}

// MARK: - Season pills

/// The seasons on the title's line, scrolled to the selected one; a full-width
/// focus section landing on it (user, 2026-10-25). Seerr's missing seasons come
/// after the owned ones, so nothing moves when it answers.
private struct MediaDetailTVSeasonPills: View {
    let seasons: [BaseItemDto]
    let selectedSeasonId: String?
    let missingSeasons: MissingSection<SeerrMissingSeason>
    let onSelect: (String) -> Void
    let onRequestMissing: (SeerrMissingSeason) -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @FocusState private var focusedSeasonId: String?

    private var fontSize: CGFloat { CinemaScale.pt(18) }
    /// Room for the focus ring, which the scroll view would clip — it must
    /// clip: scrolled, its pills would slide over the row's title.
    private static let ringRoom: CGFloat = 8

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: CinemaTVLayout.seasonPillSpacing) {
                    ForEach(seasons, id: \.id) { season in pill(season) }
                    if !missingSeasons.drawsNothing {
                        MediaDetailMissingSeasonPills(
                            section: missingSeasons, fontSize: fontSize, onRequest: onRequestMissing)
                            .equatable()
                    }
                }
                .padding(Self.ringRoom)
                .padding(.trailing, CinemaTVLayout.pagePadding)
            }
            .padding(-Self.ringRoom)
            .onAppear { proxy.scrollTo(selectedSeasonId, anchor: .center) }
        }
        .defaultFocus($focusedSeasonId, selectedSeasonId, priority: .userInitiated)
        .focusSection()
    }

    private func pill(_ season: BaseItemDto) -> some View {
        let isSelected = season.id == selectedSeasonId
        return Button {
            if let id = season.id { onSelect(id) }
        } label: {
            Text(season.name ?? loc.localized("detail.season"))
                .font(.system(size: fontSize, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurfaceVariant)
                .lineLimit(1)
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.vertical, CinemaTVLayout.seasonPillVerticalPadding)
                .background(isSelected ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh, in: Capsule())
        }
        .buttonStyle(SeasonTabButtonStyle(isSelected: isSelected, accent: themeManager.accent))
        .focused($focusedSeasonId, equals: season.id)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Episode card

/// An episode: its still, « 3. Titre » and its duration, and under them — past
/// the first screen — its synopsis, a control of its own opening the full text.
/// Select plays the episode; so does the remote's Play/Pause, from where it was
/// left. Equatable so unrelated parent re-renders skip the card.
struct MediaDetailEpisodeTVCard: View, Equatable {
    let episode: BaseItemDto
    let epPrev: EpisodeRef?
    let epNext: EpisodeRef?
    let epNavigator: EpisodeNavigator?
    /// `MediaDetailViewModel.navigationRevision` — stands in for the navigator
    /// in `==`, which cannot compare a closure.
    let navigationRevision: Int
    let onSelectOverview: (EpisodeOverviewItem) -> Void
    /// Not compared — the binding is the same for the life of the row.
    let focus: FocusState<String?>.Binding

    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(VideoPlayerCoordinator.self) private var coordinator
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?
    @AppStorage(SettingsKey.detailShowQualityBadges) private var showQualityBadges: Bool = SettingsKey.Default.detailShowQualityBadges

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
        }
    }

    var body: some View {
        if let id = episode.id {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                playZone(id)
                details(id)
            }
        }
    }

    private var isPlayed: Bool { episode.userData?.isPlayed ?? false }

    private var progress: Double? {
        guard let ticks = episode.userData?.playbackPositionTicks, let total = episode.runTimeTicks,
              CardPlayTargetResolver.isResumable(positionTicks: ticks), total > 0 else { return nil }
        return min(1, Double(ticks) / Double(total))
    }

    private func playZone(_ id: String) -> some View {
        PlayLink(
            itemId: id, title: episode.name ?? "",
            previousEpisode: epPrev, nextEpisode: epNext, episodeNavigator: epNavigator
        ) {
            WideCard(
                title: Self.title(number: episode.indexNumber, name: episode.name),
                imageURL: appState.imageBuilder.imageURL(
                    itemId: id, imageType: .primary, maxWidth: 800, tag: episode.primaryImageTagValue),
                progress: progress,
                subtitle: MediaDetailEpisodeMetadataLine.summary(of: episode, loc: loc),
                fallbackIcon: "play.circle",
                // Its blank last line also keeps the synopsis below the first screen.
                reservesTextLines: true
            )
            .overlay(alignment: .topTrailing) {
                if isPlayed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: CinemaScale.pt(24), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurface, CinemaColor.surface.opacity(0.85))
                        .padding(CinemaSpacing.spacing2)
                }
            }
        }
        .buttonStyle(CinemaTVCardButtonStyle())
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused(focus, equals: id)
        // The wait for the player, drawn by the card itself.
        .cardOpeningHost(id)
        .onPlayPauseCommand { playFromRemote(id) }
        .accessibilityLabel(spokenLabel)
    }

    /// The remote's Play/Pause: the rules of the posters' key
    /// (`MediaCardContextMenu`) — the resume point, one press while the player
    /// is on its way — and the call a Select makes, so the return is the same.
    private func playFromRemote(_ id: String) {
        let start: @MainActor () async -> Void = {
            coordinator.play(
                itemId: id, title: episode.name ?? "",
                startTime: CardPlayTargetResolver.resumeSeconds(
                    positionTicks: episode.userData?.playbackPositionTicks ?? 0),
                previousEpisode: epPrev, nextEpisode: epNext, episodeNavigator: epNavigator,
                using: appState)
        }
        guard let cardActions else {
            Task { await start() }
            return
        }
        cardActions.startFromRemote(itemId: id, card: id, player: coordinator) {
            await start()
            return true
        }
    }

    /// The picture's quality (a season often mixes them) and the synopsis.
    @ViewBuilder
    private func details(_ id: String) -> some View {
        let quality = showQualityBadges ? MediaQualityBadges.episodeVideoSummary(for: episode) : nil
        let overview = episode.overview.flatMap { $0.isEmpty ? nil : $0 }
        if let overview {
            Button {
                onSelectOverview(EpisodeOverviewItem(id: id, title: episode.name ?? "", overview: overview))
            } label: {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                    qualityLine(quality)
                    Text(overview)
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                    Text(loc.localized("detail.seeMore") + "...")
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(themeManager.accent)
                }
                .padding(CinemaSpacing.spacing2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(TVEpisodeZoneButtonStyle(accent: themeManager.accent))
            .padding(-CinemaSpacing.spacing2)
        } else {
            qualityLine(quality)
        }
    }

    @ViewBuilder
    private func qualityLine(_ quality: String?) -> some View {
        if let quality {
            Text(quality)
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurface)
        }
    }

    private var spokenLabel: String {
        var parts: [String] = []
        if let number = episode.indexNumber { parts.append(loc.localized("detail.episode", number)) }
        if let name = episode.name { parts.append(name) }
        if isPlayed { parts.append(loc.localized("accessibility.episode.watched")) }
        return parts.joined(separator: ", ")
    }

    /// « 3. Titre ».
    nonisolated static func title(number: Int?, name: String?) -> String {
        [number.map { "\($0)." }, name].compactMap { $0 }.joined(separator: " ")
    }
}

// MARK: - Missing episode card

/// A missing episode at its place in the row, the size of the owned cards.
/// FOCUSABLE even with nothing to do: a run of unfocusable cards leaves the
/// focus engine no way through the row. Select opens the report when the
/// account may report.
struct MediaDetailMissingEpisodeTVCard: View {
    let episode: SeerrMissingEpisode
    let stillURL: URL?
    let onReport: (() -> Void)?

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        Button { onReport?() } label: {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { MissingEpisodeLook.still(stillURL) }
                    .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                    .overlay { MissingEpisodeLook.outline(cornerRadius: CinemaRadius.large) }
                    .cinemaFocus()
                Text(MediaDetailMissingEpisodesBlock.title(episode))
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .lineLimit(1)
                Text(subtitle)
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceMuted)
                    .lineLimit(1)
            }
        }
        .buttonStyle(CinemaTVCardButtonStyle())
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .accessibilityLabel(loc.localized(
            "seerr.missing.a11y", MediaDetailMissingEpisodesBlock.title(episode), subtitle))
    }

    /// « Pas sur le serveur • 8 mai 2011 ».
    private var subtitle: String {
        let missing = loc.localized("seerr.episodes.missing.row")
        guard let date = MissingEpisodeLook.airDate(episode.airDate, locale: loc.locale) else { return missing }
        return missing + " • " + date
    }
}
#endif
