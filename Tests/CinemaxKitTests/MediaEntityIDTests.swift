import Testing
import Foundation
@testable import Cinemax

/// A shortcut the user builds today is replayed weeks later, possibly after
/// they've added or switched servers. Its stored identity is therefore both
/// long-lived and user-reachable, so it gets the same treatment as a deep link:
/// composite, shape-validated, and never resolved against the wrong server.
@Suite("Media entity identity")
struct MediaEntityIDTests {

    private let serverA = "11111111-2222-3333-4444-555555555555"
    private let serverB = "99999999-8888-7777-6666-555555555555"
    private let undashedItem = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6"
    private let dashedItem = "550E8400-E29B-41D4-A716-446655440000"

    // MARK: Round-trip

    @Test("Survives a serialization round-trip")
    func roundTrip() throws {
        let id = MediaEntityID(serverId: serverA, itemId: undashedItem)
        let restored = try #require(MediaEntityID(rawValue: id.rawValue))
        #expect(restored == id)
        #expect(restored.serverId == serverA)
        #expect(restored.itemId == undashedItem)
    }

    @Test("Accepts both Jellyfin item-id forms")
    func bothItemIdForms() {
        #expect(MediaEntityID(rawValue: "\(serverA)|\(undashedItem)") != nil)
        #expect(MediaEntityID(rawValue: "\(serverA)|\(dashedItem)") != nil)
    }

    // MARK: Rejection

    @Test("Rejects a raw value with no separator")
    func rejectsMissingSeparator() {
        #expect(MediaEntityID(rawValue: undashedItem) == nil)
        #expect(MediaEntityID(rawValue: "") == nil)
    }

    @Test("Rejects empty components")
    func rejectsEmptyComponents() {
        #expect(MediaEntityID(rawValue: "|\(undashedItem)") == nil)
        #expect(MediaEntityID(rawValue: "\(serverA)|") == nil)
    }

    @Test("Rejects a malformed item id")
    func rejectsMalformedItemId() {
        // Same defense-in-depth as the deep-link path: only the two real
        // Jellyfin id shapes get through, so a hand-edited or corrupted
        // shortcut can't drive a lookup with arbitrary path text.
        #expect(MediaEntityID(rawValue: "\(serverA)|../../etc/passwd") == nil)
        #expect(MediaEntityID(rawValue: "\(serverA)|not-an-id") == nil)
        #expect(MediaEntityID(rawValue: "\(serverA)|a1b2c3") == nil)
    }

    @Test("Rejects extra separators rather than guessing")
    func rejectsExtraSeparators() {
        #expect(MediaEntityID(rawValue: "\(serverA)|\(undashedItem)|extra") == nil)
    }

    // MARK: Server scoping

    @Test("Belongs only to the server it was minted against")
    func serverScoping() {
        // The whole point of the composite id: a shortcut saved while on one
        // server must fail cleanly on another, never play a different item.
        let id = MediaEntityID(serverId: serverA, itemId: undashedItem)
        #expect(id.belongs(to: serverA))
        #expect(!id.belongs(to: serverB))
    }

    @Test("Two servers can hold the same item id without colliding")
    func noCrossServerCollision() {
        let onA = MediaEntityID(serverId: serverA, itemId: undashedItem)
        let onB = MediaEntityID(serverId: serverB, itemId: undashedItem)
        #expect(onA != onB)
        #expect(onA.rawValue != onB.rawValue)
    }
}

#if os(iOS)
import JellyfinAPI

/// Siri matches a title spoken IN a phrase against the suggested entities'
/// names. An in-progress episode is named after itself (« La promesse »), so
/// « Lis Arrow dans JellyGlass » never matched (user, 2026-10-31): a
/// suggestion stands for the SERIES, which plays its next-up like the fiche.
@Suite("Suggestions Siri")
struct SiriSuggestionEntityTests {

    private let server = "11111111-2222-3333-4444-555555555555"
    private let episodeId = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6"
    private let seriesId = "b1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6"

    @Test("Un épisode en cours est proposé sous le nom de sa série")
    func episodeStandsForItsSeries() throws {
        var episode = BaseItemDto()
        episode.id = episodeId
        episode.name = "La promesse"
        episode.type = .episode
        episode.seriesID = seriesId
        episode.seriesName = "Arrow"
        episode.parentIndexNumber = 2
        episode.indexNumber = 15

        let entity = try #require(MediaItemEntity(suggestion: episode, serverId: server))
        #expect(entity.title == "Arrow")
        #expect(entity.subtitle == "S02E15")
        #expect(entity.isEpisodic)
        #expect(entity.entityID == MediaEntityID(serverId: server, itemId: seriesId))
    }

