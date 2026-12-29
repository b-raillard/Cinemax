#if os(tvOS)
import SwiftUI

// Réglages on Apple TV (style C, 2026-12-29): the rows on the right, and on
// the left what the FOCUSED one does. This file is the frame and its pieces;
// `SettingsScreen+tvOS.swift` fills it.

// MARK: - What the left half says

struct SettingsTVNote: Equatable {
    var icon: String
    var title: String
    var text: String
    /// The tile's colour; `nil` = the page's.
    var color: Color?
}

/// What the focused row says of itself, and where the page is scrolled. An
/// object of its own, read by the left half ALONE: a focus move or a scroll
/// redraws that half, never the page of rows.
@MainActor @Observable
final class SettingsTVGuide {
    /// Kept when the focus leaves for the tab bar: the half never goes blank.
    private(set) var note: SettingsTVNote?
    private(set) var scrollY: CGFloat = 0
    private(set) var visibleHeight: CGFloat = 0
    /// The menu editor owns its focus: opened, it takes this once and starts on
    /// its first row (tvOS picked the row at the height of the one pressed).
    @ObservationIgnored var startsOnFirstRow = false

    func say(_ note: SettingsTVNote) {
        if self.note != note { self.note = note }
    }

    /// Another page: it speaks for itself until one of its rows takes focus.
    func clear() {
        if note != nil { note = nil }
    }

    func scrolled(to offset: CGFloat, visibleHeight height: CGFloat) {
        if scrollY != offset { scrollY = offset }
        if visibleHeight != height { visibleHeight = height }
    }
}

private struct SettingsTVNoteModifier: ViewModifier {
    @Environment(SettingsTVGuide.self) private var guide: SettingsTVGuide?
    @Environment(\.isFocused) private var isFocused
    let note: SettingsTVNote

    private struct Said: Equatable {
        let isFocused: Bool
        let note: SettingsTVNote
    }

    func body(content: Content) -> some View {
        // On the note too: the language or the state can change under focus.
        content.onChange(of: Said(isFocused: isFocused, note: note), initial: true) { _, said in
            if said.isFocused { guide?.say(said.note) }
        }
    }
}

extension View {
    /// INSIDE a button's label: focused, the left half explains it.
    func settingsTVNote(_ note: SettingsTVNote) -> some View { modifier(SettingsTVNoteModifier(note: note)) }

    /// The button around a Réglages row: the row draws its own focus.
    func settingsTVRowButton() -> some View {
        buttonStyle(.plain).focusEffectDisabled().hoverEffectDisabled()
    }
}

// MARK: - Measures and colours

enum SettingsTVMetrics {
    /// Inside the 80 pt overscan margin: the tile starts at 104, under the avatar.
    static let pageInset: CGFloat = 24
    static let explanationWidth: CGFloat = 720
    static let listWidth: CGFloat = 876
    static let rowHeight: CGFloat = 80
    static let rowSpacing: CGFloat = 10
    static let rowPadding: CGFloat = 28
    static let rowRadius: CGFloat = 20
    static let focusScale: CGFloat = 1.025
}

/// One colour per category, the same in both themes: a white symbol sits on it.
enum SettingsTVPalette {
    static let neutral = fixed(0x5D6062)

    static func color(_ category: SettingsCategory) -> Color {
        switch category {
        case .pro:            fixed(0x8A6414)
        case .appearance:     fixed(0x6A4A9C)
        case .interface:      fixed(0x28669A)
        case .playback:       fixed(0xA45A1C)
        case .liveTV:         fixed(0x1F7A7A)
        case .account:        fixed(0x4B5A86)
        case .requests:       fixed(0x8A3F74)
        case .server:         fixed(0x2F7D3F)
        case .administration: fixed(0xA23B31)
        case .debug:          neutral
        }
    }

    private static func fixed(_ hex: UInt) -> Color { Color.dynamic(light: hex, dark: hex) }
}

// MARK: - The left half

struct SettingsTVExplanation: View {
    @Environment(SettingsTVGuide.self) private var guide
    @Environment(\.motionEffectsEnabled) private var motionEffects
    /// What the page says until one of its rows has focus.
    let page: SettingsTVNote
    let pageColor: Color

