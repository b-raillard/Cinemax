import SwiftUI
import CinemaxKit

/// The long-press (iOS) / long-press-select (tvOS) menu of a channel in the
/// « TV » tab — the logo tiles of « Vos chaînes favorites », the programme cards, the
/// iOS hero and the rows of « Toutes les chaînes ». Entries, in order:
/// « Regarder », « Programme de la chaîne » (when the host can push it), and
/// « Ajouter aux favoris » / « Retirer des favoris ».
///
/// Same shape as `MediaCardContextMenu` (`docs/rules/media-library.md`):
/// - attached to the card's focusable `PlayLink` / `Button`, never its label;
/// - a context menu is hosted in a presentation context that DROPS the
///   `@Observable` environment, so every object the menu needs is read HERE,
///   on the modifier, and re-injected into the menu — the optional ones read
///   as optionals (a host that forgot one loses an entry, never crashes);
/// - « Regarder » cannot push a `PlayLink` from a menu: tvOS calls
///   `VideoPlayerCoordinator` as `PlayLink` does, iOS raises the root-hosted
///   `CardActionPresenter` cover onto the same `VideoPlayerView`, carrying the
///   channel list — the same player, zapping and star as a tap;
/// - the star goes through the ONE owner, `LiveTvStore.favourites`: the menu,
///   the page, the list and the player show the same flag;
/// - the menu and the iOS preview are standalone `View`s, so their bodies
///   (the lookups) run on the long-press, not for every card drawn.
extension View {
    func liveChannelContextMenu(
        channel: LiveChannel,
        /// The logo URL the card itself loads (same width, same tag), lifted
        /// as the iOS preview — a near-miss would re-download it.
        logoURL: URL?,
        navigation: LiveChannelNavigationResult,
        provider: @escaping LiveChannelProvider,
        /// Pushes « Programme de la chaîne »; `nil` = no entry (the host
        /// cannot push it).
        onSchedule: (() -> Void)?
    ) -> some View {
        modifier(LiveChannelContextMenu(
            channel: channel, logoURL: logoURL, navigation: navigation,
            provider: provider, onSchedule: onSchedule
        ))
    }
}

private struct LiveChannelContextMenu: ViewModifier {
    // Read HERE and forwarded: the menu's own context does not carry them.
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts: ToastCenter?
    @Environment(LiveTvStore.self) private var store: LiveTvStore?
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?
    #if os(tvOS)
    @Environment(VideoPlayerCoordinator.self) private var coordinator: VideoPlayerCoordinator?
    #endif

    let channel: LiveChannel
    let logoURL: URL?
    let navigation: LiveChannelNavigationResult
    let provider: LiveChannelProvider
    let onSchedule: (() -> Void)?

    func body(content: Content) -> some View {
        #if os(iOS)
        // An explicit preview lifts the channel's logo alone: the default one
        // lifts the whole card with its title, text with no background of its
        // own (the poster-menu RULE).
        content.contextMenu {
            forwardingEnvironment(menuContent)
        } preview: {
            LiveChannelMenuPreview(name: channel.name, logoURL: logoURL)
        }
        #else
        content.contextMenu { forwardingEnvironment(menuContent) }
        #endif
    }

    @ViewBuilder
    private func forwardingEnvironment(_ view: some View) -> some View {
        let forwarded = view
            .environment(appState)
            .environment(loc)
            .environment(toasts)
            .environment(store)
            .environment(cardActions)
        #if os(tvOS)
        forwarded.environment(coordinator)
        #else
        forwarded
        #endif
    }

    private var menuContent: LiveChannelMenuContent {
        LiveChannelMenuContent(channel: channel, navigation: navigation, provider: provider, onSchedule: onSchedule)
    }
}

/// The menu's entries — a `View`, so its body runs on the long-press only.
private struct LiveChannelMenuContent: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts: ToastCenter?
    @Environment(LiveTvStore.self) private var store: LiveTvStore?
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?
    #if os(tvOS)
    @Environment(VideoPlayerCoordinator.self) private var coordinator: VideoPlayerCoordinator?
    #endif

    let channel: LiveChannel
    let navigation: LiveChannelNavigationResult
    let provider: LiveChannelProvider
    let onSchedule: (() -> Void)?

    var body: some View {
        // A missing presenter hides the entry rather than draw a dead button.
        #if os(tvOS)
        let canPlay = coordinator != nil
        #else
        let canPlay = cardActions != nil
        #endif
        Group {
            if canPlay {
                Button(action: play) {
                    Label(loc.localized("liveTv.watch"), systemImage: "play.fill")
                }
            }
            if let onSchedule {
                Button(action: onSchedule) {
                    Label(loc.localized("liveTv.schedule"), systemImage: "calendar")
                }
            }
            if let store, let toasts {
                let isFavourite = store.favourites.isFavorite(channel)
                Button {
                    Task { await store.favourites.toggle(channel, using: appState, toasts: toasts, loc: loc) }
                } label: {
                    Label(loc.localized(isFavourite ? "detail.favorite.remove" : "detail.favorite.add"),
                          systemImage: isFavourite ? "star.fill" : "star")
                }
            }
        }
    }

    /// The same playback as a tap on the card: the channel list for zapping,
    /// the « Chaînes » panel and the player's star, at the live edge.
    private func play() {
        let title = LiveChannelNavigation.title(for: channel)
        #if os(tvOS)
        coordinator?.play(
            itemId: channel.id, title: title,
            previousEpisode: navigation.previous, nextEpisode: navigation.next,
            episodeNavigator: navigation.navigator,
            liveChannels: provider,
            using: appState
        )
        #else
        cardActions?.present(playback: CardPlaybackRequest(
            itemId: channel.id, title: title, startTime: nil,
            previousEpisode: navigation.previous, nextEpisode: navigation.next,
            episodeNavigator: navigation.navigator,
            liveChannels: provider
        ))
        #endif
    }
}

#if os(iOS)
/// The iOS lift: the channel's logo tile alone, at a fixed size.
private struct LiveChannelMenuPreview: View {
    let name: String
    let logoURL: URL?

    var body: some View {
        LiveChannelLogoTile(name: name, logoURL: logoURL, cornerRadius: 0)
            .frame(width: 200)
    }
}
#endif
