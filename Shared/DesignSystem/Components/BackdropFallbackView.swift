import SwiftUI
import CinemaxKit

/// Painted in place of a backdrop when Jellyfin has no `Backdrop` image for the
/// item. A single large `film` SF Symbol centered on `surfaceContainerLow`, with
/// a soft accent radial wash from the top-trailing corner. Designed to sit
/// underneath `CinemaGradient.heroOverlay` (the bottom fade keeps title/buttons
/// legible — same visual contract as a real backdrop). A season whose light
/// mode stands on a winter sky (« Givre ») paints that sky here instead: its
/// `surfaceContainerLow` is snow, and a hero of snow read as a white page
/// (recette 2026-11-21, C2). `showsGlyph: false` keeps the ground alone — the
/// TV hero draws its channel on it instead (`LiveChannelHeroPlate`).
struct BackdropFallbackView: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.seasonID) private var seasonID
    @Environment(\.redactionReasons) private var redactionReasons

    var showsGlyph = true
    /// Where the glyph's centre sits — moved to the right on the Apple TV's
    /// full-screen Home hero, whose text would run over it.
    var glyphCenter = UnitPoint(x: 0.5, y: 0.35)

    var body: some View {
        // The hero of a page's placeholder (`asPlaceholder`): the backdrop is
        // on its way, not missing.
        if redactionReasons.contains(.placeholder) {
            SkeletonBlock(cornerRadius: 0)
        } else {
            fallback
        }
    }

    private var fallback: some View {
        GeometryReader { proxy in
            ZStack {
                if colorScheme == .light, SeasonalThemeCatalogue.theme(id: seasonID)?.backdrop == .winterSky {
                    SeasonalWinterSky()
                } else {
                    CinemaColor.surfaceContainerLow
                }

                RadialGradient(
                    colors: [themeManager.accent.opacity(accentOpacity), .clear],
                    center: .topTrailing,
                    startRadius: 0,
                    endRadius: max(proxy.size.width, proxy.size.height) * 0.9
                )
                .blendMode(.plusLighter)
                .allowsHitTesting(false)

                // Center the glyph in the *visible* area (above title/buttons),
                // not the backdrop's geometric center. The bottom ~30% is reserved
                // for the title VStack + heroOverlay's opaque surface fade, so
                // anchoring at 35% of the height puts the icon in the upper-middle
                // of what the user actually sees on every form factor.
                if showsGlyph {
                    Image(systemName: "film")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(iconColor)
                        .opacity(iconOpacity)
                        .frame(
                            width: min(proxy.size.width, proxy.size.height) * 0.42,
                            height: min(proxy.size.width, proxy.size.height) * 0.42
                        )
                        .position(x: proxy.size.width * glyphCenter.x, y: proxy.size.height * glyphCenter.y)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private var iconColor: Color {
        colorScheme == .dark ? .white : .black
    }

    private var iconOpacity: Double {
        colorScheme == .dark ? 0.10 : 0.09
    }

    private var accentOpacity: Double {
        colorScheme == .dark ? 0.16 : 0.10
    }
}
