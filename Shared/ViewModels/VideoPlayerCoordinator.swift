import SwiftUI
import AVKit
import OSLog
import UIKit
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "Playback")

// MARK: - Video Player Coordinator (tvOS)

/// Coordinates playback on tvOS. Fetches the stream URL via the API client,
/// then presents the native AVPlayerViewController via NativeVideoPresenter.
#if os(tvOS)
@MainActor @Observable
final class VideoPlayerCoordinator {
    @ObservationIgnored
    @AppStorage(SettingsKey.render4K) private var render4K: Bool = SettingsKey.Default.render4K
    @ObservationIgnored
    @AppStorage(SettingsKey.autoPlayNextEpisode) private var autoPlayNextEpisode: Bool = SettingsKey.Default.autoPlayNextEpisode
    @ObservationIgnored
    @AppStorage(SettingsKey.forceNativeAVPlayer) private var forceNativeAVPlayer: Bool = SettingsKey.Default.forceNativeAVPlayer

    var localizationManager: LocalizationManager?
    /// The favourites' ONE owner and the toast center its toggle reports
    /// through — set with `localizationManager`; a channel played with its
    /// list gets its star in the player from them. `nil` ⇒ no star.
    var liveTv: LiveTvStore?
    var toasts: ToastCenter?
    /// Retained so the presenter isn't deallocated during playback.
    private var presenter: NativeVideoPresenter?
    /// VLC engine presenter (default online path). Same lifetime contract.
    private var vlcPresenter: VLCStreamPresenter?
    private var playTask: Task<Void, Never>?
    /// Monotonic counter used to identify the current play session. Incremented each
    /// time `play()` starts a new session, so a stale `onDismiss` firing after a
    /// second `play()` (e.g. dismiss delegate arriving late) can't nil out the
    /// replacement presenter.
    private var currentGeneration: UInt = 0

    /// Bumped every time a player this coordinator presented goes away.
    ///
    /// **This is a signal for closing a HOST presentation, never a data-refresh
    /// hook.** A dismissal is a poor proxy for "something changed" — that is
    /// what the tier-2 `.cinemaxItemUserDataChanged` notification is for, and
    /// the removal of the old `lastDismissedAt` is exactly that lesson. The one
    /// legitimate reader is a modal that exists only to carry a playback: when
    /// the playback ends, so should it.
    private(set) var playerDismissals: Int = 0

    /// Bumped when a `play()` ends WITHOUT a player — the negotiation threw and
    /// the error alert went up instead. Same contract as `playerDismissals`: a
    /// host-presentation signal, never a refresh hook. Its one reader is the
    /// fiche that held a spinner for an inbound channel playback.
    private(set) var playbackFailures: Int = 0

    var maxBitrate: Int { render4K ? 120_000_000 : 20_000_000 }

