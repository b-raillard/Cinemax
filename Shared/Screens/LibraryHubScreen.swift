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
/// remembered rubrique (Films when none), reusing the existing screens on the
/// view models `LibraryHubCoordinator` keeps — a switch back to a rubrique
/// gets its loaded page again, no reload, no skeleton.
///
/// The mounted rubrique answers the refresh notifications itself, unchanged;
/// this view forwards them to the coordinator for the rubriques NOT mounted.
struct LibraryHubScreen: View {
    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(LibraryHubCoordinator.self) private var hub
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        let open = LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)
        let profileId = menuConfig.activeProfileId
        rubrique(open, profileId: profileId)
            // The rubrique, the account and the coordinator's generation: the
            // screens keep their model as `@State`, so a new model needs a new
            // identity to be taken up — `.id(rubrique)` alone would keep the
            // previous account's page (or a model `reset()` dropped) on
            // screen, orphaned from the coordinator.
            .id(MountID(rubrique: open, profileId: profileId, generation: hub.generation))
            .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { _ in
                hub.noteRefresh(.catalogue, except: open)
            }
            .onReceive(NotificationCenter.default.publisher(for: .cinemaxItemUserDataChanged)) { _ in
                hub.noteRefresh(.userData, except: open)
            }
            .onReceive(NotificationCenter.default.publisher(for: .cinemaxPlaylistsChanged)) { _ in
                hub.notePlaylistsChanged(except: open)
            }
    }

    @ViewBuilder
    private func rubrique(_ rubrique: LibraryRubrique, profileId: String?) -> some View {
        switch rubrique {
        case .series:
            MediaLibraryScreen(viewModel: hub.mediaModel(for: .series, profileId: profileId), inHub: true)
        case .playlists:
            LibraryFolderBrowseScreen(
                source: .playlists, title: loc.localized("library.playlists"), isPlaylist: true,
                viewModel: hub.folderModel(for: .playlists, profileId: profileId), inHub: true)
        case .movies, .collections:
            // `.collections` is not offered yet (`LibraryRubrique.offered`), so
            // `opened` never returns it; listed here for exhaustiveness only.
            MediaLibraryScreen(viewModel: hub.mediaModel(for: .movies, profileId: profileId), inHub: true)
        }
    }

    /// The mounted page's identity — see `body`.
    private struct MountID: Hashable {
        let rubrique: LibraryRubrique
        let profileId: String?
        let generation: Int
    }
}
