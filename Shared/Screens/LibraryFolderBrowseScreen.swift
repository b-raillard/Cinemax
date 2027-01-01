import SwiftUI
import CinemaxKit
import JellyfinAPI

/// Browses a folder-of-folders library — Jellyfin **Collections** (BoxSets) or
/// **Playlists**. Each card is itself a folder: a collection opens its fiche,
/// a playlist its own page (`PlaylistDetailScreen`). Reached as a library tab
/// from the custom-menu (library mode; see `MenuConfigStore.libraryTab` →
/// `.libraryFolders`) and, for playlists, from Home's « Vos playlists » rail.
///
/// Playlists get the playlist card (poster-stack cover, a count line that is
/// always laid out), its rename / delete menu, a « Nouvelle playlist » action
/// and a reload on `.cinemaxPlaylistsChanged`. Collections keep the plain
/// poster grid, unchanged. The « Bibliothèque » hub's Collections rubrique
/// is this screen on `.collections`: every collection of the user.
struct LibraryFolderBrowseScreen: View {
    /// Where the folders come from.
    ///
    /// `.playlists` exists so the "all playlists" screen does NOT depend on the
    /// server exposing a Playlists *view*: `getPlaylists` answers for the user
    /// directly. That was the second of the two conditions that made a created
    /// playlist unfindable — the first being that only a `.custom + .library`
    /// menu could reach this screen at all.
    ///
    /// `.collections` is the user's collections wherever they live — no
    /// `parentId`, so it needs no server Collections view either: the
    /// « Bibliothèque » hub's rubrique, Home's « Collections » rail query
    /// without its limit.
    enum Source: Hashable {
        case parent(String)
        case playlists
        case collections
    }

    let source: Source
    let title: String
    /// Drives the empty-state copy + icon (Playlists vs Collections).
    let isPlaylist: Bool
    /// A rubrique of the « Bibliothèque » hub: its view model is kept by the
    /// hub (`LibraryHubCoordinator`), so an attach loads only when the model
    /// is stale (`loadIfNeeded`) instead of on every attach; iOS draws the
    /// title inline, where the hub's rubrique menu hangs; Apple TV draws no
    /// in-scroll title row — the hub's pinned pill row stands in for it and
    /// carries « Nouvelle playlist » (raised through the model's
    /// `managementRequest`).
    let inHub: Bool
    /// Opened by Home's « Tout voir ». On Apple TV a pushed page stands on the
    /// system's grey and its navigation title is drawn above the in-scroll
    /// one: this one draws the backdrop, and no navigation title.
    let isPushed: Bool

    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The given model is the `@State`'s INITIAL value, so a remount gets the
    /// kept one back; without one the screen builds its own, as before.
    @State private var viewModel: FolderBrowseViewModel

    init(
        source: Source,
        title: String,
        isPlaylist: Bool,
        viewModel: FolderBrowseViewModel? = nil,
        inHub: Bool = false,
        isPushed: Bool = false
    ) {
        self.source = source
        self.title = title
        self.isPlaylist = isPlaylist
        self.inHub = inHub
        self.isPushed = isPushed
        _viewModel = State(initialValue: viewModel ?? FolderBrowseViewModel())
    }
    /// Hoisted out of the `LazyVGrid` so `navigationDestination(item:)` is honored
    /// — SwiftUI silently ignores it inside lazy containers (see CLAUDE.md).
    @State private var selection: FolderSelection?

