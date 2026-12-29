import CoreGraphics
import Foundation

/// The search screen's layout, decided on the REAL width of the page — a
/// narrow iPad window keeps the phone's.
enum SearchLayout {
    /// Genre tiles per row on iOS. `oneColumn`: the accessibility text sizes,
    /// where a genre's name does not fit half a phone.
    static func genreColumns(width: CGFloat, oneColumn: Bool = false) -> Int {
        if width < 600 { return oneColumn ? 1 : 2 }
        return width < 1080 ? 3 : 4
    }

    /// Whole rows only: 5 × 2 on a phone (and on Apple TV), 12 elsewhere.
    static func genreLimit(columns: Int) -> Int {
        columns == 3 || columns == 4 ? 12 : 10
    }

    /// Posters per row on a regular-width page — the count `GridItem.adaptive
    /// (minimum: 160)` comes to on the app's other grids, known here because a
    /// row reserves the title lines IT needs (`SearchResultRows`).
    static func posterColumns(contentWidth: CGFloat, minimum: CGFloat = 160, spacing: CGFloat = 16) -> Int {
        max(1, Int((contentWidth + spacing) / (minimum + spacing)))
    }
}

/// Results cut into grid rows, so that a card reserves the height of its own
/// row's longest title and not two lines everywhere.
enum SearchResultRows {
    /// For each title, every title of its row, itself included.
    static func rowTitles(_ titles: [String], columns: Int) -> [[String]] {
        guard columns > 0 else { return titles.map { [$0] } }
        return titles.indices.map { index in
            let start = index / columns * columns
            return Array(titles[start..<min(start + columns, titles.count)])
        }
    }
}

/// Which face the search screen shows.
enum SearchPhase: Equatable {
    /// Nothing typed: recent searches, genre tiles, surprise buttons.
    case idle
    case loading
    case failed
    /// Results, or the « no title » message.
    case results

    /// A new search under results already on screen keeps them there until its
    /// answer lands: the loader used to take their place, which made the page
    /// jump and, on Apple TV, destroyed the chip that had just been pressed.
    ///
    /// `holdsIdleFocus` (tvOS): a recent search was just picked, the focus is
    /// still on its chip. The page stays until the answer: under the loader
    /// nothing takes the focus, which went up to the tab bar — with posters in
    /// its place, it lands on one.
    static func make(isSearching: Bool, hasSearched: Bool, searchFailed: Bool, holdsIdleFocus: Bool = false) -> Self {
        if holdsIdleFocus, !hasSearched { return .idle }
        if isSearching, !hasSearched || searchFailed { return .loading }
        guard hasSearched else { return .idle }
        return searchFailed ? .failed : .results
    }
}

/// The titles in two blocks: the best ones, then — after the people (and the
/// chips, on Apple TV) — the others.
enum SearchResultBlocks {
    static func firstCount(total: Int, columns: Int, isCompact: Bool, hasPeople: Bool, isTV: Bool) -> Int {
        // Apple TV: ONE row, so that Down from the keyboard meets a poster and
        // the chips come right after it.
        if isTV { return min(total, columns) }
        // Nothing to place between two blocks: a single grid.
        guard hasPeople else { return total }
        return min(total, isCompact ? columns * 2 : columns)
    }
}
