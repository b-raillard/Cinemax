import SwiftUI

// MARK: - Shared Settings Row Data

/// Descriptor for a boolean-toggle settings row shared across iOS and tvOS.
/// Lets us declare the icon / label / binding triple for each user-facing
/// preference in one place (computed on `SettingsScreen`) and render it through
/// the two platform-specific helpers below without duplicating the list.
///
/// `id` doubles as the tvOS `SettingsFocus.toggle` key — it must be stable
/// across renders so `@FocusState` keeps the right row focused when the
/// binding changes. `tint` is honored by the iOS renderer (icon color) and
/// ignored by the tvOS renderer, which always uses `themeManager.accent` —
/// preserving the current Debug-section asymmetry (orange on iOS, accent on tvOS).
struct SettingsToggleRow: Identifiable {
    let id: String
    let icon: String
    let label: String
    let value: Binding<Bool>
    let tint: Color?

    init(id: String, icon: String, label: String, value: Binding<Bool>, tint: Color? = nil) {
        self.id = id
        self.icon = icon
        self.label = label
        self.value = value
        self.tint = tint
    }
}

// MARK: - Server Status Badge (shared)

/// Green-dot + uppercase-label capsule used on the Server detail page to convey
/// connection state. iOS shows "LIVE" at 13pt; tvOS shows "CONNECTED" at 14pt.
/// Both sides previously inlined nearly-identical HStacks — this collapses that
/// duplication while keeping each platform's label copy and size.
@MainActor
@ViewBuilder
func serverStatusBadge(label: String, fontSize: Double, dotSize: CGFloat = 6) -> some View {
    HStack(spacing: dotSize - 1) {
        Circle()
            .fill(CinemaColor.success)
            .frame(width: dotSize, height: dotSize)
        Text(label)
            .font(.system(size: CinemaScale.pt(fontSize), weight: .bold))
            .tracking(0.5)
            .foregroundStyle(CinemaColor.success)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Capsule().fill(CinemaColor.success.opacity(0.12)))
}

// MARK: - iOS Settings Row Helpers
//
// Shared layout helpers used by SettingsScreen and IOSAppearanceDetailView on iOS.
// Extracted to avoid duplication between the main screen and pushed detail views.

/// The bubble beside « Seerr » — requests waiting plus reports open, for a
/// Seerr manager (`SeerrSession.settingsBadgeCount`), in the accent like the
/// Réglages tab's; also a summary row's own count. Decoration for VoiceOver: the
/// row reads the count as its value (`SettingsScreen.badgeValue`).
struct SettingsCountBadge: View {
    @Environment(ThemeManager.self) private var themeManager
    /// Read so a text-size change re-renders the bubble: its font is a point
    /// size computed in `body` (measured: it kept the old size until relaunch).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let label: String

    var body: some View {
        Text(label)
            #if os(tvOS)
            .font(.system(size: CinemaScale.pt(20), weight: .bold))
            #else
            .font(CinemaFont.dynamicSystem(13, weight: .bold, relativeTo: .caption1))
            #endif
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(themeManager.onAccentContainer)
            .padding(.horizontal, CinemaSpacing.spacing2 * 0.6)
            .padding(.vertical, CinemaSpacing.spacing1 * 0.5)
            .background(Capsule().fill(themeManager.accentContainer))
            .accessibilityHidden(true)
    }
}

#if os(iOS)

/// Standard padded row container for settings cells.
///
/// The row carries a rectangular `contentShape` covering its padding, because
/// a `Button` / `NavigationLink` only takes touches where its label DRAWS —
/// and neither a `Spacer` nor padding draws anything, so a tappable row whose
/// label is this container used to answer on its icon, text and chevron only
/// (Image Patterns RULE). A tappable row must therefore put this container
/// INSIDE its label (`Button { … } label: { iOSSettingsRow { … } }`), never the
/// other way round: a button nested inside it gains nothing from the shape.
@MainActor
@ViewBuilder
func iOSSettingsRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    content()
        .padding(.horizontal, CinemaSpacing.spacing3)
        .padding(.vertical, CinemaSpacing.spacing2)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
}

/// The leading symbol of a settings row: plain, in its colour, no badge.
@MainActor
func iOSRowIcon(systemName: String, color: Color) -> some View {
    SettingsRowIcon(systemName: systemName, color: color)
}

