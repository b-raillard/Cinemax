import SwiftUI
import CinemaxKit

// MARK: - Filter

/// Which channels « Toutes les chaînes » lists. Display only: the zapping of
/// every row still walks the WHOLE list (the one channel order, `docs/rules/live-tv.md`).
enum LiveChannelListFilter: Equatable, Sendable {
    case all
    case favourites

    /// The channels to list, in the list's own order (never re-sorted).
    func apply(_ channels: [LiveChannel]) -> [LiveChannel] {
        apply(channels, isFavorite: \.isFavorite)
    }

    /// Same, judged on the flag the screen SHOWS (`LiveFavouriteToggle`):
    /// under « Favoris » a row un-starred on screen leaves at once.
    func apply(_ channels: [LiveChannel], isFavorite: (LiveChannel) -> Bool) -> [LiveChannel] {
        switch self {
        case .all: channels
        case .favourites: channels.filter(isFavorite)
        }
    }

    /// The screen's title follows the filter (the « Favoris » chip flips
    /// both): « Toutes les chaînes » / « Chaînes favorites ».
    var titleKey: String {
        switch self {
        case .all: "liveTv.allChannels"
        case .favourites: "settings.liveTv.favourites"
        }
    }
}

/// The chip's filter, and whether a search widened it (owner, 12/12): typing
/// from « Favoris » widens the list to EVERY channel — Réglages opens on the
/// favourites, and the search is how a channel to star is found — and
/// emptying the search (clear, Cancel) puts « Favoris » back, unless the user
/// touched the chip in between (then the chip's choice stands). Pure.
struct LiveChannelListFilterState: Equatable {
    private(set) var filter: LiveChannelListFilter
    /// The search turned « Favoris » into « Toutes » and nothing else has
    /// changed the filter since.
    private(set) var widenedBySearch = false

    init(_ filter: LiveChannelListFilter) {
        self.filter = filter
    }

    mutating func queryChanged(from old: String, to new: String) {
        let wasSearching = LiveChannelSearch.normalizedQuery(old) != nil
        let isSearching = LiveChannelSearch.normalizedQuery(new) != nil
        if !wasSearching, isSearching, filter == .favourites {
            filter = .all
            widenedBySearch = true
        } else if wasSearching, !isSearching, widenedBySearch {
            filter = .favourites
            widenedBySearch = false
        }
    }

    /// The « Favoris » chip: flips the filter; the user's choice from now on.
    mutating func chipTapped() {
        filter = filter == .favourites ? .all : .favourites
        widenedBySearch = false
    }
}

// MARK: - Frozen order

/// The order « Toutes les chaînes » SHOWS while it is on screen (owner,
/// 2026-11-29): a star does not move its row — the server's favourites-first
/// order moved the row under the finger, and a second tap at the same spot
/// starred the channel that slid into it. The rows keep the order frozen at
/// the screen's appearance (or at a pull-to-refresh, an explicit gesture);
/// a channel new to the list goes after them, one gone from it leaves.
/// Display only: the store's list, the page and the zapping keep the ONE
/// channel order. Pure.
enum LiveChannelListOrder {
    /// `frozen`: the ids shown, in order (empty = adopt `fresh`'s order).
    /// `fresh`: the store's list, ids unique. Each row carries the FRESH data.
    static func displayed(frozen: [String], fresh: [LiveChannel]) -> [LiveChannel] {
        guard !frozen.isEmpty else { return fresh }
        var byId: [String: LiveChannel] = [:]
        for channel in fresh where byId[channel.id] == nil { byId[channel.id] = channel }
        let known = Set(frozen)
        return frozen.compactMap { byId[$0] } + fresh.filter { !known.contains($0.id) }
    }
}

// MARK: - Number column

/// The width of « Toutes les chaînes »' number column (recette 16/12,
/// IPH3-3: a minimum width alone let « 100 » push its logo and name past the
/// rows of « 99 »). The column is as wide as the widest of these shapes —
/// each number of the list with its digits as « 0 », drawn hidden in the
/// number's own font, so it follows Dynamic Type, counts « 5.1 » and « 100 »
/// alike, and a short list keeps a short column. Pure.
enum LiveChannelNumberColumn {
    static func shapes(of numbers: [String?]) -> [String] {
        var seen: Set<String> = []
        var shapes: [String] = []
        for number in numbers {
            guard let trimmed = number?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { continue }
            let shape = String(trimmed.map { $0.isWholeNumber ? "0" : $0 })
            if seen.insert(shape).inserted { shapes.append(shape) }
        }
        return shapes
    }
}

