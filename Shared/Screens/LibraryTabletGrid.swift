#if os(iOS)
import SwiftUI
import JellyfinAPI

/// The pieces the iPad adds around the « Tout afficher » grid of Films and
/// Séries: the genres — a column where the page is wide enough, chips under
/// that — the sort, and the way back to the hero page. All of them read and
/// write `MediaLibraryViewModel.sortFilter`, the sheet's own state.
struct LibraryGenreColumn: View {
    let viewModel: MediaLibraryViewModel
    /// `nil` in the « Bibliothèque » hub: its title menu names the page.
    let title: String?
    /// A genre's own page: no way to the hero page, Films ⇄ Séries in the title.
    let kindSwitch: LibraryKindSwitch?
    /// The page's placeholder: its genres are not known yet.
    var sampleGenres: [String]?

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
            // Over the list, not in it: a genre far down keeps its title.
            if kindSwitch == nil {
                LibraryOverviewButton(viewModel: viewModel)
                    .padding(.horizontal, 14)
            }
            if let title {
                LibraryPageTitle(title: title, kind: viewModel.itemType, kindSwitch: kindSwitch)
                    .padding(.horizontal, 14)
                    .padding(.bottom, CinemaSpacing.spacing2)
            }
            ScrollViewReader { proxy in
                ScrollView { list.padding(.bottom, CinemaSpacing.spacing6) }
                    .scrollIndicators(.hidden)
                    // Opened on a genre, maybe below the fold.
                    .onAppear {
                        if let genre = viewModel.shownGenre { proxy.scrollTo(genre) }
                    }
            }
        }
        .padding(.top, CinemaSpacing.spacing3)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
            row(loc.localized("library.genres.all"), isSelected: viewModel.sortFilter.selectedGenres.isEmpty) {
                viewModel.showEveryTitle(genre: nil)
            }
            ForEach(sampleGenres ?? viewModel.genres, id: \.self) { genre in
                row(genre, isSelected: viewModel.sortFilter.selectedGenres.contains(genre)) {
                    viewModel.showEveryTitle(genre: genre)
                }
                .id(genre)
            }
        }
    }

    private func row(_ name: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name)
                .font(.system(size: CinemaScale.pt(16), weight: isSelected ? .semibold : .medium))
                .foregroundStyle(CinemaColor.onSurface)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .padding(.horizontal, 14)
                .padding(.vertical, CinemaSpacing.spacing1)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(isSelected ? CinemaColor.surfaceContainerHigh : .clear,
                            in: RoundedRectangle(cornerRadius: CinemaRadius.large))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The same genres where a column does not fit.
struct LibraryGenreChips: View {
    let viewModel: MediaLibraryViewModel
    let horizontalPadding: CGFloat
    /// See `LibraryGenreColumn`.
    var sampleGenres: [String]?

    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        let selected = viewModel.sortFilter.selectedGenres
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    chip(loc.localized("library.genres.all"), isSelected: selected.isEmpty && sampleGenres == nil) {
                        viewModel.showEveryTitle(genre: nil)
                    }
                    ForEach(sampleGenres ?? viewModel.genres, id: \.self) { genre in
                        chip(genre, isSelected: selected.contains(genre)) {
                            viewModel.showEveryTitle(genre: genre)
                        }
                        .id(genre)
                    }
                }
                .padding(.horizontal, horizontalPadding)
            }
            // « Tout voir » lands here with its genre, maybe past the edge.
            .onAppear {
                if let genre = viewModel.genres.first(where: selected.contains) {
                    proxy.scrollTo(genre, anchor: .center)
                }
            }
        }
    }

    private func chip(_ name: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name)
                .font(.system(size: CinemaScale.pt(15), weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurface)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(isSelected ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Over the grid: how many titles, and the sort. With no column beside it, the
/// page's title and the way back too.
struct LibraryGridHeader: View {
    let viewModel: MediaLibraryViewModel
    let title: String?
    let count: String
    let hasSideColumn: Bool
    let kindSwitch: LibraryKindSwitch?

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
            if !hasSideColumn, kindSwitch == nil {
                LibraryOverviewButton(viewModel: viewModel)
            }
            HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing3) {
                if !hasSideColumn, let title {
                    LibraryPageTitle(title: title, kind: viewModel.itemType, kindSwitch: kindSwitch)
                }
                Text(count)
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .lineLimit(1)
                    .rollingNumber(viewModel.displayedTotalCount)
                Spacer(minLength: 0)
                LibrarySortMenu(viewModel: viewModel)
            }
        }
    }
}

