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
    #if os(tvOS)
    /// The pinned row's height, which the pages' hero gives way to.
    @State private var pillRowHeight: CGFloat = 0
    #else
    @State private var tablet: TabletLayout?
    #endif

    var body: some View {
        let open = LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)
        let profileId = menuConfig.activeProfileId
        #if os(tvOS)
        // Apple TV: the pill row is HOISTED above the page, outside the
        // rubrique's `.id` and every state branch (skeleton, error, empty), so
        // it keeps ONE identity whatever the page does — torn down, focus
        // escaped to the tab bar (spike, 2026-12-01). It stays pinned while the
        // page scrolls (owner, 2026-12-01; Menu from the content brings focus
        // back to it, `.tvSubMenu`). Nothing but the Films / Séries backdrop
        // passes under the background-less pills. The season's
        // backdrop and frost are drawn here, once, behind and over both — the
        // screens skip their own in the hub (`MediaLibraryScreen.inHub`).
        // The Films / Séries backdrop fills the screen from BEHIND the row and
        // the menu, so the page is not cut at the row's edge: its scroll view
        // clips there itself (`scrollClipDisabled(!inHub)`, D1), and the row is
        // drawn over it.
        ZStack {
            SeasonalBackdrop(cornerDecor: false).ignoresSafeArea()
            VStack(spacing: 0) {
                LibraryHubPillRow(open: open, trailing: trailingModel(for: open, profileId: profileId))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pillRowHeight = $0 }
                    .zIndex(1)
                page(open, profileId: profileId)
                    // The page takes ALL the height under the row. Its
                    // spinner, empty and error states are not greedy (and the
                    // screen's own backdrop, the one greedy child, is the
                    // hub's here): without this the `{row; page}` stack took
                    // its intrinsic height and the ZStack centred it — the
                    // row sat mid-screen (y 382–544 instead of 173) until a
                    // ScrollView arrived (seen 2026-12-01).
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.heroTopInset, pillRowHeight)
                    // Down from the row's right end (sort, « Filtres »,
                    // « Nouvelle playlist ») found nothing straight below and
                    // stayed put — the page's controls sit at the left. As a
                    // section, the page takes that press (seen 2026-12-01).
                    .focusSection()
            }
            SeasonalTopDecor().ignoresSafeArea()
        }
        #else
        // The season's backdrop and frost, drawn ONCE here behind every
        // rubrique, as on Apple TV: Films and Séries drew their own, the
        // folder pages (Collections, Playlists) none — a plain black page
        // beside a seasonal one (sweep O4). The screens skip theirs in the hub
        // (`MediaLibraryScreen.inHub`); the standalone tabs keep their look.
        ZStack {
            TabletLayoutReader(layout: $tablet)
            SeasonalBackdrop(cornerDecor: false).ignoresSafeArea()
            page(open, profileId: profileId)
                // On iPad the hub writes the title itself, where the system
                // did (centred under the tab bar) but on glass: the system's
                // has no ground, and on the hero's picture it was dark on dark
                // in light mode. An inset, so every page still starts under
                // it. Never a toolbar item: `.principal` and, in portrait,
                // `.topBarLeading` — the profile with it — fold into « ••• ».
                .safeAreaInset(edge: .top, spacing: 0) {
                    if tablet != nil {
                        LibraryRubriqueMenu(open: open)
                            .padding(.bottom, 6)
                            .frame(maxWidth: .infinity)
                    }
                }
            if tablet == nil {
                // « Films ⌄ »: the title is the open rubrique (each screen's
                // inline title), its menu the rubriques offered, the open one
                // checked. On a layer, not on the page: without its title the system
                // folds the menu into « ••• », even empty.
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .toolbarTitleMenu { LibraryRubriquePicker() }
            }
            SeasonalTopDecor().ignoresSafeArea()
        }
            .toolbar(removing: tablet == nil ? nil : .title)
        #endif
    }

    #if os(tvOS)
    /// The open rubrique's kept model the row's trailing controls act on,
    /// resolved HERE, where `hub.generation` is read (the page's identity):
    /// after `reset()` the row receives the NEW model as an input, so it
    /// re-renders bound to the model the remounted page uses.
    private func trailingModel(for open: LibraryRubrique, profileId: String?) -> LibraryHubTrailingModel {
        switch LibraryHubPolicy.trailingControls(for: open) {
        case .sortFilter: .sortFilter(hub.mediaModel(for: open, profileId: profileId))
        case .newPlaylist: .newPlaylist(hub.folderModel(for: .playlists, profileId: profileId))
        case .none: .none
        }
    }
    #endif

    /// The open rubrique's page, with its identity and the refresh routing.
    private func page(_ open: LibraryRubrique, profileId: String?) -> some View {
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
        case .collections:
            // Every collection of the user; a card opens the collection's
            // fiche, as everywhere else. No management action: nothing beside
            // the pills on Apple TV (`LibraryHubPolicy.trailingControls`).
            LibraryFolderBrowseScreen(
                source: .collections, title: title, isPlaylist: false,
                viewModel: hub.folderModel(for: .collections, profileId: profileId), inHub: true)
        case .playlists:
            LibraryFolderBrowseScreen(
                source: .playlists, title: title, isPlaylist: true,
                viewModel: hub.folderModel(for: .playlists, profileId: profileId), inHub: true)
        case .movies:
            MediaLibraryScreen(
                viewModel: hub.mediaModel(for: .movies, profileId: profileId), overrideTitle: title, inHub: true)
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
/// The rubriques offered, the open one checked: the title menu's content.
private struct LibraryRubriquePicker: View {
    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(LibraryHubCoordinator.self) private var hub
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        let open = LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)
        Picker(selection: Binding(get: { open }, set: { hub.select($0, in: menuConfig) })) {
            ForEach(LibraryRubrique.offered) { item in
                Label(loc.localized(item.titleKey), systemImage: item.icon).tag(item)
            }
        } label: {
            Text(loc.localized("library.hub.menu"))
        }
        .pickerStyle(.inline)
    }
}

