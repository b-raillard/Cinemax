import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - Unified Media Library Screen

struct MediaLibraryScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var viewModel: MediaLibraryViewModel
    @State private var prefetcher = PosterPrefetcher()
    /// When the skeleton last gave way to content — drives `.contentReveal`.
    @State private var revealClock = ContentRevealClock()
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    #if os(iOS)
    /// Lifted from `AdminItemMenu` so `navigationDestination(item:)` can
    /// live outside the lazy grid/row hosting the poster cards. The menu
    /// fires `onSelectDestination(_:)` and the card forwards it via
    /// `onAdminAction:` — we bind the resulting `AdminMenuPushIntent`
    /// here and host the destination on the body's outer ZStack.
    @State private var adminPushIntent: AdminMenuPushIntent?
    /// The iPad's layout, `nil` at every other size — see `TabletLayout`.
    @State private var tablet: TabletLayout?
    /// What the bars take, and the iPhone hero's height (`HeroBarTitle`).
    @State private var topInset: CGFloat = 0
    @State private var phoneHeroHeight: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme
    #endif
    /// In-flight A–Z re-anchor. Both platforms: on iOS a finger sliding down
    /// the bar must cancel the previous letter's fetch instead of racing it
    /// (the drag fires on every letter it crosses), and on tvOS a user walking
    /// the chip strip does the same thing one click at a time.
    @State private var jumpTask: Task<Void, Never>?
    /// Browse ("By genre") vs flat grid ("Show all") landing layout. Honored on
    /// both platforms; the toggle lives in Settings → Appearance.
    @AppStorage(SettingsKey.libraryBrowseLayout) private var libraryBrowseLayout: String = SettingsKey.Default.libraryBrowseLayout

    /// Tracks whether this tab is on-screen so refresh notifications can be
    /// deferred while it sits alive-but-hidden inside `TabView` — the biggest
    /// win here, since every visited library tab otherwise re-runs its genre
    /// fan-out on any catalogue notification. Degrades safely: if `onDisappear`
    /// doesn't fire, `isVisible` stays true and behavior is today's immediate
    /// reload.
    /// A refresh that arrives while hidden is noted on the VIEW MODEL
    /// (`MediaLibraryViewModel.pendingRefresh`, tier-1 subsuming tier-2) and run
    /// on next appear — there, not here, so the « Bibliothèque » hub can note
    /// one on a rubrique that is not even mounted.
    @State private var isVisible = false
    /// Card → fiche zoom (iOS). Owned here, handed to the cards through
    /// `cardZoomScope` with one surface per row — a film filed under two
    /// genres is two cards on this screen, see `CardZoom`.
    @Namespace private var zoomNamespace

    /// `nil` for library tabs of Other / Mixed kind — disables the
    /// `includeItemTypes` filter at query time so every item in the parent
    /// folder surfaces. The screen still needs a concrete kind for layout
    /// decisions in sub-components; those default to `.movie` via the
    /// `displayKind` helper.
    let itemType: BaseItemKind?
    /// When non-nil, all queries scope to a specific Jellyfin library
    /// (a.k.a. user view) — used by the custom-menu library mode so each
    /// library tab fetches only its own contents. The override title
    /// surfaces the library name in place of the generic "Movies" / "TV Shows".
    let parentId: String?
    let overrideTitle: String?
    /// Mounted as a rubrique of the « Bibliothèque » hub (`LibraryHubScreen`).
    /// On Apple TV the hub's pinned pill row then stands in for the whole top
    /// bar (title, count, sort, « Filtres »), and the hub draws the season's
    /// backdrop and frost once for the page — so the screen draws neither.
    /// iOS: no difference (the hub hangs its title menu on this screen's
    /// inline title).
    let inHub: Bool
    /// A genre's page (`LibraryGenreScreen`, iOS): Films ⇄ Séries hangs from
    /// its title, and there is no hero page to go to — the back button leaves.
    let kindSwitch: LibraryKindSwitch?
    #if os(tvOS)
    /// The hub's pinned pill row, between the tab bar and this page.
    @Environment(\.heroTopInset) private var heroTopInset
    @FocusState private var heroHasFocus: Bool
    /// How far the page has scrolled, for the hub's backdrop — see `browseView`.
    @State private var heroScroll = HomeHeroScroll()
    #endif

    init(
        itemType: BaseItemKind?,
        parentId: String? = nil,
        overrideTitle: String? = nil
    ) {
        self.init(
            viewModel: MediaLibraryViewModel(itemType: itemType, parentId: parentId),
            overrideTitle: overrideTitle
        )
    }

    /// A page on a view model someone else keeps — the « Bibliothèque » hub's
    /// (`LibraryHubCoordinator`). The model is the `@State`'s INITIAL value, so
    /// a remount (`.id`) gets the kept one back: `loadInitial` stays latched —
    /// no reload, no skeleton — and a refresh noted on it while away runs on
    /// appear.
    init(
        viewModel: MediaLibraryViewModel, overrideTitle: String? = nil, inHub: Bool = false,
        kindSwitch: LibraryKindSwitch? = nil
    ) {
        self.itemType = viewModel.itemType
        self.parentId = viewModel.parentId
        self.overrideTitle = overrideTitle
        self.inHub = inHub
        self.kindSwitch = kindSwitch
        _viewModel = State(initialValue: viewModel)
    }

    /// Concrete kind used for layout fall-back (hero aspect ratios, poster
    /// styles, sub-component APIs that require a `BaseItemKind`). Defaults
    /// to `.movie` for mixed / Other libraries — same poster ratio as
    /// series, so the visual cost of being wrong is small.
    private var displayKind: BaseItemKind { itemType ?? .movie }

    /// Apple TV: the count, the sort and « Filtres » at the hero's top right.
    private var heroControlsHeight: CGFloat {
        #if os(tvOS)
        inHub ? 0 : CinemaTVLayout.heroControlsHeight
        #else
        0
        #endif
    }

    /// Something of the library is on screen — not its skeleton, nor an error,
    /// the grid's own included.
    private var showsContent: Bool {
        guard viewModel.hasPresentedContent, viewModel.loadFailure == nil else { return false }
        return !shouldShowFilteredView || viewModel.filteredFailure == nil || !viewModel.filteredLoader.items.isEmpty
    }

    private var screenTitle: String {
        if let overrideTitle { return overrideTitle }
        return itemType == .series ? loc.localized("tvShows.title") : loc.localized("movies.title")
    }

    /// The season's backdrop and frost — drawn by the hub instead (see
    /// `inHub`), on both platforms: once behind all four rubriques, so the
    /// folder pages share it (sweep O4), and on Apple TV the page under the
    /// pinned pill row is not cut at the row's edge.
    private var drawsSeasonalBackdrop: Bool {
        !inHub
    }

    var body: some View {
        // Noted from body on purpose: see `ContentRevealClock`.
        // The skeleton only while there is nothing to show: a reload over a
        // loaded library (pull-to-refresh) updates it in place — see
        // `HomeScreen.showsSkeleton`.
        let loadingFromEmpty = viewModel.isLoading && !viewModel.hasPresentedContent
        let skeleton = revealClock.noting(skeletonVisible: loadingFromEmpty, motionEnabled: motionEnabled)
        ZStack {
            if drawsSeasonalBackdrop {
                // Below 0: see `HomeScreen.body`.
                SeasonalBackdrop(cornerDecor: false).ignoresSafeArea().zIndex(-1)
            }
            #if os(iOS)
            TabletLayoutReader(layout: $tablet, topInset: $topInset)
            if tablet == nil, let kindSwitch, kindSwitch.kinds.count > 1 {
                // On a layer that goes with it: with the title removed, the menu
                // would leave a « ••• » of its own, even empty.
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .toolbarTitleMenu { LibraryKindPicker(kindSwitch: kindSwitch, open: displayKind) }
            }
            #endif

            SkeletonLayer(isShown: skeleton) { loadingView }
            if skeleton {
                // Nothing else yet.
            } else if let failure = viewModel.loadFailure {
                errorView(failure)
            } else {
                mainContent
                    .environment(\.contentRevealClock, revealClock)
                    #if os(iOS)
                    .environment(\.tightPosterCaption, tablet != nil)
                    #endif
            }

            // The season's frost, in FRONT of the hero (the backdrop's is off).
            if drawsSeasonalBackdrop {
                SeasonalTopDecor().ignoresSafeArea()
            }
        }
        .animation(CinemaMotion.gated(CinemaMotion.skeletonFade, enabled: motionEnabled), value: skeleton)
        .serverAbsenceSign(
            hasContent: showsContent, overPicture: !shouldShowFilteredView, below: heroControlsHeight,
            isWaiting: skeleton || (shouldShowFilteredView && viewModel.loadFailure == nil && awaitsFirstPage))
        #if os(iOS)
        // Lifted out of `AdminItemMenu` so SwiftUI honors it — the menu's
        // host (`LibraryPosterCard`) lives inside `LazyVGrid`/`LazyHStack`,
        // and SwiftUI silently ignores `navigationDestination` placed
        // inside lazy containers. The outer ZStack here is eager.
        .navigationDestination(item: $adminPushIntent) { intent in
            adminMenuPushDestination(for: intent)
        }
        .navigationTitle(screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        // Beside an open sidebar the bar writes the title too: dark on the
        // hero, twice over the grid. In the hub, `LibraryHubScreen` decides.
        .toolbar(removing: tablet == nil || inHub ? nil : .title)
        .toolbar {
            PageActionToolbarItem {
                filterButton
            }
        }
        .sheet(isPresented: $viewModel.isSortFilterPresented) {
            makeSortFilterSheet()
        }
        #else
        // tvOS: use `.fullScreenCover`. `.sheet` renders as a narrow centered
        // modal with a broken NavigationStack toolbar — see the bug we fixed
        // by giving the sheet its own tvOS body in `LibrarySortFilterSheet`.
        // Raised from the model: in the « Bibliothèque » hub the buttons sit
        // in the hub's pill row, outside this screen.
        .fullScreenCover(isPresented: $viewModel.isSortFilterPresented) {
            makeSortFilterSheet()
                .environment(themeManager)
                .environment(loc)
        }
        #endif
        .task(id: shouldShowFilteredView) {
            await viewModel.loadInitial(using: appState, loc: loc)
            if !shouldShowFilteredView {
                await viewModel.loadOverviewIfNeeded(using: appState, loc: loc)
            }
            prefetchBrowsePosters()
        }
        // Each filtered page that lands gets its posters warmed; the count is
        // a cheap Equatable proxy for "a page was appended".
        .onChange(of: viewModel.filteredLoader.items.count) {
            prefetchPosters(for: viewModel.filteredLoader.items)
        }
        // The two tiers refresh DIFFERENTLY, and both defer while hidden.
        // Tier-1 is an explicit "the catalogue changed" — a full reload is what
        // the user asked for. Tier-2 is one item's userData, raised by this
        // grid's OWN context menu, so it must refresh in place: a full reload
        // resets the paginated loader to page 0 and yanks a deeply-scrolled
        // grid back to the top under the user's finger.
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { note in
            if isVisible, ServerAbsence.visiblePageIsFresh(note) || AppState.followsAccountChange(note) { return }
            reloadOrDefer()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxItemUserDataChanged)) { _ in
            refreshUserDataOrDefer()
        }
        .onAppear {
            isVisible = true
            switch viewModel.pendingRefresh.take() {
            case .catalogue:
                performReload() // subsumes a userData one; re-derives `heroPlay` on its own
            case .userData:
                performUserDataRefresh()
            case nil:
                break
            }
        }
        .onDisappear { isVisible = false }
    }

    /// Reloads immediately if the tab is visible, otherwise records the intent
    /// to reload on next appear.
    private func reloadOrDefer() {
        if isVisible { performReload() } else { viewModel.pendingRefresh.note(.catalogue) }
    }

    /// Tier-2 sibling of `reloadOrDefer`. Neither branch may flip `isLoading`:
    /// that swaps the body for `loadingView`, which tears the `ScrollView` down
    /// and rebuilds it — the user loses their scroll position under their own
    /// finger, since the notification is raised by this screen's OWN card menu.
    ///
    /// The browse layout (hero + genre rows) has exactly one userData-dependent
    /// piece, the hero's play target: `LibraryPosterCard` draws neither a watched
    /// badge nor a progress bar, so the full reload this used to do refetched the
    /// hero and fanned out up to 8 genre rows to change zero pixels. The filtered
    /// grid takes the in-place span refresh.
    private func refreshUserDataOrDefer() {
        guard isVisible else {
            viewModel.pendingRefresh.note(.userData)
            return
        }
        performUserDataRefresh()
    }

    /// Re-derives the hero's play target. Cheap, silent and idempotent — a no-op
    /// unless the hero is a series, and its probes are 10 s-cached. See
    /// `MediaLibraryViewModel.refreshHeroNavigation`.
    private func refreshHeroNavigation() {
        Task { await viewModel.refreshHeroNavigation(using: appState) }
    }

    /// The tier-2 refresh itself, and the SOLE owner of the browse-vs-grid split.
    ///
    /// Both entry points funnel here — the immediate one and the deferred one
    /// consumed by `.onAppear` — precisely so they cannot diverge. They did: the
    /// deferred path used to run the span refresh unconditionally, which is a
    /// silent no-op in browse layout (empty paginated span), so a tier-2 event
    /// that arrived while the tab was hidden left the hero stale.
    ///
    /// Neither branch may flip `isLoading`: that swaps the body for
    /// `loadingView`, tearing the `ScrollView` down and dropping the user's
    /// scroll position.
    ///
    /// **RULE — the split asks `shouldShowFilteredView`, the authoritative
    /// predicate of the layout, NEVER `filteredLoader.items.isEmpty`.** The
    /// loader is not a proxy for what is on screen and diverges from it in both
    /// directions: `LibrarySortFilterSheet` calls `onApply` from all four of its
    /// exits — "Réinitialiser" included — and `applyFilter` resets then reloads
    /// 40 *unfiltered* items without ever consulting `isFiltered`, so merely
    /// validating the sheet populates a grid nothing displays, permanently for
    /// the life of the view model; conversely that same `reset()` empties the
    /// loader while a grid IS displayed. Measured on device 2026-08-19: two
    /// gestures (open the sheet, press Appliquer, nothing changed) left the
    /// hero's play target frozen, so its Play button reopened an episode the
    /// user had just finished — defect A, reopened. `refreshHeroNavigation()`
    /// is this branch's only production caller since #114 removed the
    /// unconditional `.onAppear` hook that used to mask it.
    private func performUserDataRefresh() {
        if !shouldShowFilteredView {
            // Browse layout: the only userData-dependent piece is the hero's
            // play target — `LibraryPosterCard` draws neither a watched badge
            // nor a progress bar.
            refreshHeroNavigation()
        } else {
            // Filtered grid: refresh the loaded span in place. No prefetch reset
            // — item identity is preserved, so warmed posters stay valid.
            Task { await viewModel.refreshUserData(using: appState) }
        }
    }

    /// Full library reload + poster re-prefetch. Shared by the refresh observers
    /// and the deferred-on-appear path.
    private func performReload() {
        Task {
            prefetcher.reset()
            await viewModel.reload(using: appState, loc: loc, showsGrid: shouldShowFilteredView)
            prefetchBrowsePosters()
        }
    }

    // MARK: - Image prefetch

    /// Warms every genre row's posters once the browse data is in. URLs match
    /// `LibraryPosterCard`'s request exactly (`posterURL`).
    private func prefetchBrowsePosters() {
        prefetchPosters(for: viewModel.itemsByGenre.values.flatMap { $0 })
    }

    private func prefetchPosters(for items: [BaseItemDto]) {
        let builder = appState.imageBuilder
        prefetcher.prefetch(items.map { item in
            item.id.map { builder.posterURL(itemId: $0, tag: item.primaryImageTagValue) }
        })
    }

    // MARK: Main Content Switch

    @ViewBuilder
    private var mainContent: some View {
        if shouldShowFilteredView {
            filteredView
        } else {
            browseView
        }
    }

    /// Filtered grid is shown when:
    /// - tvOS: any active *filter*, OR the user opted into the flat grid layout
    ///   ("Show all") in Settings → Appearance. Sort changes alone don't switch
    ///   out of browse.
    /// - iOS: any non-default state (sort or filter), OR the user opted into the
    ///   flat grid layout ("Show all"). The sort sheet flipping to grid is the
    ///   existing iOS behavior; the layout toggle additionally forces grid even
    ///   in the pristine default state.
    /// - iPad: also what was asked on the page, « Tout afficher » or « Vue
    ///   d'ensemble », ahead of that setting (`LibraryPageMode`).
    private var shouldShowFilteredView: Bool {
        #if os(tvOS)
        let isNarrowed = viewModel.sortFilter.isFiltered, hasSwitch = false
        #else
        let isNarrowed = viewModel.sortFilter.isNonDefault, hasSwitch = tablet != nil
        #endif
        return LibraryPageMode.showsGrid(
            setting: libraryBrowseLayout, isNarrowed: isNarrowed,
            chosen: viewModel.showsEveryTitle, hasSwitch: hasSwitch
        )
    }

    // MARK: Browse View (hero + genre rows + browse-genres grid)

    /// Shared between iOS and tvOS. tvOS additionally wraps the content in a
    /// `ScrollViewReader` so we can scroll back to the `library.top` anchor
    /// when the TAB is entered (the top tab bar shows). Not on a pop: the user
    /// comes back to the card they opened, and Menu from there reaches the bar.
    @ViewBuilder
    private var browseView: some View {
        #if os(tvOS)
        if inHub {
            // The page clips under the pinned pills: the backdrop, which shows
            // through them and the menu, hangs behind the scroll VIEW.
            heroStage(tvBrowseScroll(browseStack).tracksHeroScroll(heroScroll), scroll: heroScroll)
        } else {
            tvBrowseScroll(heroStage(browseStack))
        }
        #else
        ScrollView {
            browseStack
        }
        .refreshable { await viewModel.reload(using: appState, loc: loc, showsGrid: shouldShowFilteredView) }
        .modifier(HeroBarTitle(
            title: screenTitle, heroHeight: hidesBarTitle && viewModel.heroItem != nil ? phoneHeroHeight : nil))
        #endif
    }

    #if os(iOS)
    /// The iPhone's hero stands behind the bar. A genre's page keeps its title,
    /// which carries a menu, and its hero under it.
    private var phoneTopInset: CGFloat { kindSwitch == nil ? topInset : 0 }

    /// In the hub the title is the rubriques' menu, on glass (`LibraryHubScreen`).
    private var hidesBarTitle: Bool { tablet == nil && kindSwitch == nil && !inHub }
    #endif

    #if os(tvOS)
    private func heroStage(_ page: some View, scroll: HomeHeroScroll? = nil) -> some View {
        let builder = appState.imageBuilder
        let hero = viewModel.heroItem
        return page.homeHeroStage(
            url: hero?.libraryHeroBackdropURL(builder), logoURL: hero?.titleLogo?.url(builder),
            hasHero: hero != nil, heroHeight: heroHeight, scroll: scroll
        )
    }

    /// Home's hero, over a row of posters.
    private var heroHeight: CGFloat {
        HomeHeroGeometry.heroHeight(firstRow: .posterCut, textScale: themeManager.uiScale, topInset: heroTopInset)
    }

    private func tvBrowseScroll(_ content: some View) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
            }
            // Clipped in the « Bibliothèque » hub: rows scrolled up under the
            // pinned pill row were hidden by the hub's mask only, and stayed
            // focus CANDIDATES there — Down from the tab bar and Up from the
            // pills landed on them instead of the row (sweep D1, 2026-12-02:
            // « Film 792 » at y 63 under the pills). The page's frame is the
            // full width and runs to the bottom of the screen, so the clip
            // costs a focused card no growth.
            .scrollClipDisabled(!inHub)
            // No `.refreshable` — a remote has no pull gesture, so the
            // modifier only reads as if a refresh were on offer. Settings →
            // "Refresh catalogue" is the single trigger on tvOS.
            .task(id: viewModel.sortFilter) {
                if !viewModel.genres.isEmpty {
                    await viewModel.reloadGenreItems(using: appState)
                }
            }
            .onTVTabEntry { proxy.scrollTo("library.top", anchor: .top) }
            // Up from the first row shows the hero whole, the menu above it:
            // the focus alone scrolls just enough for the button.
            .onChange(of: heroHasFocus) {
                guard heroHasFocus else { return }
                withAnimation(CinemaMotion.gated(.smooth(duration: 0.35), enabled: motionEnabled)) {
                    proxy.scrollTo("library.top", anchor: .top)
                }
            }
            .tvReportsPageScroll(!inHub)
        }
    }
    #endif

    /// Vertical stack shared by iOS and tvOS browse views. On tvOS the count,
    /// the sort and « Filtres » stand at the hero's top right (the compact top
    /// bar stands in when there is no hero); iOS uses the navigation toolbar.
    private var browseStack: some View {
        #if os(tvOS)
        // The hero is out of the lazy stack, which dropped it once scrolled
        // away: rebuilt after its focus section had narrowed (`TVHeroReach`),
        // it sent Up from a card to « Plus d'infos » (2026-12-30).
        VStack(alignment: .leading, spacing: 0) {
            browseHead
            LazyVStack(alignment: .leading, spacing: 0) { browseRows }
        }
        #else
        LazyVStack(alignment: .leading, spacing: 0) {
            browseHead
            browseRows
        }
        #endif
    }

    @ViewBuilder
    private var browseHead: some View {
        #if os(tvOS)
        Color.clear.frame(height: 0).id("library.top")
        // In the hub, the pinned pill row above the page stands in for it.
        if !inHub, viewModel.heroItem == nil {
            tvTopBar
                .padding(.bottom, CinemaSpacing.spacing4)
        }
        if let hero = viewModel.heroItem {
            LibraryTVHero(item: hero, itemType: displayKind, heroPlay: viewModel.heroPlay, height: heroHeight) {
                if !inHub {
                    LibraryTVSortFilterControls(viewModel: viewModel)
                }
            }
            .focused($heroHasFocus)
            .padding(.bottom, heroGap)
            .contentReveal(step: 0)
        }
        #else
        if let hero = viewModel.heroItem {
            LibraryHeroSection(item: hero, itemType: displayKind, heroPlay: viewModel.heroPlay, tablet: tablet, topInset: phoneTopInset) {
                viewModel.showEveryTitle(genre: nil)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { phoneHeroHeight = $0 }
            .padding(.bottom, heroGap)
            .contentReveal(step: 0)
        }
        #endif
    }

    @ViewBuilder
    private var browseRows: some View {
        ForEach(viewModel.genres.prefix(viewModel.genreLoadLimit), id: \.self) { genre in
            if let items = viewModel.itemsByGenre[genre], !items.isEmpty {
                #if os(iOS)
                LibraryGenreRow(
                    genre: genre,
                    items: items,
                    itemType: displayKind,
                    onViewAll: { openGenre(genre) },
                    onAdminAction: { item, dest in
                        adminPushIntent = AdminMenuPushIntent(item: item, destination: dest)
                    },
                    cardWidth: tablet == nil ? nil : TabletLayout.posterCardWidth
                )
                .cardZoomScope(zoomNamespace, surface: "library.genre.\(genre)")
                .padding(.bottom, CinemaSpacing.spacing6)
                .contentReveal(step: 1)
                #else
                LibraryGenreRow(genre: genre, items: items, itemType: displayKind) {
                    viewModel.sortFilter.selectedGenres = [genre]
                }
                .focusSection(if: !inHub && genre == viewModel.firstShownGenre)
                .padding(.bottom, CinemaSpacing.spacing6)
                .contentReveal(step: 1)
                #endif
            }
        }

        if !viewModel.collections.isEmpty {
            libraryCollectionsRow
                .padding(.bottom, CinemaSpacing.spacing6)
        }

        if !viewModel.genres.isEmpty {
            browseGenresSection
                .padding(.bottom, CinemaSpacing.spacing6)
        }

        Spacer(minLength: 80)
    }

    /// A genre's « Tout voir » or its tile: the grid on that genre. On iPad the
    /// page then stays in the grid when « Tous » is picked there.
    private func openGenre(_ genre: String) {
        #if os(iOS)
        if tablet != nil {
            viewModel.showEveryTitle(genre: genre)
            return
        }
        #endif
        viewModel.sortFilter.selectedGenres = [genre]
    }

    /// The collections whose members live in this library (12.0+ only — see
    /// `MediaLibraryViewModel.collections`). Sits between the genre rows and
    /// the browse-genres grid: a saga is a way INTO the library, like a genre,
    /// not a way out of it. A collection opens its own fiche — the one with
    /// the members list and « Tout lire » — never a scoped grid, and its card
    /// carries no context menu for the same reason Home's rail carries none.
    private var libraryCollectionsRow: some View {
        ContentRow(
            title: loc.localized("library.collections"),
            data: viewModel.collections,
            id: \.id
        ) { collection in
            let zoom = CardZoom(zoomNamespace, surface: "library.collections", itemId: collection.id)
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
            .opensOnServer()
            #if os(tvOS)
            .buttonStyle(CinemaTVCardButtonStyle())
            #else
            .buttonStyle(.plain)
            #endif
            .frame(width: skeletonPosterWidth)
        }
    }

    // MARK: Filtered View (iOS)

    private var filteredColumns: [GridItem] {
        #if os(tvOS)
        CinemaTVLayout.posterGridColumns
        #else
        tablet != nil
            ? [GridItem(.adaptive(minimum: TabletLayout.gridPosterMinimumWidth), spacing: gridSpacing)]
            : AdaptiveLayout.posterGridColumns(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    /// The grid; on iPad, beside its genre column where the page is wide enough.
    /// The column comes and goes AROUND the grid, which keeps its identity, so
    /// its place, when a rotation or the sidebar takes the column away.
    private var filteredView: some View {
        besideGenreColumn { filteredScroll }
    }

    /// `sampleGenres`: the placeholder's, whose genres are not known yet.
    @ViewBuilder
    private func besideGenreColumn(sampleGenres: [String]? = nil, @ViewBuilder _ grid: () -> some View) -> some View {
        #if os(iOS)
        HStack(spacing: 0) {
            if hasSideColumn {
                LibraryGenreColumn(viewModel: viewModel, title: gridTitle, kindSwitch: kindSwitch, sampleGenres: sampleGenres)
                    .frame(width: TabletLayout.sideColumnWidth)
                    .padding(.leading, gridPadding - 14)
                    .padding(.trailing, 10)
            }
            grid()
        }
        #else
        grid()
        #endif
    }

    #if os(iOS)
    private var hasSideColumn: Bool { tablet?.hasSideColumn == true }
    /// The hub's title menu already names the page.
    private var gridTitle: String? { inHub ? nil : screenTitle }

    @ViewBuilder
    private func filteredHeader(sampleGenres: [String]?) -> some View {
        if tablet == nil {
            Text(filteredCountLabel)
                .font(CinemaFont.label(.large))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .rollingNumber(viewModel.displayedTotalCount)
                .padding(.horizontal, gridPadding)
        } else {
            LibraryGridHeader(
                viewModel: viewModel, title: gridTitle, count: filteredCountLabel, hasSideColumn: hasSideColumn,
                kindSwitch: kindSwitch
            )
            .padding(.leading, gridLeadingPadding)
            .padding(.trailing, gridPadding)
            if !hasSideColumn, sampleGenres != nil || !viewModel.genres.isEmpty {
                LibraryGenreChips(viewModel: viewModel, horizontalPadding: gridPadding, sampleGenres: sampleGenres)
            }
        }
    }
    #endif

    /// The column beside the grid brings its own margin.
    private var gridLeadingPadding: CGFloat {
        #if os(iOS)
        hasSideColumn ? CinemaSpacing.spacing3 : gridPadding
        #else
        gridPadding
        #endif
    }

    private var filteredScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // **RULE — plain `VStack`, NEVER `LazyVStack`.** This stack has
                // at most four children (the count header, one of the three
                // content branches, and a trailing `Spacer`); the hundreds of
                // cards live in the `LazyVGrid` below, which is already lazy.
                // Nesting the grid inside a *lazy* stack made the whole screen
                // render nothing at all after a tab round-trip once ~3 pages
                // were paged in — measured on device 2026-08-20: Films →
                // "Non vus uniquement" → ~9 flicks → Accueil → Films left a
                // black screen with no count header, no cards, no empty state,
                // no skeleton and no error, and **no way back**: a second tab
                // round-trip, scrolling up, pull-to-refresh and re-applying the
                // filter all failed, so only relaunching restored the tab. The
                // data was never the problem (the sheet still read the filter
                // correctly and a refresh still issued its requests) — the
                // screen's SwiftUI subgraph stopped rebuilding, which is why
                // even the unconditional header vanished. Reproduced 3/3 above
                // the threshold, never at 0 or 5 flicks. Nesting two lazy
                // containers with hundreds of children is what the tab switch's
                // `UIHostingController` re-hosting cannot survive.
                gridColumn(proxy: proxy) {
                    if awaitsFirstPage {
                        gridCellsSkeleton
                            .asPlaceholder(label: loc.localized(itemType == .series ? "library.loading.series" : "library.loading.movies"))
                    } else if viewModel.filteredLoader.items.isEmpty, let failure = viewModel.filteredFailure {
                        serverError(failure)
                            .frame(maxWidth: .infinity)
                            #if os(tvOS)
                            // As the empty state below.
                            .focusSection()
                            #endif
                    } else if viewModel.filteredLoader.items.isEmpty {
                        filteredEmptyState
                            #if os(tvOS)
                            // As the grid below: « Effacer les filtres » is
                            // centred, under neither pill.
                            .focusSection()
                            #endif
                    } else {
                        LazyVGrid(columns: filteredColumns, spacing: gridSpacing) {
                            ForEach(viewModel.filteredLoader.items, id: \.id) { item in
                                #if os(iOS)
                                LibraryPosterCard(
                                    item: item,
                                    itemType: displayKind,
                                    onAdminAction: { item, dest in
                                        adminPushIntent = AdminMenuPushIntent(item: item, destination: dest)
                                    }
                                )
                                .id(item.id)
                                .onAppear { maybeLoadMore(triggerId: item.id) }
                                #else
                                LibraryPosterCard(item: item, itemType: displayKind)
                                    .id(item.id)
                                    .onAppear { maybeLoadMore(triggerId: item.id) }
                                #endif
                            }
                        }
                        #if os(iOS)
                        .scrollTargetLayout()
                        #endif
                        .padding(.leading, gridLeadingPadding)
                        .padding(.trailing, gridPadding)
                        .cardZoomScope(zoomNamespace, surface: "library.grid")
                        #if os(tvOS)
                        // Full width as one focus section: Down from the sort
                        // and « Filtres » pills — at the RIGHT of the bar —
                        // found nothing below them when a genre held one or
                        // two titles, all at the left, and the grid could not
                        // be reached at all (recette 2026-12-28).
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                        #endif

                        if viewModel.filteredLoader.isLoadingMore {
                            filteredPaginationFooter
                        }
                    }
                }
            }
            #if os(tvOS)
            // Clipped in the hub, as `browseView` (sweep D1).
            .scrollClipDisabled(!inHub)
            #else
            .refreshable {
                await viewModel.reload(using: appState, loc: loc, showsGrid: shouldShowFilteredView)
            }
            #endif
            .task(id: viewModel.sortFilter) {
                await viewModel.applyFilter(using: appState)
            }
            #if os(tvOS)
            .onTVTabEntry { proxy.scrollTo("library.top", anchor: .top) }
            .tvReportsPageScroll(!inHub)
            #endif
            #if os(iOS)
            .modifier(KeepsGridPlace(
                width: tablet?.width, items: viewModel.filteredLoader.items, proxy: proxy))
            .overlay(alignment: .trailing) {
                if shouldShowJumpBar {
                    AlphabeticalJumpBar(
                        accent: themeManager.accent,
                        onSelect: { letter in jump(to: letter, proxy: proxy) }
                    )
                    .padding(.trailing, CinemaSpacing.spacing2)
                }
            }
            #endif
        }
    }

    /// What stands over the grid, then the grid — the placeholder's too, so
    /// that a poster lands where its block stood.
    private func gridColumn(
        proxy: ScrollViewProxy? = nil, sampleGenres: [String]? = nil, @ViewBuilder _ grid: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            #if os(tvOS)
            // Only the gap it opens over the first line.
            Color.clear.frame(height: 0)
            // In the hub, the pinned pill row stands in for it; the
            // letter strip stays with the grid it jumps through.
            if !inHub {
                tvTopBar
            }
            if let proxy, shouldShowJumpBar {
                tvLetterStrip(proxy: proxy)
            }
            #else
            filteredHeader(sampleGenres: sampleGenres)
            #endif

            grid()

            Spacer(minLength: 80)
        }
        .padding(.top, CinemaSpacing.spacing3)
        // Its margin included: scrolled to, the page stands as on opening.
        .id("library.top")
    }

    private var awaitsFirstPage: Bool {
        let loader = viewModel.filteredLoader
        return LibraryGridPolicy.awaitsFirstPage(
            isEmpty: loader.items.isEmpty, isLoading: loader.isLoadingMore,
            hasLoadedAll: loader.hasLoadedAll, hasFailed: viewModel.filteredFailure != nil
        )
    }

    // MARK: - tvOS Compact Top Bar

    #if os(tvOS)
    /// The A–Z jump, as a remote can aim it.
    ///
    /// iOS overlays a thin vertical strip of letters sized for a thumb tracking
    /// down the screen's edge — a gesture that does not exist here. The same
    /// machinery (`jump`, and the server-side re-anchor behind it) drives a
    /// horizontal row of focusable chips instead: one click per letter, and the
    /// row reads like a keyboard row rather than a target to hit.
    ///
    /// Its own focus section, so a Down press from it lands in the grid rather
    /// than travelling along the letters.
    private func tvLetterStrip(proxy: ScrollViewProxy) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: CinemaSpacing.spacing2) {
                ForEach(AlphabeticalJump.letters, id: \.self) { letter in
                    Button {
                        _ = jump(to: letter, proxy: proxy)
                    } label: {
                        Text(letter)
                            .font(CinemaFont.label(.large))
                            .foregroundStyle(CinemaColor.onSurface)
                            .frame(minWidth: 52)
                            .padding(.vertical, CinemaSpacing.spacing2)
                            .background(CinemaColor.surfaceContainerHigh, in: Capsule())
                    }
                    .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
                    .focusEffectDisabled()
                    .hoverEffectDisabled()
                    .accessibilityLabel(letter)
                }
            }
            .padding(.horizontal, CinemaTVLayout.pagePadding)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    /// Compact top bar that replaces the previous full-screen filter wall:
    /// title + count on the left, sort menu and filters button on the right.
    /// Drawn over the grid, and over a browse page without a hero: a hero
    /// carries the count and both buttons itself (`LibraryTVHero`).
    /// Filter detail (chips for watch status / decade / genre) lives inside
    /// the shared `LibrarySortFilterSheet` — one focusable button reaches
    /// all of it, freeing the entire viewport for posters and the hero.
    /// No background, on the page column: the title lines up with the hero's
    /// text and the grid's posters, and the backdrop shows through. A glass
    /// panel read as a black band, and its edges never matched the hero's
    /// width on every library (user, 2026-11-02).
    ///
    /// Not drawn in the « Bibliothèque » hub (`inHub`): there the hub's pinned
    /// pill row takes the title's place and carries the same count, sort and
    /// « Filtres » (`LibraryTVSortFilterControls`, shared with this bar).
    private var tvTopBar: some View {
        HStack(alignment: .center, spacing: CinemaSpacing.spacing4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(screenTitle)
                    .font(CinemaFont.headline(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .accessibilityAddTraits(.isHeader)

                LibraryTVItemCount(viewModel: viewModel)
            }

            Spacer()

            LibraryTVSortFilterControls(viewModel: viewModel, showsCount: false)
        }
        .padding(.vertical, CinemaSpacing.spacing3)
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        // Full width as one focus section: Up from any poster reaches the two
        // buttons at the right.
        .focusSection()
    }
    #endif

    // MARK: - Browse Genres Section

    private var browseGenresSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(loc.localized("tvShows.browseGenres"))
                #if os(tvOS)
                .font(CinemaFont.headline(.large))
                #else
                // The rails' section title (`ContentRow`), which sits above it.
                .font(AdaptiveLayout.sectionTitleFont(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass)))
                #endif
                .foregroundStyle(CinemaColor.onSurface)
                .padding(.horizontal, browseGenresPadding)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: browseGenresColumns, spacing: CinemaSpacing.spacing3) {
                ForEach(viewModel.genres, id: \.self) { genre in
                    genreCard(genre)
                }
            }
            .padding(.horizontal, browseGenresPadding)
        }
    }

    @ViewBuilder
    private func genreCard(_ genre: String) -> some View {
        Button {
            openGenre(genre)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                    .fill(CinemaColor.surfaceContainerHigh)

                Text(genre)
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .multilineTextAlignment(.center)
                    .padding(CinemaSpacing.spacing4)
            }
            .frame(height: genreCardHeight)
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
    }

    // MARK: - Pagination Trigger

    /// Guards pagination against SwiftUI calling `.onAppear` multiple times for the
    /// same card (view recycling, off-screen-and-back, parent re-renders). Previously
    /// each call spawned a Task that queued behind `PaginatedLoader`'s actor guard —
    /// correct but wasteful. Now we check `isLoadingMore` / `hasLoadedAll`
    /// synchronously before spawning, so redundant onAppears are free.
    private func maybeLoadMore(triggerId: String?) {
        let loader = viewModel.filteredLoader
        // Half a page before the end, not on the last card — see
        // `PaginatedLoader.shouldLoadMore(onAppearOf:)`. It also checks
        // `isLoadingMore` / `hasLoadedAll`, so redundant onAppears stay free.
        guard loader.shouldLoadMore(onAppearOf: triggerId) else { return }
        Task { await viewModel.loadMoreFiltered(using: appState) }
    }

    // MARK: - Filter Button (iOS toolbar)

    #if os(iOS)
    /// iOS 26 navigation-bar toolbar items are rendered with Liquid Glass
    /// automatically — adding `.buttonStyle(.glass)` here would nest a glass
    /// capsule inside the toolbar's own glass container. Active-state signal
    /// is the `.fill` icon variant + accent tint on the label.
    ///
    /// ICON ONLY, at every width and text size (owner, 2026-12-02: « supprimer
    /// le texte dans le bouton, l'icône garde la taille »): with « Trier et
    /// filtrer » written out, UIKit could no longer keep the inline title
    /// centred on an iPhone at 100 % (it pushes a centred title to the
    /// leading side when it does not fit centred beside the wider bar item),
    /// so the hub's « Films ⌄ » jumped between 95 % and 100 %, and between
    /// rubriques. VoiceOver keeps the label « Trier et filtrer », and the
    /// active filters are the button's value (the badge number is hidden).
    @ViewBuilder
    private var filterButton: some View {
        let filterCount = viewModel.sortFilter.activeFilterCount
        let button = Button {
            viewModel.isSortFilterPresented = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle\(viewModel.sortFilter.isNonDefault ? ".fill" : "")")
                    .font(.system(size: filterIconSize, weight: .semibold))
                if viewModel.sortFilter.isFiltered {
                    ZStack {
                        Circle()
                            .fill(CinemaColor.onSurface.opacity(0.25))
                        Text("\(filterCount)")
                            .font(.system(size: CinemaScale.pt(11), weight: .bold))
                    }
                    .frame(width: 20, height: 20)
                    // Spoken as the button's value instead.
                    .accessibilityHidden(true)
                }
            }
        }
        .accessibilityLabel(loc.localized("movies.sortFilter"))
        // « 2 filtres actifs »; an empty value is not read.
        .accessibilityValue(viewModel.sortFilter.isFiltered
                            ? loc.counted("library.filter.activeCount", filterCount) : "")

        if viewModel.sortFilter.isNonDefault {
            button.tint(themeManager.accent)
        } else {
            button
        }
    }

    #endif

    // MARK: - Loading & Error

    /// Layout-shaped placeholder for the initial load, instead of a
    /// context-free spinner. It follows the layout the load lands on:
    /// « Tout afficher » (or a saved sort / filter) opens on the grid, so its
    /// skeleton is a grid — the hero one announced a page that never came
    /// (owner, 2026-11-28).
    @ViewBuilder
    private var loadingView: some View {
        if shouldShowFilteredView {
            gridSkeleton
        } else {
            MediaPageSkeleton(
                rows: [.poster, .poster],
                posterCardWidth: skeletonPosterWidth,
                wideCardWidth: skeletonPosterWidth * 2,
                heroGap: heroGap,
                clips: inHub
            ) {
                #if os(tvOS)
                TVHeroPlaceholder(height: heroHeight)
                #else
                LibraryHeroPlaceholder(tablet: tablet, topInset: phoneTopInset)
                #endif
            }
            #if os(tvOS)
            .heroPlaceholderStage(heroHeight: heroHeight)
            #else
            .environment(\.tightPosterCaption, tablet != nil)
            #endif
            .asPlaceholder()
            #if os(iOS)
            .modifier(HeroBarTitle(title: screenTitle, heroHeight: hidesBarTitle ? 0 : nil))
            #endif
        }
    }

    /// The page of the grid, on sample genres and cells.
    private var gridSkeleton: some View {
        besideGenreColumn(sampleGenres: PlaceholderSample.genres) {
            ScrollView {
                gridColumn(sampleGenres: PlaceholderSample.genres) { gridCellsSkeleton }
            }
            .scrollDisabled(true)
            #if os(tvOS)
            .scrollClipDisabled(!inHub)
            #endif
        }
        #if os(iOS)
        .environment(\.tightPosterCaption, tablet != nil)
        #endif
        .asPlaceholder()
    }

    private var gridCellsSkeleton: some View {
        PosterGridSkeleton(columns: filteredColumns, spacing: gridSpacing, cellCount: skeletonGridCellCount)
            .padding(.leading, gridLeadingPadding)
            .padding(.trailing, gridPadding)
    }

    /// Enough rows to fill the window.
    private var skeletonGridCellCount: Int {
        #if os(tvOS)
        CinemaTVLayout.gridColumnCount * 3
        #else
        sizeClass == .regular ? 40 : 15
        #endif
    }

    /// Between the hero and the first genre.
    private var heroGap: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing6
        #else
        tablet == nil ? CinemaSpacing.spacing6 : TabletLayout.heroGap(isLight: colorScheme == .light)
        #endif
    }

    private var skeletonPosterWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.posterCardWidth
        #else
        tablet == nil
            ? AdaptiveLayout.posterCardWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
            : TabletLayout.posterCardWidth
        #endif
    }

    private func errorView(_ failure: any Error) -> some View {
        // Scrolls when the text is too large for the page; centred otherwise.
        ScrollView { serverError(failure) }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
    }

    /// The whole page's, or the filtered grid's alone.
    private func serverError(_ failure: any Error) -> some View {
        ServerErrorView(failure: failure) {
            // `reload` (not `loadInitial`) — `loadInitial` latches `hasLoaded`
            // on success and is a no-op once attempted, so Retry must go through
            // the reload path that always re-fetches.
            await viewModel.reload(using: appState, loc: loc, showsGrid: shouldShowFilteredView)
            return viewModel.loadFailure == nil && viewModel.filteredFailure == nil
        }
    }

    // MARK: - Empty States

    // MARK: - Alphabetical Jump Bar (iOS)

    /// Only shown when the filtered view is actually alphabetically meaningful:
    /// the user has sorted by name ascending. Other sorts (date added, year, rating)
    /// wouldn't produce a coherent A→Z scroll.
    private var shouldShowJumpBar: Bool {
        viewModel.sortFilter.sortBy == .sortName
            && viewModel.sortFilter.sortAscending
            // The SET's size, not how much of it is paged in: anchoring near Z
            // can leave a handful of loaded items, and keying on that made the
            // bar vanish exactly where the user needs it to get back.
            && viewModel.displayedTotalCount > 20
    }

    /// "503 films" — plus "from M" whenever the grid is anchored, so a list
    /// that starts in the middle reads as a deliberate jump rather than as
    /// missing titles.
    private var filteredCountLabel: String {
        // Unanswered: « 0 film » would be a guess.
        guard viewModel.filteredFailure == nil else { return "" }
        // A Mixed / Other library has no `itemType`, and calling its contents
        // "films" would simply be wrong — those tabs get the neutral wording.
        let total = viewModel.displayedTotalCount
        let count: String
        switch itemType {
        case .series: count = loc.counted("tvShows.count", total)
        case .movie:  count = loc.counted("movies.count", total)
        default:      count = loc.itemCount(total)
        }
        guard let anchor = viewModel.letterAnchor else { return count }
        return count + " · " + loc.localized("library.anchoredAt", anchor)
    }

    /// Handles one A–Z tap. Returns whether it led somewhere — the bar's haptic
    /// keys on the answer.
    ///
    /// Two paths, cheapest first: a letter already among the loaded pages is a
    /// pure scroll with no request; anything else re-anchors the grid on the
    /// server (see `MediaLibraryViewModel.anchorGrid`). Before this, the second
    /// path did not exist and the tap was simply swallowed.
    private func jump(to letter: String, proxy: ScrollViewProxy) -> Bool {
        if let target = firstItemID(for: letter) {
            withAnimation { proxy.scrollTo(target, anchor: .top) }
            return true
        }
        jumpTask?.cancel()
        jumpTask = Task {
            let moved = await viewModel.anchorGrid(atLetter: letter, using: appState)
            guard moved, !Task.isCancelled else { return }
            guard let first = viewModel.filteredLoader.items.first?.id else { return }
            withAnimation { proxy.scrollTo(first, anchor: .top) }
        }
        return true
    }

    /// Returns the id of the first loaded item whose name begins with the given letter.
    /// "#" targets the first item starting with a digit or non-letter character.
    private func firstItemID(for letter: String) -> String? {
        let target = letter.uppercased()
        for item in viewModel.filteredLoader.items {
            guard let name = item.name else { continue }
            let first = String(name.prefix(1)).uppercased()
            if target == "#" {
                if first.first.map({ !$0.isLetter }) ?? false { return item.id }
            } else if first == target {
                return item.id
            }
        }
        return nil
    }

    /// Shown in the filtered grid (iOS or tvOS) when the current sort/filter combination
    /// yields no results. Offers a "Clear filters" action that resets sort + filter state.
    private var filteredEmptyState: some View {
        EmptyStateView(
            systemImage: "line.3.horizontal.decrease.circle",
            title: loc.localized("empty.library.filtered.title"),
            subtitle: loc.localized("empty.library.filtered.subtitle"),
            actionTitle: loc.localized("empty.library.filtered.action")
        ) {
            viewModel.sortFilter = LibrarySortFilterState()
        }
    }

    /// Footer row under the filtered grid when paginating additional pages. Keeps the
    /// visual continuity of the grid instead of centering a mid-screen spinner.
    private var filteredPaginationFooter: some View {
        ProgressView()
            .tint(CinemaColor.onSurfaceVariant)
            .frame(maxWidth: .infinity)
            .padding(.vertical, CinemaSpacing.spacing6)
    }

    // MARK: - Sort & Filter Sheet

    private func makeSortFilterSheet() -> LibrarySortFilterSheet {
        LibrarySortFilterSheet(
            viewModel: viewModel,
            offers4K: LibraryFilterChoices.offers4K(
                itemType: viewModel.itemType, version: appState.apiClient.knownServerVersion()
            ),
            onOpen: { viewModel.loadLanguageCodes(using: appState) },
            onApply: { Task { await viewModel.applyFilter(using: appState) } }
        )
    }

    // MARK: - Adaptive Sizing

    private var gridPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var gridSpacing: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.gridGutter
        #else
        16
        #endif
    }

    #if os(iOS)
    private var filterIconSize: CGFloat { CinemaScale.pt(16) }
    #endif

    private var genreCardHeight: CGFloat {
        #if os(tvOS)
        100
        #else
        72
        #endif
    }

    private var browseGenresPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var browseGenresColumns: [GridItem] {
        #if os(tvOS)
        Array(repeating: GridItem(.flexible(), spacing: CinemaSpacing.spacing3), count: 4)
        #else
        AdaptiveLayout.browseGenreColumns(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }
}

