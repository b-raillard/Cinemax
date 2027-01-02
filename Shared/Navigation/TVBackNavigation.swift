import SwiftUI
import Observation

// MARK: - tvOS "back" routing
//
// On tvOS the Menu (back) button has to do three different things depending on
// where the user stands, and SwiftUI gives exactly one lever to express that: a
// single `.onExitCommand` on the `TabView`. Everything here feeds that lever.
//
// The order (owner, 2026-12-01 — the same on EVERY tab, Accueil included):
// something stacked closes first; else the page's sub-menu row takes focus;
// else the system. Menu never switches to the Accueil tab.
//
// Four properties of `.onExitCommand`, all measured on an Apple TV 4K simulator
// (tvOS 26.2) on 2026-08-31 with a purpose-built probe app, because none of
// them are derivable from the documentation:
//
//  1. A handler on the `TabView` fires when focus sits on the TAB BAR. That is
//     the reported bug's setting: a page whose content runs out of focusable
//     rows lets an Up press escape into the bar, and from there tvOS's default
//     Menu behaviour is to QUIT the app.
//  2. It also fires when focus is inside a PUSHED screen, and it SWALLOWS
//     `NavigationStack`'s own pop. So the moment the app wants any custom Menu
//     behaviour at the tab level it must own the pop as well — there is no
//     "handle this case and let the system keep the rest".
//  3. The ANCESTOR wins. An `.onExitCommand` installed on the pushed screen
//     itself never runs while the `TabView` carries one — which is why the two
//     handlers that used to drive the tvOS Settings sub-navigation had to move
//     onto this coordinator instead of staying where they were.
//  4. Passing `nil` restores the system default. From a tab's CONTENT the
//     system moves focus into the tab bar, on the CURRENT tab (the page
//     scrolls back to its top); from the BAR it suspends the app (both
//     measured 2026-12-01, tvOS 27 simulator, with a UI-test driver pressing
//     the real Menu button). That is the only way to express either:
//     `UIApplication.suspend()` is private, UIKit focus requests aimed at the
//     bar (`requestFocusUpdate(to:)`, `setNeedsFocusUpdate`) move nothing
//     (measured the same day), and any non-nil handler consumes the press.
//
// A presented modal (`fullScreenCover`) is NOT affected: it is its own
// presentation context and the `TabView`'s handler does not see its Menu
// presses (measured — the cover dismissed, the handler stayed silent). Every
// existing modal `.onExitCommand { dismiss() }` in the app keeps working.
//
// The coordinator and the decision below are deliberately NOT `#if os(tvOS)`:
// they are pure state and pure logic, and the unit-test target builds against
// the iOS app. Only the view modifiers are platform-gated.

// MARK: - Decision

/// What the Menu button does, given where the user stands. Pure, so the rule
/// the owner described is locked by tests rather than by the one call site.
enum TVBackDecision: Equatable {
    /// A player asked for is still on its way — give it up, and stay there.
    case cancelOpening
    /// Something is stacked in this tab — go back one level.
    case goBack
    /// The page has a sub-menu row (the « Bibliothèque » rubrique pills) and
    /// focus is not in it — move focus there.
    case focusSubMenu
    /// Nothing for the app to do — install no handler, so the system takes
    /// the press: from the content it focuses the CURRENT tab in the bar,
    /// from the bar it suspends the app.
    case system
}

enum TVBackPolicy {
    /// Order matters and is the owner's own wording (2026-12-01): something
    /// stacked closes first, wherever focus happens to sit; then, from the
    /// page's CONTENT, its sub-menu row takes focus; then the system (content
    /// → bar on the current tab, bar → suspend). No tab is an input: Menu
    /// never switches tab.
    ///
    /// `barHasFocus` is what keeps « bar → suspend » true on a page with a
    /// sub-menu: without it, Menu from the bar would drop back into the row.
    ///
    /// A player on its way comes before all of it: it would open over
    /// whatever the press had gone back to.
    static func decide(
        isOpeningPlayer: Bool = false,
        hasBack: Bool, hasSubMenu: Bool, subMenuHasFocus: Bool, barHasFocus: Bool
    ) -> TVBackDecision {
        if isOpeningPlayer { return .cancelOpening }
        if hasBack { return .goBack }
        if hasSubMenu, !subMenuHasFocus, !barHasFocus { return .focusSubMenu }
        return .system
    }
}

