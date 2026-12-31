import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

@Suite("Live channel panel")
struct LiveChannelPanelTests {
    private static let now = Date(timeIntervalSince1970: 10_000)

    private func channel(_ id: String, _ name: String, number: String? = nil, programme: String? = nil,
                         start: Date? = nil, end: Date? = nil, logoTag: String? = nil) -> LiveChannel {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = name
        dto.channelNumber = number
        if let logoTag { dto.imageTags = ["Primary": logoTag] }
        if programme != nil || start != nil || end != nil {
            var program = BaseItemDto()
            program.name = programme
            program.startDate = start
            program.endDate = end
            dto.currentProgram = program
        }
        return LiveChannel(dto: dto)
    }

    // MARK: Row

    @Test func rowCarriesNumberNameProgrammeAndProgress() {
        let ch = channel("c2", "Ciné Premier", number: "2", programme: "Tears of Steel",
                         start: Self.now.addingTimeInterval(-600), end: Self.now.addingTimeInterval(1_800))
        let row = LiveChannelRow(channel: ch, currentId: "c2", now: Self.now)
        #expect(row.number == "2")
        #expect(row.name == "Ciné Premier")
        #expect(row.initials == "CP")
        #expect(row.programme == "Tears of Steel")
        #expect(row.progress == 0.25)
        #expect(row.isCurrent)
        // Spoken without the « · ».
        #expect(row.accessibilityLabel(numberedFormat: "Chaîne %1$@, %2$@") == "Chaîne 2, Ciné Premier, Tears of Steel")
    }

    @Test func rowWithoutGuideHasNoProgrammeNorProgress() {
        let row = LiveChannelRow(channel: channel("c1", "Banc Direct", number: " "), currentId: "c2", now: Self.now)
        #expect(row.number == nil)
        #expect(row.programme == nil)
        #expect(row.progress == nil)
        #expect(!row.isCurrent)
        #expect(row.accessibilityLabel(numberedFormat: "Chaîne %1$@, %2$@") == "Banc Direct")
    }

    @Test func endedProgrammeLeavesTheRow() {
        let ch = channel("c1", "Info", programme: "Journal",
                         start: Self.now.addingTimeInterval(-3_600), end: Self.now.addingTimeInterval(-1))
        let row = LiveChannelRow(channel: ch, currentId: "", now: Self.now)
        #expect(row.programme == nil)
        #expect(row.progress == nil)
    }

    @Test func initials() {
        #expect(LiveChannelRow.initials(of: "Ciné Premier") == "CP")
        #expect(LiveChannelRow.initials(of: "Arte") == "AR")
        #expect(LiveChannelRow.initials(of: "France 2") == "F2")
        #expect(LiveChannelRow.initials(of: "  ") == "")
    }

    /// Recette 16/12 (IPH3-2): a numbered name keeps its WHOLE number — one
    /// digit made « Chaîne 1 », 10 and 100 all « C1 », and « France 2 » /
    /// « France 24 » both « F2 ». Up to 4 digits; a longer number falls back
    /// to the two first letters' rule.
    @Test func initialsKeepTheWholeNumber() {
        #expect(LiveChannelRow.initials(of: "Chaîne 1") == "C1")
        #expect(LiveChannelRow.initials(of: "Chaîne 10") == "C10")
        #expect(LiveChannelRow.initials(of: "Chaîne 100") == "C100")
        #expect(LiveChannelRow.initials(of: "Chaîne 380") == "C380")
        #expect(LiveChannelRow.initials(of: "France 24") == "F24")
        #expect(LiveChannelRow.initials(of: "Chaîne 1000") == "C1000")
        #expect(LiveChannelRow.initials(of: "Chaîne 12345") == "C1")
        #expect(LiveChannelRow.initials(of: "France 3 Paris") == "F3")
    }

