import SwiftUI

/// Owns the Settings screen's sub-navigation state outside of `SettingsScreen`
/// itself. tvOS's `TabView` is backed by `UITabBarController` which uses
/// position-based indexing for child view controllers — when the resolved
/// tabs list shifts (toggle off, reorder, change tab source) and Settings
/// lands at a different index, UIKit recreates the hosting controller, the
/// SwiftUI `@State` inside `SettingsScreen` resets, and the user is dumped
/// back to the Settings landing mid-edit.
///
/// Hoisting these two pieces of navigation state up to `AppNavigation` (which
/// never remounts during normal usage) makes them survive the `SettingsScreen`
/// remount. iOS doesn't exhibit the bug but uses the same coordinator for
/// symmetry and to avoid platform-specific state plumbing.
@MainActor @Observable
final class SettingsNavCoordinator {
    /// Currently-pushed top-level Settings category (Appearance / Interface /
    /// Playback / Account / Server / Admin landings). `nil` ⇒ landing page.
    var selectedCategory: SettingsCategory?

    /// Currently-pushed Interface sub-page (Main Menu / Home page / Library /
    /// Detail page). `nil` ⇒ Interface hub.
    var selectedInterfaceSub: InterfaceSubcategory?

    /// tvOS: Apparence → « Icône de l'app » (design B), a third-level page
    /// like an Interface sub-page. iOS pushes its own page instead.
    var showsAppIconPage = false

    /// tvOS: Demandes → a user's page (the Jellyfin user id). Here rather
    /// than in the page so the « ‹ Demandes » row can close it before the
    /// category — iOS pushes the page instead.
    var requestsUserId: String?

    /// tvOS: Demandes → one of its pages (« À valider », « Qui peut
    /// demander »…, layout A). Closed by the « ‹ Demandes » row after a
    /// user's page and before the category; iOS pushes the page instead.
    var requestsPage: RequestsPage?

    /// Réglages → Serveur → « Nouveautés »: the replay is up — a MIRROR of
    /// the visible `SettingsScreen`'s own `showWhatsNew`, never what presents
    /// the replay (an outgoing `SettingsScreen` read it too, sweep D2). Its
    /// tvOS cover is hosted by the Réglages tab, and a menu offer accepted in
    /// it (the hub) shifts the bar — UIKit would recreate that tab's hosting
    /// controller and the cover would go with it, so `MainTabView` holds the
    /// tvOS bar while this is true and catches up when the replay closes.
    var showsWhatsNewReplay = false

    /// « Configurer » (the « TV » tab's empty state) asked for the Live TV
    /// setup assistant: set by `LiveTvSettingsRoute.open`, TAKEN once by the
    /// sources screen when no load runs (`takePendingLiveTvSetup` — iOS
    /// `AdminLiveTvScreen`, tvOS `LiveTvSourcesTVPage`, through
    /// `LiveTvSetupArrival.decision`), which opens the assistant only while
    /// nothing is configured. Dropped by `closeSubPages()`,
    /// `closeAccountScopedPages()`, `categoryDidChange(to:)` (another
    /// category), on tvOS the sources page closing to the rows
    /// (`liveTvSourcesBack`) and, on iOS, a pop of the sources or a lost door
    /// (`LiveTvSettingsScreen`). Never holds the tvOS bar: only the open
    /// assistant does (`holdsTabBar`).
    var pendingLiveTvSetup = false

    #if os(iOS)
    /// The list and the page side by side (`SettingsLayoutPolicy`), as the
    /// page in FRONT last measured it (`reportsSettingsWidth`). A page deeper
    /// than those two levels reports nothing: a window resized over it changes
    /// the layout only once it is closed, so it is never lost.
    private(set) var showsTwoColumns = false

    /// Réglages has been on screen (`viewDidAppear`). NOTHING is pushed before
    /// that: the page's very first layout pass is at a provisional 166 pt, one
    /// column, so a link opening the tab for the first time (« Configurer »,
    /// Seerr) had its page pushed, then drawn beside the list as well — the
    /// sources were on the stack twice and Back needed two presses.
    private var canPush = false

    func setTwoColumns(_ twoColumns: Bool) {
        guard showsTwoColumns != twoColumns else { return }
        // Only the page that is OPEN is on both sides of the change: « Apparence »
        // by default in the right column gives way to the list, and a page that
        // does not report must not leave an older one's position behind.
        let open = selectedInterfaceSub?.rawValue ?? selectedCategory?.rawValue
        carriedScroll = pageScroll?.page == open ? pageScroll : nil
        showsTwoColumns = twoColumns
    }

