import Foundation
import JellyfinAPI

/// Whether the player should skip a media segment ON ITS OWN, and how.
///
/// The skip button is time-based and memoryless (it reappears whenever the
/// playhead is inside a segment). Auto-skip is the opposite: it acts at most
/// ONCE per segment per media, or a rewind into the intro would loop the
/// viewer straight back out of it. The "already skipped" memory lives with the
/// caller (`skippedSegmentKeys`, reset at each media open); this type only
/// reads it.
///
/// Both toggles are OPT-IN (default off, Settings → Playback): with them off
/// every input maps to `.none` and the player behaves exactly as before.
///
/// Three refusals are load-bearing:
/// - **paused**: a paused playhead sitting in the intro is not "watching the
///   intro"; skipping under a pause would move the picture while nothing is
///   playing.
/// - **SyncPlay group**: the group owns the playhead; a local seek would go out
///   as a server Seek request and drag every participant.
/// - **unknown segment type**: only intro / outro are ever fetched, anything
///   else is left alone rather than guessed at.
///
/// An outro with autoplay armed hands off to the next episode immediately
/// (`.handOffToNext`) instead of seeking to the end and waiting for the engine
/// to report EOF — same destination, one fewer hop through the end-of-media
/// disambiguation — but ONLY when what remains of the media is one the
/// countdown card would admit (`NextUpCountdownPolicy.shouldShowCard`: at most
/// `episodeMaxSeconds` for an episode). A detected outro can open 13 minutes
/// before the end (measured 2026-09-04); handing off there left those minutes
/// unwatched and reported the stop at the outro's start. Outside the cap, and
/// without a next episode, it seeks to the segment's end like an intro — what
/// the engine does with auto-play off — and the ordinary end-of-playback path
/// takes over.
nonisolated enum AutoSkipPolicy {
    enum Action: Equatable {
        case none
        case seekToEnd
        case handOffToNext
    }

    /// The identity of a segment for the "already skipped" memory: type plus
    /// start. `MediaSegmentDto.id` is optional on the wire and two plugins can
    /// disagree on it; type + start is what the viewer experiences.
    static func key(type: MediaSegmentType?, startTicks: Int?) -> String {
        "\(type?.rawValue ?? "?")@\(startTicks ?? -1)"
    }

    /// A next item the outro could hand off to, and what the cap needs to
    /// judge it: what remains of the MEDIA (not of the segment) and whether
    /// it is an episode (a film has no cap — see `NextUpCountdownPolicy`).
    struct HandOff: Equatable {
        var secondsRemaining: Double
        var isEpisode: Bool
    }

    /// - Parameter handOff: `nil` when nothing can be handed off to (auto-play
    ///   off, no next item, the countdown cancelled for this item).
    static func decide(
        segmentType: MediaSegmentType?,
        autoSkipIntro: Bool,
        autoSkipCredits: Bool,
        alreadySkipped: Bool,
        isPlaying: Bool,
        inSyncPlayGroup: Bool,
        handOff: HandOff?
    ) -> Action {
        guard isPlaying, !inSyncPlayGroup, !alreadySkipped else { return .none }
        switch segmentType {
        case .intro:
            return autoSkipIntro ? .seekToEnd : .none
        case .outro:
            guard autoSkipCredits else { return .none }
            guard let handOff,
                  NextUpCountdownPolicy.shouldShowCard(
                      secondsRemaining: handOff.secondsRemaining, isEpisode: handOff.isEpisode
                  ) else { return .seekToEnd }
            return .handOffToNext
        default:
            return .none
        }
    }
}

/// The two toggles, read once per media open by the player.
///
/// Read through `object(forKey:)`, not `bool(forKey:)`: an absent key must
/// resolve to the documented default, and `bool(forKey:)` reads absent as
/// `false` — which happens to match today's default, but the pattern is what
/// `HomeRailPreferences` established and a flipped default must not turn into
/// a silent behaviour change.
nonisolated struct AutoSkipPreferences: Equatable {
    var intro: Bool
    var credits: Bool

    static let off = AutoSkipPreferences(intro: false, credits: false)

    static func current(defaults: UserDefaults = .standard) -> AutoSkipPreferences {
        AutoSkipPreferences(
            intro: defaults.object(forKey: SettingsKey.autoSkipIntro) as? Bool ?? SettingsKey.Default.autoSkipIntro,
            credits: defaults.object(forKey: SettingsKey.autoSkipCredits) as? Bool ?? SettingsKey.Default.autoSkipCredits
        )
    }
}

