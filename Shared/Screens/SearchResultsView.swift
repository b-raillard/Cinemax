import SwiftUI
import CinemaxKit
import JellyfinAPI

// The search screen once a query has been answered: `SearchResultsView` and its
// file-private parts.

// MARK: - Results

/// The answer to a query: titles, people, the Seerr part — or the « no title »
/// message with the genre tiles.
///
/// Equatable so a keystroke that leaves the result set unchanged doesn't rebuild
/// every visible card.
///
/// Without this, the closures below made both this view and `SearchResultCard`
/// permanently un-skippable: SwiftUI treats a function-typed stored property as
/// unconditionally unequal, so "same value ⇒ skip `body`" could never fire
/// again. `SearchScreen.body` re-evaluates on every keystroke (it reads
/// `searchText`), which meant every visible card re-ran its body — a poster URL
/// build plus, before the menu was split into its own views, an entire
/// context-menu tree. The `==` ignores the closures, exactly as
/// `MediaDetailSimilarSection` and `PlayActionButtonsSection` do.
struct SearchResultsView: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // SwiftUI diffs on the main actor — `assumeIsolated` lets us read the
        // non-Sendable `BaseItemDto` payload here (escape hatch #4).
        MainActor.assumeIsolated {
            guard lhs.columns == rhs.columns,
                  lhs.isCompact == rhs.isCompact,
                  lhs.gridPadding == rhs.gridPadding,
                  lhs.gridSpacing == rhs.gridSpacing,
                  // The Seerr part: every stored value joins, or the section
                  // never re-renders behind `.equatable()`.
                  lhs.noMatch == rhs.noMatch,
                  lhs.genres == rhs.genres,
                  lhs.genreColumns == rhs.genreColumns,
                  lhs.seerrSection == rhs.seerrSection,
                  lhs.missingCardWidth == rhs.missingCardWidth,
                  lhs.showsSeerrPrompt == rhs.showsSeerrPrompt,
                  lhs.isSigningInToSeerr == rhs.isSigningInToSeerr,
                  lhs.results.count == rhs.results.count,
                  lhs.chipsKey == rhs.chipsKey,
                  lhs.people.count == rhs.people.count else { return false }
            // Must be at least as fine-grained as `SearchResultCard.==`. This
            // is the OUTER `.equatable()`: if it compares equal its body is
            // skipped, the cards are never re-created, and the card's own `==` is
            // never consulted — so a results array differing only in userData
            // would leave every card holding a stale DTO, and its context menu
            // offering "mark as watched" on an already-watched item.
            for (a, b) in zip(lhs.results, rhs.results) {
                if a.id != b.id || a.name != b.name
                    || a.primaryImageTagValue != b.primaryImageTagValue
                    || a.userData?.isPlayed != b.userData?.isPlayed
                    || a.userData?.playbackPositionTicks != b.userData?.playbackPositionTicks
                    || a.userData?.isFavorite != b.userData?.isFavorite { return false }
            }
            for (a, b) in zip(lhs.people, rhs.people) {
                if a.id != b.id || a.name != b.name { return false }
            }
            return true
        }
    }

    /// Nothing in the library: what the message says.
    struct NoMatch: Equatable {
        let query: String
        /// A Seerr part follows: the message carries its small illustration
        /// (owner 2026-11-21) and stays compact, so the titles to request
        /// show without scrolling.
        let isBeforeSeerr: Bool
    }

    let results: [BaseItemDto]
    /// Person matches. Empty ⇒ no row at all: an orphan "People" heading over
    /// nothing is a visual bug, and most searches target a title.
    let people: [BaseItemDto]
    let imageBuilder: ImageURLBuilder
    /// Posters per row, counted by the screen from its real width.
    let columns: Int
    let isCompact: Bool
    let gridPadding: CGFloat
    let gridSpacing: CGFloat
    let noMatch: NoMatch?
    /// Drawn with `noMatch` only.
    let genres: [SearchGenreTile]
    let genreColumns: Int
    /// Already gated by the screen (`.hidden` where Seerr does not apply).
    let seerrSection: MissingSection<SeerrMissingTitle>
    let missingCardWidth: CGFloat
    /// The invitation to sign in to Seerr, in place of the section.
    let showsSeerrPrompt: Bool
    let isSigningInToSeerr: Bool
    /// Passed down to `SearchResultCard`, which invokes it to bubble the
    /// event up to `SearchScreen`'s screen-level destination — see its
    /// "Go to series" state.
    let onGoToSeries: (String) -> Void
    let onRequest: (SeerrMissingTitle) -> Void
    let onSeerrSignIn: () -> Void
    let onSeerrLater: () -> Void
    let onOpenGenre: (SearchGenreTile) -> Void
    /// The scope chips, and the count: first on iOS, so that they scroll with
    /// the large title; after the first row of posters on Apple TV, where the
    /// count stands by the first title. `chipsKey` is what `==` compares.
    let chipsKey: String
    let chips: AnyView
    let count: AnyView

    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        let first = Array(results.prefix(firstCount))
        let others = Array(results.dropFirst(firstCount))

        // A plain VStack: it holds a handful of children, and a lazy stack
        // around the lazy grid and rows is what blanked a tab for good
        // (root CLAUDE.md, lazy-container RULE).
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            #if os(iOS)
            chips
            #endif

            if let noMatch {
                message(noMatch)
            }
            titles(first, heading: "search.topMatches", showsCount: true)
            if results.isEmpty { peopleRow }

            #if os(tvOS)
            // After the first row: Down from the keyboard must meet a poster.
            // Their place in this stack never changes, so a pressed chip keeps
            // the focus whatever its answer.
            chips
            #endif

            if !results.isEmpty { peopleRow }
            titles(others, heading: "search.otherTitles", showsCount: false)

            // AFTER everything the library owns, never above it: nothing
            // already on screen moves when Seerr answers.
            if showsSeerrPrompt {
                SeerrSearchPromptCard(
                    isSigningIn: isSigningInToSeerr, onSignIn: onSeerrSignIn, onLater: onSeerrLater)
                    .padding(.horizontal, gridPadding)
                    .padding(.top, CinemaSpacing.spacing2)
            } else {
                MissingTitlesRow(
                    title: loc.localized("seerr.missing.title"), count: nil, section: seerrSection,
                    headerAction: nil, cardWidth: missingCardWidth
                ) { missing in
                    MissingTitleButton(missing: missing, onRequest: onRequest)
                }
                .padding(.top, CinemaSpacing.spacing2)
            }

            // Once Seerr has answered: under its skeleton they would jump up
            // when it finds nothing.
            if noMatch != nil, !genres.isEmpty, seerrSection != .loading {
                SearchGenreGrid(
                    tiles: genres, columns: genreColumns, imageBuilder: imageBuilder, onOpen: onOpenGenre
                )
                .padding(.horizontal, gridPadding)
                #if os(tvOS)
                .focusSection()
                #endif
            }

            Spacer(minLength: bottomSpace)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var firstCount: Int {
        #if os(tvOS)
        let isTV = true
        #else
        let isTV = false
        #endif
        return SearchResultBlocks.firstCount(
            total: results.count, columns: columns, isCompact: isCompact, hasPeople: !people.isEmpty, isTV: isTV)
    }

    private var bottomSpace: CGFloat {
        #if os(tvOS)
        // The tiles fit under the keyboard: room below them would only let the
        // page scroll by a few points.
        noMatch == nil ? 80 : 0
        #else
        CinemaSpacing.spacing4
        #endif
    }

    @ViewBuilder
    private func titles(_ items: [BaseItemDto], heading: String, showsCount: Bool) -> some View {
        if !items.isEmpty {
            let rowTitles = SearchResultRows.rowTitles(items.map { $0.name ?? "" }, columns: columns)
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                HStack(alignment: .firstTextBaseline) {
                    SearchSectionTitle(text: loc.localized(heading))
                    #if os(tvOS)
                    Spacer()
                    if showsCount { count }
                    #endif
                }
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top), count: max(columns, 1)),
                    spacing: gridSpacing
                ) {
                    ForEach(Array(zip(items, rowTitles)), id: \.0.id) { item, rowTitles in
                        SearchResultCard(
                            item: item, rowTitles: rowTitles, imageBuilder: imageBuilder, onGoToSeries: onGoToSeries
                        )
                        .equatable()
                    }
                }
            }
            .padding(.horizontal, gridPadding)
            #if os(tvOS)
            // Full width: one poster on the left is met from any key.
            .focusSection()
            #endif
        }
    }

    @ViewBuilder
    private var peopleRow: some View {
        if !people.isEmpty {
            SearchPersonRow(
                people: people, imageBuilder: imageBuilder,
                title: loc.localized("search.people"), horizontalPadding: gridPadding
            )
        }
    }

    @ViewBuilder
    private func message(_ noMatch: NoMatch) -> some View {
        let title = loc.localized("search.noTitle", noMatch.query)
        let hint = loc.localized(genres.isEmpty ? "search.noTitle.hint" : "search.noTitle.hintGenres")
        if genres.isEmpty, !noMatch.isBeforeSeerr {
            // Nothing below it: the full-size message.
            EmptyStateView(systemImage: "magnifyingglass", illustration: .noResults, title: title, subtitle: hint)
        } else {
            VStack(alignment: messageAlignment, spacing: CinemaSpacing.spacing1) {
                if noMatch.isBeforeSeerr {
                    CinemaIllustrationView(kind: .noResults, baseSize: 64)
                        .padding(.bottom, CinemaSpacing.spacing1)
                }
                SearchSectionTitle(text: title)
                    .lineLimit(3)
                Text(hint)
                    .font(CinemaFont.dynamicBody)
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(messageAlignment == .center ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: messageAlignment == .center ? .center : .leading)
            .padding(.horizontal, gridPadding)
            .padding(.vertical, CinemaSpacing.spacing2)
        }
    }

    private var messageAlignment: HorizontalAlignment {
        #if os(tvOS)
        .leading
        #else
        .center
        #endif
    }
}

