import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Cinemax

/// The iPad's layout, decided from the page's real width and height.
@Suite("Tablet layout")
struct TabletLayoutTests {
    private func layout(_ width: CGFloat, _ height: CGFloat, top: CGFloat = 86) throws -> TabletLayout {
        try #require(TabletLayout.resolve(isRegular: true, width: width, height: height, topInset: top))
    }

    @Test("Phones, narrow windows and a phone on its side keep their layout")
    func others() {
        #expect(TabletLayout.resolve(isRegular: false, width: 402, height: 874, topInset: 100) == nil)
        #expect(TabletLayout.resolve(isRegular: false, width: 587, height: 834, topInset: 86) == nil)
        // The largest iPhone in landscape: a regular width, 440 pt high.
        #expect(TabletLayout.resolve(isRegular: true, width: 832, height: 440, topInset: 44) == nil)
    }

    @Test("The genre column needs a thousand points", arguments: [
        (753.0, false), (834, false), (930, false), (999, false), (1000, true), (1210, true), (1376, true)
    ])
    func column(width: Double, hasColumn: Bool) throws {
        #expect(try layout(width, 834).hasSideColumn == hasColumn)
    }

    @Test("Home's first row shows whole on an 11-inch iPad in landscape", arguments: [CGFloat(0.8), 1])
    func homeRowFits(textScale: CGFloat) throws {
        let page = try layout(1210, 834)
        let row = 38 * textScale + 16 + page.wideCardWidth * 9 / 16 + 64 * textScale
        let bottom = page.homeHeroHeight(textScale: textScale) + TabletLayout.heroGap(isLight: true) + row
        #expect(bottom <= 834)
    }

    @Test("Larger text and short windows never squeeze the hero out, nor let it fill the page")
    func homeBounds() throws {
        for height in stride(from: CGFloat(520), through: 1376, by: 40) {
            for scale in [CGFloat(0.8), 1, 1.3] {
                let hero = try layout(900, height).homeHeroHeight(textScale: scale)
                #expect(hero <= height * 0.72 + 0.5)
                #expect(hero >= min(386, (height * 0.72).rounded()))
            }
        }
    }

    @Test("In portrait the hero follows the width, not the height it has to spare")
    func homePortrait() throws {
        #expect(try layout(834, 1210).homeHeroHeight(textScale: 1) == 701)
    }

    @Test("A library's hero is shorter, and leaves the next genre's title in sight")
    func libraryHero() throws {
        #expect(try layout(834, 1210).libraryHeroHeight(textScale: 1) == 480)
        let landscape = try layout(1210, 834)
        let hero = landscape.libraryHeroHeight(textScale: 1)
        #expect(hero < landscape.homeHeroHeight(textScale: 1))
        #expect(hero + 24 + 54 + 240 + 80 + 32 + 38 <= 834)
    }

    /// 11-inch portrait and landscape, 13-inch portrait and landscape.
    @Test("Home's rows always show the edge of the next card", arguments: [
        (834.0, 1210.0, 320.0), (1210, 834, 300), (1032, 1376, 300), (1376, 1032, 300)
    ])
    func wideCards(width: Double, height: Double, card: Double) throws {
        #expect(try layout(width, height).wideCardWidth == card)
        let cut = (width - 32).truncatingRemainder(dividingBy: card + 16)
        #expect((24...card - 24).contains(cut))
    }

    @Test("The hub's title line gives the hero its height back")
    func hub() throws {
        let hub = try layout(1210, 834, top: 140)
        #expect(hub.libraryHeroHeight(textScale: 1) - 140 >= 250)
    }
}

@Suite("Library page mode")
struct LibraryPageModeTests {
    @Test("The setting decides, until the page is asked otherwise")
    func setting() {
        #expect(!LibraryPageMode.showsGrid(setting: "browse", isNarrowed: false, chosen: nil, hasSwitch: true))
        #expect(LibraryPageMode.showsGrid(setting: "grid", isNarrowed: false, chosen: nil, hasSwitch: true))
        #expect(LibraryPageMode.showsGrid(setting: "browse", isNarrowed: false, chosen: true, hasSwitch: true))
        #expect(!LibraryPageMode.showsGrid(setting: "grid", isNarrowed: false, chosen: false, hasSwitch: true))
    }

