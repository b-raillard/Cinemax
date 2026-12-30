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
    /// « Rechercher » — the channel search (`LiveTvSearchScreen`).
    case search

    var id: String {
        switch self {
        case .allChannels: "allChannels"
        case .schedule(let channelId, _): "schedule:\(channelId)"
        case .search: "search"
        }
    }
}

/// The channel list the page is built from, with a channel id appearing
/// twice in the server's answer kept ONCE, at its first place — the same
/// choice as `LiveChannelNavigation.buildAll`. Applied at the view boundary,
/// so every row (« Vos chaînes favorites », « En direct », the categories) and the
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

/// Keeps the PLACE of the card tvOS focus sits on (or will come back to, a
/// player presented over the tab having taken the focus away), when a rebuild
/// would drop it: a category row lists the channels whose CURRENT programme
/// carries that category, so the film's end removes its card — or the whole
/// row — under the focus, and focus has nothing to come back to.
///
/// The place and the identity are kept (same row, same channel id, at its
/// previous index, clamped; a row that vanished keeps that one card at its
/// category's place), never the old CONTENT: the card shows the channel's
/// current tile from the fresh page — its programme and progress now, or the
/// channel alone when nothing airs on it — so an ended programme is never
/// shown. « Vos chaînes favorites » is not held: a favourite leaves that row only when
/// it is un-starred, which is the user's own removal. A channel gone from
/// the list is not held either. `LiveTvPage.build`'s rules are untouched. Pure.
enum LiveTvPageHold {
    static func keeping(
        _ card: LiveTvCardFocus?, in page: LiveTvPage, previous: LiveTvPage?, channels: [LiveChannel]
    ) -> LiveTvPage {
        guard let card, let previous, let current = currentTile(card.channelId, in: page, channels: channels)
        else { return page }
        var onNow = page.onNow
        var categories = page.categories
        switch card.row {
        case .favourites:
            return page
        case .onNow:
            onNow = placed(current, in: page.onNow, previous: previous.onNow)
        case .category(let category):
            guard let old = previous.categories.first(where: { $0.0 == category }) else { return page }
            if let index = categories.firstIndex(where: { $0.0 == category }) {
                categories[index].1 = placed(current, in: categories[index].1, previous: old.1)
            } else if old.1.contains(where: { $0.id == card.channelId }) {
                let order = LiveProgramme.Category.allCases
                let rank = order.firstIndex(of: category) ?? order.count
                let at = categories.firstIndex { (order.firstIndex(of: $0.0) ?? order.count) > rank } ?? categories.count
                categories.insert((category, [current]), at: at)
            }
        }
        return LiveTvPage(hero: page.hero, favourites: page.favourites, onNow: onNow,
                          categories: categories, hasGuide: page.hasGuide)
    }

    /// The channel's tile in the fresh page: what airs on it now, else the
    /// channel alone. nil when the channel left the list.
    static func currentTile(_ channelId: String, in page: LiveTvPage, channels: [LiveChannel]) -> LiveTvTile? {
        if let tile = page.onNow.first(where: { $0.id == channelId }) { return tile }
        if let hero = page.hero, hero.id == channelId { return hero }
        return channels.first { $0.id == channelId }.map { LiveTvTile(channel: $0, programme: nil, progress: nil) }
    }

    /// `tile` at the place its channel had in `previous`, unless the row
    /// already lists it.
    private static func placed(_ tile: LiveTvTile, in items: [LiveTvTile], previous: [LiveTvTile]) -> [LiveTvTile] {
        guard !items.contains(where: { $0.id == tile.id }),
              let index = previous.firstIndex(where: { $0.id == tile.id }) else { return items }
        var items = items
        items.insert(tile, at: min(index, items.count))
        return items
    }
}

