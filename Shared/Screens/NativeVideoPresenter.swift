import UIKit
import AVKit
import AVFoundation
import MediaPlayer
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "Playback")

// MARK: - Native Full-Screen Player Presenter

/// Presents AVPlayerViewController as a full-screen modal from UIKit,
/// so all HUD elements (title, transport controls, done button) are native
/// and show/hide together as one integrated layer.
/// Used on both iOS and tvOS.
@MainActor
final class NativeVideoPresenter {
    private var playerVC: AVPlayerViewController?
    private var playerObservation: NSKeyValueObservation?
    private var itemEndObserver: NSObjectProtocol?
    private var hasRetriedDirectURL = false
    private var playbackInfo: PlaybackInfo?

    // `itemId` / `startTime` are mutable so episode navigation can rebind them;
    // PlaybackReporter.Context reads `self.itemId` each tick, and reportStart
    // uses `self.startTime` to position the new episode.
    private var itemId: String
    private let title: String
    private var startTime: Double?
    /// A position the player was asked to reach and has not reached yet: the
    /// resume point from open until its seek completes (or turns out not to
    /// apply), and the playhead of a track switch until the rebuilt item is
    /// back there. While set, every playback report carries it instead of the
    /// player's clock, which reads 0/NaN until an item is ready — see
    /// `PlaybackReporter.reportableSeconds`.
    private var pendingResumeSeconds: Double?
    /// Bumped whenever `pendingResumeSeconds` is (re)set, and checked by every
    /// seek completion before it clears it: the initial resume seek completes
    /// with `finished == false` when a track switch replaces the item, and must
    /// not clear the switch's own pending position.
    private var pendingResumeGeneration = 0
    private var previousEpisode: EpisodeRef?
    private var nextEpisode: EpisodeRef?
    private let episodeNavigator: EpisodeNavigator?
    private let apiClient: any PlaybackAPI & LibraryAPI & ServerAPI
    private let userId: String
    private let maxBitrate: Int
    private let loc: LocalizationManager
    private let autoPlayNextEpisode: Bool
    private let imageBuilder: ImageURLBuilder
    private let onDismiss: () -> Void
    /// Runs ONCE, at the first `.readyToPlay` — « Reprendre ici » stops the
    /// other device then, never before (see `VLCStreamPresenter.onPlaybackStarted`).
    /// Set before `present`; cleared when it fires.
    var onPlaybackStarted: (@MainActor () -> Void)?
    /// The caller's « is this playback still wanted? » — checked again
    /// when `PlayerPresentation` presents after a wait (another player's
    /// present still pending, a transition): a superseded tvOS `play()` or a
    /// closed iOS shell is refused there, its session released. Set before
    /// `present`.
    var isStillWanted: (@MainActor () -> Bool)?

    // Retained for the lifetime of the asset — AVAssetResourceLoader holds only a weak ref.
    private var manifestLoader = HLSManifestLoader()
    private var backgroundObserver: NSObjectProtocol?

    // Sub-controllers (see Shared/Screens/VideoPlayer/)
    private var playbackReporter: PlaybackReporter!
    private var skipSegments: SkipSegmentController!
    private var sleepTimer: SleepTimerController!
    private var chapters: ChapterController!
    private var endOfSeries: EndOfSeriesOverlayController!
    private var remoteCommands: RemoteCommandController!
    private var nowPlaying: NowPlayingInfoController!
    /// Our slot in `RemotePlaystateRouter` (inbound pause / seek / stop from
    /// another Jellyfin session). Handed back in `cleanup()`; a stale token is
    /// ignored by the router.
    private var remotePlaystateToken = 0

    // Track state
    private var audioTracks: [MediaTrackInfo] = []
    private var subtitleTracks: [MediaTrackInfo] = []
    private var currentAudioIndex: Int? = nil
    private var currentSubtitleIndex: Int? = nil

    // Shared periodic time observer. Fans out to SkipSegmentController.onTick
    // and PlaybackReporter.onTick from startProgressReporting.
    private var timeObserver: Any?

    // End-of-series — `currentSeriesName` is written by ChapterController after
    // it fetches the full item; read by the itemEnd observer when auto-play ends.
    private var currentSeriesName: String?

    // Debug: jump to last 15 seconds button
    private var skipToEndButton: UIButton?

    #if os(tvOS)
    /// Retained delegate — AVPlayerViewControllerDelegate is used on tvOS to detect
    /// modal dismissal (Menu button). On iOS we use the PlayerHostingVC wrapper instead.
    private var dismissDelegate: TVDismissDelegate?
    #endif
    /// `finishPlayback` has run: a dismissal reported by two paths (a
    /// replacement and the delegate / host) tears down once.
    private var didFinishPlayback = false
    /// Keeps this presenter alive for its registered replacement teardown
    /// until `finishPlayback` — its owner (the tvOS coordinator, the iOS
    /// shell's state) drops it as soon as a new playback starts, BEFORE the
    /// new `presentPlayer` sweeps it: held weakly, the old film got no stop
    /// report, and its transcode ran on (review I-2). The registry's key is
    /// the player controller (weak), and this is cleared at the finish, so
    /// no cycle outlives the playback.
    private let replacementHold = ReplacementHold()
    #if os(iOS)
    /// Retained delegate — used on iOS for Picture-in-Picture lifecycle
    /// (modal dismiss is still detected via PlayerHostingVC).
    private var iosPlayerDelegate: IOSPlayerDelegate?
    fileprivate var isInPictureInPicture = false
    /// Set by the restore handler so `didStopPictureInPicture` can distinguish
    /// "user tapped restore → re-present" from "user closed PiP → cleanup".
    fileprivate var didRestoreFromPiP = false
    #endif

