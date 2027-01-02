import SwiftUI

/// Horizontally-scrollable titled row. Data-driven so the internal `ForEach` is
/// guaranteed — `LazyHStack` only defers instantiation when its child is a
/// `ForEach` that carries identity. An unconstrained `@ViewBuilder` closure
/// would let a caller pass a tuple of N views, which SwiftUI would construct
/// eagerly and defeat the laziness.
///
/// The header is the plain `title` (+ optional "View All") unless the caller
/// passes a `header:` of its own — Home's « Parce que vous avez vu » row puts
/// the seed's poster and name there, because one line of
/// « Parce que vous avez vu {titre} » truncated the very title it names.
struct ContentRow<Data: RandomAccessCollection, ItemID: Hashable, ItemView: View, Header: View>: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    let title: String
    var showViewAll: Bool = false
    var onViewAll: (() -> Void)? = nil
    /// tvOS: the « Tout voir » card's shape — the row's artwork (2:3 posters,
    /// 1:1 playlist covers).
    var viewAllAspectRatio: CGFloat = 2 / 3
    /// A season row's display face (`SeasonalTypography.titleFont`); `nil` = the headline.
    var titleFont: Font?
    let data: Data
    let id: KeyPath<Data.Element, ItemID>
    @ViewBuilder let itemView: (Data.Element) -> ItemView
    /// Replaces the title row when set; `title` is then unused.
    var header: Header?
    /// iOS: cards entering or leaving at the row's edges shrink and fade a
    /// little (`ScrollMotion.edgeRecede`). On for media-card rows; off for the
    /// cast, Seerr's missing titles and « En direct » (`.edgeRecede(false)`).
    var recedesAtEdges: Bool = true
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    #if os(tvOS)
    /// Tells a row that fills the page from a short one (`ShortRowFocusSection`).
    private var cardWidth = CinemaTVLayout.posterCardWidth
    #endif

    /// This row's cards are not posters. No-op on iOS.
    func cardWidth(_ width: CGFloat) -> Self {
        #if os(tvOS)
        var copy = self
        copy.cardWidth = width
        return copy
        #else
        return self
        #endif
    }

    /// Turns the receding edge cards off for this row.
    func edgeRecede(_ enabled: Bool) -> Self {
        var copy = self
        copy.recedesAtEdges = enabled
        return copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Group {
                if let header {
                    header
                } else {
                    titleRow
                }
            }
            .padding(.horizontal, horizontalPadding)

            // Scrollable content
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                    #if os(iOS)
                    ForEach(data, id: id) { element in
                        itemView(element)
                            .scrollTransition(.interactive, axis: .horizontal) { [recede = recedesAtEdges && motionEnabled] content, phase in
                                let r = ScrollMotion.edgeRecede(phase: recede ? phase.value : 0)
                                return content.scaleEffect(r.scale).opacity(r.opacity)
                            }
                    }
                    #else
                    ForEach(data, id: id, content: itemView)
                    #endif
                    #if os(tvOS)
                    // « Tout voir » closes the row as a poster-shaped card:
                    // Right from the last card reaches it, however few cards
                    // the row holds. In the header it was out of reach of a
                    // row too short to sit under it (user, 2026-10-25).
                    if showViewAll {
                        viewAllCard
                    }
                    #endif
                }
                .padding(.horizontal, horizontalPadding)
                #if os(tvOS)
                .padding(.vertical, CinemaSpacing.spacing2)
                #endif
            }
            #if os(tvOS)
            .scrollClipDisabled()
            #endif
        }
        #if os(tvOS)
        .modifier(ShortRowFocusSection(cards: data.count + (showViewAll ? 1 : 0), cardWidth: cardWidth))
        #endif
    }

    private var titleRow: some View {
        HStack {
            Text(title)
                .font(titleFont ?? defaultTitleFont)
                // A season's display face runs wider than the system
                // headline: « Frissons d'Halloween » truncated on iPhone. A
                // long genre beside « View All » (« Science Fiction & Fantasy »
                // on a 382 pt-wide screen) shrinks a little before it truncates.
                .minimumScaleFactor(titleFont == nil ? 0.85 : 0.7)
                .foregroundStyle(CinemaColor.onSurface)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)

            Spacer()

            #if !os(tvOS)
            if showViewAll {
                Button {
                    onViewAll?()
                } label: {
                    HStack(spacing: 4) {
                        Text(loc.localized("action.viewAll"))
                            .font(CinemaFont.label(.large))
                        Image(systemName: "chevron.right")
                            .font(.system(size: CinemaScale.pt(12), weight: .semibold))
                    }
                    .foregroundStyle(themeManager.accent)
                    #if os(tvOS)
                    // Needs a shape of its own to carry the focus stroke —
                    // bare text was the one focusable control on Home left
                    // with the system's own chrome.
                    .padding(.horizontal, CinemaSpacing.spacing3)
                    .padding(.vertical, CinemaSpacing.spacing2)
                    .background(CinemaColor.surfaceContainerHigh, in: Capsule())
                    #endif
                }
                #if os(tvOS)
                .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
                .focusEffectDisabled()
                .hoverEffectDisabled()
                #else
                .buttonStyle(.plain)
                #endif
            }
            #endif
        }
    }

    #if os(tvOS)
    /// The row's « Tout voir », at the end of the cards and in their shape —
    /// every row that offers one shows posters (`CinemaTVLayout.posterCardWidth`).
    private var viewAllCard: some View {
        Button {
            onViewAll?()
        } label: {
            VStack(spacing: CinemaSpacing.spacing2) {
                Image(systemName: "chevron.right.circle")
                    .font(.system(size: CinemaScale.pt(30), weight: .regular))
                Text(loc.localized("action.viewAll"))
                    .font(CinemaFont.label(.large))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(themeManager.accent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .aspectRatio(viewAllAspectRatio, contentMode: .fit)
            .background(CinemaColor.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: CinemaRadius.large))
            .cinemaFocus()
        }
        .buttonStyle(CinemaTVCardButtonStyle())
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .frame(width: CinemaTVLayout.posterCardWidth)
        .accessibilityLabel(loc.localized("action.viewAll"))
    }
    #endif

    /// A rail is one page element among others, so its header and its first
    /// card must line up with the hero title, the grid and the top bar above
    /// them. tvOS pages sit at `pagePadding` while this row was fixed
    /// at 32 pt, which is why every rail on Home and the detail fiche read as
    /// visibly indented out of the page's own column. iOS had the same fault
    /// on iPhone: the page column is 16 pt there, the rail stayed at 32.
    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var defaultTitleFont: Font {
        #if os(tvOS)
        CinemaFont.headline(.large)
        #else
        AdaptiveLayout.sectionTitleFont(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }
}

extension ContentRow where Header == EmptyView {
    /// The common case: a plain title row.
    init(
        title: String,
        showViewAll: Bool = false,
        onViewAll: (() -> Void)? = nil,
        viewAllAspectRatio: CGFloat = 2 / 3,
        titleFont: Font? = nil,
        data: Data,
        id: KeyPath<Data.Element, ItemID>,
        @ViewBuilder itemView: @escaping (Data.Element) -> ItemView
    ) {
        self.title = title
        self.showViewAll = showViewAll
        self.onViewAll = onViewAll
        self.viewAllAspectRatio = viewAllAspectRatio
        self.titleFont = titleFont
        self.data = data
        self.id = id
        self.itemView = itemView
        self.header = nil
    }
}

extension ContentRow {
    /// A row whose header is the caller's own view (it gets the row's
    /// horizontal padding, nothing else).
    init(
        data: Data,
        id: KeyPath<Data.Element, ItemID>,
        @ViewBuilder header: () -> Header,
        @ViewBuilder itemView: @escaping (Data.Element) -> ItemView
    ) {
        self.title = ""
        self.data = data
        self.id = id
        self.itemView = itemView
        self.header = header()
    }
}

#if os(tvOS)
/// A row whose cards stop before the right of the page: Up and Down only look
/// straight ahead of the focused card, so from a card past its last one they
/// skipped the whole row. A section catches them over its full width. Not for a
/// row that fills the page: Down to one not built yet lost the column.
private struct ShortRowFocusSection: ViewModifier {
    /// Decided once: the row would be rebuilt, its focus lost, when a card
    /// leaving it changed the answer.
    @State private var isShort: Bool

    init(cards: Int, cardWidth: CGFloat) {
        let end = CGFloat(cards) * (cardWidth + CinemaSpacing.spacing3)
        _isShort = State(initialValue: end + CinemaTVLayout.posterCardWidth <= CinemaTVLayout.contentWidth)
    }

    func body(content: Content) -> some View {
        if isShort { content.focusSection() } else { content }
    }
}
#endif
