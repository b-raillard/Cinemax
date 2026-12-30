import SwiftUI

/// Full-area loading spinner, which says so when the server is slow.
/// Default tint matches the surface text color; pass `.white` for dark overlays.
struct LoadingStateView: View {
    var tint: Color = CinemaColor.onSurfaceVariant
    /// `false` for a spinner that is one piece among others (a section, a
    /// sheet's list, a card): the slow server's line has no room there.
    var isPage = true

    var body: some View {
        ProgressView()
            .tint(tint)
            .scaleEffect(1.5)
            // An overlay: the spinner does not move when the line appears.
            .overlay {
                if isPage {
                    // Under the spinner, which grows with the text size.
                    GeometryReader { spinner in
                        SlowServerLine()
                            // Of the page: the overlay offers the spinner's own.
                            .containerRelativeFrame(.horizontal)
                            .frame(width: spinner.size.width, alignment: .center)
                            .offset(y: spinner.size.height + Self.lineGap)
                    }
                }
            }
    }

    #if os(tvOS)
    private static let lineGap: CGFloat = 48
    #else
    private static let lineGap: CGFloat = 20
    #endif
}