// MARK: - Coordinator

/// Knows, per tab, what the Menu button should undo — the screen pushed on top
/// of that tab's `NavigationStack`, or an in-place "sub-page" state such as the
/// tvOS Settings category detail.
///
/// Registration rides `onAppear`/`onDisappear`, which SwiftUI drives exactly the
/// way this needs (all four verified on the probe):
///
/// - pushing B fires `B.onAppear` **then** `A.onDisappear`, so at most one entry
///   per tab is live and it is always the screen actually on screen;
/// - popping fires `A.onAppear` then `B.onDisappear`, so the parent re-arms
///   before the child releases;
/// - leaving a tab fires the top screen's `onDisappear`, and coming back fires
///   its `onAppear` again — a tab that still holds a pushed screen re-arms
///   itself with no bookkeeping on the tab switch;
/// - therefore `canGoBack(in:)` describes the CURRENT tab only, which is what
///   stops "Menu on the Films tab" from popping something on Accueil.
///
/// It also knows, per tab, the page's SUB-MENU row (`.tvSubMenu`): whether
/// focus is in it, and how to put focus there. That is not a back level — a
/// rubrique change is not navigation — so it never counts in `canGoBack`.
@MainActor
@Observable
final class TVBackCoordinator {
    /// Registered back actions per tab, innermost last. In practice this holds
    /// at most one entry per tab (see above); it stays an array so an
    /// unexpected extra registration degrades to "undo the newest" rather than
    /// to a lost one.
    private var order: [String: [UUID]] = [:]
    private var actions: [UUID: () -> Void] = [:]
    /// Another page is on this stack, before anything of its own runs: the
    /// player the person was waiting for must not open over it (`MainTabView`).
    @ObservationIgnored var onPageOpened: @MainActor (String) -> Void = { _ in }

    private struct SubMenu {
        /// The registering row's token: only it may unregister the entry.
        let id: UUID
        let hasFocus: () -> Bool
        let focus: () -> Void
    }

    /// One sub-menu row per tab, the newest registration winning. OBSERVED on
    /// purpose: `MainTabView` decides at render time whether its Menu handler
    /// is `nil`, and the row's focus flag reaches it only through this storage
    /// — `.tvSubMenu` replaces the entry (`updateSubMenu`, live token only) on
    /// every change of that flag. Locked by `subMenuStateIsObserved`.
    private var subMenus: [String: SubMenu] = [:]

    /// The tabs whose page is scrolled: its content — or Search's field — is
    /// then under the account avatar, on the same column, and the tab bar gone.
    /// `MainTabView` takes the avatar away with it. By the page's own token: a
    /// page that leaves speaks after the one that takes its place.
    private var scrolledPages: [String: UUID] = [:]

    func pageIsScrolled(in tabID: String) -> Bool { scrolledPages[tabID] != nil }

    func setPageScrolled(_ isScrolled: Bool, _ page: UUID, in tabID: String) {
        guard !tabID.isEmpty else { return }
        if isScrolled {
            if scrolledPages[tabID] != page { scrolledPages[tabID] = page }
        } else if scrolledPages[tabID] == page {
            scrolledPages[tabID] = nil
        }
    }

    /// True when this tab has something to go back to — a pushed screen, or a
    /// sub-page state that registered its own action.
    func canGoBack(in tabID: String) -> Bool {
        !(order[tabID] ?? []).isEmpty
    }

