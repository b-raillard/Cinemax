import Foundation

/// VoiceOver strings for the VLC player's UIKit HUD.
///
/// Built once per player from a `localize` closure — the presenter passes
/// `loc.localized`, the tests an explicit fr / en bundle — so the labels can be
/// asserted non-empty and localized without a live engine, and without writing
/// the app-wide language setting a parallel test might read.
///
/// **Every icon-only HUD control reads its label from here.** Two were wrong
/// before this existed: the iOS ±10 s buttons announced « Passer l'intro » /
/// « Passer le générique » (they borrowed the skip-SEGMENT keys, a different
/// control), and play/pause carried no label at all.
struct PlayerHUDAccessibility {
    let skipBack: String
    let skipForward: String
    let play: String
    let pause: String
    let loading: String
    let scrubBar: String
    let previousEpisode: String
    let nextEpisode: String
    let audio: String
    let subtitles: String
    let speed: String
    let pictureInPicture: String
    let stats: String
    let close: String
    /// Previous / next on a live channel: they zap, they do not change episode.
    let previousChannel: String
    let nextChannel: String
    /// The « EN DIRECT » badge, read in words rather than spelled out.
    let liveBadge: String
    /// The « Chaînes » button of a channel's HUD (it opens the channel list).
    let channels: String
    /// « Direct » behind the live edge — the whole action, « Revenir au direct ».
    let returnToLive: String
    /// The channel's star (iOS HUD): the ACTION it performs, as the glyph says.
    let addFavourite: String
    let removeFavourite: String
    private let positionFormat: String
    private let behindLiveFormat: String
    private let programmeFormat: String

    init(localize: (String) -> String) {
        skipBack = String(format: localize("player.a11y.skipBack"), PlayerSkipConfig.intervalSeconds)
        skipForward = String(format: localize("player.a11y.skipForward"), PlayerSkipConfig.intervalSeconds)
        play = localize("player.a11y.play")
        pause = localize("player.a11y.pause")
        loading = localize("player.a11y.loading")
        scrubBar = localize("player.scrubBar")
        previousEpisode = localize("player.previousEpisode")
        nextEpisode = localize("player.nextEpisode")
        audio = localize("player.audio")
        subtitles = localize("player.subtitles")
        speed = localize("player.speed")
        pictureInPicture = localize("player.pip")
        stats = localize("player.stats")
        close = localize("action.done")
        positionFormat = localize("player.a11y.position")
        previousChannel = localize("player.live.previousChannel")
        nextChannel = localize("player.live.nextChannel")
        liveBadge = localize("player.live.badge.a11y")
        channels = localize("player.live.channels.a11y")
        programmeFormat = localize("player.live.programme.a11y")
        returnToLive = localize("player.live.return.a11y")
        behindLiveFormat = localize("player.live.behind.a11y")
        addFavourite = localize("player.live.favourite.add")
        removeFavourite = localize("player.live.favourite.remove")
    }

    /// Every control label — what `PlayerAccessibilityTests` walks.
    var controlLabels: [String] {
        [skipBack, skipForward, play, pause, loading, scrubBar, previousEpisode,
         nextEpisode, audio, subtitles, speed, pictureInPicture, stats, close,
         previousChannel, nextChannel, liveBadge, channels, returnToLive,
         addFavourite, removeFavourite]
    }

    /// The badge and the bar behind the live edge — « 1 minute et 24 secondes
    /// de retard sur le direct », words rather than « −1:24 ».
    func behindLive(_ spokenOffset: String) -> String {
        String(format: behindLiveFormat, spokenOffset)
    }

    /// The live programme bar — « Programme, de 20:30 à 22:05 ».
    func programme(start: String, end: String) -> String {
        String(format: programmeFormat, start, end)
    }

    /// The scrub control's VoiceOver value — « 12 minutes et 4 secondes sur
    /// 1 heure et 45 minutes ». `total` is `nil` while the runtime is unknown.
    func position(elapsed: String, total: String?) -> String {
        guard let total else { return elapsed }
        return String(format: positionFormat, elapsed, total)
    }
}

/// Which chapter the playhead is in — drives the `.selected` trait on the
/// chapter strip, so VoiceOver can say where in the film the viewer is, the
/// way the option panel's rows already say which track is playing.
enum PlayerChapterSelection {
    /// Index of the last chapter starting at or before `positionTicks`, `nil`
    /// when there are no chapters. A position before the first start counts as
    /// the first chapter (a film whose chapter 1 begins a few seconds in).
    static func currentIndex(startTicks: [Int], positionTicks: Int) -> Int? {
        guard !startTicks.isEmpty else { return nil }
        return startTicks.lastIndex(where: { $0 <= positionTicks }) ?? 0
    }
}

/// Single source of truth for the ±N-second skip interval used by EVERY
/// in-app skip affordance (double-tap, ±N buttons, tvOS scrub bar, the
/// center skip glyph). Set to **10 s** to match the system Picture-in-Picture
/// overlay: AVKit hands SwiftVLC's `PiPController` a system-fixed skip
/// interval (±10 s for sample-buffer PiP) that apps cannot override, so the
/// only way to keep PiP and normal mode consistent is to align normal mode
/// to it. SF Symbols only exist for discrete values (…10/.15/.30…) — keep
/// `intervalSeconds` to one of those.
enum PlayerSkipConfig {
    static let intervalSeconds: Int = 10
    static var backwardSymbol: String { "gobackward.\(intervalSeconds)" }
    static var forwardSymbol: String { "goforward.\(intervalSeconds)" }
}
