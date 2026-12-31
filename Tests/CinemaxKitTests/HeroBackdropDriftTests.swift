import Testing
import UIKit
@testable import Cinemax

/// Light-mode hero (recette 2026-11-15): Home and the library show their
/// backdrop with no shade on iOS; dark mode, tvOS and the fiche keep the
/// gradient — see `HeroBackdropShade`.
@Suite("Hero backdrop shade")
struct HeroBackdropShadeTests {
    @Test("only a light-mode iOS hero that opts in loses its gradient")
    func resolve() {
        #expect(HeroBackdropShade.resolve(isLight: true, clearInLightMode: true, isTV: false) == .none)
        #expect(HeroBackdropShade.resolve(isLight: false, clearInLightMode: true, isTV: false) == .gradient)
        #expect(HeroBackdropShade.resolve(isLight: true, clearInLightMode: false, isTV: false) == .gradient)
        #expect(HeroBackdropShade.resolve(isLight: true, clearInLightMode: true, isTV: true) == .gradient)
    }
}

/// Light-mode hero text (recette 2026-11-15, owner's choice « 3 »): the
/// text block takes the dark-mode look over a dark backdrop and keeps the
/// page's light tokens over a light one — see `HeroTextTone`.
@Suite("Hero text tone")
struct HeroTextToneTests {
    @Test("a black or saturated dark backdrop takes light text")
    func darkBackdrop() {
        #expect(HeroTextTone.resolve(red: 0, green: 0, blue: 0) == .onDark)
        #expect(HeroTextTone.resolve(red: 0.25, green: 0.12, blue: 0.4) == .onDark)
    }

    @Test("a white or pale backdrop keeps the page's dark text")
    func lightBackdrop() {
        #expect(HeroTextTone.resolve(red: 1, green: 1, blue: 1) == .standard)
        #expect(HeroTextTone.resolve(red: 0.92, green: 0.92, blue: 0.93) == .standard)
    }

    /// Decided on the meta line's grey, the block's weakest text: on a mid
    /// green (L ≈ 0.19) the dark title read, « 0m » in grey did not.
    @Test("the tone flips where the light meta grey starts to read better than the dark one")
    func threshold() {
        // #808080 (L ≈ 0.22): dark grey 1.81:1, light grey 1.72:1 → dark.
        #expect(HeroTextTone.resolve(red: 0x80 / 255.0, green: 0x80 / 255.0, blue: 0x80 / 255.0) == .standard)
        // #777777 (L ≈ 0.18): light grey 1.95:1 against dark 1.59:1 → light.
        #expect(HeroTextTone.resolve(red: 0x77 / 255.0, green: 0x77 / 255.0, blue: 0x77 / 255.0) == .onDark)
        // The bench's mid green #2E8A3A (L ≈ 0.19) → light.
        #expect(HeroTextTone.resolve(red: 0x2E / 255.0, green: 0x8A / 255.0, blue: 0x3A / 255.0) == .onDark)
    }

