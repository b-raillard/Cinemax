import SwiftUI
import CinemaxKit
import JellyfinAPI

#if os(tvOS)

// The Apple TV's fiche (owner's choice « A », 2026-12-28): the picture fills the
// screen as on Home, and the title, the synopsis, the actions AND the first row
// (a series' episodes, a film's cast) are on screen together on arrival. Light
// mode is a layout of its own: the picture stops with a straight edge above the
// row, the text on it stays white. The drawing pieces are Home's
// (`HomeTVHero.swift`); this file holds the fiche's geometry and its blocks.

// MARK: - Geometry

/// The stage in the 1920 × 1080 space. Its foot — so the actions, the picture's
/// light edge and the first row — stands at the same place on every fiche; only
/// the text above the actions gives way (`MediaDetailStageFit`).
enum MediaDetailStageGeometry {
    /// Foot of the stage and of the light picture, from the top of the SCREEN.
    nonisolated static let screenHeight: CGFloat = 664
    /// Under the actions, up to that foot.
    nonisolated static let bottomPadding: CGFloat = 42
    /// The text never climbs above the title-safe area.
    nonisolated static let topMargin: CGFloat = 60
    /// Between the stage and the first row's title.
    nonisolated static let firstRowGap: CGFloat = 28
    /// The first row's text lines at text scale 1 (row title, card title, card
    /// subtitle): all that grows with the text-size setting.
    nonisolated static let firstRowText: CGFloat = 112

    /// The stage's foot on screen: past 100 % text it climbs by what the first
    /// row's lines gained, so the row stays whole.
    nonisolated static func foot(textScale: CGFloat) -> CGFloat {
        screenHeight - max(0, textScale - 1) * firstRowText
    }

    /// The stage's own height: the scroll content starts under `topInset`.
    nonisolated static func height(textScale: CGFloat, topInset: CGFloat) -> CGFloat {
        foot(textScale: textScale) - topInset
    }

    /// `HomeHeroBackdropFrame` hangs `tabBarInset` above its origin, Home's top
    /// inset. The fiche's differs (pushed, or in the deep-link cover): moved by
    /// the difference, the picture starts at the screen's own top edge.
    nonisolated static func backdropOffset(topInset: CGFloat) -> CGFloat {
        CinemaTVLayout.tabBarInset - topInset
    }

    /// The « hero height » that puts the frame's light edge on the stage's foot.
    nonisolated static func backdropHeroHeight(textScale: CGFloat) -> CGFloat {
        foot(textScale: textScale) - CinemaTVLayout.tabBarInset
    }

    /// The text's side of the picture is always shaded, so its text is always
    /// white. Without a picture, light mode keeps the page's dark text.
    nonisolated static func tone(isLight: Bool, hasBackdrop: Bool) -> HeroTextTone {
        isLight && !hasBackdrop ? .standard : .onDark
    }
}

/// How the text above the actions fits what is left to it; the first candidate
/// that fits wins. The synopsis always keeps a line: it is the door to its full
/// text.
struct MediaDetailStageFit: Hashable, Sendable {
    let titleScale: CGFloat
    let overviewLines: Int
    /// `nil` while a smaller title is left to try: a title that needs more
    /// lines must fail to fit, not be cut.
    let titleLineLimit: Int?

    nonisolated static let candidates: [Self] = [
        Self(titleScale: 1, overviewLines: 2, titleLineLimit: nil),
        Self(titleScale: 0.8, overviewLines: 2, titleLineLimit: nil),
        Self(titleScale: 0.64, overviewLines: 2, titleLineLimit: nil),
        Self(titleScale: 0.64, overviewLines: 1, titleLineLimit: nil),
        Self(titleScale: 0.5, overviewLines: 1, titleLineLimit: nil),
        Self(titleScale: 0.5, overviewLines: 1, titleLineLimit: 3)
    ]
}

