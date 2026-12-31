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

/// A logo as measured for a hero: what it draws, and how wide it is drawn.
struct TitleLogoMeasure: Equatable, Sendable {
    let mark: LogoLegibility.Mark
    let width: CGFloat

    /// The logo at `url`, the file the hero draws, in a box of that size.
    nonisolated static func load(_ url: URL, in box: CGSize) async -> Self? {
        guard let image = try? await ImagePipeline.shared.image(for: ImageRequest(url: url)).cgImage,
              let mark = LogoLegibility.measure(image) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        return Self(mark: mark, width: size.width * min(box.width / size.width, box.height / size.height))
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
        /// The text title takes over: no image, or one that would vanish.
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

        /// With the verdict on the logo over its picture (`LogoLegibility`),
        /// `nil` while it is pending: the place stays empty, as during the
        /// load, so that no logo is ever drawn then replaced.
        func judged(keepsLogo: Bool?) -> Self {
            switch (self, keepsLogo) {
            case (.loaded, nil): .loading
            case (.loaded, false), (.loading, false): .failed
            default: self
            }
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
/// is, in its own colours. One accessibility element that says the title.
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
