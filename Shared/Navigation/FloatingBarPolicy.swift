import SwiftUI

/// Pure decisions of the iPad's floating top bar (`MainTabView.iOSTabLayout`).
nonisolated enum FloatingBarPolicy {
    /// Whether the window shows the iPad's floating bar and sidebar: an iPad,
    /// at regular width. A narrow iPad window has the phone's bottom bar, and
    /// an iPhone keeps its own bar at every width (landscape Max included).
    static func isShown(isPad: Bool, isRegularWidth: Bool) -> Bool {
        isPad && isRegularWidth
    }

    /// The tabs drawn as an icon alone at the end of the floating bar (system
    /// placement `.pinned`): Recherche and Réglages, where they already END
    /// the menu. Their titles left « Réglages » behind a « > » in portrait.
    /// The system moves a pinned tab to the trailing side whatever its place,
    /// so one the user put before another tab is NOT pinned: it keeps its
    /// title and its order.
    static func pinnedTabIDs(in tabIDs: [String]) -> Set<String> {
        Set(tabIDs.reversed().prefix { $0 == MenuEntry.searchID || $0 == MenuEntry.settingsID })
    }
}
