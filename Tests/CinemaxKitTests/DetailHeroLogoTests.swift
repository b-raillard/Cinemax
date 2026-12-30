import Testing
import CoreGraphics
import UIKit
import JellyfinAPI
@testable import Cinemax

/// Jellyfin lists a person once per credit, so someone who plays two roles —
/// or directs and acts — came twice with the same id. `ForEach` then rendered
/// one view for the duplicated identity: a hole in the cast row and a role
/// that changed from launch to launch (recette 2026-10-26, FIC-08-A2).
@Suite("Fiche cast cards")
struct CastCardTests {
    @Test("one card per person, actor credit first, roles joined, id-less credits dropped")
    func dedupes() {
        let people = [
            BaseItemPerson(id: "a", name: "Ana", role: "Rôle 1", type: .actor),
            BaseItemPerson(id: "b", name: "Ben", role: "Director", type: .director),
            BaseItemPerson(id: "a", name: "Ana", role: "Rôle 2", type: .actor),
            BaseItemPerson(id: nil, name: "Sans id", role: "X", type: .actor),
            BaseItemPerson(id: "", name: "Vide", role: "Y", type: .actor),
            BaseItemPerson(id: "b", name: "Ben", role: "Lui-même", type: .actor),
            BaseItemPerson(id: "a", name: "Ana", role: "Rôle 1", type: .actor),
        ]
        let cards = MediaDetailCastSection.cards(from: people)
        #expect(cards.map(\.id) == ["a", "b"])
        #expect(cards.map(\.role) == ["Rôle 1 / Rôle 2", "Lui-même"])
        #expect(cards.map(\.type) == [.actor, .actor])
    }

    @Test("the row keeps at most 20 people, counted after de-duplication")
    func capsAfterDedup() {
        let people = (0..<30).flatMap { index in
            [BaseItemPerson(id: "p\(index)", name: "P\(index)", role: "A", type: .actor),
             BaseItemPerson(id: "p\(index)", name: "P\(index)", role: "B", type: .actor)]
        }
        let cards = MediaDetailCastSection.cards(from: people)
        #expect(cards.count == 20)
        #expect(Set(cards.compactMap(\.id)).count == 20)
    }
}

/// Locks when the iOS fiche swaps its text title for the work's logo (#180),
/// and how tall that logo may be. The swap is keyed on the MEASURED hero width,
/// not the size class, because an iPhone in landscape is still `.compact`.
@Suite("Detail hero logo sizing")
struct DetailHeroLogoTests {

    @Test("iPhone portrait keeps the text title")
    func narrowHeroHasNoLogo() {
        #expect(AdaptiveLayout.detailLogoHeight(forHero: CGSize(width: 402, height: 310)) == nil)
    }

    @Test("the width threshold is inclusive")
    func thresholdIsInclusive() {
        #expect(AdaptiveLayout.detailLogoHeight(forHero: CGSize(width: 599.5, height: 460)) == nil)
        #expect(AdaptiveLayout.detailLogoHeight(forHero: CGSize(width: 600, height: 460)) == 96)
    }

    @Test("an iPad hero gets the full 0.6 × tvOS height")
    func iPadGetsFullHeight() {
        #expect(AdaptiveLayout.detailLogoHeight(forHero: CGSize(width: 820, height: 460)) == 96)
    }

    @Test("a clamped landscape hero shrinks the logo instead of clipping the badges")
    func shortHeroCapsTheLogo() {
        // iPhone in landscape: the hero clamps to ~200 pt of a short viewport.
        let height = AdaptiveLayout.detailLogoHeight(forHero: CGSize(width: 874, height: 200))
        #expect(height.map { abs($0 - 60) < 0.001 } == true)
    }
}

