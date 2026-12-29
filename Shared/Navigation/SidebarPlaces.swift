import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - SidebarPlace

/// One entry of the iPad sidebar, under the tabs: a way straight into a part of
/// the library. Never a tab (`MainTabView.iOSTabLayout`), so never in the bar.
enum SidebarPlace: Hashable, Identifiable, Sendable {
    case movies, series, collections, playlists, favorites
    case genre(String)

    var id: Self { self }

    init(_ rubrique: LibraryRubrique) {
        switch rubrique {
        case .movies: self = .movies
        case .series: self = .series
        case .collections: self = .collections
        case .playlists: self = .playlists
        }
    }

    /// The « Bibliothèque » hub's rubrique showing the same thing, if any.
    var rubrique: LibraryRubrique? {
        switch self {
        case .movies: .movies
        case .series: .series
        case .collections: .collections
        case .playlists: .playlists
        case .favorites, .genre: nil
        }
    }

    @MainActor func title(_ loc: LocalizationManager) -> String {
        switch self {
        case .genre(let name): name
        case .favorites: loc.localized("home.favorites")
        case .movies, .series, .collections, .playlists:
            rubrique.map { loc.localized($0.titleKey) } ?? ""
        }
    }

    var icon: String {
        switch self {
        case .genre: "tag"
        case .favorites: "heart"
        case .movies, .series, .collections, .playlists: rubrique?.icon ?? ""
        }
    }
}

// MARK: - SidebarPolicy

/// Pure decisions of the iPad sidebar's own entries.
nonisolated enum SidebarPolicy {
    /// A library tagged by its files can hold hundreds of genres; the library
    /// page lists them all.
    static let genreLimit = 40

    /// « Bibliothèque »: what this server has, minus what is already a tab of
    /// the menu. `collectionTypes`: the kind of each of the account's
    /// libraries (`nil` inside = a mixed one), or `nil` while not known — then
    /// Favoris alone, which needs no library.
    static func libraryPlaces(
        tabs: [ResolvedTab.Destination], collectionTypes: [String?]?
    ) -> [SidebarPlace] {
        let types = collectionTypes ?? []
        let hasMixed = types.contains(nil) || types.contains("mixed")
        var places: [SidebarPlace] = []
        if hasMixed || types.contains("movies"), !isTab(.movie, in: tabs) { places.append(.movies) }
        if hasMixed || types.contains("tvshows"), !isTab(.series, in: tabs) { places.append(.series) }
        if types.contains("boxsets"), !isFolderTab(playlists: false, in: tabs) { places.append(.collections) }
        if types.contains("playlists"), !isFolderTab(playlists: true, in: tabs) { places.append(.playlists) }
        places.append(.favorites)
        return places
    }

    static func genrePlaces(_ genres: [String]) -> [SidebarPlace] {
        genres
            .filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .prefix(genreLimit)
            .map(SidebarPlace.genre)
    }

    /// Films or Séries as a tab: the built-in one, or a library of that kind
    /// surfaced by a library menu.
    private static func isTab(_ kind: BaseItemKind, in tabs: [ResolvedTab.Destination]) -> Bool {
        tabs.contains { tab in
            switch tab {
            case .mediaLibrary(let tabKind): tabKind == kind
            case .libraryView(_, _, let tabKind): tabKind == kind
            default: false
            }
        }
    }

    private static func isFolderTab(playlists: Bool, in tabs: [ResolvedTab.Destination]) -> Bool {
        tabs.contains { tab in
            if case .libraryFolders(_, _, let isPlaylist) = tab { return isPlaylist == playlists }
            return false
        }
    }
}

// MARK: - SidebarContent

/// What the sidebar knows of the account's library: the kinds of its libraries
/// and its genres. Two requests per account and per catalogue refresh, and the
/// genres' is the very one the home page makes (same cache entry). Of ONE
/// account: another account reads nothing until its own answer lands.
@MainActor @Observable
final class SidebarContent {
    private(set) var accountKey: String?
    private(set) var collectionTypes: [String?]?
    private(set) var genres: [String] = []

    /// A request that fails keeps what the same account already had.
    func load(accountKey: String?, userId: String?, api: any LibraryAPI) async {
        guard let accountKey, let userId else { return }
        async let viewsAnswer = try? api.getUserViews(userId: userId)
        async let genresAnswer = try? api.getGenres(userId: userId, includeItemTypes: [.movie, .series])
        let types = await viewsAnswer.map { $0.map { $0.collectionType?.rawValue } }
        let genreNames = await genresAnswer
        guard !Task.isCancelled else { return }
        if accountKey != self.accountKey {
            self.accountKey = accountKey
            collectionTypes = types
            genres = genreNames ?? []
            return
        }
        if let types, types != collectionTypes { collectionTypes = types }
        if let genreNames, genreNames != genres { genres = genreNames }
    }
}
