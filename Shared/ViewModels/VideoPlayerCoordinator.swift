import SwiftUI
import OSLog
import UIKit
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "Playback")

// MARK: - Video Player Coordinator (tvOS)

/// Coordinates playback on tvOS. Fetches the stream URL via the API client,
/// then presents the VLC player (`VLCStreamPresenter`).
#if os(tvOS)
@MainActor @Observable
final class VideoPlayerCoordinator {
    @ObservationIgnored
    @AppStorage(SettingsKey.render4K) private var render4K: Bool = SettingsKey.Default.render4K
    @ObservationIgnored
    @AppStorage(SettingsKey.autoPlayNextEpisode) private var autoPlayNextEpisode: Bool = SettingsKey.Default.autoPlayNextEpisode

    var localizationManager: LocalizationManager?
    /// The favourites' ONE owner and the toast center its toggle reports
    /// through — set with `localizationManager`; a channel played with its
    /// list gets its star in the player from them. `nil` ⇒ no star.
    var liveTv: LiveTvStore?
    var toasts: ToastCenter?
    /// Retained so the presenter isn't deallocated during playback.
    private var vlcPresenter: VLCStreamPresenter?
    private var playTask: Task<Void, Never>?
    /// Monotonic counter used to identify the current play session. Incremented each
    /// time `play()` starts a new session, so a stale `onDismiss` firing after a
    /// second `play()` (e.g. dismiss delegate arriving late) can't nil out the
    /// replacement presenter. Readable so a card still resolving what to play
    /// can tell that another playback was asked for meanwhile.
    private(set) var currentGeneration: UInt = 0

    /// Bumped every time a player this coordinator presented goes away.
    ///
    /// **This is a signal for closing a HOST presentation, never a data-refresh
    /// hook.** A dismissal is a poor proxy for "something changed" — that is
    /// what the tier-2 `.cinemaxItemUserDataChanged` notification is for, and
    /// the removal of the old `lastDismissedAt` is exactly that lesson. The one
    /// legitimate reader is a modal that exists only to carry a playback: when
    /// the playback ends, so should it.
    private(set) var playerDismissals: Int = 0

    /// The `play()` whose player is still on its way (its `currentGeneration`),
    /// and the same once it has lasted `CardActionPresenter.openingDelay`: what
    /// Menu gives up, and what the button pressed shows (`PlayLink`).
    private(set) var opening: UInt?
    private(set) var slowOpening: UInt?
    /// A card's start still working out WHAT to play, before its `play()`
    /// (`CardPlayback.start`). Menu gives it up too.
    private(set) var resolving: UInt?
    private var resolveCount: UInt = 0
    /// A player is on its way, from the press on.
    var isOpening: Bool { opening != nil || resolving != nil }
    /// A Watch Together session waits for this device's player. Until one is up
    /// or the opening is given up: whichever `play()` comes next — one that
    /// takes over, or « Lecture » again after a failure — its player is the group's.
    private var opensSession = false

    /// Bumped when a `play()` ends WITHOUT a player — given up, or the negotiation threw, or
    /// the server is away, and a message went up instead. Same contract as `playerDismissals`: a
    /// host-presentation signal, never a refresh hook. Its one reader is the
    /// fiche that held a spinner for an inbound channel playback.
    private(set) var playbackFailures: Int = 0

    var playersEnded: Int { playerDismissals &+ playbackFailures }

