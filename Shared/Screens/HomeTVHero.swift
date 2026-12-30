import SwiftUI

#if os(tvOS)

// The Apple TV's hero, one for Home, Films and Séries (owner's choice « B », and
// « Clair 1 » in light mode, 2026-12-21; Films and Séries 2026-12-29): the text and buttons are a SHORT block (`homeHeroHeight`),
// the backdrop a full-screen image behind the tab bar and the first row. The
// image therefore hangs from the page's scroll content, not from the hero: a
// `LazyVStack` drops the hero once its own frame has scrolled away, while the
// image would still be on screen. It scrolls with the page, for free.

/// What is drawn over the full-screen backdrop.
enum HomeHeroShade: Equatable, Sendable {
    /// Dark mode: the text's side, the foot (into the page colour, opaque
    /// under the first row's titles) and a light veil under the tab bar.
    case cinema
    /// Light mode over a dark image: the text's side alone, under light text.
    case side
    /// Light mode over a light image: nothing, the text is dark.
    case none

    nonisolated static func resolve(isLight: Bool, tone: HeroTextTone) -> Self {
        guard isLight else { return .cinema }
        return tone == .onDark ? .side : .none
    }

    typealias Stop = (location: CGFloat, opacity: Double)

    /// The gradient on the text's side, from the screen's leading edge.
    nonisolated var sideStops: [Stop] {
        switch self {
        case .cinema:
            [(0, 0.9), (0.2, 0.75), (0.32, 0.62), (0.44, 0.42), (0.54, 0.22), (0.62, 0.09), (0.7, 0.02), (0.76, 0)]
        case .side:
            [(0, 0.6), (0.2, 0.46), (0.32, 0.34), (0.42, 0.2), (0.52, 0.08), (0.6, 0.02), (0.66, 0)]
        case .none: []
        }
    }

    /// Its mean opacity between two places of the screen's width (0...1).
    nonisolated func sideOpacity(from start: CGFloat, to end: CGFloat) -> Double {
        let stops = sideStops, steps = 16
        guard let first = stops.first else { return 0 }
        return (0...steps).reduce(0) { total, step in
            let place = start + (end - start) * CGFloat(step) / CGFloat(steps)
            guard let next = stops.firstIndex(where: { $0.location >= place }) else { return total }
            guard next > 0 else { return total + first.opacity }
            let (low, high) = (stops[next - 1], stops[next])
            return total + low.opacity + (high.opacity - low.opacity) * Double((place - low.location) / (high.location - low.location))
        } / Double(steps + 1)
    }
}

/// How the hero's text fits the little height it has: the synopsis goes first,
/// then the title shrinks. A LOGO shrinks a little before the synopsis goes: it
/// still reads. `candidates` is ordered, the first that fits wins
/// (`ViewThatFits`) — the pill and state line of « Reprendre ici », and the
/// app's text-size setting, take their share the same way.
struct HomeHeroFit: Hashable, Sendable {
    let titleScale: CGFloat
    let showsOverview: Bool
    /// `nil` while a smaller title is left to try: a title that needs more
    /// lines must fail to fit, not be cut.
    let titleLineLimit: Int?

    nonisolated static let titleScales: [CGFloat] = [1, 0.8, 0.64, 0.5]

    /// Shares of `CinemaTVLayout.logoHeight`.
    nonisolated static let logoScales: [CGFloat] = [1, 0.75, 0.6]

    nonisolated static func candidates(hasOverview: Bool, hasLogo: Bool = false) -> [Self] {
        guard !hasLogo else {
            return (hasOverview ? [true, false] : [false]).flatMap { showsOverview in
                logoScales.map { Self(titleScale: $0, showsOverview: showsOverview, titleLineLimit: nil) }
            }
        }
        return titleScales.flatMap { scale -> [Self] in
            let bare = Self(titleScale: scale, showsOverview: false,
                            titleLineLimit: scale == titleScales.last ? 2 : nil)
            guard hasOverview else { return [bare] }
            return [Self(titleScale: scale, showsOverview: true, titleLineLimit: nil), bare]
        }
    }
}

/// What stands right under the hero: posters are taller than wide cards, and a
/// « En direct » card carries one more line.
enum HomeFirstRow: Equatable, Sendable {
    case wide, live, poster
    /// Films and Séries: the posters and the first line of their titles, the
    /// rest one press down — the synopsis keeps its place above.
    case posterCut

