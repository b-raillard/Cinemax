import SwiftUI
import UIKit

@MainActor
enum SeasonalTypography {
    /// The season's display face at a FIXED size (`fixedSize:`): heroes and row
    /// titles size through `CinemaScale.pt`, never Dynamic Type — see the
    /// Dynamic Type RULE. `nil` when no season, no font, or the font failed to
    /// register (the caller keeps its system font).
    static func titleFont(for theme: SeasonalTheme?, size: CGFloat) -> Font? {
        guard let face = theme?.titleFont, let font = uiFont(for: face, size: size * face.sizeScale) else { return nil }
        return face.capitalFigures ? Font(font) : .custom(face.postScriptName, fixedSize: font.pointSize)
    }

    static func uiFont(for face: SeasonFont, size: CGFloat) -> UIFont? {
        guard let font = UIFont(name: face.postScriptName, size: size) else { return nil }
        guard face.capitalFigures else { return font }
        let capitals: [UIFontDescriptor.FeatureKey: Int] = [
            .type: kCaseSensitiveLayoutType, .selector: kCaseSensitiveLayoutOnSelector
        ]
        return UIFont(descriptor: font.fontDescriptor.addingAttributes([.featureSettings: [capitals]]), size: size)
    }
}

/// The hero title: black system caps, or the season's display face — in
/// title case (Halloween's italic « Nosferatu ») or in spaced capitals
/// (« Givre »), as its `SeasonFont` says.
private struct HeroTitleStyle: ViewModifier {
    @Environment(\.seasonID) private var seasonID
    let size: CGFloat
    let uppercase: Bool

    func body(content: Content) -> some View {
        let theme = SeasonalThemeCatalogue.theme(id: seasonID)
        if let font = SeasonalTypography.titleFont(for: theme, size: size), let face = theme?.titleFont {
            content
                .font(font)
                .tracking(face.tracking.map { size * $0 } ?? -0.5)
                .textCase(face.uppercase ? .uppercase : nil)
        } else {
            content
                .font(.system(size: size, weight: .black))
                .tracking(-1.5)
                .textCase(uppercase ? .uppercase : nil)
        }
    }
}

extension View {
    func heroTitleStyle(size: CGFloat, uppercase: Bool) -> some View {
        modifier(HeroTitleStyle(size: size, uppercase: uppercase))
    }
}