// MARK: - What a segment puts on screen

/// What the player does about the media segment the playhead is in, asked on
/// every tick: skip it, hold everything behind the opening screen, or show the
/// next-up card, else the skip button.
nonisolated enum SkipSegmentPresentation: Equatable {
    case autoSkip(AutoSkipPolicy.Action)
    /// Nothing is shown, hidden or decided on this tick.
    case unchanged
    case nextUpCard
    case skipButton

    struct State {
        var segmentType: MediaSegmentType?
        var autoSkip: AutoSkipPreferences
        var alreadySkipped: Bool
        /// False too while a seek is still settling: the playhead reported
        /// inside the segment may be the echo of a target the engine has not
        /// reached yet.
        var isPlaying: Bool
        var inSyncPlayGroup: Bool
        /// Auto-play is on, there is a next item and its countdown was not
        /// cancelled for this one.
        var canChain: Bool
        /// What remains of the MEDIA, not of the segment: the hand-off obeys
        /// the countdown card's cap (see `AutoSkipPolicy`).
        var secondsRemaining: Double
        var isEpisode: Bool
        var openingOnScreen: Bool
        var isLive: Bool
    }

    /// The first segment holding the playhead, with its end in seconds. A
    /// segment stops counting 1 s before its end.
    static func activeSegment(in segments: [MediaSegmentDto], at time: Double) -> (segment: MediaSegmentDto, end: Double)? {
        for segment in segments {
            let start = Double(segment.startTicks ?? 0) / 10_000_000
            let end = Double(segment.endTicks ?? 0) / 10_000_000
            if end > start, time >= start, time < end - 1 { return (segment, end) }
        }
        return nil
    }

    static func decide(_ state: State) -> Self {
        // Opt-in auto-skip, decided BEFORE the button / countdown-card logic so
        // a skipped segment never draws either.
        let action = AutoSkipPolicy.decide(
            segmentType: state.segmentType,
            autoSkipIntro: state.autoSkip.intro, autoSkipCredits: state.autoSkip.credits,
            alreadySkipped: state.alreadySkipped, isPlaying: state.isPlaying,
            inSyncPlayGroup: state.inSyncPlayGroup,
            handOff: state.canChain
                ? .init(secondsRemaining: state.secondsRemaining, isEpisode: state.isEpisode) : nil
        )
        if action != .none { return .autoSkip(action) }
        // Neither « Passer » nor the Next Up card over the opening screen (a
        // segment at 0:00, a resume inside the countdown window, during the
        // picture hold): the first tick after it goes shows them.
        if state.openingOnScreen { return .unchanged }
        // Outro with auto-play armed → the countdown card replaces "Skip
        // credits" (skipping to the end would just trigger the same nav) — but
        // only once the count is one a viewer can read as a countdown. The
        // segment's own bounds are NOT trusted for that: the card counts down to
        // the END OF THE MEDIA, and a plugin-detected outro that opens 13
        // minutes early put « Épisode suivant dans 788 s » on screen (measured
        // on device 2026-09-04). Until the policy admits the card, the segment
        // is an ordinary one and the skip button stands, exactly as it does when
        // auto-play is off.
        if state.segmentType == .outro, !state.isLive, state.canChain,
           NextUpCountdownPolicy.shouldShowCard(secondsRemaining: state.secondsRemaining, isEpisode: state.isEpisode) {
            return .nextUpCard
        }
        return .skipButton
    }
}

// MARK: - Skip button presentation (spec 2026-11-14, `lecteur`)

/// Why « Passer l'intro / le générique » is being shown or hidden.
enum SkipButtonChange: Sendable, CaseIterable {
    case setup, itemReset, invalidTime, autoSkipped, handedToNextUpCard
    case segmentEntered, segmentLeft, userSkipped
}

/// Whether that change slides the button in / out or applies at once. Only the
/// segment coming and going (and the user's own press) animates; a reset, an
/// invalid time, an auto-skip and the hand-off to the countdown card — which
/// has its own fade — are instant. Motion Effects off: always instant.
enum SkipButtonPresentation {
    nonisolated static func animates(_ change: SkipButtonChange, motionEnabled: Bool) -> Bool {
        guard motionEnabled else { return false }
        switch change {
        case .segmentEntered, .segmentLeft, .userSkipped: return true
        case .setup, .itemReset, .invalidTime, .autoSkipped, .handedToNextUpCard: return false
        }
    }
}
