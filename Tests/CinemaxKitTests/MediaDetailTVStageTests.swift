import Foundation
import JellyfinAPI
import SwiftUI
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

    @Test("a logo stays where it reads under the stage's shade, else the title is written")
    func logo() {
        let page = SIMD3<Double>(repeating: 0.055)
        func keeps(_ luminance: Double, under: Double, isLight: Bool, hasBackdrop: Bool = true) -> Bool {
            MediaDetailStageLogo.keeps(
                TitleLogoMeasure(mark: .init(mean: luminance, dark: luminance, light: luminance), width: 500),
                underLogo: SIMD3(repeating: under), isLight: isLight, hasBackdrop: hasBackdrop, surface: page)
        }
        // On a picture the text's side is shaded in both modes: white stays,
        // navy goes.
        for isLight in [false, true] {
            #expect(keeps(0.9, under: 0.3, isLight: isLight))
            #expect(!keeps(0.01, under: 0.1, isLight: isLight))
        }
        // White on a very bright picture reads no worse than the white title.
        #expect(keeps(0.9, under: 1, isLight: true))
        // Without a picture the light page is bare: the other way round.
        #expect(keeps(0.01, under: 0.95, isLight: true, hasBackdrop: false))
        #expect(!keeps(0.9, under: 0.95, isLight: true, hasBackdrop: false))
    }

    @Test("the title shrinks before the synopsis loses a line, which never goes entirely")
    func fitOrder() {
        let all = MediaDetailStageFit.candidates
        #expect(all.first == MediaDetailStageFit(titleScale: 1, overviewLines: 2, titleLineLimit: nil))
        #expect(all.map(\.titleScale) == all.map(\.titleScale).sorted(by: >))
        #expect(all.allSatisfy { $0.overviewLines >= 1 })
        #expect(all.filter { $0.titleLineLimit != nil } == [all.last])
    }

    /// Recipe 2026-12-31, A26: no step fitted, and the title was cut on one line.
    @MainActor
    @Test("a long title in the season's wide capitals takes two lines at the last step, 130 % text")
    func longSeasonalTitle() throws {
        let face = try #require(SeasonalThemeCatalogue.theme(id: "christmas")?.titleFont)
        let last = try #require(MediaDetailStageFit.candidates.last { $0.titleLineLimit == nil })
        let size = 60 * 1.4 * 1.3 * last.titleScale
        let font = try #require(UIFont(name: face.postScriptName, size: size * face.sizeScale))
        let box = ("LE SEIGNEUR DES ANNEAUX : LES ANNEAUX DE POUVOIR" as NSString).boundingRect(
            with: CGSize(width: CinemaTVLayout.homeHeroTextMaxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: font, .kern: size * (face.tracking ?? 0)], context: nil)
        #expect((box.height / font.lineHeight).rounded() == 2)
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

    @Test("a card's title carries its number when it has one")
    func cardTitle() {
        #expect(MediaDetailEpisodeTVCard.title(number: 3, name: "Sintel") == "3. Sintel")
        #expect(MediaDetailEpisodeTVCard.title(number: nil, name: "Bonus") == "Bonus")
        #expect(MediaDetailEpisodeTVCard.title(number: 3, name: nil) == "3.")
    }
}
#endif

/// Both platforms: a card opens where its bar says the episode was left.
@MainActor
@Suite("Fiche episode cards")
struct MediaDetailEpisodeCardTests {
    @Test("the row opens on the requested episode, else the next to watch, else the first")
    func openingEpisode() {
        let ids = ["a", "b", "c"]
        #expect(MediaDetailOpeningEpisode.id(in: ids, requested: "c", nextUp: "b") == "c")
        #expect(MediaDetailOpeningEpisode.id(in: ids, requested: nil, nextUp: "b") == "b")
        // Both belong to another season: the one on screen opens on its first.
        #expect(MediaDetailOpeningEpisode.id(in: ids, requested: "x", nextUp: "y") == "a")
        #expect(MediaDetailOpeningEpisode.id(in: [], requested: "x", nextUp: nil) == nil)
    }

