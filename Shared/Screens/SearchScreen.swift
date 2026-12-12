import SwiftUI
import CinemaxKit
import JellyfinAPI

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
    // Both platforms now: tvOS drives the search field's own focus stroke from
    // this binding, and animates it against the motion-effects setting.
    @Environment(\.motionEffectsEnabled) private var motionEffects
    @FocusState private var searchFieldFocused: Bool
    #if os(tvOS)
    /// The ✕ beside the field, reached by explicit routing — see
    /// `SearchClearButtonRoute`.
    @FocusState private var clearButtonFocused: Bool
    #endif
    #if os(iOS)
    /// Height of the idle state's scroll viewport (see `resultContent`).
    @State private var idleViewportHeight: CGFloat = 0
    #endif
    @State private var viewModel = SearchViewModel()
    @AppStorage(SettingsKey.searchSaveHistory) private var saveSearchHistory: Bool = SettingsKey.Default.searchSaveHistory

    // Surprise Me state — two buttons (movie + series) in the empty state.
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

    private var columns: [GridItem] {
        #if os(tvOS)
        CinemaTVLayout.posterGridColumns
        #else
        AdaptiveLayout.posterGridColumns(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    var body: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()

            #if os(tvOS)
            // tvOS path is wrapped in a ScrollView + ScrollViewReader so we can
            // force the page back to the top whenever it reappears (e.g., user
            // pops back from a result detail). This is what surfaces the tvOS
            // top tab bar — it stays hidden when content overlaps its area.
            ScrollViewReader { proxy in
                ScrollView {
                    Color.clear.frame(height: 0).id("search.top")
                    VStack(spacing: 0) {
                        searchField
                        filterChips
                        resultContent
                    }
                    .frame(maxWidth: .infinity, minHeight: 720, maxHeight: .infinity)
                }
                .scrollClipDisabled()
                .onAppear {
                    proxy.scrollTo("search.top", anchor: .top)
                }
            }
            #else
            // iOS: native `.searchable()` is the iOS 26 HIG-compliant pattern.
            // The search field lives in the navigation bar (auto-presented by
            // `Tab(role: .search)`) and integrates with system dictation,
            // Spotlight, and keyboard. Voice search is exposed as a leading
            // toolbar button. The body renders results / empty / listening states.
            VStack(spacing: 0) {
                // Above the results only where nothing scrolls: in the grid
                // they ride INSIDE its ScrollView (`SearchResultsGrid.chips`).
                // A row pinned above a scroll view stayed put while the large
                // title and the search field followed the scroll, and the two
                // overlapped (owner's iPhone, 2026-11-11).
                if !showsResultsGrid {
                    filterChips
                }
                resultContent
            }
            #endif
        }
        .navigationDestination(item: $surpriseDestination) { dest in
            MediaDetailScreen(itemId: dest.id, itemType: dest.itemType)
        }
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
        .onChange(of: appState.pendingIntentSearchQuery) { _, _ in
            consumeIntentSearchRequest()
        }
        // History is per-server: load the active server's list on appear —
        // which also re-reads it after a wipe from Privacy & Security — and
        // swap it on a server switch.
        .task(id: appState.activeAccountKey ?? appState.activeServerId) {
            viewModel.loadHistory(serverId: appState.activeServerId, accountKey: appState.activeAccountKey)
        }
        #if os(iOS)
        .navigationTitle(loc.localized("search.title"))
        .searchable(
            text: Bindable(viewModel).searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(loc.localized("search.placeholder"))
        )
        .searchFocused($searchFieldFocused)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onChange(of: viewModel.searchText) {
            viewModel.search(using: appState)
        }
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

    // MARK: - Search Field

    private var searchField: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .font(.system(size: searchIconSize))
                .accessibilityHidden(true)

            TextField(loc.localized("search.placeholder"), text: Bindable(viewModel).searchText)
                #if os(iOS)
                .textFieldStyle(.plain)
                #endif
                // Bound on BOTH platforms: on tvOS the binding is what drives
                // the field's own focus stroke, and it was previously written
                // only on iOS, so the indicator would have stayed dark.
                .focused($searchFieldFocused)
                .font(.system(size: searchFontSize))
                .foregroundStyle(CinemaColor.onSurface)
                // No `.autocorrectionDisabled()` on this field (drawn on tvOS
                // only — iOS searches through `.searchable`): holding the
                // remote's Siri button over its keyboard did nothing on the
                // owner's Apple TV, while the App Store's search dictates.
                // Removing the one non-default trait is a TRIAL, not an
                // established cause — docs/rules/search.md, « tvOS dictation ».
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onChange(of: viewModel.searchText) {
                    viewModel.search(using: appState)
                }
                #if os(tvOS)
                .onMoveCommand { routeClearButtonMove($0, fromClearButton: false) }
                #endif

            // Microphone button — iOS only
            #if os(iOS)
            VoiceSearchButton(
                isListening: viewModel.isListening,
                iconSize: searchIconSize,
                onTap: { viewModel.toggleListening(using: appState) }
            )
            #endif

            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                    viewModel.results = []
                    viewModel.hasSearched = false
                    #if os(iOS)
                    if viewModel.isListening {
                        viewModel.stopListening()
                    }
                    #else
                    // The ✕ leaves with the query: hand the focus to the
                    // field rather than to whatever UIKit falls back on.
                    searchFieldFocused = true
                    #endif
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        #if os(tvOS)
                        // A small disc so the chip-level focus stroke has a
                        // shape to trace; `.plain` alone showed no focus.
                        .padding(CinemaSpacing.spacing1)
                        .background(CinemaColor.surfaceContainerHigh, in: Circle())
                        #endif
                }
                #if os(tvOS)
                .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
                .focused($clearButtonFocused)
                .onMoveCommand { routeClearButtonMove($0, fromClearButton: true) }
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityLabel(loc.localized("accessibility.clearSearch"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        #if os(tvOS)
        // Glass rather than an opaque fill: the design system is called Cinema
        // Glass, and on tvOS almost every `.ultraThinMaterial` was gated to
        // iOS, so the field read as a flat grey slab.
        .glassPanel(cornerRadius: CinemaRadius.large)
        // A `TextField` carries no focus chrome of its own here, so the field
        // was the one control on the page that said nothing when focus
        // arrived. Row level, per `CinemaTVFocus`.
        .overlay(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .strokeBorder(
                    themeManager.accent.opacity(searchFieldFocused ? CinemaTVFocus.strokeOpacity : 0),
                    lineWidth: CinemaTVFocus.strokeWidth
                )
        )
        .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: searchFieldFocused)
        #else
        .background(CinemaColor.surfaceContainerHigh)
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        #endif
        .padding(.horizontal, gridPadding)
        .padding(.vertical, CinemaSpacing.spacing3)
    }

    #if os(tvOS)
    private func routeClearButtonMove(_ direction: MoveCommandDirection, fromClearButton: Bool) {
        switch SearchClearButtonRoute.target(
            direction, fromClearButton: fromClearButton, hasQuery: !viewModel.searchText.isEmpty
        ) {
        case .clearButton: clearButtonFocused = true
        case .field: searchFieldFocused = true
        case nil: break
        }
    }
    #endif

    // MARK: - Filter chips (All / Movies / Series)

    /// Result-type scope chips. Shown once a search is under way so the user can
    /// narrow (or re-widen) results without retyping; changing scope re-runs the
    /// current query via `viewModel.search`.
    @ViewBuilder
    private var filterChips: some View {
        if viewModel.hasSearched || !viewModel.results.isEmpty {
            HStack(spacing: CinemaSpacing.spacing2) {
                ForEach(SearchScope.allCases) { scope in
                    filterChip(scope)
                }
                Spacer(minLength: 0)
                // How many matches the chips are narrowing. The screen said
                // nothing at all until now: a grid that stops after two rows is
                // indistinguishable from one still loading.
                if !viewModel.results.isEmpty {
                    Text(loc.searchResultCount(viewModel.results.count))
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .accessibilityLabel(loc.searchResultCount(viewModel.results.count))
                }
            }
            .padding(.horizontal, gridPadding)
            .padding(.bottom, CinemaSpacing.spacing3)
        }
    }

    private func filterChip(_ scope: SearchScope) -> some View {
        let isSelected = viewModel.scope == scope
        return Button {
            guard viewModel.scope != scope else { return }
            viewModel.scope = scope
            viewModel.search(using: appState)
        } label: {
            Text(loc.localized(scope.localizationKey))
                .font(CinemaFont.label(.medium))
                .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurfaceVariant)
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.vertical, CinemaSpacing.spacing2)
                .background(
                    isSelected ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh,
                    in: Capsule()
                )
        }
        #if os(tvOS)
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(loc.localized(scope.localizationKey))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Results

    /// Whether `resultContent` draws the scrolling results grid — the branch
    /// order below, read once.
    private var showsResultsGrid: Bool {
        !(viewModel.isSearching
          || (viewModel.searchFailed && viewModel.hasSearched)
          || (hasNoMatches && viewModel.hasSearched && !seerrFollowsResults)
          || (hasNoMatches && !viewModel.hasSearched))
    }

    /// What the chips show, for the grid's `==`: the selected scope and the
    /// count beside them.
    private var chipsKey: String {
        "\(viewModel.scope)-\(viewModel.results.count)-\(viewModel.hasSearched)"
    }

    @ViewBuilder
    private var resultContent: some View {
        if viewModel.isSearching {
            Spacer()
            LoadingStateView()
            Spacer()
        } else if viewModel.searchFailed && viewModel.hasSearched {
            // Distinct from "no results": the fetch never reached the server, so
            // offer a retry rather than implying the library has no matches.
            Spacer()
            ErrorStateView(
                message: loc.localized("search.error.network"),
                retryTitle: loc.localized("action.retry"),
                illustration: .offline
            ) {
                viewModel.search(using: appState)
            }
            Spacer()
        // Person matches alone are a result: typing an actor's name that matches
        // no title is the primary use case for the row, so both collections have
        // to be empty before this reads as "nothing found". With a Seerr part to
        // follow, the grid draws the same empty state above it (scrollable).
        } else if hasNoMatches && viewModel.hasSearched && !seerrFollowsResults {
            Spacer()
            EmptyStateView(
                systemImage: "magnifyingglass",
                illustration: .noResults,
                title: loc.localized("search.noResults")
            )
            Spacer()
        } else if hasNoMatches && !viewModel.hasSearched {
            #if os(iOS)
            // Scrolls on iOS, centred while it fits: with search history shown,
            // the stacked « surprise » pills of a long language (German) went
            // under the tab bar and nothing scrolled (recette 2026-10-08, M1-17).
            ScrollView {
                idleContent
                    .frame(maxWidth: .infinity, minHeight: idleViewportHeight)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { idleViewportHeight = $0 }
            #else
            Spacer()
            idleContent
            Spacer()
            #endif
        } else {
            SearchResultsGrid(
                results: viewModel.results,
                people: viewModel.personResults,
                imageBuilder: appState.imageBuilder,
                columns: columns,
                gridPadding: gridPadding,
                gridSpacing: gridSpacing,
                headerTitle: loc.localized("search.topMatches"),
                peopleTitle: loc.localized("search.people"),
                noResultsTitle: hasNoMatches ? loc.localized("search.noResults") : nil,
                seerrSection: viewModel.seerrSection(for: seerrVisible ? seerr.snapshot() : nil),
                missingTitle: loc.localized("seerr.missing.title"),
                missingCardWidth: missingCardWidth,
                showsSeerrPrompt: seerrPromptVisible,
                isSigningInToSeerr: isSigningInToSeerr,
                onGoToSeries: { seriesDestination = SeriesDestination(id: $0) },
                onRequest: { missing in
                    Task { await seerrRequests.request(missing, session: seerr, loc: loc, toasts: toasts) }
                },
                onSeerrSignIn: { Task { await signInToSeerr() } },
                onSeerrLater: dismissSeerrPrompt,
                chipsKey: chipsKey,
                chips: chipsInGrid
            )
            // Without this the `Equatable` conformance is inert — SwiftUI only
            // consults a custom `==` when the view is wrapped in `.equatable()`.
            .equatable()
            // Card → fiche zoom (iOS). The results are de-duplicated by id, so
            // one surface is enough here.
            .cardZoomScope(zoomNamespace, surface: "search.results")
        }
    }

    /// iOS: the chips inside the grid's ScrollView. tvOS keeps them in its own
    /// page ScrollView, above `resultContent`.
    private var chipsInGrid: AnyView {
        #if os(iOS)
        AnyView(filterChips)
        #else
        AnyView(EmptyView())
        #endif
    }

    /// Nothing typed yet: the invitation, past queries, the « surprise » pills.
    private var idleContent: some View {
        VStack(spacing: CinemaSpacing.spacing4) {
            EmptyStateView(
                systemImage: "sparkle.magnifyingglass",
                title: loc.localized("search.searchLibrary")
            )

            // Past queries as one-tap chips (gated on the Privacy toggle).
            if saveSearchHistory, !viewModel.recentSearches.isEmpty {
                recentSearchesSection
            }

            // "Not sure what to watch?" → two pills for a random movie or series.
            surpriseMePills
        }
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

    // MARK: - Recent Searches

    /// Wrapping chip cloud of past queries + a trailing "clear" chip. A chip
    /// tap re-runs the query by writing `searchText` (the existing `.onChange`
    /// debounce path picks it up — no separate search trigger needed).
    private var recentSearchesSection: some View {
        VStack(spacing: CinemaSpacing.spacing2) {
            Text(loc.localized("search.recent"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)

            FlowLayout(spacing: CinemaSpacing.spacing2) {
                ForEach(viewModel.recentSearches, id: \.self) { term in
                    recentSearchChip(term)
                }

                Button {
                    viewModel.clearRecentSearches()
                } label: {
                    HStack(spacing: CinemaSpacing.spacing1) {
                        Image(systemName: "xmark")
                            .font(.system(size: CinemaScale.pt(11), weight: .semibold))
                        Text(loc.localized("search.recent.clear"))
                            .font(CinemaFont.label(.medium))
                    }
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .padding(.horizontal, CinemaSpacing.spacing3)
                    .padding(.vertical, CinemaSpacing.spacing2)
                    .background(CinemaColor.surfaceContainer)
                    .clipShape(Capsule())
                }
                #if os(tvOS)
                .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
                .focusEffectDisabled()
                .hoverEffectDisabled()
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityLabel(loc.localized("accessibility.clearRecentSearches"))
            }
            .frame(maxWidth: recentSearchesMaxWidth)
        }
        .padding(.horizontal, gridPadding)
    }

    private func recentSearchChip(_ term: String) -> some View {
        Button {
            viewModel.searchText = term
        } label: {
            HStack(spacing: CinemaSpacing.spacing1) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: CinemaScale.pt(12)))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                Text(term)
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
            }
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing2)
            .background(CinemaColor.surfaceContainerHigh)
            .clipShape(Capsule())
        }
        #if os(tvOS)
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(String(format: loc.localized("accessibility.searchAgainFor"), term))
    }

    private var recentSearchesMaxWidth: CGFloat {
        #if os(tvOS)
        800
        #else
        420
        #endif
    }

    // MARK: - Surprise Me

    private var surpriseMePills: some View {
        VStack(spacing: CinemaSpacing.spacing2) {
            Text(loc.localized("search.surpriseMePrompt"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)

            // Side by side when both fit, stacked otherwise: the German labels
            // are single words (« Überraschungsfilm ») and the pair needs ≈ 440 pt,
            // wider than any iPhone — squeezed, each broke mid-word over two
            // lines (recette 2026-10-02).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CinemaSpacing.spacing3) { surprisePillPair }
                VStack(spacing: CinemaSpacing.spacing3) { surprisePillPair }
            }
        }
        .padding(.top, CinemaSpacing.spacing4)
    }

    @ViewBuilder
    private var surprisePillPair: some View {
        surprisePill(
            label: loc.localized("search.surprise.movie"),
            icon: "film.fill",
            isLoading: isPickingSurpriseMovie
        ) {
            await performSurprise(type: .movie)
        }
        surprisePill(
            label: loc.localized("search.surprise.series"),
            icon: "tv.fill",
            isLoading: isPickingSurpriseSeries
        ) {
            await performSurprise(type: .series)
        }
    }

    @ViewBuilder
    private func surprisePill(label: String, icon: String, isLoading: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            HStack(spacing: CinemaSpacing.spacing2) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: surpriseIconSize, weight: .semibold))
                }
                Text(label)
                    .font(.system(size: surpriseLabelSize, weight: .semibold))
            }
            // Accent CTA: saturated `accentContainer` + its contrast-checked
            // label, like every other accent CTA (`CinemaButton(style: .accent)`).
            .foregroundStyle(themeManager.onAccentContainer)
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .background(themeManager.accentContainer)
            .clipShape(Capsule())
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .accent))
        #else
        .buttonStyle(.plain)
        #endif
        .disabled(isLoading)
        .accessibilityLabel(label)
    }

    private func performSurprise(type: BaseItemKind) async {
        if type == .movie { isPickingSurpriseMovie = true }
        else { isPickingSurpriseSeries = true }
        defer {
            if type == .movie { isPickingSurpriseMovie = false }
            else { isPickingSurpriseSeries = false }
        }

        let item: BaseItemDto?
        switch type {
        case .movie:  item = await viewModel.fetchRandomMovie(using: appState)
        case .series: item = await viewModel.fetchRandomSeries(using: appState)
        default:      item = nil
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

    private var surpriseIconSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(24)
        #else
        16
        #endif
    }

    private var surpriseLabelSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(22)
        #else
        15
        #endif
    }

    // MARK: - Sizing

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

    private var searchFontSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(24)
        #else
        CinemaScale.pt(17)
        #endif
    }

    private var searchIconSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(22)
        #else
        CinemaScale.pt(17)
        #endif
    }
}

