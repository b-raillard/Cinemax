import SwiftUI
import CinemaxKit

/// Where the « TV » tab pushes. ONE hoisted `navigationDestination(item:)`
/// on the screen's root carries both (the rows are lazy containers, which
/// ignore a destination of their own — root RULE). A channel id and its
/// title rather than the `LiveChannel` itself, which is not `Hashable`.
enum LiveTvDestination: Hashable, Identifiable {
    /// « Toutes les chaînes » (plan Task 6).
    case allChannels
    /// « Programme de la chaîne » (plan Task 7).
    case schedule(channelId: String, title: String)

    var id: String {
        switch self {
        case .allChannels: "allChannels"
        case .schedule(let channelId, _): "schedule:\(channelId)"
        }
    }
}

/// The channel list the page is built from, with a channel id appearing
/// twice in the server's answer kept ONCE, at its first place — the same
/// choice as `LiveChannelNavigation.buildAll`. Applied at the view boundary,
/// so every row (« Vos chaînes », « En ce moment », the categories) and the
/// hero are keyed on unique ids: `ForEach` on a duplicated id is undefined
/// (one card vanishes in silence). Pure.
enum LiveTvChannels {
    static func unique(_ channels: [LiveChannel]) -> [LiveChannel] {
        var seen = Set<String>()
        seen.reserveCapacity(channels.count)
        return channels.filter { seen.insert($0.id).inserted }
    }
}

/// A card of the TV tab: its row and its channel — what tvOS focus sits on.
struct LiveTvCardFocus: Hashable, Sendable {
    enum Row: Hashable, Sendable {
        case favourites, onNow
        case category(LiveProgramme.Category)
    }

    let row: Row
    let channelId: String
}

/// Keeps the card tvOS focus sits on (or last sat on, a player having taken
/// the focus away) where it was, when a rebuild of the page would drop it:
/// a category row lists the channels whose CURRENT programme carries that
/// category, so the film's end removes its card — or the whole row — under
/// the focus, and focus has nothing to come back to. The held card keeps its
/// previous tile at its previous place (clamped); a row that vanished keeps
/// that one card, at its category's place. Everything else is the new page.
/// `LiveTvPage.build`'s rules are untouched. Pure.
enum LiveTvPageHold {
    static func keeping(_ card: LiveTvCardFocus?, in page: LiveTvPage, previous: LiveTvPage?) -> LiveTvPage {
        guard let card, let previous else { return page }
        var favourites = page.favourites
        var onNow = page.onNow
        var categories = page.categories
        switch card.row {
        case .favourites:
            favourites = spliced(page.favourites, previous: previous.favourites, id: card.channelId)
        case .onNow:
            onNow = spliced(page.onNow, previous: previous.onNow, id: card.channelId)
        case .category(let category):
            guard let old = previous.categories.first(where: { $0.0 == category }) else { return page }
            if let index = categories.firstIndex(where: { $0.0 == category }) {
                categories[index].1 = spliced(categories[index].1, previous: old.1, id: card.channelId)
            } else if let tile = old.1.first(where: { $0.id == card.channelId }) {
                let order = LiveProgramme.Category.allCases
                let rank = order.firstIndex(of: category) ?? order.count
                let at = categories.firstIndex { (order.firstIndex(of: $0.0) ?? order.count) > rank } ?? categories.count
                categories.insert((category, [tile]), at: at)
            }
        }
        return LiveTvPage(hero: page.hero, favourites: favourites, onNow: onNow,
                          categories: categories, hasGuide: page.hasGuide)
    }

    private static func spliced<Element: Identifiable>(
        _ items: [Element], previous: [Element], id: String
    ) -> [Element] where Element.ID == String {
        guard !items.contains(where: { $0.id == id }),
              let index = previous.firstIndex(where: { $0.id == id }) else { return items }
        var items = items
        items.insert(previous[index], at: min(index, items.count))
        return items
    }
}

