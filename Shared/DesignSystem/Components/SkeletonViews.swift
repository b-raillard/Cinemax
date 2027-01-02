import SwiftUI

// MARK: - Shared shimmer phase environment key

extension EnvironmentValues {
    /// Shimmer phase (-1...1) shared by all `SkeletonBlock`s on a page, driven
    /// by one `TimelineView` (`asPlaceholder`) instead of each
    /// block running its own 120 Hz timeline. `nil` (the default) means no
    /// shared clock is present — `SkeletonBlock` then falls back to its own
    /// standalone `TimelineView` so it keeps working outside a page's placeholder.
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
    private static let period: Double = 1.4

    /// 0…1 over each period, remapped to -1…1 so the highlight travels from
    /// fully off-screen left to fully off-screen right, then restarts.
    fileprivate static func phase(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period * 2 - 1
    }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(CinemaColor.surfaceContainerHigh)
            .overlay {
                if motionEffects {
                    if let sharedPhase {
                        // The page's placeholder already drives one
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
                            GeometryReader { geo in
                                shimmer(phase: Self.phase(at: context.date), in: geo)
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

// MARK: - A page's placeholder

/// Turns a page drawn with sample data into its placeholder: the REAL
/// components, whose texts SwiftUI draws as bars (`.redacted`) and whose
/// pictures are shimmering blocks (`CinemaLazyImage`, `BackdropFallbackView`).
/// Nothing is measured twice, so nothing moves when the content arrives.
///
/// Never interactive and never focusable, so no real button goes in it
/// (`HeroButtonsPlaceholder`). VoiceOver skips it, or reads `label`.
private struct PlaceholderModifier: ViewModifier {
    let label: String?
    @Environment(\.motionEffectsEnabled) private var motionEffects

    func body(content: Content) -> some View {
        Group {
            if motionEffects {
                // One shared clock for every `SkeletonBlock` of the page: they
                // all read the same wall clock. Each tick changes that one
                // environment value, so only the blocks are redrawn.
                TimelineView(.animation) { context in
                    content.environment(\.skeletonPhase, SkeletonBlock.phase(at: context.date))
                }
            } else {
                content
            }
        }
        .redacted(reason: .placeholder)
        .disabled(true)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "")
        .accessibilityHidden(label == nil)
    }
}

extension View {
    /// See `PlaceholderModifier`.
    func asPlaceholder(label: String? = nil) -> some View {
        modifier(PlaceholderModifier(label: label))
    }

    /// A control in a placeholder: the shape and the size of the real one, in
    /// the tone SwiftUI gives a redacted text.
    func placeholderShape(cornerRadius: CGFloat = CinemaRadius.large) -> some View {
        // Measured whole: a redacted symbol is wider than itself.
        unredacted().hidden().overlay {
            RoundedRectangle(cornerRadius: cornerRadius).fill(CinemaColor.onSurface.opacity(0.14))
        }
    }
}

/// What a placeholder's texts are measured on; never read by anyone.
enum PlaceholderSample {
    static let title = "Lorem ipsum"
    static let meta = "2026 · 1h 52m · Lorem"
    static let year = "2026"
    static let overview = String(repeating: "Lorem ipsum dolor sit amet ", count: 8)
    static let genres = ["Lorem", "Consectetur", "Adipiscing", "Dolore", "Tempor", "Incididunt", "Labore", "Aliqua", "Veniam", "Nostrud"]
}

// MARK: - Page skeleton (Home / Library browse)

enum MediaPageSkeletonRow: Equatable, Sendable {
    /// 16:9 wide cards (continue watching, next up).
    case wide
    /// 2:3 poster cards (recently added, genre rows).
    case poster
    /// Posters too, under a title in the season's face.
    case season
}

/// Home's rows before anything is known: those the settings turn on, in the
/// page's order. What a server leaves empty cannot be foreseen.
enum HomeSkeletonRows {
    nonisolated static func rows(showsResume: Bool, hasSeasonRow: Bool, showsNextUp: Bool) -> [MediaPageSkeletonRow] {
        var rows: [MediaPageSkeletonRow] = []
        if showsResume { rows.append(.wide) }
        if hasSeasonRow { rows.append(.season) }
        if showsNextUp { rows.append(.wide) }
        rows.append(.poster)
        return Array(rows.prefix(3))
    }
}

/// The placeholder of a page made of a hero over rows of cards (Home, Films,
/// Séries), drawn like the page itself: the same scroll view under the bars,
/// the caller's hero, `ContentRow`s of `WideCard`s and `PosterCard`s.
/// The caller ends it with `.asPlaceholder()` — on Apple TV after
/// `homeHeroStage`, the backdrop being part of the sketch.
struct MediaPageSkeleton<Hero: View>: View {
    let rows: [MediaPageSkeletonRow]
    let posterCardWidth: CGFloat
    let wideCardWidth: CGFloat
    /// Between the hero and the first row: the page's own.
    var heroGap = CinemaSpacing.spacing6
    /// The season row's title (`ContentRow.titleFont`).
    var seasonTitleFont: Font?
    /// Apple TV: the « Bibliothèque » hub's pages are cut under its pills.
    var clips = false
    @ViewBuilder let hero: Hero

    @Environment(\.tightPosterCaption) private var tightCaption

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero.padding(.bottom, heroGap)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, kind in
                    row(kind).padding(.bottom, CinemaSpacing.spacing6)
                }
            }
        }
        .scrollDisabled(true)
        #if os(tvOS)
        .scrollClipDisabled(!clips)
        #endif
    }