    /// A 16:9 backdrop in a portrait phone hero is cropped SIDEWAYS (centred):
    /// only its middle shows, and the text sits on that middle's lower left.
    @Test("a wide image in a portrait hero samples the visible middle, low and left")
    func wideImageSample() throws {
        let rect = try #require(HeroTextTone.sampleRect(imageSize: CGSize(width: 1920, height: 1080),
                                           heroSize: CGSize(width: 402, height: 480)))
        let visible = (402.0 / 480.0) / (1920.0 / 1080.0)
        #expect(abs(rect.minX - (1 - visible) / 2) < 0.001)
        #expect(abs(rect.width - visible * 0.8) < 0.001)
        #expect(abs(rect.minY - 0.55) < 0.001)
        #expect(abs(rect.maxY - 1) < 0.001)
    }

    /// A backdrop narrower than the hero (iPad landscape) is cropped
    /// VERTICALLY and anchored to the TOP (`heroBackdropBleed`), so the text
    /// sits over the lower part of the image's visible top band.
    @Test("a tall image in a wide hero samples the top band's lower left")
    func tallImageSample() throws {
        let rect = try #require(HeroTextTone.sampleRect(imageSize: CGSize(width: 1600, height: 1000),
                                           heroSize: CGSize(width: 1200, height: 460)))
        let visible = (1600.0 / 1000.0) / (1200.0 / 460.0)
        #expect(abs(rect.minX) < 0.001)
        #expect(abs(rect.width - 0.8) < 0.001)
        #expect(abs(rect.minY - visible * 0.55) < 0.001)
        #expect(abs(rect.maxY - visible) < 0.001)
    }

    /// Chernobyl (recette 2026-11-15): over an unshaded image the meta line's
    /// GREY (rating, year, genre) read far worse than the title next to it —
    /// so over an image it takes the title's colour, sharpened by a tight
    /// shadow when it is light. Under dark mode's gradient it stays grey.
    @Test("over an image the meta line takes the title's colour")
    func metaLineStyle() {
        #expect(HeroTextTone.metaStyle(over: nil) == .init(usesPrimaryText: false, sharpShadow: false))
        #expect(HeroTextTone.metaStyle(over: .standard) == .init(usesPrimaryText: true, sharpShadow: false))
        #expect(HeroTextTone.metaStyle(over: .onDark) == .init(usesPrimaryText: true, sharpShadow: true))
    }

    /// The iPhone's picture starts above the hero, behind the bars: the crop is
    /// the taller box's, the text still over the hero's own lower 45 %.
    @Test("a picture that runs up behind the bars is sampled where the text stands")
    func extendedPictureSample() throws {
        let image = CGSize(width: 1920, height: 1080), hero = CGSize(width: 402, height: 360)
        let rect = try #require(HeroTextTone.sampleRect(imageSize: image, heroSize: hero, topExtension: 116))
        let visible = (402.0 / 476.0) / (1920.0 / 1080.0)
        #expect(abs(rect.minX - (1 - visible) / 2) < 0.001)
        #expect(abs(rect.width - visible * 0.8) < 0.001)
        #expect(abs(rect.height - 360 * 0.45 / 476) < 0.001)
        #expect(abs(rect.maxY - 1) < 0.001)
    }

    /// The picture runs on below the hero (`HeroFade`): the text still stands
    /// over the hero's own lower 45 %, no longer over the picture's.
    @Test("a picture that runs on below the hero is sampled where the text stands")
    func pictureBelowSample() throws {
        let image = CGSize(width: 1920, height: 1080), hero = CGSize(width: 402, height: 360)
        let rect = try #require(HeroTextTone.sampleRect(
            imageSize: image, heroSize: hero, topExtension: 116, bottomExtension: 60))
        let visible = (402.0 / 536.0) / (1920.0 / 1080.0)
        #expect(abs(rect.width - visible * 0.8) < 0.001)
        #expect(abs(rect.minY * 536 - (116 + 360 * 0.55)) < 0.001)
        #expect(abs(rect.maxY * 536 - (116 + 360)) < 0.001)
    }

    @Test("a degenerate size samples nothing")
    func degenerate() {
        #expect(HeroTextTone.sampleRect(imageSize: .zero, heroSize: CGSize(width: 400, height: 400)) == nil)
        #expect(HeroTextTone.sampleRect(imageSize: CGSize(width: 10, height: 10), heroSize: .zero) == nil)
    }
}