    /// How far the page on screen is scrolled, and what its next drawing takes
    /// over: one and two columns draw the same page as two different views, so
    /// a fold sent it back to its top. Nothing draws from them.
    @ObservationIgnored private var pageScroll: (page: String, offset: CGFloat)?
    @ObservationIgnored private var carriedScroll: (page: String, offset: CGFloat)?

    func pageScrolled(_ page: String, to offset: CGFloat) { pageScroll = (page, offset) }

    /// Taken once, by the same page only: opened again later, it starts at its top.
    func takeCarriedScroll(for page: String) -> CGFloat? {
        guard let carried = carriedScroll, carried.page == page else { return nil }
        carriedScroll = nil
        return carried.offset
    }

    func pageDidAppear() {
        if !canPush { canPush = true }
    }

    /// The page the list PUSHES. Side by side nothing is pushed: the
    /// selection is drawn in the right column, and SwiftUI writing `nil` as
    /// it takes a pushed page away (the window just grew) must not clear it.
    var pushedCategory: SettingsCategory? {
        get { pushes ? selectedCategory : nil }
        set { if pushes { selectedCategory = newValue } }
    }

    /// The same, for the sub-page Interface pushes.
    var pushedInterfaceSub: InterfaceSubcategory? {
        get { pushes ? selectedInterfaceSub : nil }
        set { if pushes { selectedInterfaceSub = newValue } }
    }

    private var pushes: Bool { canPush && !showsTwoColumns }

    /// A row of the list was picked. Picked again, a category goes back to its
    /// first page.
    func open(_ category: SettingsCategory) {
        if selectedInterfaceSub != nil { selectedInterfaceSub = nil }
        if selectedCategory != category { selectedCategory = category }
    }

    /// The setup assistant's sheet is up (`LiveTvSetupAssistantSheet`): a
    /// second scan of the Apple TV's code leaves it, and what was typed, alone
    /// (`LiveTvSetupLinkArrival`). Nothing draws from it.
    @ObservationIgnored var isLiveTvSetupSheetUp = false
    #else
    var isLiveTvSetupSheetUp: Bool { liveTvSourcesPage == .setup }
    #endif

    /// The pending request, cleared — `true` once per « Configurer ». Writes
    /// nothing when there is none (an `@Observable` write always notifies).
    func takePendingLiveTvSetup() -> Bool {
        guard pendingLiveTvSetup else { return false }
        pendingLiveTvSetup = false
        return true
    }

    /// The category on screen changed (`SettingsScreen`, both platforms): a
    /// request belongs to « TV en direct » alone — left there, it would open
    /// the assistant unprompted on a later visit (and a stuck `true` would
    /// hide the next « Configurer » from every `onChange`).
    ///
    /// An Interface sub-page belongs to Interface the same way: left behind
    /// (the back button's menu pops two levels at once), it would open by
    /// itself on the next visit.
    func categoryDidChange(to category: SettingsCategory?) {
        if category != .liveTV, pendingLiveTvSetup { pendingLiveTvSetup = false }
        if category != .interface, selectedInterfaceSub != nil { selectedInterfaceSub = nil }
        #if os(iOS)
        carriedScroll = nil
        #endif
    }

    /// Another account became active, or the user signed in / out
    /// (`AppNavigation`'s handlers, both platforms; also the tvOS Settings
    /// layout): a pending « Configurer » is dropped, every sub-page closes,
    /// and the category too when it belongs to an account
    /// (`SettingsCategory.isAccountScoped`) — a non-admin found the admin's
    /// Administration and the provider's address there (24/12). The other
    /// categories stay open: a switch is also made from Compte. The coordinator
    /// outlives a sign-out, and an assistant left open would otherwise hold
    /// the next session's bar (`holdsTabBar`).
    func closeAccountScopedPages() {
        closeSubPages()
        if selectedCategory?.isAccountScoped == true { selectedCategory = nil }
        #if os(tvOS)
        liveTvSetupAdd = nil
        liveTvFormAdds = []
        awaitsGuideFromElsewhere = false
        #endif
    }

    /// Closes every Réglages sub-page — Interface sub-page, app-icon page,
    /// Demandes pages, the tvOS sources page — and drops a pending
    /// « Configurer », so a route can land on a category
    /// (`LiveTvSettingsRoute.open`, which sets its flag AFTER this,
    /// `SeerrArrivalWatcher.openRequests`). ONE place, so the next sub-page
    /// cannot be forgotten by one of them.
    func closeSubPages() {
        selectedInterfaceSub = nil
        showsAppIconPage = false
        requestsUserId = nil
        requestsPage = nil
        pendingLiveTvSetup = false
        #if os(tvOS)
        showsAboutPage = false
        liveTvSourcesPage = nil
        #endif
    }

