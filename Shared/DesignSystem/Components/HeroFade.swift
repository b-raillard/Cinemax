#if os(iOS)
import SwiftUI

/// How a hero's picture ends on iPhone and iPad (owner's choice « Fondu long »,
/// 2026-12-30): it runs on below the hero, behind the first row's heading, and
/// dissolves there, so no line shows where the hero stops.
///
/// The layer itself turns transparent, never a wash of the page's colour: the
/// page is not one flat colour (night sky, winter sky), and a white wash
/// bleaches the picture.
enum HeroFade {
    /// How far the picture runs on. Shorter in light mode: a dark picture is
    /// all but gone when the heading's « Tout voir » starts, 36 to 39 pt down,
    /// 34 to 38 with the smallest app text (4.6:1 at least on a black one,
    /// every accent; 60 pt left 4.4:1 there, 80 pt 3.2:1).
    nonisolated static func below(isLight: Bool) -> CGFloat { isLight ? 56 : 100 }

    /// The frost goes first, inside the hero: its pale haze over a picture
    /// already half gone drew a whitish band above the first row.
    nonisolated static let frostLength: CGFloat = 140

    /// What is left of the layer at `t`, from the dissolve's start (0) to its
    /// end (1): gentle at both ends, so neither shows.
    nonisolated static func remaining(at t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return pow(1 - t * t * (3 - 2 * t), 1.5)
    }

    static let gradient = LinearGradient(
        stops: (0...20).map { .init(color: .black.opacity(remaining(at: Double($0) / 20)), location: Double($0) / 20) },
        startPoint: .top, endPoint: .bottom
    )

    /// How much of a shade towards the page the picture takes. Closed at the
    /// hero's edge, it would hide what dissolves below; stretched over the
    /// longer picture, it left a white one too bright behind the hero's grey
    /// line and « Tout voir » (3.8:1; 5:1 with this, measured 2026-12-30).
    nonisolated static let shadeShare = 0.82

    /// A shade that deepens down the hero from `from` to `to` as if it closed
    /// at its edge, stops at `shadeShare` of the way and holds below the hero.
    static func shade(_ color: Color, from: Double, to: Double, start: Double = 0, isLight: Bool) -> some View {
        let held = color.opacity(from + (to - from) * shadeShare)
        return VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: color.opacity(from), location: start),
                    .init(color: held, location: start + (1 - start) * shadeShare)
                ],
                startPoint: .top, endPoint: .bottom
            )
            held.frame(height: below(isLight: isLight))
        }
    }
}

extension View {
    /// Ends a hero's picture layer, itself drawn with
    /// `heroBackdropBleed(runsBelow: true)`: the season's frost over it, then
    /// both dissolve — see `HeroFade`. `foot`: the free room under the hero's
    /// buttons, where the dissolve starts; the picture stays whole behind them.
    func heroPictureEnd(topInset: CGFloat, foot: CGFloat) -> some View {
        modifier(HeroPictureEnd(topInset: topInset, foot: foot))
    }

    /// The end of the stacked fiche's picture, which stops at the hero's edge
    /// under a shade closed on `surface`: the same dissolve, as long as Home's
    /// in light mode, but all of it inside the hero. In season the page is a
    /// sky, not that flat colour, and the closed shade drew a line across it.
    /// The iPad's fiche ends its fallback, with no picture, the same way.
    func heroShadeEnd(topInset: CGFloat, foot: CGFloat) -> some View {
        mask { HeroFadeMask(topInset: topInset, length: foot + HeroFade.below(isLight: true), below: 0) }
    }
}

private struct HeroPictureEnd: ViewModifier {
    let topInset: CGFloat
    let foot: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let below = HeroFade.below(isLight: colorScheme == .light)
        ZStack {
            content
            // Over the whole picture, from the top edge of the screen: ended at
            // the hero's own top, its edge drew a line across the image.
            SeasonalHeroFrost()
                .heroBackdropBleed(topExtension: topInset, runsBelow: true, shaded: false)
                .mask { HeroFadeMask(topInset: topInset, length: HeroFade.frostLength, below: 0) }
        }
        .mask { HeroFadeMask(topInset: topInset, length: foot + below, below: below) }
    }
}

/// Opaque from the top edge of the screen, then `HeroFade.gradient` over the
/// last `length`, ending `below` the hero.
private struct HeroFadeMask: View {
    let topInset: CGFloat
    let length: CGFloat
    let below: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.black
            HeroFade.gradient.frame(height: length)
        }
        .padding(.top, -topInset)
        .padding(.bottom, -below)
        // The picture is wider than the page's column (`heroBackdropBleed`).
        .padding(.horizontal, -600)
    }
}
#endif
