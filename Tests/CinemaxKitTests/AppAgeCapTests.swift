import Foundation
import JellyfinAPI
import Network
import os
import Testing
@testable import Cinemax
@testable import CinemaxKit

/// The age cap over the app's own lists that can hold an episode: an unrated
/// episode follows its SERIES' rating, like in the widget and like at playback.
/// The real client against a server on the loopback, so what is asked, and how
/// many times, is part of the test.
@Suite("Age cap over the app's lists", .serialized)
struct AppAgeCapTests {

    // MARK: - « Reprendre »

    @Test("« Reprendre » hides the unrated episode of a series above the cap, for one request")
    func resume() async throws {
        let server = try await StubServer(series: ["adult": "18", "kids": "TV-Y", "unrated": nil])
        server.lists["/UserItems/Resume"] = [
            .episode("a1", of: "adult"), .episode("k1", of: "kids"), .episode("u1", of: "unrated"),
            .init(id: "film"), .init(id: "adultFilm", rating: "R"), .episode("k2", of: "kids", rating: "TV-MA")
        ]
        let api = server.client(cap: 12)

        #expect(try await api.getResumeItems(userId: "u", limit: 20).compactMap(\.id) == ["k1", "u1", "film"])
        #expect(server.ratingRequests == [["adult", "kids", "unrated"]])
        // The ratings are kept: a second list, or the same one again, asks nothing.
        api.invalidateUserDataCaches()
        _ = try await api.getResumeItems(userId: "u", limit: 19)
        #expect(server.ratingRequests.count == 1)
    }

    @Test("Without a cap nothing is hidden and nothing more is asked")
    func noCap() async throws {
        let server = try await StubServer(series: ["adult": "18"])
        server.lists["/UserItems/Resume"] = [.episode("a1", of: "adult")]
        server.lists["/Shows/NextUp"] = [.episode("a2", of: "adult")]
        server.lists["/Playlists/p/Items"] = [.episode("a3", of: "adult")]
        let api = server.client(cap: 0)

        #expect(try await api.getResumeItems(userId: "u", limit: 7).compactMap(\.id) == ["a1"])
        #expect(try await api.getNextUpEpisodes(userId: "u", limit: 7).compactMap(\.id) == ["a2"])
        #expect(try await api.getNextUp(seriesId: "adult", userId: "u")?.id == "a2")
        #expect(try await api.getPlaylistItems(playlistId: "p", userId: "u").compactMap(\.id) == ["a3"])
        #expect(server.ratingRequests.isEmpty)
        #expect(server.limits(of: "/UserItems/Resume") == ["7"])
    }

    @Test("What the cap hides at the head does not empty the row, and the row keeps its length")
    func overFetch() async throws {
        let server = try await StubServer(series: ["adult": "18", "kids": "TV-Y"])
        server.lists["/UserItems/Resume"] = [
            .episode("a1", of: "adult"), .episode("a2", of: "adult"), .episode("k1", of: "kids"), .episode("k2", of: "kids")
        ]
        #expect(try await server.client(cap: 12).getResumeItems(userId: "u", limit: 1).compactMap(\.id) == ["k1"])
    }

    @Test("A lookup that fails fails the list, never returned without its episodes; the next read asks again")
    func failsClosed() async throws {
        let server = try await StubServer(series: ["kids": "TV-Y"])
        server.lists["/UserItems/Resume"] = [.episode("k1", of: "kids"), .init(id: "film")]
        let api = server.client(cap: 12)

        server.answersRatings = false
        server.lists["/Shows/NextUp"] = [.episode("k1", of: "kids")]
        await #expect(throws: (any Error).self) { try await api.getResumeItems(userId: "u", limit: 20) }
        await #expect(throws: (any Error).self) { try await api.getNextUpEpisodes(userId: "u", limit: 20) }
        server.answersRatings = true
        #expect(try await api.getResumeItems(userId: "u", limit: 20).compactMap(\.id) == ["k1", "film"])
        #expect(server.count(of: "/UserItems/Resume") == 1, "the list itself was cached: only the ratings are asked again")
    }

    @Test("A series the server does not know hides its episodes, and is not asked for again")
    func absentSeries() async throws {
        let server = try await StubServer(series: ["kids": "TV-Y"], unknown: ["gone"])
        let items = [
            BaseItemDto(id: "g1", seriesID: "gone", type: .episode), BaseItemDto(id: "k1", seriesID: "kids", type: .episode)
        ]
        let api = server.client(cap: 12)
        for _ in 0..<3 {
            #expect(try await api.titlesPassingAgeCap(items, userId: "u").compactMap(\.id) == ["k1"])
        }
        #expect(server.ratingRequests == [["gone", "kids"]])
    }

    // MARK: - « À suivre »