    func register(_ id: UUID, tabID: String, action: @escaping () -> Void) {
        // An empty tab id means the view isn't in a stack Menu answers for (a
        // tab's own, or the deep-link modal's) — any pushed screen on iOS,
        // where nothing injects one. Nothing there is reachable by the tab-level
        // handler, so registering would only ever create a stale entry.
        guard !tabID.isEmpty else { return }
        let isNew = actions[id] == nil
        if isNew { order[tabID, default: []].append(id) }
        actions[id] = action
        if isNew { onPageOpened(tabID) }
    }

    func unregister(_ id: UUID, tabID: String) {
        actions[id] = nil
        order[tabID]?.removeAll { $0 == id }
        if order[tabID]?.isEmpty == true { order.removeValue(forKey: tabID) }
    }

    /// Runs the innermost registered action for this tab.
    func goBack(in tabID: String) {
        guard let id = order[tabID]?.last, let action = actions[id] else { return }
        action()
    }

    /// Called when a tab's ROOT screen appears — the one moment we know for
    /// certain that nothing is stacked on it. Self-heals an entry whose
    /// `onDisappear` never ran (a screen pushed inside a modal that was torn
    /// down wholesale, say): a stale entry would make Menu silently do nothing
    /// on that tab root, which is precisely the class of dead input this whole
    /// feature exists to remove.
    ///
    /// It does NOT touch the tab's sub-menu row: a row INSIDE the root appears
    /// BEFORE the root (measured 2026-12-01 — `registerSubMenu`, then this, in
    /// the same millisecond), so clearing it here wiped it on every appear. A
    /// row only leaves through its own `onDisappear` (`unregisterSubMenu`).
    func clear(tabID: String) {
        guard let ids = order.removeValue(forKey: tabID) else { return }
        for id in ids { actions[id] = nil }
    }

    // MARK: Sub-menu row

    /// Registers (or replaces) this tab's sub-menu row; the newest
    /// registration wins. Same empty-id guard as `register`: a row outside a
    /// tab's own stack is out of the handler's reach.
    func registerSubMenu(
        _ id: UUID, tabID: String, hasFocus: @escaping () -> Bool, focus: @escaping () -> Void
    ) {
        guard !tabID.isEmpty else { return }
        subMenus[tabID] = SubMenu(id: id, hasFocus: hasFocus, focus: focus)
    }

    /// Replaces the entry's focus state and action — but only while `id` is
    /// still the live registration. A row's focus flag can change after a
    /// remounted row took over (the same overlap as `unregisterSubMenu`
    /// below): writing then would overwrite the new row's entry, which the
    /// old row's `onDisappear` would then remove. An entry already gone stays
    /// gone — a row (re)enters only through `registerSubMenu`, on appear.
    func updateSubMenu(
        _ id: UUID, tabID: String, hasFocus: @escaping () -> Bool, focus: @escaping () -> Void
    ) {
        guard subMenus[tabID]?.id == id else { return }
        subMenus[tabID] = SubMenu(id: id, hasFocus: hasFocus, focus: focus)
    }

    /// Removes the entry only while `id` is still the live one: a remounted
    /// row registers before the old one's `onDisappear` fires (the same
    /// overlap as a push), and the old row must not take the new one down.
    func unregisterSubMenu(_ id: UUID, tabID: String) {
        guard subMenus[tabID]?.id == id else { return }
        subMenus.removeValue(forKey: tabID)
    }

    func hasSubMenu(in tabID: String) -> Bool {
        subMenus[tabID] != nil
    }

    func subMenuHasFocus(in tabID: String) -> Bool {
        subMenus[tabID]?.hasFocus() ?? false
    }

    /// Puts focus on this tab's sub-menu row. Nothing registered: nothing.
    func focusSubMenu(in tabID: String) {
        subMenus[tabID]?.focus()
    }
}

// MARK: - Tab entry or return from a pushed screen

