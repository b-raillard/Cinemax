#if os(iOS)
import SwiftUI

/// The page an iPad sidebar entry opens (`SidebarPlace`): the app's own
/// screens, as reached from Home or the « Bibliothèque » hub.
struct SidebarPlaceScreen: View {
    let place: SidebarPlace
    /// The genre page's genre changed on the page itself: what it shows now.
    let onShow: (SidebarPlace) -> Void
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        switch place {
        case .movies: MediaLibraryScreen(itemType: .movie)
        case .series: MediaLibraryScreen(itemType: .series)
        case .collections:
            LibraryFolderBrowseScreen(source: .collections, title: place.title(loc), isPlaylist: false)
        case .playlists:
            LibraryFolderBrowseScreen(source: .playlists, title: place.title(loc), isPlaylist: true)
        case .favorites: FavoritesScreen()
        case .genre(let name): LibraryGenreScreen(genre: name, onShow: onShow)
        }
    }
}
#endif
