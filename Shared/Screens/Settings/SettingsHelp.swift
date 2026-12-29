import Foundation

/// « What does this do? », in a sentence or two: the left half of Réglages on
/// Apple TV, one text per category, page and setting — `settings.help.<id>`,
/// `<id>` being the row's own (`SettingsToggleRow.id`…).
enum SettingsHelp {
    static func key(_ id: String) -> String { "settings.help.\(id)" }

    static func key(_ category: SettingsCategory) -> String { key("category.\(category.rawValue)") }
    static func key(_ sub: InterfaceSubcategory) -> String { key("interface.\(sub.rawValue)") }

    /// The Debug switches share one sentence: test tools, never in the store.
    static func key(toggle id: String) -> String { key(id.hasPrefix("debug") ? "debugTool" : id) }

    @MainActor static func text(_ id: String, _ loc: LocalizationManager) -> String { loc.localized(key(id)) }
}