/// The scroll-linked effects of the fiche hero and of the media rows: pure
/// math, so the views only read it (spec 2026-11-14, `parallaxe` / `rangee`).
@Suite("Scroll motion")
struct ScrollMotionTests {
    @Test("parallax, hero title fade, bar title and row edge recede")
    func scrollMotionMath() {
        // The backdrop moves down by 45 % of the upward scroll, never on overscroll.
        #expect(ScrollMotion.parallaxOffset(minY: -100) == 45)
        #expect(ScrollMotion.parallaxOffset(minY: 30) == 0)
        // Pulled down, an iPhone hero's picture keeps its top at the screen's.
        #expect(ScrollMotion.stretch(minY: 119, height: 476) == 1.25)
        #expect(ScrollMotion.stretch(minY: -40, height: 476) == 1)
        #expect(ScrollMotion.stretch(minY: 40, height: 0) == 1)
        // The hero text fades over the LAST 90 pt before the hero is gone, so
        // the bar title takes over without a stretch with no title at all.
        #expect(ScrollMotion.heroTitleOpacity(scrolled: 0, heroHeight: 400) == 1)
        #expect(ScrollMotion.heroTitleOpacity(scrolled: 310, heroHeight: 400) == 1)
        #expect(ScrollMotion.heroTitleOpacity(scrolled: 355, heroHeight: 400) == 0.5)
        #expect(ScrollMotion.heroTitleOpacity(scrolled: 400, heroHeight: 400) == 0)
        #expect(ScrollMotion.heroTitleOpacity(scrolled: 500, heroHeight: 400) == 0)
        #expect(ScrollMotion.heroTitleOpacity(scrolled: -40, heroHeight: 400) == 1)
        // The bar title appears once the hero has scrolled away.
        #expect(!ScrollMotion.showsBarTitle(scrolled: 300, heroHeight: 400))
        #expect(ScrollMotion.showsBarTitle(scrolled: 420, heroHeight: 400))
        // A row's edge card recedes: full size at rest, 0.9 / 0.55 at the edge.
        #expect(ScrollMotion.edgeRecede(phase: 0).scale == 1)
        #expect(ScrollMotion.edgeRecede(phase: 0).opacity == 1)
        #expect(abs(ScrollMotion.edgeRecede(phase: 1).scale - 0.9) < 0.0001)
        #expect(abs(ScrollMotion.edgeRecede(phase: 1).opacity - 0.55) < 0.0001)
        #expect(ScrollMotion.edgeRecede(phase: -1).scale == ScrollMotion.edgeRecede(phase: 1).scale)
    }
}

/// The logo in place of the title in the Apple TV's heroes.
@MainActor
@Suite("Hero title logo")
struct TitleLogoTests {
    @Test("a film and a series draw their own logo, nothing when the server has none")
    func ownLogo() {
        for type in [BaseItemKind.movie, .series] {
            #expect(BaseItemDto(id: "a", imageTags: ["Logo": "t"], type: type).titleLogo == TitleLogo(itemId: "a", tag: "t"))
            #expect(BaseItemDto(id: "a", imageTags: ["Primary": "p"], type: type).titleLogo == nil)
            #expect(BaseItemDto(id: "a", imageTags: ["Logo": ""], type: type).titleLogo == nil)
        }
    }

    @Test("an episode draws its series' logo, never one of its own")
    func seriesLogo() {
        let episode = BaseItemDto(id: "e", parentLogoImageTag: "t", parentLogoItemID: "s", type: .episode)
        #expect(episode.titleLogo == TitleLogo(itemId: "s", tag: "t"))
        #expect(BaseItemDto(id: "e", imageTags: ["Logo": "x"], type: .episode).titleLogo == nil)
        #expect(BaseItemDto(id: "e", parentLogoItemID: "s", type: .episode).titleLogo == nil)
    }

    @Test("the logo's place is kept while it loads; only a failure hands it to the text")
    func phases() throws {
        let url = try #require(URL(string: "http://logo.test/\(UUID().uuidString)"))
        var state = TitleLogoState()
        #expect(!state.phase(for: nil).takesLogoBox)
        #expect(state.phase(for: url).takesLogoBox)
        #expect(state.phase(for: url).image == nil)
        state.settle(url, nil)
        #expect(!state.phase(for: url).takesLogoBox)
        state.settle(url, UIImage())
        #expect(state.phase(for: url).image != nil)
        // Another title starts over.
        let next = try #require(URL(string: "http://logo.test/\(UUID().uuidString)"))
        #expect(state.phase(for: next).takesLogoBox)
        #expect(state.phase(for: next).image == nil)
    }

    @Test("the logo's place stays empty until the verdict, and a refused logo is the text's place")
    func judged() {
        let loaded = TitleLogoState.Phase.loaded(UIImage())
        #expect(loaded.judged(keepsLogo: nil).takesLogoBox)
        #expect(loaded.judged(keepsLogo: nil).image == nil)
        #expect(loaded.judged(keepsLogo: true).image != nil)
        #expect(!loaded.judged(keepsLogo: false).takesLogoBox)
        // Known beforehand: the text at once, no empty box first.
        #expect(!TitleLogoState.Phase.loading.judged(keepsLogo: false).takesLogoBox)
        #expect(TitleLogoState.Phase.loading.judged(keepsLogo: true).takesLogoBox)
        #expect(!TitleLogoState.Phase.failed.judged(keepsLogo: true).takesLogoBox)
    }

