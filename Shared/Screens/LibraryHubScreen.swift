import SwiftUI
import JellyfinAPI

/// The « Bibliothèque » hub tab (`ResolvedTab.Destination.libraryHub`, opt-in
/// per account through Réglages → Interface → Menu principal): one tab for
/// Films, Séries, Collections and Playlists.
///
/// A plain view, the root of the tab's own `NavigationStack` (`MainTabView`):
/// no stack of its own, and never `.tvPushedScreen()` — the rubrique shown is
/// a tab root, so the tvOS Menu button goes to Accueil from it. It mounts ONE
/// rubrique, the one `LibraryHubPolicy.opened` picks from the account's
/// remembered rubrique (Films when none), reusing the existing screens.
struct LibraryHubScreen: View {
    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        switch LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique) {
        case .series:
            MediaLibraryScreen(itemType: .series)
        case .playlists:
            LibraryFolderBrowseScreen(
                source: .playlists, title: loc.localized("library.playlists"), isPlaylist: true)
        case .movies, .collections:
            // `.collections` is not offered yet (`LibraryRubrique.offered`), so
            // `opened` never returns it; listed here for exhaustiveness only.
            MediaLibraryScreen(itemType: .movie)
        }
    }
}
