import SwiftUI
import CinemaxKit
import JellyfinAPI

/// Top-level tab container. Hardcoded tabs have been replaced by a dynamic
/// list resolved from `MenuConfigStore` — the user can choose between the
/// default 5 tabs, a curated set by content type, or a per-library tab list
/// in Settings → Interface → Main Menu.
struct MainTabView: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(SettingsNavCoordinator.self) private var settingsNav
    @Environment(SeasonalThemeController.self) private var seasonal
    @Environment(EntitlementStore.self) private var entitlements
    @Environment(EarlyAdopterService.self) private var earlyAdopter
    /// The root-hosted flows the deep-link modal hosts itself while it is up
    /// (`deepLinkDetail`, `PresentationHost`).
    @Environment(AddToPlaylistPresenter.self) private var playlists
    @Environment(SeerrRequestPresenter.self) private var seerrRequests
    @Environment(CardActionPresenter.self) private var cardActions
    @Environment(ProFeatureAccess.self) private var proAccess
    @Environment(ProStore.self) private var proStore
    @Environment(SeerrSession.self) private var seerr
    @Environment(ToastCenter.self) private var toasts
    @Environment(LiveTvStore.self) private var liveTv
    #if os(iOS)
    @Environment(ReviewPromptTracker.self) private var reviewPrompt
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The iPad sidebar's own entries (`SidebarPlacesFooter`).
    @State private var sidebar = SidebarContent()
    @State private var sidebarRefreshes = 0
    /// The place opened from the sidebar in each tab, pushed on its stack.
    @State private var openPlaces: [String: OpenPlace] = [:]
    /// Identity of the « Bibliothèque » tab's stack: see `openHub(_:tabID:)`.
    @State private var hubStack = 0

    /// What a genre's page moved on to by its own genre list: the sidebar's
    /// open row says that, the pushed page stays the same one.
    @State private var shownPlaces: [UUID: SidebarPlace] = [:]

    /// A fresh identity per opening, as `DeepLinkFallback`.
    private struct OpenPlace: Identifiable, Hashable {
        let place: SidebarPlace
        let id = UUID()
    }
    #endif
    /// An inbound link closed the launch « Qui regarde ? » (tvOS): the root ends it.
    let onLaunchPickerClosed: () -> Void
    @State private var selectedTabID: String = "home"
    /// Deep-link item to present modally from the tab root when the user's
    /// custom menu has no Home tab to route through (see the deep-link
    /// `onChange` below). A token so it threads through `*Cover(item:)`.
    @State private var deepLinkFallback: DeepLinkFallback?
    /// Bumped by every deep link: only the LATEST request acts once
    /// `dismissPresentations` hands over — two requests waiting on the same
    /// transition get their completions in an order UIKit does not promise,
    /// and the older one could win (review round 2, R2-m1).
    @State private var deepLinkRequest = 0
    /// The « Bibliothèque » hub's kept rubrique view models — above the
    /// `TabView`, so they outlive a rubrique switch (`LibraryHubScreen`).
    @State private var libraryHub = LibraryHubCoordinator()

    /// What a tab's `NavigationStack` is the stack OF. Another account — or
    /// server — gets fresh stacks: the pages the one before had opened (its
    /// administration, its private playlists) stayed open and readable under
    /// the next one, and a pushed page has no path to empty.
    private struct TabStackID: Hashable {
        let account: String?
        /// Bumped to bring one tab back to its root.
        let restarts: Int
    }

    @State private var tabAccounts = TabAccounts()

    /// A closed tab has NO stack until it is selected (`TabAccounts`).
    private func isClosed(_ tabID: String) -> Bool {
        tabAccounts.isClosed(tabID, selected: selectedTabID, account: appState.activeAccountKey)
    }

    private struct DeepLinkFallback: Identifiable, Hashable {
        let itemId: String
        /// A fresh identity PER REQUEST, never the item id: a second request
        /// for the SAME item (two « Lire sur… » close together) arrives after
        /// `dismissPresentations` has dismissed the cover through UIKit, which
        /// SwiftUI never hears of. Re-assigning an equal value changed
        /// nothing, SwiftUI still believed the cover up, and every later
        /// request for that item presented nothing (bench 27/11, tvOS native
        /// film + film). A new identity makes SwiftUI replace the cover.
        let id = UUID()
        /// iPad at regular width: a full-size page, not the phone-sized sheet.
        /// Read ONCE, when the request arrives: following the width live, a
        /// window resized under the fiche would close and reopen it.
        var fillsScreen = false
    }

    #if os(tvOS)
    /// Snapshot of `menuConfig.resolvedTabs` used to render the tvOS tab bar.
    /// Decoupling from the live `@Observable` reads stops the `TabView`
    /// from reconfiguring its UIKit-backed bar on every mutation while the
    /// user is actively editing in the Main Menu sub-page — that reconfig
    /// (tab added/removed/reordered) made tvOS's focus engine bail out of
    /// the inner page and snap focus onto the top-bar `Réglages` pill, so
    /// every toggle felt like a full page reload. Snapshot only refreshes
    /// when the user is *not* on the menu editor.
    ///
    /// iOS does **not** use this snapshot — its tab bar has no focus engine
    /// to disturb, so it renders `menuConfig.resolvedTabs` live and a
    /// toggle/reorder is reflected in the bar immediately. Freezing iOS too
    /// was the source of "toggles don't change the menu": the bar stayed
    /// frozen the entire time the editor was open and only caught up on a
    /// clean back-out, which the user reads as the control doing nothing.
    @State private var displayedTabs: [ResolvedTab] = []

    /// The tvOS `TabView`'s identity, bumped when the selected tab's index
    /// moves (`tvTabLayout`).
    @State private var barGeneration = 0

    @State private var playerCoordinator = VideoPlayerCoordinator()

    /// Knows what the Menu button should undo in each tab. See
    /// `TVBackNavigation.swift` — the whole reason it exists is that the
    /// `.onExitCommand` below intercepts EVERY Menu press in the tab layout,
    /// `NavigationStack`'s own pop included.
    @State private var tvBack = TVBackCoordinator()
    /// Bumped by a spoken search: Search's stack is rebuilt (`openSearch`).
    @State private var searchStack = 0

    /// Focus is in the top tab bar (or on the avatar beside it) — see
    /// `TVTopBarFocus`. Starts false: a tvOS app opens with focus in a page.
    @State private var topBarHasFocus = false
    @State private var showWhoIsWatching = false
    @Environment(\.motionEffectsEnabled) private var motionEffects
    @Environment(AccountLockStore.self) private var accountLocks
    @Environment(ParentalLockController.self) private var parentalLock

    /// True only while the user is editing the menu on the Main Menu
    /// sub-page. Drives whether the bar snapshot keeps pace with the live
    /// store or stays frozen until they back out.
    private var isEditingMenu: Bool {
        settingsNav.selectedInterfaceSub == .menu
    }

    /// The Réglages « Nouveautés » replay is up. Its cover is hosted by the
    /// Réglages tab, and a menu offer accepted in it (the hub) would shift
    /// the bar: UIKit recreates that tab's hosting controller and the cover
    /// went with it (measured, Apple TV simulator, 2026-12-02). The bar —
    /// hidden by the cover anyway — is held, structural edit included, and
    /// catches up when the replay closes.
    private var isReplayingWhatsNew: Bool {
        settingsNav.showsWhatsNewReplay
    }

    /// The Live TV setup assistant is open (Réglages → TV en direct, in
    /// place). Its list add makes Live TV available, which puts « TV » in the
    /// bar: UIKit recreated the Réglages tab's hosting controller and the
    /// assistant's state went with it, mid-flow (seen 12/12, Apple TV
    /// simulator: the partial state became step 1, focus on the bar). Held
    /// like the replay, caught up when the assistant closes.
    private var holdsBarForFlow: Bool {
        settingsNav.holdsTabBar
    }

    /// The single Menu-button decision for the whole tvOS tab layout, in the
    /// owner's order (2026-12-01, every tab alike, Accueil included):
    ///
    /// 0. a player on its way → give it up;
    /// 1. something stacked in this tab (a pushed screen, a Settings sub-page)
    ///    → go back one level, wherever focus happens to sit — with focus
    ///    escaped onto the tab bar, tvOS's default would QUIT;
    /// 2. the page has a sub-menu row (`.tvSubMenu`) and focus is in neither
    ///    the row nor the bar → focus the row;
    /// 3. otherwise **nil**, which hands the press to the system: from the
    ///    content it moves focus into the tab bar on the CURRENT tab, from the
    ///    bar it suspends the app (measured 2026-12-01); from a PUSHED screen
    ///    that forgot `.tvPushedScreen()`, the stack pops natively (measured
    ///    2026-12-01, the modifier taken off a fiche pushed from the hub).
    ///    Any non-nil handler consumes the press, so nil is the only way to
    ///    get any of these.
    ///
    /// Computed at render time from observed state — `tvBack` (back entries,
    /// the sub-menu and its focus flag) and `topBarHasFocus` — so the handler
    /// is already the right one when the press arrives. Menu never switches
    /// tab.
    private var tvExitCommand: (() -> Void)? {
        let tab = selectedTabID
        switch TVBackPolicy.decide(
            isOpeningPlayer: isOpeningPlayer,
            hasBack: tvBack.canGoBack(in: tab),
            hasSubMenu: tvBack.hasSubMenu(in: tab),
            subMenuHasFocus: tvBack.subMenuHasFocus(in: tab),
            // From the bar, Menu suspends (owner's order). `topBarHasFocus`
            // follows `UIFocusSystem.didUpdateNotification`, recognising the
            // bar by STRUCTURE (`TVTopBarFocus`) — the reading the account
            // avatar has relied on since 2026-10 (the avatar counts as the
            // bar: Menu with it focused suspends — measured 2026-12-01). What
            // a WRONG reading costs:
            // - stale FALSE in the bar — MEASURED 2026-12-01 (Apple TV
            //   simulator, the flag forced false, real Menu presses): the
            //   handler's `@FocusState` write moves focus from the bar to the
            //   open pill; the next Menu, from the row, is `nil` and the
            //   system puts focus back in the bar. Not a dead press — but
            //   while the reading STAYS false, Menu alternates row ↔ bar and
            //   never suspends (the TV button still leaves the app).
            // - stale TRUE in the content — NOT measured, reasoned: `nil`,
            //   the system takes focus to the bar (the row is skipped once).
            barHasFocus: topBarHasFocus
        ) {
        case .cancelOpening: return cancelOpening
        case .goBack: return { tvBack.goBack(in: tab) }
        case .focusSubMenu: return { tvBack.focusSubMenu(in: tab) }
        case .system: return nil
        }
    }

    /// A player is on its way: from « Lecture », or from a card still looking
    /// for what to play.
    private var isOpeningPlayer: Bool { playerCoordinator.isOpening || cardActions.opening != nil }

    /// The user went elsewhere: what was on its way does not open over it.
    private func cancelOpening() {
        cardActions.cancelOpening()
        playerCoordinator.cancelOpening()
    }
    #endif

    var body: some View {
        tabs
            // Search and Settings are calm zones: people read and type there,
            // so the near ambiance plane stays away (`SeasonalAmbianceOverlay`).
            .onChange(of: selectedTabID, initial: true) { _, id in
                seasonal.setCalmZone(id == MenuEntry.searchID || id == MenuEntry.settingsID)
                tabAccounts.opened(id, by: appState.activeAccountKey)
                #if os(tvOS)
                // Behind a link's page it is never the person leaving
                // (`repairSelection`, at launch): its player still opens.
                if deepLinkFallback == nil { cancelOpening() }
                #endif
            }
            .onChange(of: appState.activeAccountKey) { _, account in
                tabAccounts.accountChanged(to: account, selected: selectedTabID)
            }
            // The « Bibliothèque » tab left or (re)joined the bar: the kept
            // models are dropped either way (`LibraryHubCoordinator.reset`).
            // Leaving: nothing forwards a refresh to them any more. Joining,
            // too: on tvOS `displayedTabs` lags while the menu editor is open,
            // so the hub page is still mounted when the tab leaves — the leave
            // reset remounts it (`generation`), it builds FRESH models, then
            // unmounts when the editor closes, and those models would miss
            // every refresh (a lowered age cap) until the tab came back.
            // Decided on the LIVE resolved tabs, on both platforms; a reset
            // costs one reload at most. `onChange` only fires on a change, so
            // every call here is a transition.
            .onChange(of: LibraryHubPolicy.isInBar(menuConfig.resolvedTabs.map(\.destination))) {
                libraryHub.reset()
            }
            #if os(iOS)
            .readsStatusVeil()
            #endif
    }

    @ViewBuilder
    private var tabs: some View {
        Group {
            #if os(tvOS)
            tvTabLayout(tabs: displayedTabs)
                .environment(playerCoordinator)
                .environment(tvBack)
                .environment(libraryHub)
                .task {
                    playerCoordinator.localizationManager = loc
                    // A channel's star in the player (the favourites' owner).
                    playerCoordinator.liveTv = liveTv
                    playerCoordinator.toasts = toasts
                    // A page opened in the tab, as the tab changed above.
                    tvBack.onPageOpened = { tab in
                        if tab == selectedTabID, deepLinkFallback == nil { cancelOpening() }
                    }
                }
                .onChange(of: showWhoIsWatching) { _, isUp in if isUp { cancelOpening() } }
            #else
            // iOS / iPadOS render the live resolved list directly — no
            // snapshot, no freeze. The bar's capacity (`MenuConfigStore
            // .capacity`: 5 on iPhone AND iPad — the 6th slot is Apple TV's
            // alone, owner 30/11 — never the size class) keeps every live
            // mutation inside `TabView`'s happy path, so a toggle / reorder
            // updates the bar the instant it happens.
            iOSTabLayout(tabs: menuConfig.resolvedTabs)
                .environment(libraryHub)
            #endif
        }
        // The bubble's identity came back (online again, signed in, Pro or
        // the age cap lifted): its count was forgotten with it — read it now,
        // not at the next return to the foreground.
        // Either half: a manager of reports who manages no request has a
        // bubble too.
        .task(id: seerr.badgeEligibility) {
            if seerr.badgeEligibility.contains(true) { await seerr.refreshBadgeCounts() }
        }
        // **RULE — an item deep link has ONE route, and it is this modal.**
        // Widget poster, Top Shelf selection, App Intent, inbound « Lire sur… »,
        // Watch Together join: every one of them presents `MediaDetailScreen`
        // modally from the tab root, whatever the menu configuration is.
        //
        // Home's `navigationDestination(item:)` cannot serve any of them:
        // re-assigning that binding does **not** swap the top of the stack, and
        // Home cannot pop a `NavigationLink` push because the stack belongs to
        // THIS view — so a link arriving while a fiche was already pushed
        // cleared its pending state and did nothing at all, with no navigation
        // and no error (verified: the second link left the screen untouched).
        // Playback requests were moved here first; a plain widget / Top Shelf
        // link kept the push route "to preserve widget UX", and kept the defect
        // with it (#171). Routing both the same way removes the defect AND the
        // variant — a menu without a Home tab already had no other route, so
        // this is now one behaviour instead of three.
        //
        // The fiche a deep link opens is a vehicle, not a destination, which is
        // the same reading that already makes this modal dismiss itself when
        // the playback it was raised for ends (`onIntentPlaybackFinished`).
        //
        // `initial: true` is load-bearing for **cold launch** (app opened FROM a
        // widget/Top Shelf tap): `onOpenURL` → `handleDeepLink` sets
        // `pendingDeepLinkItemId` during scene connect, but `MainTabView` only
        // mounts after `restoreSession()` flips `hasCheckedSession`, so the id
        // is already non-nil at mount and a plain `.onChange` never fires for
        // that baseline.
        //
        // One observer, so nothing has to stay in step with a second one: the
        // `isPendingIntentPlayback(_:)` predicate that used to split the two
        // routes was deleted with the branch it arbitrated.
        .onChange(of: appState.pendingDeepLinkItemId, initial: true) { _, newValue in
            guard let newValue else { return }
            appState.pendingDeepLinkItemId = nil
            // Whatever is open over the tabs goes first: the sheet below (and
            // the player it raises) cannot be presented over another
            // presentation — the account switcher left open made a « Lire
            // sur… » do nothing here (recette 2026-10-27, NEW-1).
            // The playback this request asked for, held until ITS fiche
            // exists: the slot is one value, and two « Lire sur… » of the SAME
            // item close together set it twice — the first request's fiche,
            // still loading, consumed it, and the second request's fiche found
            // it empty and played nothing (bench 28/11, tvOS native film +
            // film). TAKEN here (cleared) and re-armed only by the request
            // that wins: left armed, a superseded request's slot was read by
            // a later plain link of the same item as its own, or played a
            // fiche of that item opened by tap afterwards (review of 110c2ffb).
            let intent = appState.pendingIntentPlaybackItemId == newValue
                ? (ticks: appState.pendingIntentPlaybackStartTicks, wanted: true)
                : (ticks: nil, wanted: false)
            if intent.wanted {
                appState.pendingIntentPlaybackItemId = nil
                appState.pendingIntentPlaybackStartTicks = nil
            }
            deepLinkRequest &+= 1
            let request = deepLinkRequest
            PlayerPresentation.dismissPresentations {
                guard request == deepLinkRequest else { return }
                if intent.wanted {
                    appState.pendingIntentPlaybackItemId = newValue
                    appState.pendingIntentPlaybackStartTicks = intent.ticks
                }
                // The launch « Qui regarde ? » went with the rest: ended as its
                // Menu ends it, the profile kept. A search it was holding is
                // older than this link.
                if AppNavigation.arrivalGate.isHeld {
                    appState.pendingIntentSearchQuery = nil
                    onLaunchPickerClosed()
                }
                #if os(iOS)
                deepLinkFallback = DeepLinkFallback(itemId: newValue, fillsScreen: showsFloatingBar)
                #else
                deepLinkFallback = DeepLinkFallback(itemId: newValue)
                #endif
            }
        }
        // "See all" widget tile → just land on the tab, no push. `initial`: on a
        // cold launch the request is there before this view (as above).
        .onChange(of: appState.pendingDeepLinkTabId, initial: true) { _, newValue in
            guard let newValue else { return }
            appState.pendingDeepLinkTabId = nil
            switch MenuTabPolicy.deepLinkTab(newValue, in: menuConfig.resolvedTabs.map(\.id)) {
            case .select(let id):
                #if os(tvOS)
                if id == MenuEntry.searchID, let query = appState.pendingIntentSearchQuery {
                    openSearch(query)
                    return
                }
                #endif
                selectedTabID = id
            case .searchUnavailable:
                // A Siri / Shortcuts search with Search out of the menu: said
                // now and dropped, never run at the tab's next opening.
                appState.pendingIntentSearchQuery = nil
                toasts.info(loc.localized("intent.search.noTab"),
                            message: loc.localized("intent.search.noTab.message", loc.localized("tab.settings"),
                                                   loc.localized("settings.interface"),
                                                   loc.localized("settings.interface.menu")))
            case .ignore:
                break
            }
        }
        // The deep link's fiche (see the `onChange` above). iPhone and a
        // narrow iPad window: a sheet (swipe-to-dismiss); iPad at regular
        // width: a full-size page with a back button; tvOS: a full-screen
        // cover dismissed with the Menu button.
        #if os(tvOS)
        .fullScreenCover(item: $deepLinkFallback) { target in
            // One fiche PER REQUEST (`.id`): reused across two requests of
            // the same item, the fiche kept its state — its playback « in
            // flight » — and the old player's dismissal closed the NEW
            // request's modal from it (bench 28/11).
            deepLinkDetail(target).id(target.id)
        }
        #else
        .sheet(item: deepLinkBinding(fillsScreen: false)) { target in
            deepLinkDetail(target).id(target.id)
        }
        .fullScreenCover(item: deepLinkBinding(fillsScreen: true)) { target in
            deepLinkDetail(target).id(target.id)
        }
        #endif
        // The root-hosted flows stand down while the modal is up, told by
        // ASSIGNMENT from the one source of truth (`initial`: a remount never
        // inherits a modal that is gone) — see `deepLinkDetail`.
        .onChange(of: deepLinkFallback, initial: true) { old, target in
            // A Watch Together fiche gone before its playback started: nobody
            // will answer the group, as for a player given up.
            if let old, old.itemId != target?.itemId, appState.dropSessionRequest(of: old.itemId) {
                SyncPlayController.shared.playbackDidDismiss()
            }
            playlists.modalChanged(isUp: target != nil)
            seerrRequests.modalChanged(isUp: target != nil)
            cardActions.modalChanged(isUp: target != nil)
            proAccess.modalChanged(isUp: target != nil)
        }
        #if os(tvOS)
        .onAppear {
            // Initial seed — without this the bar is empty for one frame.
            if displayedTabs.isEmpty {
                displayedTabs = menuConfig.resolvedTabs
            }
        }
        .onChange(of: menuConfig.resolvedTabs) { _, new in
            // Fine-grained edits (toggle / reorder / library refresh)
            // freeze the bar while the menu editor is open — otherwise
            // every toggle reconfigures the tab bar and rips focus off
            // the row the user is touching. The bar catches up the
            // moment they back out (handled below).
            guard !isEditingMenu, !holdsBarForFlow else { return }
            displayedTabs = new
        }
        .onChange(of: isEditingMenu) { _, editing in
            // Editor just closed → flush pending edits into the bar.
            if !editing {
                displayedTabs = menuConfig.resolvedTabs
            }
        }
        .onChange(of: holdsBarForFlow) { _, held in
            // Replay or setup assistant closed → what changed meanwhile (the
            // offers the replay accepted, « TV » after a first source)
            // reaches the bar.
            if !held {
                displayedTabs = menuConfig.resolvedTabs
            }
        }
        // Not held under the « Nouveautés » replay (`isReplayingWhatsNew`): no
        // offer changes mode, kind or profile — guard them if one ever does.
        .onChange(of: menuConfig.mode) { _, _ in
            // Mode change (default ↔ custom, including Reset which forces
            // back to default) is a *structural* edit — refresh the bar
            // even while the editor is open. Same intent as the user
            // explicitly asking for a different menu.
            displayedTabs = menuConfig.resolvedTabs
        }
        .onChange(of: menuConfig.customKind) { _, _ in
            // Switching the tab source (content type ↔ library) replaces
            // the entire set of entries — refresh the bar live so the
            // user sees what they're configuring.
            displayedTabs = menuConfig.resolvedTabs
        }
        .onChange(of: menuConfig.libraryHub) { _, _ in
            // The « Bibliothèque » hub swaps Films + Séries for one tab (and
            // back) — structural like a kind change, so the bar follows live
            // while the editor is open; the toggle's toast explains the jump.
            // Not under the « Nouveautés » replay (`isReplayingWhatsNew`).
            guard !isReplayingWhatsNew else { return }
            displayedTabs = menuConfig.resolvedTabs
        }
        .onChange(of: menuConfig.activeProfileId) { _, _ in
            // A server switch loads a whole different menu profile — as
            // structural as a mode / kind change, and never a fine-grained
            // edit the freeze is meant to absorb.
            displayedTabs = menuConfig.resolvedTabs
        }
        #endif
    }

    #if os(tvOS)
    /// A search said to the Apple TV: whatever covers the tabs goes (a player
    /// included, as for an item), and Search starts from a fresh stack — a
    /// fiche pushed on it would have hidden the results. The query is armed
    /// only then, for the new screen's `.task`.
    private func openSearch(_ query: String) {
        // « Qui regarde ? » is up: it stays, and re-raises the request
        // (`reraiseHeldIntentSearch`).
        guard !AppNavigation.arrivalGate.isHeld else { return }
        appState.pendingIntentSearchQuery = nil
        deepLinkRequest &+= 1
        let request = deepLinkRequest
        PlayerPresentation.dismissPresentations {
            guard request == deepLinkRequest else { return }
            // Dismissed through UIKit, which SwiftUI never hears of.
            deepLinkFallback = nil
            showWhoIsWatching = false
            // Search on screen: one turn on another tab first. Its stack
            // rebuilt in place just after a player closed over a pushed fiche
            // left the system's bar ~50 pt too low, on every tab, until
            // relaunch (Apple TV simulator, 2026-12-29).
            let detour = selectedTabID == MenuEntry.searchID
                ? displayedTabs.first { $0.id != MenuEntry.searchID } : nil
            if let detour { selectedTabID = detour.id }
            Task { @MainActor in
                if detour != nil { await Task.yield() }
                guard request == deepLinkRequest else { return }
                appState.pendingIntentSearchQuery = query
                searchStack &+= 1
                selectedTabID = MenuEntry.searchID
            }
        }
    }
    #endif

    // MARK: - Deep-link fallback detail

    #if os(iOS)
    /// The request, for the container it was raised in. A container closing
    /// clears only its own: a newer request may already be in the other one.
    private func deepLinkBinding(fillsScreen: Bool) -> Binding<DeepLinkFallback?> {
        Binding(
            get: { deepLinkFallback?.fillsScreen == fillsScreen ? deepLinkFallback : nil },
            set: { value in
                if let value {
                    deepLinkFallback = value
                } else if deepLinkFallback?.fillsScreen == fillsScreen {
                    deepLinkFallback = nil
                }
            }
        )
    }
    #endif

    /// Modal detail shown when a `cinemax://item/{id}` deep link arrives but the
    /// active menu has no Home tab to route the push through. Wrapped in its own
    /// `NavigationStack` so cast / episode pushes work; the tvOS coordinator
    /// environment is re-injected because the cover renders outside the tab
    /// content that carries it.
    ///
    /// The playlist sheet, the Seerr request, the card menu's playback,
    /// « Lire sur… » and the Pro sheet are hosted at the app's root, which cannot present over
    /// this modal: on tvOS the root's dialog tore this fiche down and came up
    /// over Accueil. While the modal is up it hosts them itself
    /// (`host: .modal`) and the root stands down (`PresentationHost`, told
    /// from `deepLinkFallback`) — one presentation context at a time, one
    /// presenter.
    @ViewBuilder
    private func deepLinkDetail(_ target: DeepLinkFallback) -> some View {
        NavigationStack {
            // This modal exists only to carry an inbound playback — an App
            // Intent, a « Lire sur… », a Watch Together join. The user never
            // asked for the fiche, so when the player closes the presentation
            // has no reason left to stand: it went on covering the app, tab bar
            // included, until « Terminé » was pressed.
            DeepLinkedPage(
                itemId: target.itemId,
                // Only ITS OWN modal: a fiche whose playback a newer request
                // replaced hears that player's dismissal AFTER the newer
                // request's modal went up, and closing « the » modal then
                // took the newer one down — its playback never started
                // (bench 28/11, a film then a channel 0.05 s apart).
                onIntentPlaybackFinished: {
                    if deepLinkFallback?.id == target.id { deepLinkFallback = nil }
                },
                fillsScreen: target.fillsScreen,
                onClose: { deepLinkFallback = nil }
            )
        }
        .modifier(AddToPlaylistPresentation(
            presenter: playlists, appState: appState, themeManager: themeManager, loc: loc, toast: toasts,
            host: .modal))
        .modifier(SeerrRequestPresentation(
            presenter: seerrRequests, session: seerr, appState: appState, themeManager: themeManager,
            loc: loc, toasts: toasts, host: .modal))
        .modifier(RemotePlayPresentation(
            presenter: cardActions, appState: appState, themeManager: themeManager, loc: loc, toast: toasts,
            host: .modal))
        .modifier(ProUpsellPresentation(
            access: proAccess, entitlements: entitlements, earlyAdopter: earlyAdopter, proStore: proStore,
            loc: loc, themeManager: themeManager, toasts: toasts, host: .modal))
        #if os(iOS)
        .modifier(CardPlaybackPresentation(
            presenter: cardActions, appState: appState, themeManager: themeManager, loc: loc, toast: toasts,
            reviewPrompt: reviewPrompt, liveTv: liveTv, host: .modal))
        #endif
        #if os(tvOS)
        .environment(playerCoordinator)
        .tvCoverColorScheme()
        // Menu goes back ONE page. This handler swallows the stack's own pop,
        // as the tab layout's does: the pushed screens register against an id
        // of this modal's own.
        .environment(\.tvTabID, target.id.uuidString)
        .environment(tvBack)
        .onExitCommand {
            let stack = target.id.uuidString
            if isOpeningPlayer { cancelOpening() } else if tvBack.canGoBack(in: stack) { tvBack.goBack(in: stack) } else { deepLinkFallback = nil }
        }
        #endif
    }

    // MARK: - tvOS Tab Bar (native top tab bar)
    //
    // Uses the iOS 18 / tvOS 18 `Tab(value:)` API. The earlier `.tabItem
    // + .tag` pattern (pre-18) wasn't preserving child-view `@State`
    // across a `ForEach` diff when `MenuConfigStore` mutates — every
    // toggle / kind-change was remounting `SettingsScreen` and dropping
    // its `selectedCategory`/`selectedInterfaceSub`, dumping the user
    // back to the Settings landing (or rendering a transient empty
    // page). The newer `Tab(value:)` builds an identity off the `value`
    // and survives collection mutations cleanly — except that UIKit still
    // hands its hosting controllers out by POSITION, so a change that moves
    // the SELECTED tab's index rebuilds the bar (`barGeneration`).

    #if os(tvOS)
    @ViewBuilder
    private func tvTabLayout(tabs: [ResolvedTab]) -> some View {
        TabView(selection: $selectedTabID) {
            ForEach(tabs) { tab in
                Tab(value: tab.id) {
                    // Not Réglages: nothing is pushed there on tvOS, and the
                    // switch itself (« Changer de compte », « Mes serveurs »)
                    // is presented from its page.
                    let isSettings = tab.destination == .settings
                    if isSettings || !isClosed(tab.id) {
                        NavigationStack {
                            // `tvTabRoot` clears this tab's back registration: the
                            // root being on screen is the one moment we know for
                            // certain nothing is stacked on it.
                            destinationView(for: tab)
                                .tvTabRoot(tab.id)
                        }
                        .id(TabStackID(account: isSettings ? nil : appState.activeAccountKey,
                                       restarts: tab.id == MenuEntry.searchID ? searchStack : 0))
                        // On the STACK, not the root screen, so pushed
                        // destinations inherit it and can register against the
                        // right tab.
                        .environment(\.tvTabID, tab.id)
                    }
                } label: {
                    Label(tvTabTitle(tab), systemImage: tab.icon)
                        // The tab bar sets no font of its own, so it is
                        // the one surface that really collapses at the
                        // largest sizes — see `CinemaDynamicType`.
                        .layoutBoundDynamicType()
                }
            }
        }
        // Rebuilt only when the SELECTED tab's index moves
        // (`MenuTabPolicy.selectedIndexMoved`, `barGeneration`). In place,
        // UIKit reuses the hosting controllers by POSITION: « TV » inserted
        // before Réglages took Recherche's controller, Recherche took the one
        // on screen, Réglages got a new one at the end — the selection index
        // said Réglages, the pill stayed on the controller shown
        // (« Recherche ») and focus requests went nowhere until relaunch
        // (probe logs, Apple TV simulator, 12/12). Any other change keeps the
        // bar: « TV » arriving after launch, Accueil selected, must not
        // rebuild Accueil (a second home load, measured).
        .id(barGeneration)
        // tvOS has no SwiftUI `.badge`: the value goes on the bar's item.
        .background(TabBarBadgeTint(color: UIColor(themeManager.accentContainer),
                                    ink: UIColor(themeManager.onAccentContainer),
                                    label: settingsBadge,
                                    itemIndex: tabs.firstIndex { $0.destination == .settings }))
        // Multi-account: the account avatar left of the bar (TV-10). Shown as
        // long as the bar is (recette 2026-10-21; not over a scrolled page),
        // but focusable only while focus is in the bar: a left press from the
        // first tab reaches it, and a page never sees it — a focusable control
        // at the top-leading corner would take every page's initial focus (the
        // TV-06 / TV-09 trap).
        .overlay(alignment: .topLeading) {
            ZStack {
                if showsTVAccountAvatar {
                    TVAccountAvatarButton(isReachable: topBarHasFocus) { showWhoIsWatching = true }
                        .padding(.leading, CinemaTVLayout.screenPagePadding)
                        .padding(.top, CinemaTVLayout.accountAvatarTop)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
            .animation(motionEffects ? .easeInOut(duration: 0.2) : nil, value: showsTVAccountAvatar)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
            guard let inBar = TVTopBarFocus.isInTopBar(note), inBar != topBarHasFocus else { return }
            withAnimation(motionEffects ? .easeInOut(duration: 0.2) : nil) { topBarHasFocus = inBar }
        }
        .fullScreenCover(isPresented: $showWhoIsWatching) {
            WhoIsWatchingScreen(mode: .cover) { showWhoIsWatching = false }
                .environment(appState)
                .environment(themeManager)
                .environment(loc)
                .environment(toasts)
                .environment(accountLocks)
                .environment(parentalLock)
                .environment(entitlements)
                .environment(earlyAdopter)
                .environment(proStore)
        }
        // One handler for the whole layout — see `tvExitCommand`. It is
        // deliberately the ONLY `.onExitCommand` inside the tab content: an
        // ancestor handler wins over a descendant one on tvOS, so a second one
        // further down would simply never run.
        .onExitCommand(perform: tvExitCommand)
        // The selected tab left the bar (« TV » when Live TV goes away):
        // back to Accueil, else the first tab — never a selection naming no tab.
        .onChange(of: tabs) { old, new in
            // Before the repair: the decision reads the selection it makes.
            if MenuTabPolicy.selectedIndexMoved(old: old.map(\.id), new: new.map(\.id), selected: selectedTabID) {
                barGeneration &+= 1
                if selectedTabID == MenuEntry.settingsID { settingsNav.barWasRebuilt(focusWasInBar: topBarHasFocus) }
            }
            repairSelection(in: new)
        }
    }

    /// The avatar is offered to every tier (spec 2026-10-20): free lists the
    /// remembered accounts too, each asking for a sign-in. On a tab ROOT only,
    /// like iOS: a pushed page (a fiche) hides the tab bar, so the avatar was
    /// drawn there with nothing that could reach it (user, 2026-10-25) — Menu
    /// goes back to the root, where it is.
    /// The tvOS bar draws its badge OVER the end of the title (measured on
    /// the tvOS 27.2 simulator: « Réglage① »); trailing spaces make room for it.
    private func tvTabTitle(_ tab: ResolvedTab) -> String {
        let title = tab.displayTitle(loc)
        guard tab.destination == .settings, let settingsBadge else { return title }
        return title + String(repeating: "\u{2002}", count: settingsBadge.count + 1)
    }

    private var showsTVAccountAvatar: Bool {
        appState.isAuthenticated && !tvBack.canGoBack(in: selectedTabID)
            && (topBarHasFocus || !tvBack.pageIsScrolled(in: selectedTabID))
    }
    #endif

    // MARK: - iOS / iPadOS — adaptive tab bar ↔ sidebar

    #if !os(tvOS)
    /// Uses the iOS 18 `Tab` API with `.tabViewStyle(.sidebarAdaptable)` so iPhone gets
    /// a bottom tab bar while iPad regular width gets a native sidebar.
    ///
    /// Deliberately *not* tagging the Search tab with `role: .search`: per Apple's
    /// WWDC 2024 docs, a `.search` role tab is force-placed at the trailing edge
    /// of the iPhone tab bar regardless of declaration order, which conflicts
    /// with this app's user-reorderable menu and was causing the selection to
    /// snap to Search after a drag-reorder.
    @ViewBuilder
    private func iOSTabLayout(tabs: [ResolvedTab]) -> some View {
        let pinned = showsFloatingBar ? FloatingBarPolicy.pinnedTabIDs(in: tabs.map(\.id)) : []
        TabView(selection: $selectedTabID) {
            ForEach(tabs) { tab in
                if tab.destination == .libraryHub {
                    // The iPad sidebar row's long-press menu of rubriques (a
                    // long press does nothing in a bar) — the ONLY modifier a
                    // `Tab` carries. Never a presentation modifier on a `Tab`:
                    // UIKit asserts « UIViewController cannot be shared
                    // between multiple UITab » when the tab set is rebuilt
                    // (Navigation RULE).
                    standardTab(tab, isPinned: false)
                        .contextMenu { hubContextMenu(tabID: tab.id) }
                } else {
                    standardTab(tab, isPinned: pinned.contains(tab.id))
                }
            }
        }
        .background(TabBarBadgeTint(color: UIColor(themeManager.accentContainer),
                                    ink: UIColor(themeManager.onAccentContainer),
                                    label: settingsBadge))
        .tabViewStyle(.sidebarAdaptable)
        .tabViewSidebarFooter {
            if showsFloatingBar { sidebarFooter(tabs: tabs) }
        }
        .task(id: SidebarLoad(isShown: showsFloatingBar, accountKey: appState.activeAccountKey,
                              userId: appState.currentUserId, refreshes: sidebarRefreshes)) {
            guard showsFloatingBar else { return }
            await sidebar.load(accountKey: appState.activeAccountKey, userId: appState.currentUserId,
                               api: appState.apiClient)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { _ in
            sidebarRefreshes &+= 1
        }
        // The first playlist, or the last one gone.
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxPlaylistsChanged)) { _ in
            sidebarRefreshes &+= 1
        }
        // Another account: nothing it did not open stays open (`TabStackID`
        // rebuilds the stacks; this is what they would push again).
        .onChange(of: appState.activeAccountKey) { openPlaces = [:] }
        .tint(themeManager.accentContainer)
        .sensoryFeedback(.selection, trigger: selectedTabID)
        // The selected tab left the bar (« TV » when Live TV goes away):
        // back to Accueil, else the first tab — never a selection naming no tab.
        .onChange(of: tabs) { _, new in repairSelection(in: new) }
    }

    private struct SidebarLoad: Equatable {
        let isShown: Bool
        let accountKey: String?
        let userId: String?
        let refreshes: Int
    }

    private func sidebarFooter(tabs: [ResolvedTab]) -> some View {
        let isKnown = sidebar.accountKey == appState.activeAccountKey
        return SidebarPlacesFooter(
            library: SidebarPolicy.libraryPlaces(
                tabs: tabs.map(\.destination), collectionTypes: isKnown ? sidebar.collectionTypes : nil),
            genres: isKnown ? SidebarPolicy.genrePlaces(sidebar.genres) : [],
            open: openPlace(in: tabs),
            accent: themeManager.accent,
            loc: loc
        ) { open($0, in: tabs) }
    }

    /// What is on screen, as a sidebar entry: the place pushed in this tab, or
    /// the « Bibliothèque » tab's open rubrique.
    private func openPlace(in tabs: [ResolvedTab]) -> SidebarPlace? {
        if let pushed = openPlaces[selectedTabID] { return shownPlaces[pushed.id] ?? pushed.place }
        guard tabs.first(where: { $0.id == selectedTabID })?.destination == .libraryHub else { return nil }
        return SidebarPlace(LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique))
    }

    /// A rubrique of the « Bibliothèque » tab opens there, as from the tab's
    /// long-press menu; anything else is pushed in the current tab, so Back
    /// returns where the person was.
    private func open(_ place: SidebarPlace, in tabs: [ResolvedTab]) {
        if let rubrique = place.rubrique, let hub = tabs.first(where: { $0.destination == .libraryHub }) {
            openHub(rubrique, tabID: hub.id)
        } else if openPlaces[selectedTabID] != nil {
            // Swapped in place, the new one would arrive UNDER a fiche opened
            // from the old one: back to the tab's root first.
            let tabID = selectedTabID
            withTransaction(\.disablesAnimations, true) { openPlaces[tabID] = nil }
            Task { openPlaces[tabID] = OpenPlace(place: place) }
        } else {
            openPlaces[selectedTabID] = OpenPlace(place: place)
        }
    }

    /// From the sidebar, a rubrique is chosen with a fiche possibly open in the
    /// « Bibliothèque » tab: the rubrique changed under it and nothing showed.
    /// A fresh stack brings the tab back to its root; the rubriques keep their
    /// models (`LibraryHubCoordinator`), so nothing is loaded again.
    private func openHub(_ rubrique: LibraryRubrique, tabID: String) {
        libraryHub.select(rubrique, in: menuConfig)
        openPlaces[tabID] = nil
        hubStack &+= 1
        selectedTabID = tabID
    }

    private func openPlaceBinding(_ tabID: String) -> Binding<OpenPlace?> {
        Binding(get: { openPlaces[tabID] }, set: { openPlaces[tabID] = $0 })
    }

    /// The window shows the iPad's floating bar and its sidebar.
    private var showsFloatingBar: Bool {
        FloatingBarPolicy.isShown(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                                  isRegularWidth: sizeClass == .regular)
    }

    /// One tab of the bar: its own `NavigationStack` around the destination.
    /// `isPinned`: icon alone at the end of the iPad's floating bar
    /// (`FloatingBarPolicy.pinnedTabIDs`); the sidebar and VoiceOver keep the
    /// name.
    private func standardTab(_ tab: ResolvedTab, isPinned: Bool) -> some TabContent<String> {
        Tab(value: tab.id) {
            if !isClosed(tab.id) {
                NavigationStack {
                    destinationView(for: tab)
                        // Who is watching, on every tab root but Réglages (its
                        // profile card is the same door), leading: the
                        // avatar opens the profile switcher (multi-account),
                        // or the account change without the Pro. On the root
                        // only — a pushed page's leading slot is its back
                        // button, and the player hides the bar anyway.
                        .toolbar { if tab.destination != .settings { AccountAvatarToolbarItem() } }
                        .navigationDestination(item: openPlaceBinding(tab.id)) { opened in
                            SidebarPlaceScreen(place: opened.place) { shownPlaces[opened.id] = $0 }
                                .id(opened.id)
                        }
                }
                .id(TabStackID(account: appState.activeAccountKey, restarts: tab.destination == .libraryHub ? hubStack : 0))
            }
        } label: {
            Label(tab.displayTitle(loc), systemImage: tab.icon)
                // The tab bar sets no font of its own, so it is
                // the one surface that really collapses at the
                // largest sizes — see `CinemaDynamicType`.
                .layoutBoundDynamicType()
        }
        .tabPlacement(isPinned ? .pinned : .automatic)
        .badge(badge(for: tab))
    }

    /// The iPad sidebar row's long-press menu: picking a rubrique opens it
    /// AND selects the tab. The open rubrique is checked, as in the title
    /// menu — a `Toggle` is what a menu draws with its native checkmark; any
    /// tap (on or off) picks its rubrique.
    @ViewBuilder
    private func hubContextMenu(tabID: String) -> some View {
        let open = LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)
        ForEach(LibraryRubrique.offered) { rubrique in
            Toggle(isOn: Binding(
                get: { rubrique == open },
                set: { _ in openHub(rubrique, tabID: tabID) }
            )) {
                Label(loc.localized(rubrique.titleKey), systemImage: rubrique.icon)
            }
        }
    }
    #endif

    /// `MenuTabPolicy.selection(after:in:)` — written only when it changes.
    private func repairSelection(in tabs: [ResolvedTab]) {
        let repaired = MenuTabPolicy.selection(after: selectedTabID, in: tabs.map(\.id))
        if repaired != selectedTabID { selectedTabID = repaired }
    }

    // MARK: - Requests waiting + reports open (Seerr managers)

    /// « 3 », « 99+ », or nothing — the Réglages tab's bubble.
    private var settingsBadge: String? {
        SeerrPendingModel.badgeLabel(seerr.settingsBadgeCount)
    }

    private func badge(for tab: ResolvedTab) -> Text? {
        guard tab.destination == .settings, let settingsBadge else { return nil }
        return Text(settingsBadge)
    }

    // MARK: - Destination dispatch

    /// Resolves a `ResolvedTab` to its content view. iPhone overflow (>5 tabs)
    /// is handled by SwiftUI's native `TabView` — no custom More surface
    /// here, the system creates one with the iOS 26 liquid-glass treatment.
    @ViewBuilder
    func destinationView(for tab: ResolvedTab) -> some View {
        switch tab.destination {
        case .home:
            HomeScreen()
        case .search:
            SearchScreen()
        case .settings:
            SettingsScreen()
        case .mediaLibrary(let kind):
            MediaLibraryScreen(itemType: kind)
        case .libraryView(let id, let name, let kind):
            // `kind` is nil for mixed / Other libraries — propagate so the
            // screen skips the `includeItemTypes` filter and surfaces every
            // item in the parent folder regardless of how Jellyfin typed it.
            MediaLibraryScreen(itemType: kind, parentId: id, overrideTitle: name)
        case .libraryFolders(let id, let name, let isPlaylist):
            // A Playlists view lists the same playlists `getPlaylists` returns,
            // but only that read carries `canDelete` (the card's rename /
            // delete guard) — through `.parent` the tab's cards could not be
            // managed while Home's « Voir tout » could. Collections keep the
            // folder read.
            LibraryFolderBrowseScreen(source: isPlaylist ? .playlists : .parent(id), title: name, isPlaylist: isPlaylist)
        case .liveTv:
            LiveTvScreen()
        case .libraryHub:
            LibraryHubScreen()
        }
    }
}