#if os(tvOS)
/// Where a tvOS focus update went: inside a presented controller (the
/// player, an alert, a cover) or on the page / tab bar underneath.
/// `@MainActor`: it reads UIKit focus state (as `TVTopBarFocus` does).
@MainActor
enum LiveTvFocusDestination {
    /// true when the next focused item lives in a presented controller — the
    /// one case the TV tab's hold survives, focus coming back to the card
    /// when it closes. `nil` when the update carries no next item.
    static func isInPresentedController(_ notification: Notification) -> Bool? {
        guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
              let item = context.nextFocusedItem else { return nil }
        var environment: (any UIFocusEnvironment)? = item
        while let current = environment {
            if let controller = current as? UIViewController, controller.presentingViewController != nil {
                return true
            }
            environment = current.parentFocusEnvironment
        }
        return false
    }
}
#endif

/// The « TV » tab: a hero on a channel of the one order — the first airing a
/// programme with an image, else the first airing anything, else the first
/// (R5, `LiveTvPage.build`) — then
/// « Vos chaînes favorites » (favourites, logo tiles), « En direct » and the
/// category rows (« Films en direct »…), each card playing its channel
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
/// drops the card under the focus (nor the one a player took it from) — it
/// keeps its place and shows the channel's current content.
struct LiveTvScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(LiveTvStore.self) private var store
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tablet: TabletLayout?
    /// What the bars take, and the hero's height (`HeroBarTitle`).
    @State private var topInset: CGFloat = 0
    @State private var phoneHeroHeight: CGFloat = 0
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
    /// tvOS: the card focus is on, or will come back to once a player (or
    /// any presented controller) over the tab closes — such a presentation
    /// takes the focus without any `onDisappear`. Released as soon as focus
    /// settles anywhere else on the page or in the tab bar, and when the tab
    /// hides. Always nil on iOS.
    @State private var heldCard: LiveTvCardFocus?
    #if os(tvOS)
    @FocusState private var focusedCard: LiveTvCardFocus?
    #endif

    /// How often the page's clock moves between two guide reads.
    private static let clockTick: TimeInterval = 30

    var body: some View {
        ZStack {
            SeasonalBackdrop(cornerDecor: false).ignoresSafeArea()
            #if os(iOS)
            TabletLayoutReader(layout: $tablet, topInset: $topInset)
            #endif
            content
            // The season's frost, in FRONT of the hero (the backdrop's is off).
            SeasonalTopDecor().ignoresSafeArea()
        }
        .serverAbsenceSign(hasContent: showsPage, overPicture: true) { await reloadAll() }
        #if os(iOS)
        .navigationTitle(loc.localized("tab.liveTV"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // « Toutes les chaînes » — on tvOS it is the hero's third button
            // (Conflict C6). No glass style: the toolbar draws its own. Not
            // on a server without Live TV: there is no channel to list.
            if !store.showsAbsentState {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        destination = .allChannels
                    } label: {
                        Image(systemName: "list.bullet")
                    }
                    .accessibilityLabel(loc.localized("liveTv.allChannels"))
                }
            }
            // « Rechercher » — a push, never a `.searchable` on this page: its
            // drawer would push the hero down from under the bar. Only while
            // the page itself shows (no loading / error / empty state).
            if showsPage {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        destination = .search
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel(loc.localized("liveTv.search"))
                }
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
            // A new card moves the hold; nil alone says nothing (it is also
            // what a player presented over the tab leaves behind) — the focus
            // update below decides.
            if let card { heldCard = card }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
            releaseHoldIfFocusLeft(note)
        }
        #endif
    }

    #if os(tvOS)
    /// Focus went to the hero, another part of the page or the tab bar —
    /// not into a presented controller (the player), and not to a card:
    /// nothing will come back to the held card, so it is let go and the row
    /// takes the fresh page. Checked on the next turn, once `focusedCard` has
    /// settled for this update.
    private func releaseHoldIfFocusLeft(_ note: Notification) {
        guard heldCard != nil, LiveTvFocusDestination.isInPresentedController(note) == false else { return }
        Task { @MainActor in
            if focusedCard == nil { heldCard = nil }
        }
    }
    #endif

    /// Builds the page against `now` and keeps the held card in it.
    private func rebuild() {
        let channels = LiveTvChannels.unique(store.channels)
        let built = LiveTvPage.build(channels: channels, airing: store.airing, now: now)
        shownPage = LiveTvPageHold.keeping(heldCard, in: built, previous: shownPage, channels: channels)
    }

    // MARK: - States

    /// The page itself is on screen — the last branch of `content`.
    private var showsPage: Bool {
        !store.showsAbsentState && !LiveTvChannels.unique(store.channels).isEmpty
            && (store.airingLoaded || firstReadDone)
    }

    @ViewBuilder
    private var content: some View {
        let channels = LiveTvChannels.unique(store.channels)
        if store.showsAbsentState {
            // The server said no and the user asked for the tab (spec § 9);
            // never on an unknown, which keeps the two states below.
            LiveTvAbsentState()
        } else if channels.isEmpty {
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
                            onSchedule: scheduleAction(for: hero.channel),
                            onAllChannels: allChannelsHeroAction,
                            onSearch: searchHeroAction,
                            topInset: heroTopInset
                        )
                        #if os(iOS)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { phoneHeroHeight = $0 }
                        // The hero's menu: iOS only (tvOS keeps its four
                        // buttons and its focus section as they are).
                        .liveChannelContextMenu(
                            channel: hero.channel,
                            logoURL: logoURL(hero.channel, maxWidth: 240),
                            navigation: navigation[hero.id] ?? .empty,
                            provider: provider,
                            onSchedule: scheduleAction(for: hero.channel)
                        )
                        #endif
                        .id(scrollTopID)
                        .padding(.bottom, CinemaSpacing.spacing6)
                    } else {
                        Color.clear.frame(height: 0).id(scrollTopID)
                    }

                    // No programme anywhere (no guide, or nothing announced now) says so
                    // (the channels stay listed below).
                    if store.guidePresence == .absent {
                        LiveTvNoGuideNote()
                            .padding(.bottom, CinemaSpacing.spacing6)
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
                #if os(tvOS)
                .homeHeroStage(
                    url: page.hero.flatMap { LiveTvHeroSection.imageURL($0, builder: appState.imageBuilder) },
                    logoURL: nil, hasHero: page.hero != nil, heroHeight: CinemaTVLayout.heroHeight,
                    // The text sits at the foot of a tall hero, the channel's
                    // plate above it: no glyph, and the picture's tone is read
                    // under the text.
                    textTop: CinemaTVLayout.heroHeight * 0.55, showsGlyph: false
                )
                #endif
            }
            #if os(iOS)
            .refreshable { await reloadAll() }
            .modifier(HeroBarTitle(
                title: loc.localized("tab.liveTV"),
                heroHeight: tablet == nil && page.hero != nil ? phoneHeroHeight : nil))
            #endif
            #if os(tvOS)
            .scrollClipDisabled()
            .tvReportsPageScroll()
            // Not on a pop: the page closes on the tile that opened it.
            .onTVTabEntry {
                proxy.scrollTo(scrollTopID, anchor: .top)
            }
            #endif
        }
    }

    private var scrollTopID: String { "liveTv.top" }

    /// The iPhone's hero stands behind the bars, the iPad's under them.
    private var heroTopInset: CGFloat {
        #if os(iOS)
        tablet == nil ? topInset : 0
        #else
        0
        #endif
    }

    /// tvOS: « Rechercher » is a hero button; iOS: the toolbar magnifier.
    private var searchHeroAction: (() -> Void)? {
        #if os(tvOS)
        { destination = .search }
        #else
        nil
        #endif
    }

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
    /// re-reads it (the player's HUD and « Chaînes » panel); its long-press
    /// menu (`liveChannelContextMenu`) hangs off the same button.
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
        // The menu's preview lifts the logo the card itself loads: the tile
        // of « Vos chaînes favorites » at 360, the programme card's badge at 120.
        .liveChannelContextMenu(channel: channel,
                                logoURL: logoURL(channel, maxWidth: focus.row == .favourites ? 360 : 120),
                                navigation: nav, provider: provider,
                                onSchedule: scheduleAction(for: channel))
    }

    /// « Programme de la chaîne » for a channel — the hero's button and the
    /// menus' entry push the same destination.
    private func scheduleAction(for channel: LiveChannel) -> () -> Void {
        { destination = .schedule(channelId: channel.id, title: channel.name) }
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

/// The « TV » tab a user ASKED for, on a server without Live TV (spec § 9,
/// `LiveTvStore.showsAbsentState` — a definite no, never an unknown): what is
/// missing, « Configurer » for a manager (→ Réglages → « TV en direct », on
/// every platform — `LiveTvSettingsVisibility.showsConfigure`) and
/// « Retirer du menu » for everyone, confirmed by a dialog that says where to
/// put the tab back; confirmed, the tab leaves the bar and the selection goes
/// to Accueil (`MainTabView.repairSelection`). tvOS: the buttons are the
/// state's focusables (Down from the bar lands on the first; Menu goes back to
/// the bar — the tab has no sub-menu row).
struct LiveTvAbsentState: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(SettingsNavCoordinator.self) private var settingsNav

    @State private var confirmsRemoval = false
    #if os(tvOS)
    /// tvOS: the removal confirmed in the dialog, waiting for the focus to
    /// leave the dialog — for one of the state's buttons or the tab bar (see
    /// `confirmRemoval`).
    /// Armed only by a confirmation, disarmed by the removal itself and when
    /// the state goes away — never left to fire on a later focus move.
    @State private var removalConfirmed = false
    @FocusState private var focusedButton: AbsentButton?

    private enum AbsentButton: Hashable {
        case configure
        case remove
    }
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            // The largest text sizes outgrow the screen: it scrolls, and is
            // centred while it fits.
            GeometryReader { proxy in
                ScrollView {
                    state.frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            #else
            state.frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
        }
    }

    private var state: some View {
        let canManage = menuConfig.liveTvCanManage
        return VStack(spacing: CinemaSpacing.spacing3) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: CinemaScale.pt(56), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant.opacity(0.7))
                .accessibilityHidden(true)

            Text(loc.localized("liveTv.absent.title"))
                .font(CinemaFont.dynamicHeadline(.small))
                .foregroundStyle(CinemaColor.onSurface)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(loc.localized(canManage ? "liveTv.absent.subtitle.manager" : "liveTv.absent.subtitle"))
                .font(CinemaFont.dynamicBody)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: CinemaSpacing.spacing3) {
                if LiveTvSettingsVisibility.showsConfigure(canManage: canManage) {
                    CinemaButton(title: loc.localized("liveTv.absent.configure"), style: .accent) {
                        LiveTvSettingsRoute.open(appState: appState, settingsNav: settingsNav)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    #if os(tvOS)
                    .focused($focusedButton, equals: .configure)
                    #endif
                }
                CinemaButton(title: loc.localized("liveTv.absent.remove"), style: .ghost) {
                    confirmsRemoval = true
                }
                .fixedSize(horizontal: false, vertical: true)
                #if os(tvOS)
                .focused($focusedButton, equals: .remove)
                #endif
                // On the button: iOS draws the dialog as a popover pointing
                // at what opened it.
                .confirmationDialog(loc.localized("liveTv.remove.title"), isPresented: $confirmsRemoval,
                                    titleVisibility: .visible) {
                    Button(loc.localized("liveTv.absent.remove"), role: .destructive) { confirmRemoval() }
                    Button(loc.localized("action.cancel"), role: .cancel) {}
                } message: {
                    Text(removeMessage(canManage: canManage))
                }
            }
            // At most this wide: a 320 pt Slide Over / Split View column on
            // iPad is narrower than 300 pt + the page's padding.
            .frame(maxWidth: buttonWidth)
            .padding(.top, CinemaSpacing.spacing2)
            #if os(tvOS)
            .focusSection()
            // Whichever button the focus comes back to after the dialog —
            // « Configurer » shows on tvOS too since lot 6.
            .onChange(of: focusedButton) { _, button in
                if button != nil && removalConfirmed { remove() }
            }
            // …or the tab bar, if tvOS hands the focus there instead: the
            // first focus update outside the dialog is the moment, never a
            // later move.
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
                if removalConfirmed && TVTopBarFocus.isInTopBar(note) == true { remove() }
            }
            .onDisappear { removalConfirmed = false }
            #endif
        }
        .padding(.horizontal, CinemaSpacing.spacing6)
        .padding(.vertical, CinemaSpacing.spacing10)
    }

    /// Wide enough for the longest label in one line (« Aus dem Menü
    /// entfernen ») — a short label, never a truncated one. A MAXIMUM: a
    /// narrower column gets narrower buttons.
    private var buttonWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.ctaWidth * 2
        #else
        300
        #endif
    }

    /// Where the tab is put back (Réglages → Interface → Menu principal). A
    /// manager keeps the editor row and can put it back at once; anyone else
    /// only once the server has Live TV (`MenuTabPolicy.hiddenEntryIDs`).
    private func removeMessage(canManage: Bool) -> String {
        let place = [loc.localized("tab.settings"), loc.localized("settings.interface"),
                     loc.localized("settings.interface.menu")]
        return canManage
            ? loc.localized("liveTv.remove.message.manager", place.joined(separator: " → "))
            : loc.localized("liveTv.remove.message", place[0], place[1], place[2])
    }

    /// The dialog's confirmation. iOS removes at once. tvOS removes once the
    /// focus has left the dialog — for one of the state's buttons, whichever
    /// (« Configurer » or « Retirer du menu »), or for the tab bar (a branch
    /// never produced on the simulator: reasoned code): removed while the
    /// dialog still held the focus, the tab left a bar that never got the
    /// focus back, and
    /// its unfocused highlight stayed on the tab that slid into « TV »'s slot
    /// (UIKit's own selection was already Accueil — measured with a probe on
    /// `UITabBarController`; removed from the page, the focus falls into the
    /// bar on Accueil and the highlight follows). Exactly once: `remove()`
    /// disarms; a cancel never arms; leaving the state disarms.
    private func confirmRemoval() {
        #if os(tvOS)
        removalConfirmed = true
        if focusedButton != nil { remove() }
        #else
        remove()
        #endif
    }

    /// Undoes the request (`removeLiveTvFromMenu`); the bar drops the tab and
    /// `MainTabView.repairSelection` lands on Accueil. tvOS: the bar is
    /// frozen while Réglages' menu editor sub-page or the Live TV setup
    /// assistant is open — reachable here only by leaving Réglages THROUGH
    /// THE BAR with one of them open — so it is closed first, or « TV » would
    /// stay in the bar with no page behind it (the assistant: recette 16/12).
    private func remove() {
        #if os(tvOS)
        removalConfirmed = false
        if settingsNav.selectedInterfaceSub == .menu { settingsNav.selectedInterfaceSub = nil }
        settingsNav.closeLiveTvSetupForRemoval()
        #endif
        menuConfig.removeLiveTvFromMenu()
    }
}

