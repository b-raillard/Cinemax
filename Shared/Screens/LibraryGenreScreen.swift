#if os(iOS)
import SwiftUI
import CinemaxKit
import JellyfinAPI

/// One genre, films or series: the page an iPad sidebar genre and a search
/// tile both open. It is the library's grid on ONE kind — a tile says which,
/// the sidebar opens on Films when films carry the genre — and its title's
/// menu changes the kind when both do. The genre list per kind is the Films and
/// Séries pages' own request (cached).
struct LibraryGenreScreen: View {
    let genre: String
    /// What the page shows, when its own genre list changes it — the sidebar's
    /// open row follows.
    let onShow: (SidebarPlace) -> Void
    @Environment(AppState.self) private var appState
    /// Each kind's genres, once known.
    @State private var genres: [BaseItemKind: [String]] = [:]
    @State private var model: MediaLibraryViewModel?

    /// `kind`: what to open on, when the caller knows.
    init(genre: String, kind: BaseItemKind? = nil, onShow: @escaping (SidebarPlace) -> Void = { _ in }) {
        self.genre = genre
        self.onShow = onShow
        _model = State(initialValue: kind.map { Self.model($0, genre: genre) })
    }

    var body: some View {
        Group {
            if let model {
                let shown = model.shownGenre
                let place = shown.map(SidebarPlace.genre) ?? (model.itemType == .series ? .series : .movies)
                MediaLibraryScreen(
                    viewModel: model, overrideTitle: shown,
                    kindSwitch: LibraryKindSwitch(kinds: kinds(for: shown)) { open($0) }
                )
                .id(ObjectIdentifier(model))
                .onChange(of: place) { onShow(place) }
            } else {
                LoadingStateView()
                    .navigationTitle(genre)
                    .navigationBarTitleDisplayMode(.inline)
                    // The library writes it on the page. Removed here too:
                    // over Search, the bar kept this one beside the other.
                    .toolbar(removing: .title)
            }
        }
        .task {
            guard genres.isEmpty, let userId = appState.currentUserId else { return }
            let api = appState.apiClient
            async let films = try? api.getGenres(userId: userId, includeItemTypes: [.movie])
            async let series = try? api.getGenres(userId: userId, includeItemTypes: [.series])
            genres = await [.movie: films ?? [], .series: series ?? []]
            if model == nil { model = Self.model(kinds(for: genre).first ?? .movie, genre: genre) }
        }
    }

    /// The kinds that carry this genre; with none chosen, those that have any.
    private func kinds(for genre: String?) -> [BaseItemKind] {
        [BaseItemKind.movie, .series].filter { kind in
            guard let list = genres[kind] else { return false }
            return genre.map(list.contains) ?? !list.isEmpty
        }
    }

    /// The other kind, on what the page shows now.
    private func open(_ kind: BaseItemKind) {
        guard let model, model.itemType != kind else { return }
        self.model = Self.model(kind, genre: model.shownGenre)
    }

    private static func model(_ kind: BaseItemKind, genre: String?) -> MediaLibraryViewModel {
        let model = MediaLibraryViewModel(itemType: kind)
        model.showEveryTitle(genre: genre)
        return model
    }
}
#endif
