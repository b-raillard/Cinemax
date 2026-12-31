import SwiftUI
import UIKit
import Nuke

/// A full-bleed hero backdrop. iOS: a plain `CinemaLazyImage` (its heroes
/// rotate instead — see `HomeScreen`). tvOS: the same image with a very slow
/// scale drift, so a hero that never changes for the life of the screen still
/// has some life, without moving anything the remote can aim at.
///
/// The fallback colour sits BEHIND the image, so a missing or failed backdrop
/// reads exactly like `CinemaLazyImage(fallbackIcon: nil)` did.
struct HeroBackdropImage: View {
    let url: URL?
    var fallbackBackground: Color = CinemaColor.surfaceContainerLow

    #if os(tvOS)
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    #endif

    var body: some View {
        #if os(tvOS)
        fallbackBackground
            .overlay { DriftingBackdropRepresentable(url: url, drifting: motionEnabled) }
        #else
        // No fade: the iOS Home hero crossfades between candidates itself.
        CinemaLazyImage(url: url, fallbackIcon: nil, fallbackBackground: fallbackBackground, fadesIn: false)
        #endif
    }
}

extension View {
    /// The backdrop layer of a full-bleed hero (image or fallback): hosted in a
    /// `Color.clear` the size of the hero, drawn with the hero gradient over
    /// it, and on iOS run under the HORIZONTAL safe area — and `topExtension`
    /// points up, under the status and navigation bars (the fiche, which has no
    /// title of its own up there; the screen measures its own top inset, since
    /// inside the scroll view the hero reports none).
    /// The hero's text stays in the page column; the hero's sizing driver must
    /// NOT clip, or it cuts the bleed back.
    ///
    /// - The `Color.clear` host is the hero RULE's sizing-driver pattern: a
    ///   `.fill` image reports its FILLED size, so clipped to its own frame it
    ///   outgrew a clamped hero (iPhone Duo closed in landscape: 332 pt of image
    ///   in a 289 pt hero) and spilled under the nav title and the first rail.
    /// - The GRADIENT is drawn on that host, never on the image: on the image
    ///   it ended where the image ended, below a clamped hero, and the hero met
    ///   the page with a hard edge instead of fading into it.
    /// - On iOS the image is anchored to the TOP of the box when it must be
    ///   cropped vertically (a landscape phone, an iPad): centred, a short hero
    ///   cut the heads off. A portrait phone crops sideways and is unchanged.
    ///   tvOS keeps the centred crop and its overscan margins.
    ///
    /// Without the bleed the image stopped dead at the safe-area edge while the
    /// rails below slid under it: the iPhone Duo's right-hand column (status +
    /// vertical tab bar) and the notch side of any iPhone in landscape.
    /// `parallax` (iOS, the fiche): the image inside the box scrolls at 55 %
    /// of the page (`ScrollMotion.parallaxOffset`); the box, its gradient and
    /// its clip do not move.
    ///
    /// `runsBelow` (iOS): the layer runs on below the hero by `HeroFade.below`,
    /// for a caller that ends it with `heroPictureEnd`.
    ///
    /// `clearInLightMode`: Home's and the library's heroes draw NO gradient
    /// in light mode on iOS — see `HeroBackdropShade`.
    ///
    /// `shaded: false` (iOS): no gradient in either theme, the caller draws its
    /// own — the iPad's hero (`TabletHero`), which also runs its shade through here.
    func heroBackdropBleed(
        topExtension: CGFloat = 0, runsBelow: Bool = false, parallax: Bool = false, clearInLightMode: Bool = false, shaded: Bool = true
    ) -> some View {
        modifier(HeroBackdropBleed(
            topExtension: topExtension, runsBelow: runsBelow, parallax: parallax, clearInLightMode: clearInLightMode, shaded: shaded))
    }

    /// The glass behind a hero's « Plus d'infos » (Home and the library), with
    /// its light-mode edge — see `HeroSecondaryButtonBackground`.
    @MainActor
    func heroSecondaryButtonBackground() -> some View {
        modifier(HeroSecondaryButtonBackground())
    }
}