/// Tells a page's two kinds of appearance apart: the user came to its TAB, or
/// a screen pushed on it was popped. SwiftUI fires the same `onAppear` for
/// both, and pages that scroll to their top there sent the user who closed a
/// fiche from a genre row back to the hero, the card's focus lost with the row
/// (recette 2026-12-28).
///
/// Decided when the page LEAVES: a pushed screen registers its back action
/// before the page under it disappears (see `TVBackCoordinator`), and
/// unregisters after that page is back — at the appearance itself both cases
/// read « something is stacked ».
struct TVPageReturn: Equatable {
    private var leftUnderAPushedScreen = false

    mutating func disappeared(underPushedScreen: Bool) {
        leftUnderAPushedScreen = underPushedScreen
    }

    /// Whether this appearance is a tab entry — and forgets the departure.
    mutating func appeared() -> Bool {
        defer { leftUnderAPushedScreen = false }
        return !leftUnderAPushedScreen
    }
}

// MARK: - Current tab id

private struct TVTabIDKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    /// Id of the tab whose `NavigationStack` this view lives in. Injected by
    /// `MainTabView` on each tab's stack (tvOS only), so a pushed screen knows
    /// which tab to register its "back" against. Empty everywhere else.
    var tvTabID: String {
        get { self[TVTabIDKey.self] }
        set { self[TVTabIDKey.self] = newValue }
    }
}

// MARK: - Registration modifiers

#if os(tvOS)

private struct TVBackActionModifier: ViewModifier {
    let action: () -> Void

    // Optional, per the project rule: a non-optional `@Environment(Type.self)`
    // for an `@Observable` traps at runtime when absent, and these screens are
    // also hosted in modals that re-inject the environment by hand.
    @Environment(TVBackCoordinator.self) private var coordinator: TVBackCoordinator?
    @Environment(\.tvTabID) private var tabID
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            // The closure is captured once, at appear. Safe for both uses here:
            // `dismiss` is a stable value, and the Settings actions only write
            // to `SettingsNavCoordinator`, a reference type.
            .onAppear { coordinator?.register(id, tabID: tabID, action: action) }
            .onDisappear { coordinator?.unregister(id, tabID: tabID) }
    }
}

private struct TVPushedScreenModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    @Environment(\.tvTabID) private var tabID

    func body(content: Content) -> some View {
        content
            .modifier(TVBackActionModifier(action: { dismiss() }))
            // In a cover, which `MainTabView` does not hear.
            .modifier(TVLeavingGivesUpPlayer(isOn: tabID.isEmpty))
    }
}

/// Leaving this page gives up the player on its way: it would open over where
/// the person went. Not for a request from elsewhere (`modalIsUp`): it takes
/// the covers down to open its own.
private struct TVLeavingGivesUpPlayer: ViewModifier {
    var isOn = true
    @Environment(VideoPlayerCoordinator.self) private var player: VideoPlayerCoordinator?
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?

    func body(content: Content) -> some View {
        content.onDisappear {
            guard isOn, cardActions?.modalIsUp != true else { return }
            cardActions?.cancelOpening()
            player?.cancelOpening()
        }
    }
}

private struct TVCoverPageModifier: ViewModifier {
    let close: () -> Void
    @Environment(VideoPlayerCoordinator.self) private var player: VideoPlayerCoordinator?
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?

    func body(content: Content) -> some View {
        content
            .modifier(TVLeavingGivesUpPlayer())
            .onExitCommand {
                if player?.isOpening == true || cardActions?.opening != nil {
                    cardActions?.cancelOpening()
                    player?.cancelOpening()
                } else {
                    close()
                }
            }
    }
}

private struct TVSubMenuModifier: ViewModifier {
    let hasFocus: Bool
    let focus: () -> Void