/// A view so it can read the text size: at the ACCESSIBILITY sizes it steps
/// aside. Its width left the label too narrow for a single German syllable
/// group — « Bewegung / seffekte », broken mid-word even with the control
/// already moved underneath (recette 2026-10-08, M1-08 / M1-09). The label
/// carries the meaning; the symbol is decoration.
private struct SettingsRowIcon: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let systemName: String
    let color: Color

    nonisolated static let width: CGFloat = 28

    var body: some View {
        if !dynamicTypeSize.isAccessibilitySize {
            Image(systemName: systemName)
                .font(.system(size: CinemaScale.pt(18), weight: .medium))
                .foregroundStyle(color)
                .frame(width: Self.width)
                .padding(.trailing, CinemaSpacing.spacing2)
                .accessibilityHidden(true)
        }
    }
}

/// Thin divider, inset to align with the row's text (past the icon, which
/// steps aside at the accessibility sizes).
@MainActor
var iOSSettingsDivider: some View { SettingsRowDivider() }

struct SettingsRowDivider: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// `false` for rows that carry no icon.
    var pastIcon = true

    var body: some View {
        Rectangle()
            .fill(CinemaColor.outlineVariant.opacity(0.5))
            .frame(height: 0.5)
            .padding(.leading, CinemaSpacing.spacing3
                + (dynamicTypeSize.isAccessibilitySize || !pastIcon ? 0 : SettingsRowIcon.width + CinemaSpacing.spacing2))
    }
}

/// Uppercase section header label.
@MainActor
func iOSSettingsSectionHeader(_ title: String) -> some View {
    Text(title.uppercased())
        .font(CinemaFont.dynamicLabel(.small))
        .foregroundStyle(CinemaColor.onSurfaceVariant)
        .tracking(1.2)
        // One line that shrinks: « PERSONNALISATI / ON » at the largest text size.
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .padding(.horizontal, CinemaSpacing.spacing3)
        // A header for VoiceOver's rotor, read in its natural case rather than
        // as the upper-cased display string.
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
}

/// A settings row's label and its control: side by side normally, the control
/// UNDER the label at the accessibility text sizes. Side by side, a control of
/// fixed width (a toggle, a stepper whose « 100% » grows with the text, the
/// FR / EN pills) left the label a sliver and it broke mid-word — « Tail/le/du/
/// tex/te », « mouvem/ent » (recette 2026-09-23). A view rather than a check in
/// each helper because the row helpers are free functions with no environment.
struct SettingsRowAdaptiveLayout<Label: View, Control: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let label: Label
    @ViewBuilder let control: Control

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                label
                control
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack {
                label
                Spacer()
                control
            }
        }
    }
}

/// Toggle row matching the iOS settings pattern: icon + label + CinemaToggleIndicator.
/// Equivalent to tvOS's `tvGlassToggle` — one call per boolean setting.
///
/// `@MainActor` is required because the helper touches `PrimitiveButtonStyle.plain`,
/// which is main-actor isolated under Swift 6 strict concurrency. Without it the
/// compiler raises "Main actor-isolated static property 'plain' can not be referenced
/// from a nonisolated context".
@MainActor
@ViewBuilder
func iOSToggleRow(
    icon: String,
    label: String,
    value: Binding<Bool>,
    accent: Color,
    animated: Bool,
    loc: LocalizationManager
) -> some View {
    // The WHOLE row is the button, not just the pill, so a tap on the label
    // or in the empty middle flips the setting — like a native `Toggle` row.
    Button {
        value.wrappedValue.toggle()
        Haptics.tap()
    } label: {
        iOSSettingsRow {
            SettingsRowAdaptiveLayout {
                HStack(spacing: 0) {
                    iOSRowIcon(systemName: icon, color: accent)
                    Text(label)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                }
            } control: {
                CinemaToggleIndicator(isOn: value.wrappedValue, accent: accent, animated: animated)
            }
        }
    }
    .buttonStyle(.plain)
    // Collapse the whole row into one VoiceOver element that announces the
    // label + on/off state + toggle semantics (the bare `CinemaToggleIndicator`
    // is purely visual, so without this VoiceOver read the setting label-only).
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityValue(loc.localized(value.wrappedValue ? "a11y.toggle.on" : "a11y.toggle.off"))
    .accessibilityAddTraits(.isToggle)
    .accessibilityAction {
        value.wrappedValue.toggle()
        Haptics.tap()
    }
}