/// The same menu under a glass title, in the system title's place: the iPad's.
private struct LibraryRubriqueMenu: View {
    let open: LibraryRubrique

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        Menu {
            LibraryRubriquePicker()
        } label: {
            HStack(spacing: 6) {
                Text(loc.localized(open.titleKey))
                    .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: CinemaScale.pt(11), weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(CinemaColor.onSurface)
            .padding(.horizontal, 16)
            .frame(minHeight: 34)
            .glassEffect(.regular.interactive(), in: .capsule)
            // 44 pt to the touch, 34 to the eye.
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .padding(.vertical, -5)
    }
}
#endif

#if os(tvOS)
// MARK: - Apple TV pill row

/// The Apple TV rubrique chooser, in place of the page title: one pill per
/// offered rubrique (the open one filled), then the open rubrique's own
/// controls (`LibraryHubPolicy.trailingControls`) — count, sort and
/// « Filtres » for Films / Séries, « Nouvelle playlist » for Playlists.
///
/// No background (the library top-bar RULE). Chip focus level
/// (`TVFilterChipButtonStyle`); on the FILLED open pill the accent ring is
/// drawn OUTSIDE the capsule, after a gap (`ringOutside`) — validated by the
/// owner, 2026-12-01.
/// A pill changes the rubrique on click only, and focus stays on it: the row
/// lives outside the page and keeps its identity across the change.
///
/// The row is the tab's SUB-MENU (`.tvSubMenu`): Menu from the page puts
/// focus back on the OPEN pill; Menu from anywhere in the row (pills or
/// trailing controls) goes to the tab bar.
private struct LibraryHubPillRow: View {
    let open: LibraryRubrique
    /// The open rubrique's controls with their kept model, resolved by the
    /// parent: the row sits outside the page's `.id` and the kept models are
    /// not observed, so the model must be an INPUT — after `reset()` it is a
    /// new instance and the row re-renders bound to it (otherwise sort /
    /// « Filtres » / « Nouvelle playlist » would raise a flag nothing
    /// presents).
    let trailing: LibraryHubTrailingModel

