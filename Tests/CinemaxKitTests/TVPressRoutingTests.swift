#if os(tvOS)
import Testing
import UIKit
@testable import Cinemax

/// The priority ladder of the tvOS player's `pressesBegan`, as it stood inline
/// in the controller: which layer takes a press, rung by rung.
@Suite("tvOS press routing")
struct TVPressRoutingTests {
    private typealias Press = TVPressRouting.Press
    private typealias State = TVPressRouting.State

    private static let menu = Press(type: .menu)
    private static let escape = Press(keyCode: .keyboardEscape)
    private static let playPause = Press(type: .playPause)
    private static let select = Press(type: .select)
    private static let left = Press(type: .leftArrow)
    private static let up = Press(type: .upArrow)
    private static let down = Press(type: .downArrow)
    private static let every = [menu, escape, playPause, select, left, up, down,
                                Press(keyCode: .keyboardReturnOrEnter), Press(keyCode: .keyboardSpacebar),
                                Press(type: UIPress.PressType(rawValue: 2041))]

    private func route(_ press: Press, _ state: State) -> TVPressRouting.Route {
        TVPressRouting.route([press], state)
    }

    @Test("an alert over the player: every press goes on, Menu included, whatever is under it")
    func alertFirst() {
        for press in Self.every {
            #expect(route(press, State(alertUp: true, hudHidden: true)) == .passOn)
            #expect(route(press, State(alertUp: true, overlayUp: true, infoPanelUp: true, isLive: true)) == .passOn)
        }
    }

