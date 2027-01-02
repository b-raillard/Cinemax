import Testing
import Foundation
import Observation
@testable import Cinemax

/// The tvOS Menu button's rule, locked away from its single call site.
///
/// The owner's order (2026-12-01), the same on EVERY tab, Accueil included:
/// something stacked closes first; else the page's sub-menu row takes focus;
/// else the system — from a tab's content it moves focus into the tab bar on
/// the CURRENT tab, from the bar it suspends the app. Menu never switches to
/// the Accueil tab any more, so the home tab is not an input.
@Suite("tvOS back policy")
struct TVBackPolicyTests {

    @Test("something stacked in this tab wins over everything else")
    func backFirst() {
        // A pushed screen or an in-place sub-page closes first, whatever the
        // sub-menu row is doing and wherever focus sits — the bar included.
        for hasSubMenu in [false, true] {
            for subMenuHasFocus in [false, true] {
                for barHasFocus in [false, true] {
                    #expect(
                        TVBackPolicy.decide(hasBack: true, hasSubMenu: hasSubMenu,
                                            subMenuHasFocus: subMenuHasFocus, barHasFocus: barHasFocus)
                            == .goBack
                    )
                }
            }
        }
    }

    @Test("a page with a sub-menu row sends focus there from its content")
    func subMenuTakesFocus() {
        #expect(
            TVBackPolicy.decide(hasBack: false, hasSubMenu: true, subMenuHasFocus: false, barHasFocus: false)
                == .focusSubMenu
        )
    }

    @Test("from the tab bar the system takes over, even on a page with a sub-menu row")
    func fromBarSystem() {
        // Owner's order: content → row → bar → suspend. Without the bar input
        // Menu from the bar would drop back into the row instead of suspending.
        #expect(
            TVBackPolicy.decide(hasBack: false, hasSubMenu: true, subMenuHasFocus: false, barHasFocus: true)
                == .system
        )
        #expect(
            TVBackPolicy.decide(hasBack: false, hasSubMenu: false, subMenuHasFocus: false, barHasFocus: true)
                == .system
        )
    }

    @Test("from the sub-menu row itself the system takes over")
    func fromSubMenuSystem() {
        // `.system` means "install no handler": the system then moves focus
        // into the tab bar on the current tab (and suspends from the bar).
        #expect(
            TVBackPolicy.decide(hasBack: false, hasSubMenu: true, subMenuHasFocus: true, barHasFocus: false)
                == .system
        )
    }

    @Test("the whole table: all 16 combinations of the four inputs")
    func exhaustiveTable() {
        // (hasBack, hasSubMenu, subMenuHasFocus, barHasFocus) → decision,
        // written out rather than re-derived, so a change to `decide` has to
        // change a row here. `subMenuHasFocus && barHasFocus` cannot happen
        // on screen (one focused item) but a stale flag can produce it:
        // `.system`, never back into the row.
        let table: [(Bool, Bool, Bool, Bool, TVBackDecision)] = [
            (false, false, false, false, .system),
            (false, false, false, true, .system),
            (false, false, true, false, .system),
            (false, false, true, true, .system),
            (false, true, false, false, .focusSubMenu),
            (false, true, false, true, .system),
            (false, true, true, false, .system),
            (false, true, true, true, .system),
            (true, false, false, false, .goBack),
            (true, false, false, true, .goBack),
            (true, false, true, false, .goBack),
            (true, false, true, true, .goBack),
            (true, true, false, false, .goBack),
            (true, true, false, true, .goBack),
            (true, true, true, false, .goBack),
            (true, true, true, true, .goBack),
        ]
        #expect(Set(table.map { "\($0.0)\($0.1)\($0.2)\($0.3)" }).count == 16)
        for (hasBack, hasSubMenu, subMenuHasFocus, barHasFocus, expected) in table {
            #expect(
                TVBackPolicy.decide(hasBack: hasBack, hasSubMenu: hasSubMenu,
                                    subMenuHasFocus: subMenuHasFocus, barHasFocus: barHasFocus) == expected,
                "hasBack \(hasBack), hasSubMenu \(hasSubMenu), subMenuHasFocus \(subMenuHasFocus), barHasFocus \(barHasFocus)"
            )
        }
    }

    @Test("a player on its way is given up first, before anything moves")
    func openingPlayerFirst() {
        for inputs in 0..<16 {
            #expect(
                TVBackPolicy.decide(isOpeningPlayer: true, hasBack: inputs & 1 != 0, hasSubMenu: inputs & 2 != 0,
                                    subMenuHasFocus: inputs & 4 != 0, barHasFocus: inputs & 8 != 0) == .cancelOpening
            )
        }
    }

    @Test("a page without a sub-menu hands the press to the system — never to Accueil")
    func noSubMenuSystem() {
        #expect(
            TVBackPolicy.decide(hasBack: false, hasSubMenu: false, subMenuHasFocus: false, barHasFocus: false)
                == .system
        )
        // A stale "has focus" with no row registered changes nothing.
        #expect(
            TVBackPolicy.decide(hasBack: false, hasSubMenu: false, subMenuHasFocus: true, barHasFocus: false)
                == .system
        )
    }
}

