import Foundation

// Shared BY SOURCE with the Widget and the Top Shelf (listed in their `sources`
// in project.yml): keep this file importing Foundation alone.

/// Maps Jellyfin's free-form `officialRating` strings onto a numeric age threshold.
///
/// Jellyfin stores per-item ratings as the raw code published by each region's
/// board (MPAA, TV, BBFC, CSA, …). The Privacy & Security screen expresses the
/// user's choice as a **maximum** content age (10+, 12+, 14+, 16+, 18+) — items
/// rated *at or below* that age pass; more mature titles are hidden. We need
/// a map from rating code → age to both:
///   - pick the single `maxOfficialRating` string to send to `/Items` queries
///     that support server-side filtering,
///   - and filter items client-side for endpoints that don't (`/Users/{id}/Resume`,
///     `/Users/{id}/Items/Latest`, similar, next-up, episodes, search).
///
/// Items whose rating is unknown or missing pass through — episode DTOs
/// frequently inherit their rating from the series and arrive `nil`, so
/// filtering on missing data would wipe most catalogues.
public enum ContentRatingClassifier {

    /// Canonical age-for-rating table. Covers MPAA, US TV, UK BBFC, French CSA,
    /// and a few common aliases. Lookup is case-insensitive.
    private static let ageMap: [String: Int] = [
        // MPAA (US film)
        "G": 0, "PG": 10, "PG-13": 13, "R": 17, "NC-17": 18,
        // US TV
        "TV-Y": 0, "TV-Y7": 7, "TV-G": 0, "TV-PG": 10, "TV-14": 14, "TV-MA": 17,
        // UK BBFC
        "U": 0, "12": 12, "12A": 12, "15": 15, "18": 18,
        // French CSA
        "-10": 10, "-12": 12, "-16": 16, "-18": 18,
        "TOUS PUBLICS": 0,
        // German FSK (common)
        "FSK-0": 0, "FSK-6": 6, "FSK-12": 12, "FSK-16": 16, "FSK-18": 18,
    ]

    /// Returns the age threshold carried by the given Jellyfin `officialRating`
    /// string. Falls back to `0` (= permissive) for unknown codes — see the
    /// type-level doc for why unrated content is not hidden by default.
    public static func age(forRating rating: String?) -> Int {
        guard let rating else { return 0 }
        var key = rating.trimmingCharacters(in: .whitespaces).uppercased()
        // "Rated R" and friends — the server strips the same prefixes.
        if let prefix = ["RATED :", "RATED:", "RATED "].first(where: { key.hasPrefix($0) }) {
            key = String(key.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        if let age = ageMap[key] { return age }
        let bare = key.hasSuffix("+") ? String(key.dropLast()) : key
        if let age = ageMap[bare] { return age }
        // A bare age ("16", "12+") is read as that age, like the server does.
        if let age = Int(bare), age >= 0 { return age }
        // A country or board prefix before the code: "FR-12", "DE-16",
        // "Germany: FSK-18" — the TMDb provider writes the first form for every
        // non-US country, i.e. the ordinary case of a French library.
        if let separator = key.firstIndex(where: { $0 == "-" || $0 == ":" }) {
            let left = key[..<separator]
            let right = key[key.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if left.count >= 2, left.allSatisfy(\.isLetter), !right.isEmpty {
                return age(forRating: right)
            }
        }
        return 0
    }

    /// Returns `true` when `rating`'s age is at or below `maxAge`. `maxAge == 0`
    /// disables filtering (everything passes). Unrated items also pass — see
    /// the type-level doc for why.
    public static func passes(rating: String?, maxAge: Int) -> Bool {
        guard maxAge > 0 else { return true }
        return age(forRating: rating) <= maxAge
    }

    /// The verdict for something about to PLAY: the item's own rating and, for
    /// an episode or a season, its series' rating must both clear `maxAge`.
    ///
    /// An episode almost always arrives unrated — it inherits its rating from
    /// the series, and `/Shows/NextUp` does not even return the field — so
    /// judging it alone let every episode of an 18-rated series through the
    /// Home rails. Requiring BOTH is also what the fiche does (the series'
    /// `isAgeRestricted`, then the requested episode's own rating): an episode
    /// rated above a milder series is refused too. `seriesRating` is `nil` for
    /// a film, and an absent rating still passes on either side.
    public static func passes(rating: String?, seriesRating: String?, maxAge: Int) -> Bool {
        passes(rating: rating, maxAge: maxAge) && passes(rating: seriesRating, maxAge: maxAge)
    }

    /// The verdict for a title of a LIST, where the series is known by its id
    /// only. `seriesRatings` holds what the server answered: `nil` for an
    /// unrated series, which passes; a series ABSENT from it was not answered
    /// for, and hides the title. The app (`JellyfinAPIClient.applyAgeCap`) and
    /// both extensions (`ExtensionAgeCap`) decide here.
    public static func passes(
        rating: String?, seriesId: String?, seriesRatings: [String: String?], maxAge: Int
    ) -> Bool {
        guard maxAge > 0, let seriesId else { return passes(rating: rating, maxAge: maxAge) }
        guard let seriesRating = seriesRatings[seriesId] else { return false }
        return passes(rating: rating, seriesRating: seriesRating, maxAge: maxAge)
    }

    /// How many titles to ask for when `shown` are kept, on a route the server
    /// does not cap: the filter runs AFTER it has cut its list, so three titles
    /// hidden at the head left a short row — or an empty one. Without a cap
    /// nothing is dropped, so nothing more is asked for.
    public static func queryLimit(shown: Int, maxAge: Int) -> Int {
        maxAge > 0 ? shown + 20 : shown
    }

    /// The `maxOfficialRating` to send on server-side `/Items` queries for a
    /// user-selected maximum content age: **the age itself, as an integer
    /// string** (`"12"`), or `nil` when `maxAge <= 0` (no filter).
    ///
    /// Every supported server (10.9, 10.10, 10.11, 12.0 — verified in
    /// `LocalizationManager.GetRatingLevel` / `GetRatingScore`) parses an
    /// integer rating straight into that age before any country table is
    /// consulted, so this is exact everywhere. The US codes this used to send
    /// were not: 12 → `PG-13` and 16 → `TV-MA` score 13 and 17 on 10.10+, so an
    /// over-the-ceiling title reached the library, search and Siri while Home
    /// (filtered locally) hid it; and on 10.9, whose table scores `TV-PG` at
    /// 13, even the 10+ ceiling let 13-rated titles through.
    public static func maxOfficialRatingCode(forAge maxAge: Int) -> String? {
        maxAge > 0 ? String(maxAge) : nil
    }
}
