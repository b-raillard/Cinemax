import SwiftUI
import JellyfinAPI

/// The « Bibliothèque » hub tab (`ResolvedTab.Destination.libraryHub`, opt-in
/// per account through Réglages → Interface → Menu principal): one tab for
/// Films, Séries, Collections and Playlists.
///
/// A plain view, the root of the tab's own `NavigationStack` (`MainTabView`):
/// no stack of its own, and never `.tvPushedScreen()` — the rubrique shown is
/// a tab root, not a navigation level, so the tvOS Menu button never closes
/// it (it goes to the sub-menu row, then to the tab bar). It mounts ONE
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
            #if os(iOS)
            // « Films ⌄ »: the title is the open rubrique (each screen's inline
            // title), its menu the rubriques offered, the open one checked.
            .toolbarTitleMenu {
                Picker(selection: Binding(get: { open }, set: { hub.select($0, in: menuConfig) })) {
                    ForEach(LibraryRubrique.offered) { item in
                        Label(loc.localized(item.titleKey), systemImage: item.icon).tag(item)
                    }
                } label: {
                    Text(loc.localized("library.hub.menu"))
                }
                .pickerStyle(.inline)
            }
            #endif
    }

    @ViewBuilder
    private func rubrique(_ rubrique: LibraryRubrique, profileId: String?) -> some View {
        // Each page is titled by its rubrique (« Films », « Séries »…), the
        // title the menu above hangs from.
        let title = loc.localized(rubrique.titleKey)
        switch rubrique {
        case .series:
            MediaLibraryScreen(
                viewModel: hub.mediaModel(for: .series, profileId: profileId), overrideTitle: title, inHub: true)
        case .playlists:
            LibraryFolderBrowseScreen(
                source: .playlists, title: title, isPlaylist: true,
                viewModel: hub.folderModel(for: .playlists, profileId: profileId), inHub: true)
        case .movies, .collections:
            // `.collections` is not offered yet (`LibraryRubrique.offered`), so
            // `opened` never returns it; listed here for exhaustiveness only.
            MediaLibraryScreen(
                viewModel: hub.mediaModel(for: .movies, profileId: profileId),
                overrideTitle: loc.localized(LibraryRubrique.movies.titleKey), inHub: true)
        }
    }

    /// The mounted page's identity — see `body`.
    private struct MountID: Hashable {
        let rubrique: LibraryRubrique
        let profileId: String?
        let generation: Int
    }
}