@MainActor
@Suite("tvOS back coordinator")
struct TVBackCoordinatorTests {

    @Test("a tab with nothing registered has nothing to go back to")
    func emptyByDefault() {
        let coordinator = TVBackCoordinator()
        #expect(!coordinator.canGoBack(in: "home"))
    }

    @Test("a scrolled page hides the avatar on its own tab, and only speaks for itself")
    func scrolledPagePerTab() {
        let coordinator = TVBackCoordinator(), root = UUID(), pushed = UUID()
        coordinator.setPageScrolled(true, root, in: "films")
        coordinator.setPageScrolled(true, root, in: "")
        #expect(coordinator.pageIsScrolled(in: "films"))
        #expect(!coordinator.pageIsScrolled(in: "home"))
        #expect(!coordinator.pageIsScrolled(in: ""))
        // A pop: the root is back before the pushed page is gone.
        coordinator.setPageScrolled(true, pushed, in: "films")
        coordinator.setPageScrolled(true, root, in: "films")
        coordinator.setPageScrolled(false, pushed, in: "films")
        #expect(coordinator.pageIsScrolled(in: "films"))
        coordinator.setPageScrolled(false, root, in: "films")
        #expect(!coordinator.pageIsScrolled(in: "films"))
    }

    @Test("registration is scoped to its own tab")
    func perTabScoping() {
        // The whole point: Menu on Films must never pop something on Accueil.
        let coordinator = TVBackCoordinator()
        coordinator.register(UUID(), tabID: "movies", action: {})
        #expect(coordinator.canGoBack(in: "movies"))
        #expect(!coordinator.canGoBack(in: "home"))
    }

    @Test("an empty tab id is refused rather than parked under a bogus key")
    func emptyTabIDRefused() {
        // Views outside a tab's own stack (the root-hosted deep-link cover, and
        // every pushed screen on iOS) see no tab id. Registering them would
        // only create an entry nothing can ever clear.
        let coordinator = TVBackCoordinator()
        coordinator.register(UUID(), tabID: "", action: {})
        #expect(!coordinator.canGoBack(in: ""))
    }

    @Test("going back runs the innermost registered action")
    func innermostWins() {
        let coordinator = TVBackCoordinator()
        var fired: [String] = []
        coordinator.register(UUID(), tabID: "home", action: { fired.append("outer") })
        coordinator.register(UUID(), tabID: "home", action: { fired.append("inner") })

        coordinator.goBack(in: "home")

        #expect(fired == ["inner"])
    }