#if os(iOS)
/// Keeps the title at the top of the grid when the page changes width (a Duo
/// folded or opened, an iPad's window): the scroll view alone keeps its offset
/// in points, which is another title once the columns are not the same.
private struct KeepsGridPlace: ViewModifier {
    /// Not observed: nothing is drawn from it.
    @MainActor private final class Place {
        /// The last title the USER left at the top, and the list it is in (its
        /// first title). The new layout reports its own first titles as well,
        /// which must not replace it: only a scroll or another list does.
        var topID: String?
        var listID: String?
        var isScrolling = false
    }

    /// The iPad's layout, `nil` at every other size.
    let width: CGFloat?
    let items: [BaseItemDto]
    let proxy: ScrollViewProxy
    @State private var place = Place()

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in place.isScrolling = phase != .idle }
            .onScrollTargetVisibilityChange(idType: String?.self) { shown in
                let listID = items.first?.id
                guard place.isScrolling || place.listID != listID else { return }
                let shown = Set(shown)
                guard let top = items.first(where: { shown.contains($0.id) }) else { return }
                place.topID = top.id
                place.listID = listID
            }
            .onChange(of: width) {
                // On the first line, the offset is right and keeps the header.
                guard let topID = place.topID, topID != items.first?.id, place.listID == items.first?.id,
                      items.contains(where: { $0.id == topID }) else { return }
                proxy.scrollTo(topID, anchor: .top)
            }
    }
}
#endif