private struct LibraryPageTitle: View {
    let title: String
    let kind: BaseItemKind?
    let kindSwitch: LibraryKindSwitch?

    var body: some View {
        if let kindSwitch, let kind, kindSwitch.kinds.count > 1 {
            Menu {
                LibraryKindPicker(kindSwitch: kindSwitch, open: kind)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    text
                    Image(systemName: "chevron.down")
                        .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(.isHeader)
        } else {
            text.accessibilityAddTraits(.isHeader)
        }
    }

    private var text: some View {
        Text(title)
            .font(.system(size: CinemaScale.pt(34), weight: .bold))
            .foregroundStyle(CinemaColor.onSurface)
            .multilineTextAlignment(.leading)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
    }
}

struct LibraryKindPicker: View {
    let kindSwitch: LibraryKindSwitch
    let open: BaseItemKind

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        Picker(selection: Binding(get: { open }, set: { kindSwitch.select($0) })) {
            ForEach(kindSwitch.kinds, id: \.self) { kind in
                Label(loc.localized(kind == .series ? "tab.tvShows" : "tab.movies"),
                      systemImage: kind == .series ? "tv.fill" : "film").tag(kind)
            }
        } label: {
            Text(loc.localized("library.hub.menu"))
        }
        .pickerStyle(.inline)
    }
}

/// Back to the hero page, from the grid.
private struct LibraryOverviewButton: View {
    let viewModel: MediaLibraryViewModel

    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        Button {
            viewModel.showOverview()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                Text(loc.localized("library.overview"))
                    .font(CinemaFont.label(.large))
            }
            .foregroundStyle(themeManager.accent)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The current sort, which opens the choice of another. The filters stay
/// behind the toolbar's button.
private struct LibrarySortMenu: View {
    let viewModel: MediaLibraryViewModel

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        @Bindable var viewModel = viewModel
        let current = loc.localized(LibrarySortOption.labelKey(for: viewModel.sortFilter.sortBy) ?? "sort.dateAdded")
        let order = loc.localized(viewModel.sortFilter.sortAscending ? "sort.ascending" : "sort.descending")
        Menu {
            Picker(loc.localized("sort.by"), selection: $viewModel.sortFilter.sortBy) {
                ForEach(LibrarySortOption.all, id: \.labelKey) { option in
                    Text(loc.localized(option.labelKey)).tag(option.value)
                }
            }
            Picker(loc.localized("sort.order"), selection: $viewModel.sortFilter.sortAscending) {
                Text(loc.localized("sort.ascending")).tag(true)
                Text(loc.localized("sort.descending")).tag(false)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                Text(verbatim: "\(current) \(viewModel.sortFilter.sortAscending ? "↑" : "↓")")
                    .font(.system(size: CinemaScale.pt(15), weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(CinemaColor.onSurface)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(CinemaColor.surfaceContainerHigh, in: Capsule())
        }
        .fixedSize()
        .accessibilityLabel(loc.localized("sort.by"))
        .accessibilityValue("\(current), \(order)")
    }
}

/// « Tout afficher », on the hero's right, beside its two buttons: into the grid.
struct LibraryShowAllButton: View {
    let showsLabel: Bool
    let action: () -> Void

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        let label = loc.localized("settings.libraryLayout.grid")
        Button(action: action) {
            HStack(spacing: CinemaSpacing.spacing2) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                if showsLabel {
                    Text(label)
                        .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(CinemaColor.onSurface)
            .padding(.horizontal, showsLabel ? 18 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .heroSecondaryButtonBackground()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(label)
    }
}
#endif
