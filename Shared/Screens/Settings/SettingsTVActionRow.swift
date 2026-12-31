import SwiftUI

#if os(tvOS)

// MARK: - tvOS Action Row (shared helper)
//
// The one row that opens something or does something. `help` is what the left
// half says of it (`SettingsTVExplanation`), and its VoiceOver hint; `value`
// its current state in words. Two overloads: most rows live in the generic
// `.toggle(id)` focus lane, a few have a `SettingsFocus` case of their own.

extension SettingsScreen {

    func tvActionRow(
        id: String,
        icon: String,
        label: String,
        help: String,
        value: String? = nil,
        chevron: String? = nil,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        tvActionRow(focus: .toggle(id), icon: icon, label: label, help: help,
                    value: value, chevron: chevron, tint: tint, action: action)
    }

    func tvActionRow(
        focus: SettingsFocus,
        icon: String,
        label: String,
        help: String,
        value: String? = nil,
        chevron: String? = nil,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            SettingsTVRow(icon: icon, label: label, help: help, tint: tint, chevron: chevron) {
                if let value { SettingsTVValueText(value) }
            }
        }
        .settingsTVRowButton()
        .focused($focusedItem, equals: focus)
        .accessibilityHint(help)
    }
}

#endif
