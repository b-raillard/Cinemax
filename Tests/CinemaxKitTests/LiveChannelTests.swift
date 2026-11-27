import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

@Suite("Live channels")
struct LiveChannelTests {
    private func channel(_ id: String, _ name: String = "", number: String? = nil) -> LiveChannel {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = name.isEmpty ? id : name
        dto.channelNumber = number
        return LiveChannel(dto: dto)
    }

    @Test func mapsDto() {
        let start = Date(timeIntervalSince1970: 1_000)
        let end = Date(timeIntervalSince1970: 2_000)
        var program = BaseItemDto()
        program.name = "Journal"
        program.startDate = start
        program.endDate = end
        var dto = BaseItemDto()
        dto.id = "c1"
        dto.name = "Banc Direct"
        dto.channelNumber = "12"
        dto.imageTags = ["Primary": "tag1"]
        var userData = UserItemDataDto(key: "c1")
        userData.isFavorite = true
        dto.userData = userData
        dto.currentProgram = program
        let mapped = LiveChannel(dto: dto)
        #expect(mapped.id == "c1")
        #expect(mapped.name == "Banc Direct")
        #expect(mapped.number == "12")
        #expect(mapped.logoTag == "tag1")
        #expect(mapped.isFavorite)
        #expect(mapped.programTitle == "Journal")
        #expect(mapped.programStart == start)
        #expect(mapped.programEnd == end)
    }

    @Test func mapsChannelWithoutGuide() {
        let mapped = channel("c1", "Banc Direct")
        #expect(mapped.programTitle == nil)
        #expect(mapped.programStart == nil)
        #expect(mapped.programEnd == nil)
        #expect(!mapped.isFavorite)
    }

    @Test func navigatorWraps() throws {
        let channels = [channel("a"), channel("b"), channel("c")]
        let built = LiveChannelNavigation.build(for: "c", in: channels)
        #expect(built.previous?.id == "b")
        #expect(built.next?.id == "a")
        let around = try #require(built.navigator?("a"))
        #expect(around.0?.id == "c")
        #expect(around.1?.id == "b")
    }

    @Test func singleChannelHasNoNeighbours() {
        let built = LiveChannelNavigation.build(for: "a", in: [channel("a")])
        #expect(built.previous == nil)
        #expect(built.next == nil)
        #expect(built.navigator != nil)
    }

    @Test func unknownChannel() {
        let built = LiveChannelNavigation.build(for: "zzz", in: [channel("a")])
        #expect(built.previous == nil)
        #expect(built.next == nil)
        #expect(built.navigator == nil)
    }

    /// Where n quick presses land: each one starts from the channel the
    /// player is HEADING to (the previous press's target), not from the one
    /// still on screen — `zapTarget` folded over the presses.
    private func landing(after presses: [Bool], from start: String, in channels: [LiveChannel]) throws -> String {
        let navigator = try #require(LiveChannelNavigation.build(for: start, in: channels).navigator)
        return presses.reduce(start) { heading, forward in
            LiveChannelNavigation.zapTarget(from: heading, forward: forward, navigator: navigator)?.id ?? heading
        }
    }

    @Test func rapidPressesAdvanceFromTheHeadingChannel() throws {
        let five = ["a", "b", "c", "d", "e"].map { channel($0) }
        // Five « next » in a row end on the fifth channel after « a », wrapping.
        #expect(try landing(after: Array(repeating: true, count: 5), from: "a", in: five) == "a")
        #expect(try landing(after: Array(repeating: true, count: 4), from: "a", in: five) == "e")
        #expect(try landing(after: Array(repeating: true, count: 7), from: "c", in: five) == "e")
        #expect(try landing(after: [false, false], from: "a", in: five) == "d")
        #expect(try landing(after: [true, true, false], from: "a", in: five) == "b")
        // The bench: two channels, three quick « next » end on the other one.
        let two = [channel("1"), channel("2")]
        #expect(try landing(after: [true, true, true], from: "1", in: two) == "2")
        #expect(try landing(after: [true, true], from: "1", in: two) == "1")
        // A lone channel has nowhere to go.
        let one = try #require(LiveChannelNavigation.build(for: "a", in: [channel("a")]).navigator)
        #expect(LiveChannelNavigation.zapTarget(from: "a", forward: true, navigator: one) == nil)
        #expect(LiveChannelNavigation.zapTarget(from: "a", forward: false, navigator: one) == nil)
    }

    @Test func titleWithAndWithoutNumber() {
        #expect(LiveChannelNavigation.title(for: channel("c1", "Banc Direct", number: "12")) == "12 · Banc Direct")
        #expect(LiveChannelNavigation.title(for: channel("c1", "Banc Direct")) == "Banc Direct")
    }
}
