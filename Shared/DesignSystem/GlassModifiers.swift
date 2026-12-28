import SwiftUI

// MARK: - Glass Panel

struct GlassPanelModifier: ViewModifier {
    var cornerRadius: CGFloat

    /// Accessibility → Display: the two settings the glass look must yield to
    /// (audit §5, lot 9 — the app honoured neither).
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        content
            .background {
                if reduceTransparency {
                    // Opaque: nothing of the backdrop shows through the text.
                    shape.fill(CinemaColor.surfaceContainerHigh)
                } else {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay(shape.fill(CinemaColor.surfaceVariant.opacity(0.6)))
                }
            }
            // « No borders » is the design's rule, not the user's: with
            // Increase Contrast on, panels get the edge they otherwise lack.
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(CinemaColor.onSurfaceVariant.opacity(0.6), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

// MARK: - View Extensions

extension View {
    func glassPanel(cornerRadius: CGFloat = CinemaRadius.extraLarge) -> some View {
        modifier(GlassPanelModifier(cornerRadius: cornerRadius))
    }
}

#if os(tvOS)
// MARK: - A cover follows the app's Dark / Light choice

/// `.preferredColorScheme` for a tvOS `fullScreenCover`. A presentation does
/// not reliably inherit the root's: with the app in light mode, « Trier et
/// filtrer », Quick Connect, « Mes serveurs »… stayed dark, their rows light
/// and their focused text invisible (recette 2026-12-28).
private struct TVCoverColorSchemeModifier: ViewModifier {
    // Optional: an absent `@Observable` environment value traps, and a cover's
    // environment is re-injected by hand.
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?

    func body(content: Content) -> some View {
        content.preferredColorScheme(themeManager?.colorScheme)
    }
}

extension View {
    /// On the root of EVERY view a tvOS `fullScreenCover` presents.
    func tvCoverColorScheme() -> some View { modifier(TVCoverColorSchemeModifier()) }
}
#endif
