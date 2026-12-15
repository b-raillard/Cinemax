import SwiftUI

/// The four 2.6.0 motifs, the two 2.8.0 ones and the two 2.9.0 ones, which
/// MOVE: drawn on the same 100 × 100 grid and in the same ink as `MotifCanvas`,
/// from the approved mockups' SVG (« Nouveautés 2.6.0 », « Nouveautés 2.8.0 »,
/// « Illustrations Quoi de neuf 2.9 » variants B), each looping
/// its own small story. With Motion Effects off or Reduce Motion they
/// rest on the static drawing (`MotifMotion` at `nil`). The halo is drawn
/// around them by `WhatsNewIllustrationView`, like every motif.
struct WhatsNewAnimatedMotif: View {
    let kind: WhatsNewIllustration
    let ink: MotifInk

    @Environment(\.motionEffectsEnabled) private var motionEffects
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !motionEffects)) { context in
            let elapsed: Double? = motionEffects ? context.date.timeIntervalSince(start) : nil
            Canvas { ctx, size in
                ctx.scaleBy(x: size.width / 100, y: size.height / 100)
                MotifMotionDrawing(ink: ink).draw(kind, at: elapsed, in: &ctx)
            }
        }
        .onAppear { start = Date() }
    }
}

/// The mockup's CSS animations, as pure poses. `nil` = still: the static
/// drawing. Translations are in grid units (the CSS percentages of each
/// element's own box, already multiplied out); scales pivot on the element's
/// centre, except the typed bar, which grows from its left edge.
enum MotifMotion {
    /// One element's state. The default is the static drawing.
    struct Layer: Equatable {
        var opacity: Double = 1
        var scale: Double = 1
        var dx: Double = 0
        var dy: Double = 0
    }

    // MARK: « Demander un titre » — 5 s, ease-out

    struct Request: Equatable {
        /// The typed bar's scaleX.
        var typed: Double = 1
        var poster = Layer()
        var pill = Layer()
        var ping = Layer()
    }

    static let requestPeriod: Double = 5

    static func request(at elapsed: Double?) -> Request {
        guard let elapsed else { return Request() }
        let p = phase(elapsed, period: requestPeriod)
        return Request(
            typed: ease(p, [(0, 0), (0.06, 0), (0.28, 1), (1, 1)]),
            poster: Layer(opacity: ease(p, [(0, 0), (0.26, 0), (0.42, 1), (1, 1)]),
                          dy: ease(p, [(0, 3.68), (0.26, 3.68), (0.42, 0), (1, 0)])),
            pill: Layer(opacity: ease(p, [(0, 0), (0.44, 0), (0.54, 1), (1, 1)]),
                        scale: ease(p, [(0, 0.6), (0.44, 0.6), (0.54, 1.06), (0.60, 1), (0.68, 0.92), (0.74, 1), (1, 1)])),
            ping: Layer(opacity: ease(p, [(0, 0), (0.74, 0), (0.80, 1), (1, 1)]),
                        scale: ease(p, [(0, 0), (0.74, 0), (0.80, 1.35), (0.86, 1), (1, 1)])))
    }

    // MARK: « Les épisodes manquants » — 4.6 s, ease-out

    struct Missing: Equatable {
        /// The missing row's group opacity (over its own faded ink).
        var row: Double = 1
        var pill = Layer()
    }

    static let missingPeriod: Double = 4.6

    static func missing(at elapsed: Double?) -> Missing {
        guard let elapsed else { return Missing() }
        let p = phase(elapsed, period: missingPeriod)
        return Missing(
            row: ease(p, [(0, 0), (0.08, 0), (0.30, 1), (1, 1)]),
            pill: Layer(opacity: ease(p, [(0, 0), (0.32, 0), (0.48, 1), (1, 1)]),
                        scale: ease(p, [(0, 1), (0.48, 1), (0.66, 0.9), (0.74, 1), (1, 1)]),
                        dx: ease(p, [(0, 11.4), (0.32, 11.4), (0.48, 0), (1, 0)])))
    }

    // MARK: « Plus rapide à la maison » — ease-in-out loops

    struct Home: Equatable {
        /// The two accent dots between the phone and the house, phone side
        /// first; their opacity is absolute (0.7 at rest).
        var hops = [Layer(opacity: 0.7), Layer(opacity: 0.7)]
        /// The three faint dots of the long way out (0.3 at rest).
        var far = [0.3, 0.3, 0.3]
        /// The server's lit indicator.
        var led: Double = 1
    }