    init(
        itemId: String, title: String, startTime: Double?,
        previousEpisode: EpisodeRef?, nextEpisode: EpisodeRef?,
        episodeNavigator: EpisodeNavigator?,
        apiClient: any PlaybackAPI & LibraryAPI & ServerAPI, userId: String,
        maxBitrate: Int, loc: LocalizationManager,
        autoPlayNextEpisode: Bool,
        imageBuilder: ImageURLBuilder,
        onDismiss: @escaping () -> Void
    ) {
        self.itemId = itemId
        self.title = title
        self.startTime = startTime
        self.previousEpisode = previousEpisode
        self.nextEpisode = nextEpisode
        self.episodeNavigator = episodeNavigator
        self.apiClient = apiClient
        self.userId = userId
        self.maxBitrate = maxBitrate
        self.loc = loc
        self.autoPlayNextEpisode = autoPlayNextEpisode
        self.imageBuilder = imageBuilder
        self.onDismiss = onDismiss

        self.playbackReporter = PlaybackReporter(
            apiClient: apiClient, context: { [weak self] in
                guard let self, let info = self.playbackInfo else { return nil }
                return .init(itemId: self.itemId, info: info, player: self.playerVC?.player)
            },
            pendingResume: { [weak self] in self?.pendingResumeSeconds }
        )
        self.pendingResumeSeconds = (startTime ?? 0) > 0 ? startTime : nil
        self.pendingResumeGeneration = 1
        self.skipSegments = SkipSegmentController(
            apiClient: apiClient, loc: loc,
            playerVCProvider: { [weak self] in self?.playerVC }
        )
        // PiP gating is iOS-only — `isInPictureInPicture` lives in the iOS
        // arm of the `#if os(tvOS)` block above. On tvOS the controller's
        // default provider (`{ false }`) is correct because tvOS has no PiP.
        #if os(iOS)
        self.sleepTimer = SleepTimerController(
            loc: loc,
            playerVCProvider: { [weak self] in self?.playerVC },
            onStopPlayback: { [weak self] in self?.playerVC?.dismiss(animated: true) },
            isInPictureInPictureProvider: { [weak self] in self?.isInPictureInPicture ?? false }
        )
        #else
        self.sleepTimer = SleepTimerController(
            loc: loc,
            playerVCProvider: { [weak self] in self?.playerVC },
            onStopPlayback: { [weak self] in self?.playerVC?.dismiss(animated: true) }
        )
        #endif
        self.chapters = ChapterController(
            apiClient: apiClient, userId: userId, imageBuilder: imageBuilder, loc: loc
        )
        self.endOfSeries = EndOfSeriesOverlayController(
            loc: loc,
            playerVCProvider: { [weak self] in self?.playerVC },
            onDone: { [weak self] in self?.playerVC?.dismiss(animated: true) }
        )
        self.remoteCommands = RemoteCommandController(
            onNavigate: { [weak self] ref in self?.navigateToEpisode(ref) },
            onTogglePlayPause: { [weak self] in self?.toggleAVPlayerPlayback() }
        )
        self.nowPlaying = NowPlayingInfoController(
            apiClient: apiClient, userId: userId,
            imageBuilder: imageBuilder, authToken: nil
        )
    }

    /// Called by `RemoteCommandController` when the system play/pause command
    /// fires (Siri Remote dedicated button, Lock Screen, CarPlay).
    /// `AVPlayerViewController` already handles the on-screen transport-bar
    /// play/pause press itself; this covers the case where the system delivers
    /// the press out-of-band (no focused control or HUD hidden).
    private func toggleAVPlayerPlayback() {
        guard let player = playerVC?.player else { return }
        setAVPlayerPlaying(player.timeControlStatus != .playing, player: player)
    }

    /// Plays or pauses and re-syncs the Now Playing widget at once rather than
    /// on the next 1 s tick. Shared by the system play/pause command and
    /// inbound remote Playstate.
    private func setAVPlayerPlaying(_ play: Bool, player: AVPlayer) {
        if play { player.play() } else { player.pause() }
        nowPlaying.update(
            elapsed: player.currentTime().seconds,
            duration: currentItemDurationSeconds(),
            rate: player.rate > 0 ? 1.0 : 0.0
        )
    }

    /// Finite duration of the current `AVPlayerItem` in seconds, or nil for
    /// live / not-yet-loaded items. Helper shared by the now-playing update
    /// callers so we don't repeat the `isFinite` guard at every site.
    private func currentItemDurationSeconds() -> Double? {
        guard let d = playerVC?.player?.currentItem?.duration.seconds,
              d.isFinite, d > 0 else { return nil }
        return d
    }

