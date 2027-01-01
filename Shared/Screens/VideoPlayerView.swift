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
    /// else.
    var liveChannels: LiveChannelProvider?
    /// The playback of the Watch Together group this device is in: given up
    /// before its player is up, it leaves the group (tvOS:
    /// `VideoPlayerCoordinator.play(forSession:)`).
    var forSession = false
    /// `SyncPlayController.titleCount` when this playback was asked for. Needed
    /// where a push stands between the two: the group may move to yet another
    /// title before this shell appears. `nil` ⇒ read as it appears.
    var syncPlayTitleCount: Int?

    #if os(iOS)
    /// The player — VLC is the only online engine.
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
        // Always dark, whatever the theme: its page is black.
        playerBody.layoutBoundDynamicType().environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var playerBody: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            #if os(iOS)
            // iOS: a loading shell; the VLC player is presented over it.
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
            // covered by the presented player within a beat; if it ever is not
            // (a negotiation that hangs), this `fullScreenCover` shell (no
            // toolbar, no swipe) must still have a way out. Always shown
            // rather than reasoning about which loading moment is "the stuck
            // one"; on an error too, where « Réessayer » was the only control.
            iosLoadingCloseButton
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        // A player opening cancels a rating request still waiting out its
        // 1 s delay — see `ReviewPromptTracker.playerDidOpen`.
        .onAppear {
            presence.isOnScreen = true
            presence.syncPlayTitleCount = syncPlayTitleCount ?? SyncPlayController.shared.titleCount
            reviewPrompt?.playerDidOpen()
        }
        .onDisappear {
            presence.isOnScreen = false
            leaveUnopenedSession()
        }
        .background(ShellWindowProbe(presence: presence))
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
        // Overtaken before it appeared: the request armed is the new title's.
        guard !didPresent, !presence.groupMovedOn else { return }
        appState.dropPlaybackRequest()
        guard let userId = appState.currentUserId else {
            errorMessage = loc.localized("error.sessionExpired")
            return
        }

        do {
            let bitrate = render4K ? 120_000_000 : 20_000_000
            // VLC DirectPlays the raw file (no server transcode → no freeze,
            // 4K/HEVC/Dolby Vision preserved). The account's track choices,
            // merged in while the stream negotiates, bounded; after the LAN
            // probe, like `negotiate`, so it never dials a route about to be
            // dropped.
            let api = appState.apiClient
            await ServerRouteController.shared.awaitPendingProbe()
            async let tracksSynced: Void = TrackPreferenceSync.pull(
                api: api, userId: userId, store: TrackPreferenceStore(defaults: .standard)
            )
            let info = try await negotiate(userId: userId, bitrate: bitrate)
            await tracksSynced
            guard !Task.isCancelled else {
                abandonNegotiation(info)
                return
            }
            #if DEBUG
            logger.info("iOS play: method=\(info.playMethod.rawValue), url=\(redactedURL(info.url))")
            #endif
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
            v.isStillWanted = { [presence] in presence.isOnScreen && !presence.groupMovedOn }
            v.isHostReady = { [presence] in presence.isInWindow }
            v.onRefused = { playerRefused() }
            vlcStreamPresenter = v
            didPresent = true
            v.present(info: info)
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
    /// over the new player (review M-2). Nor does one the Watch Together group
    /// left for another title.
    private func closeShell() {
        if !PlayerPresentation.isReplacingPlayer, !presence.groupMovedOn { reviewPrompt?.playerDidClose() }
        dismiss()
    }

    /// Closed with no player up (still preparing, or on its error): nobody will
    /// send the group this device's « Ready ». A failure alone keeps the place,
    /// for « Réessayer »; a player that was up leaves by itself. Nor when the
    /// group moved to another title meanwhile: its player replaces this shell.
    private func leaveUnopenedSession() {
        guard forSession, !didPresent || errorMessage != nil, !presence.groupMovedOn else { return }
        SyncPlayController.shared.playbackDidDismiss()
    }

    /// Nothing was presented (`PlayerPresentation`, its session released).
    /// Closed meanwhile ⇒ nothing to say. Still here ⇒ an error with « Réessayer »
    /// and ✕, NEVER `dismiss()`: called while SwiftUI was still about to bring
    /// this cover up, it cleared the cover's item, the cover came up all the
    /// same, and no later ✕ had anything left to clear.
    private func playerRefused() {
        guard presence.isOnScreen, !presence.groupMovedOn else { return }
        errorMessage = loc.localized("playback.error.generic")
    }

    /// `getPlaybackInfo`, run to completion even when this shell's `.task` is
    /// cancelled (✕, swipe): awaiting an unstructured task's value does not
    /// forward the cancellation. Cancelled mid-POST, the request itself threw
    /// `URLError.cancelled` while the server had already opened the session —
    /// a live stream or transcode nobody would ever close (review of 3619595).
    /// Finishing it hands `abandonNegotiation` the ids to release.
    private func negotiate(userId: String, bitrate: Int) async throws -> PlaybackInfo {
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
                itemId: itemId, userId: userId, maxBitrate: bitrate,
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
    /// See `VideoPlayerView.syncPlayTitleCount`.
    var syncPlayTitleCount = 0
    /// The Watch Together group moved to another title since: that one's
    /// player replaces this shell.
    var groupMovedOn: Bool { syncPlayTitleCount != SyncPlayController.shared.titleCount }
    weak var probe: UIView?
    /// `onAppear` runs before UIKit brings the cover up (behind a sheet still
    /// closing, for one): the window says when it is really there.
    var isInWindow: Bool { probe?.window != nil }
}

/// An invisible view whose window answers `ShellPresence.isInWindow`.
private struct ShellWindowProbe: UIViewRepresentable {
    let presence: ShellPresence

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        presence.probe = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { presence.probe = view }
}
#endif
