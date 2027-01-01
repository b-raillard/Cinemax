import SwiftUI
import UIKit

#if os(iOS)

// The iPad's fiche (owner's choice « A · Plein écran », 2026-12-29): the picture
// runs behind the bar and carries the title, the synopsis and the actions; a
// series' episodes, or a film's cast, come right under it. The iPhone and the
// narrow windows keep the stacked fiche of `MediaDetailScreen`; the Apple TV has
// its own stage (`MediaDetailTVStage.swift`).

// MARK: - Geometry

enum MediaDetailPadLayout {
    /// Narrower, the actions no longer hold on one line; shorter (an iPhone in
    /// landscape), the picture's text would be the whole screen.
    nonisolated static let minSize = CGSize(width: 700, height: 600)
    /// Under the actions, up to the picture's foot.
    nonisolated static let bottomPadding: CGFloat = 28
    nonisolated static let logoHeight: CGFloat = 120
    nonisolated static let logoMaxWidth: CGFloat = 420
    nonisolated static let posterCardWidth: CGFloat = 160
    nonisolated static let synopsisLines = 3

    /// The full-screen fiche, or the stacked one. `viewport`: the whole window,
    /// bars included; not measured yet, the size class alone decides, so an
    /// iPad never flashes the stacked fiche.
    nonisolated static func usesStage(isRegularWidth: Bool, viewport: CGSize) -> Bool {
        guard isRegularWidth else { return false }
        return viewport == .zero || (viewport.width >= minSize.width && viewport.height >= minSize.height)
    }

    /// The picture's height from the TOP OF THE WINDOW, at most a share of it.
    /// Lower for a series in landscape: its episodes must show under it.
    nonisolated static func pictureHeight(viewport: CGSize, isSeries: Bool) -> CGFloat {
        viewport.width > viewport.height
            ? min(isSeries ? 600 : 640, viewport.height * 0.77)
            : min(780, viewport.height * 0.65)
    }

    nonisolated static func textMaxWidth(viewport: CGSize) -> CGFloat {
        viewport.width > viewport.height ? 620 : 700
    }

    nonisolated static func episodeCardWidth(viewport: CGSize) -> CGFloat {
        viewport.width > viewport.height ? 290 : 310
    }

    /// The text takes the dark-mode look on a picture, always shaded under it.
    /// Without one, light mode keeps the page's dark text.
    nonisolated static func isTextOnDark(isLight: Bool, hasBackdrop: Bool) -> Bool {
        !isLight || hasBackdrop
    }

    /// What the button opens on a series: « S1:E2 ».
    nonisolated static func episodeCode(season: Int?, episode: Int?) -> String? {
        guard let season, let episode else { return nil }
        return "S\(season):E\(episode)"
    }
}

// MARK: - Title logo

/// Whether a logo reads on the stage, by the app's one rule (`LogoLegibility`).
enum MediaDetailPadLogo {
    struct Key: Hashable, Sendable {
        let logoURL: URL?
        /// The picture, not the size asked for: that follows the screen's width
        /// (`ImageURLBuilder.backdropPixelWidth`), and turning the iPad would
        /// judge the logo again.
        let backdropPath: String?
        let isLight: Bool

        init(logoURL: URL?, backdropURL: URL?, isLight: Bool) {
            self.logoURL = logoURL
            backdropPath = backdropURL?.path
            self.isLight = isLight
        }
    }

