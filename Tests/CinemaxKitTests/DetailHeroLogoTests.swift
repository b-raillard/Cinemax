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

    @Test("only a dark logo follows the image; white, gold and red ones take the dark look")
    func logoGround() {
        #expect(HeroTextTone.logoReadsOnDark(SIMD3(1, 1, 1)))
        #expect(HeroTextTone.logoReadsOnDark(SIMD3(0.59, 0.45, 0.27)))
        #expect(HeroTextTone.logoReadsOnDark(SIMD3(0.8, 0.1, 0.1)))
        #expect(!HeroTextTone.logoReadsOnDark(SIMD3(0.05, 0.1, 0.3)))
        #expect(!HeroTextTone.logoReadsOnDark(SIMD3(0, 0, 0)))
    }

    @Test("a logo made for a dark ground takes the dark look over any image")
    func toneWithLogo() {
        for image in [HeroTextTone.standard, .onDark] {
            #expect(HeroTextTone.resolve(image: image, logoReadsOnDark: true) == .onDark)
            #expect(HeroTextTone.resolve(image: image, logoReadsOnDark: false) == image)
        }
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