    @Test("Un film reste lui-même")
    func movieIsUnchanged() throws {
        var movie = BaseItemDto()
        movie.id = episodeId
        movie.name = "The Mask"
        movie.type = .movie
        movie.productionYear = 1994

        let entity = try #require(MediaItemEntity(suggestion: movie, serverId: server))
        #expect(entity.title == "The Mask")
        #expect(entity.entityID == MediaEntityID(serverId: server, itemId: episodeId))
    }

    @Test("Un épisode sans série connue reste l'épisode")
    func episodeWithoutSeriesFallsBack() throws {
        var episode = BaseItemDto()
        episode.id = episodeId
        episode.name = "La promesse"
        episode.type = .episode

        let entity = try #require(MediaItemEntity(suggestion: episode, serverId: server))
        #expect(entity.title == "La promesse")
    }
}

/// `updateAppShortcutParameters()` makes the system ask for the suggestions
/// four times in a row: one read answers them all.
@Suite("Suggestions Siri : une lecture partagée")
struct SharedSuggestionsTests {

    /// Counts the reads and answers with a title naming its rank.
    private actor Server {
        private(set) var reads = 0
        var answers = true
        func fail() { answers = false }
        func recover() { answers = true }
        func read() throws -> [MediaItemEntity]? {
            reads += 1
            guard answers else { return nil }
            var movie = BaseItemDto()
            movie.id = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6"
            movie.name = "Lecture \(reads)"
            movie.type = .movie
            return [try #require(MediaItemEntity(suggestion: movie, serverId: "11111111-2222-3333-4444-555555555555"))]
        }
    }

    private func key(user: String = "user", maxAge: Int = 0) throws -> SharedSuggestions.Key {
        SharedSuggestions.Key(
            context: IntentSessionContext(
                serverId: "server", serverURL: try #require(URL(string: "http://bench.test")), accessToken: "t",
                userId: user, localURL: nil, serverID: nil),
            maxAge: maxAge)
    }

    @Test("Les demandes simultanées, puis rapprochées, ne font qu'une lecture")
    func oneReadForTheBurst() async throws {
        let server = Server(), shared = SharedSuggestions(), key = try key(), gate = TestLatch()
        async let first = shared.titles(for: key) { await gate.wait(); return try? await server.read() }
        async let second = shared.titles(for: key) { await gate.wait(); return try? await server.read() }
        gate.open()
        let (a, b) = await (first, second)
        let later = await shared.titles(for: key) { try? await server.read() }
        #expect(a?.map(\.title) == ["Lecture 1"])
        #expect(b?.map(\.title) == ["Lecture 1"])
        #expect(later?.map(\.title) == ["Lecture 1"])
        #expect(await server.reads == 1)
    }

    @Test("Passé le délai, ou une rangée changée, on relit")
    func readsAgain() async throws {
        let server = Server(), shared = SharedSuggestions(), key = try key()
        _ = await shared.titles(for: key) { try? await server.read() }
        let after = ContinuousClock.now.advanced(by: SharedSuggestions.window)
        #expect(await shared.titles(for: key, now: after) { try? await server.read() }?.first?.title == "Lecture 2")
        await shared.forget()
        #expect(await shared.titles(for: key) { try? await server.read() }?.first?.title == "Lecture 3")
    }

    @Test("Un autre compte ou une autre limite d'âge n'entend jamais ces titres")
    func neverAnotherAccounts() async throws {
        let server = Server(), shared = SharedSuggestions()
        _ = await shared.titles(for: try key()) { try? await server.read() }
        _ = await shared.titles(for: try key(user: "enfant")) { try? await server.read() }
        #expect(await server.reads == 2)
        _ = await shared.titles(for: try key(user: "enfant", maxAge: 10)) { try? await server.read() }
        #expect(await server.reads == 3)
    }

    @Test("Une lecture manquée n'est pas gardée")
    func failureIsNotKept() async throws {
        let server = Server(), shared = SharedSuggestions(), key = try key()
        await server.fail()
        #expect(await shared.titles(for: key) { try? await server.read() } == nil)
        await server.recover()
        #expect(await shared.titles(for: key) { try? await server.read() }?.first?.title == "Lecture 2")
    }
}
#endif
