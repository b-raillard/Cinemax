import SwiftUI
import CinemaxKit

/// The hero of the « TV » tab: the channel `LiveTvPage.build` picks in the
/// page's order (R5, owner 11/12 — the first airing a programme with an
/// image, else the first airing anything, else the first) and what airs on
/// it now. Built like `LibraryHeroSection` — a `Color.clear`
/// sizing driver with the image and the text as overlays, the same light-mode
/// treatment (`heroAdaptiveText`), the same picture layer (iOS:
/// `PhoneHeroPicture`, from the top edge of the iPhone's screen; tvOS: the
/// full-screen `homeHeroStage`, hung from the page by `LiveTvScreen`)
/// and the same button pair as Home's hero, so the tab reads as a neighbour of
/// Accueil and the libraries.
///
/// Backdrop (`LiveTvHeroBackdrop`, owner 10/12): the programme's image, else
/// the CHANNEL — its logo (or its name) on a plate centred above the text
/// (`LiveChannelHeroPlate`, on the fallback's ground without its film glyph).
///
/// Text block: logo (over a programme's image only — otherwise the plate
/// already shows it), « EN DIRECT » (accent), the programme's title (the
/// channel's name without a guide), « 20:30 – 22:05 » + progress (nothing
/// without a guide); ONE VoiceOver header. Buttons: « Regarder » (a
/// `PlayLink`), « Programme de la chaîne » (« Programme » when it does not
/// fit) and, on tvOS only, « Toutes les chaînes » and « Rechercher » (on iOS
/// they are toolbar items — Conflict C6).
struct LiveTvHeroSection: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    #if os(tvOS)
    @FocusState private var watchFocused: Bool
    #endif
    /// The text column's height (padding included): the plate gets the room
    /// above it.
    @State private var textHeight: CGFloat = 0

    let tile: LiveTvTile
    let navigation: LiveChannelNavigationResult
    let provider: LiveChannelProvider
    let onSchedule: () -> Void
    /// tvOS: the third hero button. `nil` hides it (iOS: the toolbar carries it).
    let onAllChannels: (() -> Void)?
    /// tvOS: the fourth, « Rechercher ». `nil` hides it (iOS: the toolbar).
    var onSearch: (() -> Void)?
    /// What the bars take: the iPhone's picture runs up behind them. 0 on iPad
    /// and Apple TV.
    var topInset: CGFloat = 0

    /// The « EN DIRECT » pill's opacity — the missing-title card's
    /// (`liveBadgeReadsOverAnyHero` checks the accent on it over a black and a
    /// white image, both modes).
    static let badgePillOpacity = MissingTitleCard.badgePillOpacity
    /// iOS: the buttons' padding alone made them ≈ 41 pt tall.
    private static let minimumTouchTarget: CGFloat = 44

    var body: some View {
        // Layout-bound — see `CinemaDynamicType`.
        heroBody.layoutBoundDynamicType()
    }

    /// The hero is AT LEAST its clamped height (iOS: a fraction of the
    /// viewport — a short window keeps the rows below reachable) and grows to
    /// hold its text: the text column is laid out IN the hero, not in an
    /// overlay. As an overlay taller than a landscape iPhone's hero (a
    /// programme adds the « 14:30 – 15:00 » line), the column grew past the
    /// hero's top and « EN DIRECT » landed in the navigation bar, under the
    /// avatar. The channel's plate (no programme image) takes only the room
    /// the column leaves above it (`textHeight`), so it can never push the
    /// text out either.
    private var heroBody: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(maxWidth: .infinity)
                #if os(tvOS)
                .frame(height: CinemaTVLayout.heroHeight)
                #else
                .containerRelativeFrame(.vertical) { length, _ in
                    min(heroHeight, length * 0.62)
                }
                #endif
            textColumn
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
        }
        #if os(iOS)
        .background {
            // Without an image the channel is drawn above the text instead
            // (`channelPlate`): the film glyph said nothing.
            PhoneHeroPicture(url: imageURL, topInset: topInset, foot: textBottomPadding) { BackdropFallbackView(showsGlyph: false) }
        }
        #endif
        .overlay(alignment: .bottomLeading) {
            if !backdrop.showsLogoTile {
                channelPlate
                    .padding(.horizontal, heroPadding)
                    .padding(.bottom, textHeight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
    }

    /// « EN DIRECT », the title, the time line and the buttons, padded.
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: contentSpacing) {
            infoBlock
            buttons
        }
        .padding(.top, contentSpacing)
        .padding(.horizontal, heroPadding)
        .padding(.bottom, textBottomPadding)
        .frame(maxWidth: .infinity, alignment: .bottomLeading)
        #if os(tvOS)
        .homeHeroTone()
        #else
        .heroAdaptiveText(backdropURL: imageURL, topExtension: topInset)
        #endif
    }

    // MARK: - Text

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: contentSpacing) {
            HStack(spacing: CinemaSpacing.spacing3) {
                if backdrop.showsLogoTile {
                    LiveChannelLogoTile(name: tile.channel.name, logoURL: logoURL,
                                        initialsFont: .system(size: logoInitialsSize, weight: .bold),
                                        cornerRadius: CinemaRadius.medium, logoInset: 0.1)
                        .frame(width: logoSide)
                }
                liveBadge
            }

            Text(title)
                .heroTitleStyle(size: titleSize, uppercase: true)
                .foregroundStyle(CinemaColor.onSurface)
                .lineLimit(2)

            if let range = timeRange {
                HStack(spacing: CinemaSpacing.spacing3) {
                    Text(range.text)
                        .font(.system(size: metaFontSize, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                    if let progress = tile.progress {
                        ProgressBarView(progress: progress)
                            .frame(width: progressWidth)
                    }
                }
                .heroMetaStyle()
            }
        }
        #if os(tvOS)
        .homeHeroTextShadow()
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heroAccessibilityLabel)
        .accessibilityAddTraits(.isHeader)
    }

    /// « EN DIRECT » in the accent, on its own pill: small accent text straight
    /// on the image fell to 1.4–2.7:1 over a mid-tone backdrop in iOS light
    /// mode, where the hero draws no shade. The pill is the missing-title
    /// card's (`surfaceContainerLowest` at `badgePillOpacity`). No border. Spoken through the
    /// hero's one label (« TV en direct, … »), so no label of its own.
    private var liveBadge: some View {
        HStack(spacing: CinemaSpacing.spacing1) {
            Circle()
                .frame(width: badgeDotSide, height: badgeDotSide)
            Text(loc.localized("player.live.badge"))
                .font(.system(size: metaFontSize, weight: .bold))
                .tracking(0.6)
                .lineLimit(1)
        }
        #if os(tvOS)
        .homeHeroAccent(themeManager.accent)
        #else
        .foregroundStyle(themeManager.accent)
        #endif
        .padding(.horizontal, CinemaSpacing.spacing2)
        .padding(.vertical, CinemaSpacing.spacing1)
        .background(Capsule().fill(CinemaColor.surfaceContainerLowest.opacity(Self.badgePillOpacity)))
    }

    /// The channel's logo — or its name — when the programme has no image:
    /// ABOVE the text column, in the room it leaves (`textHeight`), never
    /// under it (a short hero — iPhone in landscape — leaves too little and
    /// shows the ground alone).
    private var channelPlate: some View {
        LiveChannelHeroPlate(name: tile.channel.name, logoURL: plateLogoURL,
                             nameFont: .system(size: plateNameSize, weight: .bold),
                             maxHeight: plateMaxHeight)
            .padding(.top, plateTopInset)
    }

    // MARK: - Buttons

    private var buttons: some View {
        HStack(spacing: buttonSpacing) {
            PlayLink(
                itemId: tile.channel.id,
                title: LiveChannelNavigation.title(for: tile.channel),
                previousEpisode: navigation.previous,
                nextEpisode: navigation.next,
                episodeNavigator: navigation.navigator,
                liveChannels: provider
            ) {
                HStack(spacing: CinemaSpacing.spacing2) {
                    Text(loc.localized("liveTv.watch"))
                        .font(.system(size: buttonFontSize, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "play.fill")
                        .font(.system(size: buttonFontSize - 2, weight: .bold))
                }
                #if os(tvOS)
                .homeHeroMainButtonLabel()
                #else
                .foregroundStyle(themeManager.onAccentContainer)
                #endif
                .frame(maxWidth: .infinity)
                .padding(.vertical, buttonVerticalPadding)
                .padding(.horizontal, CinemaSpacing.spacing4)
                #if os(iOS)
                .frame(minHeight: Self.minimumTouchTarget)
                .background(themeManager.accentContainer)
                .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                #endif
            }
            #if os(tvOS)
            .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .accent))
            .focused($watchFocused)
            #else
            .buttonStyle(.plain)
            #endif
            .frame(width: playButtonWidth)
            // The visible label first (label-in-name), then what it plays.
            .accessibilityLabel("\(loc.localized("liveTv.watch")), \(tile.channel.name)")

            secondaryButton(action: onSchedule) {
                // « Programme de la chaîne », or « Programme » when it does
                // not fit — a short label, never a truncated one.
                ViewThatFits(in: .horizontal) {
                    secondaryLabel(loc.localized("liveTv.schedule"), icon: "calendar")
                    secondaryLabel(loc.localized("liveTv.schedule.short"), icon: "calendar")
                    Image(systemName: "calendar")
                        .font(.system(size: buttonFontSize, weight: .bold))
                }
            }
            .accessibilityLabel(loc.localized("liveTv.schedule"))

            #if os(tvOS)
            if let onAllChannels {
                secondaryButton(action: onAllChannels) {
                    secondaryLabel(loc.localized("liveTv.allChannels"), icon: "list.bullet")
                }
                .accessibilityLabel(loc.localized("liveTv.allChannels"))
            }
            if let onSearch {
                secondaryButton(action: onSearch) {
                    secondaryLabel(loc.localized("liveTv.search"), icon: "magnifyingglass")
                }
                .accessibilityLabel(loc.localized("liveTv.search"))
            }
            #endif
        }
        #if os(tvOS)
        // One full-width section that lands on « Regarder » — Home's hero
        // focus RULE (`docs/rules/home.md`), as a pattern: Down from the tab
        // bar picks the main button whichever button sits under the tab, and
        // Up from any card of the row below reaches the buttons.
        .frame(maxWidth: .infinity, alignment: .leading)
        .defaultFocus($watchFocused, true, priority: .userInitiated)
        .focusSection()
        #endif
    }

    private func secondaryButton<Label: View>(
        action: @escaping () -> Void, @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .foregroundStyle(CinemaColor.onSurface)
                .padding(.vertical, buttonVerticalPadding)
                .padding(.horizontal, CinemaSpacing.spacing4)
                #if os(iOS)
                .frame(minHeight: Self.minimumTouchTarget)
                .heroSecondaryButtonBackground()
                #else
                .heroSecondaryButtonEdge()
                #endif
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
        .fixedSize()
        #else
        .buttonStyle(.plain)
        // Gives way beside « Regarder » instead of running off the edge.
        .fixedSize(horizontal: false, vertical: true)
        #endif
    }

    private func secondaryLabel(_ text: String, icon: String) -> some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            Text(text)
                .font(.system(size: buttonFontSize, weight: .bold))
                .lineLimit(1)
            Image(systemName: icon)
                .font(.system(size: buttonFontSize - 2, weight: .bold))
        }
    }

    // MARK: - Data

    private var title: String { tile.programme?.title ?? tile.channel.name }

    private var backdrop: LiveTvHeroBackdrop { LiveTvHeroBackdrop.resolve(tile) }

    /// The programme's Primary image; nil without one (the channel's plate is
    /// drawn).
    private var imageURL: URL? { Self.imageURL(tile, builder: appState.imageBuilder) }

    static func imageURL(_ tile: LiveTvTile, builder: ImageURLBuilder) -> URL? {
        guard LiveTvHeroBackdrop.resolve(tile) == .programmeImage, let programme = tile.programme,
              let tag = programme.imageTag else { return nil }
        return builder.imageURL(itemId: programme.id, imageType: .primary,
                                              maxWidth: ImageURLBuilder.backdropPixelWidth, tag: tag)
    }

    private var logoURL: URL? { channelLogoURL(maxWidth: 240) }

    /// The plate's logo: up to ~530 pt wide on Apple TV (@2x), ~355 pt on
    /// iPad (@2x) — `maxWidth` is a cap, a smaller logo comes as it is.
    private var plateLogoURL: URL? { channelLogoURL(maxWidth: 1080) }

    private func channelLogoURL(maxWidth: Int) -> URL? {
        tile.channel.logoTag.map {
            appState.imageBuilder.imageURL(itemId: tile.channel.id, imageType: .primary, maxWidth: maxWidth, tag: $0)
        }
    }

    /// « 20:30 – 22:05 » and its spoken twin — only with a programme whose
    /// two bounds are known.
    private var timeRange: (text: String, spoken: String)? {
        guard let start = tile.programme?.start, let end = tile.programme?.end else { return nil }
        // The app's language, the device's region (`loc.locale`).
        let style = Date.FormatStyle(date: .omitted, time: .shortened).locale(loc.locale)
        let startText = start.formatted(style)
        let endText = end.formatted(style)
        return (String(format: loc.localized("liveTv.timeRange"), startText, endText),
                String(format: loc.localized("liveTv.hero.range.a11y"), startText, endText))
    }

    /// « TV en direct, Ciné Premier, Tears of Steel, de 20:30 à 22:05 ».
    private var heroAccessibilityLabel: String {
        let parts = [tile.channel.name, tile.programme?.title, timeRange?.spoken]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return String(format: loc.localized("liveTv.hero.a11y"), parts.joined(separator: ", "))
    }

    // MARK: - Metrics

    #if os(iOS)
    private var form: AdaptiveLayout.Form { AdaptiveLayout.form(horizontalSizeClass: sizeClass) }
    private var heroHeight: CGFloat { AdaptiveLayout.heroHeight(for: form) }
    #endif

    private var heroPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: form)
        #endif
    }

    private var textBottomPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.liveHeroButtonsBottom
        #else
        heroPadding + CinemaSpacing.spacing6
        #endif
    }

    private var contentSpacing: CGFloat {
        #if os(tvOS)
        16
        #else
        10
        #endif
    }

    private var titleSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(72)
        #else
        CinemaScale.pt(20)
        #endif
    }

    private var metaFontSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(16)
        #else
        CinemaScale.pt(13)
        #endif
    }

    private var logoSide: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(64)
        #else
        CinemaScale.pt(44)
        #endif
    }

    private var logoInitialsSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(22)
        #else
        CinemaScale.pt(15)
        #endif
    }

    private var badgeDotSide: CGFloat { CinemaScale.pt(8) }

    /// Raw points, like the hero's height: the plate is geometry, not type.
    private var plateMaxHeight: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.liveHeroPlateMaxHeight
        #else
        form == .regular ? 200 : 140
        #endif
    }

    /// Clear of the tvOS tab bar; a breath under the iOS navigation bar.
    private var plateTopInset: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.liveHeroPlateTop
        #else
        CinemaSpacing.spacing4
        #endif
    }

    private var plateNameSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(48)
        #else
        CinemaScale.pt(28)
        #endif
    }

    private var progressWidth: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(200)
        #else
        CinemaScale.pt(120)
        #endif
    }

    private var playButtonWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.heroPlayButtonWidth
        #else
        160
        #endif
    }

    private var buttonFontSize: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.ctaLabelFontSize
        #else
        CinemaScale.pt(16)
        #endif
    }

    private var buttonVerticalPadding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing4
        #else
        CinemaSpacing.spacing2
        #endif
    }

    private var buttonSpacing: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing5
        #else
        12
        #endif
    }
}