    static let hopPeriod: Double = 1.6
    static let hopDelays: [Double] = [0, 0.25]
    static let farPeriod: Double = 3.6
    static let farDelays: [Double] = [0, 0.6, 1.2]
    static let ledDelay: Double = 0.5

    static func home(at elapsed: Double?) -> Home {
        guard let elapsed else { return Home() }
        let hops = hopDelays.map { delay -> Layer in
            let q = due(elapsed, delay: delay, period: hopPeriod)
            return Layer(opacity: easeInOut(q, [(0, 0.25), (0.3, 1), (0.6, 0.7), (1, 0.25)]),
                         scale: easeInOut(q, [(0, 0.8), (0.3, 1.2), (0.6, 1), (1, 0.8)]))
        }
        let far = farDelays.map { easeInOut(due(elapsed, delay: $0, period: farPeriod), [(0, 0.15), (0.5, 0.45), (1, 0.15)]) }
        let led = easeInOut(due(elapsed, delay: ledDelay, period: hopPeriod), [(0, 1), (0.4, 0.35), (1, 1)])
        return Home(hops: hops, far: far, led: led)
    }

    // MARK: « La qualité de chaque épisode » — 4.4 s, ease-out

    static let tagPeriod: Double = 4.4
    static let tagDelays: [Double] = [0, 0.35, 0.7]

    /// The three tags, top (accent) first.
    static func tags(at elapsed: Double?) -> [Layer] {
        guard let elapsed else { return tagDelays.map { _ in Layer() } }
        return tagDelays.map { delay in
            let q = due(elapsed, delay: delay, period: tagPeriod)
            return Layer(opacity: ease(q, [(0, 0), (0.08, 0), (0.22, 1), (0.88, 1), (1, 0)]),
                         dx: ease(q, [(0, -7), (0.08, -7), (0.22, 0), (1, 0)]))
        }
    }

    // MARK: « Vos langues suivent la série » (2.8.0) — 5 s, ease-out

    /// The audio + subtitle pills of the three episodes, top first: they
    /// pop onto the first, then drop onto the next two.
    static let tracksPeriod: Double = 5
    static let tracksDelays: [Double] = [0, 0, 0.45]

    static func tracks(at elapsed: Double?) -> [Layer] {
        guard let elapsed else { return tracksDelays.map { _ in Layer() } }
        return tracksDelays.enumerated().map { index, delay in
            let q = due(elapsed, delay: delay, period: tracksPeriod)
            if index == 0 {
                return Layer(opacity: ease(q, [(0, 0), (0.08, 0), (0.16, 1), (1, 1)]),
                             scale: ease(q, [(0, 0.6), (0.08, 0.6), (0.16, 1.08), (0.22, 1), (1, 1)]))
            }
            // CSS translateY(-150 %) of the 11-unit pill row, then a 6 % overshoot.
            return Layer(opacity: ease(q, [(0, 0), (0.22, 0), (0.34, 1), (1, 1)]),
                         dy: ease(q, [(0, -16.5), (0.22, -16.5), (0.34, 0.66), (0.40, 0), (1, 0)]))
        }
    }

    // MARK: « Voir avant de demander » (2.8.0) — 5 s, ease-out

    struct Fiche: Equatable {
        var sheet = Layer()
        var cast = [Layer(), Layer(), Layer()]
        var pill = Layer()
    }

    static let fichePeriod: Double = 5
    static let castDelays: [Double] = [0, 0.2, 0.4]

    static func fiche(at elapsed: Double?) -> Fiche {
        guard let elapsed else { return Fiche() }
        let p = phase(elapsed, period: fichePeriod)
        let cast = castDelays.map { delay -> Layer in
            let q = due(elapsed, delay: delay, period: fichePeriod)
            return Layer(opacity: ease(q, [(0, 0), (0.30, 0), (0.40, 1), (1, 1)]),
                         scale: ease(q, [(0, 0.4), (0.30, 0.4), (0.40, 1.1), (0.46, 1), (1, 1)]))
        }
        return Fiche(
            // CSS translateY(22 %) of the 78-unit sheet.
            sheet: Layer(opacity: ease(p, [(0, 0), (0.06, 0), (0.26, 1), (1, 1)]),
                         dy: ease(p, [(0, 17.16), (0.06, 17.16), (0.26, 0), (1, 0)])),
            cast: cast,
            pill: Layer(opacity: ease(p, [(0, 0), (0.52, 0), (0.60, 1), (1, 1)]),
                        scale: ease(p, [(0, 0.6), (0.52, 0.6), (0.60, 1.06), (0.66, 1), (0.74, 0.9), (0.80, 1), (1, 1)])))
    }

