import SwiftUI

#if os(tvOS)

// MARK: - tvOS Focus Language

/// The two focus levels tvOS uses, and nothing else.
///
/// Four unrelated treatments used to coexist — a 3 pt ring on cards, a 2 pt
/// stroke on chips, a 1.5 pt stroke at 0.8 opacity on settings rows, and a
/// bespoke fill-plus-shadow on the settings landing pills. The visible symptom
/// was that a settings row's focus read markedly fainter than a filter chip's
/// on the same screen, so "where am I?" answered differently depending on which
/// control the remote happened to be over.
///
/// **Card** — a poster, a still, a tile: accent ring, accent halo, and it grows.
/// Composed of `cinemaFocus()` (ring + halo) and `CinemaTVCardButtonStyle`
/// (scale + brightness).
///
/// **Row / chip** — a settings row, a filter pill, a season tab, an episode
/// zone: accent stroke and it brightens, but it does NOT grow. A full-width row
/// that scales visibly shifts its own content sideways, and a chip that grows
/// crowds its neighbours in a `FlowLayout`.
enum CinemaTVFocus {
    // MARK: Card level

    /// Ring around a focused card. Full opacity and 3 pt so it reads
    /// unambiguously from the couch.
    static let cardRingWidth: CGFloat = 3
    /// Growth on focus. ~7 pt on the 7-column grid poster, well inside the
    /// 32 pt gutter, so a focused card never overlaps its neighbours — every
    /// card-bearing scroll row still needs `.scrollClipDisabled()` so the edge
    /// card is not clipped.
    static let cardScale: CGFloat = 1.06
    /// Dark look only: it brightens the whole card, caption included, and dark
    /// ink on a light page fades instead of standing out (3.7:1 for the
    /// selected title against 7.3:1 beside it, recette 2026-12-31).
    static func cardBrightness(isDark: Bool) -> Double { isDark ? 0.08 : 0 }
    /// Accent halo, over a darker ambient shadow that lifts the card off the
    /// background without any vertical translation.
    static let haloRadius: CGFloat = 22
    static let haloOpacity: Double = 0.35
    static let ambientRadius: CGFloat = 26
    /// Both fall on the caption under the artwork. Light text gains from it;
    /// under dark ink the ambient shadow was the other half of that lost
    /// contrast — so in light the halo is centred and there is no ambient.
    static func haloOffset(isDark: Bool) -> CGFloat { isDark ? 8 : 0 }
    static func ambientOpacity(isDark: Bool) -> Double { isDark ? 0.45 : 0 }

    // MARK: Row / chip level

    /// One stroke width and one opacity for every row and chip in the app.
    static let strokeWidth: CGFloat = 2
    static let strokeOpacity: Double = 1
    static let rowBrightness: Double = 0.06
    /// Gap between a FILLED chip and its focus ring, drawn outside it
    /// (`TVFilterChipButtonStyle(ringOutside: true)`) — validated by the
    /// owner 2026-12-01: an accent ring drawn inside an `accentContainer`
    /// fill vanished into it.
    static let filledChipRingGap: CGFloat = 4

    // MARK: Shared

    /// Press feedback. Cards dip further because they are larger.
    static let cardPressScale: CGFloat = 0.97
    static let chipPressScale: CGFloat = 0.95
    /// Focus transitions. Rows settle faster than cards: they carry no scale,
    /// so a slower curve reads as lag rather than as motion.
    static let cardDuration: Double = 0.2
    static let rowDuration: Double = 0.15
    static let pressDuration: Double = 0.1
}

// MARK: - tvOS Card Button Style

struct CinemaTVCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(CinemaTVCardFocusModifier(isPressed: configuration.isPressed))
    }
}

/// Whether a card's press is still a press. A long press opens the card's
/// context menu, which takes the focus — and the release with it: SwiftUI
/// leaves `configuration.isPressed` at `true` until the NEXT press ends
/// (measured with a 0.6, 1.3 and 3 s press, tvOS 27, 2026-12-28). The card
/// came back from its menu dipped to 0.97 and stayed so. A press the focus
/// left is over, whatever `isPressed` still says.
struct CinemaTVCardPress: Equatable {
    private var isAbandoned = false

