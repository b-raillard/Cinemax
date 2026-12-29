import SwiftUI
import CinemaxKit
import JellyfinAPI

#if os(iOS)
/// Full-bleed hero block at the top of the library browse view. The Apple TV
/// draws `LibraryTVHero` instead.
struct LibraryHeroSection: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.horizontalSizeClass) private var sizeClass

    let item: BaseItemDto
    let itemType: BaseItemKind
    /// The resolved episode + its navigation, for a series hero.
    ///
    /// Without it the player receives no `episodeNavigator`, and
    /// `handlePlaybackEnded` dismisses silently instead of showing the
    /// end-of-series card — this hero was the ONE surface missing that
    /// plumbing (Home, the detail screen and the card menus all thread it),
    /// which is why the card appeared everywhere except here. `nil` for movie
    /// heroes and while the probe is still in flight; the hero then behaves
    /// exactly as before.
    var heroPlay: MediaLibraryViewModel.HeroPlay?
    /// The iPad's hero, from the top edge of the screen (`TabletHero`), with
    /// « Tout afficher » on its right.
    var tablet: TabletLayout?
    var onShowAll: () -> Void = {}

    var body: some View {
        // Layout-bound — see `CinemaDynamicType`.
        Group {
            if let tablet {
                tabletHero(tablet)
            } else {
                heroBody
            }
        }
        .layoutBoundDynamicType()
    }

    private func tabletHero(_ layout: TabletLayout) -> some View {
        TabletHero(
            title: item.name ?? "", logoURL: item.titleLogo?.url(appState.imageBuilder), backdropURL: backdropURL,
            overview: item.overview, height: layout.libraryHeroHeight(textScale: themeManager.uiScale), layout: layout,
            logoHeight: 82, bottomPadding: 26
        ) {
            EmptyView()
        } meta: {
            HStack(spacing: 8) {
                if let rating = item.officialRating {
                    RatingBadge(rating: rating)
                }
                heroMetadataText
            }
        } stateLine: {
            EmptyView()
        } buttons: {
            if let id = item.id {
                heroActionButtons(id: id)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            LibraryShowAllButton(showsLabel: layout.labelsShowAll, action: onShowAll)
                .environment(\.colorScheme, .dark)
                .padding(.trailing, heroPadding)
                .padding(.bottom, 26)
        }
    }

    @ViewBuilder
    private var heroBody: some View {
        // A `Color.clear` sizing driver pinned to `heroHeight`, with backdrop, gradient,
        // and content all layered as overlays. Overlays CANNOT grow the parent, so the
        // hero is guaranteed to be exactly `heroHeight` tall regardless of what the
        // backdrop image or the content VStack try to do. `.clipped()` then bounds the
        // overlays visually. Earlier ZStack-based attempts let the CinemaLazyImage's
        // natural size leak through in iPad landscape, pushing the action buttons
        // outside the visible hero bounds.
        Color.clear
            .frame(maxWidth: .infinity)
            // iPad hardening: clamp to ~60% of the scroll viewport so short
            // Stage Manager / Split View windows keep content below the hero
            // reachable. Full-screen devices resolve to `heroHeight`.
            .containerRelativeFrame(.vertical) { length, _ in
                min(heroHeight, length * 0.62)
            }
            .overlay {
                Group {
                    if let url = backdropURL {
                        HeroBackdropImage(url: url)
                        .accessibilityHidden(true)
                    } else {
                        BackdropFallbackView()
                    }
                }
                .heroBackdropBleed(clearInLightMode: true)
            }
            // The season's frost on the image's edges, under the text.
            .overlay { SeasonalHeroFrost() }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: heroContentSpacing) {
                    HStack(spacing: 8) {
                        if let rating = item.officialRating {
                            RatingBadge(rating: rating)
                        }
                        heroMetadataText
                    }
                    .heroMetaStyle()

                    Text(item.name ?? "")

                        .heroTitleStyle(size: heroTitleSize, uppercase: true)
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(2)

                    if let id = item.id {
                        heroActionButtons(id: id)
                    }
                }
                .padding(.horizontal, heroPadding)
                .padding(.bottom, heroPadding + CinemaSpacing.spacing6)
                // Filled and clipped to the hero: the driver no longer clips —
                // the backdrop clips itself, wider than it (`heroBackdropBleed`).
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .clipped()
                .heroAdaptiveText(backdropURL: backdropURL)
            }
    }

    /// The hero's backdrop, or nil for the fallback — the one URL both the
    /// image and its text's tone (`heroAdaptiveText`) read.
    private var backdropURL: URL? {
        item.libraryHeroBackdropURL(appState.imageBuilder)
    }

    @ViewBuilder
    private func heroActionButtons(id: String) -> some View {
        HStack(spacing: heroButtonSpacing) {
            PlayLink(
                // A series hero plays its resolved next-up EPISODE, so the
                // navigator and the media describe the same thing. Falls back
                // to the item itself (movies, or a probe that found nothing).
                itemId: heroPlay?.itemId ?? id,
                title: heroPlay?.title ?? item.name ?? "",
                startTime: heroPlay?.startSeconds,
                previousEpisode: heroPlay?.previous,
                nextEpisode: heroPlay?.next,
                episodeNavigator: heroPlay?.navigator
            ) {
                HStack(spacing: CinemaSpacing.spacing2) {
                    Text(loc.localized("action.play"))
                        .font(.system(size: heroButtonFontSize, weight: .bold))
                    Image(systemName: "play.fill")
                        .font(.system(size: heroButtonFontSize - 2, weight: .bold))
                }
                .foregroundStyle(themeManager.onAccentContainer)
                .frame(maxWidth: .infinity)
                .padding(.vertical, heroButtonVerticalPadding)
                .padding(.horizontal, CinemaSpacing.spacing4)
                .background(themeManager.accentContainer)
                .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
            }
            .buttonStyle(.plain)
            .frame(width: heroButtonWidth)
            .accessibilityLabel(String(format: loc.localized("accessibility.playItem"), item.name ?? ""))

            NavigationLink {
                DeferredView {
                    MediaDetailScreen(itemId: id, itemType: itemType)
                }
            } label: {
                HStack(spacing: CinemaSpacing.spacing2) {
                    Text(loc.localized("action.moreInfo"))
                        .font(.system(size: heroButtonFontSize, weight: .bold))
                        .lineLimit(1)
                    Image(systemName: "info.circle")
                        .font(.system(size: heroButtonFontSize - 2, weight: .bold))
                }
                .foregroundStyle(CinemaColor.onSurface)
                .padding(.vertical, heroButtonVerticalPadding)
                .padding(.horizontal, CinemaSpacing.spacing4)
                .heroSecondaryButtonBackground()
            }
            .buttonStyle(.plain)
            // Intrinsic width, like Home's hero: the two heroes are neighbouring
            // tabs and this one drew a 240 + 240 pair where Home draws 220 +
            // natural.
            .fixedSize()
            .accessibilityLabel(String(format: loc.localized("accessibility.moreInfoAbout"), item.name ?? ""))
        }
    }

    private var heroMetadataText: some View {
        Text(item.libraryHeroMetadata(itemType, loc))
            .font(.system(size: metadataFontSize, weight: .medium))
    }

    // MARK: - Adaptive Sizing

    private var heroHeight: CGFloat {
        AdaptiveLayout.heroHeight(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
    }

    private var heroTitleSize: CGFloat {
        CinemaScale.pt(20)
    }

    private var heroPadding: CGFloat {
        // The page column of the rails and grid below (`ContentRow`).
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
    }

    private var heroContentSpacing: CGFloat {
        10
    }

    private var heroButtonWidth: CGFloat {
        160
    }

    private var heroButtonFontSize: CGFloat {
        CinemaScale.pt(16)
    }

    private var heroButtonVerticalPadding: CGFloat {
        CinemaSpacing.spacing2
    }

    private var heroButtonSpacing: CGFloat {
        12
    }

    private var metadataFontSize: CGFloat {
        CinemaScale.pt(13)
    }
}
#endif

