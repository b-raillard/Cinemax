import SwiftUI

enum CinemaButtonStyle {
    case ghost
    case accent
    /// Irreversible actions only — the confirm button of
    /// `DestructiveConfirmSheet`, and nothing else. Reversible destructives
    /// (revoke a device, uninstall a plugin) stay on a `.confirmationDialog`
    /// with a `.destructive` role, per the admin scaffolding rules.
    ///
    /// Tonal rather than saturated (`errorContainer` fill + `onErrorContainer`
    /// label) because it has to read in both modes: `error` itself is a light
    /// salmon in dark mode, where a white label on it fails contrast outright.
    case destructive
}

extension EnvironmentValues {
    /// The buttons below stand on a dark image, in light mode too (the Apple
    /// TV's Home hero and Pro page set it) — see `ThemeManager.modeColor`.
    @Entry var accentOnDarkImage = false
}

struct CinemaButton: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accentOnDarkImage) private var onDarkImage
    let title: String
    /// No default: every call site names its style, and there is no grey
    /// « primary » style — it was never part of the design (removed 2026-11-13).
    let style: CinemaButtonStyle
    var icon: String? = nil
    var isLoading: Bool = false
    /// Opt-in: a sentence-long title wraps (centred) instead of shrinking
    /// then truncating on one line — the free reconnection's Pro hint on
    /// tvOS (recette 2026-10-23, DEF-TV4). Every CTA keeps one line.
    var wrapsTitle: Bool = false
    let action: () -> Void

    /// Bumped on every tap so `.sensoryFeedback` fires once per press without
    /// needing the caller to provide a state value to observe.
    @State private var tapCount = 0

    var body: some View {
        Button {
            tapCount &+= 1
            action()
        } label: {
            HStack(spacing: CinemaSpacing.spacing2) {
                if isLoading {
                    ProgressView()
                        .tint(textColor)
                        .scaleEffect(0.8)
                } else {
                    Text(title)
                        .font(.system(size: fontSize, weight: .bold))
                        .tracking(-0.3)
                        .lineLimit(wrapsTitle ? nil : 1)
                        .minimumScaleFactor(wrapsTitle ? 1 : 0.7)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: wrapsTitle)

                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: fontSize - 2, weight: .bold))
                    }
                }
            }
            .foregroundStyle(textColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, CinemaSpacing.spacing4)
            #if os(iOS)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
            #endif
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: style))
        #else
        .buttonStyle(.plain)
        .sensoryFeedback(hapticForStyle, trigger: tapCount)
        #endif
    }

    #if os(iOS)
    /// Accent CTAs (Play, Login, Save) get a meatier impact; ghost gets
    /// a light selection tap. Skip when isLoading so multi-tap during async
    /// work doesn't fire repeated haptics.
    private var hapticForStyle: SensoryFeedback {
        if isLoading { return .selection }
        switch style {
        case .accent, .destructive: return .impact(weight: .medium)
        case .ghost:                return .selection
        }
    }
    #endif

    @ViewBuilder
    var background: some View {
        switch style {
        case .ghost:
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: CinemaRadius.large)
                        .stroke(CinemaColor.outline.opacity(0.2), lineWidth: 1)
                )
        case .accent:
            themeManager.accentContainer
        case .destructive:
            CinemaColor.errorContainer
        }
    }

    private var textColor: Color {
        switch style {
        case .ghost: CinemaColor.onSurface
        case .accent: themeManager.onAccentContainer(onDarkImage: onDarkImage)
        case .destructive: CinemaColor.onErrorContainer
        }
    }

    private var fontSize: CGFloat {
        #if os(tvOS)
        28
        #else
        18
        #endif
    }

    private var verticalPadding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing4
        #else
        CinemaSpacing.spacing2
        #endif
    }
}

// MARK: - tvOS Button Style

