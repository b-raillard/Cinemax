import SwiftUI
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "WatchedHistory")

/// Most-recently-watched movies and episodes, newest first. Mirrors the
/// `FavoritesViewModel` load pattern (paginated, 40/page via `PaginatedLoader`)
/// but filters on `.isPlayed` and sorts by `.datePlayed` descending. Only leaf
/// items carry a real play timestamp, so the query includes movies + episodes
/// (a series is "played" only once fully watched, which would surface it out
/// of order).
@MainActor @Observable
final class WatchedHistoryViewModel {
    let loader = PaginatedLoader<BaseItemDto>(pageSize: 40, identity: { $0.id })
    var isLoading = true
    /// True when the last fetch threw — drives the error state instead of the
    /// (misleading) empty state.
    var loadFailed = false

    private var hasLoaded = false
    @ObservationIgnored private var loads = ContentLoads()

    func loadInitial(using appState: AppState) async {
        guard !hasLoaded else { return }
        await load(using: appState)
    }

    /// Full reload from page 0 — pull-to-refresh and every catalogue /
    /// userData notification. The list stays until the first page answers.
    func load(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        hasLoaded = true
        isLoading = true
        let pass = loads.begin(ContentScope(appState))
        if pass.replacesAnother { loader.reset() }
        await loader.reload(keepsOn: {
            self.loads.verdict(of: pass, failure: $0, now: ContentScope(appState)) == .keep
        }, fetch: { startIndex in
            try await self.page(using: appState, userId: userId, startIndex: startIndex, limit: self.loader.pageSize)
        })
        switch loads.verdict(of: pass, now: ContentScope(appState)) {
        case .drop: return
        case .clear:
            loader.reset()
            hasLoaded = false
        case .show, .keep, .fail: break
        }
        isLoading = false
    }

    /// Pagination continuation — called from the grid's `.onAppear` trigger,
    /// half a page before the last card.
    func loadMore(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        await fetchNextPage(using: appState, userId: userId)
    }

    /// Notification-driven refresh — re-pulls the span already on screen instead
    /// of collapsing to page 0. The cards in this grid carry a context menu whose
    /// watched / favorite toggles raise the very notifications this answers, so a
    /// `load()` here yanked the user back to the top of their own list. Falls
    /// back to a full load when nothing has been paged in yet.
    func refresh(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        guard !loader.items.isEmpty else {
            await load(using: appState)
            return
        }
        await loader.refreshLoadedSpan { startIndex, limit in
            try await self.page(using: appState, userId: userId, startIndex: startIndex, limit: limit)
        }
    }

    private func fetchNextPage(using appState: AppState, userId: String) async {
        await loader.loadMore { startIndex in
            try await self.page(using: appState, userId: userId, startIndex: startIndex, limit: self.loader.pageSize)
        }
    }

    /// The one query, shared by pagination and by `refresh` so the two can never
    /// disagree on sort/filter.
    private func page(
        using appState: AppState, userId: String, startIndex: Int, limit: Int
    ) async throws -> (items: [BaseItemDto], total: Int) {
        do {
            let result = try await appState.apiClient.getItems(
                userId: userId,
                includeItemTypes: [.movie, .episode],
                sortBy: [.datePlayed],
                sortOrder: [.descending],
                filters: [.isPlayed],
                limit: limit,
                startIndex: startIndex,
                // Count once, on the first page — see `PaginatedLoader.loadMore`.
                enableTotalRecordCount: startIndex == 0,
                fieldSet: .card
            )
            self.loadFailed = false
            return (items: result.items, total: result.totalCount)
        } catch {
            logger.warning("Watched history load failed: \(error.localizedDescription, privacy: .public)")
            self.loadFailed = true
            throw error
        }
    }
}

