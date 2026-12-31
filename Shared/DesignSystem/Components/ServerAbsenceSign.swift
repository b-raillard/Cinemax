import SwiftUI

extension View {
    /// The sign of a server that is away (`ServerAbsence`), on a page that
    /// still shows something. ONE line per media page, on its outermost view,
    /// season's decor included: the sign stands in front of it.
    ///
    /// - `hasContent`: `false` while the page shows its error or its skeleton —
    ///   the error page says it already.
    /// - `overPicture`: the page opens on a picture the sign can stand on.
    ///   Otherwise the content moves down for it.
    /// - `below`: Apple TV, what already stands at the picture's top right.
    /// - `isWaiting`: `true` while the page draws its placeholder: once that has
    ///   lasted, the slow server's line comes in the sign's place
    ///   (`SlowServerLine`; a page with a spinner has it in `LoadingStateView`).
    /// - `onReturn`: for a page that does not listen to
    ///   `.cinemaxShouldRefreshCatalogue`; called once the server is back, or
    ///   when the page is next seen.
    func serverAbsenceSign(
        hasContent: Bool = true, overPicture: Bool = false, below: CGFloat = 0, isWaiting: Bool = false,
        onReturn: (@MainActor () async -> Void)? = nil
    ) -> some View {
        modifier(ServerAbsenceSignModifier(
            hasContent: hasContent, overPicture: overPicture, below: below, isWaiting: isWaiting, onReturn: onReturn))
    }
}

private struct ServerAbsenceSignModifier: ViewModifier {
    let hasContent: Bool
    let overPicture: Bool
    let below: CGFloat
    let isWaiting: Bool
    let onReturn: (@MainActor () async -> Void)?

    @Environment(\.motionEffectsEnabled) private var motionEnabled
    @State private var shown: ServerAbsence.Sign?
    @State private var isVisible = false
    @State private var page = UUID()
    @State private var frame: CGRect?
    #if os(tvOS)
    /// The capsule would stand on the cards that come up under it.
    @State private var isScrolled = false
    #endif
    /// The last return this page has caught up with.
    @State private var seenReturn = ServerAbsence.shared.returns

    private var sign: ServerAbsence.Sign? { hasContent ? ServerAbsence.shared.sign : nil }

    func body(content: Content) -> some View {
        content
            #if os(tvOS)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 24 } action: { isScrolled = $1 }
            #endif
            .safeAreaInset(edge: .top, spacing: 0) {
                if !overPicture { band.frame(maxWidth: .infinity, alignment: Alignment(horizontal: side.horizontal, vertical: .center)) }
            }
            .overlay(alignment: side) {
                if overPicture {
                    Group {
                        band
                        slowLine
                            #if os(tvOS)
                            .padding(.trailing, CinemaTVLayout.pagePadding)
                            #endif
                    }
                    .padding(.top, below)
                }
            }
            // Over the empty cards of a grid: a band would move them, and the
            // top belongs to its count and controls.
            .overlay { if !overPicture { slowLine } }
            .onChange(of: sign, initial: true) { old, new in
                guard shown != new else { return }
                withAnimation(CinemaMotion.gated(CinemaMotion.signSlide, enabled: motionEnabled && old != new)) { shown = new }
            }
            .onAppear {
                isVisible = true
                catchUp()
            }
            .onDisappear { isVisible = false }
            // The season's near decor leaves this place free: the sign is read
            // in front of it.
            .onChange(of: isVisible && shown != nil ? frame : nil) { ServerAbsence.shared.placeSign($1, by: page) }
            .onChange(of: ServerAbsence.shared.returns) { catchUp() }
    }

    private func catchUp() {
        guard isVisible, seenReturn != ServerAbsence.shared.returns else { return }
        seenReturn = ServerAbsence.shared.returns
        guard let onReturn else { return }
        Task { await onReturn() }
    }

    #if os(tvOS)
    private let side = Alignment.topTrailing
    #else
    private let side = Alignment.top
    #endif