    @Environment(TVBackCoordinator.self) private var coordinator: TVBackCoordinator?
    @Environment(\.tvTabID) private var tabID
    /// This row's token (see `unregisterSubMenu`).
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear {
                let flag = hasFocus
                coordinator?.registerSubMenu(id, tabID: tabID, hasFocus: { flag }, focus: focus)
            }
            .onDisappear { coordinator?.unregisterSubMenu(id, tabID: tabID) }
            // Every change REPLACES the entry, with the current focus closure
            // too: that write is what tells `MainTabView` to recompute
            // whether its handler is `nil`. An UPDATE, not a registration: it
            // goes through only while this row's token is the live one, so a
            // row on its way out cannot overwrite a newer row's entry.
            .onChange(of: hasFocus) { _, new in
                coordinator?.updateSubMenu(id, tabID: tabID, hasFocus: { new }, focus: focus)
            }
    }
}

private struct TVTabEntryModifier: ViewModifier {
    let action: () -> Void

    @Environment(TVBackCoordinator.self) private var coordinator: TVBackCoordinator?
    @Environment(\.tvTabID) private var tabID
    @State private var pageReturn = TVPageReturn()

    func body(content: Content) -> some View {
        content
            .onAppear { if pageReturn.appeared() { action() } }
            .onDisappear {
                pageReturn.disappeared(underPushedScreen: coordinator?.canGoBack(in: tabID) ?? false)
            }
    }
}

private struct TVPageScrollModifier: ViewModifier {
    let reports: Bool
    @Environment(TVBackCoordinator.self) private var coordinator: TVBackCoordinator?
    @Environment(\.tvTabID) private var tabID
    @State private var isScrolled = false
    @State private var page = UUID()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                reports && geometry.contentOffset.y + geometry.contentInsets.top > 24
            } action: { _, isScrolled in
                self.isScrolled = isScrolled
                coordinator?.setPageScrolled(isScrolled, page, in: tabID)
            }
            // Under a pushed page, or replaced by another layout, it says
            // nothing more; back from the push it is where it was.
            .onAppear { coordinator?.setPageScrolled(isScrolled, page, in: tabID) }
            .onDisappear { coordinator?.setPageScrolled(false, page, in: tabID) }
    }
}

private struct TVTabRootModifier: ViewModifier {
    let tabID: String
    @Environment(TVBackCoordinator.self) private var coordinator: TVBackCoordinator?

    func body(content: Content) -> some View {
        content.onAppear { coordinator?.clear(tabID: tabID) }
    }
}

#endif

extension View {
    /// Marks a screen that is PUSHED onto a tab's `NavigationStack`, so the
    /// tab-level Menu handler pops it instead of handing the press to the
    /// system. Needed because that handler swallows the stack's own pop (see
    /// the file header).
    ///
    /// Apply it to screens that are only ever pushed (`MediaDetailScreen`,
    /// `PersonDetailScreen`…); for a screen that doubles as a tab root, apply it
    /// at the push site instead, or it would register itself as its own root.
    /// No-op on iOS.
    func tvPushedScreen() -> some View {
        #if os(tvOS)
        modifier(TVPushedScreenModifier())
        #else
        self
        #endif
    }

    /// The ROOT page of a cover that can start a player. Menu there does what it
    /// does in a tab: first the player on its way, then the page (`close`).
    /// On the stack's root content, never on the presentation: an ancestor
    /// handler swallows the pop of a page pushed in it. No-op on iOS.
    func tvCoverPage(close: @escaping () -> Void) -> some View {
        #if os(tvOS)
        modifier(TVCoverPageModifier(close: close))
        #else
        self
        #endif
    }

    /// Same contract as `tvPushedScreen()` for a "back" that is NOT a stack pop
    /// — an in-place sub-page state, such as the tvOS Settings category detail.
    /// No-op on iOS.
    func tvBackAction(_ action: @escaping () -> Void) -> some View {
        #if os(tvOS)
        modifier(TVBackActionModifier(action: action))
        #else
        self
        #endif
    }