// MARK: - Screen

/// « Toutes les chaînes »: every channel of the one order, one row each —
/// number, logo (or initials), name, the programme on now with its progress —
/// playing its channel with the zapping of the WHOLE list, and a star beside
/// it. A « Favoris » chip narrows the list to the starred channels and back,
/// whatever filter the screen opened on (Réglages opens it on `.favourites`,
/// plan Task 9).
///
/// The row's play area is a `PlayLink`; the star is its SIBLING, never inside
/// it (a button in a button: the play area would swallow the star). The rows
/// sit in a `LazyVStack` inside a plain `VStack`: no grid is nested, and the
/// iOS `PlayLink` is a `NavigationLink` with an inline destination, not a
/// `navigationDestination`.
///
/// `.tvPushedScreen()` is NOT applied here: the push site carries it
/// (`LiveTvDestinationView`), so a host that does not push this screen does
/// not register it as a pushed one.
///
/// tvOS, `onDone` set (Réglages' favourites cover): the screen draws the cover
/// chrome itself — its title (following the filter) and an accent Done in a
/// `.focusSection()` header, in EVERY state, the in-scroll title left out.
///
/// A thin shell: the store comes from the environment; its `favourites` is
/// the ONE owner of the stars' pending state, shared with every other surface.
struct LiveChannelListScreen: View {
    @Environment(LiveTvStore.self) private var store

    private let filter: LiveChannelListFilter
    private let starsEditable: Bool
    private let onDone: (() -> Void)?

    init(filter: LiveChannelListFilter = .all, starsEditable: Bool = true, onDone: (() -> Void)? = nil) {
        self.filter = filter
        self.starsEditable = starsEditable
        self.onDone = onDone
    }

    var body: some View {
        LiveChannelListContent(store: store, initialFilter: filter, starsEditable: starsEditable, onDone: onDone)
    }
}