    var body: some View {
        let note = guide.note ?? page
        let color = note.color ?? pageColor
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: note.icon)
                .font(.system(size: 92, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 200, height: 200)
                .background {
                    RoundedRectangle(cornerRadius: 48)
                        .fill(color)
                        .overlay(RoundedRectangle(cornerRadius: 48).fill(
                            LinearGradient(colors: [.clear, .black.opacity(0.4)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)))
                }
                .padding(.bottom, CinemaSpacing.spacing8)

            Text(note.title)
                .font(.system(size: CinemaScale.pt(38), weight: .bold))
                .foregroundStyle(CinemaColor.onSurface)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .padding(.bottom, CinemaSpacing.spacing2)

            Text(note.text)
                .font(.system(size: CinemaScale.pt(22), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .lineLimit(7)
                .minimumScaleFactor(0.7)
                // Three lines' room: the tile stays put from one row to the next.
                .frame(maxWidth: 620, minHeight: CinemaScale.pt(80), alignment: .topLeading)
        }
        .frame(width: SettingsTVMetrics.explanationWidth, alignment: .leading)
        // Centred on the SCREEN and held there while the rows scroll.
        .frame(height: max(guide.visibleHeight, 720))
        .offset(y: guide.scrollY)
        .animation(motionEffects ? .easeOut(duration: 0.15) : nil, value: note)
        // The row says all of it to VoiceOver, the text as its hint.
        .accessibilityHidden(true)
    }
}

// MARK: - A row

/// A row's surface: at rest a quiet card, focused the page's INK, its content
/// drawn in the opposite scheme — it reads in both themes whatever the accent.
struct SettingsTVRowSurface: ViewModifier {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.isFocused) private var isFocused
    @Environment(\.motionEffectsEnabled) private var motionEffects

    func body(content: Content) -> some View {
        // `colorScheme`, not `darkModeEnabled`: only the first is observed, and
        // the rows kept the old theme until each took focus.
        let scheme = themeManager.colorScheme ?? .dark
        let inverted: ColorScheme = scheme == .dark ? .light : .dark
        let shape = RoundedRectangle(cornerRadius: SettingsTVMetrics.rowRadius)
        content
            // Injected in BOTH states: a focused button flips its label's
            // traits to light by itself (design-system trait caveat).
            .environment(\.colorScheme, isFocused ? inverted : scheme)
            .background {
                shape.fill(isFocused ? CinemaColor.onSurface : CinemaColor.surfaceContainerHigh.opacity(0.85))
                    .environment(\.colorScheme, scheme)
            }
            .shadow(color: .black.opacity(isFocused ? 0.35 : 0), radius: 20, y: 10)
            .scaleEffect(isFocused ? SettingsTVMetrics.focusScale : 1)
            .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: isFocused)
    }
}

/// A small control INSIDE a row (the menu editor's switch and arrows): the
/// row's own focus, at its size.
struct SettingsTVControlSurface: ViewModifier {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.isFocused) private var isFocused
    @Environment(\.motionEffectsEnabled) private var motionEffects

    func body(content: Content) -> some View {
        // `colorScheme`, not `darkModeEnabled`: only the first is observed, and
        // the rows kept the old theme until each took focus.
        let scheme = themeManager.colorScheme ?? .dark
        let inverted: ColorScheme = scheme == .dark ? .light : .dark
        content
            .environment(\.colorScheme, isFocused ? inverted : scheme)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(isFocused ? CinemaColor.onSurface : .clear)
                    .environment(\.colorScheme, scheme)
            }
            .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: isFocused)
    }
}

/// Symbol, name, value: the label of a `settingsTVRowButton`. What the setting
/// does is on the left (`help`), never under the name.
struct SettingsTVRow<Value: View>: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.isFocused) private var isFocused

    let icon: String
    let label: String
    let help: String
    /// A category of the landing: its symbol on a square of its colour.
    var square: Color?
    var tint: Color?
    var chevron: String?
    /// A wide value (dots, chips) goes under the name when the line is short.
    var stacksWhenTight = false
    @ViewBuilder let value: Value

    var body: some View {
        Group {
            if stacksWhenTight {
                ViewThatFits(in: .horizontal) {
                    line
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                        HStack(spacing: 0) { name; Spacer(minLength: 0) }
                        value
                    }
                    .padding(.vertical, CinemaSpacing.spacing3)
                }
            } else {
                line
            }
        }
        .padding(.horizontal, SettingsTVMetrics.rowPadding)
        .frame(maxWidth: .infinity, minHeight: SettingsTVMetrics.rowHeight)
        .modifier(SettingsTVRowSurface())
        .settingsTVNote(.init(icon: icon, title: label, text: help, color: square))
    }

    private var line: some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            name
            Spacer(minLength: CinemaSpacing.spacing2)
            value
            if let chevron {
                Image(systemName: chevron)
                    .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
        }
    }

    private var name: some View {
        HStack(spacing: square == nil ? 20 : 24) {
            if let square {
                Image(systemName: icon)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .background(RoundedRectangle(cornerRadius: 14).fill(square))
            } else {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .medium))
                    // The theme's accent is made for the page, not for its ink.
                    .foregroundStyle(tint ?? (isFocused ? CinemaColor.onSurfaceVariant : themeManager.accent))
                    .frame(width: 38)
            }
            Text(label)
                .font(.system(size: CinemaScale.pt(20), weight: square == nil ? .medium : .semibold))
                .foregroundStyle(tint ?? CinemaColor.onSurface)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .layoutPriority(1)
    }
}

