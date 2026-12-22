import SwiftUI
import JellyfinAPI

/// A card of « Reprendre » or « À suivre » — what tvOS focus sits on.
struct HomeCardFocus: Hashable, Sendable {
    enum Rail: Hashable, Sendable { case resume, nextUp }

    let rail: Rail
    let itemId: String
}

/// The rails' `ForEach` identities: the same episode can sit in both, and a
/// `scrollTo` must name one card of the page.
extension BaseItemDto {
    var resumeCard: HomeCardFocus? { id.map { HomeCardFocus(rail: .resume, itemId: $0) } }
    var nextUpCard: HomeCardFocus? { id.map { HomeCardFocus(rail: .nextUp, itemId: $0) } }
}

/// The two rails as drawn, reduced to what the focus decision reads.
struct HomeCardRails: Equatable, Sendable {
    struct Card: Equatable, Sendable {
        let id: String
        let seriesId: String?
    }

    var resume: [Card]
    var nextUp: [Card]

    init(resume: [Card], nextUp: [Card]) {
        self.resume = resume
        self.nextUp = nextUp
    }

    init(resume: [BaseItemDto], nextUp: [BaseItemDto]) {
        self.init(resume: Self.cards(resume), nextUp: Self.cards(nextUp))
    }

    func cards(in rail: HomeCardFocus.Rail) -> [Card] {
        rail == .resume ? resume : nextUp
    }

    /// An item without an id draws no card.
    private static func cards(_ items: [BaseItemDto]) -> [Card] {
        items.compactMap { item in item.id.map { Card(id: $0, seriesId: item.seriesID) } }
    }
}

/// Where the focus goes when its card leaves the rail — an episode played to
/// its end, « Marquer comme vu », « Retirer ». Pure.
enum HomeCardFocusPolicy {
    enum Destination: Equatable, Sendable {
        case card(HomeCardFocus)
        /// Both rails are empty: the hero's main button.
        case hero
    }

    /// `nil`: the card is still there (or never was) — the focus is left alone.
    ///
    /// Else, in order: the same series in that rail (the next episode, wherever
    /// the server put it: a series just watched moves to the front), the card
    /// that followed, the one before, the other rail's first card, the hero.
    static func destination(
        leaving card: HomeCardFocus, from old: HomeCardRails, to new: HomeCardRails
    ) -> Destination? {
        let before = old.cards(in: card.rail)
        let after = new.cards(in: card.rail)
        guard let index = before.firstIndex(where: { $0.id == card.itemId }),
              !after.contains(where: { $0.id == card.itemId }) else { return nil }

        let seriesId = before[index].seriesId
        let stays: (HomeCardRails.Card) -> Bool = { old in after.contains { $0.id == old.id } }
        let successor = after.first { seriesId != nil && $0.seriesId == seriesId }
            ?? before[(index + 1)...].first(where: stays)
            ?? before[..<index].last(where: stays)
            ?? after.first
        if let successor { return .card(HomeCardFocus(rail: card.rail, itemId: successor.id)) }

        let other: HomeCardFocus.Rail = card.rail == .resume ? .nextUp : .resume
        return new.cards(in: other).first.map { .card(HomeCardFocus(rail: other, itemId: $0.id)) } ?? .hero
    }
}

#if os(tvOS)
/// Keeps the focus on Home's two playback rails when the card under it goes.
///
/// UIKit has no successor for a focused card that is removed: coming back from
/// the player it focused the card that no longer exists (« À suivre »: nothing
/// highlighted, OK dead) or jumped to the hero (« Reprendre »: the next OK
/// started another title) — 2026-12-22.
///
/// The refresh usually lands while the player, or the card's menu, is still
/// closing over Home: nothing of the page has the focus yet, so the move waits
/// for it to come back. A slow server answers later, the focus on the card:
/// the move is made at once.
struct HomeCardFocusKeeper: ViewModifier {
    let rails: HomeCardRails
    let scroll: ScrollViewProxy
    let focusedCard: FocusState<HomeCardFocus?>.Binding
    let heroFocused: FocusState<Bool>.Binding

    /// The card the focus is on, or will come back to once what is presented
    /// over Home closes. Released as soon as the user goes anywhere else.
    @State private var heldCard: HomeCardFocus?
    /// Decided under a presentation, made when the focus comes back.
    @State private var pending: HomeCardFocusPolicy.Destination?

    func body(content: Content) -> some View {
        content
            .onChange(of: focusedCard.wrappedValue) { _, card in
                // nil alone says nothing: a player over Home leaves it too.
                if let card { heldCard = card }
            }
            .onChange(of: rails) { old, new in follow(from: old, to: new) }
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
                let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
                // A card's menu is no presented controller of its items' chain,
                // but it does count as a presentation over the window.
                guard context?.nextFocusedItem != nil, !PlayerPresentation.isPresentingOverMainWindow else { return }
                focusIsOnThePage()
            }
    }

    private func follow(from old: HomeCardRails, to new: HomeCardRails) {
        guard let card = heldCard,
              let destination = HomeCardFocusPolicy.destination(leaving: card, from: old, to: new) else { return }
        if case .card(let next) = destination {
            // A second change under the same player starts from this one.
            heldCard = next
            // A card scrolled off its row does not exist: nothing to focus.
            scroll.scrollTo(Optional(next))
        } else {
            heldCard = nil
        }
        if focusedCard.wrappedValue == nil {
            pending = destination
        } else {
            Task { @MainActor in move(to: destination) }
        }
    }

    private func focusIsOnThePage() {
        if let pending {
            self.pending = nil
            move(to: pending)
        } else if heldCard != nil {
            // Next turn: `focusedCard` has not settled for this update yet.
            Task { @MainActor in
                guard focusedCard.wrappedValue == nil else { return }
                heldCard = nil
                pending = nil
            }
        }
    }

    private func move(to destination: HomeCardFocusPolicy.Destination) {
        switch destination {
        case .card(let card): focusedCard.wrappedValue = card
        case .hero: heroFocused.wrappedValue = true
        }
    }
}
#endif
