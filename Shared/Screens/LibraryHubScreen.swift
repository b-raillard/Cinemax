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
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        let open = LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)
        let profileId = menuConfig.activeProfileId
        // The stack is the identity boundary: what hangs from it below (the
        // root probe, the chooser) keeps its identity across a rubrique
        // switch. Hung straight on the `.id`'d page, the probe was remounted
        // with it — the new page's appear, THEN the old one's disappear, which
        // left `isRootVisible` false and the second tap dead (simulator,
        // 2026-12-01).
        ZStack {
            rubrique(open, profileId: profileId)
                // The rubrique, the account and the coordinator's generation:
                // the screens keep their model as `@State`, so a new model
                // needs a new identity to be taken up — `.id(rubrique)` alone
                // would keep the previous account's page (or a model `reset()`
                // dropped) on screen, orphaned from the coordinator.
                .id(MountID(rubrique: open, profileId: profileId, generation: hub.generation))
        }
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
            // Whether the root is on screen, for the tab's second tap
            // (`LibraryHubPolicy.retapShowsMenu`). On the stack above, so a
            // rubrique switch never touches it; a pushed fiche or another tab
            // does, and closes a chooser still up.
            //
            // The second tap's chooser hangs from here: a popover whose arrow
            // points at the page's top centre, just under the title. The PAGE
            // presents it, never the `Tab` — a `.popover` on a `Tab` made
            // UIKit assert « UIViewController cannot be shared between
            // multiple UITab » whenever the tab set changed (2026-12-01).
            .background {
                Color.clear
                    .onAppear { hub.isRootVisible = true }
                    .onDisappear {
                        hub.isRootVisible = false
                        if hub.isMenuPresented { hub.isMenuPresented = false }
                    }
                    .popover(
                        isPresented: Binding(get: { hub.isMenuPresented }, set: { hub.isMenuPresented = $0 }),
                        attachmentAnchor: .point(.top),
                        arrowEdge: .top
                    ) {
                        // A presentation: the environment is handed over.
                        LibraryRubriqueMenuList()
                            .environment(menuConfig)
                            .environment(hub)
                            .environment(loc)
                            .environment(themeManager)
                            .preferredColorScheme(themeManager.colorScheme)
                            .presentationCompactAdaptation(.popover)
                    }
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

#if os(iOS)
/// The rubriques in the popover the « Bibliothèque » tab's second tap opens
/// (`MainTabView`'s selection setter, `LibraryHubPolicy.retapShowsMenu`;
/// presented by `LibraryHubScreen` under the title): one row per rubrique
/// offered, the open one checked. Picking one opens it and closes the popover
/// (`LibraryHubCoordinator.select`). A presentation: its presenter injects
/// the environment by hand.
struct LibraryRubriqueMenuList: View {
    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(LibraryHubCoordinator.self) private var hub
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 28

    var body: some View {
        let open = LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(LibraryRubrique.offered) { rubrique in
                let title = loc.localized(rubrique.titleKey)
                Button {
                    hub.select(rubrique, in: menuConfig)
                } label: {
                    HStack(spacing: CinemaSpacing.spacing3) {
                        Image(systemName: rubrique.icon)
                            .frame(width: iconWidth)
                        Text(title)
                            // The popover cannot grow past the screen: at
                            // the largest accessibility sizes « Playlists »
                            // truncated (iPhone, 2026-12-01) — it shrinks a
                            // little instead.
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer(minLength: CinemaSpacing.spacing3)
                        Image(systemName: "checkmark")
                            .foregroundStyle(themeManager.accent)
                            .opacity(rubrique == open ? 1 : 0)
                    }
                    .font(CinemaFont.dynamicBody)
                    .foregroundStyle(CinemaColor.onSurface)
                    .padding(.vertical, CinemaSpacing.spacing2)
                    .padding(.horizontal, CinemaSpacing.spacing3)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(title))
                .accessibilityAddTraits(rubrique == open ? .isSelected : [])
            }
        }
        .padding(.vertical, CinemaSpacing.spacing1)
        .frame(minWidth: 240)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(loc.localized("library.hub.menu")))
    }
}
#endif