// MARK: - Clear button routing (tvOS only)

#if os(tvOS)
/// Where Right from the search field and Left from its ✕ go on tvOS.
///
/// The focus engine never finds the ✕ on its own (measured 2026-12-12, Apple
/// TV simulator): inside the page's `ScrollView`, SwiftUI reports its focus
/// items' frames 80 pt (equal to the horizontal safe-area inset) left of
/// where they are drawn, while the field is a real `UITextField` whose frame
/// is exact — so to UIKit the ✕ sits INSIDE the field's span and is never
/// « to the right ». With a 100 pt gap before the ✕ (the field ending
/// ~112 pt earlier) it was reached. The move is therefore routed by hand,
/// only between these two and only with a query.
enum SearchClearButtonRoute: Equatable {
    case clearButton
    case field

    static func target(_ direction: MoveCommandDirection,
                       fromClearButton: Bool,
                       hasQuery: Bool) -> Self? {
        guard hasQuery else { return nil }
        switch direction {
        case .right where !fromClearButton: return .clearButton
        case .left where fromClearButton: return .field
        default: return nil
        }
    }
}
#endif

// MARK: - Voice Search Button (iOS only)

#if os(iOS)
/// Microphone pill with a pulsing accent ring while listening. Owns its own
/// pulsing state so the parent doesn't need to track animation flags.
private struct VoiceSearchButton: View {
    let isListening: Bool
    let iconSize: CGFloat
    let onTap: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.motionEffectsEnabled) private var motionEffects
    @State private var isPulsing = false

    var body: some View {
        Button(action: onTap) {
            ZStack {
                if isListening {
                    Circle()
                        .fill(themeManager.accent.opacity(0.25))
                        .frame(width: isPulsing ? 36 : 28, height: isPulsing ? 36 : 28)
                        .animation(
                            motionEffects
                                ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true)
                                : nil,
                            value: isPulsing
                        )
                }

                Image(systemName: "mic.fill")
                    .font(.system(size: iconSize))
                    .foregroundStyle(isListening ? themeManager.accent : CinemaColor.onSurfaceVariant)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isListening
            ? loc.localized("accessibility.stopVoiceSearch")
            : loc.localized("accessibility.voiceSearch"))
        .onChange(of: isListening) { _, newValue in
            isPulsing = newValue
        }
    }
}
#endif

