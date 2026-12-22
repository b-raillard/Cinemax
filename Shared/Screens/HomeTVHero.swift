import SwiftUI

#if os(tvOS)

// The Apple TV's Home hero (owner's choice « B », and « Clair 1 » in light
// mode, 2026-12-21): the text and buttons are a SHORT block (`homeHeroHeight`),
// the backdrop a full-screen image behind the tab bar and the first row. The
// image therefore hangs from the page's scroll content, not from the hero: a
// `LazyVStack` drops the hero once its own frame has scrolled away, while the
// image would still be on screen. It scrolls with the page, for free.

/// What is drawn over the full-screen backdrop.
enum HomeHeroShade: Equatable, Sendable {
    /// Dark mode: the text's side, the foot (into the page colour, opaque
    /// under the first row's titles) and a light veil under the tab bar.
    case cinema
    /// Light mode over a dark image: the text's side alone, under light text.
    case side
    /// Light mode over a light image: nothing, the text is dark.
    case none

    nonisolated static func resolve(isLight: Bool, tone: HeroTextTone) -> Self {
        guard isLight else { return .cinema }
        return tone == .onDark ? .side : .none
    }
}

/// How the hero's text fits the little height it has: the synopsis goes first,
/// then the title shrinks. `candidates` is ordered, the first that fits wins
/// (`ViewThatFits`) — the pill and state line of « Reprendre ici », and the
/// app's text-size setting, take their share the same way.
struct HomeHeroFit: Hashable, Sendable {
    let titleScale: CGFloat
    let showsOverview: Bool
    /// `nil` while a smaller title is left to try: a title that needs more
    /// lines must fail to fit, not be cut.
    let titleLineLimit: Int?

    nonisolated static let titleScales: [CGFloat] = [1, 0.8, 0.64, 0.5]

    nonisolated static func candidates(hasOverview: Bool) -> [Self] {
        titleScales.flatMap { scale -> [Self] in
            let bare = Self(titleScale: scale, showsOverview: false,
                            titleLineLimit: scale == titleScales.last ? 2 : nil)
            guard hasOverview else { return [bare] }
            return [Self(titleScale: scale, showsOverview: true, titleLineLimit: nil), bare]
        }
    }
}

/// What stands right under the hero: posters are taller than wide cards, and a
/// « En direct » card carries one more line.
enum HomeFirstRow: Equatable, Sendable {
    case wide, live, poster

    /// The row at text scale 1: its text lines, and everything that does not
    /// follow the text-size setting (artwork, gaps, focus padding).
    fileprivate nonisolated var metrics: (text: CGFloat, fixed: CGFloat) {
        switch self {
        case .wide: (113, 274)
        case .live: (137, 285)
        case .poster: (145, 349)
        }
    }
}

/// The hero's geometry, in the 1920 × 1080 space.
enum HomeHeroGeometry {
    /// The hero takes what the first row leaves, so that the row is WHOLE on
    /// opening, titles and subtitles included, at any text size.
    nonisolated static func heroHeight(firstRow: HomeFirstRow, textScale: CGFloat) -> CGFloat {
        let row = firstRow.metrics.fixed + firstRow.metrics.text * textScale
        let left = CinemaTVLayout.homeFirstRowBottom - row - CinemaSpacing.spacing6 - CinemaTVLayout.tabBarInset
        return max(CinemaTVLayout.homeHeroMinHeight, min(CinemaTVLayout.homeHeroHeight, left))
    }

    /// Light mode: the image stops at the hero's foot, with a straight edge.
    nonisolated static func lightHeight(heroHeight: CGFloat) -> CGFloat {
        CinemaTVLayout.tabBarInset + heroHeight
    }

    /// The image is laid out full screen in both modes; the shorter light
    /// window shows it from here — a fifth of the cut above, the rest below,
    /// so heads stay in the picture.
    nonisolated static func lightTop(heroHeight: CGFloat) -> CGFloat {
        (CinemaTVLayout.screenSize.height - lightHeight(heroHeight: heroHeight)) * 0.2
    }