/// Whether the synopsis is cut on the picture — only then is it a control
/// (« Voir plus »). Measured on the text itself, before anything is drawn: a
/// measure of the laid-out view would turn it into a button after the fact.
enum MediaDetailSynopsisFit {
    @MainActor
    static func overflows(_ text: String, fontSize: CGFloat, width: CGFloat, lines: Int) -> Bool {
        let font = UIFont.systemFont(ofSize: fontSize)
        // A hair narrower than the column: a line on the edge counts as cut
        // rather than being cut with no way to the rest.
        let box = (text as NSString).boundingRect(
            with: CGSize(width: width - 4, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
        return (box.height / font.lineHeight).rounded() > CGFloat(lines)
    }
}

/// The episode the row opens on: the one the fiche was opened for, else the
/// next one to watch, else the first — of the season on screen.
enum MediaDetailOpeningEpisode {
    nonisolated static func id(in episodeIds: [String], requested: String?, nextUp: String?) -> String? {
        [requested, nextUp].compactMap { $0 }.first(where: episodeIds.contains) ?? episodeIds.first
    }
}

// MARK: - Stage

/// The picture behind the fiche, hung from the page's scroll content: it leaves
/// with the page, for free (see `HomeTVHero`).
struct MediaDetailTVBackdrop: View {
    let url: URL?
    let topInset: CGFloat
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = colorScheme == .light
        let tone = MediaDetailStageGeometry.tone(isLight: isLight, hasBackdrop: url != nil)
        HomeHeroBackdropFrame(
            shade: .resolve(isLight: isLight, tone: tone),
            heroHeight: MediaDetailStageGeometry.backdropHeroHeight(textScale: themeManager.uiScale)
        ) {
            if let url {
                HeroBackdropImage(url: url)
            } else {
                BackdropFallbackView(glyphCenter: UnitPoint(x: 0.76, y: 0.4))
            }
        }
        // A fiche pushed in the « Bibliothèque » hub is not under its pills.
        .environment(\.heroTopInset, 0)
        .offset(y: MediaDetailStageGeometry.backdropOffset(topInset: topInset))
    }
}

/// The text and the controls on the picture. `text` is laid out against the
/// foot of what `tags` and `actions` leave it.
struct MediaDetailTVStage<StageText: View, Tags: View, Actions: View>: View {
    let topInset: CGFloat
    let backdropURL: URL?
    let logoURL: URL?
    @ViewBuilder let text: (MediaDetailStageFit, TitleLogoState.Phase) -> StageText
    @ViewBuilder let tags: Tags
    @ViewBuilder let actions: Actions

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.colorScheme) private var colorScheme
    /// The focus has arrived. Until then the synopsis and the version chip are
    /// no candidates: standing above the actions, they won the first focus over
    /// every `defaultFocus` (measured 2026-12-29, pushed fiche and deep link).
    @State private var focusHasLanded = false
    /// Held here, above the layouts tried: each measures the same title.
    @State private var logo = TitleLogoState()
    /// The first verdict on a logo stands: logo and title never swap on screen.
    @State private var keepsLogo: [MediaDetailStageLogo.Key: Bool] = [:]
    @Environment(\.seasonID) private var seasonID
    @Environment(\.motionEffectsEnabled) private var motionEnabled

    var body: some View {
        let logoKey = MediaDetailStageLogo.Key(
            logoURL: logoURL, backdropURL: backdropURL, isLight: colorScheme == .light,
            textScale: themeManager.uiScale,
            surface: SeasonalThemeCatalogue.theme(id: seasonID)?.dark.surface ?? 0x0E0E0E)
        let phase = logo.phase(for: logoURL).judged(keepsLogo: keepsLogo[logoKey])
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                ForEach(MediaDetailStageFit.candidates, id: \.self) { fit in
                    text(fit, phase)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .disabled(!focusHasLanded)
            tags
                .disabled(!focusHasLanded)
            actions
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.top, max(0, MediaDetailStageGeometry.topMargin - topInset))
        .padding(.bottom, MediaDetailStageGeometry.bottomPadding)
        .frame(height: MediaDetailStageGeometry.height(textScale: themeManager.uiScale, topInset: topInset))
        .homeHeroTone()
        .environment(\.heroTextTone, MediaDetailStageGeometry.tone(
            isLight: colorScheme == .light, hasBackdrop: backdropURL != nil))
        .loadsTitleLogo(logoURL, into: $logo)
        .task(id: logoKey) { await judgeLogo(logoKey) }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            if !focusHasLanded, context?.nextFocusedItem != nil { focusHasLanded = true }
        }
    }

    /// Whether the logo stays on this picture, judged on the images the stage
    /// draws. A backdrop that is late is not waited for beyond 2 s.
    private func judgeLogo(_ key: MediaDetailStageLogo.Key) async {
        guard key.logoURL != nil, keepsLogo[key] == nil else { return }
        let measure = await key.measure()
        guard !Task.isCancelled else { return }
        let animation = CinemaMotion.gated(CinemaMotion.imageFade, enabled: motionEnabled)
        func settle(_ underLogo: SIMD3<Double>?) {
            guard keepsLogo[key] == nil else { return }
            // Nothing measurable in it: the load itself decides.
            withAnimation(animation) { keepsLogo[key] = measure.map { key.keeps($0, underLogo: underLogo) } ?? true }
        }
        let patience = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { settle(nil) }
        }
        let underLogo = await key.underLogo(width: measure?.width)
        patience.cancel()
        if !Task.isCancelled { settle(underLogo) }
    }
}