// MARK: - Results Grid

/// LazyVGrid of search results. Kept as a standalone `View` so SwiftUI's
/// diff can skip re-rendering the grid when parent state (surprise-me flags,
/// pulsing, etc.) changes but the results array itself hasn't.
/// Equatable so a keystroke that leaves the result set unchanged doesn't rebuild
/// every visible card.
///
/// Without this, the `onGoToSeries` closure below made both this view and
/// `SearchResultCard` permanently un-skippable: SwiftUI treats a function-typed
/// stored property as unconditionally unequal, so "same value ⇒ skip `body`"
/// could never fire again. `SearchScreen.body` re-evaluates on every keystroke
/// (it reads `searchText`), which meant every visible card re-ran its body — a
/// poster URL build plus, before the menu was split into its own views, an
/// entire context-menu tree. The `==` ignores the closure, exactly as
/// `MediaDetailSimilarSection` and `PlayActionButtonsSection` do.
private struct SearchResultsGrid: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // SwiftUI diffs on the main actor — `assumeIsolated` lets us read the
        // non-Sendable `BaseItemDto` payload here (escape hatch #4).
        MainActor.assumeIsolated {
            guard lhs.columns.count == rhs.columns.count,
                  lhs.gridPadding == rhs.gridPadding,
                  lhs.gridSpacing == rhs.gridSpacing,
                  lhs.headerTitle == rhs.headerTitle,
                  lhs.peopleTitle == rhs.peopleTitle,
                  // The Seerr part: every stored value joins, or the section
                  // never re-renders behind `.equatable()`.
                  lhs.noResultsTitle == rhs.noResultsTitle,
                  lhs.seerrSection == rhs.seerrSection,
                  lhs.missingTitle == rhs.missingTitle,
                  lhs.missingCardWidth == rhs.missingCardWidth,
                  lhs.showsSeerrPrompt == rhs.showsSeerrPrompt,
                  lhs.isSigningInToSeerr == rhs.isSigningInToSeerr,
                  lhs.results.count == rhs.results.count,
                  lhs.chipsKey == rhs.chipsKey,
                  lhs.people.count == rhs.people.count else { return false }
            // Must be at least as fine-grained as `SearchResultCard.==`. The grid
            // is the OUTER `.equatable()`: if it compares equal its body is
            // skipped, the cards are never re-created, and the card's own `==` is
            // never consulted — so a results array differing only in userData
            // would leave every card holding a stale DTO, and its context menu
            // offering "mark as watched" on an already-watched item.
            for (a, b) in zip(lhs.results, rhs.results) {
                if a.id != b.id || a.name != b.name
                    || a.primaryImageTagValue != b.primaryImageTagValue
                    || a.userData?.isPlayed != b.userData?.isPlayed
                    || a.userData?.isFavorite != b.userData?.isFavorite { return false }
            }
            for (a, b) in zip(lhs.people, rhs.people) {
                if a.id != b.id || a.name != b.name { return false }
            }
            return true
        }
    }

    let results: [BaseItemDto]
    /// Person matches. Empty ⇒ no row at all: an orphan "People" heading over
    /// nothing is a visual bug, and most searches target a title.
    let people: [BaseItemDto]
    let imageBuilder: ImageURLBuilder
    let columns: [GridItem]
    let gridPadding: CGFloat
    let gridSpacing: CGFloat
    let headerTitle: String
    let peopleTitle: String
    /// « Aucun résultat » drawn at the top when nothing matched and a Seerr
    /// part follows (`nil` otherwise — the screen's own empty state applies).
    let noResultsTitle: String?
    /// Already gated by the screen (`.hidden` where Seerr does not apply).
    let seerrSection: MissingSection<SeerrMissingTitle>
    let missingTitle: String
    let missingCardWidth: CGFloat
    /// The invitation to sign in to Seerr, in place of the section.
    let showsSeerrPrompt: Bool
    let isSigningInToSeerr: Bool
    /// Passed down to `SearchResultCard`, which invokes it to bubble the
    /// event up to `SearchScreen`'s screen-level destination — see the
    /// "Go to series" state above.
    let onGoToSeries: (String) -> Void
    let onRequest: (SeerrMissingTitle) -> Void
    let onSeerrSignIn: () -> Void
    let onSeerrLater: () -> Void
    /// The scope chips, first in the ScrollView so they scroll with the large
    /// title (iOS); `chipsKey` is what `==` compares for them.
    let chipsKey: String
    let chips: AnyView

    var body: some View {
        ScrollView {
            // A plain VStack: it holds a handful of children, and a lazy stack
            // around the lazy grid and rows is what blanked a tab for good
            // (root CLAUDE.md, lazy-container RULE).
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                chips
                // Compact (owner 2026-11-21, variant B): the full-size empty
                // state pushed the titles to request below the fold — and said
                // the opposite of them. A 64 pt illustration, tight margins.
                if let noResultsTitle {
                    VStack(spacing: CinemaSpacing.spacing2) {
                        CinemaIllustrationView(kind: .noResults, baseSize: 64)
                        Text(noResultsTitle)
                            .font(CinemaFont.dynamicHeadline(.small))
                            .foregroundStyle(CinemaColor.onSurface)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, CinemaSpacing.spacing2)
                }

                // Inside the grid's own ScrollView, so the row scrolls away with
                // the results instead of staying pinned above them.
                if !people.isEmpty {
                    SearchPersonRow(
                        people: people,
                        imageBuilder: imageBuilder,
                        title: peopleTitle,
                        horizontalPadding: gridPadding
                    )
                }

                // Symmetrical to the person row: a person-only match must not
                // leave a "Top matches" heading standing over an empty grid.
                if !results.isEmpty {
                    Text(headerTitle)
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .padding(.horizontal, gridPadding)
                        .accessibilityAddTraits(.isHeader)

                    LazyVGrid(columns: columns, spacing: gridSpacing) {
                        ForEach(results, id: \.id) { item in
                            SearchResultCard(item: item, imageBuilder: imageBuilder, onGoToSeries: onGoToSeries)
                                .equatable()
                        }
                    }
                    .padding(.horizontal, gridPadding)
                }

                // AFTER everything the library owns, never above it: nothing
                // already on screen moves when Seerr answers.
                if showsSeerrPrompt {
                    SeerrSearchPromptCard(
                        isSigningIn: isSigningInToSeerr, onSignIn: onSeerrSignIn, onLater: onSeerrLater)
                        .padding(.horizontal, gridPadding)
                        .padding(.top, CinemaSpacing.spacing2)
                } else {
                    MissingTitlesRow(
                        title: missingTitle, count: nil, section: seerrSection,
                        headerAction: nil, cardWidth: missingCardWidth
                    ) { missing in
                        MissingTitleButton(missing: missing, onRequest: onRequest)
                    }
                    .padding(.top, CinemaSpacing.spacing2)
                }

                Spacer(minLength: 80)
            }
        }
    }
}