    private func row(_ kind: MediaPageSkeletonRow) -> some View {
        ContentRow(
            title: PlaceholderSample.title, titleFont: kind == .season ? seasonTitleFont : nil, data: 0..<10, id: \.self
        ) { _ in
            switch kind {
            case .wide:
                WideCard(title: PlaceholderSample.title, imageURL: nil, subtitle: PlaceholderSample.year)
                    .frame(width: wideCardWidth)
            case .poster, .season:
                PosterCard(title: PlaceholderSample.title, imageURL: nil, subtitle: PlaceholderSample.year, tightCaption: tightCaption)
                    .frame(width: posterCardWidth)
            }
        }
    }
}

// MARK: - Grid skeleton (Library « Tout afficher »)

/// The posters of a grid while they load, on the grid's own columns.
struct PosterGridSkeleton: View {
    let columns: [GridItem]
    let spacing: CGFloat
    /// Enough to fill the tallest window.
    let cellCount: Int

    @Environment(\.tightPosterCaption) private var tightCaption

    var body: some View {
        LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(0..<cellCount, id: \.self) { _ in
                PosterCard(title: PlaceholderSample.title, imageURL: nil, subtitle: PlaceholderSample.year, tightCaption: tightCaption)
            }
        }
    }
}

// MARK: - A skeleton's exit

/// A page's skeleton, faded out over what replaces it. An opacity of its own
/// rather than an `if` and a transition: on iPad the scene becomes active in
/// the frame that removes the skeleton (the last known Home arrives that
/// early), that second update dropped the transition, and the page stayed
/// empty until its content showed (filmed, 2027-01-01).
struct SkeletonLayer<Skeleton: View>: View {
    let isShown: Bool
    @ViewBuilder let skeleton: Skeleton

    @Environment(\.motionEffectsEnabled) private var motionEffects
    /// Still drawn once `isShown` is off, while it fades.
    @State private var lingers = false
    @State private var opacity: Double = 1

    var body: some View {
        ZStack {
            if isShown || lingers {
                skeleton
                    // The bars settle during the fade: their move, animated
                    // with it, pushed the sketch 64 pt down and back.
                    .transaction { $0.animation = nil }
                    .opacity(isShown ? 1 : opacity)
            }
        }
        .onChange(of: isShown, initial: true) { _, shown in
            if shown {
                lingers = true
                opacity = 1
            } else if lingers {
                withAnimation(CinemaMotion.gated(CinemaMotion.skeletonFade, enabled: motionEffects)) {
                    opacity = 0
                } completion: {
                    // Not if it came back meanwhile.
                    if opacity == 0 { lingers = false }
                }
            }
        }
    }
}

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

/// When the grid shows placeholder cells rather than « Aucun résultat ».
enum LibraryGridPolicy {
    /// Nothing listed yet, and nothing said either. Not only while a page is on
    /// its way: the grid draws once before it asks for its first one, and
    /// « Aucun résultat » flashed.
    static func awaitsFirstPage(isEmpty: Bool, isLoading: Bool, hasLoadedAll: Bool, hasFailed: Bool) -> Bool {
        isEmpty && (isLoading || (!hasLoadedAll && !hasFailed))
    }
}
