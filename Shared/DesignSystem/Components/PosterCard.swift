import SwiftUI

struct PosterCard: View {
    let title: String
    let imageURL: URL?
    var subtitle: String? = nil
    /// Watched check or progress bar over the artwork. Defaults to `.none`, so
    /// a surface that has no `userData` to offer (a collection folder, a
    /// filmography entry) simply shows nothing. The caller pairs it with
    /// `.mediaCardStatusAccessibility(_:)` — same value — on the focusable
    /// `NavigationLink` / `Button` that carries the card's accessibility label,
    /// so VoiceOver announces what the overlay draws.
    var status: MediaCardStatus = .none
    /// Origin of the iOS zoom into the fiche this card pushes — see
    /// `CardZoom`. `nil` keeps the default push.
    var zoomSource: CardZoom? = nil
    /// See `PosterCaption`.
    var tightCaption = false

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Color.clear
                .aspectRatio(2/3, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    // No loading indicator — rendering 6+ simultaneous ProgressViews
                    // in a dense grid is visual noise and costs layout. The fallback
                    // background shows during the brief load window.
                    CinemaLazyImage(url: imageURL, fallbackIcon: "film")
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                .mediaCardStatusOverlay(status)
                .cardOpeningVeil()
                // RULE — a clipped `CinemaLazyImage` MUST be followed by
                // `.contentShape(Rectangle())`. `CinemaLazyImage` scales to
                // FILL, so any source whose aspect ratio differs from the box
                // overflows it — a 16:9 episode still stands in this 2:3 poster
                // slot on the search and library grids, sticking out ~94 pt on
                // each side of a 112 pt card. `clipped()`/`clipShape()` clip the
                // DRAWING only; the overflow stays hit-testable, and the next
                // card in the grid — drawn after this one, hence on top — then
                // swallows long presses aimed at this one's right half and opens
                // ITS menu. Measured before the fix: a touch at x=96, inside the
                // card spanning x=16→128.7, built the menu of the card at
                // x=144.7. Applies to every card that clips a filled image.
                .contentShape(Rectangle())
                .cardZoomSource(zoomSource)
                .cinemaFocus()

            PosterCaption(title: title, subtitle: subtitle, isTight: tightCaption)
        }
    }
}

/// The title and the line under a poster, shared by `PosterCard` and the
/// library's own card. The title always takes two lines, so the cards of a row
/// stay level.
struct PosterCaption: View {
    let title: String
    let subtitle: String?
    /// The iPad's library pages: the year right under the title, one line or
    /// two. The block keeps the height of the longest caption; otherwise an
    /// empty line stands between a short title and its year.
    var isTight = false

    var body: some View {
        if isTight {
            VStack(alignment: .leading, spacing: 2) {
                Text("M\nM").font(CinemaFont.label(.large))
                Text("M").font(CinemaFont.label(.medium))
            }
            // In a page's placeholder too: a redacted text loses its second line.
            .unredacted()
            .hidden()
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    titleText
                    subtitleText
                }
            }
        } else {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                Text("M\nM")
                    .font(CinemaFont.label(.large))
                    .lineLimit(2)
                    .unredacted()
                    .hidden()
                    .accessibilityHidden(true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topLeading) { titleText }
                subtitleText
            }
        }
    }

    private var titleText: some View {
        Text(title)
            .font(CinemaFont.label(.large))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .lineLimit(2)
    }

    @ViewBuilder
    private var subtitleText: some View {
        if let subtitle {
            Text(subtitle)
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurfaceMuted)
                .lineLimit(1)
        }
    }
}

#if DEBUG
#Preview("PosterCard — with + without subtitle") {
    HStack(spacing: CinemaSpacing.spacing3) {
        PosterCard(title: "The Long Movie Title That Wraps", imageURL: nil, subtitle: "2024")
        PosterCard(title: "Short", imageURL: nil)
    }
    .padding(CinemaSpacing.spacing4)
    .frame(width: 360)
    .background(CinemaColor.surfaceContainerLowest)
    .environment(ThemeManager())
}
#endif