/// « Il te manque un titre ? » — the one browse place allowed to name Seerr
/// (spec, Naming Seerr). tvOS: the two buttons are one focus row.
private struct SeerrSearchPromptCard: View {
    let isSigningIn: Bool
    let onSignIn: () -> Void
    let onLater: () -> Void

    @Environment(LocalizationManager.self) private var loc
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(loc.localized("seerr.searchPrompt.title"))
                .font(CinemaFont.headline(.small))
                .foregroundStyle(CinemaColor.onSurface)
                .accessibilityAddTraits(.isHeader)
            Text(loc.localized("seerr.searchPrompt.body"))
                .font(CinemaFont.dynamicBody)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: CinemaSpacing.spacing3) {
                CinemaButton(title: loc.localized("seerr.settings.signIn"), style: .accent, isLoading: isSigningIn) {
                    onSignIn()
                }
                .disabled(isSigningIn)
                CinemaButton(title: loc.localized("seerr.searchPrompt.later"), style: .ghost) {
                    onLater()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            #if os(tvOS)
            .focusSection()
            #endif
        }
        .padding(CinemaSpacing.spacing4)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .glassPanel()
    }

    /// The prose measure: capped on a wide iPad and on tvOS, the full
    /// column on an iPhone.
    private var maxWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.readingMaxWidth
        #else
        AdaptiveLayout.readingMaxWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass)) ?? .infinity
        #endif
    }
}