    mutating func focusChanged(isFocused: Bool, isPressed: Bool) {
        if !isFocused, isPressed { isAbandoned = true }
    }

    mutating func pressChanged(isPressed: Bool) {
        if !isPressed { isAbandoned = false }
    }

    func shows(isPressed: Bool) -> Bool { isPressed && !isAbandoned }
}

private struct CinemaTVCardFocusModifier: ViewModifier {
    let isPressed: Bool
    @State private var press = CinemaTVCardPress()
    @Environment(\.isFocused) private var isFocused
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    /// Never `\.colorScheme`: a focused button turns its own label to light.
    /// Optional: covers use this style too, and one may not inject it.
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?

    func body(content: Content) -> some View {
        let showsPress = press.shows(isPressed: isPressed)
        content
            // Focus grows the card 1.06× so it visibly "pops" out of a dense
            // grid at 10-foot distance (repérage). A pressed card wins with the
            // 0.97 dip. The growth (~8 pt on a ~274 pt tvOS grid poster) stays
            // well inside the 32 pt gutter, so a single focused card never
            // overlaps its neighbours — see the grid's `.scrollClipDisabled()`.
            .scaleEffect(
                showsPress
                    ? CinemaTVFocus.cardPressScale
                    : (isFocused ? CinemaTVFocus.cardScale : 1.0)
            )
            .brightness(isFocused ? CinemaTVFocus.cardBrightness(isDark: themeManager?.darkModeEnabled ?? true) : 0)
            .animation(motionEnabled ? .easeInOut(duration: CinemaTVFocus.cardDuration) : nil, value: isFocused)
            .animation(motionEnabled ? .easeInOut(duration: CinemaTVFocus.pressDuration) : nil, value: showsPress)
            .onChange(of: isFocused) { _, focused in press.focusChanged(isFocused: focused, isPressed: isPressed) }
            .onChange(of: isPressed) { _, pressed in press.pressChanged(isPressed: pressed) }
    }
}

struct TVFilterChipButtonStyle: ButtonStyle {
    let accent: Color
    /// Draw the focus ring OUTSIDE the capsule, after a gap
    /// (`CinemaTVFocus.filledChipRingGap`) — for a chip filled with
    /// `accentContainer`, where the ring drawn on the edge vanished into the
    /// fill. Same level: same width, opacity and brightness. Off by default:
    /// every other chip renders exactly as before. Validated by the owner,
    /// 2026-12-01.
    var ringOutside = false
    @Environment(\.isFocused) private var isFocused
    @Environment(\.motionEffectsEnabled) private var motionEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(isFocused ? CinemaTVFocus.rowBrightness : 0)
            .scaleEffect(configuration.isPressed ? CinemaTVFocus.chipPressScale : 1.0)
            .overlay(
                Capsule()
                    .strokeBorder(
                        accent.opacity(isFocused ? CinemaTVFocus.strokeOpacity : 0),
                        lineWidth: CinemaTVFocus.strokeWidth
                    )
                    .padding(ringOutside ? -(CinemaTVFocus.filledChipRingGap + CinemaTVFocus.strokeWidth) : 0)
            )
            .animation(motionEnabled ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: isFocused)
            .animation(motionEnabled ? .easeInOut(duration: CinemaTVFocus.pressDuration) : nil, value: configuration.isPressed)
    }
}

/// Full-width rectangular row variant. Same focus accent stroke as
/// `TVFilterChipButtonStyle` but no press-scale (the row is wide enough that
/// scaling makes its internal content visibly shift sideways) and a rounded
/// rectangle border that matches a row shape rather than a capsule.
struct TVFilterRowButtonStyle: ButtonStyle {
    let accent: Color
    @Environment(\.isFocused) private var isFocused
    @Environment(\.motionEffectsEnabled) private var motionEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(isFocused ? CinemaTVFocus.rowBrightness : 0)
            .overlay(
                RoundedRectangle(cornerRadius: CinemaRadius.large)
                    .strokeBorder(
                        accent.opacity(isFocused ? CinemaTVFocus.strokeOpacity : 0),
                        lineWidth: CinemaTVFocus.strokeWidth
                    )
            )
            .animation(motionEnabled ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: isFocused)
    }
}
#endif