    /// The row at text scale 1: its text lines, and everything that does not
    /// follow the text-size setting (artwork, gaps, focus padding).
    fileprivate nonisolated var metrics: (text: CGFloat, fixed: CGFloat) {
        switch self {
        case .wide: (113, 274)
        case .live: (137, 285)
        case .poster: (145, 349)
        case .posterCut: (77, 349)
        }
    }
}

/// The hero's geometry, in the 1920 × 1080 space. `topInset`: what stands
/// between the tab bar and the hero (`\.heroTopInset`).
enum HomeHeroGeometry {
    /// The floor under a `topInset`: the pinned pills take their height there,
    /// and a logo or a title with its line still fits.
    nonisolated static let insetMinHeight: CGFloat = 304

    /// The hero takes what the first row leaves, so that the row is WHOLE on
    /// opening, titles and subtitles included, at any text size (`.posterCut`
    /// apart).
    nonisolated static func heroHeight(firstRow: HomeFirstRow, textScale: CGFloat, topInset: CGFloat = 0) -> CGFloat {
        let row = firstRow.metrics.fixed + firstRow.metrics.text * textScale
        let left = CinemaTVLayout.homeFirstRowBottom - row - CinemaSpacing.spacing6 - CinemaTVLayout.tabBarInset - topInset
        return max(topInset > 0 ? insetMinHeight : CinemaTVLayout.homeHeroMinHeight, min(CinemaTVLayout.homeHeroHeight, left))
    }

    /// Light mode: the image stops at the hero's foot, with a straight edge.
    nonisolated static func lightHeight(heroHeight: CGFloat, topInset: CGFloat = 0) -> CGFloat {
        CinemaTVLayout.tabBarInset + topInset + heroHeight
    }

    /// The image is laid out full screen in both modes; the shorter light
    /// window shows it from here — a fifth of the cut above, the rest below,
    /// so heads stay in the picture.
    nonisolated static func lightTop(heroHeight: CGFloat, topInset: CGFloat = 0) -> CGFloat {
        (CinemaTVLayout.screenSize.height - lightHeight(heroHeight: heroHeight, topInset: topInset)) * 0.2
    }

    /// Where the text column starts, from the screen's leading edge.
    nonisolated static var textLeading: CGFloat { CinemaTVLayout.screenPagePadding }

    /// The part of the SOURCE image (unit square, origin top-left) under the
    /// text, or under the first `width` points of it. The image fills the
    /// screen, centred; `isLight`: in the shorter light window; `textTop`: what
    /// a hero taller than its text (the TV tab's) leaves above it.
    nonisolated static func sampleRect(
        imageSize: CGSize, heroHeight: CGFloat, topInset: CGFloat = 0, textTop: CGFloat = 0,
        width: CGFloat = CinemaTVLayout.homeHeroTextMaxWidth, isLight: Bool = true
    ) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }
        let screen = CinemaTVLayout.screenSize
        let scale = max(screen.width / imageSize.width, screen.height / imageSize.height)
        let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let zone = CGRect(x: textLeading, y: CinemaTVLayout.tabBarInset + topInset + textTop, width: width,
                          height: heroHeight - CinemaTVLayout.homeHeroButtonsBottom - textTop)
            .offsetBy(dx: (drawn.width - screen.width) / 2,
                      dy: (drawn.height - screen.height) / 2
                        + (isLight ? lightTop(heroHeight: heroHeight, topInset: topInset) : 0))
        return CGRect(x: zone.minX / drawn.width, y: zone.minY / drawn.height,
                      width: zone.width / drawn.width, height: zone.height / drawn.height)
    }
}

/// The full-screen box of the backdrop (or of its skeleton): laid out on the
/// whole screen whatever it hangs from, shaded with two plain gradients — no
/// blur, no mask, nothing that depends on the scroll position.
struct HomeHeroBackdropFrame<Image: View>: View {
    let shade: HomeHeroShade
    let heroHeight: CGFloat
    @ViewBuilder let image: Image
    @Environment(\.heroTopInset) private var topInset