// MARK: - The account behind each tab

/// A tab out of sight whose account has left is CLOSED until it is selected.
/// Rebuilt behind another tab, its screen hears `onAppear`, and Home polled the
/// server unseen; kept, the system showed it again just before the selection
/// moved, and its first load went out twice. A tab never opened is not one: the
/// system builds its page once.
struct TabAccounts {
    /// The account each tab was last on screen under, `""` once it has left.
    private var accounts: [String: String] = [:]

    func isClosed(_ tab: String, selected: String, account: String?) -> Bool {
        guard tab != selected, let opener = accounts[tab] else { return false }
        return opener != account
    }

    mutating func opened(_ tab: String, by account: String?) { accounts[tab] = account }

    /// The others for good: a switch back must not rebuild them out of sight.
    mutating func accountChanged(to account: String?, selected: String) {
        accounts = accounts.mapValues { _ in "" }
        accounts[selected] = account
    }
}

// MARK: - What a link opens

/// The page of the item a link names. A link carries an id and no type: the
/// fiche opens at once, and gives way to a playlist's own page when that is
/// what the item turns out to be. The fiche knows nothing of playlists: no
/// titles, no « Lecture ». Asked beside the fiche's own load, `getItem` is the
/// SAME request (coalesced): a film or a series costs nothing more.
private struct DeepLinkedPage: View {
    let itemId: String
    let onIntentPlaybackFinished: () -> Void
    let fillsScreen: Bool
    let onClose: () -> Void
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @State private var playlist: Playlist?
    /// The playlist's « Trier » mode has its own « Terminé »: the sheet's,
    /// beside it, closed the page instead.
    @State private var isSorting = false