    /// Applies a transport command another Jellyfin session sent this device
    /// (#176). `RemotePlaystateRouter` has already refused it inside a Watch
    /// Together group — moot on this engine, which never joins one. Returns
    /// whether the command was applied, for the router's log line.
    private func applyRemotePlaystate(_ command: RemotePlaystateCommand) -> Bool {
        guard let player = playerVC?.player else { return false }
        switch command.kind {
        case .pause:
            setAVPlayerPlaying(false, player: player)
        case .unpause:
            setAVPlayerPlaying(true, player: player)
        case .playPause:
            setAVPlayerPlaying(player.timeControlStatus != .playing, player: player)
        case .seek:
            guard let ticks = command.seekPositionTicks, player.currentItem != nil else { return false }
            // The resume path's own clamp: never past `duration − 1 s`, and a
            // position of 0 (or below) means the start.
            let requested = Double(ticks) / 10_000_000
            let target = Self.safeResumeSeconds(requested, duration: currentItemDurationSeconds() ?? .nan) ?? 0
            player.seek(
                to: CMTime(seconds: target, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero
            )
        case .stop:
            // The player's own dismissal, so the dismiss detection (iOS
            // `PlayerHostingVC` / tvOS delegate) owns the stop report and
            // cleanup. Asked of the PRESENTING controller (for the iOS child
            // player that is its host's presenter): an alert stacked on the
            // player — the sleep timer's « Toujours là ? » — would otherwise
            // absorb the dismissal and leave the player standing.
            #if os(tvOS)
            // tvOS: a programmatic dismissal never reaches the delegate's
            // `playerViewControllerDidEndDismissalTransition` (bench 27/11:
            // no stop report, the film played on, and the next PlayNow of the
            // same item was ignored) — the teardown runs from the completion,
            // once (`finishPlayback`'s latch).
            (playerVC?.presentingViewController ?? playerVC)?.dismiss(animated: true) { [weak self] in
                self?.finishPlayback()
            }
            #else
            (playerVC?.presentingViewController ?? playerVC)?.dismiss(animated: true)
            #endif
        case .nextTrack:
            guard episodeNavigator != nil, let next = nextEpisode else { return false }
            navigateToEpisode(next)
        case .previousTrack:
            guard episodeNavigator != nil, let previous = previousEpisode else { return false }
            navigateToEpisode(previous)
        }
        return true
    }

    /// The diagnostics export's `last_playback` line (see `PlaybackDiagnostics`).
    /// AVKit has no loopback proxy, hence no route.
    private func recordPlaybackDiagnostics(_ info: PlaybackInfo) {
        PlaybackDiagnostics.record(
            engine: "native", playMethod: info.playMethod, container: info.sourceContainer, route: nil
        )
    }

    func present(info: PlaybackInfo) {
        // Same checks as the VLC presenter (NEW-1): no window, or a presenter
        // off-window, refuses — the info released, since no stop report will
        // ever close it — and a player already presented is REPLACED, never
        // stacked on (`PlayerPresentation.presentPlayer`).
        let onDismiss = onDismiss
        PlayerPresentation.presentPlayer(
            "NativeVideoPresenter", info: info, client: apiClient,
            isWanted: isStillWanted,
            onRefused: { onDismiss() },
            // Strong, as the VLC presenter's: a replacement presents in a
            // dismissal's completion.
            build: { self.makeController(info: info) }
        )
    }

    /// The dismissal's one teardown — the tvOS delegate, the iOS host's
    /// `viewWillDisappear` and a replacement (`PlayerPresentation`) all land
    /// here, and only the first runs it: a programmatic dismissal of the tvOS
    /// `AVPlayerViewController` is not known to reach its delegate, so the
    /// replacement calls it itself.
    @discardableResult
    private func finishPlayback() -> Bool {
        guard !didFinishPlayback else { return false }
        didFinishPlayback = true
        replacementHold.presenter = nil
        playbackReporter.reportStop()
        cleanup()
        onDismiss()
        return true
    }

    private func makeController(info: PlaybackInfo) -> UIViewController {
        self.playbackInfo = info

        // Store track state
        self.audioTracks = info.audioTracks
        self.subtitleTracks = info.subtitleTracks
        self.currentAudioIndex = info.selectedAudioIndex
        self.currentSubtitleIndex = info.selectedSubtitleIndex
        recordPlaybackDiagnostics(info)

        // Start with nil item — native player chrome appears immediately while
        // we fetch and filter the HLS manifest in the background.
        let avPlayer = AVPlayer(playerItem: nil)
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        avPlayer.allowsExternalPlayback = true
        avPlayer.usesExternalPlaybackWhileExternalScreenIsActive = true

        let vc = AVPlayerViewController()
        vc.player = avPlayer
        vc.showsPlaybackControls = true
        #if os(iOS)
        // Suppress native text recognition ("Show Text") — iOS only API.
        vc.allowsVideoFrameAnalysis = false
        // PiP — defaults to true since iOS 14 but set explicitly to make the
        // intent obvious. `canStartPictureInPictureAutomaticallyFromInline`
        // triggers PiP when the user backgrounds the app mid-playback.
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        self.playerVC = vc
        remoteCommands.attach(previous: previousEpisode, next: nextEpisode, hasNavigator: episodeNavigator != nil)
        remotePlaystateToken = RemotePlaystateRouter.shared.register { [weak self] command in
            self?.applyRemotePlaystate(command) ?? false
        }
        nowPlaying.setAuthToken(playbackInfo?.authToken)
        nowPlaying.attach(itemId: itemId, title: title, durationSeconds: nil)
        setupTrackMenus()
        setupBackgroundObserver()

        #if os(tvOS)
        // tvOS: present AVPlayerViewController directly — embedding as a child VC causes
        // internal constraint conflicts and playback errors on tvOS.
        // Use AVPlayerViewControllerDelegate to detect dismissal (Menu button).
        let delegate = TVDismissDelegate()
        delegate.onDismiss = { [weak self] in self?.finishPlayback() }
        self.dismissDelegate = delegate
        vc.delegate = delegate
        vc.modalPresentationStyle = .fullScreen
        replacementHold.presenter = self
        PlayerPresentation.registerPlayer(vc) { [replacementHold] in
            replacementHold.presenter?.finishPlayback() ?? false
        }
        let presented: UIViewController = vc
        #else
        // iOS: wrap in PlayerHostingVC for dismiss detection via viewWillDisappear.
        // The same wrapper is also reused by `restoreFromPiP` when the user taps
        // the PiP overlay's restore button.
        let pipDelegate = IOSPlayerDelegate()
        pipDelegate.presenter = self
        self.iosPlayerDelegate = pipDelegate
        vc.delegate = pipDelegate

        let presented: UIViewController = makeIOSHostingVC(for: vc)
        #endif

        // Create the player item and hand it to the player.
        // For transcode streams, makePlayerItem uses HLSManifestLoader (AVAssetResourceLoader)
        // to intercept the manifest and strip subtitle/CC renditions before AVKit parses it.
        let st = startTime
        // `avPlayer` is captured explicitly: the status observer below holds it
        // weakly, which Swift 6.4 flags when the enclosing capture is implicit.
        Task { [weak self, avPlayer] in
            // The session must be `.playback` before we hand a player item to AVKit,
            // otherwise AirPlay routing drops audio when the iPhone silent switch is
            // on or the screen locks during a cast. Runs off the main thread (see
            // `PlaybackAudioSession`) — the modal is already presented above, so the
            // hop delays only the item attachment, never the player chrome.
            //
            // `playerVC` (set before this Task) is the liveness sentinel, checked on
            // BOTH sides of the hop: `cleanup()` nils it but can't reach the local
            // `avPlayer`, so resuming after a dismiss would attach an item and `play()`
            // an orphaned player — audio with no UI, and a re-activated session the
            // queued `deactivate()` just tore down. Checking before the hop also keeps
            // the activation from being enqueued behind that `deactivate()`.
            guard self?.playerVC != nil else { return }
            await PlaybackAudioSession.activate()
            guard let self, self.playerVC != nil else { return }
            let playerItem = self.makePlayerItem(for: info)
            applyTitleMetadata(to: playerItem, title: self.title)

            playerObservation = playerItem.observe(\.status) { [weak self, weak avPlayer] item, _ in
                Task { @MainActor in
                    switch item.status {
                    case .readyToPlay:
                        self?.notePlaybackStarted()
                        if let st, let target = Self.safeResumeSeconds(st, duration: item.duration.seconds) {
                            let generation = self?.pendingResumeGeneration
                            avPlayer?.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                          toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                                Task { @MainActor in self?.clearPendingResume(ifGeneration: generation) }
                            }
                        } else {
                            self?.pendingResumeSeconds = nil
                        }
                    case .failed:
                        logger.error("AVPlayer failed: \(item.error?.localizedDescription ?? "unknown")")
                        #if os(iOS)
                        if let self, let avPlayer {
                            self.retryWithDirectURL(player: avPlayer, startTime: st)
                        }
                        #else
                        self?.showPlaybackErrorAlert(error: item.error)
                        #endif
                    default: break
                    }
                }
            }

            avPlayer.replaceCurrentItem(with: playerItem)
            avPlayer.play()
            self.playbackReporter.reportStart(startTime: self.startTime)
            startProgressReporting()
            observeItemEnd(playerItem)
            self.skipSegments.load(for: self.itemId)
            self.chapters.fetchAndApply(
                itemId: self.itemId,
                playerItem: playerItem,
                token: self.playbackInfo?.authToken,
                onSeriesNameResolved: { [weak self] name in self?.currentSeriesName = name }
            )
            self.sleepTimer.startIfNeeded()
            showSkipToEndButtonIfDebugEnabled()
        }
        // Presented by `PlayerPresentation` as soon as this returns, in the
        // same main-actor turn — before the Task above runs.
        return presented
    }

