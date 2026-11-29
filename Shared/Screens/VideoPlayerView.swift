import SwiftUI
import OSLog
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "Playback")

// MARK: - Video Player View (iOS entry point)

struct VideoPlayerView: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.autoPlayNextEpisode) private var autoPlayNextEpisode: Bool = SettingsKey.Default.autoPlayNextEpisode
    @AppStorage(SettingsKey.render4K) private var render4K: Bool = SettingsKey.Default.render4K
    @AppStorage(SettingsKey.forceNativeAVPlayer) private var forceNativeAVPlayer: Bool = SettingsKey.Default.forceNativeAVPlayer

    let itemId: String
    let title: String
    var startTime: Double? = nil
    var previousEpisode: EpisodeRef? = nil
    var nextEpisode: EpisodeRef? = nil
    var episodeNavigator: EpisodeNavigator? = nil
    /// Version override from the detail screen's version row. `nil` ⇒ let
    /// `MediaSourceQuality` rank the item's sources and pick.
    var mediaSourceId: String? = nil
    /// Handed to the presenter: runs once, when playback has really started
    /// here (`PlayLink.onStart`, « Reprendre ici »).
    var onPlaybackStarted: (@MainActor () -> Void)?
    /// A live TV channel's list, re-fetched on demand — `nil` for anything
    /// else. Its presence alone sends the playback to the VLC presenter
    /// (`PlayerEngineChoice.presenterEngine(… openedAsChannel:)`).
    var liveChannels: LiveChannelProvider?

    #if os(iOS)
    @State private var presenter: NativeVideoPresenter?
    // VLC presenter for the online stream path.
    @State private var vlcStreamPresenter: VLCStreamPresenter?
    @State private var didPresent = false
    /// Bumped by Retry so the negotiation re-runs through `.task(id:)`, which
    /// SwiftUI cancels when the cover closes — an unstructured `Task` would
    /// outlive the ✕ and present a player over whatever is on screen by then.
    @State private var attempt = 0
    /// Whether this shell is still on screen — a present that waits behind
    /// another player's (`PlayerPresentation`) re-asks it, so a shell closed
    /// with ✕ meanwhile gets no player (review M-1).
    @State private var presence = ShellPresence()
    /// Optional on purpose: a presentation that re-injects its environment by
    /// hand and forgets this one must cost a rating request, never a crash.
    @Environment(ReviewPromptTracker.self) private var reviewPrompt: ReviewPromptTracker?
    /// A channel's star in the player goes through the ONE favourites owner
    /// (`LiveTvStore.favourites`). Optional on purpose, like `reviewPrompt`: a
    /// host that re-injects its environment by hand and forgets them costs the
    /// star, never a crash.
    @Environment(LiveTvStore.self) private var liveTv: LiveTvStore?
    @Environment(ToastCenter.self) private var toasts: ToastCenter?
    #endif

    @State private var errorMessage: String?

    var body: some View {
        // The player host — layout-bound, see `CinemaDynamicType`. (The VLC
        // HUD itself is UIKit with fixed point sizes, which Dynamic Type never
        // reaches.)
        playerBody.layoutBoundDynamicType()
    }

    @ViewBuilder
    private var playerBody: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            #if os(iOS)
            // iOS: present AVPlayerViewController full-screen modally
            if let error = errorMessage {
                iOSErrorView(error: error)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.5)
                    Text(loc.localized("player.preparing"))
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
            #else
            // tvOS: VideoPlayerView is normally bypassed — playback goes through
            // VideoPlayerCoordinator. This branch can still be reached if a
            // future code path mounts VideoPlayerView directly, so render a
            // styled error card matching the iOS pattern instead of leaking a
            // raw NSError string onto a black screen.
            if let error = errorMessage {
                tvOSErrorView(error: error)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.5)
                    Text(loc.localized("player.preparing"))
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
            #endif
        }
        #if os(iOS)
        .overlay(alignment: .topTrailing) {
            // Escape hatch, not a feature: this loading shell is normally
            // covered by the presented player within a beat, but on the
            // opt-in native-AVPlayer path, starting PiP makes
            // `PlayerHostingVC.shouldFireOnDismiss` return `false` — `dismiss()`
            // is never called, and this `fullScreenCover` shell (no toolbar,
            // no swipe) is what the user is left looking at. Shown whenever
            // there's no error to keep it unobtrusive rather than reasoning
            // about which loading moment is "the stuck one".
            if errorMessage == nil {
                iosLoadingCloseButton
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        // A player opening cancels a rating request still waiting out its
        // 1 s delay — see `ReviewPromptTracker.playerDidOpen`.
        .onAppear {
            presence.isOnScreen = true
            reviewPrompt?.playerDidOpen()
        }
        .onDisappear { presence.isOnScreen = false }
        .task(id: attempt) { await startIOSPlayback() }
        #endif
    }

    // MARK: - iOS Playback

    #if os(iOS)
    /// The star of a channel opened with its list; `nil` for anything else.
    private var liveFavourites: LivePlayerFavourites? {
        guard liveChannels != nil, let liveTv, let toasts else { return nil }
        return LivePlayerFavourites(store: liveTv, appState: appState, toasts: toasts, loc: loc)
    }

    private func startIOSPlayback() async {
        guard !didPresent else { return }
        guard let userId = appState.currentUserId else {
            errorMessage = loc.localized("error.sessionExpired")
            return
        }

        do {
            let bitrate = render4K ? 120_000_000 : 20_000_000
            let engine = PlayerEngineChoice.negotiationEngine(forceNative: forceNativeAVPlayer)
            let info: PlaybackInfo
            if engine == .vlc {
                // Default online path: VLC DirectPlays the raw file (no server
                // transcode → no freeze, 4K/HEVC/Dolby Vision preserved).
                // The account's track choices (VLC only — the native engine
                // keeps the server's picks), merged in while the stream
                // negotiates, bounded; after the LAN probe, like `negotiate`, so
                // it never dials a route about to be dropped.
                let api = appState.apiClient
                await ServerRouteController.shared.awaitPendingProbe()
                async let tracksSynced: Void = TrackPreferenceSync.pull(
                    api: api, userId: userId, store: TrackPreferenceStore(defaults: .standard)
                )
                info = try await negotiate(userId: userId, bitrate: bitrate, engine: .vlc)
                await tracksSynced
            } else {
                info = try await negotiate(userId: userId, bitrate: bitrate, engine: .native)
            }
            guard !Task.isCancelled else {
                abandonNegotiation(info)
                return
            }
            // The presenter is chosen once the server has answered: a live TV
            // channel always opens in VLC, whatever engine negotiated it — the
            // native presenter knows no live stream (`PlayerEngineChoice`).
            let presenterEngine = PlayerEngineChoice.presenterEngine(
                forceNative: forceNativeAVPlayer, isLive: info.isLive, openedAsChannel: liveChannels != nil || info.isChannel
            )
            #if DEBUG
            logger.info("iOS play: engine=\(engine.rawValue), presenter=\(presenterEngine.rawValue), method=\(info.playMethod.rawValue), url=\(redactedURL(info.url))")
            #endif
            if presenterEngine == .vlc {
                let v = VLCStreamPresenter(
                    itemId: itemId, title: title, startTime: startTime,
                    previousEpisode: previousEpisode, nextEpisode: nextEpisode,
                    episodeNavigator: episodeNavigator,
                    apiClient: appState.apiClient, userId: userId,
                    autoPlayNext: autoPlayNextEpisode, maxBitrate: bitrate,
                    imageBuilder: appState.imageBuilder, loc: loc,
                    accountPreferences: UserPlaybackPreferences(configuration: appState.currentUser?.configuration),
                    liveChannels: liveChannels,
                    liveFavourites: liveFavourites,
                    onDismiss: { closeShell() }
                )
                v.onPlaybackStarted = onPlaybackStarted
                v.isStillWanted = { [presence] in presence.isOnScreen }
                vlcStreamPresenter = v
                didPresent = true
                v.present(info: info)
                return
            }

            let p = NativeVideoPresenter(
                itemId: itemId, title: title, startTime: startTime,
                previousEpisode: previousEpisode, nextEpisode: nextEpisode,
                episodeNavigator: episodeNavigator,
                apiClient: appState.apiClient, userId: userId,
                maxBitrate: bitrate, loc: loc,
                autoPlayNextEpisode: autoPlayNextEpisode,
                imageBuilder: appState.imageBuilder,
                onDismiss: { closeShell() }
            )
            p.onPlaybackStarted = onPlaybackStarted
            p.isStillWanted = { [presence] in presence.isOnScreen }
            presenter = p
            didPresent = true
            p.present(info: info)
        } catch {
            // Closed while negotiating: there is no screen left to show it on.
            guard !Task.isCancelled else { return }
            logger.error("iOS playback error: \(error.localizedDescription)")
            errorMessage = loc.userFacingMessage(for: error)
        }
    }

    /// The player went away: close this shell. A player closed because a NEW
    /// playback replaced it (`PlayerPresentation.isReplacingPlayer`) does not
    /// count as « a player was closed » for the rating request — that runs
    /// after the new shell's `playerDidOpen`, and would raise the request
    /// over the new player (review M-2).
    private func closeShell() {
        if !PlayerPresentation.isReplacingPlayer { reviewPrompt?.playerDidClose() }
        dismiss()
    }

    /// `getPlaybackInfo`, run to completion even when this shell's `.task` is
    /// cancelled (✕, swipe): awaiting an unstructured task's value does not
    /// forward the cancellation. Cancelled mid-POST, the request itself threw
    /// `URLError.cancelled` while the server had already opened the session —
    /// a live stream or transcode nobody would ever close (review of 3619595).
    /// Finishing it hands `abandonNegotiation` the ids to release.
    private func negotiate(userId: String, bitrate: Int, engine: VideoPlaybackEngine) async throws -> PlaybackInfo {
        let api = appState.apiClient
        let itemId = itemId
        // A resume opens the source that owns the position (M2-15).
        let mediaSourceId = CardPlayTargetResolver.sourceToOpen(
            itemId: itemId, explicitSourceId: mediaSourceId, startTime: startTime
        )
        return try await Task {
            // A LAN probe in flight decides the base the client dials (bounded
            // by its own timeout): never negotiate on a route about to change.
            await ServerRouteController.shared.awaitPendingProbe()
            return try await api.getPlaybackInfo(
                itemId: itemId, userId: userId, maxBitrate: bitrate, engine: engine,
                mediaSourceId: mediaSourceId
            )
        }.value
    }

    /// The user closed this shell (✕, swipe) while `getPlaybackInfo` was in
    /// flight. The negotiation cannot be interrupted, so it can still land
    /// after the cover is gone — presenting then would open a player the user
    /// had just dismissed, over whatever screen they went back to. Nothing
    /// will ever send a stop report for this session, so hand the server's
    /// resources back here (same pair as the presenters' abandon path).
    private func abandonNegotiation(_ info: PlaybackInfo) {
        logger.info("iOS play: closed during negotiation — not presenting")
        PlayerPresentation.releaseServerSession(info, client: appState.apiClient)
    }

    /// Matches the player HUD's own close control
    /// (`VLCStreamPresenter.buildIOSTransport`'s `closeButton`) — white glyph
    /// on a translucent black capsule, `.white` hardcoded because the video
    /// player is one of the few surfaces allowed to (see design-system RULE).
    private var iosLoadingCloseButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: CinemaScale.pt(14), weight: .bold))
                .foregroundStyle(.white)
                .padding(CinemaScale.pt(9))
                .background(Color.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .padding(CinemaSpacing.spacing4)
        .accessibilityLabel(loc.localized("action.done"))
    }

    private func iOSErrorView(error: String) -> some View {
        VStack(spacing: CinemaSpacing.spacing3) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: CinemaScale.pt(48)))
                .foregroundStyle(CinemaColor.error)
            Text(error)
                .font(CinemaFont.body)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            CinemaButton(title: loc.localized("action.retry"), style: .ghost) {
                didPresent = false
                errorMessage = nil
                attempt &+= 1
            }
            .frame(width: 160)
        }
    }
    #endif

    #if os(tvOS)
    /// Mirror of `iOSErrorView` for the tvOS fallback path. Same shape, larger
    /// type for couch-distance reading. No retry — tvOS playback is owned by
    /// `VideoPlayerCoordinator`, so the only sensible action here is to back
    /// out via the Menu button.
    private func tvOSErrorView(error: String) -> some View {
        VStack(spacing: CinemaSpacing.spacing4) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: CinemaScale.pt(64)))
                .foregroundStyle(CinemaColor.error)
            Text(error)
                .font(CinemaFont.body)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 600)
                .padding(.horizontal, 48)
            Text(loc.localized("player.tvOS.dismissHint"))
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.outlineVariant)
        }
    }
    #endif
}

#if os(iOS)
/// `VideoPlayerView.presence`: a reference, so the presenter's
/// `isStillWanted` reads the shell's CURRENT state, not a copy.
@MainActor
private final class ShellPresence {
    var isOnScreen = true
}
#endif