    var body: some View {
        let screen = CinemaTVLayout.screenSize
        let fillsScreen = shade == .cinema
        image
            .frame(width: screen.width, height: screen.height)
            .offset(y: fillsScreen ? 0 : -HomeHeroGeometry.lightTop(heroHeight: heroHeight, topInset: topInset))
            .frame(width: screen.width,
                   height: fillsScreen ? screen.height : HomeHeroGeometry.lightHeight(heroHeight: heroHeight, topInset: topInset),
                   alignment: .top)
            .overlay { side.opacity(shade == .none ? 0 : 1) }
            .overlay { if fillsScreen { Self.vertical } }
            .clipped()
            // Up under the tab bar; the page column is centred on the screen.
            .offset(y: -CinemaTVLayout.tabBarInset - topInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var side: LinearGradient {
        // The page's own colour in dark mode (a season's night blue), black
        // over a light page: « Clair 1 » keeps the image's colours, no veil.
        let cinema = shade == .cinema
        // Never empty: `.none` hides it, and the fade needs both ends.
        return Self.gradient(cinema ? CinemaColor.surface : .black, (cinema ? HomeHeroShade.cinema : .side).sideStops,
                             from: .leading, to: .trailing)
    }

    private static var vertical: LinearGradient {
        gradient(
            CinemaColor.surface,
            [(0, 0.55), (0.06, 0.32), (0.12, 0.1), (0.18, 0),
             (0.4, 0), (0.48, 0.1), (0.56, 0.33), (0.64, 0.62), (0.72, 0.85), (0.84, 0.96), (0.96, 1)],
            from: .top, to: .bottom
        )
    }

    /// Several stops easing out to nothing: a straight ramp ending dead drew a
    /// visible line across a pale sky.
    private static func gradient(_ color: Color, _ stops: [HomeHeroShade.Stop],
                                 from start: UnitPoint, to end: UnitPoint) -> LinearGradient {
        LinearGradient(
            stops: stops.map { .init(color: color.opacity($0.opacity), location: $0.location) },
            startPoint: start, endPoint: end
        )
    }
}

/// The hero's place in the page's skeleton, the shape of the backdrop to come.
struct HomeHeroSkeletonBackdrop: View {
    let heroHeight: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HomeHeroBackdropFrame(shade: .resolve(isLight: colorScheme == .light, tone: .standard), heroHeight: heroHeight) {
            SkeletonBlock(cornerRadius: 0)
        }
    }
}

/// How far a page has scrolled, for a backdrop that cannot hang from the scroll
/// content. A class, read by `HomeHeroFollowsScroll` alone: the page is not
/// re-evaluated as it scrolls.
@MainActor @Observable
final class HomeHeroScroll {
    var offset: CGFloat = 0
}

private struct HomeHeroFollowsScroll: ViewModifier {
    let scroll: HomeHeroScroll?

    func body(content: Content) -> some View {
        content.offset(y: -(scroll?.offset ?? 0))
    }
}

/// How the hero's text block is drawn: its tone, and whether the logo stays or
/// gives way to the written title (`LogoLegibility`, the Top Shelf's rule).
struct HomeHeroLook: Equatable, Sendable {
    let tone: HeroTextTone
    let keepsLogo: Bool

    /// The backdrop's mean colours (sRGB): under the text, and under the logo.
    struct Picture: Equatable, Sendable {
        let underText: SIMD3<Double>
        let underLogo: SIMD3<Double>

        /// What stands there without a backdrop, or while one never comes.
        nonisolated static func fallback(isLight: Bool) -> Self {
            let grey = SIMD3<Double>(repeating: isLight ? 0.95 : 0.075)
            return Self(underText: grey, underLogo: grey)
        }
    }

    /// `surface`: the page colour the dark shade is made of.
    ///
    /// Light mode: a logo drawn for a dark ground (white, gold, red — most are)
    /// takes the dark look, side shade included, whatever the image. When it
    /// reads neither there nor on the image as it is, the title follows the
    /// image as if there had been no logo.
    nonisolated static func resolve(
        isLight: Bool, picture: Picture, logo: TitleLogoMeasure?, surface: SIMD3<Double>
    ) -> Self {
        let image: HeroTextTone = isLight
            ? .resolve(red: picture.underText.x, green: picture.underText.y, blue: picture.underText.z)
            : .onDark
        guard let logo else { return Self(tone: image, keepsLogo: true) }
        let readsOnDark = LogoLegibility.contrast(logo.mark.mean, 0) >= LogoLegibility.minimumContrast
        for tone in readsOnDark ? [.onDark, image] : [image] {
            let shade = HomeHeroShade.resolve(isLight: isLight, tone: tone)
            let start = HomeHeroGeometry.textLeading, screen = CinemaTVLayout.screenSize.width
            let opacity = shade.sideOpacity(from: start / screen, to: (start + logo.width) / screen)
            let ground = picture.underLogo * (1 - opacity) + (isLight ? .zero : surface) * opacity
            if LogoLegibility.keeps(logo.mark, over: LogoLegibility.luminance(red: ground.x, green: ground.y, blue: ground.z),
                                    text: textLuminance(tone)) {
                return Self(tone: tone, keepsLogo: true)
            }
        }
        return Self(tone: image, keepsLogo: false)
    }

