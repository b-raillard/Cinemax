import SwiftUI
import CinemaxKit

// The search screen before typing: recent searches, genre tiles, surprise
// buttons. The tiles come back under « Aucun titre pour … ».

/// What holds the focus on the Apple TV page under the keyboard, before
/// typing — see the focus RULE in docs/rules/search.md.
enum SearchIdleFocus: Hashable {
    case recent(String)
    case clear
    case genre(String)
    case surpriseMovie, surpriseSeries
}

/// A search section's title.
struct SearchSectionTitle: View {
    let text: String

    #if os(iOS)
    /// Never read: redraws the title when the system's text size changes
    /// (`CinemaFont.dynamic*` is a point size computed while the body runs).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(CinemaColor.onSurface)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var font: Font {
        #if os(tvOS)
        // Two rows of tiles, or one of posters, must fit under the keyboard.
        return CinemaFont.headline(.small)
        #else
        let size: CGFloat = sizeClass == .regular ? 26 : 20
        return CinemaFont.dynamicSystem(size, weight: .bold, relativeTo: .title3)
        #endif
    }
}

// MARK: - Recent searches

/// Past queries on ONE scrolling line, « Effacer » at its end — accent text, no
/// pill: drawn like the others it read as one more search.
struct SearchRecentsRow: View {
    let terms: [String]
    let horizontalPadding: CGFloat
    /// tvOS: « Effacer » waits for the focus to be in the page (see the RULE).
    var isClearDisabled = false
    let focus: FocusState<SearchIdleFocus?>.Binding
    let onPick: (String) -> Void
    let onClear: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CinemaSpacing.spacing2) {
                ForEach(terms, id: \.self) { term in
                    chip(term)
                }
                clearButton
            }
            // On the stack, not on the ScrollView: there it hid the chips from
            // VoiceOver altogether.
            .accessibilityElement(children: .contain)
            .accessibilityLabel(loc.localized("search.recent"))
            .padding(.horizontal, horizontalPadding)
            #if os(tvOS)
            .padding(.vertical, CinemaSpacing.spacing1)
            #endif
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
    }

    private func chip(_ term: String) -> some View {
        Button {
            onPick(term)
        } label: {
            HStack(spacing: CinemaSpacing.spacing1) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: CinemaScale.pt(12)))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                Text(term)
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
                    .frame(maxWidth: Self.termMaxWidth)
                    .fixedSize()
            }
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing2)
            .background(CinemaColor.surfaceContainerHigh, in: Capsule())
        }
        .searchChipStyle(accent: themeManager.accent)
        .focused(focus, equals: .recent(term))
        .accessibilityLabel(String(format: loc.localized("accessibility.searchAgainFor"), term))
    }

    private var clearButton: some View {
        Button(action: onClear) {
            Text(loc.localized("search.recent.clear"))
                .font(CinemaFont.label(.medium))
                .foregroundStyle(themeManager.accent)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, CinemaSpacing.spacing2)
                .padding(.vertical, CinemaSpacing.spacing2)
                .contentShape(Capsule())
        }
        .searchChipStyle(accent: themeManager.accent)
        .focused(focus, equals: .clear)
        .disabled(isClearDisabled)
        .accessibilityLabel(loc.localized("accessibility.clearRecentSearches"))
    }

    /// A pasted sentence must not take the whole line.
    private static var termMaxWidth: CGFloat {
        #if os(tvOS)
        420
        #else
        240
        #endif
    }
}

// MARK: - Genre tiles

struct SearchGenreGrid: View {
    /// `nil` while they load: placeholders of the same size.
    let tiles: [SearchGenreTile]?
    let columns: Int
    let imageBuilder: ImageURLBuilder
    var focus: FocusState<SearchIdleFocus?>.Binding?
    let onOpen: (SearchGenreTile) -> Void

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: max(columns, 1)),
            spacing: Self.spacing
        ) {
            if let tiles {
                ForEach(tiles.prefix(SearchLayout.genreLimit(columns: columns))) { tile in
                    button(tile)
                }
            } else {
                ForEach(0..<SearchLayout.genreLimit(columns: columns), id: \.self) { _ in
                    SkeletonBlock(cornerRadius: CinemaRadius.large)
                        .aspectRatio(ratio, contentMode: .fit)
                }
            }
        }
    }

    @ViewBuilder
    private func button(_ tile: SearchGenreTile) -> some View {
        let button = Button {
            onOpen(tile)
        } label: {
            SearchGenreTileView(tile: tile, ratio: ratio, imageURL: tile.artwork.map {
                // The width of the wide cards' backdrops: often in the cache already.
                imageBuilder.imageURL(itemId: $0.itemId, imageType: .backdrop, maxWidth: 600, tag: $0.tag)
            })
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(tile.genre)

        if let focus {
            button.focused(focus, equals: .genre(tile.genre))
        } else {
            button
        }
    }

    private static var spacing: CGFloat {
        #if os(tvOS)
        24
        #else
        10
        #endif
    }

    private var ratio: CGFloat {
        #if os(tvOS)
        1.62
        #else
        switch columns {
        case ...1: 3.2
        case 2: 15 / 8
        default: 2.2
        }
        #endif
    }
}

