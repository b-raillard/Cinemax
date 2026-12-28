import Foundation
import Testing
@testable import Cinemax

/// « À suivre » as the widget and the Top Shelf read it (`ExtensionNextUp`),
/// against canned server answers.
@Suite("Extensions' next up")
struct ExtensionNextUpTests {
    private struct Item: ExtensionNextUpItem, Equatable {
        let id: String
        var seriesId: String?
        var rating: String?
        enum CodingKeys: String, CodingKey { case id = "Id", seriesId = "SeriesId", rating = "OfficialRating" }
    }

    private static let now = Date(timeIntervalSince1970: 1_798_000_000)

    /// Answers by endpoint; `/Items` answers the play history, then `ids`.
    private struct Server: Sendable {
        var plays = "[]"
        var episodes: [String: String] = [:]
        var byId = "[]"
        var hidden: String?

        func answer(_ endpoint: String, _ query: [String: String]) -> Data? {
            if endpoint == "/Items" {
                return Data("{\"Items\":\(query["ids"] == nil ? plays : byId)}".utf8)
            }
            if endpoint.hasPrefix("/DisplayPreferences/") {
                return hidden.map { Data("{\"CustomPrefs\":{\"hidden\":\"\($0)\"}}".utf8) }
            }
            return episodes[endpoint].map { Data("{\"Items\":\($0)}".utf8) }
        }
    }

    private func corrected(_ rail: [Item], _ server: Server, maxSeries: Int = 12) async -> [Item] {
        await ExtensionNextUp.corrected(
            rail, fields: "OfficialRating", limit: 8, maxSeries: maxSeries, now: Self.now,
            passingCap: { $0.filter { $0.rating != "R" } },
            fetch: { server.answer($0, $1) }
        )
    }

    private func play(_ episode: String, _ series: String, daysAgo: Double) -> String {
        let date = ISO8601DateFormatter().string(from: Self.now.addingTimeInterval(-daysAgo * 86_400))
        return "{\"Id\":\"\(episode)\",\"SeriesId\":\"\(series)\",\"UserData\":{\"LastPlayedDate\":\"\(date)\"}}"
    }

    private let chain = """
    [{"Id":"special","ParentIndexNumber":0},{"Id":"e3","ParentIndexNumber":2},
     {"Id":"e1","ParentIndexNumber":1},{"Id":"missing","ParentIndexNumber":1,"LocationType":"Virtual"},
     {"Id":"e2","ParentIndexNumber":1}]
    """

    @Test("The episode after the latest play replaces the server's, and leads")
    func correctsOutOfOrderViewing() async {
        var server = Server()
        server.plays = "[\(play("e1", "s1", daysAgo: 1))]"
        server.episodes = ["/Shows/s1/Episodes": chain]
        server.byId = "[{\"Id\":\"e2\",\"SeriesId\":\"s1\"}]"
        let rail = await corrected([Item(id: "x", seriesId: "s2"), Item(id: "e9", seriesId: "s1")], server)
        #expect(rail.map(\.id) == ["e2", "x"])
    }

    @Test("A corrected episode above the age cap stays out")
    func capAppliesToCorrected() async {
        var server = Server()
        server.plays = "[\(play("e1", "s1", daysAgo: 1))]"
        server.episodes = ["/Shows/s1/Episodes": chain]
        server.byId = "[{\"Id\":\"e2\",\"SeriesId\":\"s1\",\"OfficialRating\":\"R\"}]"
        #expect(await corrected([Item(id: "x", seriesId: "s2")], server).map(\.id) == ["x"])
    }

    @Test("A play older than 30 days, or past `maxSeries`, leaves the server's rail")
    func windowAndSeriesLimit() async {
        var server = Server()
        server.plays = "[\(play("e1", "s1", daysAgo: 31))]"
        server.episodes = ["/Shows/s1/Episodes": chain]
        server.byId = "[{\"Id\":\"e2\",\"SeriesId\":\"s1\"}]"
        let rail = [Item(id: "e9", seriesId: "s1")]
        #expect(await corrected(rail, server) == rail)
        server.plays = "[\(play("z1", "s0", daysAgo: 1)),\(play("e1", "s1", daysAgo: 2))]"
        #expect(await corrected(rail, server, maxSeries: 1) == rail)
        #expect(await corrected(rail, server, maxSeries: 2).map(\.id) == ["e2"])
    }

    @Test("A series removed from « À suivre » is hidden until its episode changes")
    func hiddenSeries() async {
        var server = Server()
        server.hidden = #"[[\"s1\",\"e2\"],[\"s2\",\"old\"]]"#
        let rail = [Item(id: "e2", seriesId: "s1"), Item(id: "new", seriesId: "s2")]
        #expect(await corrected(rail, server).map(\.id) == ["new"])
    }

    @Test("Failed lookups leave the server's rail as it is")
    func failuresKeepTheRail() async {
        let rail = [Item(id: "a", seriesId: "s1"), Item(id: "b", seriesId: "s2")]
        let result = await ExtensionNextUp.corrected(
            rail, fields: "", limit: 8, passingCap: { $0 }, fetch: { _, _ in nil }
        )
        #expect(result == rail)
    }
}
