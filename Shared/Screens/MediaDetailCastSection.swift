import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - Cast Section

/// Horizontal carousel of cast members below the action buttons. Equatable so
/// season / episode mutations on the parent view model don't re-evaluate this
/// row when the people array hasn't actually changed.
struct MediaDetailCastSection: View, Equatable {
    let people: [BaseItemPerson]
    #if os(tvOS)
    /// Bound to the FIRST card, so the fiche's `defaultFocus` lands there when
    /// Down leaves the action row — tvOS otherwise picks a card with a photo,
    /// which stands a little taller.
    var firstCardFocus: FocusState<Bool>.Binding?
    #endif

    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // SwiftUI's view diffing runs on the main actor; `assumeIsolated`
        // unblocks reading the main-actor-isolated stored properties (the
        // people array's element type isn't `Sendable`, so straight access
        // from a `nonisolated` context warns).
        MainActor.assumeIsolated {
            guard lhs.people.count == rhs.people.count else { return false }
            for (a, b) in zip(lhs.people, rhs.people) {
                if a.id != b.id || a.name != b.name || a.role != b.role { return false }
            }
            return true
        }
    }

    /// One card per person, at most 20. Jellyfin lists a person once per
    /// credit, so two roles (or directing and acting) gave the same id twice —
    /// `ForEach` then drew one view for both: a hole in the row and a role
    /// that changed between launches (recette 2026-10-26). The first credit
    /// keeps its place; an acting credit wins over another kind, and an
    /// actor's distinct roles are joined. A credit with no id has no fiche to
    /// open and no stable identity: dropped.
    nonisolated static func cards(from people: [BaseItemPerson]) -> [BaseItemPerson] {
        var cards: [BaseItemPerson] = []
        var index: [String: Int] = [:]
        for person in people {
            guard let id = person.id, !id.isEmpty else { continue }
            guard let at = index[id] else {
                index[id] = cards.count
                cards.append(person)
                continue
            }
            var card = cards[at]
            if card.type != .actor, person.type == .actor {
                card.role = person.role
                card.type = .actor
            } else if card.type == .actor, person.type == .actor,
                      let role = person.role, !role.isEmpty {
                let roles = (card.role ?? "").components(separatedBy: " / ").filter { !$0.isEmpty }
                if !roles.contains(role) { card.role = (roles + [role]).joined(separator: " / ") }
            }
            cards[at] = card
        }
        return Array(cards.prefix(20))
    }

    var body: some View {
        let cards = Self.cards(from: people)
        ContentRow(
            title: loc.localized("detail.castCrew"),
            data: cards,
            id: \.id
        ) { person in
            // Plain `NavigationLink` (not `navigationDestination(item:)`) —
            // ContentRow's lazy stack silently ignores the modifier form.
            NavigationLink {
                if let id = person.id {
                    PersonDetailScreen(personId: id, personName: person.name ?? "")
                }
            } label: {
                CastCircle(
                    name: person.name ?? "",
                    role: person.role,
                    imageURL: person.id.map {
                        appState.imageBuilder.imageURL(itemId: $0, imageType: .primary, maxWidth: 200, tag: person.primaryImageTag)
                    }
                )
            }
            .opensOnServer()
            #if os(tvOS)
            .buttonStyle(CinemaTVCardButtonStyle())
            .modifier(FirstCardFocus(binding: person.id == cards.first?.id ? firstCardFocus : nil))
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel([person.name, person.role].compactMap { $0 }.joined(separator: ", "))
        }
        .edgeRecede(false)
    }
}

#if os(tvOS)
/// `.focused` only when a binding is given — the first card of the row, the
/// fiche's « Lecture ».
struct FirstCardFocus: ViewModifier {
    let binding: FocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding)
        } else {
            content
        }
    }
}
#endif