/// Whether a logo reads on the stage, by the one rule of Home and the Top Shelf
/// (`LogoLegibility`). Home's own verdict (`HomeHeroLook`) also picks the
/// text's tone from the picture; here the tone is fixed
/// (`MediaDetailStageGeometry.tone`), and only the shade under it counts.
enum MediaDetailStageLogo {
    struct Key: Hashable, Sendable {
        let logoURL: URL?
        let backdropURL: URL?
        let isLight: Bool
        let textScale: CGFloat
        /// The page colour the dark shade is made of.
        let surface: UInt

        nonisolated func measure() async -> TitleLogoMeasure? {
            guard let logoURL else { return nil }
            return await TitleLogoMeasure.load(
                logoURL, in: CGSize(width: CinemaTVLayout.logoMaxWidth, height: CinemaTVLayout.logoHeight))
        }

        /// The picture's mean colour under a logo of that width.
        nonisolated func underLogo(width: CGFloat?) async -> SIMD3<Double>? {
            guard let backdropURL, let width else { return nil }
            let heroHeight = MediaDetailStageGeometry.backdropHeroHeight(textScale: textScale), isLight = isLight
            return await HeroTextTone.average(url: backdropURL) {
                HomeHeroGeometry.sampleRect(imageSize: $0, heroHeight: heroHeight, width: width, isLight: isLight)
            }
        }

        /// `nil`: no picture to be had, the bare page colour.
        nonisolated func keeps(_ logo: TitleLogoMeasure, underLogo: SIMD3<Double>?) -> Bool {
            let page = SIMD3(Double((surface >> 16) & 0xFF), Double((surface >> 8) & 0xFF), Double(surface & 0xFF)) / 255
            return MediaDetailStageLogo.keeps(
                logo, underLogo: underLogo ?? HomeHeroLook.Picture.fallback(isLight: isLight).underLogo,
                isLight: isLight, hasBackdrop: backdropURL != nil, surface: page)
        }
    }

    nonisolated static func keeps(
        _ logo: TitleLogoMeasure, underLogo: SIMD3<Double>, isLight: Bool, hasBackdrop: Bool, surface: SIMD3<Double>
    ) -> Bool {
        let tone = MediaDetailStageGeometry.tone(isLight: isLight, hasBackdrop: hasBackdrop)
        let shade = HomeHeroShade.resolve(isLight: isLight, tone: tone)
        let start = HomeHeroGeometry.textLeading, screen = CinemaTVLayout.screenSize.width
        let opacity = shade.sideOpacity(from: start / screen, to: (start + logo.width) / screen)
        let ground = underLogo * (1 - opacity) + (isLight ? .zero : surface) * opacity
        // `onSurface`, dark-mode and light-mode, as in `HomeHeroLook`.
        return LogoLegibility.keeps(
            logo.mark, over: LogoLegibility.luminance(red: ground.x, green: ground.y, blue: ground.z),
            text: tone == .onDark ? 0.75 : 0.01)
    }
}

/// The work's logo, or its title written: text only where there is no logo, or
/// one that failed or would vanish — never the text first.
struct MediaDetailTVTitle: View {
    let title: String
    let logo: TitleLogoState.Phase
    let fit: MediaDetailStageFit

