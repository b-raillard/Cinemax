import SwiftUI
import CinemaxKit
import OSLog

private let logger = Logger(subsystem: "com.cinemax", category: "LiveTv")

// MARK: - Filter

/// Which channels « Toutes les chaînes » lists. Display only: the zapping of
/// every row still walks the WHOLE list (the one channel order, `docs/rules/live-tv.md`).
enum LiveChannelListFilter: Equatable, Sendable {
    case all
    case favourites

    /// The channels to list, in the list's own order (never re-sorted).
    func apply(_ channels: [LiveChannel]) -> [LiveChannel] {
        switch self {
        case .all: channels
        case .favourites: channels.filter(\.isFavorite)
        }
    }
}

// MARK: - Favourite toggle

/// A channel's star: the flag flips AT ONCE (an optimistic override), the
/// write goes to the server, a failure puts the flag back and says so in a
/// toast; a success re-reads the channel list (`store.refresh` — the favourite
/// write already dropped its `livetv-channels-` cache) and posts
/// `.cinemaxFavoritesChanged`.
///
/// The override is dropped only once the refreshed list AGREES with it: a
/// re-read that fails keeps the last list, and the star must not fall back to
/// the old value over a write the server accepted. A second tap on a channel
/// whose write is still in flight is ignored. Shared by the channel list and
/// the player's star (plan Task 8).
@MainActor
@Observable
final class LiveFavouriteToggle {
    @ObservationIgnored private let store: LiveTvStore
    /// Channel id → the flag shown until the store's list says the same.
    private var overrides: [String: Bool] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []

    init(store: LiveTvStore) {
        self.store = store
    }

    func isFavorite(_ channel: LiveChannel) -> Bool {
        overrides[channel.id] ?? channel.isFavorite
    }

    func toggle(_ channel: LiveChannel, using appState: AppState, toasts: ToastCenter, loc: LocalizationManager) async {
        let id = channel.id
        guard !id.isEmpty, !inFlight.contains(id),
              let userId = appState.currentUserId, !userId.isEmpty else { return }
        let previousOverride = overrides[id]
        let wanted = !isFavorite(channel)
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        overrides[id] = wanted

        do {
            try await appState.apiClient.setFavorite(itemId: id, userId: userId, favorite: wanted)
        } catch {
            logger.error("Live TV ▸ favourite write failed: \(error.localizedDescription, privacy: .public)")
            guard appState.currentUserId == userId else {
                overrides[id] = nil
                return
            }
            overrides[id] = previousOverride
            toasts.error(loc.localized("liveTv.favourite.failed"))
            return
        }
        // Another account since: its list says nothing about this write.
        guard appState.currentUserId == userId else {
            overrides[id] = nil
            return
        }
        await store.refresh(using: appState)
        NotificationCenter.default.post(name: .cinemaxFavoritesChanged, object: nil)
        if store.channels.first(where: { $0.id == id })?.isFavorite == wanted, overrides[id] == wanted {
            overrides[id] = nil
        }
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
/// A thin shell: the store comes from the environment and the favourite
/// toggle needs it at init, so the content view owns the toggle.
struct LiveChannelListScreen: View {
    @Environment(LiveTvStore.self) private var store

    private let filter: LiveChannelListFilter
    private let starsEditable: Bool

    init(filter: LiveChannelListFilter = .all, starsEditable: Bool = true) {
        self.filter = filter
        self.starsEditable = starsEditable
    }

    var body: some View {
        LiveChannelListContent(store: store, initialFilter: filter, starsEditable: starsEditable)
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

    @State private var filter: LiveChannelListFilter
    @State private var favourites: LiveFavouriteToggle
    /// The clock the rows are built against, moved after every re-read, so
    /// a programme that ended leaves its row (`LivePlaybackPolicy.programmeTitle`).
    @State private var now = Date()
    /// The first read of this appearance has answered (success or not).
    @State private var firstReadDone = false

    init(store: LiveTvStore, initialFilter: LiveChannelListFilter, starsEditable: Bool) {
        self.store = store
        self.starsEditable = starsEditable
        _filter = State(initialValue: initialFilter)
        _favourites = State(initialValue: LiveFavouriteToggle(store: store))
    }

    var body: some View {
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()
            content
        }
        #if os(iOS)
        .navigationTitle(loc.localized("liveTv.allChannels"))
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await keepFresh() }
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
            list(channels)
        }
    }

