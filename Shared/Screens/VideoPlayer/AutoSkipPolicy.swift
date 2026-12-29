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
/// The toggles are OPT-IN (default off, Settings → Playback): with them off
/// every input maps to `.none` and the player behaves exactly as before.
///
/// Three refusals are load-bearing:
/// - **paused**: a paused playhead sitting in the intro is not "watching the
///   intro"; skipping under a pause would move the picture while nothing is
///   playing.
/// - **SyncPlay group**: the group owns the playhead; a local seek would go out
///   as a server Seek request and drag every participant.
/// - **unknown segment type**: only intro / outro / recap are ever fetched,
///   anything else is left alone rather than guessed at.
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
        autoSkip: AutoSkipPreferences,
        alreadySkipped: Bool,
        isPlaying: Bool,
        inSyncPlayGroup: Bool,
        handOff: HandOff?
    ) -> Action {
        guard isPlaying, !inSyncPlayGroup, !alreadySkipped else { return .none }
        switch segmentType {
        case .intro:
            return autoSkip.intro ? .seekToEnd : .none
        case .recap:
            return autoSkip.recap ? .seekToEnd : .none
        case .outro:
            guard autoSkip.credits else { return .none }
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

/// The three toggles, read once per media open by the player.
///
/// Read through `object(forKey:)`, not `bool(forKey:)`: an absent key must
/// resolve to the documented default, and `bool(forKey:)` reads absent as
/// `false` — which happens to match today's default, but the pattern is what
/// `HomeRailPreferences` established and a flipped default must not turn into
/// a silent behaviour change.
nonisolated struct AutoSkipPreferences: Equatable {
    var intro: Bool
    var credits: Bool
    var recap: Bool

    static let off = Self(intro: false, credits: false, recap: false)

    static func current(defaults: UserDefaults = .standard) -> AutoSkipPreferences {
        AutoSkipPreferences(
            intro: defaults.object(forKey: SettingsKey.autoSkipIntro) as? Bool ?? SettingsKey.Default.autoSkipIntro,
            credits: defaults.object(forKey: SettingsKey.autoSkipCredits) as? Bool ?? SettingsKey.Default.autoSkipCredits,
            recap: defaults.object(forKey: SettingsKey.autoSkipRecap) as? Bool ?? SettingsKey.Default.autoSkipRecap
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
        /// The resume seek has not left yet: the playhead near 0 is not where
        /// the viewer is, and skipping the recap there would spend the skip —
        /// and send a seek of its own — ahead of the resume.
        var startSeekPending: Bool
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

    /// A segment stops counting this long before its end.
    private static let tail = 1.0
    /// A recap shorter than this — a scrap left beside an intro — is dropped.
    private static let minimumRecap = 5.0

    private static func bounds(_ segment: MediaSegmentDto) -> (start: Double, end: Double) {
        (Double(segment.startTicks ?? 0) / 10_000_000, Double(segment.endTicks ?? 0) / 10_000_000)
    }

    /// The segments the player works on, from the server's. A recap gives way
    /// to an intro or credits it overlaps (it is cut around them), so skipping
    /// one never lands inside the other; intros and credits are never touched.
    static func timeline(_ segments: [MediaSegmentDto]) -> [MediaSegmentDto] {
        let others = segments.filter { $0.type != .recap }.map(bounds).filter { $0.end > $0.start }
        return segments.flatMap { segment -> [MediaSegmentDto] in
            guard segment.type == .recap else { return [segment] }
            let pieces = others.reduce([bounds(segment)]) { pieces, other in
                pieces.flatMap { piece -> [(start: Double, end: Double)] in
                    guard other.start < piece.end, other.end > piece.start else { return [piece] }
                    return [(piece.start, other.start), (other.end, piece.end)]
                }
            }
            return pieces.filter { $0.end - $0.start >= minimumRecap }.map { piece in
                var cut = segment
                cut.startTicks = Int((piece.start * 10_000_000).rounded())
                cut.endTicks = Int((piece.end * 10_000_000).rounded())
                return cut
            }
        }
    }

    /// The first segment holding the playhead, with its end in seconds. A
    /// segment stops counting 1 s before its end — except where a recap and
    /// another segment touch: that second belongs to the one that follows, or
    /// the button would leave and come back between the two.
    static func activeSegment(in segments: [MediaSegmentDto], at time: Double) -> (segment: MediaSegmentDto, end: Double)? {
        for segment in segments {
            let (start, end) = bounds(segment)
            if end > start, time >= start, time < end - tail { return (segment, end) }
        }
        for ending in segments {
            let (start, end) = bounds(ending)
            guard end > start, time >= max(start, end - tail) else { continue }
            for next in segments where (ending.type == .recap) != (next.type == .recap) {
                let (nextStart, nextEnd) = bounds(next)
                if time < nextStart, nextStart >= end, nextStart - end < tail, nextEnd - tail > nextStart {
                    return (next, nextEnd)
                }
            }
        }
        return nil
    }

    /// The button's words for a segment. A type nobody knows keeps the credits'.
    static func buttonKey(for type: MediaSegmentType?) -> String {
        switch type {
        case .intro: return "player.skipIntro"
        case .recap: return "player.skipRecap"
        default: return "player.skipCredits"
        }
    }

    /// What the player says once it has skipped a segment on its own.
    static func skippedKey(for type: MediaSegmentType?) -> String {
        switch type {
        case .intro: return "player.autoSkipped.intro"
        case .recap: return "player.autoSkipped.recap"
        default: return "player.autoSkipped.credits"
        }
    }

    static func decide(_ state: State) -> Self {
        // Opt-in auto-skip, decided BEFORE the button / countdown-card logic so
        // a skipped segment never draws either.
        let action = AutoSkipPolicy.decide(
            segmentType: state.segmentType,
            autoSkip: state.autoSkip,
            alreadySkipped: state.alreadySkipped, isPlaying: state.isPlaying && !state.startSeekPending,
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

/// Why « Passer l'intro / le résumé / le générique » is being shown or hidden.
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

// MARK: - Corner prompts under the HUD

/// « Épisode suivant dans… » and « Passer… » share the bottom-right corner with
/// the HUD's bar, times, buttons and chapters. While the HUD is up they stand
/// above its bar.
enum CornerPromptPolicy {
    /// Whether going up or down is a slide. Motion Effects off: they change
    /// place at once; not on screen: nothing to show moving.
    nonisolated static func slides(hudFades: Bool, promptOnScreen: Bool, motionEnabled: Bool) -> Bool {
        hudFades && promptOnScreen && motionEnabled
    }

    /// Whether a prompt that has just appeared asks for the focus: over bare
    /// video only. With the HUD up, asking takes the viewer off the control
    /// they stand on, to the scrub bar.
    nonisolated static func takesFocus(justAppeared: Bool, hudHidden: Bool) -> Bool {
        justAppeared && hudHidden
    }

    /// Whether the next-up card stands above the controls. In table mode they
    /// are on the lower screen: the card keeps its corner of the upper one.
    nonisolated static func raisesCard(controlsUp: Bool, tableMode: Bool) -> Bool {
        controlsUp && !tableMode
    }

    /// The width of the iPhone / iPad card with its two buttons side by side,
    /// each on one line; `nil` = one under the other. `needed` is what the
    /// buttons ask for, margins included. Where the height is short (iPhone in
    /// landscape), a stacked card does not fit above the transport buttons at
    /// the large text sizes: it widens instead.
    nonisolated static func sideBySideCardWidth(needed: CGFloat, shortHeight: Bool) -> CGFloat? {
        if needed <= cardWidth { return cardWidth }
        return shortHeight && needed <= wideCardWidth ? needed.rounded(.up) : nil
    }

    nonisolated static let cardWidth: CGFloat = 320
    /// Still inside the smallest iPhone in landscape, margins included.
    nonisolated private static let wideCardWidth: CGFloat = 560
}