    @Test("Menu and Escape peel, over every other layer")
    func menuSecond() {
        for press in [Self.menu, Self.escape] {
            #expect(route(press, State()) == .menu)
            #expect(route(press, State(hudHidden: true)) == .menu)
            #expect(route(press, State(overlayUp: true, infoPanelUp: true, nextUpCardUp: true,
                                       skipButtonFocused: true, hudHidden: true, isLive: true)) == .menu)
        }
    }

    @Test("the end card and the option panel keep every other press, play/pause included")
    func overlay() {
        for press in [Self.playPause, Self.select, Self.left, Self.up, Self.down] {
            #expect(route(press, State(overlayUp: true, hudHidden: true)) == .passOn)
            #expect(route(press, State(overlayUp: true)) == .passOn)
        }
    }

    @Test("play/pause acts over the next-up card and the skip button, HUD up or not")
    func playPauseThird() {
        #expect(route(Self.playPause, State()) == .playPause)
        #expect(route(Self.playPause, State(nextUpCardUp: true, skipButtonFocused: true,
                                            hudHidden: true, isLive: true)) == .playPause)
        // The keyboard's space bar is not the remote's button: it only plays /
        // pauses from the hidden HUD.
        #expect(route(Press(keyCode: .keyboardSpacebar), State()) == .keepHUDAlive)
        #expect(route(Press(keyCode: .keyboardSpacebar), State(hudHidden: true)) == .hiddenHUD(.playPause))
    }

    @Test("play/pause under the info panel toggles without raising the HUD behind it")
    func playPauseUnderInfoPanel() {
        #expect(route(Self.playPause, State(infoPanelUp: true, hudHidden: true)) == .playPauseUnderInfoPanel)
        #expect(route(Self.playPause, State(infoPanelUp: true, nextUpCardUp: true, skipButtonFocused: true,
                                            hudHidden: true, isLive: true, livePause: true)) == .playPauseUnderInfoPanel)
        // Panel closed again: play/pause raises the HUD as ever.
        #expect(route(Self.playPause, State(hudHidden: true)) == .playPause)
    }

    @Test("the info panel and a next-up card over bare video own the focus")
    func focusOwners() {
        for press in [Self.select, Self.left, Self.up, Self.down] {
            #expect(route(press, State(infoPanelUp: true, hudHidden: true)) == .passOn)
            #expect(route(press, State(infoPanelUp: true)) == .passOn)
            #expect(route(press, State(nextUpCardUp: true, hudHidden: true)) == .passOn)
            // With the HUD up the card is a neighbour like any other.
            #expect(route(press, State(nextUpCardUp: true)) == .keepHUDAlive)
        }
    }

    @Test("the skip button over bare video takes a select, never the arrows")
    func skipButton() {
        let state = State(skipButtonFocused: true, hudHidden: true)
        #expect(route(Self.select, state) == .passOn)
        #expect(route(Press(keyCode: .keyboardReturnOrEnter), state) == .passOn)
        #expect(route(Press(keyCode: .keypadEnter), state) == .passOn)
        #expect(route(Self.left, state) == .hiddenHUD(.skipBack))
        #expect(route(Self.up, state) == .hiddenHUD(.revealOnly))
        #expect(route(Self.select, State(skipButtonFocused: true)) == .keepHUDAlive)
    }

    @Test("a hidden HUD: the hidden-HUD mapping, a film's or a channel's")
    func hiddenHUD() {
        let film = State(hudHidden: true), channel = State(hudHidden: true, isLive: true)
        #expect(route(Self.select, film) == .hiddenHUD(.playPause))
        #expect(route(Self.left, film) == .hiddenHUD(.skipBack))
        #expect(route(Press(type: .rightArrow), film) == .hiddenHUD(.skipForward))
        #expect(route(Self.up, film) == .hiddenHUD(.revealOnly))
        #expect(route(Self.down, film) == .hiddenHUD(.revealOnly))
        #expect(route(Self.select, channel) == .hiddenHUD(.revealWithChannels))
        #expect(route(Self.up, channel) == .hiddenHUD(.zapPrevious))
        #expect(route(Self.down, channel) == .hiddenHUD(.zapNext))
        #expect(route(Self.left, channel) == .hiddenHUD(.revealOnly))
    }

    @Test("« En pause » over a released channel, HUD hidden: select resumes, the rest is a channel's")
    func livePause() {
        let paused = State(hudHidden: true, isLive: true, livePause: true)
        #expect(route(Self.select, paused) == .hiddenHUD(.playPause))
        #expect(route(Press(keyCode: .keyboardReturnOrEnter), paused) == .hiddenHUD(.playPause))
        #expect(route(Self.select, State(hudHidden: true, isLive: true)) == .hiddenHUD(.revealWithChannels))
        #expect(route(Self.left, paused) == .hiddenHUD(.revealOnly))
        #expect(route(Self.up, paused) == .hiddenHUD(.zapPrevious))
        #expect(route(Self.down, paused) == .hiddenHUD(.zapNext))
        #expect(route(Self.playPause, paused) == .playPause)
        #expect(route(Self.menu, paused) == .menu)
        // HUD up, the focused control has the select; an alert still wins.
        #expect(route(Self.select, State(isLive: true, livePause: true)) == .keepHUDAlive)
        #expect(route(Self.select, State(alertUp: true, hudHidden: true, isLive: true, livePause: true)) == .passOn)
    }

    @Test("a hidden HUD drops a press it does not know: neither acted on nor passed on")
    func unknownPress() {
        let stray = Press(type: UIPress.PressType(rawValue: 2041))
        #expect(route(stray, State(hudHidden: true)) == .ignore)
        #expect(TVPressRouting.route([], State(hudHidden: true)) == .ignore)
        // HUD up, the same press goes on and keeps the HUD up.
        #expect(route(stray, State()) == .keepHUDAlive)
        #expect(TVPressRouting.route([], State()) == .keepHUDAlive)
    }

    @Test("two presses at once: the first one the mapping knows acts; Menu beats play/pause")
    func severalPresses() {
        let stray = Press(type: UIPress.PressType(rawValue: 2041))
        #expect(TVPressRouting.route([stray, Self.left], State(hudHidden: true)) == .hiddenHUD(.skipBack))
        #expect(TVPressRouting.route([Self.up, Self.left], State(hudHidden: true)) == .hiddenHUD(.revealOnly))
        #expect(TVPressRouting.route([Self.left, Self.playPause], State(hudHidden: true)) == .playPause)
        #expect(TVPressRouting.route([Self.playPause, Self.menu], State(hudHidden: true)) == .menu)
    }

    @Test("a channel's Up from the control bar reopens the closed strip, with the HUD up only")
    func channelStrip() {
        let state = State(isLive: true, canReopenChannelStrip: true)
        #expect(route(Self.up, state) == .reopenChannelStrip)
        #expect(route(Press(keyCode: .keyboardUpArrow), state) == .reopenChannelStrip)
        #expect(route(Self.down, state) == .keepHUDAlive)
        #expect(route(Self.up, State(isLive: true)) == .keepHUDAlive)
        #expect(route(Self.up, State(canReopenChannelStrip: true)) == .keepHUDAlive)
        #expect(route(Self.up, State(hudHidden: true, isLive: true, canReopenChannelStrip: true)) == .hiddenHUD(.zapPrevious))
    }

    @Test("a shown HUD lets the focus engine have the press")
    func shownHUD() {
        for press in [Self.select, Self.left, Self.up, Self.down] {
            #expect(route(press, State()) == .keepHUDAlive)
        }
    }
}
#endif