    // MARK: « La barre » (2.9.0) — 4 s, ease-in-out, delay -2.4 s

    /// Two tabs of the bar (Films, Séries) slide together and fade, the
    /// accent « Bibliothèque » tab appears, then the freed slot.
    struct Hub: Equatable {
        var left = Layer()
        var right = Layer()
        var merged = Layer()
        var ghost = Layer()
    }

    static let hubPeriod: Double = 4
    /// The CSS `animation-delay: -2.4s`: the loop starts 2.4 s in, merged.
    static let hubLead: Double = 2.4

    static func hub(at elapsed: Double?) -> Hub {
        guard let elapsed else { return Hub() }
        let p = phase(elapsed + hubLead, period: hubPeriod)
        let apart: (Double) -> [(Double, Double)] = { x in [(0, x), (0.18, x), (0.40, 0), (1, 0)] }
        let fadeOut: [(Double, Double)] = [(0, 1), (0.18, 1), (0.40, 0), (1, 0)]
        return Hub(
            left: Layer(opacity: easeInOut(p, fadeOut), dx: easeInOut(p, apart(-7))),
            right: Layer(opacity: easeInOut(p, fadeOut), dx: easeInOut(p, apart(17))),
            merged: Layer(opacity: easeInOut(p, [(0, 0), (0.34, 0), (0.46, 1), (1, 1)])),
            ghost: Layer(opacity: easeInOut(p, [(0, 0), (0.46, 0), (0.60, 1), (1, 1)])))
    }

    // MARK: « Le nouvel onglet » (2.9.0) — 3.6 s, cubic-bezier(.3,1.4,.5,1), delay -1.6 s

    static let dropPeriod: Double = 3.6
    static let dropLead: Double = 1.6
    private static let dropEase = DuoFoldTimeline.bezier(0.3, 1.4, 0.5, 1)

    /// The « TV » tab falling into its slot; it overshoots a little (the
    /// curve's 1.4), its opacity held within 0…1.
    static func drop(at elapsed: Double?) -> Layer {
        guard let elapsed else { return Layer() }
        let p = phase(elapsed + dropLead, period: dropPeriod)
        let opacity = DuoFoldTimeline.value(p, [(0, 0), (0.15, 0), (0.38, 1), (1, 1)], dropEase)
        return Layer(opacity: min(1, max(0, opacity)),
                     dy: DuoFoldTimeline.value(p, [(0, -22), (0.15, -22), (0.38, 0), (1, 0)], dropEase))
    }

    // MARK: Clock

    /// Where `time` falls in a loop of `period` seconds, 0 ..< 1.
    static func phase(_ time: Double, period: Double) -> Double {
        let t = time.truncatingRemainder(dividingBy: period) / period
        return t < 0 ? t + 1 : t
    }

    /// A delayed element's phase: before its delay it sits on its first
    /// keyframe (CSS would flash the resting pose), then it loops.
    static func due(_ elapsed: Double, delay: Double, period: Double) -> Double {
        elapsed < delay ? 0 : phase(elapsed - delay, period: period)
    }

    private static func ease(_ p: Double, _ frames: [(Double, Double)]) -> Double {
        DuoFoldTimeline.value(p, frames, DuoFoldTimeline.easeOut)
    }

    private static func easeInOut(_ p: Double, _ frames: [(Double, Double)]) -> Double {
        DuoFoldTimeline.value(p, frames, DuoFoldTimeline.easeInOut)
    }
}

/// Draws one pose of a 2.6.0 motif into a context already scaled to the
/// 100 × 100 grid. Every rectangle, dot and opacity is the mockup's.
private struct MotifMotionDrawing {
    let ink: MotifInk

    func draw(_ kind: WhatsNewIllustration, at elapsed: Double?, in ctx: inout GraphicsContext) {
        switch kind {
        case .seerrRequests: request(MotifMotion.request(at: elapsed), &ctx)
        case .missingEpisodes: missing(MotifMotion.missing(at: elapsed), &ctx)
        case .localAddress: home(MotifMotion.home(at: elapsed), &ctx)
        case .episodeQuality: quality(MotifMotion.tags(at: elapsed), &ctx)
        case .rememberedTracks: tracks(MotifMotion.tracks(at: elapsed), &ctx)
        case .requestFiche: fiche(MotifMotion.fiche(at: elapsed), &ctx)
        case .libraryHub: hub(MotifMotion.hub(at: elapsed), &ctx)
        case .liveTvTab: drop(MotifMotion.drop(at: elapsed), &ctx)
        default: break
        }
    }