    @ViewBuilder private var band: some View {
        if let shown {
            ServerAbsenceSign(sign: shown, frame: $frame)
                #if os(tvOS)
                .opacity(isScrolled ? 0 : 1)
                .animation(.easeInOut(duration: 0.25), value: isScrolled)
                #endif
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder private var slowLine: some View {
        if isWaiting, shown == nil {
            SlowServerLine()
        }
    }
}

/// The sign's glass, also the slow server's line's (`SlowServerLine`).
struct SignGlass: ViewModifier {
    let cornerRadius: CGFloat
    #if os(iOS)
    /// Dark: over the grey cards of a placeholder the glass alone is lost.
    var standsOut = false
    @Environment(\.colorScheme) private var colorScheme

    private var veil: Color {
        // Light: the accent on the glass alone read 3:1 over a dark picture.
        colorScheme == .light ? CinemaColor.surface.opacity(0.7) : CinemaColor.onSurface.opacity(standsOut ? 0.12 : 0)
    }
    #endif

    func body(content: Content) -> some View {
        content
            #if os(tvOS)
            // The glass alone is lost on a plain dark picture.
            .background(CinemaColor.onSurface.opacity(0.12), in: RoundedRectangle(cornerRadius: cornerRadius))
            #else
            .background(veil, in: RoundedRectangle(cornerRadius: cornerRadius))
            #endif
            .glassPanel(cornerRadius: cornerRadius)
    }
}

/// iPhone and iPad: a slim glass band under the top bar, with « Réessayer ».
/// Apple TV: a capsule at the top right, never focusable — Down from the menu
/// still lands on « Lecture » — which leaves with the menu as the page scrolls.
struct ServerAbsenceSign: View {
    let sign: ServerAbsence.Sign
    /// Where it stands on the screen.
    @Binding var frame: CGRect?

    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts
    #if os(tvOS)
    // The Home carries the sign beside its scroll view, not around it.
    @Environment(TVBackCoordinator.self) private var tvBack: TVBackCoordinator?
    @Environment(\.tvTabID) private var tabID
    #else
    @Environment(ThemeManager.self) private var themeManager
    #endif

    private var isBack: Bool { sign == .back }

    /// The toast of a press says the same thing.
    private var isHidden: Bool {
        #if os(tvOS)
        if tvBack?.pageIsScrolled(in: tabID) == true { return true }
        #endif
        guard let toast = toasts.current else { return false }
        return toast.title == loc.localized(ServerAbsence.refusalKey(isOffline: sign == .offline))
    }

    var body: some View {
        content
            .modifier(SignGlass(cornerRadius: cornerRadius))
            .accessibilityElement(children: .contain)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            #if os(iOS)
            .frame(maxWidth: 560)
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing1)
            #else
            .padding(.trailing, CinemaTVLayout.pagePadding)
            .allowsHitTesting(false)
            #endif
            .opacity(isHidden ? 0 : 1)
            .animation(.easeInOut(duration: 0.25), value: isHidden)
    }

    @ViewBuilder private var symbol: some View {
        if isBack {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(CinemaColor.success)
                .accessibilityHidden(true)
        } else {
            OutageCloud(size: symbolSize)
                .foregroundStyle(CinemaColor.onSurface)
        }
    }

    #if os(tvOS)
    private var content: some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            symbol
            Text(loc.localized(sign.titleKey))
                .font(CinemaFont.dynamicSystem(26, weight: .semibold))
                .foregroundStyle(CinemaColor.onSurface)
                .lineLimit(1)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 20)
    }

    private let cornerRadius: CGFloat = 60
    private var symbolSize: CGFloat { CinemaScale.pt(30) }
    #else
    private var content: some View {
        // At the largest sizes « Réessayer » goes under the text, never cuts it.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CinemaSpacing.spacing3) {
                symbol
                text.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if !isBack { retry }
            }
            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                symbol
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                    text
                    if !isBack { retry }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, CinemaSpacing.spacing3)
        .padding(.vertical, 10)
    }

    /// The band stands over the hero: past this size it covered the title and
    /// the buttons.
    private func bound(_ size: CGFloat, _ weight: Font.Weight, _ style: UIFont.TextStyle = .body) -> Font {
        CinemaFont.dynamicSystem(size, weight: weight, relativeTo: style, maxGrowth: CinemaDynamicType.layoutBoundMaxGrowth)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(loc.localized(sign.titleKey))
                .font(bound(16, .semibold))
                .foregroundStyle(CinemaColor.onSurface)
            Text(loc.localized(isBack ? "outage.back.detail" : "outage.retrying"))
                .font(bound(14, .regular, .footnote))
                .foregroundStyle(CinemaColor.onSurface.opacity(0.8))
        }
        .accessibilityElement(children: .combine)
    }

    private var retry: some View {
        Button { ServerAbsence.shared.retryNow() } label: {
            Text(loc.localized("action.retry"))
                .font(bound(16, .semibold))
                .foregroundStyle(themeManager.accent)
                .lineLimit(1)
                .fixedSize()
                .opacity(ServerAbsence.shared.isRetrying ? 0 : 1)
                .overlay { if ServerAbsence.shared.isRetrying { ProgressView() } }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -6)
    }

    private let cornerRadius = CinemaRadius.large
    private var symbolSize: CGFloat { CinemaScale.pt(20) }
    #endif
}

/// A slashed cloud. SF Symbols' own is the iCloud logo, reserved for iCloud.
struct OutageCloud: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Image(systemName: "cloud.fill")
                .font(.system(size: size, weight: .semibold))
            slash(width: size * 0.34)
                .blendMode(.destinationOut)
            slash(width: size * 0.12)
        }
        .compositingGroup()
        .accessibilityHidden(true)
    }

    private func slash(width: CGFloat) -> some View {
        Capsule().frame(width: width, height: size * 1.3).rotationEffect(.degrees(-45))
    }
}