/// « Aucun programme » on the TV page, under the hero (no guide, or a guide
/// that announces nothing right now — the app cannot tell the two apart): what it
/// means, and for a manager where guides are managed — on iPhone and iPad with
/// a button that opens Réglages → « TV en direct » → « Sources et guide »
/// (`LiveTvSettingsRoute`, the empty state's route: channels being
/// configured, its setup request is taken without opening the assistant).
/// Apple TV: text only, nothing focusable added to the page. Never on an unknown (`LiveTvGuidePresence`).
struct LiveTvNoGuideNote: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    @Environment(SettingsNavCoordinator.self) private var settingsNav
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        let canManage = LiveTvSettingsVisibility.canManage(LiveTvStore.currentPolicy(appState))
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: CinemaScale.pt(22), weight: .regular))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                Text(loc.localized("liveTv.noGuide.title"))
                    .font(CinemaFont.dynamicLabel(.large))
                    .fontWeight(.semibold)
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(LiveTvNoGuideText.subtitle(canManage: canManage, loc: loc))
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                #if os(iOS)
                if canManage {
                    CinemaButton(title: loc.localized("liveTv.noGuide.manage"), style: .accent) {
                        LiveTvSettingsRoute.open(appState: appState, settingsNav: settingsNav)
                    }
                    // One line that shrinks (CinemaButton RULE), never wider
                    // than the note: « Programmführer hinzufügen » is long.
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 300, alignment: .leading)
                    .padding(.top, CinemaSpacing.spacing2)
                }
                #endif
            }
            Spacer(minLength: 0)
        }
        .padding(CinemaSpacing.spacing4)
        .background(themeManager.accent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        .padding(.horizontal, horizontalPadding)
    }

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }
}