    @Environment(MenuConfigStore.self) private var menuConfig
    @Environment(LibraryHubCoordinator.self) private var hub
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

    @FocusState private var focus: LibraryRubrique?
    /// Focus is on one of the trailing controls — still « in the row » for
    /// the Menu button.
    @FocusState private var trailingHasFocus: Bool

    var body: some View {
        HStack(alignment: .center, spacing: CinemaSpacing.spacing3) {
            HStack(alignment: .center, spacing: CinemaSpacing.spacing3) {
                ForEach(LibraryRubrique.offered) { rubrique in
                    pill(rubrique)
                }
            }
            // Never truncated, never moved: at 130 % in German the four
            // pills were cut to « Samml… » / « Playli… » to make room for the
            // count (seen 2026-12-01). The count gives way instead
            // (`LibraryTVSortFilterControls`).
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(loc.localized("library.hub.rubriques.a11y"))

            Spacer(minLength: CinemaSpacing.spacing4)

            // Zero height: the pills alone set the row's height. Laid out
            // normally, the taller « Nouvelle playlist » CTA made the row
            // 26 pt taller on Playlists — the pills and the page moved on
            // every rubrique change (seen 2026-12-01); the controls overhang
            // into the row's padding instead. (An `.overlay` did the same
            // for the height but left the sort / « Filtres » labels truncated
            // after a sort change made under the sheet.)
            trailingControls
                .focused($trailingHasFocus)
                .frame(height: 0)
                // No layout priority needed: measured without one
                // (2026-12-01), the count stays at 100 % in French and the
                // frames at 130 % in German are unchanged.
        }
        .padding(.vertical, CinemaSpacing.spacing3)
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .focusSection()
        // The first Down from the tab bar, and Up from the page, land on the
        // OPEN pill — not the nearest one (spike, 2026-12-01).
        .defaultFocus($focus, open, priority: .userInitiated)
        // The open rubrique is read from the store when Menu RUNS this: the
        // entry keeps this closure until focus next enters or leaves the row,
        // and a pill click changes the rubrique without either.
        .tvSubMenu(hasFocus: focus != nil || trailingHasFocus) {
            focus = LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)
        }
    }

    private func pill(_ rubrique: LibraryRubrique) -> some View {
        let isOpen = rubrique == open
        return Button {
            hub.select(rubrique, in: menuConfig)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: rubrique.icon)
                    .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                Text(loc.localized(rubrique.titleKey))
                    .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isOpen ? themeManager.onAccentContainer : CinemaColor.onSurfaceVariant)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(isOpen ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh)
            .clipShape(Capsule())
        }
        // The filled open pill's ring sits OUTSIDE it, after a gap, in the
        // accent every other pill's ring uses — one focus cue for all pills
        // (validated by the owner 2026-12-01: the `onAccentContainer` ring
        // drawn on its edge did not read).
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent, ringOutside: isOpen))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focus, equals: rubrique)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    @ViewBuilder
    private var trailingControls: some View {
        switch trailing {
        case .sortFilter(let model):
            LibraryTVSortFilterControls(viewModel: model)
        case .newPlaylist(let model):
            CinemaButton(title: loc.localized("playlist.new.label"), style: .ghost, icon: "plus") {
                model.managementRequest = .create
            }
            .frame(width: CinemaTVLayout.ctaWidth)
        case .none:
            EmptyView()
        }
    }
}

/// `LibraryHubPolicy.trailingControls(for:)` with the kept model it acts on.
/// Equal when it is the same model INSTANCE — what tells SwiftUI the row's
/// input changed after a `LibraryHubCoordinator.reset()`.
private enum LibraryHubTrailingModel: Equatable {
    case sortFilter(MediaLibraryViewModel)
    case newPlaylist(FolderBrowseViewModel)
    case none

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.sortFilter(a), .sortFilter(b)): a === b
        case let (.newPlaylist(a), .newPlaylist(b)): a === b
        case (.none, .none): true
        default: false
        }
    }
}
#endif