    @Test("a logo's colour is that of what it draws, not of its transparent canvas")
    func averageOfAMark() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let mark = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 40), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let markImage = try #require(mark.cgImage)
        let mean = try #require(HeroTextTone.average(markImage, over: whole))
        #expect(mean.min() > 0.95)
        let empty = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10), format: format).image { _ in }
        let emptyImage = try #require(empty.cgImage)
        #expect(HeroTextTone.average(emptyImage, over: whole) == nil)
    }
}

/// Logos drawn as pictures, then measured as the heroes and the Top Shelf do.
@MainActor
enum DrawnLogo {
    /// Bars of `fill`, each edged with `outline`, on a transparent canvas.
    static func mark(_ fill: UIColor, outline: UIColor? = nil) throws -> LogoLegibility.Mark {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 700, height: 200), format: format).image { context in
            for x in stride(from: CGFloat(20), to: 680, by: 110) {
                let bar = CGRect(x: x, y: 20, width: 70, height: 160)
                (outline ?? fill).setFill()
                context.fill(bar)
                fill.setFill()
                context.fill(outline == nil ? bar : bar.insetBy(dx: 9, dy: 9))
            }
        }
        let drawn = try #require(image.cgImage)
        return try #require(LogoLegibility.measure(drawn))
    }

    static let gold = UIColor(red: 0.6, green: 0.45, blue: 0.27, alpha: 1)
    static let navy = UIColor(red: 0.05, green: 0.1, blue: 0.4, alpha: 1)
}

@MainActor
@Suite("Logo legibility")
struct LogoLegibilityTests {
    @Test("the measure leaves the transparent canvas out and sees both tones")
    func measure() throws {
        let white = try DrawnLogo.mark(.white)
        #expect(white.mean > 0.95 && white.dark > 0.95 && white.light > 0.95)
        let edged = try DrawnLogo.mark(.white, outline: .black)
        #expect(edged.dark < 0.1 && edged.light > 0.9)
        let empty = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in }
        let emptyImage = try #require(empty.cgImage)
        #expect(LogoLegibility.measure(emptyImage) == nil)
    }

    @Test("a logo too close to its ground gives way, unless the title would read no better")
    func keeps() throws {
        let navy = try DrawnLogo.mark(DrawnLogo.navy), white = try DrawnLogo.mark(.white)
        #expect(!LogoLegibility.keeps(navy, over: 0.03, text: 0.75))
        #expect(LogoLegibility.keeps(navy, over: 0.8, text: 0.01))
        #expect(LogoLegibility.keeps(white, over: 0.8, text: 0.75))
        #expect(!LogoLegibility.keeps(white, over: 0.8, text: 0.01))
    }
}

#if os(tvOS)
@MainActor
@Suite("Home hero look")
struct HomeHeroLookTests {
    private static let surface = SIMD3<Double>(repeating: 0.055)

    private func look(
        _ mark: LogoLegibility.Mark, isLight: Bool, picture: Double, width: CGFloat = 500
    ) -> HomeHeroLook {
        let grey = SIMD3<Double>(repeating: picture)
        return .resolve(isLight: isLight, picture: .init(underText: grey, underLogo: grey),
                        logo: TitleLogoMeasure(mark: mark, width: width), surface: Self.surface)
    }

    @Test("dark mode: over a dark picture, a navy or black logo gives way to the title")
    func darkMode() throws {
        for picture in [0.1, 0.3] {
            #expect(look(try DrawnLogo.mark(.white), isLight: false, picture: picture).keepsLogo)
            #expect(look(try DrawnLogo.mark(DrawnLogo.gold), isLight: false, picture: picture).keepsLogo)
            #expect(look(try DrawnLogo.mark(.white, outline: .black), isLight: false, picture: picture).keepsLogo)
            #expect(look(try DrawnLogo.mark(.black, outline: .white), isLight: false, picture: picture).keepsLogo)
            #expect(!look(try DrawnLogo.mark(DrawnLogo.navy), isLight: false, picture: picture).keepsLogo)
            #expect(!look(try DrawnLogo.mark(.black), isLight: false, picture: picture).keepsLogo)
        }
    }