/// The name of a set of rows inside a page.
struct SettingsTVSectionLabel: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: CinemaScale.pt(15), weight: .bold))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .tracking(1.5)
            .padding(.leading, SettingsTVMetrics.rowPadding)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row's value in words.
struct SettingsTVValueText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: CinemaScale.pt(18), weight: .regular))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// « Sombre · Clair », « Par défaut · Personnalisé »: every option in the row,
/// the current one filled. The row is ONE focusable unit.
struct SettingsTVChips<ID: Hashable>: View {
    struct Option: Identifiable {
        let id: ID
        let label: String
        var isLocked = false
    }

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.isFocused) private var isFocused
    let options: [Option]
    let selected: ID

    var body: some View {
        HStack(spacing: CinemaSpacing.spacing1) {
            ForEach(options) { option in
                let isSelected = option.id == selected
                HStack(spacing: CinemaSpacing.spacing1) {
                    if option.isLocked {
                        Image(systemName: "lock.fill").font(.system(size: CinemaScale.pt(13), weight: .bold))
                    }
                    Text(option.label)
                        .font(.system(size: CinemaScale.pt(18), weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(isSelected ? (isFocused ? CinemaColor.surface : themeManager.onAccent)
                                 : CinemaColor.onSurfaceVariant)
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.vertical, 9)
                .background {
                    // On the focused row the page's ink, like the row itself:
                    // a pale accent vanished there.
                    if isSelected {
                        RoundedRectangle(cornerRadius: 12).fill(isFocused ? CinemaColor.onSurface : themeManager.accent)
                    }
                }
            }
        }
    }
}

/// The switch drawing of the frame. A season's accent follows the APP's mode
/// (`ThemeManager.modeColor`), so on the inverted focused row « Givre » drew a
/// frost track on a frost row: there it takes the row's own ink or its dark value.
struct SettingsTVSwitch: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.isFocused) private var isFocused
    @Environment(\.seasonID) private var seasonID
    let isOn: Bool

    private var tint: Color {
        guard isFocused, seasonID != nil else { return themeManager.accent }
        return themeManager.colorScheme == .dark ? CinemaColor.onSurface : themeManager.accent(onDarkImage: true)
    }

    var body: some View { CinemaToggleIndicator(isOn: isOn, accent: tint) }
}

/// A switch: the whole row is the button. One VoiceOver element, its name, on /
/// off and what it does.
struct SettingsTVToggleRow: View {
    @Environment(LocalizationManager.self) private var loc
    let icon: String
    let label: String
    let help: String
    let isOn: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            SettingsTVRow(icon: icon, label: label, help: help) {
                SettingsTVSwitch(isOn: isOn)
            }
        }
        .settingsTVRowButton()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(loc.localized(isOn ? "a11y.toggle.on" : "a11y.toggle.off"))
        .accessibilityHint(help)
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { onToggle() }
    }
}

/// A row of two to four named options: Select goes to the next, Left / Right
/// step either way. Its own view, so any page of the frame can use it.
struct SettingsTVChoiceRow<ID: Hashable>: View {
    let icon: String
    let label: String
    let help: String
    let options: [SettingsTVChips<ID>.Option]
    let selected: ID
    let onSelect: (ID) -> Void

    var body: some View {
        Button { step(1, wraps: true) } label: {
            SettingsTVRow(icon: icon, label: label, help: help, stacksWhenTight: true) {
                SettingsTVChips(options: options, selected: selected)
            }
        }
        .settingsTVRowButton()
        .onMoveCommand { direction in
            switch direction {
            case .left: step(-1, wraps: false)
            case .right: step(1, wraps: false)
            default: break
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.id == selected }?.label ?? "")
        .accessibilityHint(help)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { step(1, wraps: true) }
    }

    private func step(_ by: Int, wraps: Bool) {
        guard let at = options.firstIndex(where: { $0.id == selected }) else { return }
        let next = wraps ? (at + by + options.count) % options.count : at + by
        guard options.indices.contains(next), next != at else { return }
        onSelect(options[next].id)
    }
}
#endif