    @Test("« À suivre » hides it too, and the correction of the rail cannot bring it back")
    func nextUpRail() async throws {
        let server = try await StubServer(series: ["adult": "18", "kids": "TV-Y"])
        server.lists["/Shows/NextUp"] = [.episode("k1", of: "kids"), .episode("a1", of: "adult")]
        // Both series were just played, and their successor is not the server's answer.
        server.plays = [.episode("a4", of: "adult"), .episode("k4", of: "kids")]
        server.lists["/Shows/adult/Episodes"] = [.episode("a4", of: "adult"), .episode("a5", of: "adult")]
        server.lists["/Shows/kids/Episodes"] = [.episode("k4", of: "kids"), .episode("k5", of: "kids")]

        let capped = try await server.client(cap: 12).getNextUpEpisodes(userId: "u", limit: 20)
        #expect(capped.compactMap(\.id) == ["k5"])
        #expect(server.ratingRequests == [["adult", "kids"]])

        // The control: without a cap the corrected episodes lead the rail.
        let free = try await server.client(cap: 0).getNextUpEpisodes(userId: "u", limit: 20)
        #expect(free.compactMap(\.id) == ["a5", "k5"])
    }

    @Test("The next episode of ONE series obeys its series' rating")
    func nextUpOfASeries() async throws {
        let server = try await StubServer(series: ["adult": "18", "kids": "TV-Y"])
        server.lists["/Shows/NextUp"] = [.episode("a1", of: "adult")]
        #expect(try await server.client(cap: 12).getNextUp(seriesId: "adult", userId: "u") == nil)

        server.lists["/Shows/NextUp"] = [.episode("k1", of: "kids")]
        #expect(try await server.client(cap: 12).getNextUp(seriesId: "kids", userId: "u")?.id == "k1")
    }

    // MARK: - The other lists

    @Test("« Prochainement », a playlist and its cover follow the series too")
    func otherLists() async throws {
        let server = try await StubServer(series: ["adult": "18", "kids": "TV-Y"])
        let entries: [StubServer.Item] = [
            .episode("a1", of: "adult"), .episode("a2", of: "adult"), .episode("k1", of: "kids"), .init(id: "film")
        ]
        server.lists["/Shows/Upcoming"] = entries
        server.lists["/Playlists/p/Items"] = entries
        let api = server.client(cap: 12)

        #expect(try await api.getUpcomingEpisodes(userId: "u", limit: 20).compactMap(\.id) == ["k1", "film"])
        #expect(try await api.getPlaylistItems(playlistId: "p", userId: "u").compactMap(\.id) == ["k1", "film"])
        let preview = try await api.getPlaylistPreview(playlistId: "p", userId: "u", limit: 1)
        #expect(preview.items.compactMap(\.id) == ["k1"])
        #expect(server.ratingRequests.count == 1, "three lists, one lookup")
    }

    @Test("The order of a playlist holds the entries the cap hides, and costs nothing without a cap")
    func playlistEntryOrder() async throws {
        let server = try await StubServer(series: ["adult": "18"])
        server.lists["/Playlists/p/Items"] = [.episode("a1", of: "adult"), .init(id: "film")]
        #expect(try await server.client(cap: 12).getPlaylistEntryOrder(playlistId: "p", userId: "u") == ["entry-a1", "entry-film"])
        #expect(try await server.client(cap: 0).getPlaylistEntryOrder(playlistId: "p", userId: "u") == nil)
        #expect(server.count(of: "/Playlists/p/Items") == 1)
    }

    @Test("What other people watch obeys the cap")
    func peopleWatching() async throws {
        let server = try await StubServer(series: ["adult": "18", "kids": "TV-Y"])
        let watched = [
            BaseItemDto(id: "a1", seriesID: "adult", type: .episode), BaseItemDto(id: "k1", seriesID: "kids", type: .episode),
            BaseItemDto(id: "adultFilm", officialRating: "R", type: .movie)
        ]
        #expect(try await server.client(cap: 12).titlesPassingAgeCap(watched, userId: "u").compactMap(\.id) == ["k1"])
        #expect(try await server.client(cap: 0).titlesPassingAgeCap(watched, userId: "u").count == 3)
    }

    @Test("A series already in the answer is not asked for")
    func ratingInThePayload() async throws {
        let server = try await StubServer(series: ["adult": "18"])
        let items = [
            BaseItemDto(id: "adult", officialRating: "18", type: .series), BaseItemDto(id: "a1", seriesID: "adult", type: .episode)
        ]
        #expect(try await server.client(cap: 12).titlesPassingAgeCap(items, userId: "u").isEmpty)
        #expect(server.ratingRequests.isEmpty)
    }

    // MARK: - The rule

    @Test("The pure rule: an answered series without a rating passes, an unanswered one hides")
    func rule() {
        let ratings: [String: String?] = ["adult": "18", "unrated": Optional<String>.none]
        func passes(_ rating: String?, _ series: String?, cap: Int = 12) -> Bool {
            ContentRatingClassifier.passes(rating: rating, seriesId: series, seriesRatings: ratings, maxAge: cap)
        }
        #expect(!passes(nil, "adult"))
        #expect(passes(nil, "unrated"))
        #expect(!passes(nil, "unanswered"))
        #expect(!passes("R", "unrated"))
        #expect(passes(nil, nil))
        #expect(passes(nil, "adult", cap: 18))
        #expect(passes("R", "unanswered", cap: 0))
    }
}