    /// The part of the source image a logo of that width covers. The image fills
    /// its box, cropped from the sides or from the bottom (`heroBackdropBleed`).
    nonisolated static func sampleRect(imageSize: CGSize, box: CGSize, width: CGFloat) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, box.width > 0, box.height > 0 else { return nil }
        let scale = max(box.width / imageSize.width, box.height / imageSize.height)
        let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let area = CGRect(x: 32, y: box.height * 0.45, width: width, height: box.height * 0.25)
        return CGRect(
            x: ((drawn.width - box.width) / 2 + area.minX) / drawn.width, y: area.minY / drawn.height,
            width: area.width / drawn.width, height: area.height / drawn.height
        ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// `underLogo`: the picture's mean colour there, `nil` when it cannot be
    /// had — the bare page.
    nonisolated static func keeps(_ mark: LogoLegibility.Mark, underLogo: SIMD3<Double>?, onDark: Bool) -> Bool {
        let ground: SIMD3<Double> = onDark
            ? (underLogo ?? SIMD3(repeating: 0.15)) * (1 - MediaDetailPadShade.opacityUnderLogo)
            : SIMD3(repeating: 0.95)
        return LogoLegibility.keeps(
            mark, over: LogoLegibility.luminance(red: ground.x, green: ground.y, blue: ground.z),
            text: onDark ? 0.75 : 0.01)
    }
}

// MARK: - Picture

/// The mockup's shade: the text's side, the bar, and the foot — into the page in
/// dark mode, a straight edge in light mode (owner's « Clair 1 »).
///
/// The bar is the one departure from it: see the note on the top gradient.
struct MediaDetailPadShade: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.statusVeil) private var statusVeil

    /// The side and the foot together, where the logo stands.
    nonisolated static let opacityUnderLogo = 0.55

    var body: some View {
        let isLight = colorScheme == .light
        ZStack {
            TabletHeroShade.side
            // Under the status bar, whose text follows the app's mode, not the
            // picture: dark in light mode. `StatusVeil`: a bar, or a spot.
            if isLight {
                if statusVeil == .bar {
                    LinearGradient(stops: [
                        .init(color: CinemaColor.surface.opacity(0.6), location: 0),
                        .init(color: CinemaColor.surface.opacity(0.5), location: 0.04),
                        .init(color: CinemaColor.surface.opacity(0), location: 0.13)
                    ], startPoint: .top, endPoint: .bottom)
                }
                StatusCornerVeil(veil: statusVeil)
            } else {
                TabletHeroShade.darkTop
            }
            LinearGradient(stops: isLight ? [
                .init(color: .clear, location: 0.42),
                .init(color: .black.opacity(0.62), location: 1)
            ] : [
                .init(color: CinemaColor.surface.opacity(0), location: 0.42),
                .init(color: CinemaColor.surface.opacity(0.55), location: 0.72),
                .init(color: CinemaColor.surface, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
    }
}

/// The full-bleed picture and its shade, behind the bar.
private struct MediaDetailPadBackdrop: View {
    let url: URL?
    let topExtension: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.motionEffectsEnabled) private var motionEnabled

    var body: some View {
        Group {
            if let url {
                // The card → fiche zoom owns the appearance.
                CinemaLazyImage(
                    url: url, fallbackIcon: nil, fallbackBackground: CinemaColor.surfaceContainerLow, fadesIn: false)
                    .accessibilityHidden(true)
            } else {
                BackdropFallbackView(glyphCenter: UnitPoint(x: 0.76, y: 0.4))
            }
        }
        .environment(\.colorScheme, colorScheme)
        .heroBackdropBleed(topExtension: topExtension, parallax: motionEnabled, clearInLightMode: true)
        .overlay {
            if MediaDetailPadLayout.isTextOnDark(isLight: colorScheme == .light, hasBackdrop: url != nil) {
                MediaDetailPadShade()
                    .environment(\.colorScheme, colorScheme)
                    .heroBackdropBleed(topExtension: topExtension, clearInLightMode: true)
            }
        }
        // The bleed's own gradient off in both modes: the shade above replaces it.
        .environment(\.colorScheme, .light)
    }
}

// MARK: - Stage

/// The picture and what stands on it, from the foot up. The clamped height is a
/// minimum: a long title or large text makes the stage taller, nothing is cut.
struct MediaDetailPadStage<Content: View>: View {
    let backdropURL: URL?
    let logoURL: URL?
    let isSeries: Bool
    let topInset: CGFloat
    let viewport: CGSize
    @ViewBuilder let content: (TitleLogoState.Phase) -> Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    @State private var logo = TitleLogoState()
    /// The first verdict on a logo stands, at any size: turning the iPad must not
    /// swap logo and title.
    @State private var keepsLogo: [MediaDetailPadLogo.Key: Bool] = [:]

    var body: some View {
        let isLight = colorScheme == .light
        let onDark = MediaDetailPadLayout.isTextOnDark(isLight: isLight, hasBackdrop: backdropURL != nil)
        let pictureHeight = MediaDetailPadLayout.pictureHeight(viewport: viewport, isSeries: isSeries)
        let key = MediaDetailPadLogo.Key(
            logoURL: logoURL, backdropURL: backdropURL, isLight: isLight)
        VStack(alignment: .leading, spacing: 0) {
            content(logo.phase(for: logoURL).judged(keepsLogo: keepsLogo[key]))
        }
        .padding(.horizontal, CinemaSpacing.spacing6)
        .padding(.top, CinemaSpacing.spacing4)
        .padding(.bottom, MediaDetailPadLayout.bottomPadding)
        .frame(maxWidth: .infinity, minHeight: max(0, pictureHeight - topInset), alignment: .bottomLeading)
        // The text fades out as it leaves; the bar title takes over.
        .visualEffect { [motionEnabled] content, proxy in
            content.opacity(motionEnabled
                ? ScrollMotion.heroTitleOpacity(scrolled: 0, heroHeight: proxy.frame(in: .scrollView).maxY) : 1)
        }
        .environment(\.colorScheme, onDark ? .dark : colorScheme)
        .environment(\.heroTextTone, onDark ? .onDark : .standard)
        .background {
            let picture = MediaDetailPadBackdrop(url: backdropURL, topExtension: topInset)
            // « Clair 1 »'s straight edge is a picture's: the bare fallback's
            // drew a step across a seasonal sky.
            if backdropURL == nil {
                picture.heroShadeEnd(topInset: topInset, foot: MediaDetailPadLayout.bottomPadding)
            } else {
                picture
            }
        }
        .loadsTitleLogo(logoURL, into: $logo)
        .task(id: key) {
            await judgeLogo(key, box: CGSize(width: viewport.width, height: pictureHeight), onDark: onDark)
        }
    }

    /// Whether the logo stays on this picture. A picture that is late is not
    /// waited for beyond 2 s.
    /// `box`: the picture's, bars included.
    private func judgeLogo(_ key: MediaDetailPadLogo.Key, box: CGSize, onDark: Bool) async {
        guard let logoURL = key.logoURL, keepsLogo[key] == nil else { return }
        let measure = await TitleLogoMeasure.load(logoURL, in: CGSize(
            width: MediaDetailPadLayout.logoMaxWidth, height: MediaDetailPadLayout.logoHeight))
        guard !Task.isCancelled else { return }
        func settle(_ underLogo: SIMD3<Double>?) {
            guard keepsLogo[key] == nil else { return }
            withAnimation(CinemaMotion.gated(CinemaMotion.imageFade, enabled: motionEnabled)) {
                // Nothing measurable in it: the load itself decides.
                keepsLogo[key] = measure.map {
                    MediaDetailPadLogo.keeps($0.mark, underLogo: underLogo, onDark: onDark)
                } ?? true
            }
        }
        guard let backdropURL, let width = measure?.width else { return settle(nil) }
        let patience = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { settle(nil) }
        }
        let underLogo = await HeroTextTone.average(url: backdropURL) {
            MediaDetailPadLogo.sampleRect(imageSize: $0, box: box, width: width)
        }
        patience.cancel()
        if !Task.isCancelled { settle(underLogo) }
    }
}

// MARK: - On the picture

private struct MediaDetailPadTextShadow: ViewModifier {
    @Environment(\.heroTextTone) private var tone

    func body(content: Content) -> some View {
        content.shadow(color: .black.opacity(tone == .onDark ? 0.45 : 0), radius: 8, y: 2)
    }
}

extension View {
    func padStageTextShadow() -> some View { modifier(MediaDetailPadTextShadow()) }
}

/// The work's logo, or its title written where there is no logo, or one that
/// failed or would vanish.
struct MediaDetailPadTitle: View {
    let title: String
    let logo: TitleLogoState.Phase

    var body: some View {
        Group {
            if logo.takesLogoBox {
                TitleLogoView(image: logo.image, title: title, height: logoHeight,
                              maxWidth: MediaDetailPadLayout.logoMaxWidth)
            } else {
                Text(title)
                    .heroTitleStyle(size: CinemaScale.pt(44), uppercase: false)
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityAddTraits(.isHeader)
        .padStageTextShadow()
    }

    /// A wide mark stops at the maximum width: its box is no taller than it.
    /// Nothing stands above it, so nothing moves when it lands.
    private var logoHeight: CGFloat {
        guard let size = logo.image?.size, size.width > 0 else { return MediaDetailPadLayout.logoHeight }
        return min(MediaDetailPadLayout.logoHeight, MediaDetailPadLayout.logoMaxWidth * size.height / size.width)
    }
}

/// The synopsis, short: whole when it fits, else a control opening the rest.
struct MediaDetailPadSynopsis: View {
    let overview: String
    let width: CGFloat
    let onOpen: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

    /// `CinemaFont.dynamicBody`'s size, needed as a number to measure the text.
    private var fontSize: CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: CinemaScale.pt(17)).rounded()
    }

    var body: some View {
        let lines = MediaDetailPadLayout.synopsisLines
        if MediaDetailSynopsisFit.overflows(overview, fontSize: fontSize, width: width, lines: lines) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                    prose.lineLimit(lines)
                    Text(loc.localized("detail.seeMore"))
                        .font(CinemaFont.dynamicLabel(.medium))
                        .foregroundStyle(themeManager.accent)
                        .padStageTextShadow()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(overview)
            .accessibilityHint(loc.localized("detail.seeMore"))
        } else {
            prose.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var prose: some View {
        Text(overview)
            .font(.system(size: fontSize))
            .foregroundStyle(CinemaColor.onSurface.opacity(0.94))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: width, alignment: .leading)
            .padStageTextShadow()
    }
}

/// What « Reprendre S1:E2 » opens: the episode's (or the saga's film's) name,
/// how far it was watched and what is left.
struct MediaDetailPadPlayLine: View {
    let name: String?
    let progress: Double?
    let remainingText: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CinemaSpacing.spacing3) { parts }
                .lineLimit(1)
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) { parts }
        }
        .font(CinemaFont.dynamicLabel(.medium))
        .foregroundStyle(CinemaColor.onSurface)
        .padStageTextShadow()
    }

    @ViewBuilder
    private var parts: some View {
        if let name {
            Text(name)
        }
        if let progress {
            ProgressBarView(progress: progress, trackColor: CinemaColor.onSurface.opacity(0.28))
                .frame(width: 180)
        }
        if let remainingText {
            Text(remainingText).rollingNumber(remainingText)
        }
    }
}
#endif
