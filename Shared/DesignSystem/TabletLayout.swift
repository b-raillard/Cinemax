import SwiftUI

/// The iPad's own layout of Home and the library pages, decided from the space
/// the page REALLY has (window, sidebar), never from the device or its
/// orientation: a full-bleed hero under the bars, sized so that the first row
/// under it shows whole, and a genre column beside the grid when it fits.
///
/// Measured at the screen's root (`tabletLayout(_:)`): inside a scroll view the
/// hero reports no top inset.
struct TabletLayout: Equatable, Sendable {
    /// The page's column — a sidebar already taken off.
    let width: CGFloat
    /// The window's, bars included.
    let height: CGFloat
    /// What the status bar, the tab bar and the hub's title line take.
    let topInset: CGFloat

    /// `nil` = the layout of every other size: an iPhone, a narrow window, and
    /// the largest iPhones on their side, which report a REGULAR width on some
    /// 440 pt of height.
    nonisolated static func resolve(isRegular: Bool, width: CGFloat, height: CGFloat, topInset: CGFloat) -> Self? {
        guard isRegular, width >= minimumWidth, height >= minimumHeight else { return nil }
        return Self(width: width, height: height, topInset: topInset)
    }

    nonisolated static let minimumWidth: CGFloat = 460
    nonisolated static let minimumHeight: CGFloat = 520
    /// A page this wide carries its genres in a column on the left.
    nonisolated static let sideColumnMinimumWidth: CGFloat = 1000
    nonisolated static let sideColumnWidth: CGFloat = 236
    /// Under this, « Tout afficher » is its icon alone: the hero's own two
    /// buttons keep their words.
    nonisolated static let labelledShowAllMinimumWidth: CGFloat = 660

    var hasSideColumn: Bool { width >= Self.sideColumnMinimumWidth }
    var labelsShowAll: Bool { width >= Self.labelledShowAllMinimumWidth }
    private var isLandscape: Bool { width > height }

    // MARK: Cards

    /// 300 where 320 would hide the next card: a 13-inch iPad in portrait
    /// showed three whole ones and a blank strip, no sign that the row goes on.
    var wideCardWidth: CGFloat { isLandscape || width < 700 || !hintsNextCard(320) ? 300 : 320 }
    nonisolated static let posterCardWidth: CGFloat = 160
    /// Six posters beside the genre column on an 11-inch iPad, five without it.
    nonisolated static let gridPosterMinimumWidth: CGFloat = 130

    /// A row of `card`-wide cards shows the edge of one it cuts.
    private func hintsNextCard(_ card: CGFloat) -> Bool {
        let pitch = card + CinemaSpacing.spacing3
        let cut = (width - CinemaSpacing.spacing6).truncatingRemainder(dividingBy: pitch)
        return (24...card - 24).contains(cut)
    }

    // MARK: Heroes

    /// Between the hero and the first row, whose heading stands on the end of
    /// the hero's picture (`HeroFade`): further down in light mode, on less of it.
    nonisolated static func heroGap(isLight: Bool) -> CGFloat { isLight ? 24 : 8 }

    /// Home: the first row (title, picture, name, time left) shows whole
    /// without scrolling. `textScale`: the interface scale.
    func homeHeroHeight(textScale: CGFloat) -> CGFloat {
        let row = Self.rowHeader(textScale) + wideCardWidth * 9 / 16 + 64 * textScale
        let free = height - Self.heroGap(isLight: true) - row - 12
        return heroHeight(free: free, widthShare: 0.84, floor: 300)
    }

    /// Films and Séries: shorter, so that the first genre shows whole and the
    /// next one's title appears.
    func libraryHeroHeight(textScale: CGFloat) -> CGFloat {
        let row = Self.rowHeader(textScale) + Self.posterCardWidth * 3 / 2 + 80 * textScale
        let free = height - Self.heroGap(isLight: true) - row - 32 - Self.rowHeader(textScale)
        return min(480, heroHeight(free: free, widthShare: 0.84, floor: 250))
    }

    /// `floor`: what the logo, the line under it and the buttons need below the
    /// bars. A short window keeps it, up to most of its height.
    private func heroHeight(free: CGFloat, widthShare: CGFloat, floor: CGFloat) -> CGFloat {
        min(max(min(free, width * widthShare), topInset + floor), height * 0.72).rounded()
    }

    private nonisolated static func rowHeader(_ textScale: CGFloat) -> CGFloat {
        38 * textScale + CinemaSpacing.spacing3
    }
}

#if os(iOS)
/// Measures the page it is a layer of. A layer of the root stack, not a
/// modifier: `HomeScreen.body` cannot take one more (type-checker).
struct TabletLayoutReader: View {
    @Binding var layout: TabletLayout?
    /// What the bars take, at every size (`PhoneHero`).
    var topInset: Binding<CGFloat> = .constant(0)
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let isRegular = sizeClass == .regular
        Color.clear
            .onGeometryChange(for: TabletLayout?.self) { [isRegular] proxy in
                let insets = proxy.safeAreaInsets
                return TabletLayout.resolve(
                    isRegular: isRegular, width: proxy.size.width,
                    height: proxy.size.height + insets.top + insets.bottom, topInset: insets.top
                )
            } action: { layout = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset.wrappedValue = $0 }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Where the light veil goes over an iPad hero, in light mode: behind the status
/// bar's text, which stays dark whatever the picture is. Read from the WINDOW's
/// margins, never from the device.
enum StatusVeil: Equatable, Sendable {
    /// The status bar stands at the top of the window: across the whole top.
    case bar
    /// It stands in a column on one side — an open iPhone Duo on its side
    /// (top margin 0, 84 pt on the clock's side): behind the clock only.
    case corner(HorizontalEdge, columnWidth: CGFloat)
    case none

    nonisolated static func resolve(windowInsets insets: EdgeInsets) -> Self {
        if insets.top > 0 { return .bar }
        if insets.leading == insets.trailing { return .none }
        return insets.leading > insets.trailing
            ? .corner(.leading, columnWidth: insets.leading) : .corner(.trailing, columnWidth: insets.trailing)
    }
}

extension View {
    /// Fills `\.statusVeil` and `\.statusBarHeight` for the pages under it. Goes on the tab view:
    /// inside a page the safe area counts the bars too, and those overlap
    /// between an iPad and an open iPhone Duo (fiche: 64 to 86 pt against 82).
    func readsStatusVeil() -> some View { modifier(StatusVeilReader()) }
}

private struct StatusVeilReader: ViewModifier {
    @State private var veil = StatusVeil.bar
    @State private var barHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: StatusVeil.self) {
                StatusVeil.resolve(windowInsets: $0.safeAreaInsets)
            } action: { veil = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { barHeight = $0 }
            .environment(\.statusVeil, veil)
            .environment(\.statusBarHeight, barHeight)
    }
}

extension EnvironmentValues {
    @Entry var statusVeil = StatusVeil.bar
    /// The window's status bar, filled with `statusVeil`.
    @Entry var statusBarHeight: CGFloat = 0
}
#endif

extension EnvironmentValues {
    /// Library poster cards write the year right under the title, over one
    /// reserved block, instead of under two reserved title lines. The iPad's
    /// library pages only.
    @Entry var tightPosterCaption = false
}