#if os(tvOS)
struct CinemaTVButtonStyle: ButtonStyle {
    let cinemaStyle: CinemaButtonStyle
    // ThemeManager is read from environment so every call site auto-picks up
    // the current accent color without needing to pass it explicitly.
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accentOnDarkImage) private var onDarkImage
    @Environment(\.isFocused) private var isFocused
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    /// « Lecture », its player on its way: the spinner takes the label's place.
    @Environment(\.cardIsOpening) private var isOpening

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isOpening ? 0 : 1)
            .overlay {
                if isOpening {
                    LoadingStateView(tint: labelInk, isPage: false)
                        .accessibilityHidden(true)
                }
            }
            .background(backgroundView(pressed: configuration.isPressed, focused: isFocused))
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
            // Accent ring on focus — previously the CTA relied on scale + a
            // faint shadow alone and got lost over a busy backdrop. The accent
            // button gets a light ring (it's already saturated); neutral/ghost
            // buttons get the accent itself.
            .overlay(
                RoundedRectangle(cornerRadius: CinemaRadius.large)
                    .strokeBorder(
                        focusRingColor.opacity(isFocused ? CinemaTVFocus.strokeOpacity : 0),
                        lineWidth: CinemaTVFocus.cardRingWidth
                    )
            )
            .scaleEffect(isFocused ? CinemaTVFocus.cardScale : (configuration.isPressed ? CinemaTVFocus.chipPressScale : 1.0))
            // Subtle lift for relief (buttons are self-contained, so a vertical
            // offset is safe here — unlike poster cards whose title sits outside).
            .offset(y: isFocused && !configuration.isPressed ? -3 : 0)
            .shadow(
                color: focusHaloColor.opacity(isFocused ? CinemaTVFocus.haloOpacity : 0),
                radius: CinemaTVFocus.haloRadius,
                y: 12
            )
            .animation(motionEnabled ? .easeInOut(duration: CinemaTVFocus.cardDuration) : nil, value: isFocused)
            .animation(motionEnabled ? .easeInOut(duration: CinemaTVFocus.pressDuration) : nil, value: configuration.isPressed)
    }

    @ViewBuilder
    private func backgroundView(pressed: Bool, focused: Bool) -> some View {
        switch cinemaStyle {
        case .ghost:
            // Ghost fill brightens on focus so secondary actions (Retry, "From
            // the start", audio/subtitle) read clearly as selected.
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh.opacity(focused ? 0.95 : (pressed ? 0.8 : 0.6)))
                .overlay(
                    RoundedRectangle(cornerRadius: CinemaRadius.large)
                        .stroke(CinemaColor.outline.opacity(0.3), lineWidth: 1)
                )
        case .accent:
            themeManager.accentContainer(onDarkImage: onDarkImage)
        case .destructive:
            CinemaColor.errorContainer
        }
    }

    private var labelInk: Color {
        switch cinemaStyle {
        case .ghost:       CinemaColor.onSurface
        case .accent:      themeManager.onAccentContainer(onDarkImage: onDarkImage)
        case .destructive: CinemaColor.onErrorContainer
        }
    }

    /// Focus ring colour — a light ring on the already-saturated accent button,
    /// the accent hue on neutral/ghost buttons.
    private var focusRingColor: Color {
        switch cinemaStyle {
        case .accent:          Color.white.opacity(0.65)
        case .ghost:           themeManager.accent(onDarkImage: onDarkImage)
        // A white ring vanishes on the pale `errorContainer` of light mode,
        // so the destructive style rings in `error` itself.
        case .destructive:     CinemaColor.error
        }
    }

    /// Focus halo colour. Ghost buttons glow accent (their idle shadow is grey);
    /// the accent button keeps its container tint.
    private var focusHaloColor: Color {
        switch cinemaStyle {
        case .ghost:       themeManager.accent(onDarkImage: onDarkImage)
        case .accent:      themeManager.accentContainer(onDarkImage: onDarkImage)
        case .destructive: CinemaColor.error
        }
    }
}
#endif

#if DEBUG
#Preview("CinemaButton styles") {
    VStack(spacing: CinemaSpacing.spacing3) {
        CinemaButton(title: "Play", style: .accent, icon: "play.fill") {}
        CinemaButton(title: "Retry", style: .ghost, icon: "arrow.clockwise") {}
        CinemaButton(title: "Loading", style: .accent, isLoading: true) {}
    }
    .padding(CinemaSpacing.spacing4)
    .frame(maxWidth: 400)
    .background(CinemaColor.surfaceContainerLowest)
    .environment(ThemeManager())
}
#endif
