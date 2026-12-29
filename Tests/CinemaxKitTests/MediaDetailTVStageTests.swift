import Foundation
import Testing
@testable import Cinemax

#if os(tvOS)
/// The Apple TV's fiche (owner's choice « A », 2026-12-28): picture, actions
/// and first row on one screen.
@Suite("tvOS fiche stage")
struct MediaDetailTVStageTests {
    @Test("the stage's foot stands at the same place on screen, whatever the top inset")
    func footIgnoresInset() {
        for inset: CGFloat in [0, 60, 157] {
            #expect(MediaDetailStageGeometry.height(textScale: 1, topInset: inset) + inset == 664)
        }
    }

    @Test("the picture starts at the screen's top edge and ends on the stage's foot")
    func pictureEdges() {
        for inset: CGFloat in [0, 60, 157] {
            // The frame hangs `tabBarInset` above its origin, itself under the inset.
            let top = inset - CinemaTVLayout.tabBarInset + MediaDetailStageGeometry.backdropOffset(topInset: inset)
            #expect(top == 0)
        }
        for scale: CGFloat in [0.8, 1, 1.3, 1.4] {
            let light = HomeHeroGeometry.lightHeight(heroHeight: MediaDetailStageGeometry.backdropHeroHeight(textScale: scale))
            #expect(light == MediaDetailStageGeometry.foot(textScale: scale))
        }
    }

    @Test("larger text lifts the foot by what the first row gained; smaller text moves nothing")
    func textScale() {
        #expect(MediaDetailStageGeometry.foot(textScale: 0.8) == 664)
        #expect(abs(MediaDetailStageGeometry.foot(textScale: 1.3) - (664 - 0.3 * 112)) < 0.001)
    }

    @Test("text on a picture is always white; a light page without one keeps its own")
    func tone() {
        #expect(MediaDetailStageGeometry.tone(isLight: true, hasBackdrop: true) == .onDark)
        #expect(MediaDetailStageGeometry.tone(isLight: false, hasBackdrop: true) == .onDark)
        #expect(MediaDetailStageGeometry.tone(isLight: false, hasBackdrop: false) == .onDark)
        #expect(MediaDetailStageGeometry.tone(isLight: true, hasBackdrop: false) == .standard)
    }

    @Test("the title shrinks before the synopsis loses a line, which never goes entirely")
    func fitOrder() {
        let all = MediaDetailStageFit.candidates
        #expect(all.first == MediaDetailStageFit(titleScale: 1, overviewLines: 2, titleLineLimit: nil))
        #expect(all.map(\.titleScale) == all.map(\.titleScale).sorted(by: >))
        #expect(all.allSatisfy { $0.overviewLines >= 1 })
        #expect(all.filter { $0.titleLineLimit != nil } == [all.last])
    }

    @MainActor
    @Test("only a synopsis that is cut becomes a control")
    func synopsis() {
        let short = "Un lapin se venge."
        let long = String(repeating: "Un long synopsis de plusieurs phrases. ", count: 12)
        #expect(!MediaDetailSynopsisFit.overflows(short, fontSize: 25, width: 860, lines: 2))
        #expect(!MediaDetailSynopsisFit.overflows(short, fontSize: 25, width: 860, lines: 1))
        #expect(MediaDetailSynopsisFit.overflows(long, fontSize: 25, width: 860, lines: 2))
        #expect(MediaDetailSynopsisFit.overflows("Un.\nDeux.\nTrois.", fontSize: 25, width: 860, lines: 2))
    }

    @Test("the row opens on the requested episode, else the next to watch, else the first")
    func openingEpisode() {
        let ids = ["a", "b", "c"]
        #expect(MediaDetailOpeningEpisode.id(in: ids, requested: "c", nextUp: "b") == "c")
        #expect(MediaDetailOpeningEpisode.id(in: ids, requested: nil, nextUp: "b") == "b")
        // Both belong to another season: the one on screen opens on its first.
        #expect(MediaDetailOpeningEpisode.id(in: ids, requested: "x", nextUp: "y") == "a")
        #expect(MediaDetailOpeningEpisode.id(in: [], requested: "x", nextUp: nil) == nil)
    }

    @Test("a card's title carries its number when it has one")
    func cardTitle() {
        #expect(MediaDetailEpisodeTVCard.title(number: 3, name: "Sintel") == "3. Sintel")
        #expect(MediaDetailEpisodeTVCard.title(number: nil, name: "Bonus") == "Bonus")
        #expect(MediaDetailEpisodeTVCard.title(number: 3, name: nil) == "3.")
    }
}
#endif
