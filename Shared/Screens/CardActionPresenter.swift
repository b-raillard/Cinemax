import SwiftUI
import CinemaxKit

/// What a playback launched from a poster card needs to carry — exactly the
/// arguments `VideoPlayerView` takes. No `mediaSourceId`: version selection is
/// a detail-screen decision (its "Version" row), a card carries no such
/// choice.
struct CardPlaybackRequest: Identifiable {
    let id = UUID()
    let itemId: String
    let title: String
    let startTime: Double?
    let previousEpisode: EpisodeRef?
    let nextEpisode: EpisodeRef?
    let episodeNavigator: EpisodeNavigator?
    /// Runs once, when playback has really started — see `PlayLink.onStart`.
    var onPlaybackStarted: (@MainActor () -> Void)?
    /// A live TV channel's list, re-fetched on demand — what `PlayLink`
    /// carries for a channel (the VLC presenter, the « Chaînes » panel, the
    /// star). `nil` for anything else.
    var liveChannels: LiveChannelProvider?
}

/// The prev / next / navigator trio `PlayLink` already takes, grouped so the
/// menu modifier doesn't have to thread three separate parameters. Home's
/// rails carry it (`resumeNavigation` / `nextUpNavigation`); everywhere else
/// it's `nil` and the player shows no episode-nav buttons — the same
/// degradation already in effect for rails that omit them.
struct CardPlaybackNavigation {
    let previous: EpisodeRef?
    let next: EpisodeRef?
    let navigator: EpisodeNavigator?
    /// Set when the navigation was resolved for a SERIES card: the episode the
    /// trio was built around, to play in place of the series id.
    var episodeId: String?
}

extension CardPlaybackNavigation {
    /// Lifts the tuple `HomeViewModel` already stores in `resumeNavigation` /
    /// `nextUpNavigation`. Spelling the three fields out at the call site made
    /// the same field list appear three times per rail — the tuple's own
    /// declaration, the `PlayLink` arguments, and the menu's — so a field added
    /// to the trio would silently skip whichever copy nobody remembered.
    /// Declared in an extension so the memberwise initializer survives.
    init?(_ nav: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)?) {
        guard let nav else { return nil }
        self.init(previous: nav.previous, next: nav.next, navigator: nav.navigator)
    }
}

/// A playback started from a card by the remote's Play/Pause, remembered so a
/// second press does not start it twice: nothing shows between the press and
/// the player (a series asks for its next episode, then the stream negotiates)
/// and the card keeps the focus all along. Pure.
struct CardRemoteStart: Equatable {
    /// Past this a press starts over, as OK on the card does: an opening the
    /// server holds must not leave the button dead.
    static let patience: Duration = .seconds(10)

    let itemId: String
    /// Players closed + openings failed, when it was started.
    let playersEnded: Int
    let at: ContinuousClock.Instant

    /// Whether a press on `itemId` is this same start, still on its way.
    func covers(itemId: String, playersEnded: Int, at now: ContinuousClock.Instant) -> Bool {
        itemId == self.itemId && playersEnded == self.playersEnded && at.duration(to: now) < Self.patience
    }
}

/// Carries requests a context menu can't present by itself.
///
/// A `contextMenu` hangs off a card living inside a `LazyVGrid` / `LazyHStack`:
/// SwiftUI silently ignores `navigationDestination(item:)` there, and a
/// presentation attached to a lazy child dies with the recycled cell. Same
/// reason and same shape as `AddToPlaylistPresenter` — a minimal model, hosted
/// once on `AppNavigation`.
///
/// **iOS only for `playback`**: on tvOS the menu calls `VideoPlayerCoordinator`
/// directly, which is already a root presenter.
@MainActor
@Observable
final class CardActionPresenter {
    var playback: CardPlaybackRequest?
    var remotePlay: RemotePlayIntent?
    /// Target count known from the last real poll, `nil` until one has
    /// happened. No speculative poll is triggered here.
    var knownRemoteTargetCount: Int?
    /// The Pro gate of « Lire sur… » (`AppNavigation.sharedProAccess`).
    /// `nil` ⇒ ungated (a host with no gate, a preview).
    @ObservationIgnored private let access: ProFeatureAccess?