    var body: some View {
        titled(content.serverAbsenceSign(hasContent: viewModel.isLoaded) {
            await viewModel.load(source: source, using: appState)
        })
            #if os(iOS)
            // The hub draws it once behind its four rubriques.
            .background { if !inHub { SeasonalBackdrop().ignoresSafeArea() } }
            // Inline in the hub: the rubrique menu hangs from the title
            // (`LibraryHubScreen`'s `toolbarTitleMenu`), the same bar as Films.
            .navigationBarTitleDisplayMode(inHub ? .inline : .large)
            .toolbar {
                if isPlaylist {
                    PageActionToolbarItem {
                        // No glass button style of its own: iOS 26 already
                        // draws toolbar items in Liquid Glass (toolbar RULE).
                        Button {
                            viewModel.managementRequest = .create
                        } label: {
                            Label(loc.localized("playlist.new.label"), systemImage: "plus")
                        }
                    }
                }
            }
            #else
            .background { if isPushed { SeasonalBackdrop().ignoresSafeArea() } }
            #endif
            .navigationDestination(item: $selection) { sel in
                // A playlist is ORDERED, and only `getPlaylistItems` returns it
                // in order — a `parentId` query cannot.
                if isPlaylist {
                    PlaylistDetailScreen(playlistId: sel.id, title: sel.name, canManage: sel.canManage)
                } else {
                    // A collection gets its own fiche — backdrop, overview,
                    // "Play all", and its members — not a bare scoped grid.
                    // The fiche existed but nothing reached it: this browser
                    // predates it and drilled straight into `parentId`
                    // contents, so "Play all" was unreachable by any route.
                    MediaDetailScreen(itemId: sel.id, itemType: .boxSet)
                }
            }
            .task(id: source) {
                if inHub {
                    await viewModel.loadIfNeeded(source: source, using: appState)
                } else {
                    await viewModel.load(source: source, using: appState)
                }
            }
            // A playlist created, renamed or deleted — here or anywhere else.
            // `load` keeps the grid on screen while it refetches.
            .onReceive(NotificationCenter.default.publisher(for: .cinemaxPlaylistsChanged)) { _ in
                guard isPlaylist else { return }
                Task { await viewModel.load(source: source, using: appState) }
            }
            .playlistManagement($viewModel.managementRequest)
    }

