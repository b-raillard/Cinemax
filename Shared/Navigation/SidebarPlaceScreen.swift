#if os(iOS)
import SwiftUI
import CinemaxKit
import JellyfinAPI

/// The page an iPad sidebar entry opens (`SidebarPlace`): the app's own
/// screens, as reached from Home or the « Bibliothèque » hub.
struct SidebarPlaceScreen: View {
    let place: SidebarPlace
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
        case .genre(let name): SidebarGenreScreen(genre: name)
        }
    }
}

/// One genre: the library page filtered on it, films or series. The library
/// page holds ONE kind, the sidebar's list both: it opens on Films when films
/// carry the genre, else on Séries, and the title's menu changes the kind when
/// both do. Those two lists are the Films and Séries pages' own (cached).
private struct SidebarGenreScreen: View {
    let genre: String
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @State private var kinds: [BaseItemKind] = []
    @State private var model: MediaLibraryViewModel?

    var body: some View {
        Group {
            if let model {
                page(model).id(ObjectIdentifier(model))
            } else {
                LoadingStateView()
                    .navigationTitle(genre)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            guard model == nil else { return }
            async let films = carriesGenre(.movie)
            async let series = carriesGenre(.series)
            kinds = await [(BaseItemKind.movie, films), (.series, series)].filter(\.1).map(\.0)
            open(kinds.first ?? .movie)
        }
    }

    @ViewBuilder
    private func page(_ model: MediaLibraryViewModel) -> some View {
        // The filter sheet can drop the genre: the page is then the whole
        // library, and says so.
        let title = model.sortFilter.selectedGenres == [genre] ? genre : nil
        let screen = MediaLibraryScreen(viewModel: model, overrideTitle: title)
        if kinds.count > 1 {
            screen.toolbarTitleMenu {
                Picker(selection: Binding(get: { model.itemType ?? .movie }, set: { open($0) })) {
                    Label(loc.localized("tab.movies"), systemImage: "film").tag(BaseItemKind.movie)
                    Label(loc.localized("tab.tvShows"), systemImage: "tv.fill").tag(BaseItemKind.series)
                } label: {
                    Text(genre)
                }
                .pickerStyle(.inline)
            }
        } else {
            screen
        }
    }

    private func open(_ kind: BaseItemKind) {
        guard model?.itemType != kind else { return }
        let next = MediaLibraryViewModel(itemType: kind)
        next.sortFilter.selectedGenres = [genre]
        model = next
    }

    private func carriesGenre(_ kind: BaseItemKind) async -> Bool {
        guard let userId = appState.currentUserId else { return false }
        let genres = try? await appState.apiClient.getGenres(userId: userId, includeItemTypes: [kind])
        return genres?.contains(genre) ?? false
    }
}
#endif
