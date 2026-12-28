// tvOS-only: `CinemaTVLayout` and `CinemaTVFocus` exist only in the tvOS
// build, and the type multiplier below is an `#if os(tvOS)` branch — so these
// run in `CinemaxTVTests` alone. They are the proof that the tvOS bundle runs
// at all: a failure here fails CI while the iOS bundle stays green.
#if os(tvOS)
import Testing
import Foundation
import CoreGraphics
@testable import Cinemax

@Suite("tvOS layout metrics")
struct TVLayoutMetricsTests {

    @Test("the poster grid is the documented 6 columns × 32 pt gutter")
    func gridShape() {
        #expect(CinemaTVLayout.gridColumnCount == 6)
        #expect(CinemaTVLayout.gridGutter == 32)
        #expect(CinemaTVLayout.posterGridColumns.count == CinemaTVLayout.gridColumnCount)
    }

    @Test("a focused grid poster grows by less than half a gutter on each side")
    func focusGrowthNeverOverlapsNeighbours() {
        // The CLAUDE.md focus RULE: the 1.06 card growth never overlaps a
        // neighbour on the 6-column grid. Both cards of a gutter grow towards
        // it, so each side may take at most half of it.
        let canvasWidth: CGFloat = 1920
        let columns = CGFloat(CinemaTVLayout.gridColumnCount)
        let cardWidth = (canvasWidth
            - 2 * CinemaTVLayout.pagePadding
            - (columns - 1) * CinemaTVLayout.gridGutter) / columns
        let growthPerSide = cardWidth * (CinemaTVFocus.cardScale - 1) / 2
        #expect(growthPerSide < CinemaTVLayout.gridGutter / 2)
    }

    @Test("a card the context menu took the focus from no longer shows its press")
    func cardPressEndsWithFocus() {
        var press = CinemaTVCardPress()
        press.pressChanged(isPressed: true)
        #expect(press.shows(isPressed: true), "an ordinary press dips the card")
        // The long press opens the menu: focus leaves, `isPressed` stays true.
        press.focusChanged(isFocused: false, isPressed: true)
        #expect(!press.shows(isPressed: true))
        // Back from the menu, `isPressed` still stuck.
        press.focusChanged(isFocused: true, isPressed: true)
        #expect(!press.shows(isPressed: true))
        // The next press ends: the card answers again.
        press.pressChanged(isPressed: false)
        press.pressChanged(isPressed: true)
        #expect(press.shows(isPressed: true))
    }

    @Test("moving the focus off a card that is not pressed changes nothing")
    func focusAloneIsNoPress() {
        var press = CinemaTVCardPress()
        press.focusChanged(isFocused: false, isPressed: false)
        press.focusChanged(isFocused: true, isPressed: false)
        #expect(!press.shows(isPressed: false))
        #expect(press.shows(isPressed: true))
    }

    @Test("a closed Réglages page gives the focus back to the row that opened it")
    func settingsReturnFocus() {
        for category in SettingsCategory.allCases where category != .pro {
            #expect(SettingsReturnFocus.row(closing: category) == .category(category.rawValue))
        }
        // RULE: the landing never comes back on the « Votre niveau » chip.
        #expect(SettingsReturnFocus.row(closing: SettingsCategory.pro) == nil)
        #expect(SettingsReturnFocus.row(closing: InterfaceSubcategory.library) == .interfaceSub(InterfaceSubcategory.library.rawValue))
    }

    @Test("rows and chips accuse focus with one stroke, never a ghost")
    func rowFocusIsOpaque() {
        #expect(CinemaTVFocus.strokeOpacity == 1)
        #expect(CinemaTVFocus.strokeWidth > 0)
        #expect(CinemaTVFocus.cardRingWidth >= CinemaTVFocus.strokeWidth)
    }

    @MainActor
    @Test("type is scaled 1.4× on top of the user's size setting")
    func typeScaleCarriesTheTVMultiplier() {
        CinemaScale.invalidateFactorCache()
        let stored = UserDefaults.standard.object(forKey: SettingsKey.uiScale) as? Double
            ?? SettingsKey.Default.uiScale
        #expect(abs(CinemaScale.factor - CGFloat(stored) * 1.4) < 0.000_1)
    }
}
#endif
