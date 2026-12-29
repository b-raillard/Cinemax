import SwiftUI

/// « Résumé masqué », in place of an episode's synopsis (`EpisodeSpoilers`).
/// The text itself is never in the tree, so VoiceOver cannot read it.
struct HiddenSynopsisLabel: View {
    var font: Font = CinemaFont.label(.medium)
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.accentOnDarkImage) private var onDarkImage

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
            Text(loc.localized("detail.synopsis.hidden"))
                .font(font)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
            Text(loc.localized("detail.synopsis.show"))
                .font(font)
                .foregroundStyle(themeManager.accent(onDarkImage: onDarkImage))
        }
    }
}

/// The same as a control: a press shows this one synopsis.
struct HiddenSynopsis: View {
    var font: Font = CinemaFont.label(.medium)
    let onReveal: () -> Void
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.accentOnDarkImage) private var onDarkImage

    var body: some View {
        Button(action: onReveal) {
            HiddenSynopsisLabel(font: font)
                #if os(tvOS)
                .padding(CinemaSpacing.spacing2)
                #else
                .frame(minHeight: 44, alignment: .topLeading)
                .contentShape(Rectangle())
                #endif
        }
        #if os(tvOS)
        .buttonStyle(TVEpisodeZoneButtonStyle(accent: themeManager.accent(onDarkImage: onDarkImage)))
        .padding(-CinemaSpacing.spacing2)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(loc.localized("detail.synopsis.hidden"))
        .accessibilityHint(loc.localized("detail.synopsis.show"))
    }
}