    /// The last `play()` is over: its player is on screen, its error is up, or
    /// a newer one took over.
    func openingEnded() async { await playTask?.value }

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
        /// else.
        liveChannels: LiveChannelProvider? = nil,
        /// The playback of the group this device is in: given up, it leaves
        /// the group.
        forSession: Bool = false,
        using appState: AppState
    ) {
        guard let loc = localizationManager else {
            logger.error("VideoPlayerCoordinator: localizationManager not set")
            return
        }
        appState.dropPlaybackRequest()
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
        vlcPresenter = nil
        currentGeneration &+= 1
        let generation = currentGeneration
        // A Watch Together group that moves on meanwhile opens its new title:
        // this player, landing after that, would be closed at once.
        let titleCount = SyncPlayController.shared.titleCount
        let isWanted: @MainActor () -> Bool = { [weak self] in
            self?.currentGeneration == generation && SyncPlayController.shared.titleCount == titleCount
        }
        opening = generation
        resolving = nil
        if forSession { opensSession = true }
        // Pressed again after a wait that showed: it still shows, no blink.
        if slowOpening != nil { slowOpening = generation }
        // Beside the negotiation, never in its way.
        Task {
            try? await Task.sleep(for: CardActionPresenter.openingDelay)
            if opening == generation { slowOpening = generation }
        }
        playTask = Task { [self] in
            defer { endOpening(generation) }
            guard let userId = appState.currentUserId else {
                logger.error("VideoPlayerCoordinator: not authenticated")
                return
            }
            guard await ServerAbsence.shared.admits() else {
                if self.currentGeneration == generation { self.playbackFailures &+= 1 }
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
                async let tracksSynced: Void = TrackPreferenceSync.pull(
                    api: apiClient, userId: userId, store: TrackPreferenceStore(defaults: .standard)
                )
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
                        itemId: itemId, userId: userId, maxBitrate: bitrate,
                        mediaSourceId: sourceToOpen
                    )
                }.value
                await tracksSynced
                #if DEBUG
                logger.info("tvOS play: method=\(info.playMethod.rawValue), url=\(redactedURL(info.url))")
                #endif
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
                guard isWanted() else {
                    self.releaseSupersededNegotiation(info, apiClient: apiClient)
                    return
                }
                v.onPlaybackStarted = onPlaybackStarted
                // Re-asked if the present has to wait behind another
                // player's: a newer `play()` wins (review M-1).
                v.isStillWanted = isWanted
                self.vlcPresenter = v
                self.opensSession = false
                v.present(info: info)
            } catch {
                // Surface the failure to the user. Without this, a thrown
                // getPlaybackInfo (no playable media, server 500, network drop,
                // or a Series/Season that never resolves to an Episode) left the
                // Play button looking dead — the #1 "some videos can't be
                // launched" report on tvOS. tvOS never mounts VideoPlayerView, so
                // there's no SwiftUI error surface here; present a native alert.
                logger.error("tvOS playback error: \(error.localizedDescription)")
                guard isWanted() else { return }
                self.playbackFailures &+= 1
                // Nobody there: the message of a press while it is known.
                if ServerOutage(error) != nil {
                    ServerAbsence.shared.refuse()
                } else {
                    self.presentPlaybackError(loc.userFacingMessage(for: error))
                }
            }
        }
    }

    /// A card starts working out what to play. Hand the answer back to
    /// `endResolving`, whatever came of it.
    func beginResolving() -> UInt {
        resolveCount &+= 1
        resolving = resolveCount
        return resolveCount
    }

    func endResolving(_ token: UInt) {
        if resolving == token { resolving = nil }
    }

    /// Gives up the player on its way — Menu, or another tab. As a newer
    /// `play()` does: the negotiation lands, and its session is released. A
    /// card still resolving sees the generation move, and opens nothing.
    func cancelOpening() {
        guard isOpening else { return }
        currentGeneration &+= 1
        resolving = nil
        guard let generation = opening else { return }
        playTask?.cancel()
        playbackFailures &+= 1
        leaveUnopenedSession()
        endOpening(generation)
    }

    private func endOpening(_ generation: UInt) {
        guard opening == generation else { return }
        opening = nil
        slowOpening = nil
    }

    /// No player will come to close: the group would wait for this device's
    /// « Ready » for good. As a closing player does (`playbackDidDismiss`).
    private func leaveUnopenedSession() {
        guard opensSession else { return }
        opensSession = false
        if SyncPlayController.shared.isInGroup { SyncPlayController.shared.playbackDidDismiss() }
    }

    /// Given up, or a newer `play()` superseded this one, after its negotiation landed: the
    /// info was never handed to a presenter (so no reporter will ever stop
    /// it), and this is its only release — iOS's `abandonNegotiation`. A
    /// channel's live stream is closed (a one-stream tuner would refuse the
    /// next channel otherwise); a film's encoding nobody watches is stopped.
    private func releaseSupersededNegotiation(_ info: PlaybackInfo, apiClient: any PlaybackAPI) {
        logger.notice("tvOS play: superseded or given up during negotiation — session released")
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
        alert.addAction(UIAlertAction(title: loc.localized("playback.error.close"), style: .runByMenu(iOS: .default)))
        top.present(alert, animated: true)
    }
}

extension VideoPlayerCoordinator: CardPlayerOpening {}
#endif