    /// `onSurface`, dark-mode and light-mode.
    private nonisolated static func textLuminance(_ tone: HeroTextTone) -> Double {
        tone == .onDark ? 0.75 : 0.01
    }
}

/// The look of the hero on screen, measured once per logo and backdrop from the
/// images it draws, and remembered: coming back to a hero shows it at once.
@MainActor @Observable
final class HomeHeroLookModel {
    struct Key: Hashable {
        let url: URL?
        let logoURL: URL?
        let isLight: Bool
        let heroHeight: CGFloat
        let topInset: CGFloat
        let surface: UInt
    }

    private static var known: [Key: HomeHeroLook] = [:]

    private var shown: (key: Key, look: HomeHeroLook)?

    /// `nil` = not known yet. Read from `body`.
    func look(for key: Key) -> HomeHeroLook? {
        if let shown, shown.key == key { return shown.look }
        return Self.known[key]
    }

    /// The previous tone stays until the new image is measured; with nothing to
    /// measure, the text stands on the light fallback.
    func tone(for key: Key) -> HeroTextTone {
        guard key.url != nil || key.logoURL != nil else { return .standard }
        return look(for: key)?.tone ?? shown?.look.tone ?? .standard
    }

    /// `picture` gives the backdrop's colours under a logo of that width.
    /// `patience` ends when the logo has waited for the backdrop long enough: it
    /// is then judged without it, and that verdict stands on this screen — a
    /// late backdrop still sets the text's tone, never swaps logo and title.
    func measure(
        _ key: Key, animation: Animation?,
        logo: () async -> TitleLogoMeasure?,
        picture: (_ logoWidth: CGFloat?) async -> HomeHeroLook.Picture?,
        patience: @escaping @Sendable () async -> Void
    ) async {
        if let known = Self.known[key] {
            shown = (key, known)
            return
        }
        let measure = await logo()
        guard !Task.isCancelled else { return }
        let surface = SIMD3(Double((key.surface >> 16) & 0xFF), Double((key.surface >> 8) & 0xFF), Double(key.surface & 0xFF)) / 255
        func resolve(_ picture: HomeHeroLook.Picture) -> HomeHeroLook {
            .resolve(isLight: key.isLight, picture: picture, logo: measure, surface: surface)
        }
        let unseen = resolve(.fallback(isLight: key.isLight))
        // Only a logo waits, one that could not be measured too: its place is
        // empty until a verdict, and it may be drawn all the same (else the
        // text title takes over by itself, `TitleLogoState`). A text title
        // keeps the previous tone meanwhile.
        let impatient = key.logoURL == nil ? nil : Task { @MainActor in
            await patience()
            guard !Task.isCancelled else { return }
            withAnimation(animation) {
                shown = (key, measure == nil ? HomeHeroLook(tone: tone(for: key), keepsLogo: true) : unseen)
            }
        }
        // Cancelled with this task: another hero is on screen by then.
        let colours = await withTaskCancellationHandler {
            await picture(measure?.width)
        } onCancel: {
            impatient?.cancel()
        }
        impatient?.cancel()
        guard !Task.isCancelled else { return }
        guard let colours else {
            // No backdrop to be had, for now: not remembered.
            if key.logoURL != nil { withAnimation(animation) { shown = (key, unseen) } }
            return
        }
        let look = resolve(colours)
        if key.logoURL == nil || measure != nil {
            if Self.known.count > 200 { Self.known.removeAll() }
            Self.known[key] = look
        }
        let keepsLogo = shown?.key == key ? shown?.look.keepsLogo : nil
        withAnimation(animation) {
            shown = (key, HomeHeroLook(tone: look.tone, keepsLogo: keepsLogo ?? look.keepsLogo))
        }
    }
}

/// Puts the backdrop behind the page's scroll content and owns the look of the
/// text block, which both the shade and the hero's text follow.
///
/// On the scroll CONTENT, where it scrolls for free. Under a `heroTopInset` the
/// scroll view clips at its top edge (the « Bibliothèque » hub, whose pills are
/// pinned), so the stage goes on the scroll VIEW and `scroll` moves the image.
private struct HomeHeroStage: ViewModifier {
    let url: URL?
    let logoURL: URL?
    let hasHero: Bool
    let heroHeight: CGFloat
    let scroll: HomeHeroScroll?
    let textTop: CGFloat
    let showsGlyph: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.heroTopInset) private var topInset
    @Environment(\.seasonID) private var seasonID
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    @State private var model = HomeHeroLookModel()