#if os(iOS)
/// The end of a hero's picture (owner's choice « Fondu long », 2026-12-30).
@Suite("Hero fade")
struct HeroFadeTests {
    @Test("whole at its start, gone at its end, never coming back in between")
    func curve() {
        #expect(HeroFade.remaining(at: 0) == 1)
        #expect(HeroFade.remaining(at: 1) == 0)
        #expect(HeroFade.remaining(at: -1) == 1)
        #expect(HeroFade.remaining(at: 2) == 0)
        let steps = (0...50).map { HeroFade.remaining(at: Double($0) / 50) }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 >= $1 })
    }

    /// The first row's « Tout voir », in the accent, starts 36 pt under an
    /// iPad hero and 39 pt under an iPhone's (measured): a black picture in light mode, a
    /// white one in dark mode, are the worst grounds the fade leaves there.
    @Test("« Tout voir » reads over the end of a black and of a white picture, every accent")
    func viewAllReads() throws {
        // (free room under the buttons, distance to the label) — iPhone, iPad
        // Home, iPad library; dark mode's iPad row stands 16 pt higher.
        // Then the smallest app text (80 %), whose label starts higher.
        let places: [(foot: Double, light: Double, dark: Double)] = [
            (47, 39, 39), (44, 36, 20), (26, 36, 20),
            (47, 38, 38), (44, 34, 18), (26, 34, 18)
        ]
        let halloween = try #require(SeasonalThemeCatalogue.theme(id: "halloween")).accent
        let palettes = AccentOption.cyclingCases.map(\.palette) + [halloween]
        for place in places {
            for isLight in [true, false] {
                let below = Double(HeroFade.below(isLight: isLight))
                let distance = isLight ? place.light : place.dark
                let left = HeroFade.remaining(at: (place.foot + distance) / (place.foot + below))
                    * (isLight ? 1 : 1 - HeroFade.shadeShare)
                let page = isLight ? 247.0 : 14.0, picture = isLight ? 0.0 : 255.0
                let grey = UInt((page + (picture - page) * left).rounded())
                let ground = AccentLabelContrast.luminance(hex: grey << 16 | grey << 8 | grey)
                for palette in palettes {
                    let accent = AccentLabelContrast.luminance(hex: isLight ? palette.accentLight : palette.accentDark)
                    let ratio = AccentLabelContrast.contrast(accent, ground)
                    #expect(ratio >= 4.5, "foot \(place.foot), \(distance) pt down, light \(isLight): \(ratio)")
                }
            }
        }
    }
}
#endif

#if os(tvOS)
/// The Apple TV's Home hero (owner's choice « B » / « Clair 1 », 2026-12-21).
@Suite("tvOS Home hero")
struct HomeTVHeroTests {
    @Test("dark mode is always shaded; in light mode only a dark image is, on the text's side")
    func shade() {
        #expect(HomeHeroShade.resolve(isLight: false, tone: .onDark) == .cinema)
        #expect(HomeHeroShade.resolve(isLight: false, tone: .standard) == .cinema)
        #expect(HomeHeroShade.resolve(isLight: true, tone: .onDark) == .side)
        #expect(HomeHeroShade.resolve(isLight: true, tone: .standard) == .none)
    }

    @Test("the synopsis gives way before the title shrinks, and only the smallest title may be cut")
    func fitOrder() {
        let all = HomeHeroFit.candidates(hasOverview: true)
        #expect(all.count == HomeHeroFit.titleScales.count * 2)
        #expect(all[0] == HomeHeroFit(titleScale: 1, showsOverview: true, titleLineLimit: nil))
        #expect(all[1] == HomeHeroFit(titleScale: 1, showsOverview: false, titleLineLimit: nil))
        #expect(all.map(\.titleScale) == all.map(\.titleScale).sorted(by: >))
        #expect(all.last == HomeHeroFit(titleScale: 0.5, showsOverview: false, titleLineLimit: 2))
        #expect(all.filter { $0.titleLineLimit != nil }.allSatisfy { $0.titleScale == 0.5 })
        #expect(HomeHeroFit.candidates(hasOverview: false).allSatisfy { !$0.showsOverview })
    }

    @Test("a logo shrinks before the synopsis goes, and shrinks again without it")
    func logoFitOrder() {
        let all = HomeHeroFit.candidates(hasOverview: true, hasLogo: true)
        #expect(all.map(\.titleScale) == HomeHeroFit.logoScales + HomeHeroFit.logoScales)
        #expect(all.map(\.showsOverview) == [true, true, true, false, false, false])
        #expect(HomeHeroFit.candidates(hasOverview: false, hasLogo: true).map(\.titleScale) == HomeHeroFit.logoScales)
    }

