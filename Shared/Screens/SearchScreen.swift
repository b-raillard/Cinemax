import SwiftUI
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "Search")

// MARK: - View

struct SearchScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts
    @Environment(SeerrSession.self) private var seerr
    @Environment(SeerrRequestPresenter.self) private var seerrRequests
    @Environment(ProFeatureAccess.self) private var proAccess: ProFeatureAccess?
    @Environment(NetworkMonitor.self) private var network
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    #if os(iOS)
    @Environment(\.motionEffectsEnabled) private var motionEffects
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var searchFieldFocused: Bool
    /// The page's real size: what the columns are counted from.
    @State private var pageSize: CGSize = .zero
    #else
    @State private var focusRelock: Task<Void, Never>?
    #endif
    @FocusState private var idleFocus: SearchIdleFocus?
    /// tvOS (always false on iOS): the focus is in the page, not on the keyboard — see `isFirstFocusReserved`.
    @State private var holdsIdleFocus = false
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var viewModel = SearchViewModel()
    @AppStorage(SettingsKey.searchSaveHistory) private var saveSearchHistory: Bool = SettingsKey.Default.searchSaveHistory
    /// Part of the genre tiles' key: a new limit drops the tiles at once.
    @AppStorage(SettingsKey.privacyMaxContentAge) private var maxContentAge: Int = SettingsKey.Default.privacyMaxContentAge
    /// Bumped when the catalogue changed: the tiles are asked again.
    @State private var genreRefresh = 0
    @State private var genreDestination: GenreDestination?

    // Surprise Me state — two buttons (movie + series).
    @State private var surpriseDestination: SurpriseDestination?
    @State private var isPickingSurpriseMovie = false
    @State private var isPickingSurpriseSeries = false
    /// "Go to series" target raised from a result card's context menu. State
    /// lives here and the destination is hoisted to the screen body: SwiftUI
    /// ignores `navigationDestination(item:)` inside the results `LazyVGrid`,
    /// where the cards that fire it live.
    @State private var seriesDestination: SeriesDestination?
    /// Card → fiche zoom (iOS). Owned by the screen, handed to the result
    /// cards through `cardZoomScope` — see `CardZoom`.
    @Namespace private var zoomNamespace
    /// « Se connecter à Seerr » of the invitation card, in flight.
    @State private var isSigningInToSeerr = false
    /// Accounts that answered « Plus tard » this session — the stored key
    /// (`SettingsKey.seerrSearchPromptDismissed`) is not observed.
    @State private var dismissedSeerrPrompts: Set<String> = []

    private struct SurpriseDestination: Identifiable, Hashable {
        let id: String
        let itemType: BaseItemKind
    }

    private struct GenreDestination: Identifiable, Hashable {
        let genre: String
        let opensSeries: Bool
        var id: String { genre }

        init(tile: SearchGenreTile) {
            genre = tile.genre
            opensSeries = tile.opensSeries
        }
    }

    private struct GenreLoad: Hashable {
        let key: SearchViewModel.GenreWallKey
        let refresh: Int
    }

    /// Runs a search term raised by an App Intent, exactly once.
    ///
    /// Writing `searchText` also updates the visible field, so the user can see
    /// and edit what Siri heard rather than facing an unexplained result set.
    /// `search(using:)` cancels any in-flight task, so the write's own
    /// `onChange` and this call collapse into one query.
    private func consumeIntentSearchRequest() {
        guard let query = appState.pendingIntentSearchQuery else { return }
        appState.pendingIntentSearchQuery = nil
        viewModel.searchText = query
        viewModel.search(using: appState)
    }

    var body: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()

            // One ScrollView for every state. iOS: the chips scroll with the
            // large title (owner's iPhone, 2026-11-11). tvOS: `.searchable`
            // (below) is the system's search page — its own field and inline
            // keyboard, which take the remote's dictation, above this content
            // (docs/rules/search.md, « tvOS dictation »).
            ScrollView {
                content
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, contentVerticalPadding)
            }
            .scrollPosition($scrollPosition)
            // A new query is read from the top. tvOS: a recent search picked low
            // in the page takes its chip away: the focus goes back to the
            // keyboard, which scrolls with the page and stayed cut by the offset
            // the chip had asked for.
            .onChange(of: viewModel.searchText) { scrollPosition.scrollTo(edge: .top) }
            #if os(tvOS)
            // On the page, not on the sections it watches: a recent search
            // picked takes them away with the focus in them, and « Effacer »
            // was then still open to the next Down from the keyboard.
            .onChange(of: idleFocus) { _, focus in
                // Out of the sections: the chips that must not take the first
                // Down are locked again — a moment later, `nil` also being what
                // the focus reads between two controls.
                focusRelock?.cancel()
                if focus != nil {
                    holdsIdleFocus = true
                } else {
                    focusRelock = Task {
                        try? await Task.sleep(for: .milliseconds(150))
                        if !Task.isCancelled { holdsIdleFocus = false }
                    }
                }
            }
            .scrollClipDisabled()
            .tvReportsPageScroll()
            #else
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
            #endif
        }
        .serverAbsenceSign(hasContent: phase == .idle || phase == .results) {
            if viewModel.searchFailed { viewModel.search(using: appState) }
        }
        .navigationDestination(item: $surpriseDestination) { dest in
            MediaDetailScreen(itemId: dest.id, itemType: dest.itemType)
        }
        // A genre tile. Same reason: the tiles sit in a lazy grid.
        .navigationDestination(item: $genreDestination) { genreScreen($0) }
        .task(id: GenreLoad(key: genreKey, refresh: genreRefresh)) {
            await viewModel.loadGenres(for: genreKey, using: appState)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { _ in
            viewModel.invalidateGenres()
            genreRefresh += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxItemUserDataChanged)) { _ in
            Task { await viewModel.refreshUserData(using: appState) }
        }
        .onChange(of: genreKey) { viewModel.audienceChanged(using: appState) }
        // "Go to series" from an episode result card's context menu. Hoisted
        // to the screen root, same reason as `surpriseDestination` above.
        .seriesDestinationHost($seriesDestination)
        // An App Intent can raise a term either before this screen exists (the
        // tab is switched to afterwards) or while it's already on screen, so
        // both arrival orders are covered.
        .task {
            // Before the intent's query, which may start the first search.
            viewModel.seerr = seerr
            viewModel.allowsSeerr = { [seerr, proAccess, network] in
                seerr.isVisible(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline)
            }
            consumeIntentSearchRequest()
        }
        #if os(iOS)
        // tvOS: `MainTabView.openSearch` rebuilds this screen instead.
        .onChange(of: appState.pendingIntentSearchQuery) { _, _ in
            consumeIntentSearchRequest()
        }
        #endif
        // History is per-server: load the active server's list on appear —
        // which also re-reads it after a wipe from Privacy & Security — and
        // swap it on a server switch.
        .task(id: appState.activeAccountKey ?? appState.activeServerId) {
            viewModel.loadHistory(serverId: appState.activeServerId, accountKey: appState.activeAccountKey)
        }
        .onChange(of: viewModel.searchText) {
            viewModel.search(using: appState)
        }
        #if os(tvOS)
        .searchable(text: Bindable(viewModel).searchText, prompt: Text(loc.localized("search.placeholder")))
        #else
        .navigationTitle(loc.localized("search.title"))
        .searchable(
            text: Bindable(viewModel).searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(loc.localized("search.placeholder"))
        )
        .searchFocused($searchFieldFocused)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .toolbar {
            // Voice mic — trailing toolbar item, paired with the native search
            // field's clear button. The mic is a separate `ToolbarItem` so it
            // sits above the search drawer and isn't tied to the field's
            // trailing accessory area.
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    viewModel.toggleListening(using: appState)
                } label: {
                    if viewModel.isListening {
                        // Expand into a labelled pill so the listening state is
                        // self-explanatory. iOS 26 wraps toolbar buttons in Liquid
                        // Glass automatically — no explicit capsule/`.glass` style
                        // (that would nest a second capsule). The pulsing mic doubles
                        // as a "we're capturing sound" cue.
                        HStack(spacing: 6) {
                            Image(systemName: "mic.fill")
                                .symbolEffect(.pulse, options: .repeating, isActive: motionEffects)
                            Text(loc.localized("search.listening"))
                                .font(CinemaFont.label(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(themeManager.accent)
                    } else {
                        Image(systemName: "mic")
                            .foregroundStyle(CinemaColor.onSurface)
                    }
                }
                .accessibilityLabel(viewModel.isListening
                    ? loc.localized("accessibility.stopVoiceSearch")
                    : loc.localized("accessibility.voiceSearch"))
            }
        }
        .background {
            // ⌘F focuses the search field. Hidden button → keyboard-only affordance.
            Button("") { searchFieldFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .alert(loc.localized("search.permissionRequired"), isPresented: Bindable(viewModel).showPermissionAlert) {
            Button(loc.localized("search.openSettings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized(viewModel.permissionError?.localizationKey ?? "search.voice.unavailable"))
        }
        .onDisappear {
            // Stop any active recognition session when leaving the screen
            if viewModel.isListening {
                viewModel.stopListening()
            }
        }
        #endif
    }

    // MARK: - Filter chips (All / Movies / Series)

    /// Result-type scope chips. Shown once a search is under way so the user can
    /// narrow (or re-widen) results without retyping; changing scope re-runs the
    /// current query via `viewModel.search`. Not under « no title » when there is
    /// nothing to filter — but always there to widen a narrowed search again.
    @ViewBuilder
    private var filterChips: some View {
        if viewModel.hasSearched, !hasNoMatches || viewModel.scope != .all || seerrFollowsResults {
            HStack(spacing: CinemaSpacing.spacing2) {
                ForEach(SearchScope.allCases) { scope in
                    SearchScopeChip(scope: scope, isSelected: viewModel.scope == scope) {
                        guard viewModel.scope != scope else { return }
                        viewModel.scope = scope
                        viewModel.search(using: appState)
                    }
                }
                Spacer(minLength: 0)
                #if os(iOS)
                resultCount
                #endif
            }
            .padding(.horizontal, gridPadding)
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    /// How many matches the chips are narrowing — a grid that stops after two
    /// rows is indistinguishable from one still loading. A spinner stands beside
    /// it while the next search runs under these results.
    private var resultCount: some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            if viewModel.isSearching {
                ProgressView()
                    .controlSize(.small)
            }
            if !viewModel.results.isEmpty {
                Text(loc.searchResultCount(viewModel.results.count))
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    // MARK: - Content

    private var phase: SearchPhase {
        SearchPhase.make(
            isSearching: viewModel.isSearching, hasSearched: viewModel.hasSearched,
            searchFailed: viewModel.searchFailed, holdsIdleFocus: holdsIdleFocus)
    }

    /// What the chips and the count show, for the results' `==`.
    private var chipsKey: String {
        "\(loc.languageCode)-\(viewModel.scope)-\(viewModel.results.count)-\(viewModel.hasSearched)-\(viewModel.isSearching)-\(seerrFollowsResults)"
    }

    /// Everything under the search field, in the page's one ScrollView.
    @ViewBuilder
    private var content: some View {
        switch phase {
        case .idle:
            idleContent
        case .loading:
            VStack(spacing: CinemaSpacing.spacing4) {
                filterChips
                centred { LoadingStateView() }
            }
        case .failed:
            // Distinct from "no title": the fetch never reached the server, so
            // offer a retry rather than implying the library has no matches.
            VStack(spacing: CinemaSpacing.spacing4) {
                filterChips
                centred {
                    ErrorStateView(
                        message: loc.localized("search.error.network"),
                        retryTitle: loc.localized("action.retry"),
                        illustration: .offline
                    ) {
                        viewModel.search(using: appState)
                    }
                }
            }
        case .results:
            results
        }
    }

    /// Centred in what is left of the page.
    private func centred(@ViewBuilder _ view: () -> some View) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: CinemaSpacing.spacing6)
            view()
            Spacer(minLength: CinemaSpacing.spacing6)
        }
        .frame(maxWidth: .infinity)
        #if os(iOS)
        .frame(minHeight: max(0, pageSize.height - 160))
        #endif
    }

    private var results: some View {
        SearchResultsView(
            results: viewModel.results,
            people: viewModel.personResults,
            imageBuilder: appState.imageBuilder,
            columns: posterColumns,
            isCompact: isCompact,
            gridPadding: gridPadding,
            gridSpacing: gridSpacing,
            // Person matches alone are a result: typing an actor's name that
            // matches no title is the primary use case for the row.
            noMatch: hasNoMatches
                ? .init(query: viewModel.searchedQuery, isBeforeSeerr: seerrFollowsResults) : nil,
            genres: hasNoMatches ? genreTiles ?? [] : [],
            genreColumns: genreColumns,
            seerrSection: viewModel.seerrSection(for: seerrVisible ? seerr.snapshot() : nil),
            missingCardWidth: missingCardWidth,
            showsSeerrPrompt: seerrPromptVisible,
            isSigningInToSeerr: isSigningInToSeerr,
            onGoToSeries: { seriesDestination = SeriesDestination(id: $0) },
            onRequest: { missing in
                Task { await seerrRequests.request(missing, session: seerr, loc: loc, toasts: toasts) }
            },
            onSeerrSignIn: { Task { await signInToSeerr() } },
            onSeerrLater: dismissSeerrPrompt,
            onOpenGenre: { genreDestination = GenreDestination(tile: $0) },
            chipsKey: chipsKey,
            chips: AnyView(filterChips),
            count: AnyView(resultCount)
        )
        // Without this the `Equatable` conformance is inert — SwiftUI only
        // consults a custom `==` when the view is wrapped in `.equatable()`.
        .equatable()
        // Card → fiche zoom (iOS). The results are de-duplicated by id, so
        // one surface is enough here.
        .cardZoomScope(zoomNamespace, surface: "search.results")
    }

    // MARK: - Before typing

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: idleSpacing) {
            #if os(tvOS)
            if showsRecentSearches {
                HStack(spacing: CinemaSpacing.spacing4) {
                    recentsRow
                    // A recent search picked: the page stays until its answer.
                    if viewModel.isSearching {
                        ProgressView()
                    }
                    surpriseButtons
                        .padding(.trailing, gridPadding)
                }
                .focusSection()
            }
            if showsGenres {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                    HStack {
                        SearchSectionTitle(text: loc.localized("search.genres.title"))
                        // No recent search: their place is taken, not left empty.
                        if !showsRecentSearches {
                            Spacer()
                            surpriseButtons
                        }
                    }
                    .focusSection()
                    genreGrid
                        .focusSection()
                }
                .padding(.horizontal, gridPadding)
            } else if !showsRecentSearches {
                VStack(spacing: CinemaSpacing.spacing4) {
                    invitation
                    surpriseButtons
                }
                .frame(maxWidth: .infinity)
            }
            #else
            if showsRecentSearches {
                recentsRow
            }
            if showsGenres {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                    SearchSectionTitle(text: loc.localized("search.genres.title"))
                    genreGrid
                }
                .padding(.horizontal, gridPadding)
            } else {
                invitation
            }
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                SearchSectionTitle(text: loc.localized("search.surpriseMePrompt"))
                surpriseButtons
            }
            .padding(.horizontal, gridPadding)
            .padding(.bottom, CinemaSpacing.spacing4)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Neither tiles nor recent searches to show (a server that did not answer,
    /// a library without genres): the invitation of before.
    private var invitation: some View {
        EmptyStateView(
            systemImage: "sparkle.magnifyingglass",
            title: loc.localized("search.searchLibrary")
        )
        .padding(.horizontal, gridPadding)
    }

    private var recentsRow: some View {
        SearchRecentsRow(
            terms: viewModel.recentSearches,
            horizontalPadding: gridPadding,
            isClearDisabled: isFirstFocusReserved,
            focus: $idleFocus,
            // The `.onChange(of: searchText)` path runs the search.
            onPick: { viewModel.searchText = $0 },
            onClear: { viewModel.clearRecentSearches() }
        )
    }

    private var genreGrid: some View {
        SearchGenreGrid(
            tiles: genreTiles, columns: genreColumns, imageBuilder: appState.imageBuilder, focus: $idleFocus
        ) {
            genreDestination = GenreDestination(tile: $0)
        }
    }

    private var surpriseButtons: some View {
        SearchSurpriseButtons(
            isPickingMovie: isPickingSurpriseMovie,
            isPickingSeries: isPickingSurpriseSeries,
            isDisabled: isFirstFocusReserved,
            focus: $idleFocus,
            onMovie: { Task { await performSurprise(type: .movie) } },
            onSeries: { Task { await performSurprise(type: .series) } }
        )
    }

    /// tvOS: Down from the keyboard lands on a recent search, or on a genre —
    /// not on « Effacer » nor on a surprise that happens to be nearer the key.
    /// They can take the focus once it is in the page.
    private var isFirstFocusReserved: Bool {
        #if os(tvOS)
        !holdsIdleFocus && (showsRecentSearches || !(genreTiles ?? []).isEmpty)
        #else
        false
        #endif
    }

    private var showsRecentSearches: Bool {
        saveSearchHistory && !viewModel.recentSearches.isEmpty
    }

    // MARK: Genres

    private var genreKey: SearchViewModel.GenreWallKey {
        .init(accountKey: appState.activeAccountKey ?? appState.activeServerId, maxContentAge: maxContentAge)
    }

    private var genreTiles: [SearchGenreTile]? {
        viewModel.genreTiles(for: genreKey)
    }

    /// Placeholders while they load; no section at all when there is none.
    private var showsGenres: Bool {
        genreTiles?.isEmpty != true
    }

    /// The genre's page, on the type holding most of its titles. iOS: the one
    /// the iPad sidebar opens, films and series behind its title. Apple TV: the
    /// library page, marked as pushed HERE: it is also a tab's root
    /// (`tvPushedScreen`).
    private func genreScreen(_ destination: GenreDestination) -> some View {
        let kind: BaseItemKind = destination.opensSeries ? .series : .movie
        #if os(iOS)
        return LibraryGenreScreen(genre: destination.genre, kind: kind)
        #else
        let model = MediaLibraryViewModel(itemType: kind)
        model.sortFilter.selectedGenres = [destination.genre]
        return MediaLibraryScreen(viewModel: model, overrideTitle: destination.genre)
            .tvPushedScreen()
        #endif
    }

    // MARK: - Seerr (« Pas encore dans ta bibliothèque »)

    private var hasNoMatches: Bool {
        viewModel.results.isEmpty && viewModel.personResults.isEmpty
    }

    /// Re-read at render, every input (account, Pro, cap, configuration,
    /// network, connection): a late answer never paints where Seerr no longer
    /// applies.
    private var seerrVisible: Bool {
        seerr.isVisible(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline)
    }

    /// The invitation to sign in, in place of the section — account mode, not
    /// connected, and not put off (« Plus tard ») by this account.
    private var seerrPromptVisible: Bool {
        guard viewModel.hasSearched, let account = appState.activeAccountKey,
              seerr.showsConnectPrompt(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline)
        else { return false }
        return !dismissedSeerrPrompts.contains(account)
            && !UserDefaults.standard.bool(forKey: SettingsKey.seerrSearchPromptDismissed(accountKey: account))
    }

    /// A Seerr part may come under the results: decided by the gates, not by
    /// the section's state, so the empty state does not jump when Seerr answers.
    private var seerrFollowsResults: Bool {
        seerrVisible || seerrPromptVisible
    }

    private var missingCardWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.posterCardWidth
        #else
        AdaptiveLayout.posterCardWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    /// The invitation's « Se connecter à Seerr »: what the connection test
    /// would say on failure; on success the section loads for the query on
    /// screen.
    private func signInToSeerr() async {
        guard !isSigningInToSeerr else { return }
        isSigningInToSeerr = true
        defer { isSigningInToSeerr = false }
        if let failure = await seerr.signInToSavedAddress(appState: appState) {
            let title = if case .tooOld(let version) = failure {
                loc.localized(failure.titleKey, version)
            } else {
                loc.localized(failure.titleKey)
            }
            toasts.error(title, message: loc.localized(failure.fixKey))
        } else if seerrVisible {
            viewModel.search(using: appState)
        }
    }

    /// « Plus tard »: hidden from search for this account on this device.
    private func dismissSeerrPrompt() {
        guard let account = appState.activeAccountKey else { return }
        UserDefaults.standard.set(true, forKey: SettingsKey.seerrSearchPromptDismissed(accountKey: account))
        dismissedSeerrPrompts.insert(account)
    }

    // MARK: - Surprise Me

    private func performSurprise(type: BaseItemKind) async {
        if type == .movie { isPickingSurpriseMovie = true }
        else { isPickingSurpriseSeries = true }
        defer {
            if type == .movie { isPickingSurpriseMovie = false }
            else { isPickingSurpriseSeries = false }
        }

        let item: BaseItemDto?
        do {
            switch type {
            case .movie:  item = try await viewModel.fetchRandomMovie(using: appState)
            case .series: item = try await viewModel.fetchRandomSeries(using: appState)
            default:      item = nil
            }
        } catch {
            logger.warning("Surprise pick failed: \(error.localizedDescription, privacy: .public)")
            toasts.error(loc.localized("toast.surprise.failed"), message: loc.userFacingMessage(for: error))
            return
        }

        guard let item, let id = item.id else {
            toasts.error(
                loc.localized("toast.surprise.failed"),
                message: loc.localized("toast.surprise.emptyLibrary")
            )
            return
        }
        surpriseDestination = SurpriseDestination(id: id, itemType: item.type ?? type)
    }

    // MARK: - Sizing

    private var isCompact: Bool {
        #if os(tvOS)
        false
        #else
        AdaptiveLayout.form(horizontalSizeClass: sizeClass) == .compact
        #endif
    }

    private var posterColumns: Int {
        #if os(tvOS)
        CinemaTVLayout.gridColumnCount
        #else
        isCompact ? 3 : SearchLayout.posterColumns(contentWidth: pageSize.width - 2 * gridPadding, spacing: gridSpacing)
        #endif
    }

    private var genreColumns: Int {
        #if os(tvOS)
        5
        #else
        SearchLayout.genreColumns(width: pageSize.width, oneColumn: dynamicTypeSize.isAccessibilitySize)
        #endif
    }

    private var idleSpacing: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing4
        #else
        CinemaSpacing.spacing5
        #endif
    }

    private var contentVerticalPadding: CGFloat {
        #if os(tvOS)
        0
        #else
        CinemaSpacing.spacing2
        #endif
    }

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
}
