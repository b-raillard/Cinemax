import SwiftUI

// The heroes' placeholders: the page's own hero (`TVHeroBlock`, `TabletHero`,
// `PhoneHero`) on sample texts, inside a `MediaPageSkeleton`. They come out as
// a sketch through `.asPlaceholder()`.

/// « Lecture » and « Plus d'infos », in their shapes.
struct HeroButtonsPlaceholder: View {
    let fontSize: CGFloat
    let playWidth: CGFloat
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        HStack(spacing: 12) {
            HeroPlayLabel(title: loc.localized("action.play"), fontSize: fontSize, minWidth: playWidth)
                #if os(tvOS)
                .frame(width: playWidth)
                #else
                .fixedSize(horizontal: true, vertical: false)
                #endif
                .placeholderShape()
            HeroInfoLabel(fontSize: fontSize)
                #if os(tvOS)
                .fixedSize()
                #else
                // Gives way to the ⓘ alone in a large text, as on Home.
                .fixedSize(horizontal: false, vertical: true)
                #endif
                .placeholderShape()
        }
    }
}

#if os(tvOS)
struct TVHeroPlaceholder: View {
    let height: CGFloat
    /// `TVHeroBlock` asks for it; nothing here takes the focus.
    @FocusState private var focus: Bool

    var body: some View {
        TVHeroBlock(
            title: PlaceholderSample.title, logoURL: nil, rating: nil, overview: PlaceholderSample.overview,
            height: height, landsOn: $focus
        ) {
        } meta: {
            Text(PlaceholderSample.meta)
        } stateLine: {
        } buttons: {
            HeroButtonsPlaceholder(fontSize: CinemaTVLayout.ctaLabelFontSize, playWidth: CinemaTVLayout.heroPlayButtonWidth)
        }
    }
}

extension View {
    /// The backdrop of a page's placeholder, behind it as behind the page.
    func heroPlaceholderStage(heroHeight: CGFloat) -> some View {
        homeHeroStage(url: nil, logoURL: nil, hasHero: true, heroHeight: heroHeight)
    }
}
#else
/// The iPad's hero or the iPhone's, with what each page gives its own.
struct TouchHeroPlaceholder: View {
    let tablet: TabletLayout?
    /// See `PhoneHero.topInset`.
    let topInset: CGFloat
    /// The iPad's hero (`TabletHero.height`).
    let tabletHeight: CGFloat
    /// `nil`: `TabletHero`'s own.
    var tabletBottomPadding: CGFloat?
    let metaFontSize: CGFloat
    let buttonFontSize: CGFloat
    let playWidth: CGFloat

    var body: some View {
        Group {
            if let tablet {
                tabletHero(tablet)
            } else {
                PhoneHero(title: PlaceholderSample.title, backdropURL: nil, topInset: topInset) {
                } meta: {
                    meta
                } stateLine: {
                } buttons: {
                    buttons
                }
            }
        }
        .layoutBoundDynamicType()
        // « Givre »'s frost comes with the picture: it is an `Image`, which a
        // placeholder paints grey (its texture is not `.unredacted()`).
        .environment(\.seasonalAmbianceEnabled, false)
    }

    private func tabletHero(_ layout: TabletLayout) -> some View {
        var hero = TabletHero(
            title: PlaceholderSample.title, logoURL: nil, backdropURL: nil, overview: PlaceholderSample.overview,
            height: tabletHeight, layout: layout
        ) {
        } meta: {
            meta
        } stateLine: {
        } buttons: {
            buttons
        }
        if let tabletBottomPadding { hero.bottomPadding = tabletBottomPadding }
        return hero
    }

    private var meta: some View {
        Text(PlaceholderSample.meta).font(.system(size: metaFontSize, weight: .medium))
    }

    private var buttons: some View {
        HeroButtonsPlaceholder(fontSize: buttonFontSize, playWidth: playWidth)
    }
}
#endif