extension BaseItemDto {
    /// The library hero's backdrop, or nil for the fallback.
    @MainActor
    func libraryHeroBackdropURL(_ builder: ImageURLBuilder) -> URL? {
        guard hasBackdropImage, let id else { return nil }
        return builder.imageURL(itemId: id, imageType: .backdrop, maxWidth: ImageURLBuilder.backdropPixelWidth, tag: backdropImageTagValue)
    }

    /// « 2026 · 2h · Science-fiction », a series' seasons in place of the runtime.
    @MainActor
    fileprivate func libraryHeroMetadata(_ itemType: BaseItemKind, _ loc: LocalizationManager) -> String {
        [
            productionYear.map(String.init),
            itemType == .series
                ? childCount.map { loc.seasonCount($0) }
                : runTimeTicks.map { loc.runtime(minutes: $0.jellyfinMinutes) },
            genres?.first
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

#if os(tvOS)
/// The hero of Films and Séries on Apple TV: Home's (`TVHeroBlock`, over the
/// full-screen backdrop of `homeHeroStage`). `controls` — count, sort and
/// « Filtres » — close the button row, on its line: the page has no title bar
/// above its hero, so Up from the hero goes straight to the menu.
struct LibraryTVHero<Controls: View>: View {
    let item: BaseItemDto
    let itemType: BaseItemKind
    /// See `LibraryHeroSection.heroPlay`: without it a series' last episode
    /// ends in silence.
    let heroPlay: MediaLibraryViewModel.HeroPlay?
    let height: CGFloat
    @ViewBuilder let controls: Controls

    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @FocusState private var playFocused: Bool

    var body: some View {
        TVHeroBlock(
            title: item.name ?? "", logoURL: item.titleLogo?.url(appState.imageBuilder),
            rating: item.officialRating, overview: item.overview, height: height, playFocused: $playFocused
        ) {
        } meta: {
            Text(item.libraryHeroMetadata(itemType, loc))
        } stateLine: {
        } buttons: {
            HStack(spacing: 12) {
                if let id = item.id {
                    playButton(id)
                    moreInfoLink(id)
                }
                Spacer(minLength: CinemaSpacing.spacing4)
                controls
            }
        }
    }

    private func playButton(_ id: String) -> some View {
        PlayLink(
            // A series plays its resolved next-up EPISODE — see `LibraryHeroSection`.
            itemId: heroPlay?.itemId ?? id,
            title: heroPlay?.title ?? item.name ?? "",
            startTime: heroPlay?.startSeconds,
            previousEpisode: heroPlay?.previous,
            nextEpisode: heroPlay?.next,
            episodeNavigator: heroPlay?.navigator
        ) {
            label("action.play", icon: "play.fill")
                .homeHeroMainButtonLabel()
                .frame(maxWidth: .infinity)
                .padding(.vertical, CinemaSpacing.spacing4)
                .padding(.horizontal, CinemaSpacing.spacing4)
        }
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .accent))
        .focused($playFocused)
        .frame(width: CinemaTVLayout.heroPlayButtonWidth)
        .accessibilityLabel(String(format: loc.localized("accessibility.playItem"), item.name ?? ""))
    }

    private func moreInfoLink(_ id: String) -> some View {
        NavigationLink {
            DeferredView {
                MediaDetailScreen(itemId: id, itemType: itemType)
            }
        } label: {
            label("action.moreInfo", icon: "info.circle")
                .foregroundStyle(CinemaColor.onSurface)
                .padding(.vertical, CinemaSpacing.spacing4)
                .padding(.horizontal, CinemaSpacing.spacing4)
                .heroSecondaryButtonEdge()
        }
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
        .fixedSize()
        .accessibilityLabel(String(format: loc.localized("accessibility.moreInfoAbout"), item.name ?? ""))
    }

    private func label(_ key: String, icon: String) -> some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            Text(loc.localized(key))
                .font(.system(size: CinemaTVLayout.ctaLabelFontSize, weight: .bold))
                .lineLimit(1)
            Image(systemName: icon)
                .font(.system(size: CinemaTVLayout.ctaLabelFontSize - 2, weight: .bold))
        }
    }
}
#endif
