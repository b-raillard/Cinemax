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

    /// Whether the « Bibliothèque » tab is in the bar. Its kept models are
    /// dropped when it leaves (`LibraryHubCoordinator.reset`): out of the bar,
    /// nothing forwards the refresh notifications to them. Read on the LIVE
    /// resolved tabs, whatever made it leave — the hub flag, the tab switched
    /// off in a custom menu, or a library-mode menu the hub does not apply to.
    nonisolated static func isInBar(_ destinations: [ResolvedTab.Destination]) -> Bool {
        destinations.contains(.libraryHub)
    }

    /// Whether a tap on a tab opens the rubrique popover (iOS). The
    /// `TabView(selection:)` binding's setter receives the SAME id when the
    /// selected tab is tapped again — that is the second tap. Only on the hub
    /// tab, and only while its root is on screen: with a fiche pushed the
    /// system pops to the root, and a menu on top would blur the gesture. A
    /// first arrival (another id before) never opens it.
    nonisolated static func retapShowsMenu(
        previous: String, new: String, hubTabID: String, hubRootVisible: Bool
    ) -> Bool {
        previous == new && new == hubTabID && hubRootVisible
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
///
/// When the tab leaves the bar, `MainTabView` calls `reset()`: the hub's
/// `.onReceive` handlers leave with it, so a kept model would miss every
/// refresh until the tab came back — and show, latched, titles a lowered age
/// cap now hides.
@MainActor @Observable
final class LibraryHubCoordinator {
    /// Bumped by `reset()`. Part of the mounted page's identity
    /// (`LibraryHubScreen`), so a page still mounted when its model is
    /// dropped — the tvOS bar snapshot lags while the menu editor is open —
    /// is remounted on the coordinator's new model instead of keeping the old
    /// one. Observed on purpose: that is what re-renders the hub.
    private(set) var generation = 0
    /// The hub's root page is on screen in its tab (iOS): set by
    /// `LibraryHubScreen`'s appear / disappear, false while a fiche is pushed
    /// or another tab is selected. Read by the tab bar's selection setter
    /// only (`LibraryHubPolicy.retapShowsMenu`), never by a body.
    @ObservationIgnored var isRootVisible = false
    /// The rubrique popover anchored to the « Bibliothèque » tab (iOS) is up.
    /// Observed: it drives the `Tab`'s `.popover(isPresented:)`.
    var isMenuPresented = false
    @ObservationIgnored private var profileId: String?
    @ObservationIgnored private var mediaModels: [LibraryRubrique: MediaLibraryViewModel] = [:]
    @ObservationIgnored private var folderModels: [LibraryRubrique: FolderBrowseViewModel] = [:]

    /// The kept model of a media rubrique (`.movies` / `.series`), built on
    /// first ask.
    func mediaModel(for rubrique: LibraryRubrique, profileId: String?) -> MediaLibraryViewModel {
        assert(rubrique == .movies || rubrique == .series, "not a media rubrique: \(rubrique)")
        adopt(profileId)
        if let kept = mediaModels[rubrique] { return kept }
        let model = MediaLibraryViewModel(itemType: rubrique == .series ? .series : .movie)
        mediaModels[rubrique] = model
        return model
    }

    /// The kept model of a folder rubrique (`.collections` / `.playlists`),
    /// built on first ask.
    func folderModel(for rubrique: LibraryRubrique, profileId: String?) -> FolderBrowseViewModel {
        assert(rubrique == .collections || rubrique == .playlists, "not a folder rubrique: \(rubrique)")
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

    /// A rubrique picked in the title menu, the popover or the iPad sidebar's
    /// menu: remembered for the account, and the popover closes.
    func select(_ rubrique: LibraryRubrique, in menu: MenuConfigStore) {
        menu.setLibraryHubRubrique(rubrique)
        isMenuPresented = false
    }

    /// Drops every kept model — the tab left the bar. Asked again, each
    /// rubrique starts from a new model, with nothing pending. A popover
    /// still up closes: its tab is gone.
    func reset() {
        mediaModels = [:]
        folderModels = [:]
        generation &+= 1
        if isMenuPresented { isMenuPresented = false }
    }

    private func adopt(_ profileId: String?) {
        guard profileId != self.profileId else { return }
        self.profileId = profileId
        mediaModels = [:]
        folderModels = [:]
    }
}