// MARK: - Seerr invitation

/// « Il te manque un titre ? » — the one browse place allowed to name Seerr
/// (spec, Naming Seerr). tvOS: the two buttons are one focus row.
private struct SeerrSearchPromptCard: View {
    let isSigningIn: Bool
    let onSignIn: () -> Void
    let onLater: () -> Void

    @Environment(LocalizationManager.self) private var loc
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(loc.localized("seerr.searchPrompt.title"))
                .font(CinemaFont.headline(.small))
                .foregroundStyle(CinemaColor.onSurface)
                .accessibilityAddTraits(.isHeader)
            Text(loc.localized("seerr.searchPrompt.body"))
                .font(CinemaFont.dynamicBody)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: CinemaSpacing.spacing3) {
                CinemaButton(title: loc.localized("seerr.settings.signIn"), style: .accent, isLoading: isSigningIn) {
                    onSignIn()
                }
                .disabled(isSigningIn)
                CinemaButton(title: loc.localized("seerr.searchPrompt.later"), style: .ghost) {
                    onLater()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            #if os(tvOS)
            .focusSection()
            #endif
        }
        .padding(CinemaSpacing.spacing4)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .glassPanel()
    }

    /// The prose measure: capped on a wide iPad and on tvOS, the full
    /// column on an iPhone.
    private var maxWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.readingMaxWidth
        #else
        AdaptiveLayout.readingMaxWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass)) ?? .infinity
        #endif
    }
}