/// The « TV » tab: a hero on the first channel of the one order (R5), then
/// « Vos chaînes » (favourites, logo tiles), « En ce moment » and the
/// category rows (« Films en ce moment »…), each card playing its channel
/// with the zapping of the whole list.
///
/// A standalone `View` with its own `@Environment` properties (root RULE on
/// `navigationDestination`). Plain `VStack(spacing: 0)` in the `ScrollView`
/// — the rows are `LazyHStack`s (`ContentRow`), which must never sit in a
/// `LazyVStack` — with the hero flush at the top carrying the scroll anchor
/// (tvOS tab-pill RULE, `docs/rules/home.md`). A tab root: no
/// `.tvPushedScreen()` here; the two destinations carry it.
///
/// Data: `LiveTvStore` (the channel list is the store's, refreshed by the
/// root; the guide is re-asked here). Each time the tab shows, the airing
/// programmes are re-read, then again just after the first of them ends
/// (`LiveTvRefresh.nextDelay`), for as long as the tab stays on screen; in
/// between, the clock moves every `clockTick` without a request, so the
/// progress bars advance. The page shown is `shownPage`, rebuilt on every
/// change and passed through `LiveTvPageHold`, so on tvOS a rebuild never
/// drops the card under the focus (nor the one a player took it from).
struct LiveTvScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(LiveTvStore.self) private var store
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    @State private var destination: LiveTvDestination?
    /// Flipped by `onAppear` / `onDisappear`: a hidden tab stops re-reading.
    @State private var isVisible = false
    /// The clock the page is built against, moved after every guide read —
    /// the store skips equal writes, so a programme that ended would
    /// otherwise stay on screen until something else re-rendered.
    @State private var now = Date()
    /// The first read of this appearance has answered (success or not):
    /// until then the page waits, rather than flashing its no-guide variant.
    @State private var firstReadDone = false
    /// The page on screen — the last `rebuild()`.
    @State private var shownPage: LiveTvPage?
    /// tvOS: the card focus is on, or last was on (a player presented over
    /// the tab takes the focus without any `onDisappear`). Released when the
    /// tab hides. Always nil on iOS.
    @State private var heldCard: LiveTvCardFocus?
    #if os(tvOS)
    @FocusState private var focusedCard: LiveTvCardFocus?
    #endif

    /// How often the page's clock moves between two guide reads.
    private static let clockTick: TimeInterval = 30

    var body: some View {
        ZStack {
            SeasonalBackdrop(cornerDecor: false).ignoresSafeArea()
            content
            // The season's frost, in FRONT of the hero (the backdrop's is off).
            SeasonalTopDecor().ignoresSafeArea()
        }
        #if os(iOS)
        .navigationTitle(loc.localized("tab.liveTV"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // « Toutes les chaînes » — on tvOS it is the hero's third button
            // (Conflict C6). No glass style: the toolbar draws its own.
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    destination = .allChannels
                } label: {
                    Image(systemName: "list.bullet")
                }
                .accessibilityLabel(loc.localized("liveTv.allChannels"))
            }
        }
        #endif
        .navigationDestination(item: $destination) { destination in
            LiveTvDestinationView(destination: destination)
        }
        .onAppear {
            isVisible = true
            rebuild()
        }
        .onDisappear {
            isVisible = false
            heldCard = nil
        }
        .task(id: isVisible) { await keepFresh() }
        .onChange(of: now) { rebuild() }
        .onChange(of: store.channels) { rebuild() }
        .onChange(of: store.airing) { rebuild() }
        .onChange(of: heldCard) { rebuild() }
        #if os(tvOS)
        .onChange(of: focusedCard) { _, card in
            // Only a NEW card moves the hold: nil is also what a player
            // presented over the tab leaves behind.
            if let card { heldCard = card }
        }
        #endif
    }

    /// Builds the page against `now` and keeps the held card in it.
    private func rebuild() {
        let built = LiveTvPage.build(channels: LiveTvChannels.unique(store.channels),
                                     airing: store.airing, now: now)
        shownPage = LiveTvPageHold.keeping(heldCard, in: built, previous: shownPage)
    }

    // MARK: - States

    @ViewBuilder
    private var content: some View {
        let channels = LiveTvChannels.unique(store.channels)
        if channels.isEmpty {
            if firstReadDone {
                // `LiveTvStore` keeps no error of its own (a failed read keeps
                // the last list), so there is nothing to map through
                // `userFacingMessage`: the generic message, and a retry.
                ErrorStateView(message: loc.localized("error.generic"),
                               retryTitle: loc.localized("action.retry")) {
                    Task { await reloadAll() }
                }
            } else {
                LoadingStateView()
            }
        } else if !store.airingLoaded && !firstReadDone {
            LoadingStateView()
        } else {
            page(shownPage ?? LiveTvPage.build(channels: channels, airing: store.airing, now: now),
                 channels: channels)
        }
    }

    // MARK: - Page

    private func page(_ page: LiveTvPage, channels: [LiveChannel]) -> some View {
        let navigation = LiveChannelNavigation.buildAll(channels)
        let provider = channelProvider()
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let hero = page.hero {
                        LiveTvHeroSection(
                            tile: hero,
                            navigation: navigation[hero.id] ?? .empty,
                            provider: provider,
                            onSchedule: {
                                destination = .schedule(channelId: hero.channel.id, title: hero.channel.name)
                            },
                            onAllChannels: allChannelsHeroAction
                        )
                        .id(scrollTopID)
                        .padding(.bottom, CinemaSpacing.spacing6)
                    } else {
                        Color.clear.frame(height: 0).id(scrollTopID)
                    }

                    // Each row is its own focus section (tvOS): rows are short
                    // here, and Down from a card past the end of the next row
                    // found nothing in its beam.
                    if !page.favourites.isEmpty {
                        favouritesRow(page.favourites, navigation: navigation, provider: provider)
                            .rowFocusSection()
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    if !page.onNow.isEmpty {
                        programmeRow(title: loc.localized("liveTv.onNow"), row: .onNow, tiles: page.onNow,
                                     navigation: navigation, provider: provider)
                            .rowFocusSection()
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    ForEach(categoryRows(page)) { row in
                        programmeRow(title: loc.localized("liveTv.category.\(row.category.rawValue)"),
                                     row: .category(row.category), tiles: row.tiles,
                                     navigation: navigation, provider: provider)
                            .rowFocusSection()
                            .padding(.bottom, CinemaSpacing.spacing6)
                    }

                    Spacer(minLength: 80)
                }
            }
            #if os(iOS)
            .refreshable { await reloadAll() }
            #endif
            #if os(tvOS)
            .scrollClipDisabled()
            .onAppear {
                // Back from a push: the tab bar above the hero stays reachable.
                proxy.scrollTo(scrollTopID, anchor: .top)
            }
            #endif
        }
    }

    private var scrollTopID: String { "liveTv.top" }

    /// tvOS: « Toutes les chaînes » is a hero button; iOS: the toolbar item.
    private var allChannelsHeroAction: (() -> Void)? {
        #if os(tvOS)
        { destination = .allChannels }
        #else
        nil
        #endif
    }

    private struct CategoryRow: Identifiable {
        let category: LiveProgramme.Category
        let tiles: [LiveTvTile]
        var id: String { category.rawValue }
    }

    private func categoryRows(_ page: LiveTvPage) -> [CategoryRow] {
        page.categories.map { CategoryRow(category: $0.0, tiles: $0.1) }
    }

    // MARK: - Rows

    private func favouritesRow(
        _ channels: [LiveChannel], navigation: [String: LiveChannelNavigationResult],
        provider: @escaping LiveChannelProvider
    ) -> some View {
        ContentRow(title: loc.localized("liveTv.yourChannels"), data: channels, id: \.id) { channel in
            playLink(channel, focus: LiveTvCardFocus(row: .favourites, channelId: channel.id),
                     navigation: navigation, provider: provider) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                    LiveChannelLogoTile(name: channel.name, logoURL: logoURL(channel, maxWidth: 360))
                        .cinemaFocus()
                    Text(channel.name)
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .lineLimit(1)
                }
                .frame(width: logoTileWidth)
            }
            .accessibilityLabel(String(format: loc.localized("liveTv.card.channelOnly.a11y"), channel.name))
        }
    }

    private func programmeRow(
        title: String, row: LiveTvCardFocus.Row, tiles: [LiveTvTile],
        navigation: [String: LiveChannelNavigationResult], provider: @escaping LiveChannelProvider
    ) -> some View {
        ContentRow(title: title, data: tiles, id: \.id) { tile in
            let programmeTitle = Self.programmeTitle(tile)
            playLink(tile.channel, focus: LiveTvCardFocus(row: row, channelId: tile.channel.id),
                     navigation: navigation, provider: provider) {
                LiveProgrammeCard(
                    title: programmeTitle ?? tile.channel.name,
                    subtitle: programmeTitle == nil ? nil : tile.channel.name,
                    imageURL: programmeImageURL(tile),
                    channelName: tile.channel.name,
                    logoURL: logoURL(tile.channel, maxWidth: 120),
                    progress: tile.progress,
                    badgeSide: badgeSide
                )
                .frame(width: programmeCardWidth)
            }
            .accessibilityLabel(cardAccessibilityLabel(tile, programmeTitle: programmeTitle))
        }
    }

    /// Plays `channel` with the zapping of the whole list and a provider that
    /// re-reads it (the player's HUD and « Chaînes » panel).
    private func playLink<Label: View>(
        _ channel: LiveChannel, focus: LiveTvCardFocus, navigation: [String: LiveChannelNavigationResult],
        provider: @escaping LiveChannelProvider, @ViewBuilder label: @escaping () -> Label
    ) -> some View {
        let nav = navigation[channel.id] ?? .empty
        return PlayLink(
            itemId: channel.id,
            title: LiveChannelNavigation.title(for: channel),
            previousEpisode: nav.previous,
            nextEpisode: nav.next,
            episodeNavigator: nav.navigator,
            liveChannels: provider,
            label: label
        )
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        .focused($focusedCard, equals: focus)
        #else
        .buttonStyle(.plain)
        #endif
    }

    // MARK: - Labels and images

    /// The programme's title, nil without one (an empty title counts as none).
    private static func programmeTitle(_ tile: LiveTvTile) -> String? {
        guard let title = tile.programme?.title, !title.isEmpty else { return nil }
        return title
    }

    /// « Ciné Premier, Tears of Steel, en direct »; « Ciné Premier, en
    /// direct » without a programme.
    private func cardAccessibilityLabel(_ tile: LiveTvTile, programmeTitle: String?) -> String {
        if let programmeTitle {
            return String(format: loc.localized("liveTv.card.a11y"), tile.channel.name, programmeTitle)
        }
        return String(format: loc.localized("liveTv.card.channelOnly.a11y"), tile.channel.name)
    }

    private func programmeImageURL(_ tile: LiveTvTile) -> URL? {
        guard let programme = tile.programme, let tag = programme.imageTag else { return nil }
        return appState.imageBuilder.imageURL(itemId: programme.id, imageType: .primary, maxWidth: 600, tag: tag)
    }

    private func logoURL(_ channel: LiveChannel, maxWidth: Int) -> URL? {
        channel.logoTag.map {
            appState.imageBuilder.imageURL(itemId: channel.id, imageType: .primary, maxWidth: maxWidth, tag: $0)
        }
    }

    // MARK: - Data

    /// The list a live player re-reads. An error reads as an empty list: the
    /// player keeps what it has.
    private func channelProvider() -> LiveChannelProvider {
        let api = appState.apiClient
        guard let userId = appState.currentUserId else { return { [] } }
        return { (try? await api.getLiveTvChannels(userId: userId)) ?? [] }
    }

    /// Pull-to-refresh and the error state's retry: the list, then the guide.
    private func reloadAll() async {
        await store.refresh(using: appState)
        await store.refreshAiring(using: appState)
        now = Date()
        firstReadDone = true
    }

    /// While the tab is on screen: read the guide now, then again just after
    /// the first programme on air ends; in between, move the clock every
    /// `clockTick` with no request (the progress bars). Cancelled when the tab
    /// hides (`task(id: isVisible)`); tvOS has no pull-to-refresh, so this is
    /// its only re-read.
    private func keepFresh() async {
        guard isVisible else { return }
        if store.channels.isEmpty { await store.refresh(using: appState) }
        await store.refreshAiring(using: appState)
        now = Date()
        firstReadDone = true
        var nextRead = Date().addingTimeInterval(readDelay())
        while !Task.isCancelled {
            let wait = min(Self.clockTick, max(1, nextRead.timeIntervalSinceNow))
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            if Date() >= nextRead {
                await store.refreshAiring(using: appState)
                nextRead = Date().addingTimeInterval(readDelay())
            }
            now = Date()
        }
    }

    private func readDelay() -> TimeInterval {
        max(1, LiveTvRefresh.nextDelay(airing: store.airing, now: Date()))
    }

    // MARK: - Metrics

    private var programmeCardWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.wideCardWidth
        #else
        AdaptiveLayout.wideCardWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var logoTileWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.posterCardWidth
        #else
        AdaptiveLayout.posterCardWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var badgeSide: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(40)
        #else
        CinemaScale.pt(32)
        #endif
    }
}

/// The two pushed pages, placeholders until plan Tasks 6 (« Toutes les
/// chaînes ») and 7 (« Programme de la chaîne ») replace them. Pushed only,
/// so they carry `.tvPushedScreen()` (Menu pops them).
private struct LiveTvDestinationView: View {
    @Environment(LocalizationManager.self) private var loc
    let destination: LiveTvDestination

    var body: some View {
        placeholder
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CinemaColor.surface.ignoresSafeArea())
            #if os(iOS)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .tvPushedScreen()
    }

    @ViewBuilder
    private var placeholder: some View {
        switch destination {
        case .allChannels:
            LiveChannelListScreen()
        case .schedule(_, let channelTitle):
            EmptyStateView(systemImage: "calendar", title: loc.localized("liveTv.schedule"),
                           subtitle: channelTitle)
        }
    }

    private var title: String {
        switch destination {
        case .allChannels: loc.localized("liveTv.allChannels")
        case .schedule: loc.localized("liveTv.schedule")
        }
    }
}

private extension View {
    /// tvOS: the row is a focus section, so Down from any card reaches the
    /// next row however short it is. No-op on iOS.
    @ViewBuilder
    func rowFocusSection() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }
}
