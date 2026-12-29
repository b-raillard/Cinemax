import Testing
import Foundation
@testable import Cinemax
@testable import CinemaxKit
import JellyfinAPI

private func makePerson(id: String, name: String) -> BaseItemDto {
    var dto = BaseItemDto()
    dto.id = id
    dto.name = name
    dto.type = .person
    return dto
}

/// Tests for `LibrarySearchRanker.rankPersons` — the person half of the search
/// SSOT. Unlike `rank`, it issues a single server call: Jellyfin's contiguous,
/// punctuation-sensitive `searchTerm` breaks titles ("Mission Impossible" misses
/// "Mission : Impossible") but not person names, where a `contains` is enough.
/// The local scoring exists only to order the row.
@Suite("LibrarySearchRanker — persons")
struct LibrarySearchRankerPersonTests {

    @Test("orders matches by score, exact name first")
    func personsRankedByScore() async throws {
        let mock = MockAPIClient()
        mock.stubbedPersonResults = [
            makePerson(id: "p1", name: "Cillian Murphy Jr."),
            makePerson(id: "p2", name: "Cillian Murphy"),
        ]

        let result = await LibrarySearchRanker.rankPersons(
            query: "cillian murphy", userId: "u1", api: mock
        )
        #expect(result.map(\.id) == ["p2", "p1"])
    }

    @Test("drops the zero-score noise the server returned")
    func personsDropNonMatches() async throws {
        let mock = MockAPIClient()
        mock.stubbedPersonResults = [
            makePerson(id: "p1", name: "Cillian Murphy"),
            makePerson(id: "p2", name: "Zendaya"),
        ]

        let result = await LibrarySearchRanker.rankPersons(
            query: "murphy", userId: "u1", api: mock
        )
        #expect(result.map(\.id) == ["p1"])
    }

    @Test("caps the row at 10 portraits")
    func personsCapped() async throws {
        let mock = MockAPIClient()
        mock.stubbedPersonResults = (0..<25).map {
            makePerson(id: "p\($0)", name: "Murphy \($0)")
        }

        let result = await LibrarySearchRanker.rankPersons(
            query: "murphy", userId: "u1", api: mock
        )
        #expect(result.count == LibrarySearchRanker.personRowLimit)
    }

    @Test("swallows a failure and returns empty")
    func personsFailureIsSilent() async throws {
        let mock = MockAPIClient()
        mock.shouldThrow = true

        let result = await LibrarySearchRanker.rankPersons(
            query: "murphy", userId: "u1", api: mock
        )
        #expect(result.isEmpty)
    }

    @Test("an empty query issues no request")
    func emptyQuerySkipsFetch() async throws {
        let mock = MockAPIClient()
        mock.stubbedPersonResults = [makePerson(id: "p1", name: "Cillian Murphy")]

        let result = await LibrarySearchRanker.rankPersons(
            query: "   ", userId: "u1", api: mock
        )
        #expect(result.isEmpty)
        #expect(mock.searchPersonsCallCount == 0)
    }

    /// A person fetch that throws must not disturb the title results — the row
    /// simply doesn't render. The error state with its Retry button belongs to
    /// the title search alone.
    @Test("a person failure leaves title results untouched")
    func personFailureDoesNotBreakTitles() async throws {
        let mock = MockAPIClient()
        mock.stubbedSearchResults = [makePerson(id: "m1", name: "Oppenheimer")]
        mock.searchPersonsHandler = { _ in throw MockError.genericFailure }

        let titles = await LibrarySearchRanker.rank(
            query: "oppenheimer", userId: "u1",
            includeItemTypes: [.movie], api: mock
        )
        let people = await LibrarySearchRanker.rankPersons(
            query: "oppenheimer", userId: "u1", api: mock
        )

        #expect(titles.items.count == 1)
        #expect(titles.failed == false)
        #expect(people.isEmpty)
    }
}

/// Titles of one score come out of a dictionary: without a total order the
/// same search listed them differently each time (seen on « serie »).
@Suite("LibrarySearchRanker — stable order")
struct LibrarySearchRankerOrderTests {

    private func title(_ id: String, _ name: String, year: Int? = nil) -> BaseItemDto {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = name
        dto.productionYear = year
        dto.type = .series
        return dto
    }

    @Test("equal scores are ordered by name, year, id — whatever the order received")
    func equalScoresAreStable() async throws {
        let titles = (1...9).map { title("n\($0)", "Série \($0)") }
            + [title("b", "Série 5", year: 2020), title("a", "Série 5", year: 2020)]
        let expected = ["n1", "n2", "n3", "n4", "n5", "a", "b", "n6", "n7", "n8", "n9"]
        for order in [titles, titles.reversed(), Array(titles[5...] + titles[..<5])] {
            let mock = MockAPIClient()
            mock.stubbedSearchResults = order
            let result = await LibrarySearchRanker.rank(
                query: "serie", userId: "u1", includeItemTypes: [.series], api: mock
            )
            #expect(result.items.map(\.id) == expected)
        }
    }

    @Test("numbers in a name sort as numbers, and a better score still wins")
    func numericOrderAfterScore() async throws {
        let mock = MockAPIClient()
        mock.stubbedSearchResults = [
            title("10", "Film 10"), title("2b", "Film 02"), title("long", "Un film plus long"), title("exact", "Film"),
        ]
        let result = await LibrarySearchRanker.rank(
            query: "film", userId: "u1", includeItemTypes: [.movie], api: mock
        )
        #expect(result.items.map(\.id) == ["exact", "2b", "10", "long"])
    }
}