private struct LiveChannelListContent: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    @Environment(ToastCenter.self) private var toasts
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    let store: LiveTvStore
    let starsEditable: Bool
    /// tvOS cover chrome (see `LiveChannelListScreen`); `nil` everywhere else.
    let onDone: (() -> Void)?

    @State private var filterState: LiveChannelListFilterState
    /// The clock the rows are built against, moved after every re-read, so
    /// a programme that ended leaves its row (`LivePlaybackPolicy.programmeTitle`).
    @State private var now = Date()
    /// The first read of this appearance has answered (success or not).
    @State private var firstReadDone = false
    /// The ids in the order shown (`LiveChannelListOrder`), frozen at the
    /// appearance and at a pull-to-refresh.
    @State private var frozenOrder: [String] = []
    /// « Programme de la chaîne » raised from a row's menu — hoisted here,
    /// outside the lazy rows (SwiftUI ignores a destination inside them).
    @State private var schedule: LiveTvDestination?
    /// The search typed (`LiveChannelSearch`): name, number, programme on now.
    @State private var query = ""
    /// The channels' words folded once per list / clock change.
    @State private var searchIndex = LiveChannelSearchIndex()
    #if os(tvOS)
    /// The field is `.disabled` until focus has landed elsewhere on the screen
    /// once, so the screen keeps opening on the chip / the first row / Done
    /// (the top-leading pick, DesignSystem focus RULE); disarmed again when
    /// focus enters the tab bar, whose Down re-runs that pick.
    @State private var searchFieldArmed = false
    #endif

    private var filter: LiveChannelListFilter { filterState.filter }

    /// The ONE owner of the stars' pending state (the store's).
    private var favourites: LiveFavouriteToggle { store.favourites }

    init(store: LiveTvStore, initialFilter: LiveChannelListFilter, starsEditable: Bool, onDone: (() -> Void)?) {
        self.store = store
        self.starsEditable = starsEditable
        self.onDone = onDone
        _filterState = State(initialValue: LiveChannelListFilterState(initialFilter))
    }

    var body: some View {
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()
            content.serverAbsenceSign(hasContent: !store.channels.isEmpty) { await reload() }
        }
        #if os(iOS)
        .navigationTitle(loc.localized(filter.titleKey))
        .navigationBarTitleDisplayMode(.inline)
        #else
        // An inset, not a row above: the backdrop ignores the safe area, so
        // it runs under the header too.
        .safeAreaInset(edge: .top, spacing: 0) {
            if let onDone { coverHeader(onDone) }
        }
        #endif
        .navigationDestination(item: $schedule) { destination in
            LiveTvDestinationView(destination: destination)
        }
        .task { await keepFresh() }
        .onAppear { adoptServerOrder() }
        .onChange(of: query) { old, new in filterState.queryChanged(from: old, to: new) }
        .onChange(of: store.channels, initial: true) { rebuildSearchIndex() }
        .onChange(of: now) { rebuildSearchIndex() }
        // The field goes with the list: no search left behind it.
        .onChange(of: store.channels.isEmpty) { _, isEmpty in
            if isEmpty { query = "" }
        }
        #if os(tvOS)
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
            switch TVTopBarFocus.isInTopBar(note) {
            case true?: searchFieldArmed = false
            case false?: searchFieldArmed = true
            case nil: break
            }
        }
        .onDisappear { searchFieldArmed = false }
        #endif
        .onChange(of: store.channels.map(\.id)) {
            frozenOrder = LiveChannelListOrder.displayed(
                frozen: frozenOrder, fresh: LiveTvChannels.unique(store.channels)).map(\.id)
        }
    }

    #if os(tvOS)
    /// The design-system cover chrome (`WatchedHistoryScreen.tvHeader`): the
    /// title rides in the header, Done guarantees a focusable in every state.
    private func coverHeader(_ onDone: @escaping () -> Void) -> some View {
        HStack(alignment: .center) {
            Text(loc.localized(filter.titleKey))
                .font(CinemaFont.headline(.large))
                .foregroundStyle(CinemaColor.onSurface)
            Spacer(minLength: CinemaSpacing.spacing6)
            CinemaButton(title: loc.localized("action.done"), style: .accent, action: onDone)
                .frame(width: CinemaTVLayout.ctaWidth)
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.top, CinemaSpacing.spacing8)
        .padding(.bottom, CinemaSpacing.spacing5)
        .focusSection()
    }
    #endif

    private func rebuildSearchIndex() {
        searchIndex = LiveChannelSearchIndex(LiveTvChannels.unique(store.channels), now: now)
    }

    /// The ONE channel order (`getLiveTvChannels`: favourites first, then by number) becomes the one shown.
    private func adoptServerOrder() {
        frozenOrder = LiveTvChannels.unique(store.channels).map(\.id)
    }

    // MARK: - States

    @ViewBuilder
    private var content: some View {
        let channels = LiveTvChannels.unique(store.channels)
        if channels.isEmpty {
            if firstReadDone {
                // The store keeps no error of its own (a failed read keeps the
                // last list): the generic message, and a retry.
                ErrorStateView(message: loc.localized("error.generic"),
                               retryTitle: loc.localized("action.retry")) {
                    Task { await reload() }
                }
            } else {
                LoadingStateView()
            }
        } else {
            list(LiveChannelListOrder.displayed(frozen: frozenOrder, fresh: channels), zapOrder: channels)
        }
    }

    // MARK: - List

    /// `shown`: the rows in the frozen display order; `zapOrder`: the store's
    /// list — the zapping walks the WHOLE list in the one channel order,
    /// whatever the filter and the frozen order show.
    private func list(_ shown: [LiveChannel], zapOrder: [LiveChannel]) -> some View {
        let filtered = filter.apply(shown, isFavorite: favourites.isFavorite)
        let matching = searchIndex.matchingIds(query)
        let visible = matching.map { ids in filtered.filter { ids.contains($0.id) } } ?? filtered
        let navigation = LiveChannelNavigation.buildAll(zapOrder)
        let numberShapes = LiveChannelNumberColumn.shapes(of: zapOrder.map(\.number))
        let provider = channelProvider()
        let firstId = visible.first?.id
        return ScrollView {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                #if os(tvOS)
                if onDone == nil {
                    Text(loc.localized(filter.titleKey))
                        .font(CinemaFont.headline(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                }
                // Up from the chip / a row reaches it; never the first focus.
                LiveTvSearchField(query: $query)
                    .disabled(!searchFieldArmed)
                #endif
                header(count: visible.count)
                if visible.isEmpty && LiveChannelSearch.normalizedQuery(query) != nil {
                    EmptyStateView(systemImage: "magnifyingglass",
                                   title: loc.localized("liveTv.search.empty.title"))
                        .frame(maxWidth: .infinity)
                        .padding(.top, CinemaSpacing.spacing8)
                } else if visible.isEmpty {
                    EmptyStateView(
                        systemImage: "star",
                        title: loc.localized("liveTv.favourites.empty.title"),
                        subtitle: loc.localized("liveTv.favourites.empty.subtitle")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, CinemaSpacing.spacing8)
                } else {
                    rows(visible, firstId: firstId, numberShapes: numberShapes, navigation: navigation,
                         provider: provider)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
        }
        #if os(iOS)
        .refreshable {
            await reload()
            adoptServerOrder()       // an explicit gesture may reorder
        }
        // On the list alone: no field over the loading / error states. One
        // stable modifier, no `if` around it.
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(loc.localized("liveTv.search.placeholder")))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        #endif
    }

    @ViewBuilder
    private func rows(
        _ visible: [LiveChannel], firstId: String?, numberShapes: [String],
        navigation: [String: LiveChannelNavigationResult], provider: @escaping LiveChannelProvider
    ) -> some View {
        #if os(tvOS)
        LazyVStack(spacing: CinemaSpacing.spacing3) {
            ForEach(visible, id: \.id) { channel in
                rowLine(channel, numberShapes: numberShapes, navigation: navigation, provider: provider)
            }
        }
        #else
        LazyVStack(spacing: 0) {
            ForEach(visible, id: \.id) { channel in
                VStack(spacing: 0) {
                    if channel.id != firstId { iOSSettingsDivider }
                    rowLine(channel, numberShapes: numberShapes, navigation: navigation, provider: provider)
                }
            }
        }
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
        #endif
    }

    /// The play area and its star, side by side — siblings.
    private func rowLine(
        _ channel: LiveChannel, numberShapes: [String], navigation: [String: LiveChannelNavigationResult],
        provider: @escaping LiveChannelProvider
    ) -> some View {
        let row = LiveChannelRow(channel: channel, currentId: "", now: now)
        return HStack(spacing: rowStarSpacing) {
            playArea(channel, row: row, numberShapes: numberShapes, navigation: navigation[channel.id] ?? .empty,
                     provider: provider)
            star(channel)
        }
    }

    private func playArea(
        _ channel: LiveChannel, row: LiveChannelRow, numberShapes: [String], navigation: LiveChannelNavigationResult,
        provider: @escaping LiveChannelProvider
    ) -> some View {
        PlayLink(
            itemId: channel.id,
            title: LiveChannelNavigation.title(for: channel),
            previousEpisode: navigation.previous,
            nextEpisode: navigation.next,
            episodeNavigator: navigation.navigator,
            liveChannels: provider
        ) {
            rowLabel(row, numberShapes: numberShapes, logoURL: logoURL(channel))
        }
        #if os(tvOS)
        .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        // « Chaîne 12, Banc Direct, Journal »; the star reads on its own.
        .accessibilityLabel(row.accessibilityLabel(numberedFormat: loc.localized("player.live.channels.row.a11y")))
        .liveChannelContextMenu(channel: channel, logoURL: logoURL(channel), navigation: navigation,
                                provider: provider) {
            schedule = .schedule(channelId: channel.id, title: channel.name)
        }
    }

    // MARK: - Row label

    private func rowLabel(_ row: LiveChannelRow, numberShapes: [String], logoURL: URL?) -> some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            // One column for every row: as wide as the list's widest number
            // shape (hidden, same font), never narrower than `numberWidth`.
            ZStack(alignment: .leading) {
                ForEach(numberShapes, id: \.self) { Text($0).hidden() }
                Text(row.number ?? "")
            }
            .font(numberFont)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(themeManager.accent)
            .frame(minWidth: numberWidth, alignment: .leading)
            logo(row, url: logoURL)
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                // A long name wraps, never truncated (« libellé court plutôt
                // que troncature »: the name is the row's one label).
                Text(row.name)
                    .font(nameFont)
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                if let programme = row.programme {
                    Text(programme)
                        .font(programmeFont)
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .lineLimit(textLineLimit)
                }
                if let progress = row.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(themeManager.accent)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(tvOS)
        .padding(.horizontal, CinemaSpacing.spacing5)
        .padding(.vertical, CinemaSpacing.spacing4)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
        )
        #else
        .padding(.leading, CinemaSpacing.spacing4)
        .padding(.vertical, CinemaSpacing.spacing3)
        #endif
        .contentShape(Rectangle())
    }

    private func logo(_ row: LiveChannelRow, url: URL?) -> some View {
        RoundedRectangle(cornerRadius: CinemaRadius.medium)
            .fill(CinemaColor.surfaceContainerHighest)
            .frame(width: logoSide, height: logoSide)
            .overlay {
                if let url {
                    CinemaLazyImage(url: url, fallbackIcon: nil, fallbackBackground: .clear, contentMode: .fit)
                        .padding(4)
                } else {
                    Text(row.initials)
                        .font(initialsFont)
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.medium))
            .accessibilityHidden(true)
    }

    // MARK: - Star

    @ViewBuilder
    private func star(_ channel: LiveChannel) -> some View {
        let isFavorite = favourites.isFavorite(channel)
        if starsEditable {
            Button {
                Haptics.tap()
                Task { await favourites.toggle(channel, using: appState, toasts: toasts, loc: loc) }
            } label: {
                starGlyph(isFavorite)
                    #if os(tvOS)
                    .background(
                        RoundedRectangle(cornerRadius: CinemaRadius.large)
                            .fill(CinemaColor.surfaceContainerHigh)
                    )
                    #endif
                    .contentShape(Rectangle())
            }
            #if os(tvOS)
            .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
            .focusEffectDisabled()
            .hoverEffectDisabled()
            #else
            .buttonStyle(.plain)
            .padding(.trailing, CinemaSpacing.spacing2)
            #endif
            .accessibilityLabel(loc.localized(isFavorite ? "detail.favorite.remove" : "detail.favorite.add"))
        } else if isFavorite {
            // Not a control: the state alone, beside the row.
            starGlyph(true)
                .accessibilityHidden(true)
        }
    }

    private func starGlyph(_ filled: Bool) -> some View {
        Image(systemName: filled ? "star.fill" : "star")
            .font(starFont)
            .foregroundStyle(themeManager.accent)
            .frame(width: starSide, height: starSide)
    }

    // MARK: - Header

    /// The count, and the « Favoris » chip — side by side when both fit,
    /// else the chip under the count (a short label, never truncated).
    private func header(count: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: CinemaSpacing.spacing3) {
                countLabel(count).fixedSize()
                Spacer(minLength: CinemaSpacing.spacing3)
                favouritesChip.fixedSize()
            }
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                countLabel(count)
                favouritesChip
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(tvOS)
        // Up from any row reaches the chip, even from a row's leading side.
        .focusSection()
        #endif
    }

    private func countLabel(_ count: Int) -> some View {
        Text(loc.counted("liveTv.channelCount", count))
            .font(countFont)
            .foregroundStyle(CinemaColor.onSurfaceVariant)
    }

    @ViewBuilder
    private var favouritesChip: some View {
        let isSelected = filter == .favourites
        let button = Button {
            filterState.chipTapped()
        } label: {
            HStack(spacing: CinemaSpacing.spacing2) {
                Image(systemName: isSelected ? "star.fill" : "star")
                    .accessibilityHidden(true)
                Text(loc.localized("liveTv.filter.favourites"))
            }
            .font(chipFont)
            .fontWeight(isSelected ? .bold : .medium)
            .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurface)
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing2)
            .frame(minHeight: chipMinHeight)
            .background(isSelected ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh)
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        #if os(tvOS)
        button
            .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
            .focusEffectDisabled()
            .hoverEffectDisabled()
        #else
        button.buttonStyle(.plain)
        #endif
    }

    // MARK: - Data

    private func logoURL(_ channel: LiveChannel) -> URL? {
        channel.logoTag.map {
            appState.imageBuilder.imageURL(itemId: channel.id, imageType: .primary, maxWidth: 120, tag: $0)
        }
    }

    /// The list a live player re-reads. An error reads as an empty list: the
    /// player keeps what it has.
    private func channelProvider() -> LiveChannelProvider {
        let api = appState.apiClient
        guard let userId = appState.currentUserId else { return { [] } }
        return { (try? await api.getLiveTvChannels(userId: userId)) ?? [] }
    }

    private func reload() async {
        await store.refresh(using: appState)
        now = Date()
        firstReadDone = true
    }

    /// While the screen is up: read the list now, then again just after the
    /// first programme on air ends (`LiveTvRefresh.nextDelay(channels:now:)`,
    /// the player's own policy — retried shortly while the 60 s cache may
    /// still serve the ended one). The clock moves when the timer fires, so
    /// an ended title leaves before the read answers.
    private func keepFresh() async {
        await reload()
        while !Task.isCancelled {
            let delay = max(1, LiveTvRefresh.nextDelay(channels: store.channels, now: Date()))
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            now = Date()
            await reload()
        }
    }

    // MARK: - Metrics

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var verticalPadding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing6
        #else
        CinemaSpacing.spacing4
        #endif
    }

    private var textLineLimit: Int {
        #if os(tvOS)
        2
        #else
        dynamicTypeSize.isAccessibilitySize ? 4 : 2
        #endif
    }

    #if os(tvOS)
    private var numberFont: Font { .system(size: CinemaScale.pt(20), weight: .semibold) }
    private var nameFont: Font { .system(size: CinemaScale.pt(20), weight: .medium) }
    private var programmeFont: Font { .system(size: CinemaScale.pt(16), weight: .regular) }
    private var initialsFont: Font { .system(size: CinemaScale.pt(16), weight: .bold) }
    private var countFont: Font { .system(size: CinemaScale.pt(18), weight: .medium) }
    private var chipFont: Font { .system(size: CinemaScale.pt(18)) }
    private var starFont: Font { .system(size: CinemaScale.pt(22), weight: .semibold) }
    private var numberWidth: CGFloat { CinemaScale.pt(48) }
    private var logoSide: CGFloat { CinemaScale.pt(64) }
    private var starSide: CGFloat { CinemaScale.pt(64) }
    private var chipMinHeight: CGFloat { 0 }
    private var rowStarSpacing: CGFloat { CinemaSpacing.spacing3 }
    #else
    private var numberFont: Font { CinemaFont.dynamicLabel(.large) }
    private var nameFont: Font { CinemaFont.dynamicLabel(.large).weight(.semibold) }
    private var programmeFont: Font { CinemaFont.dynamicLabel(.small) }
    private var initialsFont: Font { CinemaFont.label(.medium).weight(.bold) }
    private var countFont: Font { CinemaFont.dynamicLabel(.medium) }
    private var chipFont: Font { CinemaFont.dynamicLabel(.medium) }
    private var starFont: Font { CinemaFont.dynamicLabel(.large) }
    private var numberWidth: CGFloat { CinemaScale.pt(32) }
    private var logoSide: CGFloat { 44 }
    /// The star's touch target: 44 pt.
    private var starSide: CGFloat { 44 }
    private var chipMinHeight: CGFloat { 44 }
    private var rowStarSpacing: CGFloat { CinemaSpacing.spacing1 }
    #endif
}

