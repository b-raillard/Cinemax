import SwiftUI

// MARK: - Shared shimmer phase environment key

extension EnvironmentValues {
    /// Shimmer phase (-1...1) shared by all `SkeletonBlock`s on a page, driven
    /// by one `TimelineView` hoisted to `MediaPageSkeleton` instead of each
    /// block running its own 120 Hz timeline. `nil` (the default) means no
    /// shared clock is present — `SkeletonBlock` then falls back to its own
    /// standalone `TimelineView` so it keeps working outside `MediaPageSkeleton`.
    @Entry var skeletonPhase: Double? = nil
}

// MARK: - Skeleton building blocks

/// Shimmering placeholder block used to sketch a screen's layout while its
/// data loads (replaces the centered spinner on Home / Library, which gave no
/// hint of what was coming and made load latency feel longer).
///
/// The sweep is a translating linear-gradient highlight; when Motion Effects
/// is off the block renders as a static tinted shape (no animation at all,
/// matching the app-wide motion gate).
struct SkeletonBlock: View {
    var cornerRadius: CGFloat = CinemaRadius.large

    @Environment(\.motionEffectsEnabled) private var motionEffects
    @Environment(\.skeletonPhase) private var sharedPhase

    /// Sweep period in seconds.
    fileprivate static let period: Double = 1.4

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(CinemaColor.surfaceContainerHigh)
            .overlay {
                if motionEffects {
                    if let sharedPhase {
                        // A `MediaPageSkeleton` ancestor already drives one
                        // shared clock — reuse its phase instead of running
                        // another per-block `TimelineView` (up to 43 of them
                        // on Library otherwise, all reading the same wall
                        // clock in lockstep).
                        GeometryReader { geo in
                            shimmer(phase: sharedPhase, in: geo)
                        }
                    } else {
                        // Standalone fallback (no shared clock in the
                        // environment): clock-driven sweep via TimelineView
                        // rather than a `withAnimation(.repeatForever)`
                        // started in `onAppear` — that pattern silently fails
                        // to animate when the block is part of the screen's
                        // initial render (the state change lands inside an
                        // already-committed transaction and the shimmer
                        // freezes). Deriving the phase from the timeline date
                        // can't be dropped, and all blocks sweep in sync.
                        TimelineView(.animation) { context in
                            let t = context.date.timeIntervalSinceReferenceDate
                            // 0…1 over each period, remapped to -1…1 so the
                            // highlight travels from fully off-screen left to
                            // fully off-screen right, then restarts.
                            let phase = (t.truncatingRemainder(dividingBy: Self.period)) / Self.period * 2 - 1
                            GeometryReader { geo in
                                shimmer(phase: phase, in: geo)
                            }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func shimmer(phase: Double, in geo: GeometryProxy) -> some View {
        LinearGradient(
            colors: [
                .clear,
                CinemaColor.surfaceContainerHighest.opacity(0.9),
                .clear
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: geo.size.width * 0.6)
        .offset(x: phase * geo.size.width * 1.6)
    }
}

// MARK: - Page skeleton (Home / Library browse)

/// Full-page placeholder mirroring the hero + content-rows layout shared by
/// `HomeScreen` and `MediaLibraryScreen`'s browse view. Sizing is injected by
/// the caller so the skeleton matches the screen's own adaptive metrics
/// (tvOS vs iPhone vs iPad) without duplicating them here.
struct MediaPageSkeleton: View {
    enum RowKind {
        /// 16:9 wide cards (continue watching).
        case wide
        /// 2:3 poster cards (recently added, genre rows).
        case poster
    }

    let heroHeight: CGFloat
    let rows: [RowKind]
    let posterCardWidth: CGFloat
    let wideCardWidth: CGFloat
    let horizontalPadding: CGFloat
    /// tvOS Home: the hero's block fills the screen like the backdrop it
    /// stands for (`HomeHeroBackdropFrame`), over rows laid out like
    /// `ContentRow`'s.
    var fullScreenHero = false
    /// The iPad's hero starts at the top edge of the screen: the part of its
    /// height behind the bars.
    var underBars: CGFloat = 0

    @Environment(\.motionEffectsEnabled) private var motionEffects

    var body: some View {
        // One shared clock for every `SkeletonBlock` on the page (up to 43 on
        // Library) instead of each block running its own `TimelineView` —
        // they all read the same wall clock, so a single phase computed here
        // and broadcast via `.skeletonPhase` is pixel-identical to the old
        // per-block version. Skipped entirely when Motion Effects is off so
        // no clock ever ticks behind static blocks.
        if motionEffects {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let phase = (t.truncatingRemainder(dividingBy: SkeletonBlock.period)) / SkeletonBlock.period * 2 - 1
                content
                    .environment(\.skeletonPhase, phase)
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
            if fullScreenHero {
                Color.clear.frame(height: heroHeight)
            } else {
                SkeletonBlock(cornerRadius: 0)
                    .frame(maxWidth: .infinity)
                    .frame(height: heroHeight)
                    .padding(.top, -underBars)
            }

            ForEach(Array(rows.enumerated()), id: \.offset) { _, kind in
                rowSkeleton(kind)
            }

            Spacer(minLength: 0)
        }
        // Static sketch — never scrollable, never interactive.
        .allowsHitTesting(false)
        // `minWidth: 0` on purpose: the rows are ten fixed cards, far wider
        // than the screen, and a frame with only a maximum reports its
        // CONTENT's width. The skeleton then widened the screen's root stack,
        // which pushed everything pinned to that stack's corners (the season's
        // boughs) off-screen — and they slid back in from the sides when the
        // skeleton left (owner's recording, 2026-11-20).
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        // Home on tvOS: the rows run to the screen's edges, like the real ones.
        .clipShape(Rectangle().inset(by: fullScreenHero || underBars > 0 ? -CinemaSpacing.spacing20 : 0))
        #if os(tvOS)
        .background(alignment: .top) {
            if fullScreenHero { HomeHeroSkeletonBackdrop(heroHeight: heroHeight) }
        }
        #endif
    }

    @ViewBuilder
    private func rowSkeleton(_ kind: RowKind) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            // Row title placeholder.
            SkeletonBlock(cornerRadius: CinemaRadius.small)
                .frame(width: 160, height: CinemaScale.pt(18))
                // The height `ContentRow`'s title takes there, so that the
                // cards land where their placeholders were.
                .frame(height: fullScreenHero ? CinemaScale.pt(38) : nil)
                .padding(.horizontal, horizontalPadding)

            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                switch kind {
                case .wide:
                    ForEach(0..<6, id: \.self) { _ in
                        SkeletonBlock()
                            .frame(width: wideCardWidth, height: wideCardWidth * 9 / 16)
                    }
                case .poster:
                    ForEach(0..<10, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                            SkeletonBlock()
                                .frame(width: posterCardWidth, height: posterCardWidth * 3 / 2)
                            SkeletonBlock(cornerRadius: CinemaRadius.small)
                                .frame(width: posterCardWidth * 0.7, height: CinemaScale.pt(12))
                        }
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, fullScreenHero ? CinemaSpacing.spacing2 : 0)
        }
    }
}

// MARK: - Grid skeleton (Library « Tout afficher »)

/// Full-page placeholder mirroring `MediaLibraryScreen`'s flat grid: the count
/// line (tvOS: the top bar's title + count) over a grid of posters. The
/// library opens on it when the layout setting is « Tout afficher » — the
/// hero skeleton announced a page that never came.
struct MediaGridSkeleton: View {
    /// The grid's own columns, so a block sits exactly where a poster lands.
    let columns: [GridItem]
    let spacing: CGFloat
    let horizontalPadding: CGFloat
    /// Enough to fill the tallest window; the rest is clipped.
    let cellCount: Int
    /// tvOS draws the screen's title above the count.
    var showsTitle = false

    @Environment(\.motionEffectsEnabled) private var motionEffects

    var body: some View {
        // One shared clock for every block — see `MediaPageSkeleton`.
        if motionEffects {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let phase = (t.truncatingRemainder(dividingBy: SkeletonBlock.period)) / SkeletonBlock.period * 2 - 1
                content
                    .environment(\.skeletonPhase, phase)
            }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                if showsTitle {
                    SkeletonBlock(cornerRadius: CinemaRadius.small)
                        .frame(width: 220, height: CinemaScale.pt(30))
                }
                SkeletonBlock(cornerRadius: CinemaRadius.small)
                    .frame(width: 110, height: CinemaScale.pt(18))
            }
            .padding(.horizontal, horizontalPadding)

            // A fixed handful of blocks, and nothing scrolls.
            LazyVGrid(columns: columns, spacing: spacing) {
                ForEach(0..<cellCount, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                        SkeletonBlock()
                            .aspectRatio(2 / 3, contentMode: .fit)
                        // Title, then the year / rating line.
                        SkeletonBlock(cornerRadius: CinemaRadius.small)
                            .frame(height: CinemaScale.pt(14))
                            .padding(.trailing, CinemaSpacing.spacing6)
                        SkeletonBlock(cornerRadius: CinemaRadius.small)
                            .frame(width: 44, height: CinemaScale.pt(12))
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)

            Spacer(minLength: 0)
        }
        .padding(.top, CinemaSpacing.spacing3)
        .allowsHitTesting(false)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }
}

#if DEBUG
#Preview("MediaPageSkeleton") {
    MediaPageSkeleton(
        heroHeight: 360,
        rows: [.wide, .poster],
        posterCardWidth: 140,
        wideCardWidth: 280,
        horizontalPadding: CinemaSpacing.spacing3
    )
    .background(CinemaColor.surface)
}
#endif

// MARK: - Content reveal after a skeleton

/// The content that replaces a skeleton (Home, the library) fades in and rises
/// a few points, block after block. It plays each time the skeleton leaves —
/// first load and pull-to-refresh alike — and never when content changes in
/// place: a row arriving later, a lazy row re-created by scrolling, a return to
/// the tab. The screen notes its skeleton's visibility on a `ContentRevealClock`;
/// a block animates only if it appears within `window` of the moment the
/// skeleton left.
enum ContentReveal {
    nonisolated static func shouldAnimate(now: Date, revealStartedAt: Date?, window: TimeInterval = 1.0) -> Bool {
        guard let revealStartedAt else { return false }
        let elapsed = now.timeIntervalSince(revealStartedAt)
        return elapsed >= 0 && elapsed < window
    }

