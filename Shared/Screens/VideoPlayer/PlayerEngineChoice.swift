import CinemaxKit

/// Which engine a playback negotiates with, and which presenter it then opens.
///
/// Two questions, asked at two moments. The NEGOTIATION follows the user's
/// setting (« Lecteur natif »), exactly as before. The PRESENTER is chosen once
/// the server has answered: a live TV channel always opens in the VLC presenter,
/// because only it knows a live stream (zapping, the live edge, a stop that is
/// never an end) — `NativeVideoPresenter` would close the live stream twice on
/// its give-up path. `getPlaybackInfo` already answers a channel with the
/// VLC-shaped forced-HLS profile whatever engine was asked for.
///
/// Both call sites (`VideoPlayerView.startIOSPlayback`,
/// `VideoPlayerCoordinator.play`) go through here; for anything that is not a
/// channel the presenter is the negotiation engine, i.e. nothing changed.
enum PlayerEngineChoice {
    /// The engine to NEGOTIATE with — the user's setting.
    static func negotiationEngine(forceNative: Bool) -> VideoPlaybackEngine {
        forceNative ? .native : .vlc
    }

    /// The presenter to OPEN, once the negotiation answered.
    /// `openedAsChannel`: the caller passed a channel provider. A channel whose
    /// source forgot `isInfiniteStream` still got a VLC-shaped answer (Task 1).
    static func presenterEngine(forceNative: Bool, isLive: Bool, openedAsChannel: Bool) -> VideoPlaybackEngine {
        (!forceNative || isLive || openedAsChannel) ? .vlc : .native
    }
}
