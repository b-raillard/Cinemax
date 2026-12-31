import SwiftUI
import UIKit

// MARK: - Dynamic Color Helper

extension Color {
    /// Resolves to `dark` hex when the trait collection is dark, otherwise `light` hex —
    /// or, for a token a season covers (`season:`), to the active season's value
    /// (`SeasonTrait`, set on the scene by `SeasonTraitApplier`). The scheme is set at
    /// the root via `.preferredColorScheme(themeManager.colorScheme)` in AppNavigation,
    /// so the UITraitCollection propagates to every UIHostingController automatically.
    static func dynamic(light: UInt, dark: UInt, season token: SeasonToken? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            let season = token == nil ? nil : SeasonalThemeCatalogue.theme(id: traits[SeasonTrait.self])
            return UIColor(hexInt: SeasonalColor.resolve(
                light: light, dark: dark, token: token,
                isDark: traits.userInterfaceStyle != .light, season: season
            ))
        })
    }
}

private extension UIColor {
    convenience init(hexInt hex: UInt, alpha: CGFloat = 1.0) {
        self.init(
            red:   CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >>  8) & 0xFF) / 255.0,
            blue:  CGFloat( hex        & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

// MARK: - Color Tokens

// NB: a few tokens (`surfaceBright`, `onBackground`, `primaryDim`,
// `secondaryContainer`, `onErrorContainer`) currently have no call sites —
// they are kept deliberately for palette completeness (Material-style roles)
// so new surfaces don't mint ad-hoc colors.
enum CinemaColor {
    // Surface hierarchy
    static let surface                 = Color.dynamic(light: 0xF7F7F8, dark: 0x0E0E0E, season: .surface)
    static let surfaceContainerLowest  = Color.dynamic(light: 0xFFFFFF, dark: 0x000000, season: .surfaceContainerLowest)
    static let surfaceContainerLow     = Color.dynamic(light: 0xF1F1F2, dark: 0x131313, season: .surfaceContainerLow)
    static let surfaceContainer        = Color.dynamic(light: 0xEAEAEC, dark: 0x191A1A, season: .surfaceContainer)
    static let surfaceContainerHigh    = Color.dynamic(light: 0xE2E2E5, dark: 0x1F2020, season: .surfaceContainerHigh)
    static let surfaceContainerHighest = Color.dynamic(light: 0xD9D9DD, dark: 0x252626, season: .surfaceContainerHighest)
    static let surfaceVariant          = Color.dynamic(light: 0xE2E2E5, dark: 0x252626, season: .surfaceVariant)

    // Text
    static let onSurface        = Color.dynamic(light: 0x14161A, dark: 0xE7E5E4, season: .onSurface)
    static let onSurfaceVariant = Color.dynamic(light: 0x55585E, dark: 0xACABAA, season: .onSurfaceVariant)
    /// Tertiary TEXT — card subtitles and detail lines. `outline` is a stroke
    /// colour and read 2.0:1 as text in light mode (4.2:1 in dark); this one
    /// clears 4.5:1 on `surface` in both (4.8 / 5.8). Audit §5, lot 9.
    static let onSurfaceMuted = Color.dynamic(light: 0x6B6E74, dark: 0x8E8D8D, season: .onSurfaceMuted)

    // Primary
    static let primary = Color.dynamic(light: 0x3A3B3D, dark: 0xC6C6C7)

    // Secondary
    static let secondary          = Color.dynamic(light: 0x55585E, dark: 0x9D9E9E)

    // Outline
    static let outline        = Color.dynamic(light: 0xB0B1B5, dark: 0x767575, season: .outline)
    static let outlineVariant = Color.dynamic(light: 0xCFD0D3, dark: 0x484848, season: .outlineVariant)

    // Error
    static let error            = Color.dynamic(light: 0xC0392B, dark: 0xEE7D77)
    static let errorContainer   = Color.dynamic(light: 0xFADBD8, dark: 0x7F2927)
    static let onErrorContainer = Color.dynamic(light: 0x7B1A12, dark: 0xFF9993)

    // Success — TEXT as well as a dot (« Arrivée dans ta bibliothèque »,
    // « Cet appareil », the server badge). Clears 4.5:1 on `surface` …
    // `surfaceContainerHigh` and on the badge's own 12 % tint over them, in
    // both modes (light was #1F9D45, 2.72:1 on `surfaceContainerHigh` —
    // audit 2026-11-13, UX-02).
    static let success = Color.dynamic(light: 0x14672D, dark: 0x34C759)

    // Warning — amber TEXT for something to look into (a report's problem
    // line, Réglages → Seerr → Signalements). Clears 4.5:1 on `surface` and
    // `surfaceContainerHigh` in both modes (light 5.8 / 4.8, dark 10.7 / 9.0).
    static let warning = Color.dynamic(light: 0x8F5300, dark: 0xF5B54A)

    // Founder « gold » — the founder tier's material (Settings logo ring and
    // medal, membership card, « Votre niveau » chip). A foil, so the card
    // keeps its stops in both modes; only the INK used on the page surface
    // darkens in light mode, to stay readable there.
    static let founderGoldDeep  = Color.dynamic(light: 0x3B2A0E, dark: 0x3B2A0E)
    static let founderGold      = Color.dynamic(light: 0x8C6A26, dark: 0x8C6A26)
    static let founderGoldLight = Color.dynamic(light: 0xE2C27A, dark: 0xE2C27A)
    /// Text and emblems ON the gold card / medal.
    static let onFounderGold    = Color.dynamic(light: 0x3A2806, dark: 0x3A2806)
    static let onFounderCard    = Color.dynamic(light: 0xFFF8E8, dark: 0xFFF8E8)
    /// Gold text on the page surface (the chip).
    static let founderGoldInk   = Color.dynamic(light: 0x7A5A1E, dark: 0xE8C77A)
    /// The Settings logo's ring and glow: the pale foil vanished on the light
    /// page (recette 2026-10-13), so light mode takes a richer gold.
    static let founderGoldRing = Color.dynamic(light: 0xC0902E, dark: 0xE2C27A)
    /// The founder name's pale metallic top, and its wordmark.
    static let founderGoldPale  = Color.dynamic(light: 0xFFF3D0, dark: 0xFFF3D0)
    static let founderGoldMark  = Color.dynamic(light: 0xF6E2B0, dark: 0xF6E2B0)

    // The tier material's graphite (`ProTierMaterial`) — a material, so the
    // same dark stops in both modes, like the gold foil above.
    static let titaniumDeep  = Color.dynamic(light: 0x141517, dark: 0x141517)
    /// The free tier's ground, lightest stop.
    static let titaniumPlain = Color.dynamic(light: 0x1E1F21, dark: 0x1E1F21)
    /// Light and shade mixed into the accent for the metal's highlights.
    static let metalLight    = Color.dynamic(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let metalShade    = Color.dynamic(light: 0x000000, dark: 0x000000)
    /// Text on the dark titanium cards.
    static let onTitanium        = Color.dynamic(light: 0xF2F2F2, dark: 0xF2F2F2)
    static let onTitaniumVariant = Color.dynamic(light: 0xB9B8B6, dark: 0xB9B8B6)
}

// MARK: - Global UI Scale

/// Global UI text scale. Backed by `SettingsKey.uiScale` (set via ThemeManager.uiScale).
/// All CinemaFont methods and explicit CinemaScale.pt() calls read this at view-render time.
/// `factor` registers `revision` with Observation, so every body that computed a size is
/// redrawn when the scale changes — a card reads no `ThemeManager`, and kept the old size
/// beside its own row's new title (recette 2026-12-31).
enum CinemaScale {
    /// Counts the scale's changes; only ever moved by `invalidateFactorCache()`. Apart from
    /// `cachedFactor`, which `factor` fills WHILE a body runs — observed, that write would
    /// invalidate the very view reading it. Unchecked: main-actor-only access, like the cache.
    @Observable
    final class Revision: @unchecked Sendable {
        fileprivate(set) var value = 0
    }
    private static let revision = Revision()

    /// Cached factor — `factor` sits on the hot path of every CinemaFont token
    /// and `pt()` call (dozens-to-hundreds of reads per body evaluation during
    /// scrolls), so don't pay a CFPreferences lookup each time. Invalidated by
    /// `ThemeManager.uiScale`'s setter (the single writer).
    /// Main-actor-render-only access.
    nonisolated(unsafe) private static var cachedFactor: CGFloat?

    /// Reads the persisted scale factor. Default 1.0 (= 100%).
    /// On tvOS a 1.4× base multiplier is applied on top, since base sizes
    /// are defined for iOS (~10 pt/m) but tvOS is viewed from ~3 m away.
    static var factor: CGFloat {
        _ = revision.value
        if let cachedFactor { return cachedFactor }
        let stored = UserDefaults.standard.object(forKey: SettingsKey.uiScale) as? Double
            ?? SettingsKey.Default.uiScale
        #if os(tvOS)
        let resolved = CGFloat(stored) * 1.4
        #else
        let resolved = CGFloat(stored)
        #endif
        cachedFactor = resolved
        return resolved
    }

    /// Must be called after every `SettingsKey.uiScale` write
    /// (`ThemeManager.uiScale` is the only writer).
    static func invalidateFactorCache() {
        cachedFactor = nil
        revision.value += 1
    }

    /// Returns a point size multiplied by the global scale factor.
    static func pt(_ size: CGFloat) -> CGFloat { (size * factor).rounded() }
}

// MARK: - Typography

enum CinemaFont {
    static func display(_ size: DisplaySize = .medium) -> Font {
        switch size {
        case .large: .system(size: CinemaScale.pt(56), weight: .heavy, design: .default)
        case .medium: .system(size: CinemaScale.pt(45), weight: .heavy, design: .default)
        case .small: .system(size: CinemaScale.pt(36), weight: .bold, design: .default)
        }
    }

    static func headline(_ size: HeadlineSize = .medium) -> Font {
        switch size {
        case .large: .system(size: CinemaScale.pt(32), weight: .bold, design: .default)
        case .medium: .system(size: CinemaScale.pt(28), weight: .bold, design: .default)
        case .small: .system(size: CinemaScale.pt(24), weight: .semibold, design: .default)
        }
    }

    static var body: Font { .system(size: CinemaScale.pt(17), weight: .regular) }
    static var bodyLarge: Font { .system(size: CinemaScale.pt(19), weight: .regular) }

    static func label(_ size: LabelSize = .medium) -> Font {
        switch size {
        case .large: .system(size: CinemaScale.pt(19), weight: .medium)
        case .medium: .system(size: CinemaScale.pt(16), weight: .medium)
        case .small: .system(size: CinemaScale.pt(14), weight: .medium)
        }
    }

    // MARK: - Dynamic Type-aware variants
    //
    // The methods above return *fixed-size* `.system(size:)` fonts which do NOT
    // respond to the user's OS-level text-size preference (Settings > Display &
    // Brightness > Text Size on iOS, or system accessibility text scaling).
    //
    // The variants below layer `UIFontMetrics` on top of the existing
    // `CinemaScale.factor` so the final size = `baseSize × appScale ×
    // dynamicTypeMultiplier`. Use for reading-heavy text (setting rows, detail
    // overviews, episode titles, chat/list cells). Keep the fixed variants for
    // display/headline where precise layout control matters (hero titles).

    /// Reading-optimized body font. Scales with both app `uiScale` and OS Dynamic Type.
    static var dynamicBody: Font {
        .system(size: scaledPoint(17, relativeTo: .body), weight: .regular)
    }

    /// `dynamicBody`, BOUNDED — for reading text sealed inside a box that cannot
    /// grow (a fixed-width card in a carousel). The cap is a multiple of the
    /// app-scaled base, so the user's own `uiScale` still applies underneath it.
    ///
    /// It has to clamp here rather than ride the enclosing
    /// `.layoutBoundDynamicType()`: that modifier bounds SwiftUI's environment,
    /// while this font asks `UIFontMetrics` for the SYSTEM preferred size and
    /// never consults the environment. Prefer plain `dynamicBody` wherever the
    /// text owns its own space — see `CinemaDynamicType`.
    static var dynamicBodyLayoutBound: Font {
        let base = 17 * CinemaScale.factor
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: base)
        return .system(size: min(scaled, base * CinemaDynamicType.layoutBoundMaxGrowth).rounded(),
                       weight: .regular)
    }

    /// Dynamic Type-aware label font. Follows the same `large / medium / small`
    /// sizing as `label(_:)` but scales with OS text-size preference.
    static func dynamicLabel(_ size: LabelSize = .medium) -> Font {
        switch size {
        case .large:  .system(size: scaledPoint(19, relativeTo: .callout),     weight: .medium)
        case .medium: .system(size: scaledPoint(16, relativeTo: .subheadline), weight: .medium)
        case .small:  .system(size: scaledPoint(14, relativeTo: .footnote),    weight: .medium)
        }
    }

    /// Dynamic Type-aware headline — for the title of an empty / error state,
    /// which is reading text, not a hero (those keep `headline(_:)`).
    static func dynamicHeadline(_ size: HeadlineSize = .small) -> Font {
        switch size {
        case .large:  .system(size: scaledPoint(32, relativeTo: .title1), weight: .bold)
        case .medium: .system(size: scaledPoint(28, relativeTo: .title2), weight: .bold)
        case .small:  .system(size: scaledPoint(24, relativeTo: .title3), weight: .semibold)
        }
    }

    /// Any other size, Dynamic Type-aware — the one-off label sizes of the
    /// settings screens (a category title at 18 pt semibold).
    /// `maxGrowth`: for a surface that cannot follow it all the way
    /// (`CinemaDynamicType.layoutBoundMaxGrowth`).
    static func dynamicSystem(
        _ baseSize: CGFloat, weight: Font.Weight, relativeTo style: UIFont.TextStyle = .body, maxGrowth: CGFloat = .infinity
    ) -> Font {
        let largest = baseSize * CinemaScale.factor * maxGrowth
        return .system(size: min(scaledPoint(baseSize, relativeTo: style), largest), weight: weight)
    }

    /// Helper that combines the app's `uiScale` and the OS's Dynamic Type scaling
    /// into a final point size. On non-UIKit platforms falls back to `CinemaScale.pt`.
    private static func scaledPoint(_ baseSize: CGFloat, relativeTo style: UIFont.TextStyle) -> CGFloat {
        let appScaled = baseSize * CinemaScale.factor
        return UIFontMetrics(forTextStyle: style).scaledValue(for: appScaled).rounded()
    }

    enum DisplaySize { case large, medium, small }
    enum HeadlineSize { case large, medium, small }
    enum LabelSize { case large, medium, small }
}

// MARK: - Spacing

enum CinemaSpacing {
    static let spacing1: CGFloat = 4
    static let spacing2: CGFloat = 11    // 0.7rem
    static let spacing3: CGFloat = 16
    static let spacing4: CGFloat = 22    // 1.4rem
    static let spacing5: CGFloat = 28
    static let spacing6: CGFloat = 32    // 2rem
    static let spacing8: CGFloat = 44
    static let spacing10: CGFloat = 56
    static let spacing20: CGFloat = 112  // 7rem — page margins
}

// MARK: - Corner Radius

enum CinemaRadius {
    static let small: CGFloat = 4
    static let medium: CGFloat = 8
    static let large: CGFloat = 16
    static let extraLarge: CGFloat = 24
    static let full: CGFloat = 9999
}

// MARK: - Bloom Tokens
//
// Sizes for the centered accent-color radial bloom that sits behind the tvOS
// settings landing/detail pages.

enum CinemaBloom {
    static let settingsSize: CGFloat = 1200
    static let settingsBlur: CGFloat = 280
}

// MARK: - Gradients

enum CinemaGradient {
    /// The hero shade's two stops, also the opening screen's B layer
    /// (`OpeningLoaderStyle`): one definition, so the two cannot drift.
    static let heroOverlayTopOpacity: Double = 0.4
    static let heroOverlayBottomOpacity: Double = 1.0

    static let heroOverlay = LinearGradient(
        colors: [
            CinemaColor.surface.opacity(heroOverlayTopOpacity),
            CinemaColor.surface.opacity(heroOverlayBottomOpacity)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