    func body(content: Content) -> some View {
        let isLight = colorScheme == .light
        let key = HomeHeroLookModel.Key(
            url: url, logoURL: logoURL, isLight: isLight, heroHeight: heroHeight, topInset: topInset,
            surface: SeasonalThemeCatalogue.theme(id: seasonID)?.dark.surface ?? 0x0E0E0E
        )
        let tone: HeroTextTone = isLight ? model.tone(for: key) : .onDark
        content
            .environment(\.heroTextTone, tone)
            .environment(\.heroKeepsLogo, model.look(for: key)?.keepsLogo)
            .background(alignment: .top) {
                if hasHero {
                    HomeHeroBackdropFrame(shade: .resolve(isLight: isLight, tone: tone), heroHeight: heroHeight) {
                        if let url {
                            HeroBackdropImage(url: url)
                        } else {
                            BackdropFallbackView(showsGlyph: showsGlyph, glyphCenter: UnitPoint(x: 0.76, y: 0.4))
                        }
                    }
                    .modifier(HomeHeroFollowsScroll(scroll: scroll))
                    .contentReveal(step: 0)
                }
            }
            .task(id: key) {
                // In dark mode the logo alone depends on the image.
                guard logoURL != nil || (isLight && url != nil) else { return }
                await model.measure(
                    key, animation: CinemaMotion.gated(CinemaMotion.imageFade, enabled: motionEnabled)
                ) {
                    guard let logoURL else { return nil }
                    return await TitleLogoMeasure.load(
                        logoURL, in: CGSize(width: CinemaTVLayout.logoMaxWidth, height: CinemaTVLayout.logoHeight)
                    )
                } picture: { logoWidth in
                    guard let url else { return .fallback(isLight: isLight) }
                    return await Self.colours(url, key: key, textTop: textTop, logoWidth: logoWidth)
                } patience: {
                    try? await Task.sleep(for: .seconds(2))
                }
            }
    }

    private nonisolated static func colours(
        _ url: URL, key: HomeHeroLookModel.Key, textTop: CGFloat, logoWidth: CGFloat?
    ) async -> HomeHeroLook.Picture? {
        func zone(_ width: CGFloat) -> @Sendable (CGSize) -> CGRect? {
            { HomeHeroGeometry.sampleRect(imageSize: $0, heroHeight: key.heroHeight, topInset: key.topInset,
                                          textTop: textTop, width: width, isLight: key.isLight) }
        }
        guard let text = await HeroTextTone.average(url: url, sample: zone(CinemaTVLayout.homeHeroTextMaxWidth)) else { return nil }
        guard let logoWidth else { return .init(underText: text, underLogo: text) }
        return await HeroTextTone.average(url: url, sample: zone(logoWidth)).map { .init(underText: text, underLogo: $0) }
    }
}