    /// The part of the SOURCE image (unit square, origin top-left) under the
    /// text and buttons in light mode. The image fills the screen, centred.
    nonisolated static func sampleRect(imageSize: CGSize, heroHeight: CGFloat) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }
        let screen = CinemaTVLayout.screenSize
        let scale = max(screen.width / imageSize.width, screen.height / imageSize.height)
        let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let margin = (screen.width - CinemaTVLayout.contentWidth) / 2 + CinemaTVLayout.pagePadding
        let zone = CGRect(x: margin, y: CinemaTVLayout.tabBarInset, width: CinemaTVLayout.homeHeroTextMaxWidth,
                          height: heroHeight - CinemaTVLayout.homeHeroButtonsBottom)
            .offsetBy(dx: (drawn.width - screen.width) / 2,
                      dy: (drawn.height - screen.height) / 2 + lightTop(heroHeight: heroHeight))
        return CGRect(x: zone.minX / drawn.width, y: zone.minY / drawn.height,
                      width: zone.width / drawn.width, height: zone.height / drawn.height)
    }
}

/// The full-screen box of the backdrop (or of its skeleton): laid out on the
/// whole screen whatever it hangs from, shaded with two plain gradients — no
/// blur, no mask, nothing that depends on the scroll position.
struct HomeHeroBackdropFrame<Image: View>: View {
    let shade: HomeHeroShade
    let heroHeight: CGFloat
    @ViewBuilder let image: Image

    var body: some View {
        let screen = CinemaTVLayout.screenSize
        let fillsScreen = shade == .cinema
        image
            .frame(width: screen.width, height: screen.height)
            .offset(y: fillsScreen ? 0 : -HomeHeroGeometry.lightTop(heroHeight: heroHeight))
            .frame(width: screen.width,
                   height: fillsScreen ? screen.height : HomeHeroGeometry.lightHeight(heroHeight: heroHeight),
                   alignment: .top)
            .overlay { side.opacity(shade == .none ? 0 : 1) }
            .overlay { if fillsScreen { Self.vertical } }
            .clipped()
            // Up under the tab bar; the page column is centred on the screen.
            .offset(y: -CinemaTVLayout.tabBarInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var side: LinearGradient {
        // The page's own colour in dark mode (a season's night blue), black
        // over a light page: « Clair 1 » keeps the image's colours, no veil.
        let cinema = shade == .cinema
        return Self.gradient(
            cinema ? CinemaColor.surface : .black,
            cinema
                ? [(0, 0.9), (0.2, 0.75), (0.32, 0.62), (0.44, 0.42), (0.54, 0.22), (0.62, 0.09), (0.7, 0.02), (0.76, 0)]
                : [(0, 0.6), (0.2, 0.46), (0.32, 0.34), (0.42, 0.2), (0.52, 0.08), (0.6, 0.02), (0.66, 0)],
            from: .leading, to: .trailing
        )
    }

    private static var vertical: LinearGradient {
        gradient(
            CinemaColor.surface,
            [(0, 0.55), (0.06, 0.32), (0.12, 0.1), (0.18, 0),
             (0.4, 0), (0.48, 0.1), (0.56, 0.33), (0.64, 0.62), (0.72, 0.85), (0.84, 0.96), (0.96, 1)],
            from: .top, to: .bottom
        )
    }

    /// Several stops easing out to nothing: a straight ramp ending dead drew a
    /// visible line across a pale sky.
    private static func gradient(_ color: Color, _ stops: [(location: CGFloat, opacity: Double)],
                                 from start: UnitPoint, to end: UnitPoint) -> LinearGradient {
        LinearGradient(
            stops: stops.map { .init(color: color.opacity($0.opacity), location: $0.location) },
            startPoint: start, endPoint: end
        )
    }
}

/// The hero's place in Home's skeleton, the shape of the backdrop to come.
struct HomeHeroSkeletonBackdrop: View {
    let heroHeight: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HomeHeroBackdropFrame(shade: .resolve(isLight: colorScheme == .light, tone: .standard), heroHeight: heroHeight) {
            SkeletonBlock(cornerRadius: 0)
        }
    }
}

/// Puts the backdrop behind Home's scroll content and owns the text's tone,
/// which both the shade and the hero's text follow.
private struct HomeHeroStage: ViewModifier {
    let url: URL?
    let hasHero: Bool
    let heroHeight: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @State private var measured: HeroTextTone = .standard

    private struct MeasureKey: Equatable {
        let url: URL?
        let isLight: Bool
    }