/// What shades a hero backdrop. In dark mode `CinemaGradient.heroOverlay`
/// (a black wash from 0.4 to opaque) is the cinema look. In LIGHT mode the same
/// gradient is a WHITE wash: it bleached Home's backdrop to a pale ghost and
/// left « Plus d'infos » with no edge (recette 2026-11-15, C9). A dark veil
/// under a white fade, a hero kept dark, a glass card under the text and a
/// fade on the bottom half only were built and compared on the simulator; the
/// owner chose NO shade at all — the image as it is — for Home and the library
/// on iOS; it dissolves into the page by itself (`HeroFade`). tvOS and the fiche
/// keep the gradient: nobody looked at tvOS, and the fiche's backdrop runs up
/// under the status bar, whose dark light-mode glyphs need its light top.
enum HeroBackdropShade: Equatable {
    case gradient
    case none

    nonisolated static func resolve(isLight: Bool, clearInLightMode: Bool, isTV: Bool) -> Self {
        isLight && clearInLightMode && !isTV ? .none : .gradient
    }
}

/// The fill behind a hero's « Plus d'infos »: the glass it always had, plus,
/// in light mode, a light `onSurface` edge (1 pt at `lightEdgeOpacity`) —
/// glass on an unshaded light image had no visible outline at all. The
/// owner's choice among four (recette 2026-11-15: edge / thicker glass + white
/// rim / white pill / dark glass); the one documented exception to « no 1px
/// borders » besides the dashed missing-title outline. Dark mode is unchanged.
struct HeroSecondaryButtonBackground: ViewModifier {
    nonisolated static let lightEdgeOpacity: Double = 0.35

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: CinemaRadius.large)
        content
            .background(.ultraThinMaterial)
            .clipShape(shape)
            .overlay {
                if colorScheme == .light {
                    shape.strokeBorder(CinemaColor.onSurface.opacity(Self.lightEdgeOpacity), lineWidth: 1)
                }
            }
    }
}

/// See `heroBackdropBleed(topExtension:)`. Two mechanisms, because the inset
/// reaches the hero in two forms (measured on the iPhone Duo closed,
/// 2026-10-07):
/// - in portrait the right-hand column is a true safe area OUTSIDE the hero's
///   frame, and `.ignoresSafeArea` extends into it;
/// - in landscape the tab content is laid out 594 pt wide on a 678 pt window
///   and STILL reports an 84 pt trailing inset inside that frame, so there is
///   nothing for `.ignoresSafeArea` to extend into — the layer is widened by
///   the reported inset instead (negative padding) and draws past the frame.
private struct HeroBackdropBleed: ViewModifier {
    let topExtension: CGFloat
    var runsBelow = false
    var parallax: Bool = false
    var clearInLightMode: Bool = false
    var shaded = true
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @State private var reportedInsets = EdgeInsets()
    #endif

    private var shade: HeroBackdropShade {
        #if os(tvOS)
        let isTV = true
        #else
        let isTV = false
        #endif
        return HeroBackdropShade.resolve(isLight: colorScheme == .light, clearInLightMode: clearInLightMode, isTV: isTV)
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        Color.clear
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { reportedInsets = $0 }
            .overlay {
                Color.clear
                    .overlay(alignment: .top) {
                        // The box starts `topExtension` above the hero, so the
                        // hero's own top is the image's minY + topExtension.
                        content.visualEffect { [parallax, topExtension] view, proxy in
                            view.offset(y: parallax
                                ? ScrollMotion.parallaxOffset(minY: proxy.frame(in: .scrollView).minY + topExtension) : 0)
                        }
                    }
                    .overlay {
                        if shaded, shade == .gradient {
                            if runsBelow {
                                HeroFade.shade(
                                    CinemaColor.surface, from: CinemaGradient.heroOverlayTopOpacity,
                                    to: CinemaGradient.heroOverlayBottomOpacity, isLight: colorScheme == .light
                                )
                                .allowsHitTesting(false)
                            } else {
                                CinemaGradient.heroOverlay.allowsHitTesting(false)
                            }
                        }
                    }
                    .ignoresSafeArea(edges: .horizontal)
                    .clipped()
                    .padding(.leading, -reportedInsets.leading)
                    .padding(.trailing, -reportedInsets.trailing)
                    .padding(.top, -topExtension)
                    .padding(.bottom, runsBelow ? -HeroFade.below(isLight: colorScheme == .light) : 0)
            }
        #else
        Color.clear
            .overlay { content }
            .overlay { CinemaGradient.heroOverlay.allowsHitTesting(false) }
            .clipped()
        #endif
    }
}

