#if os(iOS)
import SwiftUI

/// The iPad's hero, for Home and the library pages: the picture from the top
/// edge of the screen, behind the bars, and over it the work's logo (its title
/// where there is none, or one that would vanish), a line about it, two lines
/// of synopsis and the buttons.
///
/// The picture is shaded the same way in both themes — dark on the text's side
/// and under the bars — and its text is always light. It dissolves below the
/// hero in both (`HeroFade`).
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
    @Environment(\.statusVeil) private var statusVeil
    @State private var logo = TitleLogoState()
    @State private var verdict: (key: TabletHeroLogo.Key, keeps: Bool)?

    var body: some View {
        // Overlays on a `Color.clear` of the hero's height — the hero RULE.
        // Its frame starts under the bars, the picture runs up behind them.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: max(0, height - layout.topInset))
            .overlay {
                picture
                    // The frost on its edges, and its end below the hero.
                    .heroPictureEnd(topInset: layout.topInset, foot: bottomPadding)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomLeading) {
                text
                    .environment(\.colorScheme, .dark)
                    .environment(\.heroTextTone, .onDark)
            }
            // The picture takes no touch: without a shape, Home's swipe between
            // heroes found nothing to land on.
            .contentShape(Rectangle())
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
                    // The glyph clear of the tab bar and of the text.
                    BackdropFallbackView(glyphCenter: UnitPoint(x: 0.76, y: 0.52)).environment(\.colorScheme, .dark)
                }
            }
            .heroBackdropBleed(topExtension: layout.topInset, runsBelow: true, shaded: false)

            // Measured from the text's own edge: past it, under a sidebar, the
            // shade goes on at its full strength.
            TabletHeroShade.side
                .background(alignment: .leading) {
                    Color.black.opacity(TabletHeroShade.sideOpacity)
                        .frame(width: 600)
                        .offset(x: -600)
                }
                .padding(.top, -layout.topInset)
                .padding(.bottom, -below)

            TabletHeroShade.vertical(isLight: colorScheme == .light, statusVeil: statusVeil)
                .heroBackdropBleed(topExtension: layout.topInset, runsBelow: true, shaded: false)
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                accessory
                    .padding(.bottom, CinemaSpacing.spacing2)
                titleView
                meta
                    .heroMetaStyle()
                    .padding(.top, 14)
                stateLine
            }
            .layoutPriority(1)
            // Only the synopsis is in `ViewThatFits`: it takes what is left,
            // or goes, and the title and the buttons keep their identity.
            if let overview, !overview.isEmpty {
                ViewThatFits(in: .vertical) {
                    Text(overview)
                        .font(CinemaFont.body)
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                    Color.clear.frame(height: 0)
                }
            }
            buttons
                .padding(.top, 18)
                .layoutPriority(1)
        }
        .frame(maxWidth: 600, alignment: .leading)
        .padding(.horizontal, CinemaSpacing.spacing6)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .clipped()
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

    /// How far the picture runs on below the hero.
    private var below: CGFloat { HeroFade.below(isLight: colorScheme == .light) }

    private var logoKey: TabletHeroLogo.Key {
        TabletHeroLogo.Key(
            logoURL: logoURL, backdropURL: backdropURL,
            hero: CGSize(width: layout.width, height: height), below: below, logoHeight: logoHeight
        )
    }
}

/// A sideways swipe that leaves the page its scroll. A SwiftUI `DragGesture`,
/// even simultaneous, keeps the scroll view from moving when the finger starts
/// on it — on a hero most of the screen high, Home could not be scrolled. This
/// pan begins on a sideways movement only.
struct TabletHeroSwipe: UIGestureRecognizerRepresentable {
    let onSwipe: (_ forward: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        let distance = context.coordinator.beganAt + recognizer.translation(in: recognizer.view).x
        if abs(distance) > 50 { onSwipe(distance < 0) }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Covered before the pan began, which then counts from zero: most of
        /// a quick flick.
        fileprivate var beganAt: CGFloat = 0

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            beganAt = pan.translation(in: pan.view).x
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}

/// `StatusVeil.corner`: a soft light spot behind the clock and the network
/// indicator, for the hero and the fiche alike. It fades to nothing before its
/// own frame ends, so no edge shows.
struct StatusCornerVeil: View {
    let veil: StatusVeil

