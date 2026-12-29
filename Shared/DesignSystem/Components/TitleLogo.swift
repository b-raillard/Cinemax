import SwiftUI
import UIKit
import JellyfinAPI
import CinemaxKit
import Nuke

/// The artwork that writes a work's title: its own logo, or its SERIES' for an
/// episode, which has none.
struct TitleLogo: Equatable, Sendable {
    let itemId: String
    let tag: String

    /// The width the fiche asks for, so both draw the same cached file.
    nonisolated static let pixelWidth = 700

    func url(_ builder: ImageURLBuilder) -> URL? {
        builder.imageURL(itemId: itemId, imageType: .logo, maxWidth: Self.pixelWidth, tag: tag)
    }
}

extension BaseItemDto {
    /// `nil` = the server holds none (or the query did not ask for the tag):
    /// the text title, the ordinary case.
    var titleLogo: TitleLogo? {
        if type == .episode {
            guard let parent = parentLogoItemID, let tag = parentLogoImageTag, !tag.isEmpty else { return nil }
            return TitleLogo(itemId: parent, tag: tag)
        }
        guard hasLogoImage, let id, let tag = logoImageTagValue else { return nil }
        return TitleLogo(itemId: id, tag: tag)
    }
}

/// Where a title logo stands. Held by the hero, above whatever lays the title
/// out, so that every layout tried measures the same thing.
struct TitleLogoState {
    enum Phase {
        /// No logo: the text title.
        case none
        /// The logo's place is kept, empty — never the text first.
        case loading
        case loaded(UIImage)
        /// The text title takes over.
        case failed

        /// Whether the title takes the logo's box, rather than text.
        var takesLogoBox: Bool {
            switch self {
            case .loading, .loaded: true
            case .none, .failed: false
            }
        }

        var image: UIImage? {
            if case .loaded(let image) = self { image } else { nil }
        }
    }

    private var url: URL?
    private var outcome: Phase?

    /// Read from `body`: an image already in memory is there on the first
    /// frame, a hero rebuilt on scrolling back up never blinks.
    @MainActor
    func phase(for url: URL?) -> Phase {
        guard let url else { return .none }
        if self.url == url, let outcome { return outcome }
        return ImagePipeline.shared.cache[url].map { .loaded($0.image) } ?? .loading
    }

    mutating func settle(_ url: URL, _ image: UIImage?) {
        self.url = url
        outcome = image.map { .loaded($0) } ?? .failed
    }
}

/// Loads the logo into `state`; asked again on the next appearance when it
/// failed.
private struct TitleLogoLoading: ViewModifier {
    let url: URL?
    @Binding var state: TitleLogoState
    @Environment(\.motionEffectsEnabled) private var motionEnabled

    func body(content: Content) -> some View {
        content.task(id: url) {
            guard let url else { return }
            if let cached = state.phase(for: url).image {
                // Kept: the memory cache may drop it while it is on screen.
                state.settle(url, cached)
                return
            }
            let image = try? await ImagePipeline.shared.image(for: url)
            guard !Task.isCancelled else { return }
            withAnimation(CinemaMotion.gated(CinemaMotion.imageFade, enabled: motionEnabled)) {
                state.settle(url, image)
            }
        }
    }
}

extension View {
    func loadsTitleLogo(_ url: URL?, into state: Binding<TitleLogoState>) -> some View {
        modifier(TitleLogoLoading(url: url, state: state))
    }
}

/// The logo in its box: led by the HEIGHT — widths vary enormously from one
/// title to the next — with a width ceiling, as on the fiche. The box is the
/// same empty, so nothing around it moves when the image lands. Drawn as it
/// is, whatever its colours (the fiche's rule). One accessibility element that
/// says the title.
struct TitleLogoView: View {
    let image: UIImage?
    let title: String
    let height: CGFloat
    let maxWidth: CGFloat

    var body: some View {
        Color.clear
            .frame(height: height)
            .frame(maxWidth: maxWidth)
            .overlay(alignment: .leading) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .transition(.opacity)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
    }
}