/// Watched-history grid. Presented as a `.sheet` on iOS and a `.fullScreenCover`
/// on tvOS (tvOS `.sheet` renders a cramped modal) — the same platform-branched
/// chrome as `PrivacySecurityScreen`: iOS `NavigationStack` + toolbar Done,
/// tvOS custom header with an accent Done button and `.focusSection()` so
/// up-presses from the grid reach it. The header's Done button guarantees a
/// focusable in the loading / empty / error states too.
struct WatchedHistoryScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.dismiss) private var dismiss
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var viewModel = WatchedHistoryViewModel()
    @State private var prefetcher = PosterPrefetcher()
    /// "Go to series" target raised from a history card's context menu. State
    /// lives here and the destination is hoisted to the body, inside this
    /// screen's own `NavigationStack` but outside the results `LazyVGrid`,
    /// where the cards that fire it live.
    @State private var seriesDestination: SeriesDestination?
    /// Card → fiche zoom (iOS), inside this screen's own `NavigationStack` —
    /// see `CardZoom`.
    @Namespace private var zoomNamespace

    var body: some View {
        NavigationStack {
            Group {
                #if os(tvOS)
                tvOSChrome
                #else
                iOSChrome
                #endif
            }
            .seriesDestinationHost($seriesDestination)
        }
        .task {
            await viewModel.loadInitial(using: appState)
        }
        // Each page that lands (initial or paginated) gets its posters warmed;
        // the count is a cheap Equatable proxy for "a page was appended" —
        // mirrors `MediaLibraryScreen`'s filtered-grid prefetch.
        .onChange(of: viewModel.loader.items.count) {
            prefetchPosters()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { _ in
            Task {
                prefetcher.reset()
                await viewModel.load(using: appState)
            }
        }
        // A per-item watched toggle (tier-2) — refresh immediately so an un-watch
        // drops the item from history while this grid is on screen. Refreshes the
        // span already paged in rather than collapsing to page 0: the toggle
        // usually comes from a card in this very grid.
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxItemUserDataChanged)) { _ in
            Task { await viewModel.refresh(using: appState) }
        }
    }

    // MARK: - Chrome

    #if !os(tvOS)
    private var iOSChrome: some View {
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()
            content
        }
        .navigationTitle(loc.localized("settings.watchedHistory"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(loc.localized("action.done")) { dismiss() }
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
        }
    }
    #endif

    #if os(tvOS)
    private var tvOSChrome: some View {
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()

            VStack(spacing: 0) {
                tvHeader
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .tvCoverColorScheme()
        .onExitCommand { dismiss() }
    }

    private var tvHeader: some View {
        HStack(alignment: .center) {
            Text(loc.localized("settings.watchedHistory"))
                .font(CinemaFont.headline(.large))
                .foregroundStyle(CinemaColor.onSurface)

            Spacer(minLength: CinemaSpacing.spacing6)

            CinemaButton(
                title: loc.localized("action.done"),
                style: .accent
            ) {
                dismiss()
            }
            .frame(width: CinemaTVLayout.ctaWidth)
        }
        // The page margin: the title stands on the grid's first column.
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.top, CinemaSpacing.spacing8)
        .padding(.bottom, CinemaSpacing.spacing5)
        // Without this, up-presses from the first grid row never reach the Done
        // button (separate container — same rule as the Home/Library hero).
        .focusSection()
    }
    #endif

    // MARK: - Content

    private var content: some View {
        states.serverAbsenceSign(hasContent: !viewModel.loader.items.isEmpty)
    }

    @ViewBuilder
    private var states: some View {
        if viewModel.isLoading && viewModel.loader.items.isEmpty {
            LoadingStateView()
        } else if viewModel.loadFailed && viewModel.loader.items.isEmpty {
            ErrorStateView(message: loc.localized("error.generic"), retryTitle: loc.localized("action.retry")) {
                Task { await viewModel.load(using: appState) }
            }
        } else if viewModel.loader.items.isEmpty {
            EmptyStateView(
                systemImage: "clock.arrow.circlepath",
                title: loc.localized("watchedHistory.empty.title"),
                subtitle: loc.localized("watchedHistory.empty.subtitle")
            )
        } else {
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: gridSpacing) {
                ForEach(viewModel.loader.items, id: \.id) { item in
                    historyCard(item)
                        .onAppear { maybeLoadMore(triggerId: item.id) }
                }
            }
            .padding(.horizontal, gridPadding)
            .padding(.top, CinemaSpacing.spacing3)

            if viewModel.loader.isLoadingMore {
                paginationFooter
            }

            Spacer(minLength: 80)
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
        #if os(iOS)
        .refreshable { await viewModel.load(using: appState) }
        #endif
    }

    /// Footer row under the grid while paginating additional pages — keeps
    /// visual continuity instead of centering a mid-screen spinner. Mirrors
    /// `MovieLibraryScreen.filteredPaginationFooter`.
    private var paginationFooter: some View {
        ProgressView()
            .tint(CinemaColor.onSurfaceVariant)
            .frame(maxWidth: .infinity)
            .padding(.vertical, CinemaSpacing.spacing6)
    }

    /// Guards pagination against SwiftUI calling `.onAppear` multiple times for
    /// the same card. Mirrors `MovieLibraryScreen.maybeLoadMore`.
    private func maybeLoadMore(triggerId: String?) {
        let loader = viewModel.loader
        // Half a page before the end, not on the last card — see
        // `PaginatedLoader.shouldLoadMore(onAppearOf:)`. It also checks
        // `isLoadingMore` / `hasLoadedAll`, so redundant onAppears stay free.
        guard loader.shouldLoadMore(onAppearOf: triggerId) else { return }
        Task { await viewModel.loadMore(using: appState) }
    }

    @ViewBuilder
    private func historyCard(_ item: BaseItemDto) -> some View {
        // Same text as Home: an episode is « Série » over « S01:E02 - Titre »
        // (the Reprendre / À suivre rails, through the shared `episodeLabel`),
        // anything else « 2026 · Film » (Home's poster rails). The series' name
        // used to lead the subtitle too, under a title that already said it,
        // and pushed the episode number out of the line.
        let isEpisode = item.type == .episode
        let subtitle: String = {
            if isEpisode { return item.episodeLabel ?? "" }
            var parts: [String] = []
            if let year = item.productionYear { parts.append(String(year)) }
            if let type = item.type, let kind = loc.itemKind(type) { parts.append(kind) }
            return parts.joined(separator: " · ")
        }()
        let cardTitle = isEpisode
            ? (item.seriesName ?? item.name ?? "")
            : (item.name ?? "")
        let zoom = CardZoom(zoomNamespace, surface: "watchedHistory", itemId: item.id)

        NavigationLink {
            DeferredView {
                if let id = item.id {
                    MediaDetailScreen(itemId: id, itemType: item.type ?? .movie)
                }
            }
            .cardZoomDestination(zoom)
        } label: {
            PosterCard(
                title: cardTitle,
                imageURL: posterURL(for: item),
                subtitle: subtitle,
                zoomSource: zoom
            )
        }
        .opensOnServer()
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(isEpisode
            ? item.spokenCardLabel(localize: { loc.localized($0) })
            : [cardTitle, subtitle.isEmpty ? nil : subtitle].compactMap { $0 }.joined(separator: ", "))
        // Long-press / long-press-select: un-watch removes the item here (the
        // screen reloads off `.cinemaxShouldRefreshCatalogue`), favorite too.
        .mediaCardContextMenu(
            item: item,
            artwork: .posterURL(posterURL(for: item)),
            onGoToSeries: { seriesDestination = SeriesDestination(id: $0) }
        )
    }

    private func prefetchPosters() {
        prefetcher.prefetch(viewModel.loader.items.map(posterURL(for:)))
    }

    /// An episode shows its SERIES' poster: its own primary image is a 16:9
    /// still, cropped into the 2:3 slot. One builder for the card and the
    /// prefetch, so both ask for the byte-identical URL.
    private func posterURL(for item: BaseItemDto) -> URL? {
        if item.type == .episode, let seriesId = item.seriesID, let tag = item.seriesPrimaryImageTag {
            return appState.imageBuilder.posterURL(itemId: seriesId, tag: tag)
        }
        return item.id.map { appState.imageBuilder.posterURL(itemId: $0, tag: item.primaryImageTagValue) }
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        CinemaTVLayout.posterGridColumns
        #else
        AdaptiveLayout.posterGridColumns(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var gridSpacing: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.gridGutter
        #else
        20
        #endif
    }

    private var gridPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }
}