/// Horizontal row of person matches, above the poster grid.
///
/// Hand-rolled rather than reusing `ContentRow`, historically because that
/// component hardcoded `spacing6` horizontal padding while this screen's grid
/// uses `gridPadding`, so the row sat visibly out of line with the posters
/// underneath it. `ContentRow` now takes the tvOS page margin itself, so the
/// two agree — this stays hand-rolled only because it takes its padding as a
/// parameter and needs no header affordances.
private struct SearchPersonRow: View {
    let people: [BaseItemDto]
    let imageBuilder: ImageURLBuilder
    let title: String
    let horizontalPadding: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            // Matches the grid's own "Top matches" heading, not ContentRow's
            // larger one — the two sit in the same visual context.
            Text(title)
                .font(CinemaFont.label(.large))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .padding(.horizontal, horizontalPadding)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                    ForEach(people, id: \.id) { person in
                        personLink(person)
                    }
                }
                .padding(.horizontal, horizontalPadding)
                #if os(tvOS)
                .padding(.vertical, CinemaSpacing.spacing2)
                #endif
            }
            // The focused portrait scales to 1.06 on tvOS — without this the
            // edge card is clipped by the scroll view's bounds.
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
        }
    }

    @ViewBuilder
    private func personLink(_ person: BaseItemDto) -> some View {
        if let id = person.id {
            // Plain `NavigationLink` (not `navigationDestination(item:)`) — a
            // lazy stack silently ignores the modifier form.
            NavigationLink {
                PersonDetailScreen(personId: id, personName: person.name ?? "")
            } label: {
                CastCircle(
                    name: person.name ?? "",
                    imageURL: imageBuilder.imageURL(
                        itemId: id, imageType: .primary, maxWidth: 200,
                        tag: person.primaryImageTagValue
                    )
                )
            }
            #if os(tvOS)
            .buttonStyle(CinemaTVCardButtonStyle())
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(person.name ?? "")
        }
    }
}