    @Test("Films and Séries give the hero the second title line and the year of their posters")
    func cutPosterRow() {
        for scale in [CGFloat(1), 1.2, 1.4] {
            let cut = HomeHeroGeometry.heroHeight(firstRow: .posterCut, textScale: scale)
            #expect(cut > HomeHeroGeometry.heroHeight(firstRow: .poster, textScale: scale))
            #expect(cut <= CinemaTVLayout.homeHeroHeight)
        }
    }

    @Test("under the hub's pinned pills the hero gives their height back, down to its own floor")
    func heightUnderAnInset() {
        let plain = HomeHeroGeometry.heroHeight(firstRow: .poster, textScale: 1)
        #expect(HomeHeroGeometry.heroHeight(firstRow: .poster, textScale: 1, topInset: 40) == plain - 40)
        #expect(HomeHeroGeometry.heroHeight(firstRow: .poster, textScale: 1.4, topInset: 90) == HomeHeroGeometry.insetMinHeight)
        // The straight edge of light mode stays at the hero's foot.
        #expect(HomeHeroGeometry.lightHeight(heroHeight: 300, topInset: 90) == CinemaTVLayout.tabBarInset + 90 + 300)
    }

    @Test("the measured part follows the text down under an inset")
    func sampleUnderAnInset() throws {
        let size = CGSize(width: 3840, height: 2160)
        let rect = try #require(HomeHeroGeometry.sampleRect(imageSize: size, heroHeight: 320, topInset: 90))
        let top = HomeHeroGeometry.lightTop(heroHeight: 320, topInset: 90)
        #expect(abs(rect.minY * 1080 - top - CinemaTVLayout.tabBarInset - 90) < 0.01)
        #expect(abs(rect.height * 1080 - (320 - CinemaTVLayout.homeHeroButtonsBottom)) < 0.01)
    }

    @Test("the hero leaves the first row whole, and never grows past its size nor under its floor")
    func height() {
        #expect(HomeHeroGeometry.heroHeight(firstRow: .wide, textScale: 1) == CinemaTVLayout.homeHeroHeight)
        #expect(HomeHeroGeometry.heroHeight(firstRow: .wide, textScale: 0.8) == CinemaTVLayout.homeHeroHeight)
        let posters = HomeHeroGeometry.heroHeight(firstRow: .poster, textScale: 1)
        #expect(posters < HomeHeroGeometry.heroHeight(firstRow: .live, textScale: 1))
        #expect(posters > CinemaTVLayout.homeHeroMinHeight)
        #expect(HomeHeroGeometry.heroHeight(firstRow: .wide, textScale: 1.4) < CinemaTVLayout.homeHeroHeight)
        #expect(HomeHeroGeometry.heroHeight(firstRow: .poster, textScale: 1.4) == CinemaTVLayout.homeHeroMinHeight)
    }

    @Test("the measured part of a 16:9 image is the one under the text and buttons")
    func sampleOnScreen() throws {
        let height = CinemaTVLayout.homeHeroHeight
        let rect = try #require(HomeHeroGeometry.sampleRect(imageSize: CGSize(width: 3840, height: 2160), heroHeight: height))
        let top = HomeHeroGeometry.lightTop(heroHeight: height)
        // Back to the screen, where the light window shows the image `top` lower.
        #expect(abs(rect.minX * 1920 - CinemaTVLayout.screenPagePadding) < 0.01)
        #expect(abs(rect.width * 1920 - CinemaTVLayout.homeHeroTextMaxWidth) < 0.01)
        #expect(abs(rect.minY * 1080 - top - CinemaTVLayout.tabBarInset) < 0.01)
        #expect(abs(rect.maxY * 1080 - top - (HomeHeroGeometry.lightHeight(heroHeight: height)
                                              - CinemaTVLayout.homeHeroButtonsBottom)) < 0.01)
    }

    @Test("a hero taller than its text (the TV tab's) is measured under the text only, down to the same foot")
    func sampleUnderTheTextOnly() throws {
        let size = CGSize(width: 3840, height: 2160), height = CinemaTVLayout.heroHeight
        let whole = try #require(HomeHeroGeometry.sampleRect(imageSize: size, heroHeight: height))
        let text = try #require(HomeHeroGeometry.sampleRect(imageSize: size, heroHeight: height, textTop: 451))
        #expect(abs((text.minY - whole.minY) * 1080 - 451) < 0.01)
        #expect(abs(text.maxY - whole.maxY) < 0.0001)
    }

    @Test("an image of another shape is measured where the centred fill puts it, always inside itself")
    func sampleOtherShapes() throws {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        for size in [CGSize(width: 1000, height: 1000), CGSize(width: 3000, height: 1000), CGSize(width: 320, height: 180)] {
            for height in [CinemaTVLayout.homeHeroMinHeight, CinemaTVLayout.homeHeroHeight] {
                #expect(unit.contains(try #require(HomeHeroGeometry.sampleRect(imageSize: size, heroHeight: height))))
            }
        }
        // A square one overflows 420 pt above and below the screen.
        let square = try #require(HomeHeroGeometry.sampleRect(imageSize: CGSize(width: 1000, height: 1000), heroHeight: 476))
        let top = HomeHeroGeometry.lightTop(heroHeight: 476)
        #expect(abs(square.minY - (420 + top + CinemaTVLayout.tabBarInset) / 1920) < 0.0001)
        #expect(HomeHeroGeometry.sampleRect(imageSize: .zero, heroHeight: 476) == nil)
    }
}

