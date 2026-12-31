import SwiftUI
import Testing
@testable import Cinemax

/// A page's placeholder is drawn with the page's own components
/// (`asPlaceholder`): these lock what would make the content move when it
/// replaces the sketch.
@Suite("Page placeholder")
@MainActor
struct PagePlaceholderTests {

    @Test("Home sketches the rows its settings turn on, in the page's order")
    func homeRows() {
        #expect(HomeSkeletonRows.rows(showsResume: true, hasSeasonRow: false, showsNextUp: true) == [.wide, .wide, .poster])
        #expect(HomeSkeletonRows.rows(showsResume: true, hasSeasonRow: true, showsNextUp: true) == [.wide, .season, .wide])
        #expect(HomeSkeletonRows.rows(showsResume: false, hasSeasonRow: false, showsNextUp: false) == [.poster])
        #expect(HomeSkeletonRows.rows(showsResume: false, hasSeasonRow: true, showsNextUp: false) == [.season, .poster])
    }

    @Test("the grid sketches its first page until the server has answered, never instead of « Aucun résultat »")
    func gridFirstPage() {
        typealias Policy = LibraryGridPolicy
        #expect(Policy.awaitsFirstPage(isEmpty: true, isLoading: true, hasLoadedAll: false, hasFailed: false))
        // Drawn once before the page is asked for.
        #expect(Policy.awaitsFirstPage(isEmpty: true, isLoading: false, hasLoadedAll: false, hasFailed: false))
        // A retry after a failure.
        #expect(Policy.awaitsFirstPage(isEmpty: true, isLoading: true, hasLoadedAll: false, hasFailed: true))
        #expect(!Policy.awaitsFirstPage(isEmpty: true, isLoading: false, hasLoadedAll: false, hasFailed: true))
        #expect(!Policy.awaitsFirstPage(isEmpty: true, isLoading: false, hasLoadedAll: true, hasFailed: false))
        #expect(!Policy.awaitsFirstPage(isEmpty: false, isLoading: true, hasLoadedAll: false, hasFailed: false))
    }

    @Test("a card takes the same place as a placeholder", arguments: [false, true])
    func posterCard(tight: Bool) {
        let card = PosterCard(title: "Un titre sur deux lignes, bien trop long pour une seule", imageURL: nil,
                              subtitle: "2026", tightCaption: tight)
        let sample = PosterCard(title: PlaceholderSample.title, imageURL: nil, subtitle: PlaceholderSample.year, tightCaption: tight)
        #expect(height(card) == height(sample.asPlaceholder()))
    }

    @Test("a wide card takes the same place as a placeholder")
    func wideCard() {
        let card = WideCard(title: "Relais", imageURL: nil, progress: 0.4, subtitle: "12 min restantes")
        let sample = WideCard(title: PlaceholderSample.title, imageURL: nil, subtitle: PlaceholderSample.year)
        #expect(height(card) == height(sample.asPlaceholder()))
    }

    @Test("the hero's buttons take the same place as a placeholder")
    func heroButtons() {
        let info = HeroInfoLabel(fontSize: 18).fixedSize()
        #expect(size(info) == size(info.placeholderShape().asPlaceholder()))
    }

    private func height(_ view: some View) -> CGFloat { size(view.frame(width: 160)).height }

    private func size(_ view: some View) -> CGSize {
        let host = UIHostingController(rootView: view
            .environment(ThemeManager())
            .environment(LocalizationManager())
            .environment(\.motionEffectsEnabled, false))
        return host.sizeThatFits(in: CGSize(width: 1000, height: 1000))
    }
}
