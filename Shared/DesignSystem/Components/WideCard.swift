import SwiftUI

struct WideCard: View {
    let title: String
    let imageURL: URL?
    var progress: Double? = nil
    var subtitle: String? = nil
    /// Shorter ways to say `subtitle`, longest first, for a card where it does
    /// not fit on its line — a date must never end in « … ».
    var shorterSubtitles: [String] = []
    /// Glyph drawn when there is no image to draw. `play.rectangle` reads as
    /// "a video whose artwork is missing", which is right for a media card and
    /// wrong for a Watch Together session — a group carries no item, so having
    /// no artwork is its ORDINARY state, not a failure.
    var fallbackIcon: String = "play.rectangle"
    /// A third, quieter line. Carried by the "En direct" row so a session's
    /// state and age can sit under the participants without crowding
    /// `subtitle`, which is `lineLimit(1)` and already spoken for.
    var detail: String? = nil
    /// Origin of the iOS zoom into the fiche this card pushes — see
    /// `CardZoom`. `nil` keeps the default push (and every card that plays
    /// rather than pushes a fiche).
    var zoomSource: CardZoom? = nil
    /// Keeps a blank line wherever `subtitle` or `detail` is absent, so every
    /// card of a row stands the same height. Carried by the "En direct" row,
    /// whose cards legitimately differ in how many lines they print (a film
    /// has no episode line, a group may have no state): without it the card
    /// carrying the extra line had its artwork squeezed out of 16:9 (640 × 300
    /// beside a 640 × 360 neighbour on an Apple TV, 2026-09-16) and the
    /// « … regarde » lines no longer lined up across the row.
    var reservesTextLines = false

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Color.clear
                .aspectRatio(16/9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    CinemaLazyImage(url: imageURL, fallbackIcon: fallbackIcon)
                        // One loader per address — see the RULE in `docs/rules/media-detail.md`.
                        .id(imageURL)
                }
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        ProgressBarView(progress: progress, fillsOnAppear: true)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                .cardOpeningVeil()
                // Same reason as `PosterCard` — see the RULE there. Less acute
                // here (a backdrop usually matches this 16:9 box), but a source
                // that doesn't still overflows and stays hit-testable.
                .contentShape(Rectangle())
                .cardZoomSource(zoomSource)
                .cinemaFocus()
                .accessibilityHidden(true)

            Text(title)
                .font(CinemaFont.label(.large))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .lineLimit(1)

            // Both lines are text, so a text token — `outline` / `outlineVariant`
            // are stroke colours (the detail line read ~1.4:1 in light mode).
            if let subtitle, !shorterSubtitles.isEmpty {
                ViewThatFits(in: .horizontal) {
                    ForEach([subtitle] + shorterSubtitles, id: \.self) {
                        textLine($0, font: CinemaFont.label(.medium), color: CinemaColor.onSurfaceMuted)
                    }
                }
            } else {
                textLine(subtitle, font: CinemaFont.label(.medium), color: CinemaColor.onSurfaceMuted)
                    // « 12 min restantes » rolls when the card comes back from the player.
                    .rollingNumber(subtitle)
            }
            textLine(detail, font: CinemaFont.label(.small), color: CinemaColor.onSurfaceMuted)
        }
    }

    @ViewBuilder
    private func textLine(_ text: String?, font: Font, color: Color) -> some View {
        if let text {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
        } else if reservesTextLines {
            // Same placeholder trick as `PosterCard`'s title: a hidden glyph
            // in the line's own font takes exactly that line's height.
            Text(verbatim: "M")
                .font(font)
                .lineLimit(1)
                .hidden()
                .accessibilityHidden(true)
        }
    }
}