    @Test("SwiftUI's push order — inner appears, then outer disappears — keeps the top entry")
    func pushOrderKeepsTopEntry() {
        // Measured on the probe: pushing B fires `B.onAppear` BEFORE
        // `A.onDisappear`, so the two overlap for a moment and the array must
        // survive the outer one leaving without losing the inner one.
        let coordinator = TVBackCoordinator()
        let outer = UUID()
        let inner = UUID()
        var fired: [String] = []
        coordinator.register(outer, tabID: "home", action: { fired.append("outer") })
        coordinator.register(inner, tabID: "home", action: { fired.append("inner") })
        coordinator.unregister(outer, tabID: "home")

        #expect(coordinator.canGoBack(in: "home"))
        coordinator.goBack(in: "home")
        #expect(fired == ["inner"])
    }

    @Test("unregistering the last entry empties the tab")
    func unregisterEmpties() {
        let coordinator = TVBackCoordinator()
        let id = UUID()
        coordinator.register(id, tabID: "home", action: {})
        coordinator.unregister(id, tabID: "home")
        #expect(!coordinator.canGoBack(in: "home"))
    }

    @Test("re-registering the same screen doesn't stack a duplicate")
    func idempotentRegistration() {
        // A tab round-trip re-fires `onAppear` on the screen still pushed there.
        let coordinator = TVBackCoordinator()
        let id = UUID()
        var count = 0
        coordinator.register(id, tabID: "home", action: { count += 1 })
        coordinator.register(id, tabID: "home", action: { count += 1 })

        coordinator.goBack(in: "home")
        #expect(count == 1)

        coordinator.unregister(id, tabID: "home")
        #expect(!coordinator.canGoBack(in: "home"))
    }

    @Test("a page opened is said once, for its tab — a player on its way is given up there")
    func pageOpenedOnce() {
        let coordinator = TVBackCoordinator()
        var opened: [String] = []
        coordinator.onPageOpened = { opened.append($0) }
        let id = UUID()
        coordinator.register(id, tabID: "home", action: {})
        // A tab round-trip, and a view outside the tabs: nobody went anywhere.
        coordinator.register(id, tabID: "home", action: {})
        coordinator.register(UUID(), tabID: "", action: {})
        #expect(opened == ["home"])
        // Going back opens nothing either.
        coordinator.unregister(id, tabID: "home")
        #expect(opened == ["home"])
    }

    @Test("the tab root clears a stale entry, and only its own tab's")
    func rootClearsStaleEntries() {
        // Self-heal: a screen torn down without its `onDisappear` (pushed
        // inside a modal that was dismissed wholesale) would otherwise leave
        // Menu doing nothing at all on that tab root.
        let coordinator = TVBackCoordinator()
        coordinator.register(UUID(), tabID: "home", action: {})
        coordinator.register(UUID(), tabID: "movies", action: {})

        coordinator.clear(tabID: "home")

        #expect(!coordinator.canGoBack(in: "home"))
        #expect(coordinator.canGoBack(in: "movies"))
    }

    @Test("going back on a tab with nothing registered does nothing")
    func goBackNoOp() {
        let coordinator = TVBackCoordinator()
        var fired = false
        coordinator.register(UUID(), tabID: "movies", action: { fired = true })
        coordinator.goBack(in: "home")
        #expect(!fired)
    }

    // MARK: Sub-menu row

    @Test("a tab with no sub-menu registered has none, and focusing it does nothing")
    func noSubMenuByDefault() {
        let coordinator = TVBackCoordinator()
        #expect(!coordinator.hasSubMenu(in: "library"))
        #expect(!coordinator.subMenuHasFocus(in: "library"))
        coordinator.focusSubMenu(in: "library")
    }

    @Test("a sub-menu registers and unregisters per tab")
    func subMenuRegistration() {
        let coordinator = TVBackCoordinator()
        let id = UUID()
        var focused: [String] = []
        coordinator.registerSubMenu(id, tabID: "library", hasFocus: { false }, focus: { focused.append("library") })
        #expect(coordinator.hasSubMenu(in: "library"))
        #expect(!coordinator.subMenuHasFocus(in: "library"))

        coordinator.focusSubMenu(in: "library")
        #expect(focused == ["library"])

        coordinator.unregisterSubMenu(id, tabID: "library")
        #expect(!coordinator.hasSubMenu(in: "library"))
        coordinator.focusSubMenu(in: "library")
        #expect(focused == ["library"])
    }