    func body(content: Content) -> some View {
        let isLight = colorScheme == .light
        let tone: HeroTextTone = isLight ? measured : .onDark
        content
            .environment(\.heroTextTone, tone)
            .background(alignment: .top) {
                if hasHero {
                    HomeHeroBackdropFrame(shade: .resolve(isLight: isLight, tone: tone), heroHeight: heroHeight) {
                        if let url {
                            HeroBackdropImage(url: url)
                        } else {
                            BackdropFallbackView(glyphCenter: UnitPoint(x: 0.76, y: 0.4))
                        }
                    }
                    .contentReveal(step: 0)
                }
            }
            .task(id: MeasureKey(url: url, isLight: isLight)) {
                guard isLight, let url else {
                    measured = .standard
                    return
                }
                // The previous tone stays until the new image is measured.
                let sample: @Sendable (CGSize) -> CGRect? = { [heroHeight] in HomeHeroGeometry.sampleRect(imageSize: $0, heroHeight: heroHeight) }
                if let tone = await HeroTextTone.measure(url: url, sample: sample) {
                    measured = tone
                }
            }
    }
}

/// The hero's text and buttons take the dark-mode look over a dark image —
/// see `HeroTextTone`; always set, so a flip never rebuilds the buttons.
private struct HomeHeroTone: ViewModifier {
    @Environment(\.heroTextTone) private var tone
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, tone == .onDark ? .dark : colorScheme)
            .environment(\.accentOnDarkImage, tone == .onDark)
    }
}

/// The main button's label, the pair of the fill `CinemaTVButtonStyle` draws.
private struct HomeHeroMainButtonLabel: ViewModifier {
    @Environment(\.accentOnDarkImage) private var onDarkImage
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        content.foregroundStyle(themeManager.onAccentContainer(onDarkImage: onDarkImage))
    }
}

/// Light text keeps a soft shadow, for an image that is bright under it (more
/// in light mode, whose side shade is softer). On the text only, never on the
/// buttons: their focus animation would redraw it.
private struct HomeHeroTextShadow: ViewModifier {
    @Environment(\.heroTextTone) private var tone
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        let opacity = tone == .onDark ? (themeManager.darkModeEnabled ? 0.35 : 0.55) : 0
        content.shadow(color: .black.opacity(opacity), radius: 8, y: 2)
    }
}

/// The accent on the hero (« Reprendre ici »'s pill and state line). A season's
/// accent follows the APP's mode on tvOS (`ThemeManager.modeColor`): over a dark
/// image in light mode, Givre's night blue vanished — the text colour instead.
private struct HomeHeroAccent: ViewModifier {
    let accent: Color
    /// The same pill sits on the cards, which stand on the page.
    let onHero: Bool
    @Environment(\.heroTextTone) private var tone
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        let isOnImage = onHero && tone == .onDark && !themeManager.darkModeEnabled
        content.foregroundStyle(isOnImage ? CinemaColor.onSurface : accent)
    }
}

/// « Plus d'infos » over a light image: the light edge iOS gives it
/// (`HeroSecondaryButtonBackground`), on the button style's own fill.
private struct HeroSecondaryButtonEdge: ViewModifier {
    @Environment(\.heroTextTone) private var tone
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content.overlay {
            if tone == .standard, !isFocused {
                RoundedRectangle(cornerRadius: CinemaRadius.large)
                    .strokeBorder(CinemaColor.onSurface.opacity(HeroSecondaryButtonBackground.lightEdgeOpacity), lineWidth: 1)
            }
        }
    }
}

extension View {
    func homeHeroStage(url: URL?, hasHero: Bool, heroHeight: CGFloat) -> some View {
        modifier(HomeHeroStage(url: url, hasHero: hasHero, heroHeight: heroHeight))
    }

    func homeHeroTone() -> some View { modifier(HomeHeroTone()) }
    func homeHeroTextShadow() -> some View { modifier(HomeHeroTextShadow()) }
    func homeHeroAccent(_ accent: Color, onHero: Bool = true) -> some View {
        modifier(HomeHeroAccent(accent: accent, onHero: onHero))
    }
    func homeHeroMainButtonLabel() -> some View { modifier(HomeHeroMainButtonLabel()) }
    func heroSecondaryButtonEdge() -> some View { modifier(HeroSecondaryButtonEdge()) }
}
#endif