    /// Whether a block draws hidden. Decided from BODY, so the block's first
    /// frame is already hidden and `onAppear` can animate a real change.
    nonisolated static func startsHidden(revealed: Bool, motionEnabled: Bool, now: Date, revealStartedAt: Date?) -> Bool {
        !revealed && motionEnabled && shouldAnimate(now: now, revealStartedAt: revealStartedAt)
    }
}

/// When a screen's skeleton last gave way to content. A REFERENCE noted from the
/// screen's `body` (idempotent: only the visible → hidden edge stamps), so the
/// stamp exists before any revealed block's `onAppear` runs — whatever order
/// SwiftUI gives `onChange` and `onAppear` — and writing it re-renders nothing.
@MainActor
final class ContentRevealClock {
    private(set) var startedAt: Date?
    private var skeletonVisible = false

    func noteSkeleton(visible: Bool, motionEnabled: Bool, now: Date = .now) {
        if visible {
            skeletonVisible = true
        } else if skeletonVisible {
            skeletonVisible = false
            startedAt = motionEnabled ? now : nil
        }
    }

    /// `noteSkeleton`, returning `skeletonVisible` — usable as a `let` in a
    /// `body`, where a bare call is not a view.
    func noting(skeletonVisible: Bool, motionEnabled: Bool) -> Bool {
        noteSkeleton(visible: skeletonVisible, motionEnabled: motionEnabled)
        return skeletonVisible
    }
}

extension EnvironmentValues {
    /// The screen's reveal clock; `nil` outside a screen that reveals.
    @Entry var contentRevealClock: ContentRevealClock?
}

private struct ContentRevealModifier: ViewModifier {
    let step: Int
    @Environment(\.contentRevealClock) private var clock
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    @State private var revealed = false

    func body(content: Content) -> some View {
        let hidden = ContentReveal.startsHidden(
            revealed: revealed, motionEnabled: motionEnabled, now: .now, revealStartedAt: clock?.startedAt
        )
        content
            // A fade only. The blocks used to RISE 10 pt as well: on every tab
            // change the whole page slid up over the skeleton and the backdrop —
            // the owner found it « super bizarre » on device (2026-11-20).
            .opacity(hidden ? 0 : 1)
            .onAppear {
                guard !revealed else { return }
                if hidden {
                    // A real false → true change, so SwiftUI animates it.
                    let delay = Double(min(step, 3)) * CinemaMotion.revealStagger
                    withAnimation(CinemaMotion.contentReveal.delay(delay)) { revealed = true }
                } else {
                    revealed = true
                }
            }
    }
}

extension View {
    /// Fade-in after a skeleton — no movement; `step` orders the stagger
    /// (0 = hero). Apply to the first screenful only.
    func contentReveal(step: Int) -> some View {
        modifier(ContentRevealModifier(step: step))
    }
}