    /// The replay is gone — closed, its presenter torn down, or the account /
    /// sign-in state changed under it. Idempotent. Without it a replay torn
    /// down without its binding written back would hold the tvOS bar for the
    /// rest of the process. The flag only MIRRORS `SettingsScreen`'s local
    /// state (sweep D2): clearing it closes an open replay, and a leftover
    /// `true` never re-opens one.
    func endWhatsNewReplay() {
        if showsWhatsNewReplay { showsWhatsNewReplay = false }
    }

    #if os(tvOS)
    /// The row a rebuilt bar owes the focus to (`MainTabView.barGeneration`):
    /// Réglages is then a new page, and the focus fell on the bar — after every
    /// account switch made from Compte, « TV » leaving the bar and coming back.
    /// Nothing when the focus was in the bar. Paid once a row has the focus.
    private(set) var rowOwedFocus: SettingsFocus?
    @ObservationIgnored private var lastFocusedRow: SettingsFocus?
    /// « Qui regarde ? » is gone from the screen: what it covered can take
    /// the focus from now on, not before.
    private(set) var accountSwitchesClosed = 0

    func rowDidFocus(_ row: SettingsFocus?) {
        guard let row else { return }
        lastFocusedRow = row
        if rowOwedFocus != nil { rowOwedFocus = nil }
    }

    func barWasRebuilt(focusWasInBar: Bool) {
        rowOwedFocus = focusWasInBar ? nil : lastFocusedRow
    }

    func accountSwitchDidClose() { accountSwitchesClosed &+= 1 }

    /// tvOS: the landing's « À propos » page. Not a `SettingsCategory`: iOS
    /// has its rows on the landing. Only drawn while no category is open.
    var showsAboutPage = false

    /// tvOS: TV en direct → the sources page (`.list`), then its forms
    /// (`.add`, `.addGuide`) or the setup assistant (`.setup`), drawn in
    /// place. Closed by Menu or the « ‹ TV en direct » row one level at a
    /// time — form / assistant, list, then the category; iOS pushes
    /// `AdminLiveTvScreen` instead. « Configurer » lands on `.list`
    /// (`LiveTvSettingsRoute.open`) — on `.setup` as it is while the
    /// assistant adds (`configureReturnsToSetup`).
    var liveTvSourcesPage: LiveTvSourcesTVPage.Page?

    /// The add form on screen NOW: which sources page drew it (its token), and
    /// which form. The page alone does not tell: the bar rebuilt during an add
    /// (« Retirer du menu », « TV » arriving) draws a NEW page on the same
    /// `.add`, and the failure stayed in the old one's form, seen by nobody.
    @ObservationIgnored private var liveTvFormOnScreen: (token: UUID, page: LiveTvSourcesTVPage.Page)?

    func liveTvFormAppeared(_ token: UUID, _ page: LiveTvSourcesTVPage.Page) {
        liveTvFormOnScreen = (token, page)
    }

    func liveTvFormDisappeared(_ token: UUID, _ page: LiveTvSourcesTVPage.Page) {
        if let shown = liveTvFormOnScreen, shown == (token, page) { liveTvFormOnScreen = nil }
    }

    /// Whether the user is looking at that form: an add's outcome shows there,
    /// otherwise it comes as a toast.
    func showsLiveTvForm(_ token: UUID, _ page: LiveTvSourcesTVPage.Page) -> Bool {
        guard liveTvSourcesPage == page, let shown = liveTvFormOnScreen else { return false }
        return shown == (token, page)
    }

    /// The setup assistant's own back step (`LiveTvSetupTVBack`), handed in
    /// by `LiveTvSetupTVPages` while it is on screen. Kept here so the
    /// sources page's ONE back entry runs it: a second `.tvBackAction` for the
    /// assistant lost to its parent's after a return to the tab — Menu on
    /// step 2 closed the whole assistant (seen 12/12, Apple TV simulator).
    /// The token keeps an outgoing view from clearing a newer one's slot.
    @ObservationIgnored private var liveTvSetupBack: (token: UUID, action: () -> Void)?
    /// The last assistant drawn (its back token) — kept while it is off
    /// screen, unlike the slot above.
    @ObservationIgnored private var liveTvSetupShown: UUID?

    func setLiveTvSetupBack(_ token: UUID, action: @escaping () -> Void) {
        liveTvSetupShown = token
        liveTvSetupBack = (token, action)
    }

    func clearLiveTvSetupBack(_ token: UUID) {
        if liveTvSetupBack?.token == token { liveTvSetupBack = nil }
    }

