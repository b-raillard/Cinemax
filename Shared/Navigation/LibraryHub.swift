import Foundation

// MARK: - LibraryRubrique

/// One rubrique of the « Bibliothèque » hub tab — always these four, in this
/// order. The one last opened is remembered per account
/// (`MenuProfile.libraryHubRubrique`, `MenuConfigStore.setLibraryHubRubrique`).
enum LibraryRubrique: String, Codable, CaseIterable, Identifiable, Sendable {
    case movies, series, collections, playlists

    var id: String { rawValue }

    /// Localization key of the rubrique's title.
    var titleKey: String {
        switch self {
        case .movies: "tab.movies"
        case .series: "tab.tvShows"
        case .collections: "library.collections"
        case .playlists: "library.playlists"
        }
    }

    /// SF Symbol of the rubrique.
    var icon: String {
        switch self {
        case .movies: "film"
        case .series: "tv.fill"
        case .collections: "rectangle.stack.fill"
        case .playlists: "music.note.list"
        }
    }

    /// The rubriques the hub offers today. Collections joins once its
    /// rubrique is built.
    static var offered: [Self] {
        [.movies, .series, .playlists]
    }
}

// MARK: - LibraryHubPolicy

/// Pure decisions of the « Bibliothèque » hub.
enum LibraryHubPolicy {
    /// The rubrique the hub opens on: the remembered one while it is offered,
    /// else the first offered (Films).
    nonisolated static func opened(
        remembered: LibraryRubrique?, offered: [LibraryRubrique] = LibraryRubrique.offered
    ) -> LibraryRubrique {
        if let remembered, offered.contains(remembered) { return remembered }
        return offered.first ?? .movies
    }
}
