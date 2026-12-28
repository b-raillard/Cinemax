import Foundation
#if !CINEMAX_EXTENSION
// App targets only, for the tests: the extensions compile
// `ContentRatingClassifier.swift` from source (see ExtensionServerRoute.swift).
import CinemaxKit
#endif

/// What the age cap needs to know of a title.
protocol ExtensionCappedItem: ExtensionNextUpItem {
    var officialRating: String? { get }
}

/// The parental age cap over the titles an extension is about to show, with
/// nobody touching the device: an episode must clear it on its own rating AND
/// on its series', like something about to play (`enforceContentAgeCap`).
/// Episodes almost always arrive unrated, so judged alone they showed the
/// picture and the summary of an 18-rated series.
///
/// Shared BY SOURCE (widget + Top Shelf, and both apps for the tests).
enum ExtensionAgeCap {
    private struct SeriesResponse: Decodable {
        struct Series: Decodable {
            let id: String
            let officialRating: String?
            enum CodingKeys: String, CodingKey { case id = "Id", officialRating = "OfficialRating" }
        }
        let items: [Series]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    /// How many titles to ask for when `shown` are drawn. The cap filters AFTER
    /// the server has cut its list: asking for exactly what is shown, three
    /// titles it hides at the head left the widget empty. Without a cap nothing
    /// is dropped, so nothing more is asked for.
    static func queryLimit(shown: Int, maxAge: Int) -> Int {
        maxAge > 0 ? shown + 20 : shown
    }

    /// `lists` without what the cap hides; a `nil` list (a failed query) stays
    /// `nil`. ONE request for the series of every list, and none without a cap
    /// or without an episode. It fails CLOSED: an episode whose series the
    /// server did not answer for is dropped. A series it answers for without a
    /// rating passes, like any unrated title.
    static func passing<Item: ExtensionCappedItem>(
        _ lists: [[Item]?], maxAge: Int, fetch: ExtensionNextUp.Fetch
    ) async -> [[Item]?] {
        guard maxAge > 0 else { return lists }
        let cleared = lists.map { list in
            list?.filter { ContentRatingClassifier.passes(rating: $0.officialRating, maxAge: maxAge) }
        }
        let seriesIds = Set(cleared.compactMap { $0 }.joined().compactMap(\.seriesId))
        guard !seriesIds.isEmpty else { return cleared }

        let answer = await fetch("/Items", [
            "ids": seriesIds.sorted().joined(separator: ","), "fields": "OfficialRating",
            "enableUserData": "false", "enableImages": "false"
        ]).flatMap { try? JSONDecoder().decode(SeriesResponse.self, from: $0) }
        let series = Dictionary((answer?.items ?? []).map { ($0.id, $0) }) { first, _ in first }

        return cleared.map { list in
            list?.filter { item in
                guard let seriesId = item.seriesId else { return true }
                guard let series = series[seriesId] else { return false }
                return ContentRatingClassifier.passes(
                    rating: item.officialRating, seriesRating: series.officialRating, maxAge: maxAge
                )
            }
        }
    }
}