#if os(tvOS)
// MARK: - tvOS count, sort and « Filtres »

/// « 825 titres » — the library's count, or the filtered set's while a
/// filter is applied.
private struct LibraryTVItemCount: View {
    let viewModel: MediaLibraryViewModel
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        let isGridCount = viewModel.sortFilter.isFiltered || viewModel.isOverviewPending
        let count = isGridCount ? viewModel.filteredLoader.totalCount : viewModel.totalCount
        Text(loc.counted("movies.titles", count))
            .font(CinemaFont.label(.large))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .rollingNumber(count)
            // Unanswered: « 0 titre » would be a guess.
            .opacity(isGridCount && viewModel.filteredFailure != nil ? 0 : 1)
    }
}

private extension View {
    /// The first row under the hero: too short to stand under the sort and
    /// « Filtres », at the right, it was skipped for the next one (2026-12-30).
    /// It alone: Down to a row not built yet lost the column when every row was
    /// a section.
    @ViewBuilder
    func focusSection(if isFirst: Bool) -> some View {
        if isFirst { focusSection() } else { self }
    }
}

/// The count, the sort pill and « Filtres » of a media library page — at
/// the top right of the hero, at the end of `MediaLibraryScreen`'s top bar (which
/// keeps the count under its title, `showsCount: false`) and of the « Bibliothèque » hub's pill row,
/// where they act on the open rubrique's kept model. Both buttons raise the
/// model's `isSortFilterPresented`; the sheet presents from the screen.
struct LibraryTVSortFilterControls: View {
    let viewModel: MediaLibraryViewModel
    /// The hub's row and the hero have no title line to carry the count.
    var showsCount = true