private struct SearchGenreTileView: View {
    /// Never read: redraws the name when the system's text size changes, as in
    /// `SearchSectionTitle`.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let tile: SearchGenreTile
    let ratio: CGFloat
    let imageURL: URL?

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                if imageURL != nil {
                    CinemaLazyImage(url: imageURL, fallbackIcon: nil)
                    // Over a picture the name reads on the dark look's surface
                    // in both appearances.
                    LinearGradient(
                        stops: [
                            .init(color: CinemaColor.surface.opacity(0), location: 0.2),
                            .init(color: CinemaColor.surface.opacity(0.8), location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                    .environment(\.colorScheme, .dark)
                } else {
                    CinemaColor.surfaceContainerHigh
                }
            }
            .overlay(alignment: .bottomLeading) {
                name
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
            // RULE of `PosterCard`: the filled image overflows its box and
            // stays touchable outside it.
            .contentShape(Rectangle())
            .cinemaFocus()
    }

    @ViewBuilder
    private var name: some View {
        let text = Text(tile.genre)
            .font(font)
            .foregroundStyle(CinemaColor.onSurface)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, padding)
            .padding(.vertical, padding * 0.75)
        if imageURL != nil {
            text.environment(\.colorScheme, .dark)
        } else {
            text
        }
    }

    private var font: Font {
        #if os(tvOS)
        CinemaFont.headline(.small)
        #else
        CinemaFont.dynamicSystem(17, weight: .bold, relativeTo: .headline)
        #endif
    }

    private var padding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing4
        #else
        13
        #endif
    }
}

// MARK: - Surprise buttons

/// « Film surprise » / « Série surprise ». iPhone and iPad: two wide buttons
/// under the genres. Apple TV: two chips at the end of the page's first line.
struct SearchSurpriseButtons: View {
    let isPickingMovie: Bool
    let isPickingSeries: Bool
    var isDisabled = false
    let focus: FocusState<SearchIdleFocus?>.Binding
    let onMovie: () -> Void
    let onSeries: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        #if os(tvOS)
        HStack(spacing: CinemaSpacing.spacing2) { pair }
        #else
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) { pair }
        } else {
            HStack(spacing: 10) { pair }
        }
        #endif
    }

    @ViewBuilder
    private var pair: some View {
        button("search.surprise.movie", icon: "film.fill", isLoading: isPickingMovie, action: onMovie)
            .focused(focus, equals: .surpriseMovie)
        button("search.surprise.series", icon: "tv.fill", isLoading: isPickingSeries, action: onSeries)
            .focused(focus, equals: .surpriseSeries)
    }

    private func button(_ key: String, icon: String, isLoading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: CinemaSpacing.spacing2) {
                // The spinner takes the icon's place: the button keeps its width.
                Image(systemName: icon)
                    .font(iconFont)
                    .foregroundStyle(themeManager.accent)
                    .opacity(isLoading ? 0 : 1)
                    .overlay { if isLoading { ProgressView().controlSize(.small) } }
                Text(loc.localized(key))
                    .font(labelFont)
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            #if os(tvOS)
            .fixedSize()
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing2)
            .background(CinemaColor.surfaceContainerHigh, in: Capsule())
            #else
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(CinemaColor.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: CinemaRadius.large))
            .contentShape(Rectangle())
            #endif
        }
        .searchChipStyle(accent: themeManager.accent)
        .disabled(isLoading || isDisabled)
        .accessibilityLabel(loc.localized(key))
    }

    private var iconFont: Font {
        #if os(tvOS)
        CinemaFont.label(.medium)
        #else
        .system(size: CinemaScale.pt(17), weight: .semibold)
        #endif
    }

    private var labelFont: Font {
        #if os(tvOS)
        CinemaFont.label(.medium)
        #else
        CinemaFont.dynamicSystem(16, weight: .semibold)
        #endif
    }
}

// MARK: - Chip style

extension View {
    /// The chip level of the tvOS focus language, plain on iOS. `isFilled`: an
    /// accent-filled chip, whose ring is drawn outside (it vanished into it).
    @ViewBuilder
    func searchChipStyle(accent: Color, isFilled: Bool = false) -> some View {
        #if os(tvOS)
        buttonStyle(TVFilterChipButtonStyle(accent: accent, ringOutside: isFilled))
            .focusEffectDisabled()
            .hoverEffectDisabled()
        #else
        buttonStyle(.plain)
        #endif
    }
}

/// One scope chip (All / Movies / Series). A view of its own, reading the theme
/// itself: the results' `==` leaves the chips' content out, and the selected one
/// kept the old accent after a change in Settings.
struct SearchScopeChip: View {
    let scope: SearchScope
    let isSelected: Bool
    let onSelect: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        Button(action: onSelect) {
            Text(loc.localized(scope.localizationKey))
                .font(CinemaFont.label(.medium))
                .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurfaceVariant)
                .lineLimit(1)
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.vertical, CinemaSpacing.spacing2)
                .background(
                    isSelected ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh,
                    in: Capsule()
                )
        }
        .searchChipStyle(accent: themeManager.accent, isFilled: isSelected)
        .accessibilityLabel(loc.localized(scope.localizationKey))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