/// The tvOS hero drift runs as a Core Animation animation on the backdrop's
/// image layer (render server), no longer as a SwiftUI `.repeatForever`
/// ticked on the main thread — see `HeroDrift`.
@MainActor
@Suite("Hero backdrop drift")
struct HeroBackdropDriftTests {
    private func hosted() -> (UIWindow, DriftingBackdropView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let view = DriftingBackdropView(frame: window.bounds)
        window.addSubview(view)
        return (window, view)
    }

    @Test("Drifting adds the layer animation")
    func driftAddsAnimation() {
        let (window, view) = hosted()
        view.setDrifting(true)
        let animation = view.imageView.layer.animation(forKey: HeroDrift.animationKey) as? CABasicAnimation
        #expect(animation?.keyPath == "transform.scale")
        #expect(animation?.toValue as? CGFloat == HeroDrift.scale)
        #expect(animation?.autoreverses == true)
        #expect(animation?.repeatCount == .infinity)
        _ = window
    }

    @Test("Motion off removes it")
    func motionOffRemovesAnimation() {
        let (window, view) = hosted()
        view.setDrifting(true)
        view.setDrifting(false)
        #expect(view.imageView.layer.animation(forKey: HeroDrift.animationKey) == nil)
        _ = window
    }

    @Test("Off-window, the drift waits for the window")
    func driftWaitsForWindow() {
        let view = DriftingBackdropView(frame: .zero)
        view.setDrifting(true)
        #expect(view.imageView.layer.animation(forKey: HeroDrift.animationKey) == nil)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.addSubview(view)
        #expect(view.imageView.layer.animation(forKey: HeroDrift.animationKey) != nil)
    }

    @Test("A failed load retries on the next window entry")
    func failedLoadRetriesOnWindowEntry() async {
        let view = DriftingBackdropView(frame: .zero)
        view.load(URL(fileURLWithPath: "/nonexistent/cinemax-hero-\(UUID().uuidString).jpg"))
        await view.loadTask?.value
        #expect(view.hasFailedLoad)
        #expect(view.imageView.image == nil)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.addSubview(view)
        #expect(!view.hasFailedLoad)
        #expect(view.loadTask != nil)
        await view.loadTask?.value
        #expect(view.hasFailedLoad)
    }

    @Test("The same URL again is not refetched")
    func sameURLIsNoOp() async {
        let view = DriftingBackdropView(frame: .zero)
        let url = URL(fileURLWithPath: "/nonexistent/cinemax-hero-\(UUID().uuidString).jpg")
        view.load(url)
        await view.loadTask?.value
        view.load(url)
        #expect(view.hasFailedLoad)
    }

    @Test("The backdrop never takes a touch or focus")
    func backdropIsInert() {
        let view = DriftingBackdropView(frame: .zero)
        #expect(!view.isUserInteractionEnabled)
        #expect(view.clipsToBounds)
    }
}
#endif