    @Environment(ThemeManager.self) private var themeManager
    /// On a hero in light mode — see `ThemeManager.accent(onDarkImage:)`.
    @Environment(\.accentOnDarkImage) private var onDarkImage
    @Environment(LocalizationManager.self) private var loc

    /// Whether `ViewThatFits` drew the count — read from the width it
    /// reports (0 when it picked the empty branch).
    @State private var countIsDrawn = true

    var body: some View {
        // Spacing 0, the gaps carried by the children: a dropped count then
        // leaves no gap behind it (a stack spacing would still be paid for
        // its empty slot — 7 pt over at 130 % in German, seen 2026-12-01).
        HStack(alignment: .center, spacing: 0) {
            if showsCount {
                // The first thing given up when the row runs short: four
                // rubrique pills at interface scale 130 % in German left no
                // room for it (owner, 2026-12-01) — the pills and the two
                // buttons are never truncated. Only the count is inside the
                // `ViewThatFits`, so the buttons keep their identity (and
                // focus) when it comes or goes.
                ViewThatFits(in: .horizontal) {
                    // `ViewThatFits` keeps its unchosen child in the
                    // accessibility tree: the dropped count was still a
                    // hittable « 825 titres » nobody could see (130 %,
                    // 2026-12-01), and `.accessibilityHidden` on it did not
                    // take it out. So the child is sized by a `.hidden()`
                    // copy (never an element), and the real count is there
                    // only while `ViewThatFits` draws it — the same frame, so
                    // nothing moves.
                    ZStack {
                        LibraryTVItemCount(viewModel: viewModel).hidden()
                        if countIsDrawn {
                            LibraryTVItemCount(viewModel: viewModel)
                        }
                    }
                    // It stands on the hero's picture, unshaded on that side.
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(CinemaColor.surfaceContainerHigh.opacity(0.8), in: Capsule())
                    .padding(.trailing, CinemaSpacing.spacing4)
                    Color.clear.frame(width: 0, height: 0)
                }
                .onGeometryChange(for: Bool.self) { $0.size.width > 0 } action: { countIsDrawn = $0 }
            }
            sortButton
                .fixedSize()
            filterSheetButton
                .fixedSize()
                .padding(.leading, CinemaSpacing.spacing4)
        }
    }