    /// The first item is ready: playback is really happening HERE. One-shot —
    /// the direct-URL fallback and every episode swap reach `.readyToPlay` again.
    private func notePlaybackStarted() {
        guard let started = onPlaybackStarted else { return }
        onPlaybackStarted = nil
        started()
    }

    /// Clears the pending report position, unless a newer one replaced it
    /// since the seek that is completing was issued.
    private func clearPendingResume(ifGeneration generation: Int?) {
        guard generation == pendingResumeGeneration else { return }
        pendingResumeSeconds = nil
    }

    // MARK: - Direct URL Fallback (iOS)

    #if os(iOS)
    /// When `HLSManifestLoader` (custom-scheme `AVAssetResourceLoaderDelegate`) fails with
    /// errors like -12881, retry playback using the direct HLS URL without manifest interception.
    /// Subtitles may show raw ASS tags, but playback works.
    ///
    /// When the route changed since the negotiation (the NEGOTIATED URL is not
    /// on the origin the client dials now, `apiClient.currentDialURL()`), the
    /// stream is re-negotiated on the current route first — reopening the dead
    /// host would fail again. Still bounded to ONE retry by `hasRetriedDirectURL`.
    private func retryWithDirectURL(player: AVPlayer, startTime: Double?) {
        guard let info = playbackInfo, !hasRetriedDirectURL else { return }
        hasRetriedDirectURL = true
        // The NEGOTIATED url against the base dialled now: at home both are on
        // the LAN origin (no re-negotiation); after leaving home the dial is
        // the identity and the LAN-negotiated session is re-negotiated.
        guard PlaybackRetryPolicy.routeChanged(negotiated: info.url, currentDial: apiClient.currentDialURL()) else {
            playDirect(info, player: player, startTime: startTime)
            return
        }
        logger.info("Native retry: route changed (now \(ServerRouteController.shared.route.rawValue, privacy: .public)), re-negotiating")
        let gen = navGeneration
        Task { [weak self] in
            guard let self else { return }
            let fresh: PlaybackInfo
            do {
                fresh = try await self.apiClient.getPlaybackInfo(
                    itemId: self.itemId, userId: self.userId, maxBitrate: self.maxBitrate,
                    engine: .native, mediaSourceId: info.mediaSourceId
                )
            } catch {
                logger.error("Native retry: re-negotiation failed")
                guard gen == self.navGeneration, self.playerVC?.player === player else { return }
                self.showPlaybackErrorAlert(error: error)
                return
            }
            // Dismissed or moved to another episode meanwhile: the session just
            // negotiated is nobody's.
            guard gen == self.navGeneration, self.playerVC?.player === player else {
                PlayerPresentation.releaseServerSession(fresh, client: self.apiClient)
                return
            }
            // No stop report will ever name the replaced negotiation.
            if let replaced = self.playbackInfo {
                PlayerPresentation.releaseServerSession(replaced, client: self.apiClient)
            }
            self.playbackInfo = fresh
            self.audioTracks = fresh.audioTracks
            self.subtitleTracks = fresh.subtitleTracks
            self.currentAudioIndex = fresh.selectedAudioIndex
            self.currentSubtitleIndex = fresh.selectedSubtitleIndex
            self.recordPlaybackDiagnostics(fresh)
            self.setupTrackMenus()
            self.playDirect(fresh, player: player, startTime: startTime)
        }
    }

