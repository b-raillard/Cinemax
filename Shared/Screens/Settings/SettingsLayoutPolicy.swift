import CoreGraphics

/// How Réglages lays itself out on iOS (design « style », 2026-12-29): the
/// iPhone's one list whose rows push their page, or — with room for both —
/// the list on the left and the page on the right. Pure.
enum SettingsLayoutPolicy {
    /// The narrowest container that holds a list (270) and a page (~410).
    nonisolated static let twoColumnMinWidth: CGFloat = 680
    /// The page's widest, in the right column.
    nonisolated static let contentMaxWidth: CGFloat = 720

    /// Decided on the REAL width of the container — an iPad window, the space
    /// the tab sidebar leaves — never on the device or its orientation. The
    /// size class keeps a landscape iPhone, wide but very short, on its list.
    nonisolated static func usesTwoColumns(width: CGFloat, isRegular: Bool) -> Bool {
        isRegular && width >= twoColumnMinWidth
    }

    nonisolated static func sidebarWidth(for width: CGFloat) -> CGFloat {
        min(max(width * 0.3, 270), 320)
    }

    /// The category the right column shows: the one opened, else the first —
    /// DERIVED, never written, so a window made narrow again comes back to
    /// the list and not to a page nobody opened.
    nonisolated static func columnCategory(selected: SettingsCategory?) -> SettingsCategory {
        selected ?? .appearance
    }
}

/// The iOS list's sets of rows, in order (« Compte » is the profile card
/// above them). Built from `SettingsCategory.visibleCases`, the one gate: a
/// category it returns is in exactly one set, or is the card.
enum SettingsListGroups {
    nonisolated static func groups(of visible: [SettingsCategory]) -> [[SettingsCategory]] {
        let device: Set<SettingsCategory> = [.appearance, .interface, .playback, .liveTV]
        return [
            visible.filter { device.contains($0) },
            visible.filter { !device.contains($0) && $0 != .account }
        ].filter { !$0.isEmpty }
    }
}
