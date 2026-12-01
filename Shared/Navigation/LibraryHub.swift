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

// MARK: - LibraryHubCoordinator

/// Keeps the view model of each « Bibliothèque » rubrique, so switching
/// rubrique neither reloads nor replays the skeleton, and routes a refresh to
/// the rubriques that are NOT mounted (the mounted one answers its own
/// notifications, unchanged). Held by `MainTabView` above the `TabView` and
/// injected into the environment.
///
/// The models belong to ONE menu profile (`MenuConfigStore.activeProfileId`):
/// asking for another drops every kept model, so nothing of the previous
/// account survives — asking for the first profile again builds new ones.
///
/// Storage is not observed: the hub reads the models from its `body`, and a
/// get-or-create there must not be a state write during a view update.
@MainActor @Observable
final class LibraryHubCoordinator {
    @ObservationIgnored private var profileId: String?
    @ObservationIgnored private var mediaModels: [LibraryRubrique: MediaLibraryViewModel] = [:]
    @ObservationIgnored private var folderModels: [LibraryRubrique: FolderBrowseViewModel] = [:]

    /// The kept model of a media rubrique (`.movies` / `.series`), built on
    /// first ask. Any other rubrique is answered with a films model.
    func mediaModel(for rubrique: LibraryRubrique, profileId: String?) -> MediaLibraryViewModel {
        adopt(profileId)
        if let kept = mediaModels[rubrique] { return kept }
        let model = MediaLibraryViewModel(itemType: rubrique == .series ? .series : .movie)
        mediaModels[rubrique] = model
        return model
    }

    /// The kept model of a folder rubrique (`.collections` / `.playlists`),
    /// built on first ask.
    func folderModel(for rubrique: LibraryRubrique, profileId: String?) -> FolderBrowseViewModel {
        adopt(profileId)
        if let kept = folderModels[rubrique] { return kept }
        let model = FolderBrowseViewModel()
        folderModels[rubrique] = model
        return model
    }

    /// A tier-1 / tier-2 refresh arrived: noted on every kept media model but
    /// the open one, to run when its rubrique is reopened. A tier-1 also marks
    /// every folder model stale, the open one included — the folder screen has
    /// no catalogue observer of its own (it used to refetch on every attach).
    /// Only existing models: one not built yet loads fresh anyway.
    func noteRefresh(_ tier: LibraryRefreshTier, except open: LibraryRubrique) {
        for (rubrique, model) in mediaModels where rubrique != open {
            model.pendingRefresh.note(tier)
        }
        if tier == .catalogue {
            for model in folderModels.values { model.markStale() }
        }
    }

    /// A playlist was created, renamed, reordered or deleted: the playlists
    /// rubrique reloads when it is reopened. Open, it reloads on its own.
    func notePlaylistsChanged(except open: LibraryRubrique) {
        guard open != .playlists else { return }
        folderModels[.playlists]?.markStale()
    }

    private func adopt(_ profileId: String?) {
        guard profileId != self.profileId else { return }
        self.profileId = profileId
        mediaModels = [:]
        folderModels = [:]
    }
}
