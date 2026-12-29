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
    /// The iPad's hero (`TabletHero`), with « Tout afficher » on its right;
    /// `nil`: the iPhone's (`PhoneHero`).
    var tablet: TabletLayout?
    /// See `PhoneHero.topInset`.
    var topInset: CGFloat = 0
    var onShowAll: () -> Void = {}

    var body: some View {
        // Layout-bound — see `CinemaDynamicType`.
        Group {
            if let tablet {
                tabletHero(tablet)
            } else {
                PhoneHero(title: item.name ?? "", backdropURL: backdropURL, topInset: topInset) {
                } meta: {
                    heroMeta
                } stateLine: {
                } buttons: {
                    actionButtons
                }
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
        } meta: {
            heroMeta
        } stateLine: {
        } buttons: {
            actionButtons
        }
        .overlay(alignment: .bottomTrailing) {
            LibraryShowAllButton(showsLabel: layout.labelsShowAll, action: onShowAll)
                .environment(\.colorScheme, .dark)
                .padding(.trailing, heroPadding)
                .padding(.bottom, 26)
        }
    }

    private var heroMeta: some View {
        HStack(spacing: 8) {
            if let rating = item.officialRating {
                RatingBadge(rating: rating)
            }
            Text(item.libraryHeroMetadata(itemType, loc))
                .font(.system(size: CinemaScale.pt(13), weight: .medium))
        }
    }

    /// The hero's backdrop, or nil for the fallback — the one URL both the
    /// image and its text's tone (`heroAdaptiveText`) read.
    private var backdropURL: URL? {
        item.libraryHeroBackdropURL(appState.imageBuilder)
    }

    @ViewBuilder
    private var actionButtons: some View {
        if let id = item.id {
            HStack(spacing: 12) {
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
                    HeroPlayLabel(title: loc.localized("action.play"), fontSize: CinemaScale.pt(16))
                }
                .buttonStyle(.plain)
                .frame(width: 160)
                .accessibilityLabel(String(format: loc.localized("accessibility.playItem"), item.name ?? ""))

                NavigationLink {
                    DeferredView {
                        MediaDetailScreen(itemId: id, itemType: itemType)
                    }
                } label: {
                    HeroInfoLabel(fontSize: CinemaScale.pt(16))
                }
                .buttonStyle(.plain)
                // Intrinsic width, like Home's hero.
                .fixedSize()
                .accessibilityLabel(String(format: loc.localized("accessibility.moreInfoAbout"), item.name ?? ""))
            }
        }
    }

    private var heroPadding: CGFloat {
        // The page column of the rails and grid below (`ContentRow`).
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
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
            HeroPlayLabel(title: loc.localized("action.play"), fontSize: CinemaTVLayout.ctaLabelFontSize)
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
            HeroInfoLabel(fontSize: CinemaTVLayout.ctaLabelFontSize)
        }
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
        .fixedSize()
        .accessibilityLabel(String(format: loc.localized("accessibility.moreInfoAbout"), item.name ?? ""))
    }
}
#endif