    /// Shows the current sort and opens the sort-and-filter sheet.
    ///
    /// It used to raise a `confirmationDialog` of its own, so sorting and
    /// filtering — one job — had two different idioms, and the sheet titled
    /// "Trier et filtrer" could not in fact sort. The button survives because
    /// it is the only place the CURRENT sort is legible without opening
    /// anything; only its destination changed.
    private var sortButton: some View {
        Button {
            viewModel.isSortFilterPresented = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                Text(currentSortLabel)
                    .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(CinemaColor.onSurface)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(CinemaColor.surfaceContainerHigh)
            .clipShape(Capsule())
        }
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent(onDarkImage: onDarkImage)))
        .focusEffectDisabled()
        .hoverEffectDisabled()
    }

    /// Opens `LibrarySortFilterSheet` (full-screen overlay on tvOS). Active
    /// state mirrors iOS: filled icon + accent background + numeric badge
    /// when filters are applied.
    private var filterSheetButton: some View {
        let isActive = viewModel.sortFilter.isFiltered
        return Button {
            viewModel.isSortFilterPresented = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle\(isActive ? ".fill" : "")")
                    .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                Text(loc.localized("library.filter.button"))
                    .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                if isActive {
                    Text("\(viewModel.sortFilter.activeFilterCount)")
                        .font(.system(size: CinemaScale.pt(14), weight: .bold))
                        .foregroundStyle(themeManager.onAccentContainer)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(Circle().fill(CinemaColor.onSurface.opacity(0.25)))
                }
            }
            .foregroundStyle(isActive ? themeManager.onAccentContainer : CinemaColor.onSurface)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(isActive ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh)
            .clipShape(Capsule())
        }
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent(onDarkImage: onDarkImage), ringOutside: isActive))
        .focusEffectDisabled()
        .hoverEffectDisabled()
    }

    /// Label shown on the sort button — current field + direction arrow.
    private var currentSortLabel: String {
        let field = LibrarySortOption.labelKey(for: viewModel.sortFilter.sortBy) ?? "sort.dateAdded"
        return "\(loc.localized(field)) \(viewModel.sortFilter.sortAscending ? "↑" : "↓")"
    }
}
#endif