    var body: some View {
        Group {
            if logo.takesLogoBox {
                TitleLogoView(image: logo.image, title: title,
                              height: CinemaTVLayout.logoHeight * fit.titleScale, maxWidth: CinemaTVLayout.logoMaxWidth)
            } else {
                Text(title)
                    .heroTitleStyle(size: CinemaScale.pt(60) * fit.titleScale, uppercase: false)
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(fit.titleLineLimit)
            }
        }
        .homeHeroTextShadow()
    }
}

/// The synopsis on the picture: plain text when it is whole, a control opening
/// the full text when it is cut (owner 2026-10-25: never a stop on a text that
/// has nothing more to give).
struct MediaDetailTVSynopsis: View {
    let overview: String
    let lines: Int
    let onOpen: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.accentOnDarkImage) private var onDarkImage

    private static let width: CGFloat = 860
    private var fontSize: CGFloat { CinemaScale.pt(18) }

    var body: some View {
        if MediaDetailSynopsisFit.overflows(overview, fontSize: fontSize, width: Self.width, lines: lines) {
            let accent = themeManager.accent(onDarkImage: onDarkImage)
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                    prose.lineLimit(lines)
                    Text(loc.localized("detail.seeMore") + "...")
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(accent)
                }
                .padding(CinemaSpacing.spacing2)
            }
            .buttonStyle(TVEpisodeZoneButtonStyle(accent: accent))
            // The stroke stands off the text, which keeps the column's edge.
            .padding(-CinemaSpacing.spacing2)
            .accessibilityLabel(overview)
            .accessibilityHint(loc.localized("detail.seeMore"))
        } else {
            prose
        }
    }

    private var prose: some View {
        Text(overview)
            .font(.system(size: fontSize))
            .foregroundStyle(CinemaColor.onSurface.opacity(0.92))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: Self.width, alignment: .leading)
            .homeHeroTextShadow()
    }
}

/// What « Lecture » opens, in one line above the tags: the episode, and how far
/// it — or the film — was watched.
struct MediaDetailTVPlayLine: View {
    let episodeLabel: String?
    let progress: Double?
    let remainingText: String?

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accentOnDarkImage) private var onDarkImage

    private static let barSize = CGSize(width: 200, height: 6)

    var body: some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            if let episodeLabel {
                Text(episodeLabel).lineLimit(1)
            }
            if let progress {
                // `ProgressBarView` draws the app's own accent, which in light
                // mode is made for a light page.
                Capsule()
                    .fill(CinemaColor.onSurface.opacity(0.28))
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(themeManager.accent(onDarkImage: onDarkImage))
                            .frame(width: Self.barSize.width * progress)
                    }
                    .frame(width: Self.barSize.width, height: Self.barSize.height)
                    .accessibilityHidden(true)
            }
            if let remainingText {
                Text(remainingText)
                    .lineLimit(1)
                    .rollingNumber(remainingText)
            }
        }
        .font(CinemaFont.label(.medium))
        .foregroundStyle(CinemaColor.onSurface)
        .homeHeroTextShadow()
    }
}

/// A quality tag on the picture: translucent, where `MediaQualityBadges`'s
/// opaque pills stand on the page.
struct MediaDetailTVTag: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: CinemaScale.pt(14), weight: .semibold))
            .foregroundStyle(CinemaColor.onSurface)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, 7)
            .background(CinemaColor.onSurface.opacity(0.17), in: Capsule())
    }
}

/// The version « Lecture » will open, as a chip on the tag line; pressing it
/// opens the choice.
struct MediaDetailTVVersionChip: View {
    let value: String
    let action: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accentOnDarkImage) private var onDarkImage

    var body: some View {
        let accent = themeManager.accent(onDarkImage: onDarkImage)
        Button(action: action) {
            HStack(spacing: CinemaSpacing.spacing2) {
                Text(value)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(CinemaColor.onSurface)
                Image(systemName: "chevron.up.chevron.down")
                    .foregroundStyle(accent)
            }
            .font(.system(size: CinemaScale.pt(14), weight: .semibold))
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, 7)
            .background(CinemaColor.surfaceContainerHigh, in: Capsule())
        }
        .buttonStyle(SeasonTabButtonStyle(isSelected: false, accent: accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .frame(maxWidth: 560, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }
}
#endif