    @Test("re-registering replaces the focus state and the focus action")
    func subMenuReRegistration() {
        // `.tvSubMenu` re-registers on every change of its focus flag, with
        // the current closures — the appear-time ones would be stale.
        let coordinator = TVBackCoordinator()
        let id = UUID()
        var focused: [String] = []
        coordinator.registerSubMenu(id, tabID: "library", hasFocus: { false }, focus: { focused.append("old") })
        coordinator.registerSubMenu(id, tabID: "library", hasFocus: { true }, focus: { focused.append("new") })
        #expect(coordinator.subMenuHasFocus(in: "library"))

        coordinator.focusSubMenu(in: "library")
        #expect(focused == ["new"])
    }

    @Test("a remount cannot drop the live entry: only the live token unregisters")
    func subMenuTokenDiscipline() {
        // A remounted row registers (B) before the old row's `onDisappear`
        // unregisters (A) — the same overlap as a push.
        let coordinator = TVBackCoordinator()
        let rowA = UUID()
        let rowB = UUID()
        var focused: [String] = []
        coordinator.registerSubMenu(rowA, tabID: "library", hasFocus: { false }, focus: { focused.append("A") })
        coordinator.registerSubMenu(rowB, tabID: "library", hasFocus: { false }, focus: { focused.append("B") })

        coordinator.unregisterSubMenu(rowA, tabID: "library")
        #expect(coordinator.hasSubMenu(in: "library"))
        coordinator.focusSubMenu(in: "library")
        #expect(focused == ["B"])

        coordinator.unregisterSubMenu(rowB, tabID: "library")
        #expect(!coordinator.hasSubMenu(in: "library"))
    }

    @Test("another tab's sub-menu is not seen")
    func subMenuPerTab() {
        let coordinator = TVBackCoordinator()
        var focused = false
        coordinator.registerSubMenu(UUID(), tabID: "library", hasFocus: { true }, focus: { focused = true })
        #expect(!coordinator.hasSubMenu(in: "home"))
        #expect(!coordinator.subMenuHasFocus(in: "home"))
        coordinator.focusSubMenu(in: "home")
        #expect(!focused)
    }

    @Test("an empty tab id is refused for a sub-menu too")
    func subMenuEmptyTabIDRefused() {
        let coordinator = TVBackCoordinator()
        coordinator.registerSubMenu(UUID(), tabID: "", hasFocus: { false }, focus: {})
        #expect(!coordinator.hasSubMenu(in: ""))
    }

    @Test("the tab root's clear keeps the sub-menu — only unregistering removes it")
    func clearKeepsSubMenu() {
        // Measured on the Apple TV simulator (2026-12-01): a row INSIDE the
        // tab root appears BEFORE the root, so the root's `onAppear` clear
        // runs after the row registered. Dropping the sub-menu there would
        // wipe it on every appear.
        let coordinator = TVBackCoordinator()
        let id = UUID()
        coordinator.registerSubMenu(id, tabID: "library", hasFocus: { false }, focus: {})
        coordinator.register(UUID(), tabID: "library", action: {})

        coordinator.clear(tabID: "library")

        #expect(!coordinator.canGoBack(in: "library"))
        #expect(coordinator.hasSubMenu(in: "library"))
        coordinator.unregisterSubMenu(id, tabID: "library")
        #expect(!coordinator.hasSubMenu(in: "library"))
    }