/// The two pushed pages, « Toutes les chaînes » and « Programme de la
/// chaîne ». Pushed only, so they carry `.tvPushedScreen()` (Menu pops them).
/// Also the destination « Toutes les chaînes » pushes from its rows' menus.
struct LiveTvDestinationView: View {
    @Environment(LocalizationManager.self) private var loc
    let destination: LiveTvDestination

    var body: some View {
        placeholder
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CinemaColor.surface.ignoresSafeArea())
            #if os(iOS)
            .modifier(OptionalNavigationTitle(title: title))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .tvPushedScreen()
    }

    @ViewBuilder
    private var placeholder: some View {
        switch destination {
        case .allChannels:
            LiveChannelListScreen()
        case .schedule(let channelId, let channelTitle):
            LiveChannelScheduleDestination(channelId: channelId, title: channelTitle)
        case .search:
            LiveTvSearchScreen()
        }
    }

    /// `nil` for « Toutes les chaînes »: the list titles itself after its
    /// « Favoris » chip (`LiveChannelListFilter.titleKey`), and a title set
    /// here would override it.
    private var title: String? {
        switch destination {
        case .allChannels: nil
        case .schedule: loc.localized("liveTv.schedule")
        case .search: loc.localized("liveTv.search")
        }
    }
}

/// « Rechercher », pushed from the « TV » page (tvOS: the hero's fourth
/// button; iOS: the toolbar magnifier): a field, then every channel as a
/// programme card, narrowed as the user types (`LiveChannelSearchIndex`: name,
/// number, programme on now). The cards say what « Toutes les chaînes » says
/// — the list's own current programme (`LiveChannelRow`), never the page's
/// airing list, so the two searches agree. A card plays its channel with the
/// zapping of the whole list, its long-press menu is the page's.
///
/// The field exists only with channels to search: iOS `.searchable` sits on
/// that branch alone (a stable modifier, no `if` around it), tvOS
/// `LiveTvSearchField` at the top of it, so it takes the screen's first
/// focus. Menu pops (`LiveTvDestinationView` carries `.tvPushedScreen()`).
/// With no channel left the screen pops itself back to the page.
struct LiveTvSearchScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(LiveTvStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @FocusState private var fieldFocused: Bool
    #endif

    /// How often the clock moves between two list reads (the page's own).
    private static let clockTick: TimeInterval = 30

    @State private var query = ""
    @State private var index = LiveChannelSearchIndex()
    @State private var now = Date()
    /// « Programme de la chaîne » from a card's menu, hoisted out of the grid.
    @State private var schedule: LiveTvDestination?

    var body: some View {
        let channels = LiveTvChannels.unique(store.channels)
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()
            // No channel left (access withdrawn, another server): nothing to
            // search and no retry that could help — back to the page, which
            // shows the right state (`onChange` below). Nothing drawn meanwhile.
            if !channels.isEmpty {
                results(channels)
                    #if os(iOS)
                    .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                                prompt: Text(loc.localized("liveTv.search.placeholder")))
                    .searchFocused($fieldFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onAppear { fieldFocused = true }
                    #endif
            }
        }
        .navigationDestination(item: $schedule) { destination in
            LiveTvDestinationView(destination: destination)
        }
        .onChange(of: store.channels, initial: true) { rebuildIndex() }
        .onChange(of: channels.isEmpty, initial: true) { _, isEmpty in
            if isEmpty { dismiss() }
        }
        .task { await keepFresh() }
    }

    /// The list carries each channel's programme on now: read it now, then
    /// again only just after the first programme on air ends
    /// (`LiveTvRefresh.nextDelay(channels:now:)`, « Toutes les chaînes »'
    /// policy); in between, the clock moves every `clockTick` with NO request,
    /// so an ended programme leaves its card and stops matching on time.
    private func keepFresh() async {
        await store.refresh(using: appState)
        rebuildIndex()
        var nextRead = Date().addingTimeInterval(readDelay())
        while !Task.isCancelled {
            let wait = min(Self.clockTick, max(1, nextRead.timeIntervalSinceNow))
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            if Date() >= nextRead {
                await store.refresh(using: appState)
                nextRead = Date().addingTimeInterval(readDelay())
            }
            rebuildIndex()
        }
    }

    private func readDelay() -> TimeInterval {
        max(1, LiveTvRefresh.nextDelay(channels: store.channels, now: Date()))
    }

    private func rebuildIndex() {
        now = Date()
        index = LiveChannelSearchIndex(LiveTvChannels.unique(store.channels), now: now)
    }

    private func results(_ channels: [LiveChannel]) -> some View {
        let shown = index.filter(query)
        let navigation = LiveChannelNavigation.buildAll(channels)
        let provider = channelProvider()
        return ScrollView {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
                #if os(tvOS)
                LiveTvSearchField(query: $query)
                #endif
                if shown.isEmpty {
                    EmptyStateView(systemImage: "magnifyingglass", title: loc.localized("liveTv.search.empty.title"))
                        .frame(maxWidth: .infinity)
                        .padding(.top, CinemaSpacing.spacing8)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: gridSpacing) {
                        ForEach(shown, id: \.id) { channel in
                            card(channel, navigation: navigation[channel.id] ?? .empty, provider: provider)
                        }
                    }
                    #if os(tvOS)
                    .focusSection()
                    #endif
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, CinemaSpacing.spacing4)
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
    }

    private func card(
        _ channel: LiveChannel, navigation: LiveChannelNavigationResult, provider: @escaping LiveChannelProvider
    ) -> some View {
        let row = LiveChannelRow(channel: channel, currentId: "", now: now)
        let logo = logoURL(channel)
        return PlayLink(
            itemId: channel.id,
            title: LiveChannelNavigation.title(for: channel),
            previousEpisode: navigation.previous,
            nextEpisode: navigation.next,
            episodeNavigator: navigation.navigator,
            liveChannels: provider
        ) {
            LiveProgrammeCard(
                title: row.programme ?? channel.name,
                subtitle: row.programme == nil ? nil : channel.name,
                imageURL: row.programme == nil ? nil : programmeImageURL(channel),
                channelName: channel.name,
                logoURL: logo,
                progress: row.progress,
                badgeSide: badgeSide
            )
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
        .liveChannelContextMenu(channel: channel, logoURL: logo, navigation: navigation, provider: provider,
                                onSchedule: { schedule = .schedule(channelId: channel.id, title: channel.name) })
        .accessibilityLabel(row.programme.map { String(format: loc.localized("liveTv.card.a11y"), channel.name, $0) }
            ?? String(format: loc.localized("liveTv.card.channelOnly.a11y"), channel.name))
    }

    private func programmeImageURL(_ channel: LiveChannel) -> URL? {
        guard let id = channel.programId, let tag = channel.programImageTag else { return nil }
        return appState.imageBuilder.imageURL(itemId: id, imageType: .primary, maxWidth: 600, tag: tag)
    }

    private func logoURL(_ channel: LiveChannel) -> URL? {
        channel.logoTag.map {
            appState.imageBuilder.imageURL(itemId: channel.id, imageType: .primary, maxWidth: 120, tag: $0)
        }
    }

    /// The list a live player re-reads (the page's own provider).
    private func channelProvider() -> LiveChannelProvider {
        let api = appState.apiClient
        guard let userId = appState.currentUserId else { return { [] } }
        return { (try? await api.getLiveTvChannels(userId: userId)) ?? [] }
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: CinemaTVLayout.wideCardWidth), spacing: CinemaTVLayout.gridGutter,
                  alignment: .top)]
        #else
        [GridItem(.adaptive(minimum: sizeClass == .regular ? 240 : 150), spacing: CinemaSpacing.spacing3,
                  alignment: .top)]
        #endif
    }

    private var gridSpacing: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.gridGutter
        #else
        CinemaSpacing.spacing4
        #endif
    }

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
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

#if os(iOS)
/// `.navigationTitle` only when there is one to set.
private struct OptionalNavigationTitle: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title {
            content.navigationTitle(title)
        } else {
            content
        }
    }
}
#endif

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