/// Equatable for the same reason as `SearchResultsGrid` — see the note there.
private struct SearchResultCard: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.item.id == rhs.item.id
                && lhs.item.name == rhs.item.name
                && lhs.item.type == rhs.item.type
                && lhs.item.productionYear == rhs.item.productionYear
                && lhs.item.primaryImageTagValue == rhs.item.primaryImageTagValue
                && lhs.item.userData?.isPlayed == rhs.item.userData?.isPlayed
                && lhs.item.userData?.isFavorite == rhs.item.userData?.isFavorite
        }
    }

    let item: BaseItemDto
    let imageBuilder: ImageURLBuilder
    /// Passed down from `SearchResultsGrid`; invoked here to bubble the
    /// event up to `SearchScreen` — see `mediaCardContextMenu`'s
    /// "Go to series" contract.
    let onGoToSeries: (String) -> Void

    /// Published by `SearchScreen` on the grid — see `CardZoom`.
    @Environment(\.cardZoomScope) private var zoomScope
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        let subtitle = Self.subtitle(for: item, loc: loc)
        let zoom = zoomScope?.zoom(for: item.id)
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
                imageURL: item.id.map {
                    imageBuilder.imageURL(itemId: $0, imageType: .primary, maxWidth: 300, tag: item.primaryImageTagValue)
                },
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
        .accessibilityLabel(
            [item.name, subtitle.isEmpty ? nil : subtitle]
                .compactMap { $0 }
                .joined(separator: ", ")
        )
        .mediaCardStatusAccessibility(status)
        // Long-press / long-press-select watched + favorite actions, on the
        // NavigationLink (the focusable button) not its label — see
        // `mediaCardContextMenu`.
        .mediaCardContextMenu(
            item: item,
            artwork: .poster,
            onGoToSeries: onGoToSeries
        )
    }

    private static func subtitle(for item: BaseItemDto, loc: LocalizationManager) -> String {
        var parts: [String] = []
        if let year = item.productionYear { parts.append(String(year)) }
        if item.type == .episode, let seriesName = item.seriesName {
            parts.append(seriesName)
        } else if let type = item.type, let kind = loc.itemKind(type) {
            parts.append(kind)
        }
        return parts.joined(separator: " · ")
    }
}
