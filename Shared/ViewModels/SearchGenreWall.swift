import Foundation
import JellyfinAPI

// MARK: - Genre tiles

/// One « Parcourir les genres » tile of the search screen.
struct SearchGenreTile: Identifiable, Equatable, Sendable {
    /// The title whose backdrop stands for the genre.
    struct Artwork: Equatable, Sendable {
        let itemId: String
        let tag: String
    }

    /// The server's own string: what the library page filters on.
    let genre: String
    /// The library page the tile opens lists one type: the one holding most of
    /// the genre's titles (the films when it is a tie).
    let opensSeries: Bool
    /// `nil` — no picture left for this genre: a plain tile.
    let artwork: Artwork?

    var id: String { genre }
}

/// Builds the genre tiles from ONE batch of titles (`ItemFieldSet
/// .genreArtwork`) — never a request per genre. Pure and deterministic: the
/// same batch gives the same tiles, so nothing reshuffles between two visits.
///
/// The genres are read off the batch itself, not off `getGenres`: `/Genres`
/// takes no rating limit, so a restricted profile would be offered genres
/// whose every title is hidden from it — where the batch, a plain `getItems`,
/// already went through the age cap. It also gives, for free, the order (most
/// titles first) and which type of title a genre holds.
enum SearchGenreWall {
    /// The newest titles asked for. ~21 kB on the wire for 200 of them
    /// (measured on Jellyfin 10.11, 854 titles).
    static let batchLimit = 200
    /// The most tiles the screen ever shows (see `SearchLayout.genreLimit`).
    static let maxTiles = 12

    /// What a title brings to the choice.
    struct Title: Equatable, Sendable {
        let id: String
        let genres: [String]
        let isSeries: Bool
        let backdropTag: String?
    }

    static func titles(from items: [BaseItemDto]) -> [Title] {
        items.compactMap { item in
            guard let id = item.id else { return nil }
            return Title(
                id: id, genres: item.genres ?? [], isSeries: item.type == .series,
                backdropTag: item.backdropImageTags?.first
            )
        }
    }

    static func tiles(from titles: [Title], limit: Int = maxTiles) -> [SearchGenreTile] {
        var count: [String: Int] = [:]
        var seriesCount: [String: Int] = [:]
        for title in titles {
            for genre in Set(title.genres) where !genre.isEmpty {
                count[genre, default: 0] += 1
                if title.isSeries { seriesCount[genre, default: 0] += 1 }
            }
        }
        // Most titles first; the name settles a tie, for one order every time.
        let genres = count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map(\.key)
        let artwork = artwork(for: genres, count: count, among: titles)
        return genres.map { genre in
            SearchGenreTile(
                genre: genre,
                opensSeries: 2 * seriesCount[genre, default: 0] > count[genre, default: 0],
                artwork: artwork[genre]
            )
        }
    }

    /// One DIFFERENT picture per genre. The rarest genre chooses first — the
    /// others have more to choose from — and takes the title it describes
    /// best: the one naming it earliest in its own genre list, else the newest.
    private static func artwork(
        for genres: [String], count: [String: Int], among titles: [Title]
    ) -> [String: SearchGenreTile.Artwork] {
        var chosen: [String: SearchGenreTile.Artwork] = [:]
        var used: Set<String> = []
        for genre in genres.reversed() {
            var best: (title: Title, rank: Int)?
            var bestTag = ""
            for title in titles where !used.contains(title.id) {
                guard let tag = title.backdropTag, let rank = title.genres.firstIndex(of: genre) else { continue }
                if let best, best.rank <= rank { continue }
                best = (title, rank)
                bestTag = tag
            }
            guard let best else { continue }
            used.insert(best.title.id)
            chosen[genre] = SearchGenreTile.Artwork(itemId: best.title.id, tag: bestTag)
        }
        return chosen
    }
}
