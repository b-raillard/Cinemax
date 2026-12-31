import SwiftUI

#if os(tvOS)

// MARK: - tvOS Accent Color Picker

extension SettingsScreen {

    var tvAccentColorPicker: some View {
        let isFocused = focusedItem == .accentColor("row")
        let allOptions = AccentOption.visibleCases(rainbowUnlocked: rainbowUnlocked)

        return Button {
            // Cycle to next accent color on press
            if let currentIndex = allOptions.firstIndex(where: { $0.rawValue == themeManager.accentColorKey }) {
                let nextIndex = (allOptions.distance(from: allOptions.startIndex, to: currentIndex) + 1) % allOptions.count
                themeManager.accentColorKey = allOptions[allOptions.index(allOptions.startIndex, offsetBy: nextIndex)].rawValue
            }
        } label: {
            SettingsTVRow(icon: "paintpalette", label: loc.localized("settings.accentColor"),
                          help: SettingsHelp.text("accentColor", loc), stacksWhenTight: true) {
                HStack(spacing: CinemaSpacing.spacing1) {
                    ForEach(allOptions) { option in
                        tvAccentDotDisplay(option)
                    }
                }
            }
        }
        .settingsTVRowButton()
        // The row is ONE focusable unit: VoiceOver reads the current colour's
        // name as its value, and swipes up / down move through the palette the
        // way left / right do on the remote (audit 2026-09-22, U5).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.localized("settings.accentColor"))
        .accessibilityValue(loc.localized(
            (AccentOption(rawValue: themeManager.accentColorKey) ?? .green).nameKey
        ))
        .accessibilityAdjustableAction { direction in
            let options = AccentOption.visibleCases(rainbowUnlocked: rainbowUnlocked)
            guard let index = options.firstIndex(where: { $0.rawValue == themeManager.accentColorKey }) else { return }
            switch direction {
            case .increment where index < options.count - 1:
                themeManager.accentColorKey = options[index + 1].rawValue
            case .decrement where index > 0:
                themeManager.accentColorKey = options[index - 1].rawValue
            default:
                break
            }
        }
        .focused($focusedItem, equals: .accentColor("row"))
        .onMoveCommand { direction in
            guard isFocused else { return }
            let allOpts = AccentOption.visibleCases(rainbowUnlocked: rainbowUnlocked)
            if let currentIndex = allOpts.firstIndex(where: { $0.rawValue == themeManager.accentColorKey }) {
                let idx = allOpts.distance(from: allOpts.startIndex, to: currentIndex)
                switch direction {
                case .left:
                    if idx > 0 {
                        themeManager.accentColorKey = allOpts[allOpts.index(allOpts.startIndex, offsetBy: idx - 1)].rawValue
                    }
                case .right:
                    if idx < allOpts.count - 1 {
                        themeManager.accentColorKey = allOpts[allOpts.index(allOpts.startIndex, offsetBy: idx + 1)].rawValue
                    }
                default:
                    break
                }
            }
        }
    }

    func tvAccentDotDisplay(_ option: AccentOption) -> some View {
        let isSelected = option.rawValue == themeManager.accentColorKey

        return ZStack {
            if option == .rainbow {
                RainbowAccentSwatch(diameter: 36)
            } else {
                Circle()
                    .fill(option.color)
                    .frame(width: 36, height: 36)
            }

            if isSelected {
                Circle()
                    .strokeBorder(CinemaColor.onSurface, lineWidth: 3)
                    .frame(width: 46, height: 46)

                Image(systemName: "checkmark")
                    .font(.system(size: CinemaScale.pt(14), weight: .bold))
                    .foregroundStyle(option == .rainbow ? .white : option.swatchCheckColor)
                    // The rainbow swatch sweeps every hue under the check: a shadow, not a colour.
                    .shadow(color: option == .rainbow ? .black.opacity(0.6) : .clear, radius: 1.5)
            }
        }
        .frame(width: 48, height: 48)
    }
}

#endif