    /// Whether the assistant that took `token` is still the one open, so its
    /// add's outcome is shown there — on the return to Réglages if the user
    /// is on another tab. The page alone does not tell: « Retirer du menu »
    /// during an add rebuilds the bar, and a SECOND assistant can be opened
    /// before the first one's add ends — its failure was then said nowhere.
    func showsLiveTvSetup(_ token: UUID) -> Bool {
        liveTvSourcesPage == .setup && liveTvSetupShown == token
    }

    /// Same assistant, still open, but the user is on another tab (its
    /// `onDisappear` gave the back slot up).
    func liveTvSetupIsOffScreen(_ token: UUID) -> Bool {
        showsLiveTvSetup(token) && liveTvSetupBack == nil
    }

    /// The assistant's « Tout ajouter » in flight — set and cleared by the
    /// add's own task (`beginLiveTvSetupAdd` / `endLiveTvSetupAdd`), never by
    /// the view: the assistant's `onDisappear` runs on a tab switch, and both
    /// readers act from the « TV » tab (`LiveTvSettingsRoute.open`,
    /// `closeLiveTvSetupForRemoval`). The token keeps an add of a session
    /// left (`closeAccountScopedPages`) from clearing a newer one.
    @ObservationIgnored private var liveTvSetupAdd: UUID?

    func beginLiveTvSetupAdd() -> UUID {
        let token = UUID()
        liveTvSetupAdd = token
        return token
    }

    func endLiveTvSetupAdd(_ token: UUID) {
        if liveTvSetupAdd == token { liveTvSetupAdd = nil }
    }

    /// The short form's adds in flight, whichever page started them.
    @ObservationIgnored private var liveTvFormAdds: Set<UUID> = []

    func beginLiveTvFormAdd() -> UUID {
        let token = UUID()
        liveTvFormAdds.insert(token)
        return token
    }

    func endLiveTvFormAdd(_ token: UUID) { liveTvFormAdds.remove(token) }

    /// A list is being added from THIS Apple TV — by any assistant or form,
    /// one no longer on screen included (`LiveTvSetupFollow`).
    var isAddingLiveTvHere: Bool { liveTvSetupAdd != nil || !liveTvFormAdds.isEmpty }

    /// The server was just set up from another device: the sources page still
    /// expects that device's guide (`followGuideAddedElsewhere`). Here, not in
    /// the page: « TV » arriving in the bar rebuilds it.
    var awaitsGuideFromElsewhere = false

    /// « Configurer » finds the assistant adding: it goes back to it — its
    /// progress, then its outcome, are shown there (the assistant ignores
    /// Menu during an add for the same reason). Pure.
    nonisolated static func configureReturnsToSetup(page: LiveTvSourcesTVPage.Page?, isAdding: Bool) -> Bool {
        page == .setup && isAdding
    }

    var configureReturnsToSetup: Bool {
        Self.configureReturnsToSetup(page: liveTvSourcesPage, isAdding: liveTvSetupAdd != nil)
    }

    /// « Retirer du menu » confirmed on the « TV » tab while the assistant
    /// is open in Réglages: the assistant holds the bar (`holdsTabBar`), so
    /// it is closed onto the sources list, or « TV » would stay. An add in
    /// flight goes on; its outcome comes as a toast (`LiveTvSetupTVPages`).
    func closeLiveTvSetupForRemoval() {
        if liveTvSourcesPage == .setup { liveTvSourcesPage = .list }
    }

    /// Menu and the « ‹ TV en direct » row on the sources page: the
    /// assistant decides for itself while it is open (a step back, nothing
    /// during an add, or closing), every other page goes to its parent.
    func liveTvSourcesBack() {
        if liveTvSourcesPage == .setup, let back = liveTvSetupBack?.action {
            back()
        } else {
            liveTvSourcesPage = liveTvSourcesPage?.parent
            // Back to the rows with « Configurer » not taken yet (Menu during
            // the page's first load): the category stays, so
            // `categoryDidChange` never drops it — the next « Sources et
            // guide » would open the assistant unprompted.
            if liveTvSourcesPage == nil, pendingLiveTvSetup { pendingLiveTvSetup = false }
        }
    }

    /// Whether the tvOS bar must stay as it is (`MainTabView`): during the
    /// « Nouveautés » replay (its cover lives in Réglages) and while the
    /// Live TV setup assistant is open (its first add brings « TV » into the
    /// bar, which rebuilt Réglages mid-flow). Pure.
    nonisolated static func holdsTabBar(replayingWhatsNew: Bool, liveTvSourcesPage: LiveTvSourcesTVPage.Page?) -> Bool {
        replayingWhatsNew || liveTvSourcesPage == .setup
    }

    var holdsTabBar: Bool {
        Self.holdsTabBar(replayingWhatsNew: showsWhatsNewReplay, liveTvSourcesPage: liveTvSourcesPage)
    }

    #endif

    init() {}
}
