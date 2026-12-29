#if os(iOS)
import SwiftUI

/// The iPad's hero, for Home and the library pages: the picture from the top
/// edge of the screen, behind the bars, and over it the work's logo (its title
/// where there is none, or one that would vanish), a line about it, two lines
/// of synopsis and the buttons.
///
/// The picture is shaded the same way in both themes — dark on the text's side
/// and under the bars — and its text is always light. In dark mode it melts
/// into the page; in light mode it ends on a sharp edge (the owner's « Clair 1 »,
/// as on Apple TV).
struct TabletHero<Accessory: View, Meta: View, StateLine: View, Buttons: View>: View {
    let title: String
    let logoURL: URL?
    let backdropURL: URL?
    let overview: String?
    /// From the top of the screen.
    let height: CGFloat
    let layout: TabletLayout
    var logoHeight = AdaptiveLayout.detailLogoHeight
    var bottomPadding: CGFloat = 44
    /// Above the title: where the title is being watched, on another device.
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let meta: Meta
    @ViewBuilder let stateLine: StateLine
    @ViewBuilder let buttons: Buttons

    @Environment(\.colorScheme) private var colorScheme
    @State private var logo = TitleLogoState()
    @State private var verdict: (key: TabletHeroLogo.Key, keeps: Bool)?

    var body: some View {
        // Overlays on a `Color.clear` of the hero's height — the hero RULE.
        // Its frame starts under the bars, the picture runs up behind them.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: max(0, height - layout.topInset))
            .overlay { picture }
            // The season's frost on the image's edges, under the text.
            .overlay { SeasonalHeroFrost() }
            .overlay(alignment: .bottomLeading) {
                text
                    .environment(\.colorScheme, .dark)
                    .environment(\.heroTextTone, .onDark)
            }
            .loadsTitleLogo(logoURL, into: $logo)
            .task(id: logoKey) {
                let key = logoKey
                let keeps = await key.keepsLogo()
                if !Task.isCancelled { verdict = (key, keeps) }
            }
    }

    private var picture: some View {
        ZStack {
            Group {
                if let backdropURL {
                    HeroBackdropImage(url: backdropURL).accessibilityHidden(true)
                } else {
                    BackdropFallbackView().environment(\.colorScheme, .dark)
                }
            }
            .heroBackdropBleed(topExtension: layout.topInset, shaded: false)

            // Measured from the text's own edge: past it, under a sidebar, the
            // shade goes on at its full strength.
            TabletHeroShade.side
                .background(alignment: .leading) {
                    Color.black.opacity(TabletHeroShade.sideOpacity)
                        .frame(width: 600)
                        .offset(x: -600)
                }
                .padding(.top, -layout.topInset)

            TabletHeroShade.vertical(isLight: colorScheme == .light)
                .heroBackdropBleed(topExtension: layout.topInset, shaded: false)
        }
        .allowsHitTesting(false)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The buttons stay out of `ViewThatFits`: they keep their identity
            // when the synopsis comes or goes.
            ViewThatFits(in: .vertical) {
                words(showsOverview: true)
                words(showsOverview: false)
            }
            buttons
                .padding(.top, 18)
        }
        .frame(maxWidth: 600, alignment: .leading)
        .padding(.horizontal, CinemaSpacing.spacing6)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .clipped()
    }

    private func words(showsOverview: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            accessory
                .padding(.bottom, CinemaSpacing.spacing2)
            titleView
            meta
                .heroMetaStyle()
                .padding(.top, 14)
            stateLine
            if showsOverview, let overview, !overview.isEmpty {
                Text(overview)
                    .font(CinemaFont.body)
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(2)
                    .padding(.top, 12)
            }
        }
    }

    @ViewBuilder
    private var titleView: some View {
        let phase = logo.phase(for: logoURL).judged(keepsLogo: verdict?.key == logoKey ? verdict?.keeps : nil)
        if phase.takesLogoBox {
            TitleLogoView(image: phase.image, title: title, height: logoHeight, maxWidth: AdaptiveLayout.detailLogoMaxWidth)
        } else {
            Text(title)
                .heroTitleStyle(size: CinemaScale.pt(34), uppercase: true)
                .foregroundStyle(CinemaColor.onSurface)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
    }

    private var logoKey: TabletHeroLogo.Key {
        TabletHeroLogo.Key(
            logoURL: logoURL, backdropURL: backdropURL,
            hero: CGSize(width: layout.width, height: height), logoHeight: logoHeight
        )
    }
}