    /// The direct-URL item (no `HLSManifestLoader` — the thing that failed).
    private func playDirect(_ info: PlaybackInfo, player: AVPlayer, startTime: Double?) {
        logger.info("Retrying playback without HLSManifestLoader (direct URL fallback)")
        let url = playURL(for: info.url)
        let playerItem: AVPlayerItem
        if let token = info.authToken {
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "MediaBrowser Token=\(token)"]
            ])
            playerItem = AVPlayerItem(asset: asset)
        } else {
            playerItem = AVPlayerItem(url: url)
        }
        playerItem.preferredForwardBufferDuration = 30
        applyTitleMetadata(to: playerItem, title: title)

        playerObservation?.invalidate()
        playerObservation = playerItem.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in
                switch item.status {
                case .readyToPlay:
                    self?.notePlaybackStarted()
                    if let st = startTime, let target = Self.safeResumeSeconds(st, duration: item.duration.seconds) {
                        let generation = self?.pendingResumeGeneration
                        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                            Task { @MainActor in self?.clearPendingResume(ifGeneration: generation) }
                        }
                    } else {
                        self?.pendingResumeSeconds = nil
                    }
                case .failed:
                    logger.error("AVPlayer failed on direct URL fallback: \(item.error?.localizedDescription ?? "unknown")")
                    // Both HLS with manifest loader and direct URL failed — nothing else to try.
                    self?.showPlaybackErrorAlert(error: item.error)
                default: break
                }
            }
        }

        if let obs = itemEndObserver {
            NotificationCenter.default.removeObserver(obs)
            itemEndObserver = nil
        }
        player.replaceCurrentItem(with: playerItem)
        player.play()
        observeItemEnd(playerItem)
    }
    #endif

    // MARK: - Track Menus (native transport bar)

    /// Injects audio options into the native transport bar.
    ///
    /// On tvOS, `transportBarCustomMenuItems` is a first-class public API.
    /// On iOS, it's marked `API_UNAVAILABLE(ios)` in the Swift SDK but exists
    /// at runtime on iOS 16+ — reached via the Objective-C runtime.
    private func setupTrackMenus() {
        guard let vc = playerVC else { return }
        var items: [UIMenuElement] = []

        // Episode navigation buttons — appear as tappable icons in the transport bar
        if previousEpisode != nil, episodeNavigator != nil {
            items.append(UIAction(
                title: loc.localized("accessibility.previousEpisode"),
                image: UIImage(systemName: "backward.end.fill")
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let prev = self.previousEpisode else { return }
                    self.navigateToEpisode(prev)
                }
            })
        }

        if nextEpisode != nil, episodeNavigator != nil {
            items.append(UIAction(
                title: loc.localized("accessibility.nextEpisode"),
                image: UIImage(systemName: "forward.end.fill")
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let next = self.nextEpisode else { return }
                    self.navigateToEpisode(next)
                }
            })
        }

        if audioTracks.count > 1 {
            let current = currentAudioIndex
            items.append(UIMenu(
                title: loc.localized("player.audio"),
                image: UIImage(systemName: "speaker.wave.2"),
                children: audioTracks.map { track in
                    UIAction(title: track.label, state: track.id == current ? .on : .off) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            await self?.switchTracks(audioIndex: track.id, subtitleIndex: self?.currentSubtitleIndex)
                        }
                    }
                }
            ))
        }

        // Debug: jump to the last 15 seconds. Lives in the transport bar custom menu
        // (rather than as a free-floating UIView overlay) so the tvOS focus engine
        // can actually reach it via the Siri Remote.
        if UserDefaults.standard.bool(forKey: SettingsKey.debugShowSkipToEnd) {
            items.append(UIAction(
                title: loc.localized("debug.skipToEnd"),
                image: UIImage(systemName: "forward.end.alt.fill")
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.seekToLast15Seconds()
                }
            })
        }

        // Subtitles are handled natively by AVKit via WebVTT HLS renditions in the manifest.
        // No custom subtitle menu injection needed — AVKit shows ONE unified Subtitles entry.
        // On iOS, HLSManifestLoader strips ASS/SSA tags from the WebVTT subtitle segments.
        // On tvOS, AVAssetResourceLoaderDelegate doesn't work so ASS tags may appear.

        applyTransportBarItems(items, to: vc)
    }

    private func applyTransportBarItems(_ items: [UIMenuElement], to vc: AVPlayerViewController) {
        #if os(tvOS)
        vc.transportBarCustomMenuItems = items
        #else
        let sel = NSSelectorFromString("setTransportBarCustomMenuItems:")
        guard vc.responds(to: sel) else { return }
        vc.setValue(items, forKey: "transportBarCustomMenuItems")
        #endif
    }

    private func switchTracks(audioIndex: Int?, subtitleIndex: Int?) async {
        guard let vc = playerVC, let player = vc.player else { return }
        // Where the rebuilt item must land: a resume not reached yet (a switch
        // made before the first `readyToPlay`) wins over the clock, which
        // still reads 0 then.
        let clock = player.currentTime().seconds
        let currentTime = pendingResumeSeconds ?? (clock.isFinite ? clock : 0)

        guard let info = try? await apiClient.getPlaybackInfo(
            itemId: itemId, userId: userId, maxBitrate: maxBitrate,
            audioStreamIndex: audioIndex, subtitleStreamIndex: subtitleIndex
        ) else {
            logger.error("NativeVideoPresenter: track switch failed for audio=\(String(describing: audioIndex)) sub=\(String(describing: subtitleIndex))")
            return
        }

        self.playbackInfo = info
        self.currentAudioIndex = audioIndex ?? info.selectedAudioIndex
        self.currentSubtitleIndex = subtitleIndex ?? info.selectedSubtitleIndex
        self.audioTracks = info.audioTracks
        self.subtitleTracks = info.subtitleTracks
        recordPlaybackDiagnostics(info)

        let playerItem = makePlayerItem(for: info)
        applyTitleMetadata(to: playerItem, title: self.title)

        if let obs = itemEndObserver {
            NotificationCenter.default.removeObserver(obs)
            itemEndObserver = nil
        }
        playerObservation?.invalidate()
        // Reports during the rebuild carry the position being restored.
        pendingResumeSeconds = currentTime > 0 ? currentTime : nil
        pendingResumeGeneration += 1
        let generation = pendingResumeGeneration
        playerObservation = playerItem.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in
                guard item.status == .readyToPlay else { return }
                guard currentTime > 0 else {
                    self?.clearPendingResume(ifGeneration: generation)
                    return
                }
                player.seek(
                    to: CMTime(seconds: currentTime, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero
                ) { [weak self] _ in
                    Task { @MainActor in self?.clearPendingResume(ifGeneration: generation) }
                }
                player.play()
            }
        }

        player.replaceCurrentItem(with: playerItem)
        startProgressReporting()
        observeItemEnd(playerItem)
        setupTrackMenus()
    }

    // MARK: - Episode Navigation

    /// Bumped by every `navigateToEpisode`: two quick Next presses used to run
    /// two negotiations whose results both applied, in arrival order — the
    /// screen could land on the FIRST episode asked for, with the reporter
    /// bound to whichever finished last (audit 2026-09-22, B11).
    private var navGeneration = 0

    private func navigateToEpisode(_ ep: EpisodeRef, isAutoplay: Bool = false) {
        guard let navigator = episodeNavigator, let vc = playerVC else { return }
        navGeneration += 1
        let gen = navGeneration
        Task { [self] in
            playbackReporter.reportStop(reason: .episodeSwap)
            // Neighbors resolve synchronously (pure index lookups); this
            // presenter owns the negotiation, with the Apple device profile.
            let negotiated: PlaybackInfo?
            var failure: Error?
            do {
                negotiated = try await apiClient.getPlaybackInfo(itemId: ep.id, userId: userId, maxBitrate: maxBitrate)
            } catch {
                negotiated = nil
                failure = error
            }
            guard let (prev, next) = navigator(ep.id), let info = negotiated else {
                self.handleFailedEpisodeNav(gen: gen, isAutoplay: isAutoplay, error: failure)
                return
            }
            // Superseded by a newer nav, or dismissed, while negotiating.
            guard gen == self.navGeneration, self.playerVC != nil else { return }
            cleanupPlayer()
            self.hasRetriedDirectURL = false
            self.playbackInfo = info
            // Rebind identity so PlaybackReporter (via its context closure) and
            // reportStart below operate on the new episode, not the initial one.
            // New episodes always start at 0 — the resume `startTime` only applies
            // to the first item presented.
            self.itemId = ep.id
            self.startTime = nil
            self.pendingResumeSeconds = nil
            self.previousEpisode = prev
            self.nextEpisode = next
            self.audioTracks = info.audioTracks
            self.subtitleTracks = info.subtitleTracks
            self.currentAudioIndex = info.selectedAudioIndex
            self.currentSubtitleIndex = info.selectedSubtitleIndex
            self.recordPlaybackDiagnostics(info)

            // The episode we're leaving can have died during a device sleep, which
            // also deactivated the session — re-assert it before AVKit gets the new
            // item, or the autoplay comes back with no audio route. `playerVC` is the
            // liveness sentinel, checked on BOTH sides of the hop: `cleanup()` nils it
            // but can't reach the `vc`/`avPlayer` captured here, so resuming after a
            // dismiss would resurrect playback — and checking before the hop keeps the
            // activation from being enqueued behind that teardown's `deactivate()`
            // (a dismiss can already have landed during the `getPlaybackInfo`
            // await above — the navigator itself no longer awaits anything).
            guard self.playerVC != nil else { return }
            await PlaybackAudioSession.activate()
            guard self.playerVC != nil, gen == self.navGeneration else { return }

            let playerItem = makePlayerItem(for: info)
            applyTitleMetadata(to: playerItem, title: ep.title)

            let avPlayer = AVPlayer(playerItem: playerItem)
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            vc.player = avPlayer
            remoteCommands.attach(previous: previousEpisode, next: nextEpisode, hasNavigator: episodeNavigator != nil)
            nowPlaying.setAuthToken(playbackInfo?.authToken)
            nowPlaying.attach(itemId: ep.id, title: ep.title, durationSeconds: nil)
            setupTrackMenus()              // refreshes native "..." menu for new episode

            playerObservation?.invalidate()
            playerObservation = playerItem.observe(\.status) { item, _ in
                Task { @MainActor in
                    if item.status == .failed {
                        logger.error("AVPlayer failed on episode nav: \(item.error?.localizedDescription ?? "unknown")")
                    }
                }
            }

            avPlayer.play()
            playbackReporter.reportStart(startTime: self.startTime)
            startProgressReporting()
            observeItemEnd(playerItem)
            skipSegments.load(for: ep.id)
            chapters.fetchAndApply(
                itemId: ep.id,
                playerItem: playerItem,
                token: self.playbackInfo?.authToken,
                onSeriesNameResolved: { [weak self] name in self?.currentSeriesName = name }
            )
            // Episode navigation restarts the sleep timer (keeps playback "session" alive).
            sleepTimer.startIfNeeded()
            showSkipToEndButtonIfDebugEnabled()
        }
    }

    /// The negotiation for the next episode failed after the stop of the one
    /// on screen had already gone out. Same split as the VLC path's
    /// `handleFailedEpisodeNav`: a manual press leaves the current episode
    /// playing, so its server session is re-opened at the live position (or
    /// its progress and resume point would stay frozen at the press); an
    /// autoplay hand-off has nothing left playing, so it ends on the error
    /// alert instead of a silent, finished player.
    private func handleFailedEpisodeNav(gen: Int, isAutoplay: Bool, error: Error? = nil) {
        guard gen == navGeneration, let player = playerVC?.player else { return }
        logger.error("Native episode nav: negotiation failed (autoplay=\(isAutoplay, privacy: .public))")
        // An earlier nav may already have torn the old item down and then been
        // superseded by this one: nothing is left playing, which is the
        // autoplay case in all but name (adversarial review, 2026-09-22).
        if isAutoplay || player.currentItem == nil {
            showPlaybackErrorAlert(error: error)
            return
        }
        let position = player.currentTime().seconds
        playbackReporter.reportStart(startTime: position.isFinite ? position : nil)
    }

    // MARK: - Metadata

    private func applyTitleMetadata(to item: AVPlayerItem, title: String) {
        let meta = AVMutableMetadataItem()
        meta.identifier = .commonIdentifierTitle
        meta.value = title as NSString
        item.externalMetadata = [meta]
    }

    /// Validates a resume position before seeking. Guards against a non-finite
    /// position (corrupt `playbackPositionTicks` → NaN/∞ would make an invalid
    /// `CMTime` and stall AVPlayer on a black screen) and clamps a stale tick
    /// that points past the end of a re-transcoded/shorter item back to just
    /// before the end. Returns `nil` when there's nothing meaningful to seek to.
    nonisolated static func safeResumeSeconds(_ position: Double, duration: Double) -> Double? {
        guard position.isFinite, position > 0 else { return nil }
        if duration.isFinite, duration > 1 {
            return min(position, duration - 1)
        }
        return position
    }

    // MARK: - Shared Time Observer
    //
    // Single periodic observer (1 s) that fans out to segment skip detection and
    // playback progress reporting. The reporter applies a 10-tick throttle.

    private func startProgressReporting() {
        removeTimeObserver()
        playbackReporter.resetTicking()
        guard let player = playerVC?.player else { return }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.skipSegments.onTick(currentTime: time.seconds)
                self.playbackReporter.onTick()
                let engineRate = Double(self.playerVC?.player?.rate ?? 0)
                // Frames are flowing — release the chapter thumbnails parked by
                // `ChapterController.fetchAndApply` so their GETs don't compete
                // with the stream's own opening (the `pendingChapterThumbnails`
                // lesson from the VLC path). One-shot on the controller's side,
                // so no guard is needed here.
                if engineRate > 0 { self.chapters.startDeferredMarkers() }
                self.nowPlaying.update(
                    elapsed: time.seconds,
                    duration: self.currentItemDurationSeconds(),
                    rate: engineRate > 0 ? 1.0 : 0.0
                )
            }
        }
    }

    private func observeItemEnd(_ item: AVPlayerItem) {
        if let obs = itemEndObserver { NotificationCenter.default.removeObserver(obs) }
        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let autoPlay = UserDefaults.standard.object(forKey: SettingsKey.autoPlayNextEpisode) as? Bool ?? SettingsKey.Default.autoPlayNextEpisode
                // Diagnostics: the four inputs that decide between autoplay,
                // the end-of-series card and doing nothing. Note the native
                // path additionally requires a resolved series name, which the
                // VLC path does not.
                logger.info("""
                    end-branch autoPlay=\(autoPlay, privacy: .public) \
                    hasNext=\(self.nextEpisode != nil, privacy: .public) \
                    hasNavigator=\(self.episodeNavigator != nil, privacy: .public) \
                    seriesName=\(self.currentSeriesName ?? "<nil>", privacy: .public)
                    """)
                if autoPlay, let next = self.nextEpisode, self.episodeNavigator != nil {
                    self.navigateToEpisode(next, isAutoplay: true)
                    return
                }
                if autoPlay, self.episodeNavigator != nil, self.nextEpisode == nil,
                   let seriesName = self.currentSeriesName {
                    // We just finished the last episode of a series while auto-play is on.
                    self.endOfSeries.show(seriesName: seriesName)
                }
            }
        }
    }

    private func removeTimeObserver() {
        if let observer = timeObserver, let player = playerVC?.player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
    }

    // Shared button styling for the debug Skip-to-End pill and the sleep
    // indicator. Skip-intro/credits styling is owned by `SkipSegmentController`.
    private var buttonFontSize: CGFloat {
        #if os(tvOS)
        28
        #else
        16
        #endif
    }

    private var buttonCornerRadius: CGFloat {
        #if os(tvOS)
        14
        #else
        10
        #endif
    }

    private var buttonPaddingH: CGFloat {
        #if os(tvOS)
        32
        #else
        20
        #endif
    }


    // MARK: - Error Recovery

    /// Presents a native UIAlertController with a specific, actionable message when all
    /// playback attempts have failed. Translates common AVFoundation error codes
    /// (-12881 transcode, -12938 network) into human-readable guidance.
    private var isShowingErrorAlert = false

    private func showPlaybackErrorAlert(error: Error?) {
        guard !isShowingErrorAlert, let vc = playerVC else { return }
        isShowingErrorAlert = true
        releaseServerSessionAfterFailure()

        let message = errorMessage(for: error)

        let alert = UIAlertController(
            title: loc.localized("playback.error.title"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: loc.localized("playback.error.close"),
            style: .default,
            handler: { [weak self] _ in
                self?.isShowingErrorAlert = false
                self?.playerVC?.dismiss(animated: true)
            }
        ))
        vc.present(alert, animated: true)
    }

    /// Reached only once `retryWithDirectURL` is exhausted: the PlaybackInfo
    /// negotiation succeeded but no playback will happen, so no stop report will
    /// ever be sent. Hand the server's resources back here instead.
    /// `stopEncoding` fires unconditionally — enough of the stream may have been
    /// pulled for the server to have started a job before failing.
    private func releaseServerSessionAfterFailure() {
        guard let info = playbackInfo else { return }
        PlayerPresentation.releaseServerSession(info, client: apiClient)
    }

    private func errorMessage(for error: Error?) -> String {
        // Refused by the age cap before any stream was negotiated.
        if case JellyfinError.contentRestricted? = error {
            return loc.userFacingMessage(for: JellyfinError.contentRestricted)
        }
        guard let nsError = error as NSError? else {
            return loc.localized("playback.error.generic")
        }
        switch nsError.code {
        case -12881, -12886, -16170:
            return loc.localized("playback.error.transcode")
        case -12938, -1009, -1001, -1004, -1005:
            return loc.localized("playback.error.network")
        default:
            return loc.localized("playback.error.generic")
        }
    }

    // MARK: - Debug: Skip to End

    /// iOS draws a small floating overlay button (top-right) that the user taps directly.
    /// On tvOS the same overlay isn't focusable through the AVPlayerViewController focus
    /// engine — so the action is injected into `transportBarCustomMenuItems` instead
    /// (see `setupTrackMenus`).
    private func showSkipToEndButtonIfDebugEnabled() {
        #if os(tvOS)
        // tvOS path is handled by the transport-bar custom menu; nothing to draw here.
        return
        #else
        let enabled = UserDefaults.standard.bool(forKey: SettingsKey.debugShowSkipToEnd)
        guard enabled else {
            hideSkipToEndButton()
            return
        }
        guard skipToEndButton == nil, let vc = playerVC else { return }

        var config = UIButton.Configuration.plain()
        var attrTitle = AttributedString("  ⏭ End  ")
        attrTitle.font = .systemFont(ofSize: buttonFontSize, weight: .semibold)
        attrTitle.foregroundColor = UIColor.white
        config.attributedTitle = attrTitle
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: buttonPaddingH, bottom: 0, trailing: buttonPaddingH)
        config.background.backgroundColor = UIColor.systemPurple.withAlphaComponent(0.55)
        config.background.cornerRadius = buttonCornerRadius

        let button = UIButton(
            configuration: config,
            primaryAction: UIAction { [weak self] _ in self?.seekToLast15Seconds() }
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        button.alpha = 0.85

        let targetView = vc.view!
        targetView.addSubview(button)

        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: targetView.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            button.topAnchor.constraint(equalTo: targetView.safeAreaLayoutGuide.topAnchor, constant: 12),
            button.heightAnchor.constraint(equalToConstant: 36),
        ])

        skipToEndButton = button
        #endif
    }

    private func hideSkipToEndButton() {
        skipToEndButton?.removeFromSuperview()
        skipToEndButton = nil
    }

    private func seekToLast15Seconds() {
        guard let player = playerVC?.player,
              let item = player.currentItem else { return }
        let duration = item.duration.seconds
        guard duration.isFinite, duration > 15 else { return }
        let target = CMTime(seconds: duration - 15, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: - Helpers

    /// The URL AVPlayer plays for a negotiated `url`: the IDENTITY (public)
    /// URL when `url` is on the active server's LAN address (`nativePlayURL`)
    /// — read from the registry entry, NOT the current dial, so a LAN url is
    /// never played raw once the route has gone back to the identity.
    private func playURL(for url: URL) -> URL {
        let addresses = ServerRouteController.shared.activeAddresses
        return Self.nativePlayURL(url, identity: addresses?.identity, local: addresses?.local)
    }

    /// AVPlayer cannot honour a `ServerTrustDelegate` pin (the LAN address is
    /// https with a pinned self-signed certificate), and trust is never
    /// disabled: a stream on the server's LAN address `local` plays from the
    /// `identity` instead (`ServerRoutePolicy.rewrite`, both base paths
    /// respected), whether or not the LAN is the route dialled now. Anything
    /// else — no LAN address, one equal to the identity, a stream on another
    /// origin — is played as negotiated. Pure (`NativeStreamRouteTests`).
    nonisolated static func nativePlayURL(_ url: URL, identity: URL?, local: URL?) -> URL {
        guard let identity, let local, !ServerRoutePolicy.isSameOrigin(local, identity),
              ServerRoutePolicy.isSameOrigin(url, local) else { return url }
        return ServerRoutePolicy.rewrite(url, identityBase: local, dialBase: identity) ?? url
    }

    private func makePlayerItem(for info: PlaybackInfo) -> AVPlayerItem {
        let item: AVPlayerItem
        let url = playURL(for: info.url)

        #if os(iOS)
        // Route transcoded HLS through HLSManifestLoader to strip CLOSED-CAPTIONS
        // entries and ASS/SSA override tags from WebVTT subtitle segments.
        // On tvOS, AVAssetResourceLoaderDelegate with custom schemes causes -12881 errors
        // when used with AVPlayerViewController — subtitles play with raw ASS tags as a
        // known limitation (Jellyfin's imperfect ASS→WebVTT conversion).
        if info.playMethod == .transcode,
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let originalScheme = components.scheme {
            components.scheme = HLSManifestLoader.schemePrefix + originalScheme
            if let customURL = components.url {
                let asset = AVURLAsset(url: customURL)
                asset.resourceLoader.setDelegate(manifestLoader, queue: manifestLoader.delegateQueue)
                item = AVPlayerItem(asset: asset)
                item.preferredForwardBufferDuration = 30
                return item
            }
        }
        #endif

        if let token = info.authToken {
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "MediaBrowser Token=\(token)"]
            ])
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        item.preferredForwardBufferDuration = 30
        return item
    }

    /// Registered once per presentation and torn down in `cleanup()` — NOT in
    /// `cleanupPlayer()`, which also runs on every episode navigation and used
    /// to leave the 2nd episode onward of a native-path binge with no
    /// background reporting at all. Remove-before-add keeps a second call
    /// idempotent (today `present` is the only caller, and it runs once per
    /// presenter instance — the PiP restore re-hosts the existing
    /// `AVPlayerViewController` instead of re-presenting).
    private func setupBackgroundObserver() {
        removeBackgroundObserver()
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: .cinemaxDidEnterBackground, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.playbackReporter.reportBackgroundProgress()
                self?.playbackReporter.creditEngagementIfQualified()
            }
        }
    }

    private func cleanupPlayer() {
        removeTimeObserver()
        skipSegments.teardown()
        hideSkipToEndButton()
        sleepTimer.teardown()
        chapters.teardown()
        endOfSeries.teardown()
        playerObservation?.invalidate()
        playerObservation = nil
        if let obs = itemEndObserver {
            NotificationCenter.default.removeObserver(obs)
            itemEndObserver = nil
        }
        playerVC?.player?.pause()
        playerVC?.player?.replaceCurrentItem(with: nil)
    }

    private func removeBackgroundObserver() {
        if let obs = backgroundObserver {
            NotificationCenter.default.removeObserver(obs)
            backgroundObserver = nil
        }
    }

    private func cleanup() {
        RemotePlaystateRouter.shared.unregister(remotePlaystateToken)
        remoteCommands.detach()
        nowPlaying.detach()
        if let vc = playerVC { applyTransportBarItems([], to: vc) }
        #if os(tvOS)
        dismissDelegate = nil
        #else
        iosPlayerDelegate = nil
        isInPictureInPicture = false
        didRestoreFromPiP = false
        #endif
        removeBackgroundObserver()
        cleanupPlayer()
        playerVC = nil
        PlaybackAudioSession.deactivate()
    }

    // MARK: - Platform-specific dismiss detection

    #if os(tvOS)
    /// Uses AVPlayerViewControllerDelegate (tvOS-only APIs) to detect when the user
    /// presses Menu to dismiss the player.
    private class TVDismissDelegate: NSObject, AVPlayerViewControllerDelegate, @unchecked Sendable {
        var onDismiss: (@MainActor () -> Void)?

        func playerViewControllerDidEndDismissalTransition(_ playerViewController: AVPlayerViewController) {
            let cb = onDismiss
            Task { @MainActor in cb?() }
        }
    }

    #else
    // MARK: - Picture-in-Picture (iOS)

    /// Builds the modal host that wraps `AVPlayerViewController`. Used both for
    /// initial presentation and for restoring after Picture-in-Picture.
    private func makeIOSHostingVC(for vc: AVPlayerViewController) -> PlayerHostingVC {
        let hostingVC = PlayerHostingVC(playerVC: vc)
        hostingVC.modalPresentationStyle = .fullScreen
        hostingVC.onDismissed = { [weak self] in self?.finishPlayback() }
        // PiP auto-dismisses the modal; suppress the cleanup path while it does.
        hostingVC.shouldFireOnDismiss = { [weak self] in
            !(self?.isInPictureInPicture ?? false)
        }
        // In Picture in Picture the host has left the chain on purpose: a
        // new playback does not end the PiP window (its own exit stays the
        // way), as before.
        replacementHold.presenter = self
        PlayerPresentation.registerPlayer(hostingVC) { [replacementHold] in
            guard let presenter = replacementHold.presenter, !presenter.isInPictureInPicture else { return false }
            return presenter.finishPlayback()
        }
        return hostingVC
    }

    /// Re-present the player when the user taps the PiP overlay's restore button.
    /// AVKit removed `playerVC` from its previous host on PiP start; addChild in
    /// the new host adopts it.
    fileprivate func restoreFromPiP(completion: @escaping (Bool) -> Void) {
        guard let vc = playerVC, let topVC = PlayerPresentation.topMostViewController() else {
            completion(false); return
        }
        // If the modal somehow stayed up (shouldn't happen with default
        // auto-dismiss), there's nothing to re-present.
        guard vc.presentingViewController == nil else {
            completion(true); return
        }
        topVC.present(makeIOSHostingVC(for: vc), animated: true) {
            completion(true)
        }
    }

    /// Handles the AVPlayerViewController PiP lifecycle. Modal dismiss detection
    /// stays with `PlayerHostingVC` — this delegate only flips `isInPictureInPicture`
    /// and runs cleanup when the user closes PiP without restoring.
    /// AVKit invokes these delegate methods on the main thread, so
    /// `MainActor.assumeIsolated` is safe and avoids hopping a non-Sendable
    /// `completionHandler` through a Task. The handler is wrapped in an
    /// `@unchecked Sendable` box so Swift 6's region analysis allows the
    /// capture (the call site is still synchronous on the main thread).
    private struct PiPRestoreHandlerBox: @unchecked Sendable {
        let call: (Bool) -> Void
    }

    private final class IOSPlayerDelegate: NSObject, AVPlayerViewControllerDelegate, @unchecked Sendable {
        weak var presenter: NativeVideoPresenter?

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            MainActor.assumeIsolated {
                presenter?.isInPictureInPicture = true
                presenter?.didRestoreFromPiP = false
            }
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            let handler = PiPRestoreHandlerBox(call: completionHandler)
            MainActor.assumeIsolated {
                guard let presenter else { handler.call(false); return }
                presenter.didRestoreFromPiP = true
                presenter.restoreFromPiP(completion: handler.call)
            }
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            MainActor.assumeIsolated {
                guard let presenter else { return }
                presenter.isInPictureInPicture = false
                if !presenter.didRestoreFromPiP {
                    // The same sequence, through its latch (and releasing
                    // the replacement hold).
                    presenter.finishPlayback()
                }
            }
        }
    }

    /// Wraps AVPlayerViewController on iOS so we can detect modal dismissal
    /// via viewWillDisappear(isBeingDismissed:), which fires when the user taps Done/X.
    private class PlayerHostingVC: UIViewController, @unchecked Sendable {
        var onDismissed: (@MainActor () -> Void)?
        /// Returns false to suppress `onDismissed` for this dismiss event — used
        /// when PiP triggered the modal dismissal so the player keeps playing.
        var shouldFireOnDismiss: (@MainActor () -> Bool)?
        private let playerVC: AVPlayerViewController

        init(playerVC: AVPlayerViewController) {
            self.playerVC = playerVC
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            // On a PiP restore the playerVC may still reference its old (deallocated)
            // parent slot — detach defensively before addChild.
            if playerVC.parent != nil {
                playerVC.willMove(toParent: nil)
                playerVC.view.removeFromSuperview()
                playerVC.removeFromParent()
            }
            addChild(playerVC)
            playerVC.view.frame = view.bounds
            playerVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(playerVC.view)
            playerVC.didMove(toParent: self)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard isBeingDismissed else { return }
            let shouldFire = shouldFireOnDismiss
            let cb = onDismissed
            Task { @MainActor in
                if shouldFire?() ?? true { cb?() }
            }
        }
    }
    #endif
}

/// The strong reference a native presenter lends its replacement teardown
/// (`NativeVideoPresenter.replacementHold`).
@MainActor
private final class ReplacementHold {
    var presenter: NativeVideoPresenter?
}