    /// Centre and reach measured on the open iPhone Duo (2026-12-29): the clock
    /// and the indicator take 43 pt of width, from 33 to 98 pt down.
    private static let centerY: CGFloat = 66
    private static let radius = CGSize(width: 130, height: 150)
    /// A bell, `(1 - t²)²`: no plateau, or the spot reads as a disc.
    private static let stops: [Gradient.Stop] = (0...16).map { step in
        let t = Double(step) / 16
        return .init(color: .white.opacity(0.5 * (1 - t * t) * (1 - t * t)), location: t)
    }

    var body: some View {
        if case let .corner(edge, columnWidth) = veil {
            let isLeading = edge == .leading
            let shift = Self.radius.width - columnWidth / 2
            EllipticalGradient(stops: Self.stops, center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                .frame(width: Self.radius.width * 2, height: Self.radius.height * 2)
                .offset(x: isLeading ? -shift : shift, y: Self.centerY - Self.radius.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isLeading ? .topLeading : .topTrailing)
        }
    }
}

/// The hero's shades. Pure figures: the logo is judged over them. The fiche
/// takes `side` and `darkTop`; its light veil and its dark foot are its own
/// (`MediaDetailPadShade`).
enum TabletHeroShade {
    nonisolated static let sideOpacity = 0.62
    nonisolated static let sideStops: [(opacity: Double, location: Double)] = [(sideOpacity, 0), (0.18, 0.55), (0, 0.78)]

    static var side: LinearGradient {
        LinearGradient(
            stops: sideStops.map { .init(color: .black.opacity($0.opacity), location: $0.location) },
            startPoint: .leading, endPoint: .trailing
        )
    }

    /// Under the bars, in dark mode.
    static var darkTop: LinearGradient {
        LinearGradient(
            stops: [.init(color: .black.opacity(0.42), location: 0), .init(color: .clear, location: 0.22)],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// Behind the status bar, in light mode: nearly even down to `solid` (the
    /// foot of the clock), then gone at `height`.
    static func lightTop(height: CGFloat = 60, solid: CGFloat = 24) -> some View {
        LinearGradient(
            stops: [
                .init(color: .white.opacity(0.72), location: 0),
                .init(color: .white.opacity(0.6), location: solid / height),
                .init(color: .white.opacity(0), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: height)
    }

    /// Under the bars, then towards the page: its own colour in dark mode, a
    /// darker picture down to its end in light mode.
    static func vertical(isLight: Bool, statusVeil: StatusVeil) -> some View {
        ZStack(alignment: .top) {
            if isLight {
                // The status bar's text stays dark in light mode (the root's
                // `.preferredColorScheme` decides it): a light veil, that high.
                if statusVeil == .bar { lightTop() }
                StatusCornerVeil(veil: statusVeil)
            } else {
                darkTop
            }
            HeroFade.shade(
                isLight ? .black : CinemaColor.surface, from: 0, to: isLight ? sideOpacity : 1, start: 0.42, isLight: isLight)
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
        let below: CGFloat
        let logoHeight: CGFloat

        nonisolated func keepsLogo() async -> Bool {
            guard let logoURL, let logo = await TitleLogoMeasure.load(
                logoURL, in: CGSize(width: AdaptiveLayout.detailLogoMaxWidth, height: logoHeight)
            ) else { return false }
            var ground = SIMD3<Double>(repeating: 0.12)
            if let backdropURL {
                let hero = hero, below = below
                ground = await HeroTextTone.average(url: backdropURL) {
                    TabletHeroLogo.sampleRect(imageSize: $0, hero: hero, below: below, logoWidth: logo.width)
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
    /// and the logo stands around the hero's middle. `below`: how far the
    /// picture runs on under the hero.
    nonisolated static func sampleRect(imageSize: CGSize, hero: CGSize, below: CGFloat, logoWidth: CGFloat) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, hero.width > 0, hero.height > 0 else { return nil }
        let scale = max(hero.width / imageSize.width, (hero.height + below) / imageSize.height)
        let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let left = (drawn.width - hero.width) / 2 + CinemaSpacing.spacing6
        return CGRect(
            x: left / drawn.width, y: hero.height * 0.35 / drawn.height,
            width: min(logoWidth, hero.width) / drawn.width, height: hero.height * 0.35 / drawn.height
        )
    }
}
#endif