    /// Marks the page's SUB-MENU row (the « Bibliothèque » rubrique pills):
    /// Menu from the page's content puts focus there (`focus`), and from the
    /// row itself the system takes over (focus into the tab bar, on this
    /// tab). Registers against the enclosing tab (`\.tvTabID`) on appear,
    /// unregisters on disappear, and updates its entry (while it is still the
    /// live one) on every change of `hasFocus` — pass whether focus is
    /// anywhere in the row right now. `focus` is kept until the next change
    /// of `hasFocus`, so it must read what it targets when it RUNS (the open
    /// rubrique from the store), not capture it. No-op on iOS.
    func tvSubMenu(hasFocus: Bool, focus: @escaping () -> Void) -> some View {
        #if os(tvOS)
        modifier(TVSubMenuModifier(hasFocus: hasFocus, focus: focus))
        #else
        self
        #endif
    }

    #if os(tvOS)
    /// Runs `action` when the page appears because its TAB was entered, never
    /// when a screen pushed on it is popped (`TVPageReturn`): a page goes back
    /// to its top on the first, and on the second must stay where it was, or
    /// the card the user opened loses the focus.
    func onTVTabEntry(_ action: @escaping () -> Void) -> some View {
        modifier(TVTabEntryModifier(action: action))
    }

    /// On the vertical scroll view of a tab's ROOT page: the account avatar
    /// leaves with the tab bar as the page scrolls (`pageIsScrolled`). Not in
    /// the « Bibliothèque » hub (`false`): its pinned pills keep the bar in
    /// place, and the page never reaches the avatar.
    func tvReportsPageScroll(_ reports: Bool = true) -> some View {
        modifier(TVPageScrollModifier(reports: reports))
    }
    #endif

    /// Applied by `MainTabView` to each tab's ROOT screen. No-op on iOS.
    func tvTabRoot(_ tabID: String) -> some View {
        #if os(tvOS)
        modifier(TVTabRootModifier(tabID: tabID))
        #else
        self
        #endif
    }
}

#if os(tvOS)
// MARK: - Is focus in the top tab bar?

/// Whether a focus update landed in the native tab bar, or on the account
/// avatar overlaid beside it — drives `MainTabView`'s avatar (recette
/// 2026-10-14, TV-10). The bar is recognised by STRUCTURE (the focused view
/// sits inside a `UITabBar`): a band of the screen would also catch the
/// header buttons of every full-screen cover and the top controls of some
/// pages. The avatar, a SwiftUI item that is not always a view, is recognised
/// by its own box at the top-leading corner, where nothing else is focusable.
@MainActor
enum TVTopBarFocus {
    /// `nil` when the notification carries no next item.
    static func isInTopBar(_ notification: Notification) -> Bool? {
        guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
              let item = context.nextFocusedItem else { return nil }
        if let view = item as? UIView, isInsideTabBar(view) { return true }
        guard let frame = windowFrame(of: item) else { return false }
        return avatarBox.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// The bar itself holds the focus, right now.
    static var barHoldsFocus: Bool {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let window,
              let view = UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView else { return false }
        return isInsideTabBar(view)
    }

    /// The avatar's place, with room for its focus growth.
    static var avatarBox: CGRect {
        CGRect(x: CinemaTVLayout.screenPagePadding, y: CinemaTVLayout.accountAvatarTop,
               width: CinemaTVLayout.accountAvatarSize, height: CinemaTVLayout.accountAvatarSize)
            .insetBy(dx: -24, dy: -24)
    }

    private static func isInsideTabBar(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current {
            if candidate is UITabBar { return true }
            current = candidate.superview
        }
        return false
    }

    private static func windowFrame(of item: any UIFocusItem) -> CGRect? {
        if let view = item as? UIView {
            return view.convert(view.bounds, to: nil)
        }
        // `frame` is in the coordinate space of the nearest container up the
        // environment chain — not always the immediate parent's.
        var environment = item.parentFocusEnvironment
        while let current = environment {
            if let space = current.focusItemContainer?.coordinateSpace,
               let window = UIApplication.shared.connectedScenes
                   .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
                return space.convert(item.frame, to: window)
            }
            environment = current.parentFocusEnvironment
        }
        return nil
    }
}
#endif