    private struct Playlist {
        let title: String
        let canManage: Bool
    }

    var body: some View {
        page
            #if os(iOS)
            .toolbar {
                if fillsScreen {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onClose) {
                            Label(loc.localized("action.back"), systemImage: "chevron.backward")
                        }
                    }
                } else if !isSorting {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(loc.localized("action.done"), action: onClose)
                    }
                }
            }
            #endif
    }

    @ViewBuilder
    private var page: some View {
        if let playlist {
            PlaylistDetailScreen(
                playlistId: itemId, title: playlist.title, canManage: playlist.canManage,
                onSorting: { isSorting = $0 })
        } else {
            MediaDetailScreen(
                itemId: itemId, onIntentPlaybackFinished: onIntentPlaybackFinished,
                // The server was away: this question had no answer either.
                onReloadAfterFailure: { Task { await lookForPlaylist() } }
            )
            .task { await lookForPlaylist() }
        }
    }

    private func lookForPlaylist() async {
        // An inbound playback is the fiche's to start.
        guard appState.pendingIntentPlaybackItemId != itemId, let userId = appState.currentUserId,
              let item = try? await appState.apiClient.getItem(userId: userId, itemId: itemId),
              item.type == .playlist else { return }
        playlist = Playlist(title: item.name ?? "", canManage: item.canDelete == true)
    }
}

