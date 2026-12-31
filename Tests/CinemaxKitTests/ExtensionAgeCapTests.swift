import Foundation
import os
import Testing
@testable import Cinemax

/// The age cap in the widget and the Top Shelf (`ExtensionAgeCap`).
@Suite("Extensions' age cap")
struct ExtensionAgeCapTests {
    private struct Item: ExtensionCappedItem {
        let id: String
        var seriesId: String?
        var officialRating: String?
    }

    /// Answers `ids` with the ratings it knows, and records what was asked.
    private final class Server: Sendable {
        private let ratings: [String: String?]?
        private let asked = OSAllocatedUnfairLock<[[String: String]]>(initialState: [])
        var requests: [[String: String]] { asked.withLock { $0 } }

        /// `nil` = the lookup fails.
        init(_ ratings: [String: String?]?) { self.ratings = ratings }

        func answer(_ endpoint: String, _ query: [String: String]) -> Data? {
            asked.withLock { $0.append(query.merging(["endpoint": endpoint]) { $1 }) }
            guard let ratings else { return nil }
            let items = (query["ids"] ?? "").split(separator: ",").compactMap { id -> String? in
                guard let rating = ratings[String(id)] else { return nil }
                return "{\"Id\":\"\(id)\"" + (rating.map { ",\"OfficialRating\":\"\($0)\"" } ?? "") + "}"
            }
            return Data("{\"Items\":[\(items.joined(separator: ","))]}".utf8)
        }
    }

    private func ids(_ lists: [[Item]?], cap: Int, _ server: Server) async -> [[String]?] {
        await ExtensionAgeCap.passing(lists, maxAge: cap) { server.answer($0, $1) }.map { $0?.map(\.id) }
    }

    @Test("An unrated episode follows its series' rating, in every list, for one request")
    func followsSeries() async {
        let server = Server(["adult": "TV-MA", "kids": "TV-Y"])
        let result = await ids([
            [Item(id: "a1", seriesId: "adult"), Item(id: "k1", seriesId: "kids"), Item(id: "film")],
            [Item(id: "a2", seriesId: "adult"), Item(id: "k2", seriesId: "kids")],
            nil
        ], cap: 12, server)
        #expect(result == [["k1", "film"], ["k2"], nil])
        #expect(server.requests.count == 1)
        #expect(server.requests.first?["endpoint"] == "/Items")
        #expect(server.requests.first?["ids"] == "adult,kids")
        #expect(server.requests.first?["fields"] == "OfficialRating")
    }

    @Test("The title's own rating still counts, whatever its series says")
    func ownRating() async {
        let server = Server(["kids": "TV-Y"])
        let result = await ids([[
            Item(id: "e", seriesId: "kids", officialRating: "TV-MA"), Item(id: "film", officialRating: "R"),
            Item(id: "series", officialRating: "PG")
        ]], cap: 12, server)
        #expect(result == [["series"]])
        #expect(server.requests.isEmpty)
    }

    @Test("A series the server answers for without a rating passes; one it does not know is dropped")
    func unratedAndUnknown() async {
        let result = await ids([[
            Item(id: "u", seriesId: "unrated"), Item(id: "x", seriesId: "unknown")
        ]], cap: 12, Server(["unrated": nil]))
        #expect(result == [["u"]])
    }

    @Test("A failed lookup drops the episodes, and keeps films and series")
    func failsClosed() async {
        let result = await ids([[
            Item(id: "e", seriesId: "s"), Item(id: "rated", seriesId: "s", officialRating: "TV-Y"),
            Item(id: "film"), Item(id: "series", officialRating: "PG")
        ]], cap: 12, Server(nil))
        #expect(result == [["film", "series"]])
    }

    @Test("Without a cap nothing is asked and nothing is hidden")
    func noCap() async {
        let server = Server(nil)
        let result = await ids([[Item(id: "e", seriesId: "s"), Item(id: "film", officialRating: "R")], nil], cap: 0, server)
        #expect(result == [["e", "film"], nil])
        #expect(server.requests.isEmpty)
    }

    /// Three titles asked, the three hidden by the cap: an empty widget, with
    /// a fourth that passed right behind.
    @Test("With a cap more titles are asked for than shown; without one, exactly those shown")
    func queryLimit() {
        #expect(ExtensionAgeCap.queryLimit(shown: 3, maxAge: 0) == 3)
        #expect(ExtensionAgeCap.queryLimit(shown: 3, maxAge: 10) == 23)
        #expect(ExtensionAgeCap.queryLimit(shown: 7, maxAge: 18) == 27)
    }
}