    /// Three episodes of one show; the audio pill (accent) and the subtitle
    /// pill land on the first, then on the next two.
    private func tracks(_ rows: [MotifMotion.Layer], _ ctx: inout GraphicsContext) {
        for (pills, y) in zip(rows, [16.0, 42, 68] as [CGFloat]) {
            rect(&ctx, box(10, y, 30, 18), 4, ink.tileHigh)
            triangle(&ctx, [CGPoint(x: 22, y: y + 5.5), CGPoint(x: 29, y: y + 9), CGPoint(x: 22, y: y + 12.5)], ink.mark, 0.5)
            layer(&ctx, pills, around: CGPoint(x: 68, y: y + 9)) { g in
                rect(&g, box(46, y + 3.5, 22, 11), 5.5, ink.accent)
                rect(&g, box(52, y + 7.5, 10, 3), 1.5, ink.text)
                rect(&g, box(72, y + 3.5, 18, 11), 5.5, ink.tile)
                rect(&g, box(76.5, y + 7.5, 9, 3), 1.5, ink.mark, 0.6)
            }
        }
    }

    /// A request card opens into its page: backdrop, title, the cast one by
    /// one, then the accent « Demander » pill is pressed.
    private func fiche(_ pose: MotifMotion.Fiche, _ ctx: inout GraphicsContext) {
        rect(&ctx, box(8, 38, 16, 24), 3, ink.tileHigh)
        layer(&ctx, pose.sheet, around: CGPoint(x: 60, y: 51)) { g in
            rect(&g, box(30, 12, 60, 78), 8, ink.tile)
            rect(&g, box(30, 12, 60, 28), 8, ink.tileHigh)
            rect(&g, box(30, 32, 60, 8), 0, ink.tileHigh)
            triangle(&g, [CGPoint(x: 55, y: 20), CGPoint(x: 64, y: 26), CGPoint(x: 55, y: 32)], ink.mark, 0.45)
            rect(&g, box(36, 45, 32, 4), 2, ink.text, 0.8)
            rect(&g, box(36, 52, 22, 3), 1.5, ink.mark, 0.45)
        }
        for (face, x) in zip(pose.cast, [41.0, 53, 65] as [CGFloat]) {
            layer(&ctx, face, around: CGPoint(x: x, y: 64)) { g in
                dot(&g, x, 64, 4.5, ink.tileHigh)
            }
        }
        layer(&ctx, pose.pill, around: CGPoint(x: 53, y: 79)) { g in
            rect(&g, box(36, 74, 34, 10), 5, ink.accent)
            rect(&g, box(43, 77.5, 20, 3), 1.5, ink.text)
        }
    }

    /// A search field being typed, the poster it found, the accent « Demander »
    /// pill on it, and a dot saying the request is on its way.
    private func request(_ pose: MotifMotion.Request, _ ctx: inout GraphicsContext) {
        rect(&ctx, box(14, 14, 72, 14), 7, ink.tile)
        dot(&ctx, 23, 21, 3.2, ink.mark, 0.55)
        var typed = ctx
        typed.translateBy(x: 31, y: 0)
        typed.scaleBy(x: pose.typed, y: 1)
        typed.translateBy(x: -31, y: 0)
        rect(&typed, box(31, 19.5, 30, 3), 1.5, ink.mark, 0.5)
        layer(&ctx, pose.poster, around: CGPoint(x: 50, y: 57)) { g in
            rect(&g, box(33, 34, 34, 46), 6, ink.tileHigh)
            rect(&g, box(39, 41, 22, 3), 1.5, ink.mark, 0.45)
            rect(&g, box(39, 47, 14, 3), 1.5, ink.mark, 0.35)
        }
        layer(&ctx, pose.pill, around: CGPoint(x: 50, y: 77)) { g in
            rect(&g, box(27, 70, 46, 14), 7, ink.accent)
            rect(&g, box(43, 75.5, 22, 3), 1.5, ink.text)
            rect(&g, box(33.5, 75.75, 6, 2.5), 1.25, ink.text)
            rect(&g, box(35.5, 73.75, 2, 6.5), 1, ink.text)
        }
        layer(&ctx, pose.ping, around: CGPoint(x: 67, y: 34)) { g in
            dot(&g, 67, 34, 4.5, ink.accent)
        }
    }