/// The hero's text and buttons, the same block for Home, Films and Séries. The
/// buttons hold the foot; what stands above them gives way when it does not fit
/// (`HomeHeroFit`). The title is the work's logo when the server holds one.
struct TVHeroBlock<Pill: View, Meta: View, StateLine: View, Buttons: View>: View {
    let title: String
    let logoURL: URL?
    let rating: String?
    let overview: String?
    let height: CGFloat
    /// The button that entering the hero lands on: the main one (« Lecture »).
    let landsOn: FocusState<Bool>.Binding
    /// See `LibraryTVHero`, whose controls stand above the buttons' line.
    var reach = TVHeroReach()
    @ViewBuilder let pill: Pill
    @ViewBuilder let meta: Meta
    @ViewBuilder let stateLine: StateLine
    @ViewBuilder let buttons: Buttons

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.heroKeepsLogo) private var keepsLogo
    @State private var logo = TitleLogoState()

    var body: some View {
        // The type below reads `CinemaScale`: re-read with the setting.
        _ = themeManager.uiScale
        let phase = logo.phase(for: logoURL).judged(keepsLogo: keepsLogo)
        let overview = overview?.isEmpty == false ? overview : nil
        return VStack(alignment: .leading, spacing: CinemaTVLayout.homeHeroButtonsGap) {
            ViewThatFits(in: .vertical) {
                ForEach(HomeHeroFit.candidates(hasOverview: overview != nil, hasLogo: phase.takesLogoBox), id: \.self) { fit in
                    text(fit, phase: phase, overview: overview)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .homeHeroTextShadow()

            buttons
                // Discrete focus section so up-presses from Play / More Info
                // can escape the bottom-aligned overlay and reach the tab
                // bar instead of getting trapped inside the hero bounds.
                // Entering it (Down from the tab bar) lands on the main
                // button, whichever button sits under the focused tab.
                // Full width, so Up from ANY card of the row below reaches it:
                // only the first card sat under the buttons, the others'
                // beam found nothing and Up did nothing (user, 2026-10-25).
                .frame(maxWidth: reach.width, alignment: .leading)
                .defaultFocus(landsOn, true, priority: .userInitiated)
                .focusSection(reaching: reach)
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.bottom, CinemaTVLayout.homeHeroButtonsBottom)
        .frame(height: height)
        .homeHeroTone()
        .loadsTitleLogo(logoURL, into: $logo)
        .layoutBoundDynamicType()
    }

    private func text(_ fit: HomeHeroFit, phase: TitleLogoState.Phase, overview: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            pill
            HStack(spacing: CinemaSpacing.spacing2) {
                if let rating {
                    RatingBadge(rating: rating, heroFontSize: Self.metaFontSize * 0.85)
                }
                meta
                    .font(.system(size: Self.metaFontSize, weight: .medium))
                    .lineLimit(1)
            }
            .heroMetaStyle()

            if phase.takesLogoBox {
                TitleLogoView(image: phase.image, title: title,
                              height: CinemaTVLayout.logoHeight * fit.titleScale, maxWidth: CinemaTVLayout.logoMaxWidth)
                    .padding(.top, CinemaSpacing.spacing2)
            } else {
                Text(title)
                    .heroTitleStyle(size: CinemaScale.pt(72) * fit.titleScale, uppercase: true)
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(fit.titleLineLimit)
                    .padding(.top, CinemaSpacing.spacing1)
            }

            stateLine

            if fit.showsOverview, let overview {
                Text(overview)
                    .font(.system(size: CinemaScale.pt(18)))
                    .foregroundStyle(CinemaColor.onSurface.opacity(0.85))
                    .lineLimit(2)
                    .frame(maxWidth: CinemaTVLayout.homeHeroOverviewMaxWidth, alignment: .leading)
                    .padding(.top, CinemaSpacing.spacing3)
            }
        }
        .frame(maxWidth: CinemaTVLayout.homeHeroTextMaxWidth, alignment: .leading)
    }

    private static var metaFontSize: CGFloat { CinemaScale.pt(20) }
}

/// How far a focus section spreads past what it draws. Two groups of buttons on
/// two lines, one at each end of the hero, have no focus route between them:
/// while the focus is on one, the other's section comes to its line.
struct TVHeroReach: Equatable {
    var width: CGFloat = .infinity
    var up: CGFloat = 0
    var down: CGFloat = 0

    /// The hero's buttons, full width but while a control has the focus: Left
    /// finds them, and Down from the control passes beside them to the row.
    static func buttons(controlsFocused: Bool, heroHeight: CGFloat) -> Self {
        controlsFocused ? Self(width: CinemaTVLayout.homeHeroTextMaxWidth, up: heroHeight) : Self()
    }

    /// The controls: down to « Plus d'infos »' line while it has the focus.
    static func controls(infoFocused: Bool, heroHeight: CGFloat) -> Self {
        infoFocused ? Self(down: heroHeight - CinemaTVLayout.homeHeroButtonsBottom) : Self()
    }
}

extension View {
    /// A focus section over `reach`; the layout does not move.
    func focusSection(reaching reach: TVHeroReach) -> some View {
        padding(.top, reach.up).padding(.bottom, reach.down)
            .focusSection()
            .padding(.top, -reach.up).padding(.bottom, -reach.down)
    }
}