    private func episode(position: Int?) -> BaseItemDto {
        var episode = BaseItemDto()
        episode.id = "e1"
        episode.runTimeTicks = 600 * 10_000_000
        episode.userData = position.map { UserItemDataDto(itemID: "e1", key: "e1", playbackPositionTicks: $0 * 10_000_000) }
        return episode
    }

    @Test("the start is the position the bar draws")
    func resumes() {
        let resume = MediaDetailEpisodeResume(episode(position: 240))
        #expect(resume.startSeconds == 240)
        #expect(resume.progress == 0.4)
    }

    @Test("never started, or put back to 0: from the beginning, no bar")
    func startsOver() {
        for position in [nil, 0] {
            let resume = MediaDetailEpisodeResume(episode(position: position))
            #expect(resume.startSeconds == nil)
            #expect(resume.progress == nil)
        }
    }

    @Test("a position moved by a playback redraws the card, so the next press starts from it")
    func refreshes() {
        #expect(card(position: 240) == card(position: 240))
        #expect(card(position: 240) != card(position: 300))
        #expect(card(position: 240) != card(position: 0))
    }

    @Test("« Masquer les spoilers », and a synopsis revealed, redraw the card")
    func spoilersRefresh() {
        let hidden = EpisodeSpoilers(hidesPhoto: true, hidesSynopsis: true)
        #expect(card(position: 0) != card(position: 0, spoilers: hidden))
        #expect(card(position: 0, spoilers: hidden) != card(position: 0, spoilers: EpisodeSpoilers(hidesPhoto: true, hidesSynopsis: false)))
    }

    private let marks = CardEpisodeMarks(setWatched: { _ in }, markUpToHere: nil, searchSubtitles: { nil })

    #if os(tvOS)
    private func card(position: Int, spoilers: EpisodeSpoilers = .none) -> MediaDetailEpisodeTVCard {
        MediaDetailEpisodeTVCard(
            episode: episode(position: position), epPrev: nil, epNext: nil, epNavigator: nil, navigationRevision: 0,
            spoilers: spoilers, marks: marks, onSelectOverview: { _ in }, onRevealSynopsis: { _ in },
            focus: FocusState<String?>().projectedValue)
    }
    #else
    private func card(position: Int, spoilers: EpisodeSpoilers = .none) -> MediaDetailEpisodeCard {
        MediaDetailEpisodeCard(
            episode: episode(position: position), epPrev: nil, epNext: nil, epNavigator: nil, navigationRevision: 0,
            episodeTitleFontSize: 15, spoilers: spoilers, marks: marks,
            onSelectOverview: { _ in }, onRevealSynopsis: { _ in }, onToggleWatched: { _ in })
    }
    #endif
}

#if os(iOS)
/// The iPad's fiche (owner's choice « A · Plein écran », 2026-12-29).
@MainActor
@Suite("Fiche iPad stage")
struct MediaDetailPadStageTests {
    private static let landscape = CGSize(width: 1210, height: 834)
    private static let portrait = CGSize(width: 834, height: 1210)

    @Test("the full-screen fiche needs a regular width of 700 pt and 600 pt of height", arguments: [
        (true, CGSize(width: 1210, height: 834), true),
        (true, CGSize(width: 930, height: 834), true), // sidebar open
        (true, CGSize(width: 753, height: 834), true),
        (true, CGSize(width: 669, height: 951), false), // iPhone Duo open, portrait
        (true, CGSize(width: 951, height: 669), true),
        (true, CGSize(width: 956, height: 440), false), // a large iPhone in landscape
        (false, CGSize(width: 1210, height: 834), false),
        (true, .zero, true), // not measured yet: the size class alone
        (false, .zero, false)
    ])
    func usesStage(isRegularWidth: Bool, viewport: CGSize, expected: Bool) {
        #expect(MediaDetailPadLayout.usesStage(isRegularWidth: isRegularWidth, viewport: viewport) == expected)
    }

    @Test("the picture has the mockup's height on an 11-inch, a share of a shorter window")
    func pictureHeight() {
        func height(_ size: CGSize, isSeries: Bool = false) -> CGFloat {
            MediaDetailPadLayout.pictureHeight(viewport: size, isSeries: isSeries)
        }
        #expect(height(Self.landscape) == 640)
        #expect(height(Self.landscape, isSeries: true) == 600)
        #expect(height(Self.portrait) == 780)
        #expect(height(CGSize(width: 1376, height: 1032)) == 640)
        #expect(abs(height(CGSize(width: 1000, height: 600)) - 462) < 0.001)
    }