    init(access: ProFeatureAccess? = nil) {
        self.access = access
    }

    #if os(tvOS)
    @ObservationIgnored private var remoteStart: (start: CardRemoteStart, task: Task<Void, Never>)?

    /// The remote's Play/Pause on a card. The same card pressed again while its
    /// player is on its way is ignored; another card takes over, and the first
    /// one, if it was still resolving, opens nothing.
    func startFromRemote(itemId: String, playersEnded: Int, start: @escaping @MainActor () async -> Void) {
        let now = ContinuousClock.now
        if let remoteStart, remoteStart.start.covers(itemId: itemId, playersEnded: playersEnded, at: now) { return }
        remoteStart?.task.cancel()
        remoteStart = (CardRemoteStart(itemId: itemId, playersEnded: playersEnded, at: now), Task { await start() })
    }
    #endif

    /// The requests as `host` should present them: while the deep-link modal
    /// is up it is the one presenter (the root cannot present over it: the
    /// card menu's « Lecture » did nothing until the fiche was closed) — see
    /// `PresentationHost`.
    func playback(for host: PresentationHost) -> CardPlaybackRequest? {
        host == .modal || !modalIsUp ? playback : nil
    }

    func remotePlay(for host: PresentationHost) -> RemotePlayIntent? {
        host == .modal || !modalIsUp ? remotePlay : nil
    }

    /// Whether the deep-link modal fiche is up — assigned by `MainTabView`
    /// from `deepLinkFallback`, as `SeerrRequestPresenter.modalIsUp`.
    private(set) var modalIsUp = false
    /// The modal came, went or was replaced: the open requests go with it.
    func modalChanged(isUp: Bool) {
        modalIsUp = isUp
        playback = nil
        remotePlay = nil
    }

    /// Playback: NEVER gated (RULE « playback is never paid »).
    func present(playback request: CardPlaybackRequest) {
        playback = request
    }

    /// « Lire sur… » SENDS a command to another device — nothing plays here —
    /// and is a Pro feature: this is its ONE gate site, the funnel of its
    /// three senders (iOS fiche chip, tvOS fiche button, card menu). Refused
    /// ⇒ no picker, the root's Pro sheet instead (`ProFeatureAccess.admit`).
    func present(remotePlay intent: RemotePlayIntent) {
        guard access?.admit(.playOn) ?? true else { return }
        remotePlay = intent
    }
}

#if os(iOS)
/// Hosts the player at the root. `VideoPlayerView` is only a loading shell:
/// the real player is presented on top via a UIKit modal, and dismissing it
/// calls `dismiss()` — which closes this cover just as it would pop a push.
/// Environment objects are re-injected, same as `AddToPlaylistPresentation`.
struct CardPlaybackPresentation: ViewModifier {
    let presenter: CardActionPresenter
    let appState: AppState
    let themeManager: ThemeManager
    let loc: LocalizationManager
    let toast: ToastCenter
    let reviewPrompt: ReviewPromptTracker
    /// The favourites' owner — a channel played from a TV-tab menu gets its
    /// star in the player through it.
    let liveTv: LiveTvStore
    /// `.modal`: hosted inside the deep-link fiche (`MainTabView`), which
    /// then presents instead of the root — see `PresentationHost`.
    var host: PresentationHost = .root

    func body(content: Content) -> some View {
        content.fullScreenCover(item: Binding(
            get: { presenter.playback(for: host) }, set: { presenter.playback = $0 }
        )) { request in
            VideoPlayerView(
                itemId: request.itemId,
                title: request.title,
                startTime: request.startTime,
                previousEpisode: request.previousEpisode,
                nextEpisode: request.nextEpisode,
                episodeNavigator: request.episodeNavigator,
                onPlaybackStarted: request.onPlaybackStarted,
                liveChannels: request.liveChannels
            )
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toast)
            .environment(reviewPrompt)
            .environment(liveTv)
        }
    }
}
#endif
