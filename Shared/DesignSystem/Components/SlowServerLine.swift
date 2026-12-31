import SwiftUI

/// How long ONE loading with nothing to show has lasted. It lives and ends with
/// the view that draws that loading, so the next one counts from zero.
@MainActor @Observable
final class SlowServerWait {
    /// Past this, a bare loading reads as a broken app.
    static let patience: Duration = .seconds(10)

    private(set) var isLong = false

    @ObservationIgnored private var startedAt: ContinuousClock.Instant?
    private let now: @MainActor () -> ContinuousClock.Instant
    private let sleep: @MainActor (Duration) async throws -> Void

    init(
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// Waits for what is left of the patience. Cancelled when the page leaves
    /// the screen; asked again on its return, it goes on from the same start.
    func run() async {
        guard !isLong else { return }
        let start = startedAt ?? now()
        startedAt = start
        let left = Self.patience - start.duration(to: now())
        if left > .zero {
            do { try await sleep(left) } catch { return }
            guard !Task.isCancelled else { return }
        }
        isLong = true
    }

    /// The app left the foreground: that time is not the server's.
    func startOver() {
        startedAt = nil
        if isLong { isLong = false }
    }
}

/// « Le serveur met du temps à répondre »: appears by itself once the loading
/// it is drawn with has lasted `SlowServerWait.patience`. Draw it for as long as
/// that loading lasts, no longer.
///
/// The sign's glass around the words alone — no cloud, no button. The glass is
/// also what hides the hole the season's near decor leaves for the words.
///
/// It claims no cause and asks nothing of the server: slow is not away
/// (`ServerAbsence`).
struct SlowServerLine: View {
    // Optional: some covers do not carry it, and a spinner must not trap there.
    @Environment(LocalizationManager.self) private var loc: LocalizationManager?
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    @Environment(\.scenePhase) private var scenePhase
    @State private var wait = SlowServerWait()
    @State private var id = UUID()
    @State private var frame: CGRect?

    var body: some View {
        ZStack {
            if wait.isLong, let loc {
                capsule(loc.localized("server.slow"))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place($0) }
                    .transition(.opacity)
            }
        }
        .animation(CinemaMotion.gated(CinemaMotion.skeletonFade, enabled: motionEnabled), value: wait.isLong)
        .allowsHitTesting(false)
        .task(id: scenePhase == .background) {
            if scenePhase == .background { wait.startOver() } else { await wait.run() }
        }
        .onAppear { place(frame) }
        .onDisappear { ServerAbsence.shared.placeSign(nil, by: id) }
        .onChange(of: wait.isLong) { _, isLong in
            guard isLong else { return place(nil) }
            guard let loc else { return }
            AccessibilityNotification.Announcement(loc.localized("server.slow")).post()
        }
    }

    private func capsule(_ text: String) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(CinemaColor.onSurface)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            #if os(tvOS)
            .modifier(SignGlass(cornerRadius: cornerRadius))
            #else
            .modifier(SignGlass(cornerRadius: cornerRadius, standsOut: true))
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing1)
            #endif
    }

    #if os(tvOS)
    private var font: Font { CinemaFont.dynamicSystem(26, weight: .semibold) }
    private let horizontalPadding: CGFloat = 32
    private let verticalPadding: CGFloat = 20
    private let cornerRadius: CGFloat = 60
    #else
    private var font: Font {
        CinemaFont.dynamicSystem(16, weight: .semibold, maxGrowth: CinemaDynamicType.layoutBoundMaxGrowth)
    }
    private let horizontalPadding = CinemaSpacing.spacing4
    private let verticalPadding: CGFloat = 14
    private let cornerRadius = CinemaRadius.large
    #endif

    /// As for the sign of an absent server: the season's near decor leaves the
    /// words free.
    private func place(_ frame: CGRect?) {
        self.frame = frame
        ServerAbsence.shared.placeSign(frame, by: id)
    }
}