    /// Three episode rows; the missing middle one fades into its place and the
    /// accent report pill slides in beside it, then is pressed.
    private func missing(_ pose: MotifMotion.Missing, _ ctx: inout GraphicsContext) {
        rect(&ctx, box(12, 18, 28, 17), 4, ink.tile)
        rect(&ctx, box(46, 22, 38, 3), 1.5, ink.mark, 0.5)
        rect(&ctx, box(46, 28, 24, 3), 1.5, ink.mark, 0.35)
        layer(&ctx, MotifMotion.Layer(opacity: pose.row), around: CGPoint(x: 39, y: 50)) { g in
            rect(&g, box(12, 41.5, 28, 17), 4, ink.tileHigh, 0.4)
            rect(&g, box(46, 45.5, 20, 3), 1.5, ink.mark, 0.3)
        }
        layer(&ctx, pose.pill, around: CGPoint(x: 65, y: 56.5)) { g in
            rect(&g, box(46, 51, 38, 11), 5.5, ink.accent)
            dot(&g, 54, 56.5, 2.2, ink.text)
            rect(&g, box(59, 55, 19, 3), 1.5, ink.text)
        }
        rect(&ctx, box(12, 65, 28, 17), 4, ink.tile)
        rect(&ctx, box(46, 69, 38, 3), 1.5, ink.mark, 0.5)
        rect(&ctx, box(46, 75, 24, 3), 1.5, ink.mark, 0.35)
    }

    /// The house holding the server and the phone beside it: accent dots hop
    /// the short way home, the long way out stays faint and slow.
    private func home(_ pose: MotifMotion.Home, _ ctx: inout GraphicsContext) {
        triangle(&ctx, [CGPoint(x: 12, y: 46), CGPoint(x: 38, y: 24), CGPoint(x: 64, y: 46)], ink.tileHigh)
        rect(&ctx, box(17, 44, 42, 36), 4, ink.tile)
        rect(&ctx, box(26, 52, 24, 8), 2.5, ink.tileHigh)
        dot(&ctx, 44, 56, 2, ink.accent, pose.led)
        rect(&ctx, box(26, 64, 24, 8), 2.5, ink.tileHigh)
        dot(&ctx, 44, 68, 2, ink.mark, 0.5)
        for (hop, centre) in zip(pose.hops, [CGPoint(x: 70, y: 62), CGPoint(x: 64.5, y: 64)]) {
            dot(&ctx, centre.x, centre.y, 2.2 * hop.scale, ink.accent, hop.opacity)
        }
        rect(&ctx, box(74, 48, 16, 30), 4, ink.tileHigh)
        rect(&ctx, box(76.5, 52, 11, 15), 2.5, ink.accent)
        for (opacity, centre) in zip(pose.far, [CGPoint(x: 72, y: 36), CGPoint(x: 78, y: 29), CGPoint(x: 84, y: 22)]) {
            dot(&ctx, centre.x, centre.y, 1.6, ink.mark, opacity)
        }
    }

    /// A poster; its three tags arrive one after another, the accent one first.
    private func quality(_ tags: [MotifMotion.Layer], _ ctx: inout GraphicsContext) {
        rect(&ctx, box(14, 20, 38, 56), 6, ink.tileHigh)
        triangle(&ctx, [CGPoint(x: 28, y: 40), CGPoint(x: 40, y: 48), CGPoint(x: 28, y: 56)], ink.mark, 0.5)
        let rows = [TagRow(y: 26, fill: ink.accent, mark: ink.text, markOpacity: 1, width: 16),
                    TagRow(y: 43, fill: ink.tile, mark: ink.mark, markOpacity: 0.5, width: 12),
                    TagRow(y: 60, fill: ink.tile, mark: ink.mark, markOpacity: 0.5, width: 18)]
        for (tag, row) in zip(tags, rows) {
            layer(&ctx, tag, around: CGPoint(x: 72, y: row.y + 5.5)) { g in
                rect(&g, box(58, row.y, 28, 11), 5.5, row.fill)
                rect(&g, box(64, row.y + 4, row.width, 3), 1.5, row.mark, row.markOpacity)
            }
        }
    }

    /// One quality tag: its row, its pill and the label mark inside.
    private struct TagRow {
        let y: CGFloat
        let fill: Color
        let mark: Color
        let markOpacity: Double
        let width: CGFloat
    }

