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

    @Test("pages start 80 pt from both edges of the screen, on the system's own margin")
    func pageColumn() {
        #expect(CinemaTVLayout.screenPagePadding == 80)
        #expect(CinemaTVLayout.contentWidth == 1760)
        // What measures from the screen's edge agrees with what is laid out
        // inside the safe area.
        #expect(CinemaTVLayout.screenPagePadding == CinemaTVLayout.overscan + CinemaTVLayout.pagePadding)
        #expect(HomeHeroGeometry.textLeading == CinemaTVLayout.screenPagePadding)
    }

    @MainActor
    @Test("the account avatar is recognised where it is drawn, on the page column")
    func avatarBox() {
        let drawn = CGRect(x: 80, y: CinemaTVLayout.accountAvatarTop,
                           width: CinemaTVLayout.accountAvatarSize, height: CinemaTVLayout.accountAvatarSize)
        #expect(TVTopBarFocus.avatarBox.contains(drawn))
        #expect(TVTopBarFocus.avatarBox.midX == drawn.midX)
        #expect(TVTopBarFocus.avatarBox.midY == drawn.midY)
    }

    @Test("the hero's buttons and its controls each come to the other's line, and only then")
    func heroReach() {
        let height = CinemaTVLayout.homeHeroHeight
        // At rest: Up from any card finds the buttons, the controls cover nothing.
        #expect(TVHeroReach.buttons(controlsFocused: false, heroHeight: height) == TVHeroReach())
        #expect(TVHeroReach.controls(infoFocused: false, heroHeight: height) == TVHeroReach())
        // From a control: Left finds the buttons, which stop short of the controls.
        let buttons = TVHeroReach.buttons(controlsFocused: true, heroHeight: height)
        #expect(buttons.up == height)
        #expect(buttons.width < CinemaTVLayout.contentWidth)
        // From « Plus d'infos »: Right finds the controls, which stop short of the row.
        let controls = TVHeroReach.controls(infoFocused: true, heroHeight: height)
        #expect(controls.down > 0 && controls.down < height)
        #expect(controls.width == .infinity)
    }

    @Test("the poster grid is the documented 7 columns × 32 pt gutter")
    func gridShape() {
        #expect(CinemaTVLayout.gridColumnCount == 7)
        #expect(CinemaTVLayout.gridGutter == 32)
        #expect(CinemaTVLayout.posterGridColumns.count == CinemaTVLayout.gridColumnCount)
    }

    @Test("a focused grid poster grows by less than half a gutter on each side")
    func focusGrowthNeverOverlapsNeighbours() {
        // The CLAUDE.md focus RULE: the 1.06 card growth never overlaps a
        // neighbour on the 7-column grid. Both cards of a gutter grow towards
        // it, so each side may take at most half of it.
        let columns = CGFloat(CinemaTVLayout.gridColumnCount)
        let cardWidth = (CinemaTVLayout.contentWidth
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
        for category in SettingsCategory.allCases {
            #expect(SettingsReturnFocus.row(closing: category) == .category(category.rawValue))
        }
        #expect(SettingsReturnFocus.row(closing: InterfaceSubcategory.library) == .interfaceSub(InterfaceSubcategory.library.rawValue))
    }

    @Test("rows and chips accuse focus with one stroke, never a ghost")
    func rowFocusIsOpaque() {
        #expect(CinemaTVFocus.strokeOpacity == 1)
        #expect(CinemaTVFocus.strokeWidth > 0)
        #expect(CinemaTVFocus.cardRingWidth >= CinemaTVFocus.strokeWidth)
    }

    /// Recette 2026-12-31 (A25): both washed out the caption of the selected
    /// card on a light page.
    @Test("a selected card brightens and casts its shadow in the dark look only")
    func lightCardKeepsItsCaptionReadable() {
        #expect(CinemaTVFocus.cardBrightness(isDark: false) == 0)
        #expect(CinemaTVFocus.ambientOpacity(isDark: false) == 0)
        #expect(CinemaTVFocus.haloOffset(isDark: false) == 0)
        // The dark look is unchanged.
        #expect(CinemaTVFocus.cardBrightness(isDark: true) == 0.08)
        #expect(CinemaTVFocus.ambientOpacity(isDark: true) == 0.45)
        #expect(CinemaTVFocus.haloOffset(isDark: true) == 8)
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
