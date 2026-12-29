import SwiftUI

#if os(tvOS)

// MARK: - tvOS Language Picker

extension SettingsScreen {

    var tvLanguagePicker: some View {
        let isFocused = focusedItem == .language("row")

        return Button {
            // Each press moves to the next language, wrapping.
            loc.languageCode = AppLanguage.next(after: loc.languageCode)
        } label: {
            SettingsTVRow(icon: "globe", label: loc.localized("settings.language"),
                          help: SettingsHelp.text("language", loc), stacksWhenTight: true) {
                SettingsTVChips(
                    options: AppLanguage.supported.map { .init(id: $0, label: loc.localized(AppLanguage.nameKey($0))) },
                    selected: loc.languageCode
                )
            }
        }
        .settingsTVRowButton()
        // Both chips' labels would otherwise be read with nothing saying which
        // one is on: the row reads as « Langue, Français ».
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.localized("settings.language"))
        .accessibilityValue(loc.localized(AppLanguage.nameKey(loc.languageCode)))
        .focused($focusedItem, equals: .language("row"))
        .onMoveCommand { direction in
            guard isFocused else { return }
            switch direction {
            case .left:
                loc.languageCode = AppLanguage.next(after: loc.languageCode, step: -1)
            case .right:
                loc.languageCode = AppLanguage.next(after: loc.languageCode)
            default:
                break
            }
        }
    }
}

#endif
