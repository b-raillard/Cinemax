#if os(iOS)
import SwiftUI

/// The iPhone's hero, for Home, Films and Séries (and any window too narrow for
/// `TabletHero`): the picture from the top edge of the screen, behind the clock
/// and the bar, and over it the badge line, the title and the buttons. It takes
/// the same pieces as `TabletHero`, so a page writes them once for both.
///
/// Its frame starts UNDER the bars: the picture alone runs up behind them, and
/// nothing moves in the page. Its own shade and text rules stay the iPhone's
/// (`HeroBackdropShade`, `HeroTextTone`).
struct PhoneHero<Accessory: View, Meta: View, StateLine: View, Buttons: View>: View {
    let title: String
    let backdropURL: URL?
    /// The status and navigation bars, as measured at the page's root
    /// (`TabletLayoutReader`); 0 keeps the picture under them.
    let topInset: CGFloat
    /// Above the badge line: where the title is being watched, on another device.
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let meta: Meta
    @ViewBuilder let stateLine: StateLine
    @ViewBuilder let buttons: Buttons

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let form = AdaptiveLayout.form(horizontalSizeClass: sizeClass)
        let padding = AdaptiveLayout.horizontalPadding(for: form)
        let foot = padding + CinemaSpacing.spacing6
        // Overlays on a `Color.clear` of the hero's height — the hero RULE: they
        // cannot grow their parent, whatever the picture or the text ask for.
        Color.clear
            .frame(maxWidth: .infinity)
            // A short window keeps the rows under the hero reachable; a full
            // screen resolves to the regular height.
            .containerRelativeFrame(.vertical) { length, _ in
                min(AdaptiveLayout.heroHeight(for: form), length * 0.62)
            }
            .overlay {
                PhoneHeroPicture(url: backdropURL, topInset: topInset, foot: foot) { BackdropFallbackView() }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    accessory
                    meta
                        .heroMetaStyle()
                    Text(title)
                        .heroTitleStyle(size: CinemaScale.pt(20), uppercase: true)
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(2)
                    stateLine
                    buttons
                }
                .padding(.horizontal, padding)
                .padding(.bottom, foot)
                // Filled and clipped to the hero: the driver does not clip, the
                // picture clips itself, larger than it (`heroBackdropBleed`).
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .clipped()
                .heroAdaptiveText(backdropURL: backdropURL, topExtension: topInset)
            }
    }
}

/// The picture layer of an iPhone hero (`PhoneHero`, the TV tab's): the backdrop
/// or its fallback, the season's frost on its edges, and the short veil that
/// keeps the clock readable, all from the top edge of the screen, dissolved
/// below the hero (`HeroFade`).
struct PhoneHeroPicture<Fallback: View>: View {
    let url: URL?
    let topInset: CGFloat
    /// The free room under the hero's buttons (`heroPictureEnd`).
    let foot: CGFloat
    @ViewBuilder let fallback: Fallback

    @Environment(\.motionEffectsEnabled) private var motionEnabled

    var body: some View {
        ZStack {
            Group {
                if let url {
                    HeroBackdropImage(url: url).accessibilityHidden(true)
                } else {
                    fallback
                }
            }
            // From the top of the screen the picture scrolls slower than the
            // page, as on the fiche.
            .heroBackdropBleed(
                topExtension: topInset, runsBelow: true, parallax: motionEnabled && topInset > 0, clearInLightMode: true)
            if topInset > 0 {
                PhoneHeroStatusVeil()
                    .heroBackdropBleed(topExtension: topInset, shaded: false)
            }
        }
        .heroPictureEnd(topInset: topInset, foot: foot)
        // Pulled down, the picture grows from the hero's bottom edge: it still starts
        // at the top of the screen, never under a band of bare page.
        .visualEffect { [topInset] view, proxy in
            view.scaleEffect(
                topInset > 0 ? ScrollMotion.stretch(
                    minY: proxy.frame(in: .scrollView).minY, height: proxy.size.height + topInset) : 1,
                anchor: .bottom)
        }
        .background { if topInset > 0 { RefreshSpinnerRaiser() } }
        .allowsHitTesting(false)
    }
}

/// Brings the pull-to-refresh spinner in FRONT of the page: it turns where the
/// picture now stands, and UIKit draws it behind the scroll view's content.
private struct RefreshSpinnerRaiser: UIViewRepresentable {
    func makeUIView(context: Context) -> RaiserView { RaiserView() }
    func updateUIView(_ view: RaiserView, context: Context) { view.raise() }

    final class RaiserView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            raise()
            // SwiftUI may install the control after the content.
            Task { [weak self] in self?.raise() }
        }

        func raise() {
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView {
                    guard let spinner = scroll.refreshControl else { return }
                    spinner.layer.zPosition = 1
                    // White on its own shadow: it reads on any picture.
                    spinner.tintColor = .white
                    spinner.layer.shadowOpacity = 0.6
                    spinner.layer.shadowRadius = 4
                    spinner.layer.shadowOffset = .zero
                    return
                }
                parent = view.superview
            }
        }
    }
}

/// Behind the clock, the network and the battery: their colour follows the
/// theme, never the picture. Light in light mode, dark in dark mode, only as
/// high as the window's status bar, and nothing where there is none (an iPhone
/// on its side).
private struct PhoneHeroStatusVeil: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.statusVeil) private var veil
    @Environment(\.statusBarHeight) private var statusBarHeight

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if colorScheme == .light {
                if veil == .bar {
                    // The iPhone's clock stands two thirds down its bar.
                    TabletHeroShade.lightTop(height: max(60, statusBarHeight * 1.5), solid: max(24, statusBarHeight * 0.72))
                }
                StatusCornerVeil(veil: veil)
            } else if veil == .bar {
                TabletHeroShade.darkTop
            }
        }
    }
}

/// The page's name in the bar of a page whose hero picture stands behind it:
/// out of sight over the picture, it fades in once the hero has scrolled away.
struct HeroBarTitle: ViewModifier {
    let title: String
    /// The hero's, 0 until it is measured. `nil`: nothing stands behind the bar,
    /// which keeps the system's own title.
    let heroHeight: CGFloat?
    var font: Font = .system(size: 17, weight: .semibold)
    /// The page also has this title as its `.navigationTitle`: VoiceOver reads
    /// that one, at any time, and never the text drawn here. Not the fiche.
    var isNavigationTitle = true

    @State private var shows = false
    @Environment(\.motionEffectsEnabled) private var motionEnabled

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { [heroHeight] geo in
                ScrollMotion.showsBarTitle(
                    scrolled: geo.contentOffset.y + geo.contentInsets.top, heroHeight: heroHeight ?? 0)
            } action: { _, now in
                shows = now
            }
            .toolbar {
                if heroHeight != nil {
                    ToolbarItem(placement: .principal) {
                        Text(title)
                            .font(font)
                            .foregroundStyle(CinemaColor.onSurface)
                            .lineLimit(1)
                            .opacity(shows ? 1 : 0)
                            .animation(CinemaMotion.gated(CinemaMotion.barTitleFade, enabled: motionEnabled), value: shows)
                            .accessibilityHidden(isNavigationTitle || !shows)
                    }
                }
            }
    }
}
#endif
