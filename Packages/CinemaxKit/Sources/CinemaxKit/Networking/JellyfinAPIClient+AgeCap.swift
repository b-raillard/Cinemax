import Foundation
import JellyfinAPI

/// The age cap over a list that can hold EPISODES. They almost always arrive
/// unrated, so `applyRatingFilter` — an item judged alone — let an 18-rated
/// series through « Reprendre » and « À suivre » while opening and playing the
/// very same episode was refused. Same rule as the widget and the Top Shelf
/// (`ExtensionAgeCap`), whose pure half is in `ContentRatingClassifier`.
extension JellyfinAPIClient {
    /// What the server answered of a series; `rating` is `nil` for an unrated
    /// one. A series it did not answer for is never recorded.
    private struct SeriesRating: Sendable { let rating: String? }

    /// `items` without what the cap hides, an episode (or a season) judged on
    /// its series' rating too. Nothing is asked without a cap or without an
    /// episode; otherwise ONE request at most, for the series neither the list
    /// nor the cache answers for. It fails CLOSED: an episode whose series is
    /// unanswered is dropped, and the next call asks again.
    internal func applyAgeCap(_ items: [BaseItemDto], userId: String) async -> [BaseItemDto] {
        let maxAge = getMaxContentAge()
        let cleared = applyRatingFilter(items)
        guard maxAge > 0 else { return cleared }
        let seriesIds = Set(cleared.compactMap(\.seriesID))
        guard !seriesIds.isEmpty else { return cleared }

        var ratings: [String: String?] = [:]
        for item in items where item.type == .series {
            if let id = item.id { ratings[id] = .some(item.officialRating) }
        }
        await addSeriesRatings(of: seriesIds.subtracting(ratings.keys), to: &ratings, userId: userId)
        return cleared.filter {
            ContentRatingClassifier.passes(
                rating: $0.officialRating, seriesId: $0.seriesID, seriesRatings: ratings, maxAge: maxAge
            )
        }
    }

    public func titlesPassingAgeCap(_ items: [BaseItemDto], userId: String) async -> [BaseItemDto] {
        await applyAgeCap(items, userId: userId)
    }

    /// Series ids per request: same bound as `userDataBatch` — only a long
    /// playlist ever holds more.
    private static let seriesRatingBatch = 100

    /// No userData in it, so no mutator sweeps it; an admin's edit and a refresh
    /// of the catalogue clear the whole cache.
    private static func seriesRatingKey(_ id: String, _ userId: String) -> String { "seriesrating-\(userId)-\(id)" }

    private func addSeriesRatings(of seriesIds: Set<String>, to ratings: inout [String: String?], userId: String) async {
        var missing: [String] = []
        for id in seriesIds.sorted() {
            if let known: SeriesRating = cache.get(Self.seriesRatingKey(id, userId)) {
                ratings[id] = .some(known.rating)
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
            try? await cache.coalesce(key: "seriesratings-\(userId)-\(batch.joined(separator: ","))") { [self] in
                try await fetchSeriesRatings(batch, userId: userId)
            }
            for id in batch {
                if let known: SeriesRating = cache.get(Self.seriesRatingKey(id, userId)) { ratings[id] = .some(known.rating) }
            }
        }
    }

    private func fetchSeriesRatings(_ ids: [String], userId: String) async throws {
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            var params = Paths.GetItemsParameters(userID: userId)
            params.ids = ids
            params.enableUserData = false
            params.enableImages = false
            params.enableTotalRecordCount = false
            for series in try await client.send(Paths.getItems(parameters: params)).value.items ?? [] {
                guard let id = series.id else { continue }
                cache.set(Self.seriesRatingKey(id, userId), value: SeriesRating(rating: series.officialRating), ttl: 300, stamp: cacheStamp)
            }
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }
}