// MARK: - Tab badge colour

/// Paints the tab bar's badges in the accent instead of the system red. SwiftUI
/// offers no colour for `.badge`, and `UITabBarItem.appearance()` is ignored by
/// the iOS 27 bar (measured on the simulator, 2026-11-08): the colour has to be
/// set on the bar's own items, found from the window. Re-applied whenever the
/// colour or the label changes.
private struct TabBarBadgeTint: UIViewRepresentable {
    let color: UIColor
    let ink: UIColor
    let label: String?
    /// tvOS only: the item that carries `label` itself (no SwiftUI `.badge`
    /// there). `nil` on iOS, where `.badge` sets the value.
    var itemIndex: Int?

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let color = color, ink = ink, label = label, itemIndex = itemIndex
        // After SwiftUI has pushed this pass's badge values to the items.
        DispatchQueue.main.async {
            guard let root = view.window?.rootViewController else { return }
            #if os(iOS)
            if let window = view.window { Self.paintFloatingBadges(in: window, color: color, ink: ink) }
            #endif
            for controller in Self.tabBarControllers(from: root) {
                if let itemIndex, let items = controller.tabBar.items, items.indices.contains(itemIndex) {
                    for (index, item) in items.enumerated() {
                        item.badgeValue = index == itemIndex ? label : nil
                    }
                    controller.tabBar.setNeedsLayout()
                    controller.tabBar.layoutIfNeeded()
                }
                Self.paint(controller, color: color, ink: ink)
            }
        }
    }

    private static func tabBarControllers(from root: UIViewController) -> [UITabBarController] {
        var found: [UITabBarController] = []
        var stack = [root]
        while let next = stack.popLast() {
            if let tabs = next as? UITabBarController { found.append(tabs) }
            stack.append(contentsOf: next.children)
            if let presented = next.presentedViewController { stack.append(presented) }
        }
        return found
    }

    private static func paint(_ controller: UITabBarController, color: UIColor, ink: UIColor) {
        let items = (controller.tabBar.items ?? []) + (controller.viewControllers ?? []).map(\.tabBarItem)
        for item in items {
            item.badgeColor = color
            item.setBadgeTextAttributes([.foregroundColor: ink], for: .normal)
        }
    }

    #if os(iOS)
    /// The iPad's floating tab bar (iPadOS 18+) draws its badge as a view of
    /// its own, painted system red, that reads neither the item's colour nor
    /// the bar's appearance (measured on the iPadOS 27.2 simulator: a
    /// `_UIBarBadgeView` inside `_UIFloatingTabBarItemView`). Found by class
    /// name and given the colour through public `UIView` properties only; if
    /// UIKit renames it, the badge simply stays red.
    private static func paintFloatingBadges(in root: UIView, color: UIColor, ink: UIColor) {
        var stack = [root]
        while let next = stack.popLast() {
            if String(describing: type(of: next)).contains("BarBadgeView"),
               let parent = next.superview, String(describing: type(of: parent)).contains("FloatingTabBar") {
                next.backgroundColor = color
                for case let label as UILabel in next.subviews { label.textColor = ink }
            }
            stack.append(contentsOf: next.subviews)
        }
    }

    #endif
}
