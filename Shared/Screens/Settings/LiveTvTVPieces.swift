#if os(tvOS)
import SwiftUI

/// The pieces the Apple TV Live TV pages share — the sources page
/// (`LiveTvSourcesTVPage`) and the setup assistant drawn inside it
/// (`LiveTvSetupTVPages`): one focusable row look, one « Flux simultanés »
/// stepper, one information note, the hint and error lines. Each takes the
/// page's own `@FocusState` binding, so the page keeps one focus lane.

/// A focusable row in the settings style (`tvActionRow`'s look): an
/// optional accent icon, the label, then a progress (an action in flight —
/// the row stays focusable and the page ignores the press) or an optional
/// trailing symbol.
struct LiveTvTVActionRow<Field: Hashable>: View {
    let focus: FocusState<Field?>.Binding
    let field: Field
    var icon: String?
    let label: String
    var trailingIcon: String?
    var inFlight = false
    let action: () -> Void

    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        Button(action: action) {
            HStack(spacing: CinemaSpacing.spacing3) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: CinemaScale.pt(20), weight: .medium))
                        .foregroundStyle(themeManager.accent)
                        // The source / guide rows' icon column (unscaled 24),
                        // so every row of the page starts its label alike.
                        .frame(width: 24)
                }
                Text(label)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if inFlight {
                    ProgressView()
                } else if let trailingIcon {
                    Image(systemName: trailingIcon)
                        .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: focus.wrappedValue == field, accent: themeManager.accent,
                                 colorScheme: themeManager.darkModeEnabled ? .dark : .light)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused(focus, equals: field)
    }
}

/// « Flux simultanés »: the value between − and +. The buttons clamp at
/// 0 (« Illimité ») / 99 through `steppedTunerCount` instead of disabling (a
/// disabled button would drop the focus).
struct LiveTvTVStreamsStepper<Field: Hashable>: View {
    let value: Int
    let focus: FocusState<Field?>.Binding
    let decrease: Field
    let increase: Field
    /// The new count, already clamped.
    let onChange: (Int) -> Void

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        HStack(spacing: CinemaSpacing.spacing4) {
            Text(loc.localized("admin.liveTv.add.streams"))
                .font(.system(size: CinemaScale.pt(20), weight: .medium))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Spacer(minLength: CinemaSpacing.spacing3)
            stepButton(field: decrease, systemImage: "minus", delta: -1,
                       label: loc.localized("admin.liveTv.add.streams.decrease"))
            Text(valueText)
                .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                .foregroundStyle(CinemaColor.onSurface)
                .monospacedDigit()
                .fixedSize()
                .frame(minWidth: CinemaScale.pt(120))
                .accessibilityLabel(loc.localized("admin.liveTv.add.streams"))
                .accessibilityValue(valueText)
            stepButton(field: increase, systemImage: "plus", delta: 1,
                       label: loc.localized("admin.liveTv.add.streams.increase"))
        }
        .padding(.horizontal, CinemaSpacing.spacing4)
        .padding(.vertical, CinemaSpacing.spacing3)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
        )
    }

    private func stepButton(field: Field, systemImage: String, delta: Int, label: String) -> some View {
        Button {
            onChange(AdminLiveTvViewModel.steppedTunerCount(value, by: delta))
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: CinemaScale.pt(22), weight: .bold))
                .foregroundStyle(CinemaColor.onSurface)
                .frame(width: CinemaScale.pt(64), height: CinemaScale.pt(56))
        }
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
        .focused(focus, equals: field)
        .accessibilityLabel(label)
    }

    private var valueText: String {
        value == 0 ? loc.localized("admin.liveTv.add.streamsUnlimited") : "\(value)"
    }
}

/// An accent-tinted information block (not focusable).
struct LiveTvTVNote: View {
    let icon: String
    let text: String

    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: icon)
                .font(.system(size: CinemaScale.pt(20)))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(CinemaSpacing.spacing4)
        .background(themeManager.accent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        .accessibilityElement(children: .combine)
    }
}

/// The small lines under a field: a hint, or an error.
enum LiveTvTVText {
    @MainActor static func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: CinemaScale.pt(16), weight: .regular))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
    }

    @MainActor static func error(_ text: String) -> some View {
        Text(text)
            .font(.system(size: CinemaScale.pt(18), weight: .medium))
            .foregroundStyle(CinemaColor.error)
            .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
