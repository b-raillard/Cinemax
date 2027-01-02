import SwiftUI

/// Accent-filled capsule progress bar.
/// Fills its container width via `GeometryReader`; height is configurable.
struct ProgressBarView: View {
    /// Progress value in the range 0.0–1.0.
    let progress: Double
    var height: CGFloat = 4
    var trackColor: Color = CinemaColor.surfaceContainerHighest
    /// Fill from zero when the bar appears AS PART OF a skeleton reveal (the
    /// screen's `ContentRevealClock`, so Home's « Reprendre »), never when a
    /// lazy row re-creates the card later by scrolling. Every bar glides on a
    /// value change.
    var fillsOnAppear: Bool = false

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    @Environment(\.contentRevealClock) private var revealClock
    @State private var hasAppeared = false

    var body: some View {
        let fraction = Self.displayedFraction(
            progress: progress,
            fillsOnAppear: Self.fillsFromZero(
                fillsOnAppear: fillsOnAppear, motionEnabled: motionEnabled, hasAppeared: hasAppeared,
                now: .now, revealStartedAt: revealClock?.startedAt
            ),
            hasAppeared: hasAppeared
        )
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(height: height)
                Capsule()
                    .fill(themeManager.accent)
                    .frame(width: geo.size.width * fraction, height: height)
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .animation(CinemaMotion.gated(CinemaMotion.progressFill, enabled: motionEnabled), value: fraction)
        }
        .frame(height: height)
        .accessibilityHidden(true)
        .onAppear {
            // No state write unless asked: grid cells pay nothing.
            if fillsOnAppear && !hasAppeared { hasAppeared = true }
        }
    }

    /// Whether this bar should start from empty: asked for, motion on, not yet
    /// shown, and inside the screen's reveal window.
    nonisolated static func fillsFromZero(
        fillsOnAppear: Bool, motionEnabled: Bool, hasAppeared: Bool, now: Date, revealStartedAt: Date?
    ) -> Bool {
        fillsOnAppear && motionEnabled && !hasAppeared
            && ContentReveal.shouldAnimate(now: now, revealStartedAt: revealStartedAt)
    }

    /// The width actually drawn, 0…1. Zero until the bar has appeared when it
    /// fills on appear, so the first frame animates from empty.
    nonisolated static func displayedFraction(progress: Double, fillsOnAppear: Bool, hasAppeared: Bool) -> Double {
        if fillsOnAppear && !hasAppeared { return 0 }
        return max(0, min(1, progress))
    }
}

// MARK: - Media Card Status

/// What a poster card says about the user's own history with the item.
///
/// A card either shows nothing, a watched check, or a progress bar — never two
/// at once. A position wins over the watched flag: on a played item it is a
/// rewatch stopped part-way, which resumes (the rule
/// `CardPlayTargetResolver.isResumable` owns), so the bar says what tapping does.
///
/// Library and search posters carried neither, while the very same title's
/// Continue Watching card and its episode row both did: the user could see a
/// film's progress on Home and lose it the moment they opened the library.
enum MediaCardStatus: Equatable {
    case none
    case watched
    case inProgress(Double)

    /// Derives the status from an item's own `userData`.
    ///
    /// - `positionTicks` / `runtimeTicks` are the item's own, so a series folder
    ///   resolves to `.watched` or `.none` — a series carries no position of its
    ///   own, and its next-up episode's progress belongs on that episode's card.
    /// - A progress that has not passed 1 % is reported as `.none`: a sliver of
    ///   bar reads as a rendering artefact rather than as "you started this".
    static func make(positionTicks: Int?, runtimeTicks: Int?, isPlayed: Bool?) -> MediaCardStatus {
        let played = isPlayed ?? false
        let position = positionTicks ?? 0
        guard CardPlayTargetResolver.isResumable(positionTicks: position) else {
            return played ? .watched : .none
        }
        guard let runtime = runtimeTicks, runtime > 0 else { return .none }
        let fraction = Double(position) / Double(runtime)
        guard fraction >= 0.01 else { return .none }
        return .inProgress(min(fraction, 1))
    }