/// Renders a list of `SettingsToggleRow` as iOS toggle rows separated by
/// `iOSSettingsDivider`. Caller is responsible for wrapping in a `settingsGroup`
/// and for appending any non-toggle rows (sleep timer, font size, etc.) —
/// this keeps the helper compatible with mixed-row sections.
@MainActor
@ViewBuilder
func iOSToggleRowsJoined<Caption: View>(
    _ rows: [SettingsToggleRow], accent: Color, animated: Bool, loc: LocalizationManager,
    @ViewBuilder caption: @escaping (SettingsToggleRow) -> Caption = { _ in EmptyView() }
) -> some View {
    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        iOSToggleRow(
            icon: row.icon,
            label: row.label,
            value: row.value,
            accent: row.tint ?? accent,
            animated: animated,
            loc: loc
        )
        caption(row)
        if index < rows.count - 1 {
            iOSSettingsDivider
        }
    }
}

/// A choice between two long labels (« Disposition », « Séries annoncées »).
/// Label on its own line, the two-option control full-width below it —
/// side-by-side gets squeezed to "Par…/Tout…" once the label + buttons can't
/// share one row (e.g. FR @ 100%).
@MainActor
func iOSChoiceRow<Picker: View>(
    icon: String, label: String, accent: Color, @ViewBuilder picker: () -> Picker
) -> some View {
    iOSSettingsRow {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            HStack(spacing: 0) {
                iOSRowIcon(systemName: icon, color: accent)
                Text(label)
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer()
            }
            picker()
        }
    }
}

/// Under « Prochainement »: whose episodes it announces and where their dates
/// come from, as things stand now, then the choice of the series.
/// A view of its own: a pushed page does not follow what its parent reads.
struct UpcomingRowDetails: View {
    @AppStorage(SettingsKey.homeShowUpcoming) private var showUpcoming = SettingsKey.Default.homeShowUpcoming
    @AppStorage(SettingsKey.homeUpcomingScope) private var storedScope = SettingsKey.Default.homeUpcomingScope
    @Environment(ThemeManager.self) private var themeManager
    @Environment(SeerrSession.self) private var seerr
    @Environment(ProFeatureAccess.self) private var proAccess: ProFeatureAccess?
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let source = UpcomingSource.of(seerr, proAccess: proAccess)
        let scope = UpcomingScope(stored: storedScope)
        caption(loc.localized(source.helpKey(scope: scope)))
        if UpcomingScope.isOffered(rowIsOn: showUpcoming, source: source) {
            iOSSettingsDivider
            iOSChoiceRow(icon: UpcomingScope.icon, label: loc.localized("settings.homePage.upcomingScope"), accent: themeManager.accent) {
                SettingsChoicePills(
                    options: UpcomingScope.allCases.map { .init(value: $0, label: loc.localized($0.labelKey)) },
                    selection: scope,
                    fillsWidth: true
                ) { storedScope = $0.rawValue }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(CinemaFont.dynamicLabel(.small))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Under the label, past the icon — as the divider.
            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : SettingsRowIcon.width + CinemaSpacing.spacing2)
            .padding(.horizontal, CinemaSpacing.spacing3)
            // Closer to its label: the row above is taller than its text.
            .padding(.top, -CinemaSpacing.spacing1)
            .padding(.bottom, CinemaSpacing.spacing3)
            .allowsHitTesting(false)
    }
}

#endif

// MARK: - Réglages → Demandes chrome

/// The row furniture `RequestsSettingsScreen` and `SeerrAccountPage` share —
/// one definition, so the two pages cannot drift apart.
@MainActor
protocol SeerrSettingsChrome {}

extension SeerrSettingsChrome {
    var rowLabelFont: Font {
        #if os(tvOS)
        .system(size: CinemaScale.pt(20), weight: .medium)
        #else
        CinemaFont.dynamicLabel(.large)
        #endif
    }

    var rowDetailFont: Font {
        #if os(tvOS)
        .system(size: CinemaScale.pt(16), weight: .regular)
        #else
        CinemaFont.dynamicLabel(.medium)
        #endif
    }

    @ViewBuilder
    func sectionHeader(_ title: String) -> some View {
        #if os(tvOS)
        Text(title.uppercased())
            .font(.system(size: CinemaScale.pt(17), weight: .bold))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .tracking(1.5)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
        #else
        iOSSettingsSectionHeader(title)
        #endif
    }

    /// iOS: one card, rows split by dividers. tvOS: separate focusable
    /// rows, each with its own opaque background (`tvSettingsFocusable`).
    @ViewBuilder
    func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) { content() }
        #else
        VStack(spacing: 0) { content() }
            .settingsGroup()
        #endif
    }

    @ViewBuilder
    var divider: some View {
        #if os(iOS)
        iOSSettingsDivider
        #endif
    }

    func noteText(_ text: String) -> some View {
        Text(text)
            .font(rowDetailFont)
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, CinemaSpacing.spacing2)
    }
}