    /// The navigation title — except on Apple TV inside the « Bibliothèque »
    /// hub: there tvOS DRAWS it (a large grey « Playlists » centred above the
    /// page, seen 2026-12-01), above the hub's pinned pill row, which it
    /// pushed ~150 pt lower on Playlists than on Films. The pills name the
    /// rubrique already. Nor on the page Home pushes (`isPushed`), which has
    /// its in-scroll title.
    @ViewBuilder
    private func titled(_ page: some View) -> some View {
        #if os(tvOS)
        if inHub || isPushed {
            page
        } else {
            page.navigationTitle(title)
        }
        #else
        page.navigationTitle(title)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .loading:
            LoadingStateView()
        case .failed(let failure):
            // Mapped like Films (`MediaLibraryViewModel`): an unreachable
            // server reads « Serveur injoignable… » here too, not the generic
            // line it used to show beside Films in the same hub (sweep D-1).
            ErrorStateView(
                message: failure.map { loc.userFacingMessage(for: $0) } ?? loc.localized("error.generic"),
                retryTitle: loc.localized("action.retry")
            ) {
                Task { await viewModel.load(source: source, using: appState) }
            }
        case .empty:
            if isPlaylist {
                // Not a dead end: the first playlist can be made right here.
                EmptyStateView(
                    systemImage: "music.note.list",
                    title: loc.localized("library.playlists.empty"),
                    actionTitle: loc.localized("playlist.new.label"),
                    onAction: { viewModel.managementRequest = .create }
                )
            } else {
                EmptyStateView(
                    systemImage: "rectangle.stack",
                    title: loc.localized("library.collections.empty")
                )
            }
        case .loaded(let folders):
            grid(folders)
        }
    }

    private func grid(_ folders: [BaseItemDto]) -> some View {
        ScrollView {
            #if os(tvOS)
            // The page's own title, in the scroll: as a library tab the page
            // arrived untitled (the reason it was added — the navigation
            // title did not show there). Same in-scroll title
            // `FavoritesScreen` carries. Playlists put their « Nouvelle
            // playlist » beside it (iOS has it in the toolbar), in its own
            // focus section so an up-press from the grid reaches it. In the
            // « Bibliothèque » hub neither title is drawn: the pinned pill row
            // takes this place, and tvOS DID draw the navigation title there,
            // above the row (`titled(_:)`).
            if !inHub {
                HStack(alignment: .center, spacing: CinemaSpacing.spacing4) {
                    Text(title)
                        .font(CinemaFont.display(.small))
                        .foregroundStyle(CinemaColor.onSurface)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isPlaylist {
                        CinemaButton(title: loc.localized("playlist.new.label"), style: .ghost, icon: "plus") {
                            viewModel.managementRequest = .create
                        }
                        .frame(width: CinemaTVLayout.ctaWidth)
                    }
                }
                .focusSection()
                .padding(.horizontal, gridPadding)
                .padding(.top, CinemaSpacing.spacing5)
            }
            #endif

            LazyVGrid(columns: columns, spacing: gridSpacing) {
                ForEach(folders, id: \.id) { folder in
                    if isPlaylist {
                        playlistCard(folder)
                    } else {
                        collectionCard(folder)
                    }
                }
            }
            #if os(tvOS)
            // A section of its own, so Down from the header's « Nouvelle
            // playlist » always enters the grid: the focus engine only moves
            // to what lies in the button's path, and with fewer than six
            // playlists nothing sits under a trailing 240 pt button — focus
            // was trapped between it and the tab bar.
            .focusSection()
            #endif
            .padding(.horizontal, gridPadding)
            .padding(.top, CinemaSpacing.spacing3)
        }
        #if os(tvOS)
        // Clipped in the « Bibliothèque » hub: a row scrolled up under the
        // pinned pills, hidden by the hub's mask only, stayed a focus
        // candidate above them (sweep D1 — `MediaLibraryScreen.browseView`).
        .scrollClipDisabled(!inHub)
        .tvReportsPageScroll(!inHub)
        #else
        // Pull-to-refresh has no gesture on a remote — the modifier is inert
        // on tvOS and only reads as if a refresh were available.
        .refreshable {
            // A change made on another device: the covers and counts are
            // re-asked too, not just the list.
            if isPlaylist { PlaylistPreviewStore.shared.invalidate() }
            await viewModel.load(source: source, using: appState)
        }
        #endif
    }

    /// The playlist card: poster-stack cover, a count line that is always laid
    /// out (cards of one row share a height whatever they know), and the
    /// playlist's rename / delete menu when the server allows it.
    private func playlistCard(_ playlist: BaseItemDto) -> some View {
        PlaylistCardButton(playlist: playlist) {
            if let id = playlist.id {
                ServerAbsence.shared.open {
                    // The RAW name — see `PlaylistDetailScreen.init`.
                    selection = FolderSelection(
                        id: id,
                        name: playlist.name ?? "",
                        canManage: playlist.canDelete == true
                    )
                }
            }
        } onManage: { request in
            viewModel.managementRequest = request
        }
    }

    private func collectionCard(_ folder: BaseItemDto) -> some View {
        Button {
            if let id = folder.id {
                ServerAbsence.shared.open {
                    selection = FolderSelection(id: id, name: folder.name ?? title, canManage: false)
                }
            }
        } label: {
            PosterCard(
                title: folder.name ?? "",
                imageURL: folder.id.map {
                    appState.imageBuilder.posterURL(itemId: $0, tag: folder.primaryImageTagValue)
                },
                subtitle: folder.childCount.map { loc.itemCount($0) }
            )
        }
        #if os(tvOS)
        // Every other card grid in the app carries the focus card
        // style; this one was the sole `.plain` holdout, so its
        // cards neither grew nor brightened under focus.
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        CinemaTVLayout.posterGridColumns
        #else
        // Square playlist covers read best two-up on a phone and four-up on an
        // iPad; collections keep their three 2:3 posters a row.
        let count = isPlaylist
            ? (AdaptiveLayout.form(horizontalSizeClass: sizeClass) == .regular ? 4 : 2)
            : 3
        return Array(repeating: GridItem(.flexible(), spacing: 16), count: count)
        #endif
    }

    private var gridSpacing: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.gridGutter
        #else
        16
        #endif
    }

    private var gridPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }
}

/// `navigationDestination(item:)` payload — the tapped folder's id + display
/// name, and for a playlist whether its page offers rename / delete (the
/// server's `canDelete`).
private struct FolderSelection: Identifiable, Hashable {
    let id: String
    let name: String
    let canManage: Bool
}

@MainActor
@Observable
final class FolderBrowseViewModel {
    enum State {
        case loading
        case loaded([BaseItemDto])
        case empty
        /// The error the read threw, for `userFacingMessage`; `nil` when no
        /// read was made (no signed-in user).
        case failed((any Error)?)
    }