    @Test("a focus change from a row that is no longer the live one changes nothing")
    func subMenuUpdateOnlyFromLiveToken() {
        // A remounted row (B) registers before the old row (A) leaves. A's
        // focus flag can still change meanwhile: its update must neither
        // overwrite B's entry nor bring back one A already gave up.
        let coordinator = TVBackCoordinator()
        let rowA = UUID()
        let rowB = UUID()
        var focused: [String] = []
        coordinator.registerSubMenu(rowA, tabID: "library", hasFocus: { false }, focus: { focused.append("A") })
        coordinator.registerSubMenu(rowB, tabID: "library", hasFocus: { false }, focus: { focused.append("B") })

        coordinator.updateSubMenu(rowA, tabID: "library", hasFocus: { true }, focus: { focused.append("A2") })
        #expect(!coordinator.subMenuHasFocus(in: "library"))
        coordinator.focusSubMenu(in: "library")
        #expect(focused == ["B"])

        // The live row's own update goes through.
        coordinator.updateSubMenu(rowB, tabID: "library", hasFocus: { true }, focus: { focused.append("B2") })
        #expect(coordinator.subMenuHasFocus(in: "library"))
        coordinator.focusSubMenu(in: "library")
        #expect(focused == ["B", "B2"])

        // Unregistered: an update registers nothing.
        coordinator.unregisterSubMenu(rowB, tabID: "library")
        coordinator.updateSubMenu(rowB, tabID: "library", hasFocus: { true }, focus: {})
        #expect(!coordinator.hasSubMenu(in: "library"))
    }

    @Test("the sub-menu state is observed — MainTabView's render-time Menu handler depends on it")
    func subMenuStateIsObserved() {
        // `MainTabView.tvExitCommand` reads these at render time; a write
        // that did not invalidate that read would leave a stale (or `nil`)
        // Menu handler in place.
        let coordinator = TVBackCoordinator()
        let id = UUID()
        let changes = SubMenuChanges()

        func track() {
            withObservationTracking {
                _ = coordinator.hasSubMenu(in: "library")
                _ = coordinator.subMenuHasFocus(in: "library")
            } onChange: {
                changes.count += 1
            }
        }

        track()
        coordinator.registerSubMenu(id, tabID: "library", hasFocus: { false }, focus: {})
        #expect(changes.count == 1)

        track()
        coordinator.updateSubMenu(id, tabID: "library", hasFocus: { true }, focus: {})
        #expect(changes.count == 2)
        #expect(coordinator.subMenuHasFocus(in: "library"))

        track()
        coordinator.unregisterSubMenu(id, tabID: "library")
        #expect(changes.count == 3)
    }

    @Test("a sub-menu does not count as something to go back to")
    func subMenuIsNotABackLevel() {
        // A rubrique change is not a navigation level: the row registers no
        // back action, so `canGoBack` (and the account avatar) ignore it.
        let coordinator = TVBackCoordinator()
        coordinator.registerSubMenu(UUID(), tabID: "library", hasFocus: { false }, focus: {})
        #expect(!coordinator.canGoBack(in: "library"))
    }
}

/// `withObservationTracking`'s `onChange` is `@Sendable`; it fires
/// synchronously, on this thread, inside the write.
private final class SubMenuChanges: @unchecked Sendable {
    var count = 0
}

@MainActor
@Suite("tvOS tab entry or return")
struct TVPageReturnTests {

    /// The order SwiftUI drives (see `TVBackCoordinator`): the pushed screen
    /// registers, then the page disappears; the page appears, then the pushed
    /// screen unregisters.
    @Test("a popped fiche is a return, a tab switch an entry")
    func pushAndPop() {
        let coordinator = TVBackCoordinator()
        var page = TVPageReturn()
        let first = page.appeared()
        #expect(first, "the first appearance enters the tab")

        let fiche = UUID()
        coordinator.register(fiche, tabID: "movies", action: {})
        page.disappeared(underPushedScreen: coordinator.canGoBack(in: "movies"))
        let afterPop = page.appeared()
        #expect(!afterPop, "the page must stay on the card that opened the fiche")
        coordinator.unregister(fiche, tabID: "movies")

        page.disappeared(underPushedScreen: coordinator.canGoBack(in: "movies"))
        let afterTabSwitch = page.appeared()
        #expect(afterTabSwitch, "another tab and back is an entry")
    }

    @Test("a return is told once")
    func returnIsConsumed() {
        var page = TVPageReturn()
        page.disappeared(underPushedScreen: true)
        let told = [page.appeared(), page.appeared()]
        #expect(told == [false, true])
    }
}
