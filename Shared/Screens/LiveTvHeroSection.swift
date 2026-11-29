import SwiftUI
import CinemaxKit

/// The hero of the « TV » tab: the first channel of the page's order (R5) and
/// what airs on it now. Built like `LibraryHeroSection` — a `Color.clear`
/// sizing driver with the image and the text as overlays, the same light-mode
/// treatment (`heroBackdropBleed(clearInLightMode: true)` + `heroAdaptiveText`)
/// and the same button pair as Home's hero, so the tab reads as a neighbour of
/// Accueil and the libraries.
///
/// Text block: logo, « EN DIRECT » (accent), the programme's title (the
/// channel's name without a guide), « 20:30 – 22:05 » + progress (nothing
/// without a guide); ONE VoiceOver header. Buttons: « Regarder » (a
/// `PlayLink`), « Programme de la chaîne » (« Programme » when it does not
/// fit) and, on tvOS only, « Toutes les chaînes » (on iOS it is the toolbar
/// item — Conflict C6).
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

    let tile: LiveTvTile
    let navigation: LiveChannelNavigationResult
    let provider: LiveChannelProvider
    let onSchedule: () -> Void
    /// tvOS: the third hero button. `nil` hides it (iOS: the toolbar carries it).
    let onAllChannels: (() -> Void)?

    var body: some View {
        // Layout-bound — see `CinemaDynamicType`.
        heroBody.layoutBoundDynamicType()
    }

    private var heroBody: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            #if os(tvOS)
            .frame(height: CinemaTVLayout.heroHeight)
            #else
            .containerRelativeFrame(.vertical) { length, _ in
                min(heroHeight, length * 0.62)
            }
            #endif
            .overlay {
                Group {
                    if let url = imageURL {
                        HeroBackdropImage(url: url)
                            .accessibilityHidden(true)
                    } else {
                        BackdropFallbackView()
                    }
                }
                .heroBackdropBleed(clearInLightMode: true)
            }
            .overlay { SeasonalHeroFrost() }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: contentSpacing) {
                    infoBlock
                    buttons
                }
                .padding(.horizontal, heroPadding)
                .padding(.bottom, heroPadding + CinemaSpacing.spacing6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .clipped()
                .heroAdaptiveText(backdropURL: imageURL)
            }
    }

    // MARK: - Text

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: contentSpacing) {
            HStack(spacing: CinemaSpacing.spacing3) {
                LiveChannelLogoTile(name: tile.channel.name, logoURL: logoURL,
                                    initialsFont: .system(size: logoInitialsSize, weight: .bold),
                                    cornerRadius: CinemaRadius.medium, logoInset: 0.1)
                    .frame(width: logoSide)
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heroAccessibilityLabel)
        .accessibilityAddTraits(.isHeader)
    }

    private var liveBadge: some View {
        HStack(spacing: CinemaSpacing.spacing1) {
            Circle()
                .fill(themeManager.accent)
                .frame(width: badgeDotSide, height: badgeDotSide)
            Text(loc.localized("player.live.badge"))
                .font(.system(size: metaFontSize, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(themeManager.accent)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.localized("player.live.badge.a11y"))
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
                .foregroundStyle(themeManager.onAccentContainer)
                .frame(maxWidth: .infinity)
                .padding(.vertical, buttonVerticalPadding)
                .padding(.horizontal, CinemaSpacing.spacing4)
                #if os(iOS)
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
                .heroSecondaryButtonBackground()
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

    /// The programme's Primary image; nil without one (the fallback is drawn).
    private var imageURL: URL? {
        guard let programme = tile.programme, let tag = programme.imageTag else { return nil }
        return appState.imageBuilder.imageURL(itemId: programme.id, imageType: .primary,
                                              maxWidth: ImageURLBuilder.backdropPixelWidth, tag: tag)
    }

    private var logoURL: URL? {
        tile.channel.logoTag.map {
            appState.imageBuilder.imageURL(itemId: tile.channel.id, imageType: .primary, maxWidth: 240, tag: $0)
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
                String(format: loc.localized("player.live.programme.a11y"), startText, endText))
    }

    /// « TV en direct, Ciné Premier, Tears of Steel, Programme, de 20:30 à 22:05 ».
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