    /// Recette 16/12 (IPH3-3): « Toutes les chaînes » sizes its number column
    /// on the list's own numbers — every shape, digits as « 0 », so « 5.1 »
    /// and « 100 » both count — and nothing for a list without numbers.
    @Test func numberColumnShapes() {
        #expect(LiveChannelNumberColumn.shapes(of: ["1", "2", "10", nil, " ", "5.1", "100", "139"])
                == ["0", "00", "0.0", "000"])
        #expect(LiveChannelNumberColumn.shapes(of: [nil, ""]) == [])
    }

    // MARK: Phase

    @Test func phaseNeverBlank() {
        #expect(LiveChannelPanelPhase.phase(channelCount: 0, hasLoaded: false) == .loading)
        #expect(LiveChannelPanelPhase.phase(channelCount: 0, hasLoaded: true) == .empty)
        // The cached list shows while a reload is in flight.
        #expect(LiveChannelPanelPhase.phase(channelCount: 3, hasLoaded: false) == .list)
        #expect(LiveChannelPanelPhase.phase(channelCount: 3, hasLoaded: true) == .list)
    }

    // MARK: Table-mode title

    @Test func deckTitleIsTheNameWithNumberAndProgrammeBeneath() {
        let deck = LiveDeckTitle.compose(channel: channel("c2", "Banc Direct", number: "2"),
                                         programme: "Journal", fallbackTitle: "2 · Banc Direct")
        #expect(deck == LiveDeckTitle(title: "Banc Direct", subtitle: "2 · Journal"))
    }

    @Test func deckTitleNumberAloneOrProgrammeAlone() {
        let numberOnly = LiveDeckTitle.compose(channel: channel("c2", "Banc Direct", number: "2"),
                                               programme: nil, fallbackTitle: "x")
        #expect(numberOnly == LiveDeckTitle(title: "Banc Direct", subtitle: "2"))
        let programmeOnly = LiveDeckTitle.compose(channel: channel("c2", "Banc Direct"),
                                                  programme: "Journal", fallbackTitle: "x")
        #expect(programmeOnly == LiveDeckTitle(title: "Banc Direct", subtitle: "Journal"))
        let neither = LiveDeckTitle.compose(channel: channel("c2", "Banc Direct"), programme: " ", fallbackTitle: "x")
        #expect(neither == LiveDeckTitle(title: "Banc Direct", subtitle: nil))
    }

    @Test func deckTitleFallsBackWhileTheListDoesNotKnowTheChannel() {
        let deck = LiveDeckTitle.compose(channel: nil, programme: nil, fallbackTitle: "2 · Banc Direct")
        #expect(deck == LiveDeckTitle(title: "2 · Banc Direct", subtitle: nil))
    }

    // MARK: Strings

    @Test func stringsAreLocalizedKeys() {
        let strings = LiveChannelPanelStrings { "[\($0)]" }
        #expect(strings.title == "[player.live.channels]")
        #expect(strings.close == "[player.live.channels.close]")
        #expect(strings.loading == "[player.live.channels.loading]")
        #expect(strings.empty == "[player.live.channels.empty]")
        #expect(strings.emptyDetail == "[player.live.channels.empty.detail]")
        #expect(strings.onAir == "[player.live.channels.onAir]")
        #expect(strings.numberedRow == "[player.live.channels.row.a11y]")
    }

    // MARK: Pick

    @Test func pickingTheChannelHeadedToOnlyCloses() {
        let ch = channel("c2", "Banc Ciné", number: "2")
        guard case .closeOnly = LiveChannelPick.decide(ch, headingId: "c2") else {
            Issue.record("expected closeOnly")
            return
        }
    }

    @Test func pickingAnotherChannelZapsToIt() {
        let ch = channel("c2", "Banc Ciné", number: "2")
        guard case .zap(let ref) = LiveChannelPick.decide(ch, headingId: "c1") else {
            Issue.record("expected a zap")
            return
        }
        #expect(ref.id == "c2")
        #expect(ref.title == "2 · Banc Ciné")
    }

    // MARK: Placement (iOS)

    #if os(iOS)
    @Test func placement() {
        let landscape = CGSize(width: 874, height: 402)
        let portrait = CGSize(width: 402, height: 874)
        #expect(LiveChannelPanelPlacement.placement(tabletop: false, regularWidth: false, viewSize: landscape) == .trailing)
        #expect(LiveChannelPanelPlacement.placement(tabletop: false, regularWidth: false, viewSize: portrait) == .bottomSheet)
        #expect(LiveChannelPanelPlacement.placement(tabletop: false, regularWidth: true, viewSize: portrait) == .trailing)
        #expect(LiveChannelPanelPlacement.placement(tabletop: true, regularWidth: false, viewSize: portrait) == .lowerHalf)
    }

    @Test func channelTitleGoesUnderTheClusterInANarrowWindowOnly() {
        #expect(LiveTitlePlacement.stacksBelowCluster(isLive: true, viewWidth: 402))
        #expect(!LiveTitlePlacement.stacksBelowCluster(isLive: true, viewWidth: 874))
        #expect(!LiveTitlePlacement.stacksBelowCluster(isLive: false, viewWidth: 402))
        // Before the first layout: nothing decided yet.
        #expect(!LiveTitlePlacement.stacksBelowCluster(isLive: true, viewWidth: 0))
        // A film goes under it only beside an iPad's window buttons (A35).
        #expect(LiveTitlePlacement.stacksBelowCluster(isLive: false, viewWidth: 375, windowControlsInset: 60))
        #expect(!LiveTitlePlacement.stacksBelowCluster(isLive: false, viewWidth: 800, windowControlsInset: 60))
    }
    #endif
}
