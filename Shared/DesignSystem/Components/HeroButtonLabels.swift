import SwiftUI

#if os(tvOS)
private let heroButtonLabelPadding = CinemaSpacing.spacing4
#else
private let heroButtonLabelPadding = CinemaSpacing.spacing2
#endif

/// The labels of a hero's two buttons, on Home, Films and Séries: « Lecture »
/// (or « Reprendre ici ») and « Plus d'infos ». The button, its width and its
/// style stay the page's.
struct HeroPlayLabel: View {
    let title: String
    let fontSize: CGFloat
    /// iOS, for a button at its own width (`.fixedSize`): never narrower.
    var minWidth: CGFloat?
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            Text(title)
                .font(.system(size: fontSize, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Image(systemName: "play.fill")
                .font(.system(size: fontSize - 2, weight: .bold))
        }
        #if os(tvOS)
        .homeHeroMainButtonLabel()
        #else
        .foregroundStyle(themeManager.onAccentContainer)
        #endif
        .frame(minWidth: minWidth.map { $0 - 2 * CinemaSpacing.spacing4 }, maxWidth: .infinity)
        .padding(.vertical, heroButtonLabelPadding)
        .padding(.horizontal, CinemaSpacing.spacing4)
        #if os(iOS)
        .background(themeManager.accentContainer)
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        #endif
    }
}

struct HeroInfoLabel: View {
    let fontSize: CGFloat
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        // « Plus d'infos », or the ⓘ alone when it does not fit (« Reprendre
        // ici » at 130 % text) — a truncated « Plus… » said nothing (user,
        // 2026-10-27). The link keeps its accessibility label.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CinemaSpacing.spacing2) {
                Text(loc.localized("action.moreInfo"))
                    .font(.system(size: fontSize, weight: .bold))
                    .lineLimit(1)
                Image(systemName: "info.circle")
                    .font(.system(size: fontSize - 2, weight: .bold))
            }
            Image(systemName: "info.circle")
                .font(.system(size: fontSize, weight: .bold))
        }
        .foregroundStyle(CinemaColor.onSurface)
        .padding(.vertical, heroButtonLabelPadding)
        .padding(.horizontal, CinemaSpacing.spacing4)
        #if os(iOS)
        .heroSecondaryButtonBackground()
        #else
        .heroSecondaryButtonEdge()
        #endif
    }
}