    private(set) var state: State = .loading
    var isLoaded: Bool { if case .loaded = state { true } else { false } }
    /// Rename / delete / create — raised here, hosted by the screen's
    /// `.playlistManagement`, outside the grid (a dialog attached to a grid
    /// cell dies when the cell is recycled). On the model so the
    /// « Bibliothèque » hub's Apple TV pill row, outside this screen, can
    /// raise « Nouvelle playlist ».
    var managementRequest: PlaylistManagementRequest?
    /// Three callers can overlap (`.task`, pull-to-refresh, and the
    /// `.cinemaxPlaylistsChanged` reload): only the newest load may write, or
    /// a slower, older answer could bring back a playlist just deleted.
    @ObservationIgnored private var loads = ContentLoads()
    /// Whether the next `loadIfNeeded` must fetch: true until a load starts,
    /// again after a failure or `markStale()`. Not observed: nothing draws it.
    @ObservationIgnored private var isStale = true

    /// Loads only when nothing loaded yet, the last load failed, or the model
    /// was marked stale — the « Bibliothèque » hub's attach, where the model
    /// outlives its screen (`LibraryHubCoordinator`). The read is the MODEL's,
    /// not the attach's: an unstructured task the attach's cancellation does
    /// not reach. A pick from the iPad sidebar's menu cancelled the page's
    /// `.task` ~50 ms after it started, with no second attach — the read
    /// died with it and the page sat on « Une erreur est survenue »
    /// (simulator, 2026-12-01).
    ///
    /// `isStale` is cleared HERE, before the task is spawned: `load` clears it
    /// too, but only once its task runs, so two calls in the same turn would
    /// both pass the guard and start two fetches.
    func loadIfNeeded(source: LibraryFolderBrowseScreen.Source, using appState: AppState) async {
        guard isStale else { return }
        isStale = false
        await Task { await self.load(source: source, using: appState) }.value
    }

    /// What it shows may be out of date — the next `loadIfNeeded` refetches.
    func markStale() {
        isStale = true
    }

    func load(source: LibraryFolderBrowseScreen.Source, using appState: AppState) async {
        let pass = loads.begin(ContentScope(appState))
        // Cleared before the first await, so a second `loadIfNeeded` arriving
        // meanwhile does not start a parallel load.
        isStale = false
        guard let userId = appState.currentUserId else {
            state = .failed(nil)
            isStale = true
            return
        }
        if pass.replacesAnother || !isLoaded { state = .loading }
        do {
            let folders: [BaseItemDto]
            switch source {
            case .parent(let parentId):
                folders = try await appState.apiClient.getItems(
                    userId: userId,
                    parentId: parentId,
                    sortBy: [.sortName],
                    sortOrder: [.ascending],
                    // `.items` seul : cet écran liste des dossiers, il n'affiche
                    // ni total ni pagination.
                    enableTotalRecordCount: false
                ).items
            case .playlists:
                folders = try await appState.apiClient.getPlaylists(userId: userId)
            case .collections:
                // Every collection, wherever it lives (no `parentId`): Home's
                // « Collections » rail query (`HomeViewModel`) without its
                // `limit: 20` — the rubrique lists them all.
                folders = try await appState.apiClient.getItems(
                    userId: userId,
                    includeItemTypes: [.boxSet],
                    sortBy: [.sortName],
                    sortOrder: [.ascending],
                    enableTotalRecordCount: false,
                    fieldSet: .card
                ).items
            }
            switch loads.verdict(of: pass, now: ContentScope(appState)) {
            case .show: state = folders.isEmpty ? .empty : .loaded(folders)
            case .clear: return forget()
            case .keep, .drop, .fail: return
            }
            // The server answered: the account too, if the launch never got it.
            appState.ensureCurrentUserKnown()
        } catch {
            let verdict = loads.verdict(of: pass, failure: error, hasContent: isLoaded, now: ContentScope(appState))
            if verdict == .drop { return }
            isStale = true // the next attach retries
            if verdict == .clear { return forget() }
            // A read cut short because its page left is not a failure: the
            // error state with « Réessayer » stayed on screen after a pick
            // from the iPad sidebar's menu (2026-12-01). The next attach loads.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            if verdict == .fail { state = .failed(error) }
        }
    }

    /// Read for another account or age cap: the next attach asks again.
    private func forget() {
        state = .loading
        isStale = true
    }
}
