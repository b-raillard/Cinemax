import Foundation

/// What « À suivre » needs to know of a title.
protocol ExtensionNextUpItem: Decodable, Sendable {
    var id: String { get }
    var seriesId: String? { get }
}

/// « À suivre » as the app reads it, for the extensions — the copy of
/// CinemaxKit's `NextUpCorrection` + `NextUpHiddenList` (they cannot link the
/// package: keep the two in step). The episode after the one watched most
/// RECENTLY wins over the server's answer, and a series removed from
/// « À suivre » stays out until its next-up episode changes. Every lookup that
/// fails leaves the server's rail as it is.
///
/// Shared BY SOURCE (widget + Top Shelf, and both apps for the tests, like
/// `ExtensionServerTrust.swift`). It issues no request itself: `fetch` is the
/// extension's own authenticated GET, which adds the user id.
enum ExtensionNextUp {
    typealias Fetch = @Sendable (_ endpoint: String, _ query: [String: String]) async -> Data?

    private struct Envelope<Element: Decodable>: Decodable {
        let items: [Element]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    private struct PlayedEpisode: Decodable {
        struct UserData: Decodable {
            let lastPlayedDate: String?
            enum CodingKeys: String, CodingKey { case lastPlayedDate = "LastPlayedDate" }
        }
        let id: String
        let seriesId: String?
        let userData: UserData?
        enum CodingKeys: String, CodingKey { case id = "Id", seriesId = "SeriesId", userData = "UserData" }
    }

    private struct ChainEpisode: Decodable {
        let id: String
        let season: Int?
        let locationType: String?
        enum CodingKeys: String, CodingKey { case id = "Id", season = "ParentIndexNumber", locationType = "LocationType" }
    }

    private struct Preferences: Decodable {
        let customPrefs: [String: String?]?
        enum CodingKeys: String, CodingKey { case customPrefs = "CustomPrefs" }
    }

    /// `server` is the server's own rail, already filtered by the age cap;
    /// `passingCap` filters the titles fetched here, asked for with `fields`.
    /// One episode list is read per series, `maxSeries` at most.
    static func corrected<Item: ExtensionNextUpItem>(
        _ server: [Item],
        fields: String,
        limit: Int,
        maxSeries: Int = 12,
        now: Date = Date(),
        passingCap: @Sendable ([Item]) -> [Item],
        fetch: @escaping Fetch
    ) async -> [Item] {
        async let hiddenTask = hiddenNextUp(fetch: fetch)
        let plays = await lastPlays(maxSeries: maxSeries, now: now, fetch: fetch)
        let successors = await withTaskGroup(of: (String, String?).self) { group in
            for play in plays {
                group.addTask { (play.seriesId, await successor(of: play.episodeId, seriesId: play.seriesId, fetch: fetch)) }
            }
            var found: [String: String] = [:]
            for await (seriesId, next) in group {
                if let next { found[seriesId] = next }
            }
            return found
        }
        let serverNextUp = Dictionary(server.compactMap { item in item.seriesId.map { ($0, item.id) } }) { first, _ in first }
        let wanted = plays.compactMap { play -> String? in
            guard let next = successors[play.seriesId], serverNextUp[play.seriesId] != next else { return nil }
            return next
        }

        var rail = server
        if !wanted.isEmpty,
           let fetched = await get(Envelope<Item>.self, "/Items", [
               "ids": wanted.joined(separator: ","), "enableUserData": "false", "fields": fields
           ], fetch: fetch)?.items {
            let corrected = wanted.compactMap { id in fetched.first { $0.id == id } }
            let replaced = Set(corrected.compactMap(\.seriesId))
            rail = passingCap(corrected) + server.filter { item in
                !(item.seriesId.map(replaced.contains) ?? false)
            }
        }
        let hidden = await hiddenTask
        return Array(rail.filter { item in item.seriesId.map { hidden[$0] == item.id } != true }.prefix(limit))
    }

    private static func get<Body: Decodable>(
        _ type: Body.Type, _ endpoint: String, _ query: [String: String], fetch: Fetch
    ) async -> Body? {
        guard let data = await fetch(endpoint, query) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// (series id, last played episode id), most recent play first, one per
    /// series, 30 days back.
    private static func lastPlays(
        maxSeries: Int, now: Date, fetch: Fetch
    ) async -> [(seriesId: String, episodeId: String)] {
        guard let plays = await get(Envelope<PlayedEpisode>.self, "/Items", [
            "recursive": "true", "includeItemTypes": "Episode", "filters": "IsPlayed",
            "sortBy": "DatePlayed,ParentIndexNumber,IndexNumber",
            "sortOrder": "Descending,Descending,Descending",
            "limit": "100", "enableUserData": "true", "enableImages": "false"
        ], fetch: fetch)?.items else { return [] }
        // Jellyfin's dates are UTC ISO-8601: they compare as text.
        let cutoff = ISO8601DateFormatter().string(from: now.addingTimeInterval(-30 * 24 * 3600))
        var seen = Set<String>()
        var result: [(seriesId: String, episodeId: String)] = []
        for play in plays {
            guard let seriesId = play.seriesId, let date = play.userData?.lastPlayedDate, date >= cutoff,
                  seen.insert(seriesId).inserted else { continue }
            result.append((seriesId, play.id))
            if result.count == maxSeries { break }
        }
        return result
    }

    /// The episode after `episodeId` in the series' regular seasons.
    private static func successor(of episodeId: String, seriesId: String, fetch: Fetch) async -> String? {
        guard let all = await get(Envelope<ChainEpisode>.self, "/Shows/\(seriesId)/Episodes", [
            "enableUserData": "false", "enableImages": "false"
        ], fetch: fetch)?.items else { return nil }
        let chain = all.enumerated()
            .filter { $0.element.locationType != "Virtual" && $0.element.season != 0 }
            .sorted { lhs, rhs in
                let left = lhs.element.season ?? .max
                let right = rhs.element.season ?? .max
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element.id)
        guard let index = chain.firstIndex(of: episodeId), index + 1 < chain.count else { return nil }
        return chain[index + 1]
    }

    /// Series id → the next-up episode the user removed from « À suivre ».
    private static func hiddenNextUp(fetch: Fetch) async -> [String: String] {
        guard let prefs = await get(
                  Preferences.self, "/DisplayPreferences/jellyglass-nextup", ["client": "jellyglass"], fetch: fetch
              )?.customPrefs,
              let stored = prefs["hidden"].flatMap({ $0 }),
              let pairs = try? JSONDecoder().decode([[String]].self, from: Data(stored.utf8)) else { return [:] }
        var hidden: [String: String] = [:]
        for pair in pairs where pair.count == 2 { hidden[pair[0]] = pair[1] }
        return hidden
    }
}