    // MARK: - List

    private func list(_ channels: [LiveChannel]) -> some View {
        let visible = filter.apply(channels)
        // The zapping walks the whole list, whatever the filter shows.
        let navigation = LiveChannelNavigation.buildAll(channels)
        let provider = channelProvider()
        let firstId = visible.first?.id
        return ScrollView {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                #if os(tvOS)
                Text(loc.localized("liveTv.allChannels"))
                    .font(CinemaFont.headline(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                #endif
                header(count: visible.count)
                if visible.isEmpty {
                    EmptyStateView(
                        systemImage: "star",
                        title: loc.localized("liveTv.favourites.empty.title"),
                        subtitle: loc.localized("liveTv.favourites.empty.subtitle")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, CinemaSpacing.spacing8)
                } else {
                    rows(visible, firstId: firstId, navigation: navigation, provider: provider)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
        }
        #if os(iOS)
        .refreshable { await reload() }
        #endif
    }

    @ViewBuilder
    private func rows(
        _ visible: [LiveChannel], firstId: String?,
        navigation: [String: LiveChannelNavigationResult], provider: @escaping LiveChannelProvider
    ) -> some View {
        #if os(tvOS)
        LazyVStack(spacing: CinemaSpacing.spacing3) {
            ForEach(visible, id: \.id) { channel in
                rowLine(channel, navigation: navigation, provider: provider)
            }
        }
        #else
        LazyVStack(spacing: 0) {
            ForEach(visible, id: \.id) { channel in
                VStack(spacing: 0) {
                    if channel.id != firstId { iOSSettingsDivider }
                    rowLine(channel, navigation: navigation, provider: provider)
                }
            }
        }
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
        #endif
    }

    /// The play area and its star, side by side — siblings.
    private func rowLine(
        _ channel: LiveChannel, navigation: [String: LiveChannelNavigationResult],
        provider: @escaping LiveChannelProvider
    ) -> some View {
        let row = LiveChannelRow(channel: channel, currentId: "", now: now)
        return HStack(spacing: rowStarSpacing) {
            playArea(channel, row: row, navigation: navigation[channel.id] ?? .empty, provider: provider)
            star(channel)
        }
    }

    private func playArea(
        _ channel: LiveChannel, row: LiveChannelRow, navigation: LiveChannelNavigationResult,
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
            rowLabel(row, logoURL: logoURL(channel))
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
    }

    // MARK: - Row label

    private func rowLabel(_ row: LiveChannelRow, logoURL: URL?) -> some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            Text(row.number ?? "")
                .font(numberFont)
                .monospacedDigit()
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
            filter = isSelected ? .all : .favourites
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
    /// first programme on air ends — at most a minute apart (the list is
    /// cached 60 s, so a re-read past an end can still serve it once).
    private func keepFresh() async {
        await reload()
        while !Task.isCancelled {
            let delay = Self.refreshDelay(channels: store.channels, now: Date())
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await reload()
        }
    }

    /// Seconds until the next re-read: one past the earliest programme end
    /// still ahead, within [5, 60].
    static func refreshDelay(channels: [LiveChannel], now: Date) -> TimeInterval {
        let nextEnd = channels.compactMap(\.programEnd).filter { $0 > now }.min()
        guard let nextEnd else { return 60 }
        return min(60, max(5, nextEnd.timeIntervalSince(now) + 1))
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
