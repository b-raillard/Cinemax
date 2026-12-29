import SwiftUI
import CinemaxKit
import JellyfinAPI

struct HomeScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.seasonID) private var seasonID
    @AppStorage(SettingsKey.seasonalRow) private var showSeasonRow: Bool = SettingsKey.Default.seasonalRow
    @Environment(ToastCenter.self) private var toast
    /// « Reprendre ici » (Pro): what plays on another device is shown only
    /// when `allows(.resumeHere)` — never whether something plays.
    @Environment(ProFeatureAccess.self) private var proAccess
    /// The season's request row (« À demander pour Noël ») — optional, like
    /// the fiche's: a host without them draws no such row.
    @Environment(SeerrSession.self) private var seerr: SeerrSession?
    @Environment(SeerrRequestPresenter.self) private var seerrRequests: SeerrRequestPresenter?
    @Environment(NetworkMonitor.self) private var network: NetworkMonitor?
    @Environment(\.scenePhase) private var scenePhase
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @Environment(\.motionEffectsEnabled) private var motionEffects
    /// When the skeleton last gave way to content — drives `.contentReveal`.
    @State private var revealClock = ContentRevealClock()
    #if os(iOS)
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    /// Index of the hero currently shown in the rotating carousel (iOS only —
    /// tvOS keeps a single static hero; the focus engine + `.focusSection` rules
    /// make auto-advancing focusable chrome hazardous there).
    @State private var heroIndex = 0
    /// The iPad's layout, `nil` at every other size — see `TabletLayout`.
    @State private var tablet: TabletLayout?
    #endif
    #if os(tvOS)
    /// The hero's main button (« Lecture » / « Reprendre ici »). Down from the
    /// tab bar lands on it: left to the engine, it picked « Plus d'infos »,
    /// the button right under « Accueil » (integration report 2026-10-25, OBS-2).
    @FocusState private var heroPlayFocused: Bool
    /// The « Reprendre » / « À suivre » card under the focus (`HomeCardFocusKeeper`).
    @FocusState private var focusedCard: HomeCardFocus?
    #endif
    @State private var viewModel = HomeViewModel()
    @State private var prefetcher = PosterPrefetcher()

    @AppStorage(SettingsKey.homeShowContinueWatching) private var showContinueWatching: Bool = SettingsKey.Default.homeShowContinueWatching
    @AppStorage(SettingsKey.homeShowNextUp) private var showNextUp: Bool = SettingsKey.Default.homeShowNextUp
    @AppStorage(SettingsKey.homeShowRecentlyAdded) private var showRecentlyAdded: Bool = SettingsKey.Default.homeShowRecentlyAdded
    @AppStorage(SettingsKey.homeShowFavorites) private var showFavorites: Bool = SettingsKey.Default.homeShowFavorites
    @AppStorage(SettingsKey.homeShowPlaylists) private var showPlaylists: Bool = SettingsKey.Default.homeShowPlaylists
    @AppStorage(SettingsKey.homeShowUpcoming) private var showUpcoming: Bool = SettingsKey.Default.homeShowUpcoming
    @AppStorage(SettingsKey.homeShowCollections) private var showCollections: Bool = SettingsKey.Default.homeShowCollections
    @AppStorage(SettingsKey.homeShowBecauseYouWatched) private var showBecauseYouWatched: Bool = SettingsKey.Default.homeShowBecauseYouWatched
    /// Drives the "View All" push from the Favorites row to `FavoritesScreen`.
    /// A token (not a Bool) so it threads through `navigationDestination(item:)`,
    /// hoisted to the screen root per the lazy-container navigation RULE.
    @State private var favoritesDestination: FavoritesDestination?
    /// « Tout voir » on the season row — same hoisting as Favorites.
    @State private var seasonDestination: SeasonDestination?
    /// The season's films to request, shared with their « Tout voir » page.
    @State private var seasonRequests = SeasonRequestsModel()
    @State private var playlistsDestination: PlaylistsDestination?
    /// One playlist, opened from a card on the rail.
    @State private var playlistDestination: PlaylistDestination?
    /// Rename / delete raised from a playlist card's menu. Screen-level: the
    /// cards sit in a `LazyHStack`, where a dialog attached to the cell would
    /// die with it (see `PlaylistManagementRequest`).
    @State private var playlistManagement: PlaylistManagementRequest?
    /// "Go to series" target raised from a card's context menu. State lives
    /// here and the destination is hoisted to the screen body: SwiftUI
    /// ignores `navigationDestination(item:)` inside a `LazyHStack`, where the
    /// cards that fire it live.
    @State private var seriesDestination: SeriesDestination?
    @AppStorage(SettingsKey.homeShowGenreRows) private var showGenreRows: Bool = SettingsKey.Default.homeShowGenreRows
    @AppStorage(SettingsKey.homeShowWatchingNow) private var showWatchingNow: Bool = SettingsKey.Default.homeShowWatchingNow
    /// Raw JSON of the user's picked genres. Held here only to observe changes
    /// made in Settings → Interface → Home page and refresh the rows live.
    @AppStorage(SettingsKey.homeSelectedGenres) private var selectedGenresJSON: String = ""

    /// Tracks whether this screen is currently on-screen so refresh
    /// notifications can be deferred while Home sits idle behind another tab
    /// (visited tabs stay alive inside `TabView`). Degrades safely: if
    /// `onDisappear` doesn't fire in some container, `isVisible` stays true and
    /// behavior falls back to today's immediate reload.
    @State private var isVisible = false
    /// Non-nil while a join round-trip is in flight, so a second press on the
    /// same card can't open two sessions.
    @State private var joiningGroupId: String?
    /// A `.cinemaxShouldRefreshCatalogue` arrived while hidden — run the full
    /// reload on next appear. Subsumes any pending userData refresh.
    @State private var pendingFullReload = false
    /// A `.cinemaxItemUserDataChanged` arrived while hidden — run the targeted
    /// rail refresh on next appear. Coalesces naturally: several while hidden
    /// collapse into one refresh on appear.
    @State private var pendingUserDataRefresh = false
    /// When the app went to the background (`nil` on screen). Continuous, so
    /// the time the device slept counts.
    @State private var awaySince: ContinuousClock.Instant?
    /// The app was away long enough for another device to have moved something,
    /// and Home has not asked yet: hidden, under a player, or the server did
    /// not answer. Kept until `runPendingReturnRefresh` has served it.
    @State private var pendingReturnRefresh = false
    /// False until Home's own first appearance has been served by `load()`, so
    /// the arrival refresh below doesn't duplicate it on a cold launch.
    @State private var liveRowPrimed = false
    /// Card → fiche zoom (iOS). One namespace for the whole screen; every rail
    /// tags its cards with its own surface, because the same title routinely
    /// sits in several rails at once — see `CardZoom`.
    @Namespace private var zoomNamespace

    /// Skeleton while there is NOTHING to show yet: the first load, and a
    /// phase-1-empty result still filling later phases — the all-empty state
    /// must only appear once the *entire* load finishes, never as a mid-load
    /// flash (genre rows populate after the hero/rails).
    ///
    /// A reload over content already on screen (pull-to-refresh) keeps that
    /// content and updates it in place: swapping the whole page for the
    /// skeleton and back made it vanish and jump under the refresh control —
    /// the owner's screen recording, 2026-11-20.
    private var showsSkeleton: Bool {
        isHomeEmpty && (viewModel.isLoading || !viewModel.isFullyLoaded)
    }

    var body: some View {
        // Noted from body on purpose: the stamp must exist before the revealed
        // rows' `onAppear` (see `ContentRevealClock`).
        let skeleton = revealClock.noting(skeletonVisible: showsSkeleton, motionEnabled: motionEffects)
        ZStack {
            SeasonalBackdrop(cornerDecor: false).ignoresSafeArea()
            #if os(iOS)
            TabletLayoutReader(layout: $tablet)
            #endif

            if skeleton {
                loadingSkeleton
                    .transition(.opacity)
            } else if isHomeEmpty, let failure = viewModel.loadFailure {
                // Every source failed: never « Votre bibliothèque est vide »,
                // which told an offline user their content was gone.
                homeErrorState(failure)
            } else if isHomeEmpty {
                homeEmptyState
            } else {
                content
                    .environment(\.contentRevealClock, revealClock)
            }

            // The season's frost, in FRONT of the hero (the backdrop's is off).
            SeasonalTopDecor().ignoresSafeArea()
        }
        .animation(CinemaMotion.gated(CinemaMotion.skeletonFade, enabled: motionEffects), value: skeleton)
        #if os(iOS)
        .navigationTitle(loc.localized("tab.home"))
        .navigationBarTitleDisplayMode(.inline)
        // Beside an open sidebar the bar writes the title, dark on the hero.
        .toolbar(removing: tablet == nil ? nil : .title)
        #endif
        .task {
            viewModel.allowsElsewhere = { [proAccess] in proAccess.allows(.resumeHere) }
            await viewModel.loadInitial(using: appState)
            prefetchCardImages()
        }
        // A purchase, a refund or the Debug tier: the pills follow at once.
        .onChange(of: proAccess.allows(.resumeHere)) {
            Task { await viewModel.refreshElsewhere(using: appState) }
        }
        // Back to the app (the remote picked up, the phone unlocked): what
        // plays elsewhere is asked at once, not at the next 20 s tick — and,
        // after a real absence, what another device watched meanwhile.
        .onChange(of: scenePhase) { _, phase in scenePhaseDidChange(to: phase) }
        #if os(iOS)
        // Siri matches « Lis <titre> dans JellyGlass » only against the titles
        // the app handed it (`MediaItemQuery.suggestedEntities`: the resume and
        // next-up rails). Re-handed whenever those rails change.
        .onChange(of: siriSuggestionIDs) {
            CinemaxShortcuts.rehandSuggestions()
        }
        #endif
        // `initial` hands the row to the view model before its first load
        // reads it (that load fetches it); a later change — the season, or
        // its row switch — re-fetches just that row.
        //
        // ONE `onChange` for both season rows (this body is at the
        // type-checker's limit): the key's second half is the request row's
        // own trigger — Seerr connects AFTER Home's first load.
        .onChange(of: seasonRowsKey, initial: true) { old, new in
            viewModel.setSeasonRow(seasonRow)
            // Its « Tout voir » goes with the row: the destination below draws
            // nothing without a row, so switching the theme or the row off in
            // Settings left a black page with only a back button (recette 2026-10-02).
            if seasonRow == nil, seasonDestination == .library { seasonDestination = nil }
            if seasonRequestRow == nil, seasonDestination == .requests { seasonDestination = nil }
            // The genre rows too: in season they leave out the season row's genre.
            if old.library != new.library {
                Task {
                    await viewModel.refreshSeasonRow(using: appState)
                    if showGenreRows { await viewModel.reloadGenreRows(using: appState) }
                }
            }
            if old == new || old.requests != new.requests { reloadSeasonRequests() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { note in
            // The route owner's launch refresh: only when Home's load went out
            // on another dial — at home it waited for the route already.
            if note.object is ServerRouteController,
               !viewModel.needsRouteReload(currentDial: appState.apiClient.currentDialURL()) { return }
            // Tier-1: full reload while visible, otherwise defer to next appear.
            if isVisible { performFullReload() } else { pendingFullReload = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxItemUserDataChanged)) { _ in
            // Tier-2: targeted rail refresh while visible, otherwise defer. This
            // also handles Home's own Continue Watching mutations (posted by
            // `mutateResumeItem`), so the resume rail is fetched exactly once.
            // A playback that ended here (the stop report posts this) also
            // ends the hand-off memory, and « Reprendre ici » is asked at once:
            // the other device may just have taken the film back (YOU-2).
            viewModel.forgetHandOffs()
            if isVisible {
                Task {
                    await viewModel.refreshUserDataRails(using: appState)
                    await runPendingReturnRefresh()
                    await viewModel.refreshElsewhere(using: appState)
                }
            } else {
                pendingUserDataRefresh = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxFavoritesChanged)) { _ in
            Task { await viewModel.refreshFavorites(using: appState) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxPlaylistsChanged)) { _ in
            Task { await viewModel.refreshPlaylists(using: appState) }
        }
        // Somebody opened a session and told us about it. No deferred-while-
        // hidden flag here, unlike the two tiers above: the message that raises
        // this says « va sur ton accueil », and the arrival refresh in the poll
        // task below already covers a viewer who is not on Accueil yet — which
        // is the ordinary case. This branch is for the one who already is.
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxLiveSessionsChanged)) { _ in
            guard isVisible else { return }
            Task { await viewModel.refreshLiveRow(using: appState) }
        }
        // Genre selection changed in Settings → refresh just the genre rows.
        .onChange(of: selectedGenresJSON) {
            Task { await viewModel.reloadGenreRows(using: appState) }
        }
        // A rail the user has just switched back ON has no content: `load()`
        // skips fetching a disabled rail, so without this the row would stay
        // empty until the next tier-1 refresh or app launch — which reads as a
        // broken setting. Only the rails that just APPEARED are fetched, one
        // targeted request each, never a reload (which would flip `isLoading`
        // and cost the user their scroll position).
        //
        // One `onChange` over a set rather than seven over `Bool`s: seven
        // modifiers on this body defeat the type-checker outright ("unable to
        // type-check this expression in reasonable time").
        .onChange(of: enabledRails) { was, now in
            for rail in now.subtracting(was) {
                Task { await viewModel.refreshRail(rail, using: appState) }
            }
        }
        // NOTE — Home deliberately hosts NO deep-link destination any more
        // (#171): an item deep link is presented modally by `MainTabView`, the
        // only route that survives this stack already having a fiche pushed.
        // See the one-route RULE on its `pendingDeepLinkItemId` observer.
        //
        // "View All" on the Favorites row → full favorites grid. Hoisted to the
        // screen root (NOT inside the lazy scroll content — lazy-container RULE).
        .navigationDestination(item: $favoritesDestination) { _ in
            FavoritesScreen()
                .tvPushedScreen()
        }
        .navigationDestination(item: $seasonDestination) { destination in
            seasonDestinationView(destination)
        }
        // "View All" on the Playlists row → every playlist, read straight from
        // `getPlaylists` so the screen doesn't depend on the server exposing a
        // Playlists view. Same hoisting rule as above.
        .navigationDestination(item: $playlistsDestination) { _ in
            LibraryFolderBrowseScreen(
                source: .playlists,
                title: loc.localized("home.playlists"),
                isPlaylist: true
            )
            // Marked HERE, not inside the screen: the same view doubles as the
            // root of a Collections / Playlists tab, where it must not register
            // itself as its own "back" target.
            .tvPushedScreen()
        }
        // One playlist's contents, in playlist order and reorderable — its card
        // drills INTO it rather than opening an item detail.
        .navigationDestination(item: $playlistDestination) { target in
            PlaylistDetailScreen(playlistId: target.id, title: target.name, canManage: target.canManage)
        }
        // "Go to series" from an episode card's context menu. Hoisted to the
        // screen root for the same reason as `favoritesDestination` above.
        .seriesDestinationHost($seriesDestination)
        // Rename / delete from a playlist card's menu — the ONE modifier the
        // playlist management adds to this body (the type-checker is at its
        // limit here, see `enabledRails`).
        .playlistManagement($playlistManagement)
        .onAppear {
            isVisible = true
            // Consume any refresh deferred while hidden. A pending full reload
            // subsumes a pending targeted refresh — run only the heavier one.
            if pendingFullReload {
                let owed = pendingUserDataRefresh || pendingReturnRefresh
                pendingFullReload = false
                pendingUserDataRefresh = false
                pendingReturnRefresh = false
                performFullReload(inPlaceOfRefresh: owed)
            } else if pendingUserDataRefresh || pendingReturnRefresh {
                let userDataChanged = pendingUserDataRefresh
                pendingUserDataRefresh = false
                Task {
                    if userDataChanged { await viewModel.refreshUserDataRails(using: appState) }
                    await runPendingReturnRefresh()
                }
            }
        }
        .onDisappear { isVisible = false }
        // The « En direct » row is the ONLY door into a session somebody else
        // opened, and nothing pushes it open: `/SyncPlay/List` has no realtime
        // counterpart (Jellyfin broadcasts group updates to a group's own
        // members only, so a non-member hears nothing), Home loads once behind
        // `hasLoaded`, and tvOS has no pull-to-refresh at all. Measured on
        // 2026-09-05 with two accounts: a session opened on the phone never
        // appeared on an Apple TV sitting on Accueil — while the host's lobby
        // was promising « la séance y apparaît tant qu'elle est ouverte ».
        //
        // So Home re-asks, quietly, and only while it is the visible tab. The
        // cost is one small JSON request per interval, and none at all for an
        // account whose permissions let neither source return anything (both
        // fetches are gated before the network call). It refreshes the row
        // alone — never `reload()`, which would flip `isLoading` and drop the
        // viewer's scroll position every interval.
        .task(id: isVisible) {
            let polls = showWatchingNow || proAccess.allows(.resumeHere)
            guard isVisible, polls else { return }
            // Re-ask on ARRIVAL, not a full interval later. The loop used to
            // sleep first, so somebody told « rejoins-moi, la séance est sur ton
            // accueil » walked to Accueil and found the row still empty for up
            // to 20 s — with no way to hurry it on tvOS, which has no
            // pull-to-refresh. The very first appearance is left to `load()`,
            // which already fetches the row.
            if liveRowPrimed {
                await refreshPolledRows()
            } else {
                liveRowPrimed = true
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.liveRowPollInterval))
                guard !Task.isCancelled, isVisible else { return }
                await refreshPolledRows()
            }
        }
    }

    /// Seconds between two « En direct » polls. Long enough to be invisible in
    /// server logs, short enough that someone told « rejoins-moi » finds the
    /// card there by the time they have reached their Accueil.
    private static let liveRowPollInterval: Double = 20

    /// The poll's two passengers: « En direct » (its rail switch) and
    /// « Reprendre ici » (the Pro gate, read inside the view model).
    private func refreshPolledRows() async {
        // An Apple TV wakes before its network: what failed then is asked again.
        await runPendingReturnRefresh()
        if showWatchingNow { await viewModel.refreshLiveRow(using: appState) }
        await viewModel.refreshElsewhere(using: appState)
    }

    private func scenePhaseDidChange(to phase: ScenePhase) {
        if phase == .background, awaySince == nil { awaySince = .now }
        guard phase == .active else { return }
        let away = awaySince.map { $0.duration(to: .now) }
        awaySince = nil
        if HomeReturnPolicy.isAbsence(away) {
            // Now, whoever reads first: « Reprendre » is cached for 30 s, and
            // a Home seen again later must not be served what it held before.
            appState.apiClient.invalidateUserDataCaches()
            pendingReturnRefresh = true
        }
        guard isVisible else { return }
        Task {
            await runPendingReturnRefresh()
            await viewModel.refreshElsewhere(using: appState)
        }
    }

    /// Never through `.cinemaxItemUserDataChanged`: its handler forgets the
    /// « Reprendre ici » hand-offs, and nothing was played here.
    private func runPendingReturnRefresh() async {
        guard pendingReturnRefresh, HomeReturnPolicy.refreshesNow(
            isVisible: isVisible, playerIsUp: RemotePlaystateRouter.shared.hasActivePlayer
        ) else { return }
        pendingReturnRefresh = false
        // Its own task: the poll that may be asking is cancelled and restarted
        // as Home appears (`.task(id: isVisible)`), which cut the requests off.
        let refresh = Task { await viewModel.refreshAfterAbsence(using: appState) }
        if await !refresh.value { pendingReturnRefresh = true }
    }

    /// Full Home reload + poster re-prefetch. Shared by the tier-1 observer and
    /// the deferred-on-appear path. `inPlaceOfRefresh`: a lighter refresh was
    /// due and this reload stands for it — due again if the reload falls short.
    private func performFullReload(inPlaceOfRefresh owed: Bool = false) {
        Task {
            prefetcher.reset()
            await viewModel.reload(using: appState)
            if HomeReturnPolicy.stillOwed(owedBefore: owed, reloadIsComplete: viewModel.lastLoadIsComplete) {
                pendingReturnRefresh = true
            }
            // `reload` returns after phase 1; the genre rows' posters too.
            await viewModel.reloadTask?.value
            prefetchCardImages()
        }
    }

    /// Identity token for the Favorites "View All" push. A fresh instance each
    /// tap re-triggers `navigationDestination(item:)` (nil → non-nil).
    private struct PlaylistsDestination: Identifiable, Hashable {
        let id = "playlists"
    }

    private struct PlaylistDestination: Identifiable, Hashable {
        let id: String
        let name: String
        /// The server's `canDelete` — whether the page offers rename / delete.
        let canManage: Bool
    }

    private struct FavoritesDestination: Identifiable, Hashable {
        let id = "favorites"
    }

    /// « Tout voir » of the season's two rows: its library row, and the films
    /// to request.
    private enum SeasonDestination: String, Identifiable, Hashable {
        case library, requests
        var id: String { rawValue }
    }

    /// What the two season rows depend on, as ONE `onChange` value.
    private struct SeasonRowsKey: Equatable {
        /// The season and its row switch — the library row's trigger.
        let library: String
        /// Whether the request row applies, and for which Seerr account.
        let requests: String
    }

    private var seasonRowsKey: SeasonRowsKey {
        // No row (out of season, switch off, Seerr not visible): the account is not read.
        let account = seasonRequestRow == nil ? nil : seerr?.snapshot()
        return SeasonRowsKey(
            library: "\(seasonID ?? "")-\(showSeasonRow)",
            requests: "\(seasonRequestRow?.titleKey ?? "")-\(account?.accountKey ?? "")-\(account?.generation ?? 0)"
        )
    }

    @ViewBuilder
    private func seasonDestinationView(_ destination: SeasonDestination) -> some View {
        switch destination {
        case .library:
            if let row = seasonRow {
                SeasonCollectionScreen(row: row, title: loc.localized(row.titleKey))
                    .tvPushedScreen()
            }
        case .requests:
            if let row = seasonRequestRow {
                SeasonRequestsScreen(title: loc.localized(row.titleKey), model: seasonRequests)
                    .tvPushedScreen()
            }
        }
    }

    /// The rails currently switched on, among those `HomeViewModel.load()`
    /// skips fetching when they're off. Continue Watching and Recently Added
    /// are absent on purpose: they also feed the hero, so they are always
    /// fetched and enabling their rail has data to render already.
    private var enabledRails: Set<HomeViewModel.Rail> {
        var rails: Set<HomeViewModel.Rail> = []
        if showNextUp { rails.insert(.nextUp) }
        if showFavorites { rails.insert(.favorites) }
        if showPlaylists { rails.insert(.playlists) }
        if showUpcoming { rails.insert(.upcoming) }
        if showCollections { rails.insert(.collections) }
        if showBecauseYouWatched { rails.insert(.becauseYouWatched) }
        if showGenreRows { rails.insert(.genreRows) }
        if showWatchingNow { rails.insert(.watchingNow) }
        return rails
    }

    #if os(iOS)
    /// The titles Siri can hear in a phrase — the same two rails
    /// `MediaItemQuery.suggestedEntities` returns.
    private var siriSuggestionIDs: [String] {
        (viewModel.resumeItems + viewModel.nextUpItems).compactMap(\.id)
    }
    #endif

    /// Warms Nuke's cache for every card the loaded rows will render. URLs
    /// mirror the cards' own requests exactly (same `maxWidth` + `tag`) —
    /// a parameter mismatch would warm a different cache entry (see
    /// `PosterPrefetcher`). Cheap to call repeatedly: already-seen URLs are
    /// deduped inside the prefetcher.
    private func prefetchCardImages() {
        let builder = appState.imageBuilder

        // 2:3 posters — recently added, favorites, « Parce que vous avez vu »,
        // genre rows (all drawn by `recentlyAddedCard`, `posterURL`).
        var posterItems = viewModel.latestItems + viewModel.favoriteItems
            + (viewModel.becauseYouWatched?.items ?? [])
        for row in viewModel.genreRows {
            if case .items(let items) = row.state { posterItems += items }
        }
        prefetcher.prefetch(posterItems.map { item in
            item.id.map { builder.posterURL(itemId: $0, tag: item.primaryImageTagValue) }
        })

        // 16:9 backdrops — continue watching + next up (cards request maxWidth 600).
        prefetcher.prefetch((viewModel.resumeItems + viewModel.nextUpItems).map { item in
            item.backdropItemID.map { builder.imageURL(itemId: $0, imageType: .backdrop, maxWidth: 600, tag: item.backdropImageTagValue) }
        })

        // The newer rails draw the same 2:3 poster at the same width and were
        // simply never added here, so their cards downloaded on first scroll
        // while every older row was already warm. « Prochainement » cards open
        // the SERIES and show its poster like any other card. Playlists are
        // NOT here any more: their cover is no longer the server's own image
        // but a stack of their first entries' posters, which the card fetches
        // itself (`PlaylistPreviewStore`) — warming the server mosaic would
        // download images nothing draws.
        prefetcher.prefetch(
            (viewModel.collections + viewModel.upcomingItems).map { item in
                item.id.map { builder.posterURL(itemId: $0, tag: item.primaryImageTagValue) }
            }
        )
    }

    /// True when there's no hero, no resume items, no recently added items, and no genre rows.
    /// Happens on a fresh Jellyfin install or a server with no media.
    private var isHomeEmpty: Bool { viewModel.isHomeEmpty }

    /// Layout-shaped placeholder shown during the initial load — sketches the
    /// hero + continue-watching + poster rows the real content will occupy.
    private var loadingSkeleton: some View {
        MediaPageSkeleton(
            heroHeight: heroHeight,
            rows: [.wide, .poster],
            posterCardWidth: posterCardWidth,
            wideCardWidth: wideCardWidth,
            horizontalPadding: skeletonPadding,
            fullScreenHero: fillsScreenWithHero,
            underBars: heroUnderBars
        )
    }

    private var seasonalRowTitleSize: CGFloat {
        #if os(tvOS)
        32
        #else
        AdaptiveLayout.form(horizontalSizeClass: sizeClass) == .regular ? 32 : 24
        #endif
    }

    /// `ContentRow`'s gutter, so a placeholder sits where its row will.
    private var skeletonPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var homeEmptyState: some View {
        ScrollView {
            EmptyStateView(
                systemImage: "tv.slash",
                illustration: .emptyLibrary,
                title: loc.localized("empty.home.title"),
                subtitle: loc.localized(LocalizationManager.platformVariant("empty.home.subtitle")),
                actionTitle: loc.localized("action.refresh")
            ) {
                Task { await viewModel.reload(using: appState) }
            }
            .padding(.top, CinemaSpacing.spacing20)
        }
        #if os(iOS)
        // Inert on tvOS — a remote has no pull gesture. Refresh lives in the
        // empty state's own action there.
        .refreshable { await viewModel.reload(using: appState) }
        #endif
    }

    private func homeErrorState(_ failure: any Error) -> some View {
        ScrollView {
            ErrorStateView(
                message: loc.userFacingMessage(for: failure),
                retryTitle: loc.localized("action.retry"),
                // The cloud claims a cause; draw it only when the message
                // itself says the server could not be reached.
                illustration: loc.userFacingMessage(for: failure) == loc.localized("error.network") ? .offline : nil
            ) {
                Task { await viewModel.reload(using: appState) }
            }
            .padding(.top, CinemaSpacing.spacing20)
        }
        #if os(iOS)
        .refreshable {
            // Playlist covers / counts too — a pull-to-refresh is how a change
            // made on another device reaches this screen.
            PlaylistPreviewStore.shared.invalidate()
            await viewModel.reload(using: appState)
        }
        #endif
    }

    private var content: some View {
        // Wrap in `ScrollViewReader` so that on tvOS we can scroll back to the
        // top sentinel whenever the screen reappears (after a deep-nav pop or
        // tab switch). Without this the tvOS top tab bar can be hidden behind
        // scrolled content and the user can't reach it with the remote.
        ScrollViewReader { proxy in
            ScrollView {
                // `spacing: 0` so the first row (hero) touches the scroll
                // view's top edge (= the safe-area top under the tvOS tab
                // bar). tvOS 26's Liquid Glass tab bar uses the gap above
                // the first row as a heuristic to switch between its
                // "expanded" (pill bottom-aligned) and "compact" (pill
                // top-aligned) modes — a non-zero leading gap pulls the
                // pill upward, making the menu appear higher than on
                // Films/Recherche/Réglages whose first row sits flush
                // against the safe-area top. Inter-row spacing is restored
                // via `.padding(.bottom)` on each row below.
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Hero — also carries the scroll-anchor `id` so
                    // `proxy.scrollTo(scrollTopID)` aligns the hero's top
                    // with the safe-area top (no separate 0-height
                    // sentinel, which would add an unwanted spacing-gap
                    // above the hero — see tab bar heuristic above).
                    #if os(iOS)
                    // iOS: rotating hero carousel (crossfade + swipe + dots)
                    // when there are ≥2 candidates; a single candidate renders
                    // as a plain static hero. The carousel carries the
                    // scroll-anchor `id` so the tab-bar pill heuristic is
                    // unchanged (still no leading gap above the first row).
                    //
                    // Evaluate `heroCandidates` ONCE per render and thread the
                    // result down: the property loops over resume+latest and
                    // builds a Set, and was previously recomputed here (the
                    // emptiness check), inside the carousel body, and via the
                    // index clamp.
                    let heroCandidateList = heroCandidates
                    if !heroCandidateList.isEmpty {
                        heroCarousel(heroCandidateList)
                            .id(scrollTopID)
                            .padding(.bottom, heroGap)
                            .contentReveal(step: 0)
                    } else {
                        Color.clear.frame(height: 0).id(scrollTopID)
                    }
                    #else
                    if let hero = viewModel.heroItem {
                        heroSection(hero)
                            .id(scrollTopID)
                            .padding(.bottom, CinemaSpacing.spacing6)
                            .contentReveal(step: 0)
                    } else {
                        // Keep a sentinel when there is no hero so the
                        // scroll proxy still has something to target.
                        Color.clear.frame(height: 0).id(scrollTopID)
                    }
                    #endif

                    // "En direct" — Watch Together sessions AND whoever is
                    // watching alone, merged (see `LiveSessionsRow`). No longer
                    // admin-gated as a row: the SOLO half still is, inside the
                    // view model, because `/Sessions` is elevated data
                    // (jellyfin#5210); the group half is governed by the
                    // server's own per-user SyncPlay policy, so a regular
                    // account sees the sessions it may join.
                    if showWatchingNow, !viewModel.liveEntries.isEmpty {
                        watchingNowRow
                            .padding(.bottom, CinemaSpacing.spacing6)
                            .contentReveal(step: 1)
                    }

                    // Continue Watching
                    if showContinueWatching, !viewModel.resumeItems.isEmpty {
                        continueWatchingRow
                            .padding(.bottom, CinemaSpacing.spacing6)
                            .contentReveal(step: 2)
                    }

                    // The season's row (« Frissons d'Halloween ») — right under
                    // Continue Watching, as on the design canvas.
                    if let row = seasonRow, !viewModel.seasonRowItems.isEmpty {
                        seasonalRow(title: loc.localized(row.titleKey), items: viewModel.seasonRowItems)
                            .padding(.bottom, CinemaSpacing.spacing6)
                            .contentReveal(step: 3)
                    }

                    // « À demander pour Noël » — the season's films the library
                    // lacks, right under its library row.
                    seasonRequestsRow

                    // Next Up (next unwatched episode per in-progress series)
                    let nextUp = drawnNextUp
                    if !nextUp.isEmpty {
                        nextUpRow(nextUp)
                            .padding(.bottom, CinemaSpacing.spacing6)
                            .contentReveal(step: 3)
                    }

                    // Recently Added
                    if showRecentlyAdded, !viewModel.latestItems.isEmpty {
                        recentlyAddedRow
                            .padding(.bottom, CinemaSpacing.spacing6)
                            .contentReveal(step: 3)
                    }

                    // Favorites
                    if showFavorites, !viewModel.favoriteItems.isEmpty {
                        favoritesRow
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    // Playlists — next to Favorites on purpose: both are sets
                    // the user assembled themselves, and this rail is the only
                    // route to a playlist on the default menu.
                    if showPlaylists, !viewModel.playlists.isEmpty {
                        playlistsRow
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    if showCollections, !viewModel.collections.isEmpty {
                        collectionsRow
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    if showUpcoming, !viewModel.upcomingItems.isEmpty {
                        upcomingRow
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    // « Parce que vous avez vu … » — just above the genre rows:
                    // both are discovery, and it fills in during phase 2 like
                    // them, so arriving late shifts nothing already painted.
                    if showBecauseYouWatched, let rail = viewModel.becauseYouWatched {
                        becauseYouWatchedRow(rail)
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    // Genre rows
                    if showGenreRows {
                        ForEach(viewModel.genreRows) { row in
                            switch row.state {
                            case .items(let items):
                                genreRow(genre: row.genre, items: items)
                                    .padding(.bottom, CinemaSpacing.spacing6)
                            case .failed:
                                genreRowFailed(genre: row.genre)
                                    .padding(.bottom, CinemaSpacing.spacing6)
                            }
                        }
                    }

                    Spacer(minLength: 80)
                }
                #if os(tvOS)
                .homeHeroStage(url: viewModel.heroItem.flatMap(heroBackdropURL),
                               logoURL: viewModel.heroItem.flatMap(heroLogoURL),
                               hasHero: viewModel.heroItem != nil, heroHeight: heroHeight)
                #endif
            }
            #if os(iOS)
            .refreshable {
                PlaylistPreviewStore.shared.invalidate()
                // A Seerr that did not answer at launch is never asked again
                // until the next foreground: in season, the pull asks it, or
                // the request row stayed away (recette 2026-11-21, SR-4).
                // Its own task: `.refreshable` cancels its own soon after the
                // pull, which would cancel the probe. NOT awaited: a Seerr
                // that does not answer held the pull for its whole timeout
                // before Home even started (owner, 2026-11-22). Coming back,
                // it moves `seasonRowsKey`, whose `onChange` loads the row.
                if activeSeason?.requestRow != nil, !seerrVisible, let seerr {
                    Task { await seerr.reload(appState: appState) }
                }
                reloadSeasonRequests()
                await viewModel.reload(using: appState)
            }
            #endif
            #if os(tvOS)
            .scrollClipDisabled()
            .modifier(HomeCardFocusKeeper(rails: cardRails, scroll: proxy, focusedCard: $focusedCard, heroFocused: $heroPlayFocused))
            // The tab bar shows on entering the tab. Not on a pop: the fiche
            // closes on the card that opened it.
            .onTVTabEntry {
                proxy.scrollTo(scrollTopID, anchor: .top)
            }
            #endif
        }
    }

    private var scrollTopID: String { "home.top" }

    /// What « À suivre » draws; empty when its switch is off.
    private var drawnNextUp: [BaseItemDto] {
        guard showNextUp else { return [] }
        return HomeViewModel.visibleNextUp(
            viewModel.nextUpItems, hidden: viewModel.nextUpHiddenIds,
            resume: viewModel.resumeItems, showsResume: showContinueWatching
        )
    }

    #if os(tvOS)
    /// The two rails a playback changes, as drawn.
    private var cardRails: HomeCardRails {
        HomeCardRails(resume: showContinueWatching ? viewModel.resumeItems : [], nextUp: drawnNextUp)
    }
    #endif

    private var activeSeason: SeasonalTheme? { SeasonalThemeCatalogue.theme(id: seasonID) }
    private var seasonRow: SeasonRow? { showSeasonRow ? activeSeason?.row : nil }

    // MARK: - Season request row (« À demander pour Noël »)

    /// Seerr shows its browse surfaces to this account right now.
    private var seerrVisible: Bool {
        guard let seerr, seerrRequests != nil else { return false }
        // Read FIRST: `isVisible` tests the (unobserved) account before them,
        // and Home is drawn before Seerr has one — it must redraw on connect.
        _ = seerr.connection
        _ = seerr.config
        return seerr.isVisible(proAllows: proAccess.allows(.requests), isOnline: network?.isOnline ?? false)
    }

    /// The row's configuration behind ALL its gates; `nil` asks nothing.
    private var seasonRequestRow: SeasonRequestRow? {
        guard activeSeason?.requestRow != nil else { return nil }   // out of season: Seerr is not even read
        return SeasonRequests.row(season: activeSeason, rowSwitch: showSeasonRow, seerrVisible: seerrVisible)
    }

    private func reloadSeasonRequests() {
        seasonRequests.seerr = seerr
        seasonRequests.allowsSeerr = { [seerr, seerrRequests, proAccess, network] in
            guard let seerr, seerrRequests != nil else { return false }
            return seerr.isVisible(proAllows: proAccess.allows(.requests), isOnline: network?.isOnline ?? false)
        }
        seasonRequests.load(seasonRequestRow)
    }

    /// Drawn only once it holds cards — no skeleton: the row is decorative,
    /// and one that flashed then vanished would move everything under it.
    @ViewBuilder
    private var seasonRequestsRow: some View {
        if let row = seasonRequestRow {
            let titles = seasonRequests.titles(for: seerr?.snapshot())
            if !titles.isEmpty {
                ContentRow(
                    title: loc.localized(row.titleKey),
                    showViewAll: true,
                    onViewAll: { seasonDestination = .requests },
                    titleFont: SeasonalTypography.titleFont(for: activeSeason, size: CinemaScale.pt(seasonalRowTitleSize)),
                    data: Array(titles.prefix(SeasonRequests.rowLimit)), id: \.id,
                    itemView: { missing in
                        MissingTitleButton(missing: missing, onRequest: requestSeasonTitle)
                            .frame(width: posterCardWidth)
                    }
                )
                .edgeRecede(false)
                .padding(.bottom, CinemaSpacing.spacing6)
            }
        }
    }

    private func requestSeasonTitle(_ missing: SeerrMissingTitle) {
        guard let seerr, let seerrRequests else { return }
        Task { await seerrRequests.request(missing, session: seerr, loc: loc, toasts: toast) }
    }

    // MARK: - Genre Rows

    @ViewBuilder
    private func genreRow(genre: String, items: [BaseItemDto]) -> some View {
        ContentRow(title: genre, data: items, id: \.id) { item in
            recentlyAddedCard(item, surface: "home.genre.\(genre)")
                .frame(width: posterCardWidth)
        }
    }

    @ViewBuilder
    private func seasonalRow(title: String, items: [BaseItemDto]) -> some View {
        ContentRow(
            title: title,
            showViewAll: true,
            onViewAll: { seasonDestination = .library },
            // The season's face at the size of every other rail title
            // (`AdaptiveLayout.sectionTitleFont`: 24 on iPhone, 32 elsewhere).
            titleFont: SeasonalTypography.titleFont(for: activeSeason, size: CinemaScale.pt(seasonalRowTitleSize)),
            data: items, id: \.id,
            itemView: { item in
                recentlyAddedCard(item, surface: "home.season")
                    .frame(width: posterCardWidth)
            }
        )
    }

    /// Failure-state pill shown in place of an unloadable genre row. Tap to
    /// re-fetch only that row. Keeps the row's title so the user knows which
    /// genre is retrying.
    @ViewBuilder
    private func genreRowFailed(genre: String) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Text(genre)
                .font(CinemaFont.headline(.small))
                .foregroundStyle(CinemaColor.onSurface)
                .padding(.horizontal, skeletonPadding)

            Button {
                Task { await viewModel.retryGenre(genre, using: appState) }
            } label: {
                HStack(spacing: CinemaSpacing.spacing2) {
                    Image(systemName: "exclamationmark.arrow.circlepath")
                        .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                    Text(loc.localized("home.genreRow.failed"))
                        .font(CinemaFont.label(.medium))
                    Text("·")
                        .foregroundStyle(CinemaColor.outlineVariant)
                    Text(loc.localized("action.retry"))
                        .font(CinemaFont.label(.medium))
                        .fontWeight(.semibold)
                }
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.vertical, CinemaSpacing.spacing2)
                .background(CinemaColor.surfaceContainer)
                .clipShape(Capsule())
            }
            #if os(tvOS)
            .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
            #else
            .buttonStyle(.plain)
            #endif
            // The page margin `ContentRow` uses, so a failed row's title stays in
            // the column of its neighbours (it sat 80 pt left of them on tvOS).
            .padding(.horizontal, skeletonPadding)
        }
    }

    // MARK: - Rotating Hero (iOS)

    #if os(iOS)
    /// Auto-advance interval for the hero carousel.
    private var heroRotationInterval: Double { 8 }

    /// Up to 5 distinct hero candidates drawn from resume + recently-added.
    /// The first entry mirrors `viewModel.heroItem` (so a single-hero server is
    /// unchanged); additional entries require a backdrop so the crossfade never
    /// flashes the plain `BackdropFallbackView`. Recomputed per render but stable
    /// by `id`, so `heroIndex` survives re-renders.
    private var heroCandidates: [BaseItemDto] {
        var seen = Set<String>()
        var out: [BaseItemDto] = []
        for item in viewModel.resumeItems + viewModel.latestItems {
            guard let id = item.id, !seen.contains(id) else { continue }
            guard out.isEmpty || item.hasBackdropImage else { continue }
            seen.insert(id)
            out.append(item)
            if out.count == 5 { break }
        }
        return out
    }

    /// Clamped so a shrinking candidate set (e.g. after a refresh) can't index
    /// out of range before `heroIndex` is reset by the rotation task.
    private var currentHeroIndex: Int {
        let count = heroCandidates.count
        guard count > 0 else { return 0 }
        return min(heroIndex, count - 1)
    }

    @ViewBuilder
    private func heroCarousel(_ candidates: [BaseItemDto]) -> some View {
        // `candidates` is the single per-render evaluation threaded from
        // `content`; clamp the index against it here instead of re-reading
        // `heroCandidates` through `currentHeroIndex` (same value — the caller
        // only renders this when `candidates` is non-empty).
        let active = candidates.isEmpty ? 0 : min(heroIndex, candidates.count - 1)
        ZStack {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { idx, item in
                if idx == active {
                    heroSection(item)
                        .transition(.opacity)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if candidates.count > 1 {
                heroPageDots(count: candidates.count, active: active)
            }
        }
        // Simultaneous (not exclusive) so button taps inside the hero still
        // land; the direction guard keeps vertical scrolls from switching heroes.
        .simultaneousGesture(heroSwipeGesture(count: candidates.count), isEnabled: tablet == nil)
        // VoiceOver pages the carousel through the page dots, an ADJUSTABLE
        // element (« À la une, 2 sur 5 »). It was an `accessibilityScrollAction`
        // on the whole hero, which also took the VERTICAL three-finger swipe —
        // the gesture that scrolls Home — and paged the carousel instead
        // (audit §5, lot 9).
        // Task lifecycle is tied to the view — auto-cancels on disappear (pauses
        // rotation) and never strongly retains the screen. Restarts when the
        // candidate count or the motion-effects gate changes.
        .task(id: "\(candidates.count)-\(motionEffects)-\(voiceOverEnabled)") {
            await runHeroRotation()
        }
    }

    private func heroPageDots(count: Int, active: Int) -> some View {
        HStack(spacing: CinemaSpacing.spacing1) {
            ForEach(0..<count, id: \.self) { i in
                Circle()
                    .fill(i == active ? themeManager.accent(onDarkImage: tablet != nil) : CinemaColor.onSurfaceVariant.opacity(0.4))
                    .frame(width: 7, height: 7)
            }
        }
        .frame(maxWidth: .infinity)
        // The iPad's stand low on the shaded picture, in its light tone.
        .environment(\.colorScheme, tablet == nil ? colorScheme : .dark)
        .padding(.bottom, tablet == nil ? heroPadding : 16)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.localized("home.hero.a11y"))
        .accessibilityValue(loc.localized("home.hero.position", active + 1, count))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: advanceHero(forward: true, count: count)
            case .decrement: advanceHero(forward: false, count: count)
            @unknown default: break
            }
        }
    }

    private func heroSwipeGesture(count: Int) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                guard count > 1,
                      abs(value.translation.width) > abs(value.translation.height),
                      abs(value.translation.width) > 50 else { return }
                advanceHero(forward: value.translation.width < 0, count: count)
            }
    }

    /// Pages the hero carousel one step, wrapping at the ends. Shared by the
    /// touch swipe gesture and the VoiceOver scroll action.
    private func advanceHero(forward: Bool, count: Int) {
        guard count > 1 else { return }
        let next = forward
            ? (currentHeroIndex + 1) % count
            : (currentHeroIndex - 1 + count) % count
        if motionEffects {
            withAnimation(.easeInOut(duration: 0.5)) { heroIndex = next }
        } else {
            heroIndex = next
        }
    }

    /// Advances the hero every `heroRotationInterval` seconds with a crossfade.
    /// No-op when Motion Effects is off (static first hero) or there's <2 heroes.
    private func runHeroRotation() async {
        // Not under VoiceOver: content that changes on its own every 8 s moves
        // the element being read out from under the user (WCAG 2.2.2), and the
        // swipes stay available to change it deliberately (audit 2026-09-22).
        guard motionEffects, !voiceOverEnabled, heroCandidates.count > 1 else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(heroRotationInterval))
            guard !Task.isCancelled else { break }
            let count = heroCandidates.count
            guard count > 1 else { break }
            withAnimation(.easeInOut(duration: 0.6)) {
                heroIndex = (currentHeroIndex + 1) % count
            }
        }
    }
    #endif

    // MARK: - Hero

    /// Layout-bound — see `CinemaDynamicType`.
    private func heroSection(_ item: BaseItemDto) -> some View {
        #if os(tvOS)
        tvHeroContent(item)
        #else
        Group {
            if let tablet {
                tabletHero(item, layout: tablet)
            } else {
                heroSectionContent(item)
            }
        }
        .layoutBoundDynamicType()
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private func heroSectionContent(_ item: BaseItemDto) -> some View {
        // `Color.clear` sizing driver pinned to `heroHeight`, with backdrop, gradient,
        // and content layered as overlays. Overlays can't grow the parent frame — so
        // the hero is guaranteed to be exactly `heroHeight` regardless of what the
        // backdrop or content try to do. Prevents the iPad-landscape regression where
        // ZStack sized from the CinemaLazyImage's natural dimensions and pushed the
        // action buttons off-screen.
        Color.clear
            .frame(maxWidth: .infinity)
            // iPad hardening: in a short window (Stage Manager, Split View
            // landscape) a fixed 500pt hero can swallow the whole viewport.
            // Clamp to ~60% of the scroll viewport's height; full-screen
            // iPhone/iPad resolve to the regular `heroHeight` (the min wins).
            .containerRelativeFrame(.vertical) { length, _ in
                min(heroHeight, length * 0.62)
            }
            .overlay {
                Group {
                    if let url = heroBackdropURL(item) {
                        HeroBackdropImage(url: url)
                        .accessibilityHidden(true)
                    } else {
                        BackdropFallbackView()
                    }
                }
                .heroBackdropBleed(clearInLightMode: true)
            }
            // The season's frost on the image's edges, under the text.
            .overlay { SeasonalHeroFrost() }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: heroPadding > 60 ? 16 : 10) {
                    let elsewhere = elsewhereEntry(for: item)
                    if let elsewhere {
                        elsewherePill(elsewhere)
                    }
                    HStack(spacing: 8) {
                        if let rating = item.officialRating {
                            RatingBadge(rating: rating)
                        }

                        metadataText(for: item)
                    }
                    .heroMetaStyle()

                    Text(item.heroTitle)

                        .heroTitleStyle(size: heroTitleSize, uppercase: true)
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(2)

                    if let elsewhere {
                        Text(elsewhereStateLine(elsewhere))
                            .font(.system(size: heroButtonFontSize, weight: .semibold))
                            .foregroundStyle(themeManager.accent)
                            .lineLimit(1)
                    }

                    heroButtons(item, elsewhere: elsewhere)
                }
                .padding(.horizontal, heroPadding)
                .padding(.bottom, heroPadding + CinemaSpacing.spacing6)
                // Filled and clipped to the hero: the driver no longer clips —
                // the backdrop clips itself, wider than it (`heroBackdropBleed`).
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .clipped()
                .heroAdaptiveText(backdropURL: heroBackdropURL(item))
            }
    }
    #endif

    #if os(iOS)
    /// The iPad's hero, from the top edge of the screen — see `TabletHero`.
    private func tabletHero(_ item: BaseItemDto, layout: TabletLayout) -> some View {
        let elsewhere = elsewhereEntry(for: item)
        return TabletHero(
            title: item.heroTitle, logoURL: heroLogoURL(item), backdropURL: heroBackdropURL(item),
            overview: item.overview, height: heroHeight, layout: layout
        ) {
            if let elsewhere {
                elsewherePill(elsewhere, onHero: true)
            }
        } meta: {
            HStack(spacing: 8) {
                if let rating = item.officialRating {
                    RatingBadge(rating: rating)
                }
                metadataText(for: item)
            }
        } stateLine: {
            if let elsewhere {
                Text(elsewhereStateLine(elsewhere))
                    .font(.system(size: heroButtonFontSize, weight: .semibold))
                    .foregroundStyle(themeManager.accent(onDarkImage: true))
                    .lineLimit(1)
                    .padding(.top, CinemaSpacing.spacing2)
            }
        } buttons: {
            heroButtons(item, elsewhere: elsewhere)
        }
        .gesture(TabletHeroSwipe { advanceHero(forward: $0, count: heroCandidates.count) })
    }
    #endif

    private func heroLogoURL(_ item: BaseItemDto) -> URL? {
        item.titleLogo?.url(appState.imageBuilder)
    }

    #if os(tvOS)
    /// The Apple TV hero: only its text and buttons, on `homeHeroHeight` points
    /// — the backdrop fills the whole screen from BEHIND the page's rows
    /// (`homeHeroStage`, on the scroll content). The block itself is shared
    /// with Films and Séries (`TVHeroBlock`).
    private func tvHeroContent(_ item: BaseItemDto) -> some View {
        let elsewhere = elsewhereEntry(for: item)
        return TVHeroBlock(
            title: item.heroTitle, logoURL: heroLogoURL(item), rating: item.officialRating, overview: item.overview,
            height: heroHeight, playFocused: $heroPlayFocused
        ) {
            if let elsewhere {
                elsewherePill(elsewhere, scale: 1.6, onHero: true)
                    .padding(.bottom, CinemaSpacing.spacing2)
            }
        } meta: {
            metadataText(for: item)
        } stateLine: {
            if let elsewhere {
                Text(elsewhereStateLine(elsewhere))
                    .font(.system(size: heroButtonFontSize, weight: .semibold))
                    .homeHeroAccent(themeManager.accent)
                    .lineLimit(1)
                    .padding(.top, CinemaSpacing.spacing1)
            }
        } buttons: {
            heroButtons(item, elsewhere: elsewhere)
        }
    }
    #endif

    /// « Lecture » / « Reprendre ici » and « Plus d'infos ».
    private func heroButtons(_ item: BaseItemDto, elsewhere: ElsewherePlayback?) -> some View {
        HStack(spacing: 12) {
            if let id = item.id {
                let heroNav = viewModel.resumeNavigation[id]
                // Through the resolver, not a local expression: it is
                // the SSOT of what counts as a resume, and this card's
                // context menu reads the same rule for its Resume /
                // Play label.
                // « Reprendre ici »: from where the other device is.
                let heroStart = elsewhere?.startSeconds ?? CardPlayTargetResolver.resumeSeconds(
                    positionTicks: item.userData?.playbackPositionTicks ?? 0
                )
                // « Andor, saison 1, épisode 2, … », like the cards.
                let spokenTitle = item.spokenCardLabel(localize: loc.localized)
                let playTitle = elsewhere == nil ? loc.localized("action.play") : loc.localized("elsewhere.resumeHere")
                PlayLink(
                    itemId: id, title: item.name ?? "",
                    startTime: heroStart,
                    previousEpisode: heroNav?.previous, nextEpisode: heroNav?.next,
                    episodeNavigator: heroNav?.navigator,
                    onStart: elsewhere.map { entry in { @MainActor in startHandOff(entry) } },
                    startTimeAtOpen: elsewhere.map { entry in { @MainActor in entry.startSeconds(at: Date()) } }
                ) {
                    HStack(spacing: CinemaSpacing.spacing2) {
                        Text(playTitle)
                            .font(.system(size: heroButtonFontSize, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "play.fill")
                            .font(.system(size: heroButtonFontSize - 2, weight: .bold))
                    }
                    #if os(tvOS)
                    .homeHeroMainButtonLabel()
                    #else
                    .foregroundStyle(themeManager.onAccentContainer)
                    #endif
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, heroPadding > 60 ? CinemaSpacing.spacing4 : CinemaSpacing.spacing2)
                    .padding(.horizontal, CinemaSpacing.spacing4)
                    #if os(iOS)
                    .background(themeManager.accentContainer)
                    .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                    #endif
                }
                #if os(tvOS)
                .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .accent))
                .focused($heroPlayFocused)
                #else
                .buttonStyle(.plain)
                #endif
                // « Reprendre ici » is wider than « Lecture »:
                // it takes its own width instead of the fixed one.
                .frame(width: elsewhere == nil ? playButtonWidth : nil)
                .fixedSize(horizontal: elsewhere != nil, vertical: false)
                .accessibilityLabel(elsewhere == nil
                    ? String(format: loc.localized("accessibility.playItem"), spokenTitle)
                    : "\(playTitle), \(spokenTitle)")

                NavigationLink {
                    DeferredView {
                        MediaDetailScreen(itemId: id, itemType: item.type ?? .movie)
                    }
                } label: {
                    // « Plus d'infos », or the ⓘ alone when it does
                    // not fit (« Reprendre ici » at 130 % text) —
                    // a truncated « Plus… » said nothing (user,
                    // 2026-10-27). The link keeps its label.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: CinemaSpacing.spacing2) {
                            Text(loc.localized("action.moreInfo"))
                                .font(.system(size: heroButtonFontSize, weight: .bold))
                                .lineLimit(1)
                            Image(systemName: "info.circle")
                                .font(.system(size: heroButtonFontSize - 2, weight: .bold))
                        }
                        Image(systemName: "info.circle")
                            .font(.system(size: heroButtonFontSize, weight: .bold))
                    }
                    .foregroundStyle(CinemaColor.onSurface)
                    .padding(.vertical, heroPadding > 60 ? CinemaSpacing.spacing4 : CinemaSpacing.spacing2)
                    .padding(.horizontal, CinemaSpacing.spacing4)
                    #if os(iOS)
                    .heroSecondaryButtonBackground()
                    #else
                    .heroSecondaryButtonEdge()
                    #endif
                }
                #if os(tvOS)
                .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
                .fixedSize()
                #else
                .buttonStyle(.plain)
                // Next to « Reprendre ici » at 130 % text, a fixed
                // width ran off the right edge (recette
                // 2026-10-26, FIC-14-A1): the label gives way.
                .fixedSize(horizontal: false, vertical: true)
                #endif
                .accessibilityLabel(String(format: loc.localized("accessibility.moreInfoAbout"), spokenTitle))
            }
        }
    }

    /// The hero's backdrop, or nil for the fallback — the one URL both the
    /// image and its text's tone (`heroAdaptiveText`) read.
    private func heroBackdropURL(_ item: BaseItemDto) -> URL? {
        guard item.hasBackdropImage, let backdropId = item.backdropItemID else { return nil }
        return appState.imageBuilder.imageURL(itemId: backdropId, imageType: .backdrop, maxWidth: ImageURLBuilder.backdropPixelWidth, tag: item.backdropImageTagValue)
    }

    // MARK: - Continue Watching

    // MARK: - Watching Now (other users)

    /// Small row showing other server users' active playback sessions. Each card shows
    /// the item artwork + "Name is watching" label, and navigates to the item's detail
    /// screen on tap. Hidden entirely when the server has no other active sessions.
    private var watchingNowRow: some View {
        ContentRow(
            title: loc.localized("home.watchingNow"),
            // Feed the entries themselves — NEVER a snapshot of their indices.
            // `reload()` empties the underlying arrays before refetching, and
            // Observation invalidates the already-instantiated LazyHStack
            // children directly: they re-run their body against the emptied
            // array while still holding the old index snapshot, trapping with
            // "Index out of range".
            data: viewModel.liveEntries,
            id: \.id
        ) { entry in
            liveCard(entry)
                .frame(width: wideCardWidth)
        }
        .edgeRecede(false)
    }

    @ViewBuilder
    private func liveCard(_ entry: LiveSessionsRow.Entry) -> some View {
        switch entry.kind {
        case .together(let groupId):
            togetherCard(entry, groupId: groupId)
        case .solo:
            soloCard(entry)
        }
    }

    /// A Watch Together session. One card for however many people are in it —
    /// the whole reason the two sources were merged.
    ///
    /// The title can legitimately be absent: `GroupInfoDto` carries no item, so
    /// a non-admin cannot know what a group is watching until they join. The
    /// card says who, and joining is what reveals what.
    private func togetherCard(_ entry: LiveSessionsRow.Entry, groupId: String) -> some View {
        // Being IN the session changes what the card is for. Before this, the
        // only way out of a group was dismissing the player — there was no
        // other exit anywhere in the app.
        //
        // `viewerIsParticipant` comes FIRST, and it is what the server says.
        // This process's own `group` is nil after a crash / force-quit / OS
        // kill while the membership survives server-side, and reading only the
        // local copy then labelled the card « Rejoindre » — offering to join a
        // group the account has never left.
        let localGroupId = SyncPlayController.shared.group?.id
        let isMine = entry.isViewerIn(localGroupId: localGroupId)
        let alone = entry.participants.isEmpty
        return Button {
            if isMine { leaveLiveSession() } else { joinLiveSession(groupId: groupId) }
        } label: {
            WideCard(
                title: entry.title ?? loc.localized("syncplay.session.unknownTitle"),
                imageURL: entry.backdropItemId.map {
                    appState.imageBuilder.imageURL(
                        itemId: $0, imageType: .backdrop,
                        maxWidth: 600, tag: entry.backdropTag
                    )
                },
                progress: entry.progress ?? 0,
                subtitle: alone
                    ? loc.localized("syncplay.session.mine.alone")
                    : loc.localized(
                        isMine ? "syncplay.session.mine" : "syncplay.session.with",
                        participantSummary(entry.participants)
                    ),
                // A group has no artwork unless a participant's session is
                // visible to us, which is the ordinary case for an account that
                // may not read `/Sessions`. The default "missing video" glyph
                // makes that read as a broken card; the people glyph says what
                // the tile actually is.
                fallbackIcon: "person.2.fill",
                detail: liveDetail(entry),
                reservesTextLines: true
            )
            .overlay(alignment: .topLeading) { livePill(isTogether: true) }
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
        // Deliberately NOT `.disabled(joiningGroupId != nil)`: a disabled control
        // is unfocusable on tvOS, so pressing a card would drop it out of the
        // focus chain for the length of the join round-trip — and on a
        // non-admin's Home, where every card in this row is a session, focus
        // would escape the row entirely and not come back. `joinLiveSession`
        // already refuses re-entry. Same lesson as `ServersScreen`, where the
        // active card stays focusable but inert.
        .accessibilityLabel(
            alone
                ? loc.localized(
                    "syncplay.session.a11y.mine.alone",
                    entry.title ?? loc.localized("syncplay.session.unknownTitle")
                )
                : loc.localized(
                    isMine ? "syncplay.session.a11y.mine" : "syncplay.session.a11y",
                    entry.title ?? loc.localized("syncplay.session.unknownTitle"),
                    participantSummary(entry.participants)
                )
        )
    }

    /// Somebody watching alone. Unchanged behaviour: it opens their title.
    ///
    /// It deliberately carries no "watch with them" action yet — Jellyfin has no
    /// invitation primitive, so asking someone mid-film would have to ride
    /// `DisplayMessage`, which every other client renders as a bare toast. That
    /// belongs with the invitation lot, not here.
    @ViewBuilder
    private func soloCard(_ entry: LiveSessionsRow.Entry) -> some View {
        if let id = entry.itemId {
            // Keyed on the ENTRY, not the item: two people watching the same
            // film alone are two cards on this row.
            let zoom = CardZoom(zoomNamespace, surface: "home.live", itemId: entry.id)
            NavigationLink {
                DeferredView {
                    MediaDetailScreen(itemId: id, itemType: entry.itemType ?? .movie)
                }
                .cardZoomDestination(zoom)
            } label: {
                WideCard(
                    title: entry.title ?? "",
                    imageURL: entry.backdropItemId.map {
                        appState.imageBuilder.imageURL(
                            itemId: $0, imageType: .backdrop,
                            maxWidth: 600, tag: entry.backdropTag
                        )
                    },
                    progress: entry.progress ?? 0,
                    // An episode takes the SAME line « À suivre » gives it,
                    // right under the series title, and the viewer's name
                    // sits on the line below. Before this the card named the
                    // series and the person and never the episode — the one
                    // thing that tells someone following the same show
                    // whether Xavier is ahead of them. A film has no such
                    // line: it stays BLANK rather than lifting the name into
                    // it, so films and episodes keep one height and their
                    // « … regarde » lines stay aligned across the row.
                    subtitle: entry.episodeLabel,
                    detail: watcherLine(entry),
                    zoomSource: zoom,
                    reservesTextLines: true
                )
                .overlay(alignment: .topLeading) { livePill(isTogether: false) }
            }
            #if os(tvOS)
            .buttonStyle(CinemaTVCardButtonStyle())
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(
                [entry.title ?? "", entry.episodeLabel, entry.participants.first ?? ""]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
            )
        }
    }

    /// "en pause · ouverte il y a 4 min" — the state of the group and how long
    /// it has stood there.
    ///
    /// Both come from `GroupInfoDto` fields the app already parsed and then
    /// threw away at render time, so they cost no request and no permission.
    /// They answer the two questions a card could not: whether joining now
    /// lands on something playing, and whether the session is live at all or
    /// was abandoned an hour ago and left standing.
    private func liveDetail(_ entry: LiveSessionsRow.Entry) -> String? {
        var parts: [String] = []
        // The episode leads: it is what the row's other cards print under a
        // series, and if the line has to truncate, the age is the part the
        // viewer can best do without. A group's subtitle is spoken for by
        // the participants, which is what the card is FOR, so the episode
        // rides this line rather than displacing them.
        if let episode = entry.episodeLabel { parts.append(episode) }
        // `.idle` is deliberately not rendered: a group in that state has
        // nothing playing, and naming it would read as a fault rather than as
        // "nobody has started yet".
        switch entry.groupState {
        case .playing: parts.append(loc.localized("syncplay.session.state.playing"))
        case .paused: parts.append(loc.localized("syncplay.session.state.paused"))
        case .waiting: parts.append(loc.localized("syncplay.session.state.waiting"))
        case .idle, .none: break
        }
        if let minutes = entry.minutesSinceUpdate() {
            if minutes < 1 {
                parts.append(loc.localized("syncplay.session.age.now"))
            } else if minutes < 60 {
                parts.append(loc.localized("syncplay.session.age.minutes", minutes))
            } else {
                parts.append(loc.localized("syncplay.session.age.hours", minutes / 60))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// « Xavier regarde » — who is on a solo card.
    private func watcherLine(_ entry: LiveSessionsRow.Entry) -> String {
        String(format: loc.localized("home.watchingNow.playing"), entry.participants.first ?? "")
    }

    /// Signals that a card is a live session rather than a recommendation.
    /// Accent for a joinable session, red for someone watching alone — the
    /// colour is the difference between "come in" and "just so you know".
    private func livePill(isTogether: Bool) -> some View {
        HStack(spacing: CinemaSpacing.spacing1) {
            if isTogether {
                Image(systemName: "person.2.fill")
                    .font(.system(size: CinemaScale.pt(9), weight: .bold))
            } else {
                Circle().fill(Color.red).frame(width: 6, height: 6)
            }
            Text(loc.localized(isTogether ? "syncplay.session.badge" : "home.liveSession"))
                .font(.system(size: CinemaScale.pt(10), weight: .bold))
                .tracking(0.5)
        }
        .foregroundStyle(isTogether ? themeManager.accent : CinemaColor.onSurface)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(8)
    }

    /// "Marie", "Marie et Paul", "Marie, Paul et 2 autres" — a list of names is
    /// what makes the card an invitation rather than a statistic.
    private func participantSummary(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return loc.localized("syncplay.session.two", names[0], names[1])
        default: return loc.localized(loc.pluralKey("syncplay.session.more", names.count - 2), names[0], names[1], names.count - 2)
        }
    }

    /// Joins the group, then lets the server tell us what to open.
    ///
    /// It has to be that order: `GET /SyncPlay/List` returns no item, so the
    /// only thing that names the title is the `PlayQueue` update that arrives
    /// over the socket **after** joining. `SyncPlayController.onQueueChanged`
    /// (wired at the app root) is what turns that into a screen.
    /// Leaves the session from Home. The counterpart the app never had.
    ///
    /// Two shapes, and the second is the one that matters: when this process
    /// holds the session, the controller owns the departure (socket teardown +
    /// REST). When it does NOT — a membership that outlived an app kill — the
    /// controller has no API client to speak through (`prepare` was never
    /// called), so `leaveGroup()` would tear down nothing and tell the server
    /// nothing. The account would stay listed on everyone else's Accueil with
    /// no way out. Speaking to the server directly is that way out.
    private func leaveLiveSession() {
        let controller = SyncPlayController.shared
        if controller.isInGroup {
            controller.leaveGroup()
        } else {
            let api = appState.apiClient
            toast.info(loc.localized("syncplay.left"))
            Task { try? await api.syncPlayLeaveGroup() }
        }
        Task {
            await viewModel.refreshUserDataRails(using: appState)
            await viewModel.refreshLiveRow(using: appState)
        }
    }

    private func joinLiveSession(groupId: String) {
        guard joiningGroupId == nil,
              let group = viewModel.syncPlayGroups.first(where: { $0.id == groupId }) else { return }
        joiningGroupId = groupId
        Task {
            let ok = await SyncPlayController.shared.joinGroup(
                group,
                api: appState.apiClient,
                loc: loc,
                toast: toast,
                currentUserName: appState.currentUser?.name
            )
            joiningGroupId = nil
            if ok { Haptics.success() }
        }
    }


    private var continueWatchingRow: some View {
        ContentRow(
            title: loc.localized("home.continueWatching"),
            data: viewModel.resumeItems,
            id: \.resumeCard
        ) { item in
            continueWatchingPlayLink(item)
        }
    }

    @ViewBuilder
    private func continueWatchingPlayLink(_ item: BaseItemDto) -> some View {
        if let id = item.id {
            let nav = viewModel.resumeNavigation[id]
            // Same SSOT as the hero above and as this card's own context menu —
            // unless the film is open on another device (« Reprendre ici »):
            // then from where THAT device is, and it stops as the player opens.
            // One value for OK, Play/Pause and the menu.
            let elsewhere = elsewhereEntry(for: item)
            let handOff = elsewhere.map { entry in
                CardHandOff(startSeconds: { entry.startSeconds(at: Date()) }, onStart: { startHandOff(entry) })
            }
            PlayLink(
                itemId: id, title: item.name ?? "",
                startTime: CardPlayTargetResolver.resumeSeconds(
                    positionTicks: item.userData?.playbackPositionTicks ?? 0
                ),
                previousEpisode: nav?.previous, nextEpisode: nav?.next,
                episodeNavigator: nav?.navigator,
                onStart: handOff?.onStart,
                startTimeAtOpen: handOff?.startSeconds
            ) {
                continueWatchingCard(item)
                    // Decorative: no new focusable on tvOS, said by the
                    // card's own accessibility value below.
                    .overlay(alignment: .topLeading) {
                        if let elsewhere {
                            elsewherePill(elsewhere).padding(8)
                        }
                    }
                    .frame(width: wideCardWidth)
            }
            #if os(tvOS)
            .buttonStyle(CinemaTVCardButtonStyle())
            .focused($focusedCard, equals: HomeCardFocus(rail: .resume, itemId: id))
            #else
            .buttonStyle(.plain)
            #endif
            // Shared menu (`MediaCardContextMenu`): play, « Play on… »,
            // watched, favorite, playlist — plus "Remove from Resume", specific
            // to this row and supplied via the callback below. Attached to the
            // PlayLink, not its label, so tvOS focus behavior is untouched.
            .mediaCardContextMenu(
                item: item,
                // This rail draws a `WideCard`, so its own artwork is the
                // backdrop — lifting a portrait poster would show a different
                // image than the card the finger is on.
                artwork: .backdrop,
                navigation: CardPlaybackNavigation(nav),
                handOff: handOff,
                onRemoveFromResume: {
                    Task { await viewModel.removeResumeItem(item, using: appState, toast: toast, loc: loc) }
                },
                onGoToSeries: { seriesDestination = SeriesDestination(id: $0) }
            )
            .accessibilityLabel(item.spokenCardLabel(localize: loc.localized))
            .accessibilityValue(
                [elsewhere.map(elsewhereStateLine), spokenProgress(item)]
                    .compactMap { $0 }.joined(separator: ", ")
            )
        }
    }

    /// « 50 % regardé » — the spoken twin of the card's progress bar.
    private func spokenProgress(_ item: BaseItemDto) -> String? {
        guard let position = item.userData?.playbackPositionTicks,
              let total = item.runTimeTicks, total > 0, position > 0 else { return nil }
        let percent = Int((Double(position) / Double(total) * 100).rounded())
        return String(format: loc.localized("accessibility.resumeProgress"), percent)
    }

    // MARK: - « Reprendre ici » (spec 2026-10-24)

    private func elsewhereEntry(for item: BaseItemDto) -> ElsewherePlayback? {
        item.id.flatMap { viewModel.elsewhere[$0] }
    }

    private func elsewhereDeviceName(_ entry: ElsewherePlayback) -> String {
        entry.deviceName.isEmpty ? loc.localized("elsewhere.unknownDevice") : entry.deviceName
    }

    /// « En pause sur Apple TV · 42:13 » — the position the other device
    /// reported. On this line, not in the button: « Reprendre ici · 42:13 »
    /// pushed « Plus d'infos » off an iPhone's screen (bench, 2026-10-24).
    /// Paused only: a playing source's position keeps moving, and the probe
    /// behind this line can be ~50 s old — « En cours sur Apple TV » alone.
    private func elsewhereStateLine(_ entry: ElsewherePlayback) -> String {
        let state = loc.localized(entry.isPaused ? "elsewhere.paused" : "elsewhere.playing", elsewhereDeviceName(entry))
        guard entry.isPaused, let seconds = entry.startSeconds else { return state }
        return "\(state) · \(PlayerTimeFormat.ms(Int32(clamping: Int(seconds) * 1000)))"
    }

    /// « SUR APPLE TV » — same chrome as the « En direct » pill, in the accent.
    /// `scale` enlarges it on the Apple TV hero, where the card size read tiny.
    /// `onHero`: a plain fill instead of the material (a live blur over the
    /// drifting full-screen backdrop), and the hero's own accent rule.
    private func elsewherePill(_ entry: ElsewherePlayback, scale: CGFloat = 1, onHero: Bool = false) -> some View {
        HStack(spacing: CinemaSpacing.spacing1) {
            Image(systemName: entry.isPaused ? "pause.fill" : "play.fill")
                .font(.system(size: CinemaScale.pt(8) * scale, weight: .bold))
            Text(loc.localized("elsewhere.badge", elsewhereDeviceName(entry)).uppercased(with: loc.locale))
                .font(.system(size: CinemaScale.pt(10) * scale, weight: .bold))
                .tracking(0.5)
                .lineLimit(1)
        }
        #if os(tvOS)
        .homeHeroAccent(themeManager.accent, onHero: onHero)
        #else
        .foregroundStyle(themeManager.accent(onDarkImage: onHero))
        #endif
        .padding(.horizontal, 6 * scale)
        .padding(.vertical, 3 * scale)
        .background(onHero ? AnyShapeStyle(CinemaColor.surfaceContainerHigh) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
        .accessibilityHidden(true)
    }

    /// The source is told (« Lecture reprise sur iPhone ») and stopped.
    private func startHandOff(_ entry: ElsewherePlayback) {
        viewModel.handOff(
            entry, using: appState,
            message: loc.localized("elsewhere.sourceMessage", JellyfinAPIClient.sessionDeviceName)
        )
    }

    @ViewBuilder
    private func continueWatchingCard(_ item: BaseItemDto) -> some View {
        let progress: Double = {
            guard let position = item.userData?.playbackPositionTicks,
                  let total = item.runTimeTicks,
                  total > 0 else { return 0 }
            return Double(position) / Double(total)
        }()

        let isEpisode = item.type == .episode

        let cardTitle: String = isEpisode
            ? (item.seriesName ?? item.name ?? "")
            : (item.name ?? "")

        let cardSubtitle: String? = {
            if isEpisode {
                return item.episodeLabel
            } else {
                guard let position = item.userData?.playbackPositionTicks,
                      let total = item.runTimeTicks else { return nil }
                let remainingTicks = total - position
                return loc.remainingTime(minutes: remainingTicks.jellyfinMinutes)
            }
        }()

        WideCard(
            title: cardTitle,
            imageURL: item.backdropItemID.map { appState.imageBuilder.imageURL(itemId: $0, imageType: .backdrop, maxWidth: 600, tag: item.backdropImageTagValue) },
            progress: progress,
            subtitle: cardSubtitle
        )
    }

    // MARK: - Next Up

    /// Next unwatched episode for each in-progress series, minus those
    /// « Reprendre » already shows (`HomeViewModel.visibleNextUp`).
    private func nextUpRow(_ items: [BaseItemDto]) -> some View {
        ContentRow(
            title: loc.localized("home.nextUp"),
            data: items,
            id: \.nextUpCard
        ) { item in
            nextUpPlayLink(item)
        }
    }

    @ViewBuilder
    private func nextUpPlayLink(_ item: BaseItemDto) -> some View {
        if let id = item.id {
            let nav = viewModel.nextUpNavigation[id]
            PlayLink(
                itemId: id, title: item.name ?? "",
                // The server's next up may be an episode in progress: same
                // SSOT as the « Reprendre » cards and this card's own menu.
                startTime: CardPlayTargetResolver.resumeSeconds(
                    positionTicks: item.userData?.playbackPositionTicks ?? 0
                ),
                previousEpisode: nav?.previous, nextEpisode: nav?.next,
                episodeNavigator: nav?.navigator
            ) {
                // The same card as « Reprendre », progress bar included.
                continueWatchingCard(item)
                    .frame(width: wideCardWidth)
            }
            #if os(tvOS)
            .buttonStyle(CinemaTVCardButtonStyle())
            .focused($focusedCard, equals: HomeCardFocus(rail: .nextUp, itemId: id))
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(item.spokenCardLabel(localize: loc.localized))
            .accessibilityValue(spokenProgress(item) ?? "")
            // On the PlayLink (the focusable button), never its label, so
            // tvOS focus is untouched.
            .mediaCardContextMenu(
                item: item,
                // `WideCard` rail — same reason as Continue Watching above.
                artwork: .backdrop,
                navigation: CardPlaybackNavigation(nav),
                onRemoveFromNextUp: {
                    Task { await viewModel.removeNextUpItem(item, using: appState, toast: toast, loc: loc) }
                },
                onGoToSeries: { seriesDestination = SeriesDestination(id: $0) }
            )
        }
    }

    // MARK: - Recently Added

    private var recentlyAddedRow: some View {
        ContentRow(
            title: loc.localized("home.recentlyAdded"),
            data: viewModel.latestItems,
            id: \.id
        ) { item in
            recentlyAddedCard(item, surface: "home.recent")
                .frame(width: posterCardWidth)
        }
    }

    // MARK: - Favorites

    /// Hearted movies/series — same card chrome as Recently Added.
    private var favoritesRow: some View {
        ContentRow(
            title: loc.localized("home.favorites"),
            showViewAll: true,
            onViewAll: { favoritesDestination = FavoritesDestination() },
            data: viewModel.favoriteItems,
            id: \.id
        ) { item in
            recentlyAddedCard(item, surface: "home.favorites")
                .frame(width: posterCardWidth)
        }
    }

    // MARK: - Because You Watched

    /// Titles similar to the last movie (or series) the user played. Same card
    /// as Recently Added — poster, status overlay and the shared context menu.
    private func becauseYouWatchedRow(_ rail: BecauseYouWatchedRail) -> some View {
        ContentRow(data: rail.items, id: \.id) {
            becauseYouWatchedHeader(rail.seed)
        } itemView: { item in
            recentlyAddedCard(item, surface: "home.becauseYouWatched")
                .frame(width: posterCardWidth)
        }
    }

    /// The seed's poster, « PARCE QUE VOUS AVEZ VU » as an eyebrow and the
    /// seed's name on a line of its own, opening the seed's fiche. A single
    /// « Parce que vous avez vu {titre} » headline left no room for the title
    /// on an iPhone — the one word that says where the row comes from.
    /// A `NavigationLink` with its destination inline, like the cards: it
    /// sits inside Home's `LazyVStack`, where `navigationDestination(item:)`
    /// would be ignored.
    private func becauseYouWatchedHeader(_ seed: BecauseYouWatchedSeed) -> some View {
        NavigationLink {
            DeferredView {
                MediaDetailScreen(itemId: seed.id, itemType: seed.kind)
            }
        } label: {
            HStack(spacing: CinemaSpacing.spacing2) {
                // `posterURL`: byte-identical to every poster card, so the
                // seed's artwork comes out of Nuke's cache when the user has
                // just seen it on Home.
                Color.clear
                    .frame(width: CinemaScale.pt(32), height: CinemaScale.pt(48))
                    .overlay {
                        CinemaLazyImage(
                            url: appState.imageBuilder.posterURL(itemId: seed.id, tag: seed.imageTag),
                            fallbackIcon: "film"
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.small))
                    .contentShape(Rectangle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.localized("home.becauseYouWatched.eyebrow"))
                        .font(CinemaFont.label(.small))
                        .textCase(.uppercase)
                        .tracking(1)
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .lineLimit(1)
                    Text(seed.title)
                        .font(CinemaFont.headline(.small))
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(1)
                }

                Spacer(minLength: CinemaSpacing.spacing2)

                Image(systemName: "chevron.right")
                    .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
            #if os(tvOS)
            // Room for the row-level focus stroke around the whole header.
            .padding(CinemaSpacing.spacing2)
            #endif
            .contentShape(Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.localized("home.becauseYouWatched", seed.title))
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Playlists

    /// The user's own playlists. Cards drill into the playlist's contents and
    /// carry the playlist's OWN menu (rename / delete, when the server allows
    /// it) — never `mediaCardContextMenu`: a playlist is a folder, and none of
    /// that menu's entries (play, watched, favorite, add to a playlist) mean
    /// anything on one.
    private var playlistsRow: some View {
        ContentRow(
            title: loc.localized("home.playlists"),
            showViewAll: true,
            onViewAll: { playlistsDestination = PlaylistsDestination() },
            viewAllAspectRatio: 1,
            data: viewModel.playlists,
            id: \.id
        ) { playlist in
            playlistCard(playlist)
                .frame(width: posterCardWidth)
        }
    }

    private func playlistCard(_ playlist: BaseItemDto) -> some View {
        PlaylistCardButton(playlist: playlist) {
            if let id = playlist.id {
                // The RAW name: the page shows « Playlist sans nom » for a
                // blank one itself, and pre-fills « Renommer » with this.
                playlistDestination = PlaylistDestination(
                    id: id,
                    name: playlist.name ?? "",
                    canManage: playlist.canDelete == true
                )
            }
        } onManage: { request in
            playlistManagement = request
        }
    }

    /// The user's collections. A collection opens its own fiche — the one with
    /// the members list and "Play all" — not a scoped grid.
    private var collectionsRow: some View {
        ContentRow(
            title: loc.localized("home.collections"),
            data: viewModel.collections,
            id: \.id
        ) { collection in
            collectionCard(collection)
                .frame(width: posterCardWidth)
        }
    }

    @ViewBuilder
    private func collectionCard(_ collection: BaseItemDto) -> some View {
        let zoom = CardZoom(zoomNamespace, surface: "home.collections", itemId: collection.id)
        NavigationLink {
            DeferredView {
                if let id = collection.id {
                    MediaDetailScreen(itemId: id, itemType: .boxSet)
                }
            }
            .cardZoomDestination(zoom)
        } label: {
            PosterCard(
                title: collection.name ?? "",
                imageURL: collection.id.map {
                    appState.imageBuilder.posterURL(itemId: $0, tag: collection.primaryImageTagValue)
                },
                subtitle: collection.childCount.map { loc.collectionCount($0) },
                zoomSource: zoom
            )
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
        // No `mediaCardContextMenu`: a collection is a folder, and none of that
        // menu's entries — play, watched, favourite, add to a playlist — mean
        // anything on one. Same reason the playlists rail carries none (its
        // cards have the playlist's own rename / delete menu instead).
    }

    /// Episodes the server expects to air soon.
    ///
    /// A calendar, not a queue: none of this exists yet, so the cards carry no
    /// Play, no progress and no context menu — only the series, the episode and
    /// the date. They still open the series fiche, which is the one useful
    /// thing to do with a title you are waiting for.
    private var upcomingRow: some View {
        ContentRow(
            title: loc.localized("home.upcoming"),
            data: viewModel.upcomingItems,
            id: \.id
        ) { episode in
            upcomingCard(episode)
                .frame(width: wideCardWidth)
        }
    }

    @ViewBuilder
    private func upcomingCard(_ episode: BaseItemDto) -> some View {
        let subtitle: String = {
            guard let date = episode.premiereDate else { return episode.name ?? "" }
            return String(
                format: loc.localized("home.upcoming.airs"),
                date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(loc.locale))
            )
        }()

        // Keyed on the EPISODE (the card), not the series it opens: two
        // upcoming episodes of one show are two cards on this rail.
        let zoom = CardZoom(zoomNamespace, surface: "home.upcoming", itemId: episode.id)
        NavigationLink {
            DeferredView {
                // The SERIES, not the episode: an unaired episode has no fiche
                // worth opening, and the series is what the user is following.
                if let id = episode.seriesID ?? episode.id {
                    MediaDetailScreen(itemId: id, itemType: .series)
                }
            }
            .cardZoomDestination(zoom)
        } label: {
            WideCard(
                title: episode.seriesName ?? episode.name ?? "",
                imageURL: episode.backdropItemID.map {
                    appState.imageBuilder.imageURL(
                        itemId: $0, imageType: .backdrop,
                        maxWidth: 600, tag: episode.backdropImageTagValue
                    )
                },
                subtitle: subtitle,
                zoomSource: zoom
            )
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder
    /// `surface` names the rail the card sits on (Recently Added, Favorites, a
    /// genre) — the same title can be in several of them, see `CardZoom`.
    private func recentlyAddedCard(_ item: BaseItemDto, surface: String) -> some View {
        let subtitle: String = {
            var parts: [String] = []
            if let year = item.productionYear { parts.append(String(year)) }
            if let type = item.type, let kind = loc.itemKind(type) { parts.append(kind) }
            return parts.joined(separator: " · ")
        }()
        let zoom = CardZoom(zoomNamespace, surface: surface, itemId: item.id)
        // One value feeds both the overlay and VoiceOver, so the card
        // cannot announce a state it does not draw.
        let status = MediaCardStatus.make(
            positionTicks: item.userData?.playbackPositionTicks,
            runtimeTicks: item.runTimeTicks,
            isPlayed: item.userData?.isPlayed
        )

        NavigationLink {
            DeferredView {
                if let id = item.id {
                    MediaDetailScreen(itemId: id, itemType: item.type ?? .movie)
                }
            }
            .cardZoomDestination(zoom)
        } label: {
            PosterCard(
                title: item.name ?? "",
                imageURL: item.id.map { appState.imageBuilder.posterURL(itemId: $0, tag: item.primaryImageTagValue) },
                subtitle: subtitle,
                status: status,
                zoomSource: zoom
            )
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel([item.name, subtitle.isEmpty ? nil : subtitle].compactMap { $0 }.joined(separator: ", "))
        .mediaCardStatusAccessibility(status)
        // On the NavigationLink (the focusable button), never its label, so
        // tvOS focus is untouched.
        .mediaCardContextMenu(item: item, artwork: .poster)
    }

    // MARK: - Helpers

    /// « 2026 · 2h · Science-fiction » — an episode's says which one it is,
    /// « S01:E02 - Titre · 30m », the title below naming its series. On one
    /// line: a long episode title is cut, never the runtime after it.
    private func metadataText(for item: BaseItemDto) -> some View {
        let runtime = item.runTimeTicks.map { loc.runtime(minutes: $0.jellyfinMinutes) }
        return Group {
            if let episode = item.heroEpisodeLine {
                HStack(spacing: 0) {
                    Text(episode).lineLimit(1)
                    if let runtime { Text(verbatim: " · \(runtime)").fixedSize() }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([episode, runtime].compactMap { $0 }.joined(separator: ", "))
            } else {
                Text([item.productionYear.map(String.init), runtime, item.genres?.first]
                    .compactMap { $0 }.joined(separator: " · "))
            }
        }
        .font(.system(size: metadataFontSize, weight: .medium))
    }

    // MARK: - Adaptive Sizing

    private var heroHeight: CGFloat {
        #if os(tvOS)
        HomeHeroGeometry.heroHeight(firstRow: firstRow, textScale: themeManager.uiScale)
        #else
        tablet?.homeHeroHeight(textScale: themeManager.uiScale) ?? AdaptiveLayout.heroHeight(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    /// How much of the hero stands behind the status bar and the tab bar.
    private var heroUnderBars: CGFloat {
        #if os(tvOS)
        0
        #else
        tablet?.topInset ?? 0
        #endif
    }

    private var fillsScreenWithHero: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    #if os(tvOS)
    /// The row under the hero, in the order `content` draws them; wide cards
    /// while nothing is known yet, like the skeleton.
    private var firstRow: HomeFirstRow {
        if showWatchingNow, !viewModel.liveEntries.isEmpty { return .live }
        if isHomeEmpty || (showContinueWatching && !viewModel.resumeItems.isEmpty) { return .wide }
        if seasonRow != nil, !viewModel.seasonRowItems.isEmpty { return .poster }
        if seasonRequestRow != nil, !seasonRequests.titles(for: seerr?.snapshot()).isEmpty { return .poster }
        return showNextUp && !viewModel.nextUpItems.isEmpty ? .wide : .poster
    }
    #endif

    #if os(iOS)
    /// Between the hero and the first row.
    private var heroGap: CGFloat {
        tablet == nil ? CinemaSpacing.spacing6 : TabletLayout.heroGap(isLight: colorScheme == .light)
    }

    private var heroTitleSize: CGFloat { CinemaScale.pt(20) }
    #endif

    private var heroPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        // The page column the rails and grids share, so the hero title lines up
        // with the rail headers under it (it was 22 pt over 32 pt rails on
        // iPhone). Under 60 — the "big-button" branch above 60 is tvOS only.
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    /// Mirrors `LibraryHeroSection.heroButtonFontSize` / `MediaDetailScreen.buttonFontSize`.
    /// tvOS 28 is the documented Play-label exception (bare literal inside a computed var).
    private var heroButtonFontSize: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.ctaLabelFontSize
        #else
        CinemaScale.pt(18)
        #endif
    }

    private var playButtonWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.heroPlayButtonWidth
        #else
        160
        #endif
    }

    private var wideCardWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.wideCardWidth
        #else
        tablet?.wideCardWidth ?? AdaptiveLayout.wideCardWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var posterCardWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.posterCardWidth
        #else
        tablet == nil ? AdaptiveLayout.posterCardWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass)) : TabletLayout.posterCardWidth
        #endif
    }

    private var metadataFontSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(20)
        #else
        CinemaScale.pt(13)
        #endif
    }
}