    func play(
        itemId: String, title: String, startTime: Double? = nil,
        previousEpisode: EpisodeRef? = nil, nextEpisode: EpisodeRef? = nil,
        episodeNavigator: EpisodeNavigator? = nil,
        /// Version override from the detail screen's version row. `nil` ⇒ let
        /// `MediaSourceQuality` rank the item's sources and pick.
        mediaSourceId: String? = nil,
        /// Runs once, when playback has really started (the presenter's first
        /// confirmed open) — « Reprendre ici » stops the other device then.
        onPlaybackStarted: (@MainActor () -> Void)? = nil,
        /// A live TV channel's list, re-fetched on demand — `nil` for anything
        /// else. Its presence alone sends the playback to the VLC presenter
        /// (`PlayerEngineChoice.presenterEngine(… openedAsChannel:)`).
        liveChannels: LiveChannelProvider? = nil,
        using appState: AppState
    ) {
        guard let loc = localizationManager else {
            logger.error("VideoPlayerCoordinator: localizationManager not set")
            return
        }
        let bitrate = maxBitrate
        let apiClient = appState.apiClient
        let liveFavourites: LivePlayerFavourites? = {
            guard liveChannels != nil, let liveTv, let toasts else { return nil }
            return LivePlayerFavourites(store: liveTv, appState: appState, toasts: toasts, loc: loc)
        }()
        playTask?.cancel()
        // Drop any previous presenter reference before starting a new session, so a
        // stuck presenter (onDismiss never fired — crash, hardware back, edge cases)
        // doesn't linger on the coordinator indefinitely.
        presenter = nil
        vlcPresenter = nil
        let forceNative = forceNativeAVPlayer
        let engine = PlayerEngineChoice.negotiationEngine(forceNative: forceNative)
        let useVLC = engine == .vlc
        currentGeneration &+= 1
        let generation = currentGeneration
        playTask = Task { [self] in
            guard let userId = appState.currentUserId else {
                logger.error("VideoPlayerCoordinator: not authenticated")
                return
            }
            do {
                // Never negotiate on a route about to be abandoned: a LAN probe
                // in flight (bounded by its own timeout) decides the base.
                await ServerRouteController.shared.awaitPendingProbe()
                // Superseded while waiting for the probe: negotiate nothing —
                // a stale negotiation would hold a channel's stream open while
                // the newer one asks for it (a one-stream tuner refuses).
                guard self.currentGeneration == generation else { return }
                // The account's track choices, merged in while the stream
                // negotiates (bounded) — the player reads the device's copy.
                // VLC only: the native engine keeps the server's picks.
                async let tracksSynced: Void = useVLC
                    ? TrackPreferenceSync.pull(api: apiClient, userId: userId, store: TrackPreferenceStore(defaults: .standard))
                    : ()
                // In an unstructured task whose value is awaited, as iOS's
                // `VideoPlayerView.negotiate` does: a second `play()` cancels
                // this one, and a cancelled POST threw after the server had
                // opened the session (a channel's live stream: +1 consumer for
                // good). Let it land; the stale guards below release it.
                let sourceToOpen = CardPlayTargetResolver.sourceToOpen(
                    itemId: itemId, explicitSourceId: mediaSourceId, startTime: startTime
                )
                let info = try await Task {
                    try await apiClient.getPlaybackInfo(
                        itemId: itemId, userId: userId, maxBitrate: bitrate, engine: engine,
                        mediaSourceId: sourceToOpen
                    )
                }.value
                await tracksSynced
                // The presenter is chosen once the server has answered: a live
                // TV channel always opens in VLC, whatever engine negotiated
                // it — the native presenter knows no live stream.
                let presenterEngine = PlayerEngineChoice.presenterEngine(
                    forceNative: forceNative, isLive: info.isLive, openedAsChannel: liveChannels != nil || info.isChannel
                )
                #if DEBUG
                logger.info("tvOS play: engine=\(engine.rawValue), presenter=\(presenterEngine.rawValue), method=\(info.playMethod.rawValue), url=\(redactedURL(info.url))")
                #endif
                if presenterEngine == .vlc {
                    let v = VLCStreamPresenter(
                        itemId: itemId, title: title, startTime: startTime,
                        previousEpisode: previousEpisode, nextEpisode: nextEpisode,
                        episodeNavigator: episodeNavigator,
                        apiClient: apiClient, userId: userId,
                        autoPlayNext: autoPlayNextEpisode, maxBitrate: bitrate,
                        imageBuilder: appState.imageBuilder, loc: loc,
                        accountPreferences: UserPlaybackPreferences(configuration: appState.currentUser?.configuration),
                        liveChannels: liveChannels,
                        liveFavourites: liveFavourites,
                        onDismiss: { [weak self] in
                            guard let self, self.currentGeneration == generation else { return }
                            self.vlcPresenter = nil
                            self.playerDismissals &+= 1
                        }
                    )
                    guard self.currentGeneration == generation else {
                        self.releaseSupersededNegotiation(info, apiClient: apiClient)
                        return
                    }
                    v.onPlaybackStarted = onPlaybackStarted
                    // Re-asked if the present has to wait behind another
                    // player's: a newer `play()` wins (review M-1).
                    v.isStillWanted = { [weak self] in self?.currentGeneration == generation }
                    self.vlcPresenter = v
                    v.present(info: info)
                    return
                }
                let p = NativeVideoPresenter(
                    itemId: itemId, title: title, startTime: startTime,
                    previousEpisode: previousEpisode, nextEpisode: nextEpisode,
                    episodeNavigator: episodeNavigator,
                    apiClient: apiClient, userId: userId,
                    maxBitrate: bitrate, loc: loc,
                    autoPlayNextEpisode: autoPlayNextEpisode,
                    imageBuilder: appState.imageBuilder,
                    onDismiss: { [weak self] in
                        guard let self, self.currentGeneration == generation else { return }
                        self.presenter = nil
                        self.playerDismissals &+= 1
                    }
                )
                guard self.currentGeneration == generation else {
                    self.releaseSupersededNegotiation(info, apiClient: apiClient)
                    return
                }
                p.onPlaybackStarted = onPlaybackStarted
                p.isStillWanted = { [weak self] in self?.currentGeneration == generation }
                self.presenter = p
                p.present(info: info)
            } catch {
                // Surface the failure to the user. Without this, a thrown
                // getPlaybackInfo (no playable media, server 500, network drop,
                // or a Series/Season that never resolves to an Episode) left the
                // Play button looking dead — the #1 "some videos can't be
                // launched" report on tvOS. tvOS never mounts VideoPlayerView, so
                // there's no SwiftUI error surface here; present a native alert.
                logger.error("tvOS playback error: \(error.localizedDescription)")
                guard self.currentGeneration == generation else { return }
                self.playbackFailures &+= 1
                self.presentPlaybackError(loc.userFacingMessage(for: error))
            }
        }
    }

    /// A newer `play()` superseded this one after its negotiation landed: the
    /// info was never handed to a presenter (so no reporter will ever stop
    /// it), and this is its only release — iOS's `abandonNegotiation`. A
    /// channel's live stream is closed (a one-stream tuner would refuse the
    /// next channel otherwise); a film's encoding nobody watches is stopped.
    private func releaseSupersededNegotiation(_ info: PlaybackInfo, apiClient: any PlaybackAPI) {
        logger.notice("tvOS play: superseded during negotiation — session released")
        PlayerPresentation.releaseServerSession(info, client: apiClient)
    }

    /// Presents a native error alert from the top-most view controller. Used by
    /// the play `Task`'s catch — the only user-facing failure surface on tvOS,
    /// where playback is driven by this coordinator rather than `VideoPlayerView`.
    private func presentPlaybackError(_ message: String) {
        guard let loc = localizationManager else { return }
        guard let top = PlayerPresentation.topMostViewController() else { return }
        let alert = UIAlertController(
            title: loc.localized("playback.error.title"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: loc.localized("playback.error.close"), style: .default))
        top.present(alert, animated: true)
    }
}
#endif