// MARK: - People

/// Horizontal row of person matches.
///
/// Hand-rolled rather than reusing `ContentRow`: it takes its padding as a
/// parameter and needs no header affordances.
private struct SearchPersonRow: View {
    let people: [BaseItemDto]
    let imageBuilder: ImageURLBuilder
    let title: String
    let horizontalPadding: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            SearchSectionTitle(text: title)
                .padding(.horizontal, horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                // Ten people at most (`personRowLimit`): a plain HStack, as
                // tall as its tallest name.
                HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                    ForEach(people, id: \.id) { person in
                        personLink(person)
                    }
                }
                // The first portrait — not the wider box its name needs —
                // stands under the title.
                .padding(.horizontal, horizontalPadding - (SearchPersonCircle.width - SearchPersonCircle.size) / 2)
                #if os(tvOS)
                .padding(.vertical, CinemaSpacing.spacing2)
                #endif
            }
            // The focused portrait scales to 1.06 on tvOS — without this the
            // edge card is clipped by the scroll view's bounds.
            #if os(tvOS)
            .scrollClipDisabled()
            .focusSection()
            #endif
        }
    }

    @ViewBuilder
    private func personLink(_ person: BaseItemDto) -> some View {
        if let id = person.id {
            // Plain `NavigationLink` (not `navigationDestination(item:)`) — a
            // lazy stack silently ignores the modifier form.
            NavigationLink {
                PersonDetailScreen(personId: id, personName: person.name ?? "")
            } label: {
                SearchPersonCircle(
                    name: person.name ?? "",
                    imageURL: imageBuilder.imageURL(
                        itemId: id, imageType: .primary, maxWidth: SearchPersonCircle.imageWidth,
                        tag: person.primaryImageTagValue
                    )
                )
            }
            .opensOnServer()
            #if os(tvOS)
            .buttonStyle(CinemaTVCardButtonStyle())
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(person.name ?? "")
        }
    }
}