    @Test("dark mode, light picture: white and two-tone logos stay, the others by the grey the shade makes of it")
    func darkModeLightPicture() throws {
        for width in [CGFloat(200), 700] {
            // Dark marks: only a wide black one reaches the picture's lighter
            // part. Gold reads at the dark side alone, not over the lighter one.
            #expect(!look(try DrawnLogo.mark(DrawnLogo.navy), isLight: false, picture: 1, width: width).keepsLogo)
            #expect(look(try DrawnLogo.mark(.black), isLight: false, picture: 1, width: width).keepsLogo == (width == 700))
            #expect(look(try DrawnLogo.mark(DrawnLogo.gold), isLight: false, picture: 1, width: width).keepsLogo == (width == 200))
            #expect(look(try DrawnLogo.mark(.white), isLight: false, picture: 1, width: width).keepsLogo)
            #expect(look(try DrawnLogo.mark(.white, outline: .black), isLight: false, picture: 1, width: width).keepsLogo)
            #expect(look(try DrawnLogo.mark(.black, outline: .white), isLight: false, picture: 1, width: width).keepsLogo)
        }
    }

    @Test("light mode, light picture: a white logo keeps its dark block, a dark one stands on the picture")
    func lightModeLightPicture() throws {
        #expect(look(try DrawnLogo.mark(.white), isLight: true, picture: 0.95) == .init(tone: .onDark, keepsLogo: true))
        #expect(look(try DrawnLogo.mark(.white), isLight: true, picture: 0.95, width: 700).keepsLogo)
        #expect(look(try DrawnLogo.mark(.white, outline: .black), isLight: true, picture: 0.95).keepsLogo)
        #expect(look(try DrawnLogo.mark(.black, outline: .white), isLight: true, picture: 0.95).keepsLogo)
        #expect(look(try DrawnLogo.mark(DrawnLogo.navy), isLight: true, picture: 0.95) == .init(tone: .standard, keepsLogo: true))
        #expect(look(try DrawnLogo.mark(.black), isLight: true, picture: 0.95) == .init(tone: .standard, keepsLogo: true))
        // Gold vanishes in the grey of the shade, but reads on the picture.
        #expect(look(try DrawnLogo.mark(DrawnLogo.gold), isLight: true, picture: 0.95) == .init(tone: .standard, keepsLogo: true))
    }

    @Test("light mode, dark picture: dark logos give way, under light text")
    func lightModeDarkPicture() throws {
        for fill in [DrawnLogo.navy, .black] {
            #expect(look(try DrawnLogo.mark(fill), isLight: true, picture: 0.2) == .init(tone: .onDark, keepsLogo: false))
        }
        for mark in try [DrawnLogo.mark(.white), DrawnLogo.mark(DrawnLogo.gold), DrawnLogo.mark(.black, outline: .white)] {
            #expect(look(mark, isLight: true, picture: 0.2) == .init(tone: .onDark, keepsLogo: true))
        }
    }

