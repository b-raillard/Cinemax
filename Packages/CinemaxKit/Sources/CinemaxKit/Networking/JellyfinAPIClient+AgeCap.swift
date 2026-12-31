import Foundation
import JellyfinAPI

/// The age cap over a list that can hold EPISODES. They almost always arrive
/// unrated, so `applyRatingFilter` — an item judged alone — let an 18-rated
/// series through « Reprendre » and « À suivre » while opening and playing the
/// very same episode was refused. Same rule as the widget and the Top Shelf
/// (`ExtensionAgeCap`), whose pure half is in `ContentRatingClassifier`.
extension JellyfinAPIClient {
    /// What the server answered of a series: its rating, `nil` for an unrated
    /// one, or that it is not among the ones it sent (deleted, or out of the
    /// account's reach) — remembered too, or « En direct » asked for it again
    /// every 20 s. A request that FAILED records nothing.
    private enum SeriesRating: Sendable {
        case rated(String?)
        case absent
    }

    /// `items` without what the cap hides, an episode (or a season) judged on
    /// its series' rating too. Nothing is asked without a cap or without an
    /// episode; otherwise ONE request at most, for the series neither the list
    /// nor the cache answers for.
    ///
    /// Never an unjudged episode: one whose series the server does not know is
    /// dropped, and a lookup that fails THROWS — the list is then a failed one,
    /// which its screen keeps as it was. Returned without its episodes, it
    /// passed for a real answer: « En direct » emptied, « Reprendre » was saved
    /// short in Home's snapshot.
    internal func applyAgeCap(_ items: [BaseItemDto], userId: String) async throws -> [BaseItemDto] {
        let maxAge = getMaxContentAge()
        let cleared = applyRatingFilter(items)
        guard maxAge > 0 else { return cleared }
        let seriesIds = Set(cleared.compactMap(\.seriesID))
        guard !seriesIds.isEmpty else { return cleared }

        var ratings: [String: String?] = [:]
        for item in items where item.type == .series {
            if let id = item.id { ratings[id] = .some(item.officialRating) }
        }
        try await addSeriesRatings(of: seriesIds.subtracting(ratings.keys), to: &ratings, userId: userId)
        return cleared.filter {
            ContentRatingClassifier.passes(
                rating: $0.officialRating, seriesId: $0.seriesID, seriesRatings: ratings, maxAge: maxAge
            )
        }
    }

    public func titlesPassingAgeCap(_ items: [BaseItemDto], userId: String) async throws -> [BaseItemDto] {
        try await applyAgeCap(items, userId: userId)
    }

    /// Series ids per request: same bound as `userDataBatch` — only a long
    /// playlist ever holds more.
    private static let seriesRatingBatch = 100

    /// No userData in it, so no mutator sweeps it; an admin's edit and a refresh
    /// of the catalogue clear the whole cache.
    private static func seriesRatingKey(_ id: String, _ userId: String) -> String { "seriesrating-\(userId)-\(id)" }

    private func addSeriesRatings(
        of seriesIds: Set<String>, to ratings: inout [String: String?], userId: String
    ) async throws {
        var missing: [String] = []
        for id in seriesIds.sorted() {
            if let known: SeriesRating = cache.get(Self.seriesRatingKey(id, userId)) {
                if case .rated(let rating) = known { ratings[id] = .some(rating) }
            } else if let item: BaseItemDto = cache.get("item-\(id)-\(userId)") {
                ratings[id] = .some(item.officialRating)
            } else {
                missing.append(id)
            }
        }
        for start in stride(from: 0, to: missing.count, by: Self.seriesRatingBatch) {
            let batch = Array(missing[start..<min(start + Self.seriesRatingBatch, missing.count)])
            // Home's rails and a row of playlist cards ask at the same moment:
            // identical lookups share one request.
            let answered = try await cache.coalesce(
                key: "seriesratings-\(userId)-\(batch.joined(separator: ","))"
            ) { [self] in
                try await fetchSeriesRatings(batch, userId: userId)
            }
            ratings.merge(answered) { $1 }
        }
    }

    private func fetchSeriesRatings(_ ids: [String], userId: String) async throws -> [String: String?] {
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            var params = Paths.GetItemsParameters(userID: userId)
            params.ids = ids
            params.enableUserData = false
            params.enableImages = false
            params.enableTotalRecordCount = false
            var answered: [String: String?] = [:]
            for series in try await client.send(Paths.getItems(parameters: params)).value.items ?? [] {
                if let id = series.id { answered[id] = .some(series.officialRating) }
            }
            for id in ids {
                let rating = answered[id].map(SeriesRating.rated) ?? .absent
                cache.set(Self.seriesRatingKey(id, userId), value: rating, ttl: 300, stamp: cacheStamp)
            }
            return answered
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }
}