extension EnvironmentValues {
    /// What stands between the tab bar and the page's hero: 0, but in the
    /// « Bibliothèque » hub, whose pill row is pinned there.
    @Entry var heroTopInset: CGFloat = 0
    /// `HomeHeroLook.keepsLogo`, `nil` while it is measured.
    @Entry var heroKeepsLogo: Bool?
}

/// The hero's text and buttons take the dark-mode look over a dark image —
/// see `HeroTextTone`; always set, so a flip never rebuilds the buttons.
private struct HomeHeroTone: ViewModifier {
    @Environment(\.heroTextTone) private var tone
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, tone == .onDark ? .dark : colorScheme)
            .environment(\.accentOnDarkImage, tone == .onDark)
    }
}

/// The main button's label, the pair of the fill `CinemaTVButtonStyle` draws.
private struct HomeHeroMainButtonLabel: ViewModifier {
    @Environment(\.accentOnDarkImage) private var onDarkImage
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        content.foregroundStyle(themeManager.onAccentContainer(onDarkImage: onDarkImage))
    }
}

/// Light text keeps a soft shadow, for an image that is bright under it (more
/// in light mode, whose side shade is softer). On the text only, never on the
/// buttons: their focus animation would redraw it.
private struct HomeHeroTextShadow: ViewModifier {
    @Environment(\.heroTextTone) private var tone
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        let opacity = tone == .onDark ? (themeManager.darkModeEnabled ? 0.35 : 0.55) : 0
        content.shadow(color: .black.opacity(opacity), radius: 8, y: 2)
    }
}

/// The accent on the hero (« Reprendre ici »'s pill and state line). A season's
/// accent follows the APP's mode on tvOS (`ThemeManager.modeColor`): over a dark
/// image in light mode, Givre's night blue vanished — the text colour instead.
private struct HomeHeroAccent: ViewModifier {
    let accent: Color
    /// The same pill sits on the cards, which stand on the page.
    let onHero: Bool
    @Environment(\.heroTextTone) private var tone
    @Environment(ThemeManager.self) private var themeManager

    func body(content: Content) -> some View {
        let isOnImage = onHero && tone == .onDark && !themeManager.darkModeEnabled
        content.foregroundStyle(isOnImage ? CinemaColor.onSurface : accent)
    }
}

/// « Plus d'infos » over a light image: the light edge iOS gives it
/// (`HeroSecondaryButtonBackground`), on the button style's own fill.
private struct HeroSecondaryButtonEdge: ViewModifier {
    @Environment(\.heroTextTone) private var tone
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content.overlay {
            if tone == .standard, !isFocused {
                RoundedRectangle(cornerRadius: CinemaRadius.large)
                    .strokeBorder(CinemaColor.onSurface.opacity(HeroSecondaryButtonBackground.lightEdgeOpacity), lineWidth: 1)
            }
        }
    }
}

extension View {
    func homeHeroStage(
        url: URL?, logoURL: URL?, hasHero: Bool, heroHeight: CGFloat, scroll: HomeHeroScroll? = nil,
        textTop: CGFloat = 0, showsGlyph: Bool = true
    ) -> some View {
        modifier(HomeHeroStage(url: url, logoURL: logoURL, hasHero: hasHero, heroHeight: heroHeight, scroll: scroll,
                               textTop: textTop, showsGlyph: showsGlyph))
    }

    /// Feeds `scroll` from the scroll view this is put on. Nothing moves once
    /// the image has left the screen.
    func tracksHeroScroll(_ scroll: HomeHeroScroll) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            min(geometry.contentOffset.y + geometry.contentInsets.top, CinemaTVLayout.screenSize.height)
        } action: { _, offset in
            scroll.offset = offset
        }
    }

    func homeHeroTone() -> some View { modifier(HomeHeroTone()) }
    func homeHeroTextShadow() -> some View { modifier(HomeHeroTextShadow()) }
    func homeHeroAccent(_ accent: Color, onHero: Bool = true) -> some View {
        modifier(HomeHeroAccent(accent: accent, onHero: onHero))
    }
    func homeHeroMainButtonLabel() -> some View { modifier(HomeHeroMainButtonLabel()) }
    func heroSecondaryButtonEdge() -> some View { modifier(HeroSecondaryButtonEdge()) }
}
#endif