    @Test("without a logo the tone is the image's")
    func noLogo() {
        for (picture, tone) in [(0.95, HeroTextTone.standard), (0.2, .onDark)] {
            let grey = SIMD3<Double>(repeating: picture)
            #expect(HomeHeroLook.resolve(isLight: true, picture: .init(underText: grey, underLogo: grey), logo: nil,
                                         surface: Self.surface) == .init(tone: tone, keepsLogo: true))
        }
    }

    @Test("the side shade weakens with the width it is read over")
    func sideOpacity() {
        #expect(HomeHeroShade.none.sideOpacity(from: 0, to: 0.5) == 0)
        #expect(abs(HomeHeroShade.cinema.sideOpacity(from: 0, to: 0) - 0.9) < 0.001)
        #expect(HomeHeroShade.cinema.sideOpacity(from: 0.8, to: 1) == 0)
        #expect(HomeHeroShade.side.sideOpacity(from: 0.1, to: 0.2) > HomeHeroShade.side.sideOpacity(from: 0.1, to: 0.5))
    }

    // MARK: - Waiting for the backdrop

    private func key(isLight: Bool = false) throws -> HomeHeroLookModel.Key {
        let url = try #require(URL(string: "http://hero.test/\(UUID().uuidString)"))
        return .init(url: url, logoURL: url.appending(path: "logo"), isLight: isLight, heroHeight: 476, topInset: 0, surface: 0x0E0E0E)
    }

    private static func plain(_ value: Double) -> HomeHeroLook.Picture {
        let grey = SIMD3<Double>(repeating: value)
        return .init(underText: grey, underLogo: grey)
    }

    @Test("measured once: another screen knows the look before measuring anything")
    func remembered() async throws {
        let key = try key(), navy = TitleLogoMeasure(mark: try DrawnLogo.mark(DrawnLogo.navy), width: 200)
        let first = HomeHeroLookModel()
        #expect(first.look(for: key) == nil)
        await first.measure(key, animation: nil, logo: { navy }, picture: { _ in Self.plain(0.2) }, patience: { await TestLatch().wait() })
        #expect(first.look(for: key)?.keepsLogo == false)
        let second = HomeHeroLookModel()
        #expect(second.look(for: key)?.keepsLogo == false)
        var measured = 0
        await second.measure(key, animation: nil, logo: { measured += 1; return navy }, picture: { _ in nil }, patience: {})
        #expect(measured == 0)
    }

    @Test("a backdrop that never comes does not hold the logo; once late, it never swaps it")
    func lateBackdrop() async throws {
        let key = try key(isLight: true), latch = TestLatch(), model = HomeHeroLookModel()
        let navy = TitleLogoMeasure(mark: try DrawnLogo.mark(DrawnLogo.navy), width: 200)
        let work = Task {
            await model.measure(key, animation: nil, logo: { navy }, picture: { _ in
                await latch.wait()
                return Self.plain(0.2)
            }, patience: {})
        }
        #expect(await eventually { model.look(for: key) != nil })
        #expect(model.look(for: key) == .init(tone: .standard, keepsLogo: true))
        latch.open()
        await work.value
        // The text turns light; the logo shown stays, and is refused next time.
        #expect(model.look(for: key) == .init(tone: .onDark, keepsLogo: true))
        #expect(HomeHeroLookModel().look(for: key) == .init(tone: .onDark, keepsLogo: false))
    }

    @Test("a hero left while its backdrop was awaited says nothing over the next one")
    func leftBehind() async throws {
        let gone = try key(), next = try key(), model = HomeHeroLookModel()
        let white = TitleLogoMeasure(mark: try DrawnLogo.mark(.white), width: 500)
        let backdrop = TestLatch(), patience = TestLatch(), asked = TestLatch()
        let work = Task {
            await model.measure(gone, animation: nil, logo: { white }, picture: { _ in
                asked.open()
                await backdrop.wait()
                return nil
            }, patience: { await patience.wait() })
        }
        await asked.wait()
        work.cancel()
        await model.measure(next, animation: nil, logo: { white }, picture: { _ in nil }, patience: { await TestLatch().wait() })
        patience.open()
        backdrop.open()
        await work.value
        #expect(model.look(for: gone) == nil)
        #expect(model.look(for: next)?.keepsLogo == true)
    }

    @Test("the tone of a dark picture does not outlive it on a title with neither picture nor logo")
    func toneWithoutAnything() async throws {
        let dark = try key(isLight: true), model = HomeHeroLookModel()
        await model.measure(dark, animation: nil, logo: { nil }, picture: { _ in Self.plain(0.1) }, patience: {})
        #expect(model.tone(for: dark) == .onDark)
        // Another picture on its way keeps it meanwhile.
        #expect(model.tone(for: try key(isLight: true)) == .onDark)
        let bare = HomeHeroLookModel.Key(url: nil, logoURL: nil, isLight: true, heroHeight: 476, topInset: 0, surface: 0x0E0E0E)
        #expect(model.tone(for: bare) == .standard)
    }

    @Test("a backdrop that fails is not remembered")
    func failedBackdrop() async throws {
        let key = try key(), model = HomeHeroLookModel()
        let white = TitleLogoMeasure(mark: try DrawnLogo.mark(.white), width: 500)
        await model.measure(key, animation: nil, logo: { white }, picture: { _ in nil }, patience: { await TestLatch().wait() })
        #expect(model.look(for: key)?.keepsLogo == true)
        #expect(HomeHeroLookModel().look(for: key) == nil)
    }

    @Test("a logo that cannot be measured never leaves its place empty, whatever its backdrop does")
    func unmeasuredLogo() async throws {
        // The backdrop fails.
        let failed = try key(), model = HomeHeroLookModel()
        await model.measure(failed, animation: nil, logo: { nil }, picture: { _ in nil }, patience: { await TestLatch().wait() })
        #expect(model.look(for: failed)?.keepsLogo == true)
        // It never answers: the text keeps its tone, the logo stops waiting.
        let dark = try key(isLight: true), waiting = try key(isLight: true), latch = TestLatch()
        await model.measure(dark, animation: nil, logo: { nil }, picture: { _ in Self.plain(0.1) }, patience: { await TestLatch().wait() })
        let work = Task {
            await model.measure(waiting, animation: nil, logo: { nil }, picture: { _ in
                await latch.wait()
                return nil
            }, patience: {})
        }
        #expect(await eventually { model.look(for: waiting) != nil })
        #expect(model.look(for: waiting) == .init(tone: .onDark, keepsLogo: true))
        latch.open()
        await work.value
        #expect(model.look(for: waiting) == .init(tone: .standard, keepsLogo: true), "no picture in the end: the page's own tone")
    }
}
#endif