#if os(tvOS)
/// The tvOS channel search field (« Rechercher », « Toutes les chaînes »,
/// Réglages' « Chaînes favorites »), drawn as the Search screen's
/// (`SearchScreen.searchField`): a glass row, no frame of its own, the
/// row-level accent stroke when focused — but no clear button (see below). Its
/// own focus section. No `.autocorrectionDisabled()`, as the Search
/// screen (its tvOS dictation trial, `docs/rules/search.md`).
struct LiveTvSearchField: View {
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.motionEffectsEnabled) private var motionEffects

    @Binding var query: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .font(.system(size: CinemaScale.pt(22)))
                .accessibilityHidden(true)
            TextField(loc.localized("liveTv.search.placeholder"), text: $query)
                .focused($focused)
                .font(.system(size: CinemaScale.pt(24)))
                .foregroundStyle(CinemaColor.onSurface)
                .accessibilityLabel(loc.localized("liveTv.search.a11y"))
            // No ✕ beside the field: the focus engine never reached the one
            // `SearchScreen` drew beside its tvOS `TextField` until 2026-12-28
            // (docs/rules/search.md); expect the same here. The keyboard's own
            // delete clears the query.
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassPanel(cornerRadius: CinemaRadius.large)
        .overlay(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .strokeBorder(themeManager.accent.opacity(focused ? CinemaTVFocus.strokeOpacity : 0),
                              lineWidth: CinemaTVFocus.strokeWidth)
        )
        .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: focused)
        .focusSection()
        // Menu on the keyboard inside a `fullScreenCover` (Réglages' « Chaînes
        // favorites ») hides the keyboard WITHOUT ending the edit — measured
        // 2026-12-12: no `textDidEndEditing`, focus back on a field still
        // `isEditing`, which then draws no text and ignores select. Focus
        // never lands on the field while the keyboard is up, so an edit still
        // open when it does is the one UIKit left behind: end it. On a plain
        // arrival there is none and the action finds no responder (measured).
        .onChange(of: focused) { _, isFocused in
            guard isFocused else { return }
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}
#endif