#if os(tvOS)
/// The drift's shape: 1.08 over 24 s, autoreversing — about 0.3 % of the frame
/// per second.
enum HeroDrift {
    static let scale: CGFloat = 1.08
    static let period: CFTimeInterval = 24
    static let animationKey = "cinemax.hero.drift"

    /// A Core Animation drift, run by the render server. It was a SwiftUI
    /// `.repeatForever` `scaleEffect` until lot 8 (2026-09-26): SwiftUI ticks
    /// such an animation on the MAIN thread every frame, and on the Apple TV
    /// 4K (A15) the idle Home spent ~1,600 main-thread samples per 15 s on it
    /// (re-committing the transaction and re-rasterising the hero's text)
    /// against 42 with motion effects off — a constant ~10–12 % CPU for a
    /// screen nobody touches. Measured in Instruments, numbers in PR / audit §11.
    static func makeAnimation() -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "transform.scale")
        animation.fromValue = 1.0
        animation.toValue = scale
        animation.duration = period
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Survives the app going to the background and the view leaving its
        // window; `DriftingBackdropView` still re-adds it on window entry in
        // case the system stripped it.
        animation.isRemovedOnCompletion = false
        return animation
    }
}

private struct DriftingBackdropRepresentable: UIViewRepresentable {
    let url: URL?
    let drifting: Bool

    func makeUIView(context: Context) -> DriftingBackdropView { DriftingBackdropView() }

    func updateUIView(_ view: DriftingBackdropView, context: Context) {
        view.load(url)
        view.setDrifting(drifting)
    }

    static func dismantleUIView(_ view: DriftingBackdropView, coordinator: ()) {
        view.cancelLoad()
    }
}

/// A clipping container whose image view carries the drift. A plain `UIView`
/// root on purpose: an image view as the representable's root would report the
/// image's pixel size as its intrinsic size and push back on the hero's frame.
final class DriftingBackdropView: UIView {
    let imageView = UIImageView()
    private var requestedURL: URL?
    /// The in-flight fetch — internal so a test can await it.
    private(set) var loadTask: Task<Void, Never>?
    /// The last fetch failed; the next window entry retries it — what
    /// `LazyImage` did on every appear, so a backdrop that failed on a flaky
    /// link heals on the next tab switch or pop instead of staying blank.
    private(set) var hasFailedLoad = false
    private(set) var isDrifting = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.frame = bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Same pipeline and same plain `ImageRequest(url:)` as `LazyImage`, so the
    /// backdrop hits the cache entry the prefetcher and the iOS hero warm.
    /// A repeated URL is a no-op: `updateUIView` runs on every parent update.
    func load(_ url: URL?) {
        guard url != requestedURL else { return }
        requestedURL = url
        startLoad()
    }

    private func startLoad() {
        loadTask?.cancel()
        loadTask = nil
        hasFailedLoad = false
        guard let url = requestedURL else {
            imageView.image = nil
            return
        }
        if let cached = ImagePipeline.shared.cache[url] {
            imageView.image = cached.image
            return
        }
        imageView.image = nil
        loadTask = Task { [weak self] in
            let image = try? await ImagePipeline.shared.image(for: url)
            guard let self, !Task.isCancelled, self.requestedURL == url else { return }
            if let image {
                self.imageView.image = image
            } else {
                self.hasFailedLoad = true
            }
        }
    }

    func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    func setDrifting(_ drifting: Bool) {
        guard drifting != isDrifting else { return }
        isDrifting = drifting
        applyDrift()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, hasFailedLoad { startLoad() }
        applyDrift()
    }

    private func applyDrift() {
        let layer = imageView.layer
        if isDrifting, window != nil {
            if layer.animation(forKey: HeroDrift.animationKey) == nil {
                layer.add(HeroDrift.makeAnimation(), forKey: HeroDrift.animationKey)
            }
        } else if !isDrifting {
            layer.removeAnimation(forKey: HeroDrift.animationKey)
        }
    }
}
#endif