/// The hero's shades. Pure figures: the logo is judged over them.
enum TabletHeroShade {
    nonisolated static let sideOpacity = 0.62
    nonisolated static let sideStops: [(opacity: Double, location: Double)] = [(sideOpacity, 0), (0.18, 0.55), (0, 0.78)]

    static var side: LinearGradient {
        LinearGradient(
            stops: sideStops.map { .init(color: .black.opacity($0.opacity), location: $0.location) },
            startPoint: .leading, endPoint: .trailing
        )
    }

    /// Under the bars, then towards the page: its own colour in dark mode, a
    /// darker picture up to the sharp edge in light mode.
    static func vertical(isLight: Bool) -> some View {
        ZStack {
            LinearGradient(
                stops: [.init(color: .black.opacity(0.42), location: 0), .init(color: .clear, location: 0.22)],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: isLight ? .clear : CinemaColor.surface.opacity(0), location: 0.42),
                    .init(color: isLight ? .black.opacity(sideOpacity) : CinemaColor.surface, location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    /// The side shade's mean over a stretch of the hero (shares of its width).
    nonisolated static func meanSideOpacity(from start: Double, to end: Double) -> Double {
        let samples = 16
        return (0...samples).reduce(0) { sum, index in
            sum + sideOpacity(at: start + (end - start) * Double(index) / Double(samples))
        } / Double(samples + 1)
    }

    nonisolated static func sideOpacity(at x: Double) -> Double {
        for (from, to) in zip(sideStops, sideStops.dropFirst()) where x < to.location {
            let share = max(0, (x - from.location) / (to.location - from.location))
            return from.opacity + (to.opacity - from.opacity) * share
        }
        return 0
    }
}

/// Whether the logo reads on the hero, by the app's one rule (`LogoLegibility`).
enum TabletHeroLogo {
    struct Key: Hashable, Sendable {
        let logoURL: URL?
        let backdropURL: URL?
        let hero: CGSize
        let logoHeight: CGFloat

        nonisolated func keepsLogo() async -> Bool {
            guard let logoURL, let logo = await TitleLogoMeasure.load(
                logoURL, in: CGSize(width: AdaptiveLayout.detailLogoMaxWidth, height: logoHeight)
            ) else { return false }
            var ground = SIMD3<Double>(repeating: 0.12)
            if let backdropURL {
                let hero = hero
                ground = await HeroTextTone.average(url: backdropURL) {
                    TabletHeroLogo.sampleRect(imageSize: $0, hero: hero, logoWidth: logo.width)
                } ?? ground
            }
            return TabletHeroLogo.keeps(logo, picture: ground, heroWidth: hero.width)
        }
    }

    /// `picture`: the picture's mean colour under the logo.
    nonisolated static func keeps(_ logo: TitleLogoMeasure, picture: SIMD3<Double>, heroWidth: CGFloat) -> Bool {
        let start = CinemaSpacing.spacing6
        let shade = TabletHeroShade.meanSideOpacity(from: start / heroWidth, to: (start + logo.width) / heroWidth)
        let ground = picture * (1 - shade)
        // 0.86: the luminance of the light title written instead.
        return LogoLegibility.keeps(
            logo.mark, over: LogoLegibility.luminance(red: ground.x, green: ground.y, blue: ground.z), text: 0.86)
    }

    /// The part of the source picture behind the logo (unit square, origin
    /// top-left): it fills the hero, cropped at the sides or from the bottom,
    /// and the logo stands around the hero's middle.
    nonisolated static func sampleRect(imageSize: CGSize, hero: CGSize, logoWidth: CGFloat) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, hero.width > 0, hero.height > 0 else { return nil }
        let scale = max(hero.width / imageSize.width, hero.height / imageSize.height)
        let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let left = (drawn.width - hero.width) / 2 + CinemaSpacing.spacing6
        return CGRect(
            x: left / drawn.width, y: hero.height * 0.35 / drawn.height,
            width: min(logoWidth, hero.width) / drawn.width, height: hero.height * 0.35 / drawn.height
        )
    }
}
#endif