/// A portrait and its name, on two lines when it needs them. `CastCircle`
/// (80 pt everywhere, one line) stays the fiche's: ten people here are read
/// from the couch, and « Scarlett Joha… » is what one is choosing between.
private struct SearchPersonCircle: View {
    let name: String
    let imageURL: URL?

    #if os(tvOS)
    static let size: CGFloat = 140
    static let width: CGFloat = 184
    static let imageWidth = 400
    // The ring follows the circle — `cinemaFocus()` draws a rounded rectangle.
    // Same as `CastCircle`.
    @Environment(\.isFocused) private var isFocused
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    #else
    static let size: CGFloat = 80
    static let width: CGFloat = 100
    static let imageWidth = 200
    #endif

    var body: some View {
        VStack(spacing: CinemaSpacing.spacing2) {
            CinemaLazyImage(
                url: imageURL,
                fallbackIcon: "person.fill",
                fallbackBackground: CinemaColor.surfaceContainerHigh
            )
            .frame(width: Self.size, height: Self.size)
            .clipShape(Circle())
            .contentShape(Circle())
            #if os(tvOS)
            .overlay(
                Circle()
                    .strokeBorder(
                        themeManager.accent.opacity(isFocused ? CinemaTVFocus.strokeOpacity : 0),
                        lineWidth: CinemaTVFocus.cardRingWidth
                    )
            )
            .shadow(
                color: themeManager.accent.opacity(isFocused ? CinemaTVFocus.haloOpacity : 0),
                radius: CinemaTVFocus.haloRadius, x: 0, y: 6
            )
            .animation(motionEnabled ? .easeInOut(duration: CinemaTVFocus.cardDuration) : nil, value: isFocused)
            #endif

            Text(name)
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurface)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(width: Self.width)
        .layoutBoundDynamicType()
    }
}

// MARK: - Title card