    @Test("a picture always carries light text; a light page without one keeps its own")
    func tone() {
        #expect(MediaDetailPadLayout.isTextOnDark(isLight: true, hasBackdrop: true))
        #expect(MediaDetailPadLayout.isTextOnDark(isLight: false, hasBackdrop: false))
        #expect(!MediaDetailPadLayout.isTextOnDark(isLight: true, hasBackdrop: false))
    }

    @Test("the button names the episode it opens")
    func episodeCode() {
        #expect(MediaDetailPadLayout.episodeCode(season: 1, episode: 2) == "S1:E2")
        #expect(MediaDetailPadLayout.episodeCode(season: nil, episode: 2) == nil)
    }

    @Test("the logo is judged on the picture under it, whichever way that is cropped")
    func logoSample() throws {
        let image = CGSize(width: 1920, height: 1080)
        // Cropped from the bottom: the full width shows.
        let wide = try #require(MediaDetailPadLogo.sampleRect(
            imageSize: image, box: CGSize(width: 1210, height: 640), width: 400))
        #expect(abs(wide.minX - 32 / 1210) < 0.001)
        // Cropped from the sides: the text starts well inside the image.
        let tall = try #require(MediaDetailPadLogo.sampleRect(
            imageSize: image, box: CGSize(width: 834, height: 780), width: 400))
        #expect(tall.minX > 0.2)
        #expect(MediaDetailPadLogo.sampleRect(imageSize: image, box: .zero, width: 400) == nil)
    }

    @Test("turning the iPad asks for the picture at another size: same verdict")
    func logoVerdictSurvivesRotation() {
        func key(_ item: String, width: Int, isLight: Bool = false) -> MediaDetailPadLogo.Key {
            .init(logoURL: URL(string: "http://host/Items/\(item)/Images/Logo"),
                  backdropURL: URL(string: "http://host/Items/\(item)/Images/Backdrop?maxWidth=\(width)"),
                  isLight: isLight)
        }
        #expect(key("a", width: 1668) == key("a", width: 1920))
        #expect(key("a", width: 1920) != key("b", width: 1920))
        #expect(key("a", width: 1920) != key("a", width: 1920, isLight: true))
    }

    @Test("a logo stays where it reads, else the title is written")
    func logoLegibility() {
        func keeps(_ luminance: Double, under: Double?, onDark: Bool = true) -> Bool {
            MediaDetailPadLogo.keeps(
                .init(mean: luminance, dark: luminance, light: luminance),
                underLogo: under.map { SIMD3(repeating: $0) }, onDark: onDark)
        }
        #expect(keeps(0.9, under: 0.3))
        #expect(keeps(0.9, under: nil))
        #expect(!keeps(0.01, under: 0.1))
        // The bare light page: the other way round.
        #expect(keeps(0.01, under: nil, onDark: false))
        #expect(!keeps(0.9, under: nil, onDark: false))
    }

    /// The clamp is a minimum: what stands on the picture is never cut.
    @Test("the stage grows with its text")
    func grows() async throws {
        #expect(try await stageHeight(contentHeight: 200) == 500)
        #expect(try await stageHeight(contentHeight: 900) == 900 + CinemaSpacing.spacing4 + MediaDetailPadLayout.bottomPadding)
    }

    @MainActor
    private final class Measure { var height: CGFloat = 0 }

    private func stageHeight(contentHeight: CGFloat) async throws -> CGFloat {
        let measure = Measure()
        let root = ScrollView {
            MediaDetailPadStage(
                backdropURL: nil, logoURL: nil, isSeries: true, topInset: 100, viewport: Self.landscape
            ) { _ in
                Color.clear.frame(height: contentHeight)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure.height = $0 }
        }
        .environment(ThemeManager())
        .environment(LocalizationManager())
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.landscape)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        #expect(await eventually { measure.height > 0 })
        return measure.height
    }
}
#endif
