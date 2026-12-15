import SwiftUI

/// A channel's square tile: its logo, or its initials when it has none
/// (`LiveChannelRow.initials`, the player's own rule). Sized by its parent —
/// it fills its width at 1:1. Used in « Vos chaînes favorites », as the hero's small
/// logo beside « EN DIRECT » (over a programme's image only) and as the logo
/// badge of `LiveProgrammeCard`.
///
/// A token fill, not the player's `white.opacity`: the tile sits on the page,
/// in light mode too. The logo is drawn `.fit` — a channel logo is a mark,
/// never cropped.
struct LiveChannelLogoTile: View {
    let name: String
    let logoURL: URL?
    var initialsFont: Font = CinemaFont.headline(.large)
    var cornerRadius: CGFloat = CinemaRadius.large
    /// The inset of the logo inside the tile, as a fraction of its side.
    var logoInset: CGFloat = 0.14

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(CinemaColor.surfaceContainerHigh)
            .overlay {
                GeometryReader { proxy in
                    Group {
                        if let logoURL {
                            CinemaLazyImage(url: logoURL, fallbackIcon: nil,
                                            fallbackBackground: .clear, contentMode: .fit)
                                .padding(proxy.size.width * logoInset)
                        } else {
                            Text(LiveChannelRow.initials(of: name))
                                .font(initialsFont)
                                .foregroundStyle(CinemaColor.onSurface)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .padding(proxy.size.width * logoInset)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }
}

/// The TV hero's channel when its programme has no image
/// (`LiveTvHeroBackdrop.channelLogo` / `.channelName`): the logo, `.fit`, on
/// the `surfaceContainerHigh` plate the logo tile and a guide-less
/// `LiveProgrammeCard` already use — the same token, so a logo reads here as
/// it does there (the logo's own colours are not measured) — or the name in
/// large type without a logo. A 16:9 plate centred in the room its parent
/// gives it, at most `maxHeight` tall, and not drawn below `minHeight`: the
/// hero's text block keeps its place, the plate takes what is left above it.
struct LiveChannelHeroPlate: View {
    let name: String
    let logoURL: URL?
    let nameFont: Font
    let maxHeight: CGFloat
    var minHeight: CGFloat = 48

    var body: some View {
        GeometryReader { proxy in
            let height = min(maxHeight, proxy.size.height, proxy.size.width * 9 / 16)
            if height >= minHeight {
                plate
                    .frame(width: height * 16 / 9, height: height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .accessibilityHidden(true)
    }

    private var plate: some View {
        let shape = RoundedRectangle(cornerRadius: CinemaRadius.large)
        return shape
            .fill(CinemaColor.surfaceContainerHigh)
            .overlay {
                GeometryReader { box in
                    Group {
                        if let logoURL {
                            CinemaLazyImage(url: logoURL, fallbackIcon: nil,
                                            fallbackBackground: .clear, contentMode: .fit)
                                .padding(box.size.height * 0.14)
                        } else {
                            Text(name)
                                .font(nameFont)
                                .foregroundStyle(CinemaColor.onSurface)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.5)
                                .padding(box.size.height * 0.12)
                        }
                    }
                    .frame(width: box.size.width, height: box.size.height)
                }
            }
            .clipShape(shape)
    }
}

/// A 16:9 card of the TV tab: what airs on a channel now (« En direct »,
/// the category rows). Shaped like `WideCard` — `Color.clear` driver, the
/// image as an overlay, `.clipped()` then `.contentShape(Rectangle())` — with
/// the channel's logo in the bottom-leading corner and the programme's
/// progress along the bottom.
///
/// Without a programme image the channel's logo fills the card instead (and
/// no badge repeats it): a card without a guide is a channel, not a missing
/// picture.
struct LiveProgrammeCard: View {
    /// The programme's title, or the channel's name without a guide.
    let title: String
    /// The channel's name under a programme title; `nil` without a guide.
    let subtitle: String?
    let imageURL: URL?
    let channelName: String
    let logoURL: URL?
    let progress: Double?
    /// Keeps the subtitle's line when it is absent, so a row mixing cards with
    /// and without a guide keeps one height.
    var reservesTextLines = true
    var badgeSide: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    if let imageURL {
                        CinemaLazyImage(url: imageURL, fallbackIcon: "tv")
                    } else {
                        CinemaColor.surfaceContainerHigh
                            .overlay {
                                LiveChannelLogoTile(name: channelName, logoURL: logoURL,
                                                    initialsFont: CinemaFont.headline(.large),
                                                    cornerRadius: 0, logoInset: 0.1)
                                    .padding(.vertical, CinemaSpacing.spacing3)
                            }
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if imageURL != nil {
                        LiveChannelLogoTile(name: channelName, logoURL: logoURL,
                                            initialsFont: CinemaFont.label(.small).weight(.bold),
                                            cornerRadius: CinemaRadius.medium, logoInset: 0.1)
                            .frame(width: badgeSide)
                            .padding(8)
                            .padding(.bottom, progress == nil ? 0 : 8)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        ProgressBarView(progress: progress)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                // `CinemaLazyImage` fills: a programme's portrait poster
                // overflows the 16:9 box and would stay hit-testable.
                .contentShape(Rectangle())
                .cinemaFocus()
                .accessibilityHidden(true)

            Text(title)
                .font(CinemaFont.label(.large))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .lineLimit(1)

            if let subtitle {
                Text(subtitle)
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceMuted)
                    .lineLimit(1)
            } else if reservesTextLines {
                Text(verbatim: "M")
                    .font(CinemaFont.label(.medium))
                    .lineLimit(1)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
    }
}