    /// The mock-up's `translate(50 50) scale(1.13) translate(-50 -50)`
    /// around both 2.9.0 bars: they are drawn at 1.13 about the centre.
    private func barScaled(_ ctx: inout GraphicsContext, _ body: (inout GraphicsContext) -> Void) {
        var g = ctx
        g.translateBy(x: 50, y: 50)
        g.scaleBy(x: 1.13, y: 1.13)
        g.translateBy(x: -50, y: -50)
        body(&g)
    }

    /// « La barre »: a tab bar whose two middle tabs merge into the accent
    /// « Bibliothèque » tab, and the slot they free, outlined in dashes.
    private func hub(_ pose: MotifMotion.Hub, _ ctx: inout GraphicsContext) {
        barScaled(&ctx) { g in
            rect(&g, box(6, 37, 88, 26), 13, ink.tile)
            dot(&g, 17.5, 50, 4.4, ink.tileHigh)
            for pill in [pose.left, pose.right] {
                layer(&g, pill, around: CGPoint(x: 36, y: 50)) { h in
                    rect(&h, box(30, 45, 12, 10), 5, ink.tileHigh)
                }
            }
            layer(&g, pose.merged, around: CGPoint(x: 40, y: 50)) { h in
                rect(&h, box(28, 44, 24, 12), 6, ink.accent)
                rect(&h, box(35.6, 46.6, 1.9, 6.8), 0.9, ink.onAccent)
                rect(&h, box(39, 47.8, 1.9, 5.6), 0.9, ink.onAccent)
                rect(&h, box(42.4, 46.6, 1.9, 6.8), 0.9, ink.onAccent)
            }
            layer(&g, pose.ghost, around: CGPoint(x: 62.3, y: 50)) { h in
                h.stroke(Path(roundedRect: box(56.8, 44.8, 11, 10.4), cornerRadius: 5.2),
                         with: .color(ink.accent), style: StrokeStyle(lineWidth: 1.6, dash: [3, 2.4]))
            }
            dot(&g, 75, 50, 4.4, ink.tileHigh)
            dot(&g, 86, 50, 4.4, ink.tileHigh)
        }
    }

    /// « Le nouvel onglet »: the accent « TV » tab, a small screen on its
    /// stand, drops into the bar between the library tab and the last one.
    private func drop(_ tab: MotifMotion.Layer, _ ctx: inout GraphicsContext) {
        barScaled(&ctx) { g in
            rect(&g, box(6, 37, 88, 26), 13, ink.tile)
            dot(&g, 19, 50, 5, ink.tileHigh)
            rect(&g, box(28, 44, 22, 12), 6, ink.tileHigh)
            layer(&g, tab, around: CGPoint(x: 63, y: 50)) { h in
                rect(&h, box(54, 43, 18, 14), 7, ink.accent)
                rect(&h, box(58.6, 46.8, 8.8, 5.6), 1.4, ink.onAccent)
                rect(&h, box(61, 53.2, 4, 1.2), 0.6, ink.onAccent)
            }
            dot(&g, 82, 50, 5, ink.tileHigh)
        }
    }

    // MARK: Primitives

    /// Draws `body` with `l`'s opacity, offset and scale around `centre`.
    private func layer(_ ctx: inout GraphicsContext, _ l: MotifMotion.Layer, around centre: CGPoint,
                       _ body: (inout GraphicsContext) -> Void) {
        var g = ctx
        g.opacity *= l.opacity
        g.translateBy(x: centre.x + l.dx, y: centre.y + l.dy)
        g.scaleBy(x: l.scale, y: l.scale)
        g.translateBy(x: -centre.x, y: -centre.y)
        body(&g)
    }

    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    private func rect(_ ctx: inout GraphicsContext, _ frame: CGRect, _ r: CGFloat, _ color: Color,
                      _ opacity: Double = 1) {
        ctx.fill(Path(roundedRect: frame, cornerRadius: r), with: .color(color.opacity(opacity)))
    }

    private func dot(_ ctx: inout GraphicsContext, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat,
                     _ color: Color, _ opacity: Double = 1) {
        ctx.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)),
                 with: .color(color.opacity(opacity)))
    }

    private func triangle(_ ctx: inout GraphicsContext, _ points: [CGPoint], _ color: Color, _ opacity: Double = 1) {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        ctx.fill(path, with: .color(color.opacity(opacity)))
    }
}