    @Test("A filter always shows the grid")
    func filter() {
        #expect(LibraryPageMode.showsGrid(setting: "browse", isNarrowed: true, chosen: false, hasSwitch: true))
        #expect(LibraryPageMode.showsGrid(setting: "browse", isNarrowed: true, chosen: nil, hasSwitch: false))
    }

    @Test("Where the page has no way back, the choice made at another width is ignored")
    func narrowWindow() {
        #expect(!LibraryPageMode.showsGrid(setting: "browse", isNarrowed: false, chosen: true, hasSwitch: false))
        #expect(LibraryPageMode.showsGrid(setting: "grid", isNarrowed: false, chosen: false, hasSwitch: false))
    }

    @Test("« Tout voir » then « Tous » stays in the grid; « Vue d'ensemble » clears what was narrowed")
    @MainActor
    func model() {
        let model = MediaLibraryViewModel(itemType: .movie)
        #expect(model.showsEveryTitle == nil)
        model.sortFilter.showUnwatchedOnly = true
        model.showEveryTitle(genre: "Action")
        #expect(model.sortFilter.selectedGenres == ["Action"])
        #expect(model.shownGenre == "Action")
        #expect(model.sortFilter.showUnwatchedOnly)
        model.showEveryTitle(genre: nil)
        #expect(model.sortFilter.selectedGenres.isEmpty)
        #expect(model.shownGenre == nil)
        #expect(model.showsEveryTitle == true)
        model.showOverview()
        #expect(model.showsEveryTitle == false)
        #expect(!model.sortFilter.isNonDefault)
    }
}

#if os(iOS)
@Suite("Tablet hero logo")
struct TabletHeroLogoTests {
    private func logo(_ luminance: Double) -> TitleLogoMeasure {
        TitleLogoMeasure(mark: .init(mean: luminance, dark: luminance, light: luminance), width: 300)
    }

    @Test("The side shade: full at the text's edge, gone on the right")
    func shade() {
        #expect(TabletHeroShade.sideOpacity(at: 0) == 0.62)
        #expect(abs(TabletHeroShade.sideOpacity(at: 0.55) - 0.18) < 0.001)
        #expect(TabletHeroShade.sideOpacity(at: 0.9) == 0)
        #expect(TabletHeroShade.meanSideOpacity(from: 0.03, to: 0.3) < 0.62)
    }

    @Test("The light veil follows the status bar: across the top, or in the clock's corner")
    func statusVeil() {
        func veil(top: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0) -> StatusVeil {
            .resolve(windowInsets: EdgeInsets(top: top, leading: leading, bottom: 34, trailing: trailing))
        }
        // Measured 2026-12-29: iPad full screen, iPad floating window (the veil
        // carries the tab bar's glass there), Duo open.
        #expect(veil(top: 32) == .bar)
        #expect(veil(top: 10) == .bar)
        #expect(veil(trailing: 84) == .corner(.trailing, columnWidth: 84))
        #expect(veil(leading: 84) == .corner(.leading, columnWidth: 84))
        #expect(veil(leading: 20, trailing: 84) == .corner(.trailing, columnWidth: 84))
        #expect(veil() == .none)
        #expect(veil(leading: 62, trailing: 62) == .none)
    }

    @Test("A black logo gives way to the title, a white one stays")
    func verdict() {
        let dark = SIMD3<Double>(repeating: 0.2)
        #expect(!TabletHeroLogo.keeps(logo(0), picture: dark, heroWidth: 1210))
        #expect(TabletHeroLogo.keeps(logo(1), picture: dark, heroWidth: 1210))
    }

    @Test("The sample stays inside the picture, behind the logo")
    func sample() throws {
        for hero in [CGSize(width: 1210, height: 511), CGSize(width: 834, height: 701), CGSize(width: 554, height: 465)] {
            let rect = try #require(TabletHeroLogo.sampleRect(
                imageSize: CGSize(width: 1920, height: 1080), hero: hero, below: 100, logoWidth: 420))
            #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(rect))
        }
        #expect(TabletHeroLogo.sampleRect(imageSize: .zero, hero: CGSize(width: 1, height: 1), below: 0, logoWidth: 1) == nil)
    }
}
#endif
