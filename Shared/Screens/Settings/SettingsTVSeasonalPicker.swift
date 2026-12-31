import SwiftUI

#if os(tvOS)

// MARK: - tvOS Seasonal Theme Picker (lot C)

extension SettingsScreen {
    /// Automatique / Désactivé / Halloween — one row like the language
    /// picker: a press moves to the next choice, Left / Right step either
    /// way, wrapping. The chip lit is the EFFECTIVE choice (a forced Halloween
    /// the tier refuses reads Automatique). Halloween at any date is the
    /// Pro's: locked, its chip wears a lock, and reaching it raises the Pro
    /// sheet (`ProFeatureAccess.admit`) while the selection STAYS where it
    /// was (`SeasonalSetting.stepped`) — nothing is written the user did not
    /// choose; the other direction still reaches every free choice.
    var tvSeasonalPicker: some View {
        let isFocused = focusedItem == .toggle("seasonalTheme")
        let selected = seasonal.effectiveSetting
        let forcedLocked = proAccess?.allows(.seasonalAllYear) == false
        // « Halloween du 1 oct. au 2 nov. … », the dates of each theme.
        let help = SettingsHelp.text("seasonalTheme", loc) + "\n" + SeasonalSettingsText.catalogueSummary(loc: loc)

        return Button {
            tvStepSeasonal(by: 1)
        } label: {
            SettingsTVRow(icon: "calendar", label: loc.localized("settings.seasonal.toggle"),
                          help: help, stacksWhenTight: true) {
                SettingsTVChips(
                    options: SeasonalSetting.choices.map {
                        .init(id: $0, label: loc.localized($0.labelKey),
                              isLocked: $0.forcedSeasonID != nil && forcedLocked)
                    },
                    selected: selected
                )
            }
        }
        .settingsTVRowButton()
        // One element: « Thème éphémère, Automatique ».
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.localized("settings.seasonal.toggle"))
        .accessibilityValue(loc.localized(selected.labelKey))
        .accessibilityHint(help)
        .focused($focusedItem, equals: .toggle("seasonalTheme"))
        .onMoveCommand { direction in
            guard isFocused else { return }
            switch direction {
            case .left: tvStepSeasonal(by: -1)
            case .right: tvStepSeasonal(by: 1)
            default: break
            }
        }
    }

    func tvStepSeasonal(by step: Int) {
        let next = seasonal.effectiveSetting.stepped(by: step) { choice in
            choice.forcedSeasonID == nil || proAccess?.admit(.seasonalAllYear) != false
        }
        seasonal.setSetting(next)
    }
}

#endif