/// The few Jellyfin routes these lists use, on the loopback.
private final class StubServer: @unchecked Sendable {
    struct Item {
        let id: String
        var seriesId: String?
        var rating: String?

        static func episode(_ id: String, of series: String, rating: String? = nil) -> Item {
            Item(id: id, seriesId: series, rating: rating)
        }

        func json(playedAt: String? = nil) -> [String: Any] {
            var fields: [String: Any] = [
                "Id": id, "Name": id, "Type": seriesId == nil ? "Movie" : "Episode", "ParentIndexNumber": 1,
                "PlaylistItemId": "entry-\(id)"
            ]
            fields["SeriesId"] = seriesId
            fields["OfficialRating"] = rating
            if let playedAt { fields["UserData"] = ["Key": id, "ItemId": id, "Played": true, "LastPlayedDate": playedAt] }
            return fields
        }
    }

    private struct State {
        var lists: [String: [Item]] = [:]
        var plays: [Item] = []
        var answersRatings = true
        var requests: [URLComponents] = []
    }

    private let series: [String: String?]
    private let unknown: Set<String>
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let listener: NWListener
    private let queue = DispatchQueue(label: "stub-jellyfin")

    var lists: [String: [Item]] {
        get { state.withLockUnchecked { $0.lists } }
        set { state.withLockUnchecked { $0.lists = newValue } }
    }
    var plays: [Item] {
        get { state.withLockUnchecked { $0.plays } }
        set { state.withLockUnchecked { $0.plays = newValue } }
    }
    var answersRatings: Bool {
        get { state.withLockUnchecked { $0.answersRatings } }
        set { state.withLockUnchecked { $0.answersRatings = newValue } }
    }

    /// `series`: the rating of each one the server knows; `unknown`: those it
    /// leaves out of its answer.
    init(series: [String: String?], unknown: Set<String> = []) async throws {
        self.series = series
        self.unknown = unknown
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready, .failed, .cancelled:
                    listener.stateUpdateHandler = nil
                    ready.resume()
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    func client(cap: Int) -> JellyfinAPIClient {
        let api = JellyfinAPIClient()
        api.reconnect(url: URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)")!, accessToken: "t")
        api.applyContentRatingLimit(maxAge: cap)
        return api
    }

    // MARK: What was asked

    private var requests: [URLComponents] { state.withLockUnchecked { $0.requests } }

    private static func query(_ request: URLComponents, _ name: String) -> [String] {
        (request.queryItems ?? []).filter { $0.name.lowercased() == name.lowercased() }
            .compactMap(\.value).flatMap { $0.split(separator: ",").map(String.init) }
    }

    private func isSeries(_ id: String) -> Bool { series.keys.contains(id) || unknown.contains(id) }

    /// The ids of each lookup of series.
    var ratingRequests: [[String]] {
        requests.filter { $0.path == "/Items" }.map { Self.query($0, "ids").sorted() }
            .filter { !$0.isEmpty && $0.allSatisfy(isSeries) }
    }

    func count(of path: String) -> Int { requests.count { $0.path == path } }
    func limits(of path: String) -> [String] { requests.filter { $0.path == path }.flatMap { Self.query($0, "limit") } }

    // MARK: Answering

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            let line = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first ?? ""
            let target = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let body = URLComponents(string: target).flatMap { self?.answer($0) }
            let payload = body ?? Data()
            let head = "HTTP/1.1 \(body == nil ? "500 Error" : "200 OK")\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func answer(_ request: URLComponents) -> Data? {
        let state = state.withLockUnchecked { state in
            state.requests.append(request)
            return state
        }
        var items: [[String: Any]]
        let ids = Self.query(request, "ids")
        if request.path == "/Items", !ids.isEmpty {
            if ids.allSatisfy(isSeries) {
                guard state.answersRatings else { return nil }
                items = ids.filter(series.keys.contains).map { id -> [String: Any] in
                    var fields: [String: Any] = ["Id": id, "Name": id, "Type": "Series"]
                    fields["OfficialRating"] = series[id] ?? nil
                    return fields
                }
            } else {
                let known = state.lists.values.joined()
                items = ids.compactMap { id in known.first { $0.id == id }?.json() }
            }
        } else if request.path == "/Items" {
            let now = ISO8601DateFormatter().string(from: Date())
            items = state.plays.map { $0.json(playedAt: now) }
        } else if let list = state.lists[request.path] {
            items = list.map { $0.json() }
        } else {
            return nil
        }
        let total = items.count
        if let limit = Self.query(request, "limit").first.flatMap(Int.init) { items = Array(items.prefix(limit)) }
        return try? JSONSerialization.data(withJSONObject: ["Items": items, "TotalRecordCount": total, "StartIndex": 0])
    }
}
