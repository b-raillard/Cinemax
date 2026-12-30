import SwiftUI

/// « The player is on its way », drawn on the card it was asked from: the
/// picture dimmed under a spinner. tvOS only — the remote's Play/Pause opens
/// the player from the card itself, and on a slow server nothing showed until
/// it was there. WHEN it shows is `CardActionPresenter.opening`'s to say; every
/// modifier here is inert on iOS.
extension View {
    /// Draws the veil over a card's PICTURE while the card is marked opening
    /// (`cardOpeningHost`). Goes on the picture alone, never the text under it.
    func cardOpeningVeil(cornerRadius: CGFloat = CinemaRadius.large) -> some View {
        #if os(tvOS)
        modifier(CardOpeningVeil(cornerRadius: cornerRadius))
        #else
        self
        #endif
    }

    /// The same for a picture that is none of the app's cards: `card` is the key
    /// given to `CardActionPresenter.startFromRemote`. Around a `PosterCard`, a
    /// `WideCard` or a `LibraryPosterCard`, which draw the veil themselves,
    /// `cardOpeningHost` alone.
    func cardOpeningVeil(for card: some Hashable, cornerRadius: CGFloat = CinemaRadius.large) -> some View {
        cardOpeningVeil(cornerRadius: cornerRadius).cardOpeningHost(card)
    }

    /// Marks the pictures inside as opening while `card`'s player is on its
    /// way, and says so to VoiceOver.
    func cardOpeningHost(_ card: some Hashable) -> some View {
        #if os(tvOS)
        modifier(CardOpeningHost(card: AnyHashable(card)))
        #else
        self
        #endif
    }
}

#if os(tvOS)
import UIKit

private struct CardIsOpeningKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var cardIsOpening: Bool {
        get { self[CardIsOpeningKey.self] }
        set { self[CardIsOpeningKey.self] = newValue }
    }
}

private struct CardOpeningVeil: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.cardIsOpening) private var isOpening
    @Environment(\.motionEffectsEnabled) private var motionEnabled

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                if isOpening {
                    // Black and white in both themes: it covers a picture.
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(.black.opacity(0.55))
                    LoadingStateView(tint: .white, isPage: false)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(motionEnabled ? .easeInOut(duration: 0.2) : nil, value: isOpening)
        }
    }
}

/// Reads the presenter in a modifier of its own, so that a card's menu — a hot
/// path, built for every card of a grid — is not evaluated again for it.
private struct CardOpeningHost: ViewModifier {
    let card: AnyHashable
    // Optional, as in `MediaCardContextMenu`: a modal host may inject neither.
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?
    @Environment(VideoPlayerCoordinator.self) private var coordinator: VideoPlayerCoordinator?
    @Environment(LocalizationManager.self) private var loc: LocalizationManager?

    private var isOpening: Bool {
        guard let cardActions, let coordinator else { return false }
        return cardActions.isOpening(card, player: coordinator)
    }

    func body(content: Content) -> some View {
        let isOpening = isOpening
        content
            .environment(\.cardIsOpening, isOpening)
            // Announced, not an accessibility value: the card's own (its
            // progress, « Vu ») is set outside and would replace it.
            .onChange(of: isOpening) { _, isOpening in
                guard isOpening, let loc else { return }
                UIAccessibility.post(notification: .announcement, argument: loc.localized("card.openingPlayer"))
            }
    }
}
#endif