    // MARK: VoiceOver

    /// The whole percent VoiceOver speaks for `.inProgress`, clamped to 1…100.
    ///
    /// `make` never produces a fraction under 1 %, but the clamp keeps a
    /// hand-built value from ever being read out as « 0 % regardé » over a bar
    /// that is visibly there.
    static func spokenPercent(_ fraction: Double) -> Int {
        let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
        return min(max(percent, 1), 100)
    }

    /// What VoiceOver says about this status, or `nil` for `.none`.
    ///
    /// Built from a `localize` closure (the `PlayerHUDAccessibility` shape) so
    /// the mapping is testable against the real fr / en bundles without
    /// touching the app-wide language. Read off the SAME value the overlay
    /// draws — a card announces exactly what it shows.
    func accessibilityValue(localize: (String) -> String) -> String? {
        switch self {
        case .none:
            return nil
        case .watched:
            return localize("card.status.watched")
        case .inProgress(let fraction):
            return String(format: localize("card.status.progress"), Self.spokenPercent(fraction))
        }
    }

    /// `accessibilityValue(localize:)` in the app's own language.
    @MainActor
    func accessibilityValue(_ loc: LocalizationManager) -> String? {
        accessibilityValue(localize: { loc.localized($0) })
    }
}

/// Exposes a card's `MediaCardStatus` to VoiceOver as the element's value.
///
/// The overlay draws the check / bar in `accessibilityHidden` chrome, so the
/// focused card used to announce its title alone. Apply it on the element
/// VoiceOver focuses (the card's `NavigationLink` / `Button`, next to its
/// `accessibilityLabel`), passing the very `status` handed to the overlay.
///
/// Always writes a value — an empty one for `.none`, which VoiceOver skips —
/// rather than branching on the status: a conditional modifier would change
/// the card's view identity when a watched toggle flips it, and on tvOS that
/// drops focus off the card the user is standing on.
private struct MediaCardStatusAccessibility: ViewModifier {
    @Environment(LocalizationManager.self) private var loc
    let status: MediaCardStatus

    func body(content: Content) -> some View {
        let value: String = status.accessibilityValue(loc) ?? ""
        return content.accessibilityValue(value)
    }
}

extension View {
    /// Announces a card's watched / in-progress state to VoiceOver — see
    /// `MediaCardStatusAccessibility`. Pair it with `mediaCardStatusOverlay`,
    /// fed the same `MediaCardStatus`.
    @MainActor
    func mediaCardStatusAccessibility(_ status: MediaCardStatus) -> some View {
        modifier(MediaCardStatusAccessibility(status: status))
    }

    /// Paints a card's watched check or progress bar over its artwork.
    ///
    /// `@MainActor` because the body evaluates `CinemaScale.pt`, whose factor
    /// cache is `nonisolated(unsafe)` on the stated contract that it is only
    /// ever read while rendering on the main actor. Every call site is a
    /// main-actor view body already, so the annotation costs nothing and keeps
    /// the contract enforced by the compiler rather than by convention.
    ///
    /// Applied to the CLIPPED artwork box, before `.contentShape`/`.cinemaFocus`,
    /// so the bar follows the poster's rounded corners and the check sits inside
    /// them.
    @MainActor
    func mediaCardStatusOverlay(_ status: MediaCardStatus) -> some View {
        self
            .overlay(alignment: .bottom) {
                if case .inProgress(let fraction) = status {
                    ProgressBarView(progress: fraction)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if status == .watched {
                    // Same badge the episode row and the iOS episode card draw:
                    // `onSurface` on a `surface` disc, i.e. dark-on-light in light
                    // mode and light-on-dark in dark mode — both ~17:1. It was a
                    // WHITE check on the `surface` disc, which in light mode is
                    // #F7F7F8: a white mark on a white disc (audit 2026-09-22).
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurface, CinemaColor.surface.opacity(0.85))
                        .padding(6)
                        // The symbol gives its card the « Selected » trait.
                        .accessibilityHidden(true)
                }
            }
    }
}
