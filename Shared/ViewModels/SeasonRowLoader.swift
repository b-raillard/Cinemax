import Foundation
import CinemaxKit
import JellyfinAPI

/// The season's titles: the Home row (`rowLimit`) and its « Tout voir » grid
/// (`fullLimit`) read the same queries, so the grid opens on the row's
/// first cards.
enum SeasonRowLoader {
    static let rowLimit = 16
    /// Per query, no pagination: two queries merged cannot share an offset.
    static let fullLimit = 500

    /// Genre and keywords are two queries: `genres` and `tags` AND on the
    /// server, and the genre alone misses the series (see `SeasonRow`). Each
    /// fails on its own: what the other found is the answer. Nothing found and
    /// one of them failed: that failure is thrown, « nothing » is not known. A row with a `filter` is one
    /// keyword query instead, sorted on the device.
    static func items(for row: SeasonRow, limit: Int, userId: String, appState: AppState) async throws -> [BaseItemDto] {
        if let filter = row.filter {
            return try await filteredItems(filter, limit: limit, userId: userId, appState: appState)
        }
        async let tagged = taggedItems(tags: row.tagCandidates, limit: limit, userId: userId, appState: appState)
        async let byGenre = genreItems(candidates: row.genreCandidates, limit: limit, userId: userId, appState: appState)
        let answers = (tagged: await tagged, genre: await byGenre)
        let found = SeasonRowMix.merge(
            tagged: (try? answers.tagged.get()) ?? [], genre: (try? answers.genre.get()) ?? [], limit: limit)
        if found.isEmpty {
            _ = try answers.tagged.get()
            _ = try answers.genre.get()
        }
        return found
    }

    private static func genreItems(
        candidates: [String], limit: Int, userId: String, appState: AppState
    ) async -> Result<[BaseItemDto], any Error> {
        do {
            let genres = try await appState.apiClient.getGenres(userId: userId, includeItemTypes: [.movie, .series])
            guard let genre = SeasonRowMatcher.match(candidates: candidates, in: genres) else { return .success([]) }
            return .success(try await appState.apiClient.getItems(
                userId: userId,
                includeItemTypes: [.movie, .series],
                sortBy: [.dateCreated],
                sortOrder: [.descending],
                genres: [genre],
                limit: limit,
                enableTotalRecordCount: false,
                fieldSet: .card
            ).items)
        } catch {
            return .failure(error)
        }
    }

    /// The keyword's hits, ALWAYS up to `fullLimit` (newest first, the
    /// parental cap applied by the server), kept by the filter, THEN cut to
    /// `limit` — cut first and the Harry Potter films would take the row's
    /// places. No hit kept: empty, the row hides.
    private static func filteredItems(
        _ filter: SeasonRowFilter, limit: Int, userId: String, appState: AppState
    ) async throws -> [BaseItemDto] {
        let hits = try await appState.apiClient.getTaggedItems(
            userId: userId, tags: [filter.keyword],
            includeItemTypes: [.movie, .series], limit: fullLimit, fieldSet: .cardWithMatchFields
        )
        return SeasonRowMix.merge(tagged: filter.kept(hits), genre: [], limit: limit)
    }

    private static func taggedItems(
        tags: [String], limit: Int, userId: String, appState: AppState
    ) async -> Result<[BaseItemDto], any Error> {
        guard !tags.isEmpty else { return .success([]) }
        do {
            return .success(try await appState.apiClient.getTaggedItems(
                userId: userId, tags: tags, includeItemTypes: [.movie, .series], limit: limit, fieldSet: .card))
        } catch {
            return .failure(error)
        }
    }
}