/// Equatable for the same reason as `SearchResultsView` — see the note there.
private struct SearchResultCard: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.item.id == rhs.item.id
                && lhs.item.name == rhs.item.name
                && lhs.item.type == rhs.item.type
                && lhs.item.productionYear == rhs.item.productionYear
                && lhs.item.primaryImageTagValue == rhs.item.primaryImageTagValue
                && lhs.item.userData?.isPlayed == rhs.item.userData?.isPlayed
                && lhs.item.userData?.playbackPositionTicks == rhs.item.userData?.playbackPositionTicks
                && lhs.item.userData?.isFavorite == rhs.item.userData?.isFavorite
                && lhs.rowTitles == rhs.rowTitles
        }
    }

    let item: BaseItemDto
    /// The titles of this card's grid row (`SearchResultRows`).
    let rowTitles: [String]
    let imageBuilder: ImageURLBuilder
    /// Passed down from `SearchResultsView`; invoked here to bubble the
    /// event up to `SearchScreen` — see `mediaCardContextMenu`'s
    /// "Go to series" contract.
    let onGoToSeries: (String) -> Void

    /// Published by `SearchScreen` on the grid — see `CardZoom`.
    @Environment(\.cardZoomScope) private var zoomScope
    @Environment(LocalizationManager.self) private var loc
    @AppStorage(SettingsKey.detailHideSpoilers) private var hidesSpoilers: Bool = SettingsKey.Default.detailHideSpoilers

    /// The item's own poster; its series' for an episode whose photo is hidden.
    private var posterURL: URL? {
        if EpisodeSpoilers.make(for: item, enabled: hidesSpoilers).hidesPhoto {
            guard let series = item.seriesID, let tag = item.seriesPrimaryImageTag else { return nil }
            return imageBuilder.posterURL(itemId: series, tag: tag)
        }
        return item.id.map { imageBuilder.posterURL(itemId: $0, tag: item.primaryImageTagValue) }
    }

    var body: some View {
        let subtitle = Self.subtitle(for: item, loc: loc)
        let zoom = zoomScope?.zoom(for: item.id)
        // One value feeds both the overlay and VoiceOver, so the card
        // cannot announce a state it does not draw.
        let status = MediaCardStatus.make(
            positionTicks: item.userData?.playbackPositionTicks,
            runtimeTicks: item.runTimeTicks,
            isPlayed: item.userData?.isPlayed
        )

        NavigationLink {
            DeferredView {
                if let id = item.id {
                    MediaDetailScreen(itemId: id, itemType: item.type ?? .movie)
                }
            }
            .cardZoomDestination(zoom)
        } label: {
            SearchPosterCard(
                title: item.name ?? "",
                rowTitles: rowTitles,
                imageURL: posterURL,
                subtitle: subtitle,
                status: status,
                zoomSource: zoom
            )
        }
        .opensOnServer()
        #if os(tvOS)
        .buttonStyle(CinemaTVCardButtonStyle())
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(
            [item.name, subtitle.isEmpty ? nil : subtitle]
                .compactMap { $0 }
                .joined(separator: ", ")
        )
        .mediaCardStatusAccessibility(status)
        // Long-press / long-press-select watched + favorite actions, on the
        // NavigationLink (the focusable button) not its label — see
        // `mediaCardContextMenu`.
        .mediaCardContextMenu(
            item: item,
            artwork: .posterURL(posterURL),
            onGoToSeries: onGoToSeries
        )
    }

    private static func subtitle(for item: BaseItemDto, loc: LocalizationManager) -> String {
        var parts: [String] = []
        if let year = item.productionYear { parts.append(String(year)) }
        if item.type == .episode, let seriesName = item.seriesName {
            parts.append(seriesName)
        } else if let type = item.type, let kind = loc.itemKind(type) {
            parts.append(kind)
        }
        return parts.joined(separator: " · ")
    }
}

/// `PosterCard` with the title lines its ROW needs, instead of two everywhere:
/// under one-line titles the second left a 33–43 pt hole above the year. The
/// row's titles are laid out hidden behind this one, so the years of a row stay
/// aligned. The artwork carries the shared card's modifiers, in its order.
private struct SearchPosterCard: View {
    let title: String
    let rowTitles: [String]
    let imageURL: URL?
    let subtitle: String
    let status: MediaCardStatus
    let zoomSource: CardZoom?

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    CinemaLazyImage(url: imageURL, fallbackIcon: "film")
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                .mediaCardStatusOverlay(status)
                .cardOpeningVeil()
                // RULE — see `PosterCard`.
                .contentShape(Rectangle())
                .cardZoomSource(zoomSource)
                .cinemaFocus()

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(Set(rowTitles)), id: \.self) { other in
                        line(other)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                    line(title)
                }

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceMuted)
                        .lineLimit(1)
                }
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(CinemaFont.label(.large))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
