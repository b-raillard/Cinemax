import UIKit
import OSLog
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "Playback")

/// What the players (and the tvOS coordinator, and `VideoPlayerView`) did in
/// their own copies (audit 2026-09-22, Q4): find the view controller to
/// present from, and hand back a negotiated stream no stop report will close.
@MainActor
enum PlayerPresentation {
    /// The view controller a player, alert or picker is presented from: the top
    /// of the foreground scene's MAIN window.
    ///
    /// Written four times before, each taking the KEY window — and the toast
    /// window (`ToastPassthroughWindow`) is a full-screen window of its own. Had
    /// it ever become key, the player would have been presented INSIDE it,
    /// where every touch outside the toast falls through: a player nobody can
    /// operate. That window is skipped here, and refuses to become key anyway.
    static func topMostViewController() -> UIViewController? {
        guard let root = mainRootViewController() else { return nil }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    /// Something is presented over the main window — a sheet, a cover, a
    /// popover, an alert, a player — or a player's presentation is on its
    /// way. The launch « Quoi de neuf » waits for a free window rather than
    /// land over it (`AppNavigation.decideWhatsNew`).
    static var isPresentingOverMainWindow: Bool {
        mainRootViewController()?.presentedViewController != nil || hasPendingPlayer()
    }

    /// Whether UIKit will accept a presentation from `presenter`: its view must
    /// be in a window (a popover on its way out is not). A presentation
    /// requested during another transition is DEFERRED by UIKit, not refused,
    /// so this is asked BEFORE presenting, never judged after.
    static func canPresent(from presenter: UIViewController) -> Bool {
        presenter.viewIfLoaded?.window != nil && !presenter.isBeingDismissed
    }

    /// Closes whatever is presented over the main window — a sheet, a cover,
    /// a popover, a player — then runs `then`. For a request to open a title
    /// NOW (« Lire sur… » from another device, a widget, Siri): with the
    /// account switcher open, the fiche's sheet was refused, the player too,
    /// and nothing appeared (recette 2026-10-27, NEW-1). Runs `then` at once
    /// when nothing is presented.
    ///
    /// A player closed this way is torn down through its registered teardown
    /// (once-latched), not only by UIKit's appearance callbacks: a player
    /// dismissed with the cover that presented it saw no `viewWillDisappear`
    /// with `isBeingDismissed`, and played on headless under a `/Stop` that
    /// could not reach it (bench 27/11, a film then a channel 0.05 s apart).
    /// So is a player whose presentation, deferred behind that cover's
    /// transition, has not happened yet: UIKit drops it with the cover.
    ///
    /// **It never dismisses in the middle of a transition** (bounded wait,
    /// then decides again): `root.dismiss` while a player's presentation was
    /// still sliding in left that transition's context in UIKit's keyboard
    /// animation-style stack (`UIKeyboardSceneDelegate._animationStyleStack`
    /// → `_UIViewControllerKeyboardAnimationStyle._context` →
    /// `_toViewController`), retaining the player for the rest of the
    /// process — every first player of a pair of inbound requests, never
    /// released (`leaks -traceTree`, Apple TV simulator, 28/11).
    ///
    /// **Nor while a player's OWN presentation is on its way** (asked of UIKit,
    /// not completed): dismissing the chain under it left that presentation's
    /// container (`UITransitionView`) in the window, holding the player — in
    /// no chain, so nothing could take it off. Its teardown stopped it, its
    /// dead screen stayed under the next player and came back at the final
    /// `/Stop`; ✕ and swipe, which dismiss, did nothing (UNI-01/02/03/06,
    /// 28/11, seen in the window with lldb). A full-screen player is not
    /// waited for, as above (none since the native AVPlayer engine went,
    /// 2026-12: VLC presents `.overFullScreen`; the guard stays).
    static func dismissPresentations(waits: Int = 0, pendingWaits: Int = 0, then: @escaping @MainActor () -> Void) {
        guard let root = mainRootViewController() else {
            then()
            return
        }
        // Asked BEFORE « nothing presented »: a player's present from the
        // root itself, still deferred, leaves the root presenting nothing —
        // and `then` would present over the same presenter it is about to use.
        let landing = hasPendingPlayer(overlayOnly: true)
        if waitsForLandingPlayer(pendingWaits: pendingWaits, overlayPlayerPending: landing) {
            if pendingWaits == 0 {
                logger.notice("dismissPresentations: a player's presentation is in flight — waiting for it to land")
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                dismissPresentations(waits: waits, pendingWaits: pendingWaits + 1, then: then)
            }
            return
        }
        if pendingWaits > 0, landing || hasUnlandedPlayer() {
            // The deadline gave up: a player that lands later may be the
            // dead screen this wait exists to prevent — leave a trace.
            logger.notice("dismissPresentations: a player's presentation still not landed after \(presentationDeadline, privacy: .public) s — dismissing anyway")
        }
        guard root.presentedViewController != nil else {
            then()
            return
        }
        var chain: [UIViewController] = []
        var top = root
        while let presented = top.presentedViewController { chain.append(presented); top = presented }
        // Never for a FULL-screen player sliding in (the removed native
        // `AVPlayerViewController` was one): letting it finish first removes the
        // inbound fiche's cover from the window under SwiftUI, which then
        // crashed re-reading that fiche (« No Observable object of type
        // AppState », Apple TV simulator, native film + film pairs, 28/11).
        let fullScreenPlayer = isPlayer(top) && top.modalPresentationStyle == .fullScreen
        if waits < 3, !fullScreenPlayer,
           let coordinator = top.transitionCoordinator,
           coordinator.animate(alongsideTransition: nil, completion: { _ in
               MainActor.assumeIsolated { dismissPresentations(waits: waits + 1, pendingWaits: pendingWaits, then: then) }
           }) {
            logger.notice("dismissPresentations: waiting for the transition in flight")
            return
        }
        let closing = closedWithPresentations(chain: chain, root: root)
        root.dismiss(animated: false) {
            if !closing.isEmpty {
                let landed = closing.map { $0.teardown.presented ? "landed" : "not landed" }.joined(separator: ", ")
                logger.notice("dismissPresentations: tearing down \(closing.count, privacy: .public) player(s) closed with them (\(landed, privacy: .public))")
            }
            withExtendedLifetime(closing) { closing.forEach { $0.teardown.close() } }
            then()
        }
    }

    /// The registered players a root dismissal closes: those in the chain,
    /// and those whose presentation is still pending from a controller of
    /// that chain (never from the root, which stays — its pending present
    /// will land).
    private static func closedWithPresentations(
        chain: [UIViewController], root: UIViewController
    ) -> [(player: UIViewController, teardown: ReplacedTeardown)] {
        let registered = (players.keyEnumerator().allObjects as? [UIViewController]) ?? []
        return registered.compactMap { player in
            guard let entry = players.object(forKey: player) else { return nil }
            let inChain = chain.contains { $0 === player }
            let pendingInChain = !entry.presented && entry.presenter.map { presenter in
                presenter !== root && chain.contains { $0 === presenter }
            } == true
            return inChain || pendingInChain ? (player, entry) : nil
        }
    }

    // MARK: - A new playback replaces a presented player, never stacks on it

    /// The players on screen, each with the teardown a REPLACEMENT runs once
    /// the dismissal has completed — weak keys: a player gone is gone from
    /// here too. Registered by the player (`VLCStreamViewController`).
    private static let players = NSMapTable<UIViewController, ReplacedTeardown>.weakToStrongObjects()

    private final class ReplacedTeardown {
        let run: @MainActor () -> Bool
        /// Its presentation completed.
        var presented = false
        /// Where it was presented from (`dismissPresentations`).
        weak var presenter: UIViewController?
        /// When `present` was asked of UIKit — a present not completed by
        /// `presentationDeadline` is dropped, not pending.
        var presentRequestedAt: Date?
        /// Its teardown has been run from here.
        private(set) var closed = false
        init(_ run: @escaping @MainActor () -> Bool) { self.run = run }

        /// Its presentation was asked and may still land: neither completed,
        /// nor closed, nor past the deadline.
        var isPending: Bool {
            guard !presented, !closed, let presentRequestedAt else { return false }
            return Date().timeIntervalSince(presentRequestedAt) < presentationDeadline
        }

        /// Its present was asked and has neither completed nor been closed,
        /// whatever the deadline says (the wait's give-up trace).
        var isUnlanded: Bool { !presented && !closed && presentRequestedAt != nil }

        /// Runs its teardown; whether it tore anything down (false when
        /// the player's own dismissal path had already run, or declined).
        @MainActor @discardableResult func close() -> Bool {
            closed = true
            return run()
        }
    }

    /// Marks `controller` as a player a new playback replaces. `onReplaced`
    /// tears it down — its own dismissal path (stop report, teardown,
    /// `onDismiss`), ONCE: it returns false when that path already ran. It
    /// runs when a new playback replaces it, whether UIKit still has it in
    /// the presentation chain or not, and when `dismissPresentations` closes
    /// it — the appearance callbacks alone missed players that left the
    /// chain with the cover that presented them.
    static func registerPlayer(_ controller: UIViewController, onReplaced: @escaping @MainActor () -> Bool) {
        players.setObject(ReplacedTeardown(onReplaced), forKey: controller)
    }

    /// True while a player is being torn down because a NEW playback
    /// replaces it (the sweep, an in-chain replace): its `onDismiss` then
    /// runs after the new shell has opened, and must not count as « a
    /// player was closed » (the iOS rating request, review M-2).
    private(set) static var isReplacingPlayer = false

    /// Runs `body` with `isReplacingPlayer` set, and clears it on every exit
    /// — never left set for the session by a dismissal that does not
    /// complete (re-review Minor B). Internal for `PlayerReplacementTests`.
    static func replacing<T>(_ body: () -> T) -> T {
        isReplacingPlayer = true
        defer { isReplacingPlayer = false }
        return body()
    }

    static func isPlayer(_ controller: UIViewController) -> Bool {
        players.object(forKey: controller) != nil
    }

    /// The presentation chain's position of the player a new one replaces —
    /// the LOWEST player above the root (index 0 is the root, never
    /// presented, so never replaced) — or `nil`: present from the top, as
    /// before. Lowest, so a player showing its own alert or picker is found
    /// under it (dismissing from its presenter takes both down).
    nonisolated static func replacedPlayerIndex(chainIsPlayer: [Bool]) -> Int? {
        chainIsPlayer.indices.first { $0 > 0 && chainIsPlayer[$0] }
    }

    /// Presents a newly negotiated player (`build` makes and registers its
    /// controller, at the moment it is presented). Three paths:
    /// - no window to present in: the info is released (it was never
    ///   reported) and `onRefused` runs;
    /// - no player on screen: from the top, after the off-window check —
    ///   synchronous, unless the top is a sheet on its way out or the iOS
    ///   shell is not in the window yet (`presentStep`: a bounded wait);
    /// - a player already presented (two inbound « Lire sur… » close
    ///   together, a double select): it is DISMISSED first, not animated —
    ///   its own teardown sends its stop report, i.e. a channel's one close —
    ///   and the new one is presented from the controller that presented it,
    ///   in the dismissal's completion. Stacked, the first kept playing under
    ///   the second, an inbound `/Stop` reached only the top one, and a
    ///   channel's stream stayed open for good.
    ///
    /// A replacement is a SYSTEM close: no « Quitter la séance ? » (it does
    /// not go through `closePlayer`), and the replaced player's teardown
    /// leaves a Watch Together group as any dismissal does — unless it is the
    /// group that moved to another title (`SyncPlayController.playerDidClose`).
    static func presentPlayer(
        _ label: String,
        info: PlaybackInfo,
        client: any PlaybackAPI,
        isWanted: (@MainActor () -> Bool)? = nil,
        isHostReady: (@MainActor () -> Bool)? = nil,
        onRefused: @escaping @MainActor () -> Void,
        build: @escaping @MainActor () -> UIViewController
    ) {
        presentPlayer(PlayerRequest(
            label: label, info: info, client: client, isWanted: isWanted, isHostReady: isHostReady,
            onRefused: onRefused, build: build
        ))
    }

    /// One negotiated player waiting to be presented.
    private struct PlayerRequest {
        let label: String
        let info: PlaybackInfo
        let client: any PlaybackAPI
        /// The caller's own « still wanted? » (the tvOS coordinator's
        /// generation, the iOS shell still on screen): its guards ran before
        /// the call, and a wait here can outlast them.
        let isWanted: (@MainActor () -> Bool)?
        /// Whether the screen the player goes over (the iOS shell) is in the
        /// window yet; `nil` = nothing to wait for (tvOS).
        let isHostReady: (@MainActor () -> Bool)?
        let onRefused: @MainActor () -> Void
        /// Builds (and registers, `registerPlayer`) the controller to present.
        let build: @MainActor () -> UIViewController

        /// Nothing will present it, so no stop report will ever close it.
        @MainActor func refuse(_ why: String) {
            logger.error("\(label, privacy: .public): \(why, privacy: .public) — session released")
            releaseServerSession(info, client: client)
            onRefused()
        }
    }

    private static func presentPlayer(_ request: PlayerRequest, waits: Int = 0, pendingWaits: Int = 0) {
        guard let root = mainRootViewController() else {
            request.refuse("no top view controller")
            return
        }
        // Another player's present is still DEFERRED by UIKit (behind an
        // inbound fiche's cover): it is in no chain yet, so this one would
        // be presented beside it and the two STACK once both land — the
        // first playing on underneath (bench 27/11, two inbound requests
        // 0.05 s apart). Wait until it has landed (then it is replaced) or
        // been dropped — bounded by the deadline that judges it dropped.
        if pendingWaits < pendingWaitLimit, hasPendingPlayer() {
            if pendingWaits == 0 {
                logger.notice("\(request.label, privacy: .public): another player's presentation is pending — waiting for it")
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                presentPlayer(request, waits: waits, pendingWaits: pendingWaits + 1)
            }
            return
        }
        var chain = [root]
        while let presented = chain[chain.count - 1].presentedViewController { chain.append(presented) }
        let describe = { chain.map { String(describing: type(of: $0)) }.joined(separator: " → ") }
        guard let index = replacedPlayerIndex(chainIsPlayer: chain.map(isPlayer)) else {
            let top = chain[chain.count - 1]
            logger.info("\(request.label, privacy: .public): presenting over \(describe(), privacy: .public)")
            presentChecked(request, from: top, waits: waits, pendingWaits: pendingWaits)
            return
        }
        let replaced = chain[index]
        let presenter = chain[index - 1]
        // Still sliding in (or out): UIKit ignores a dismissal requested
        // during a transition. Wait for it, then decide again — bounded, a
        // transition that never ends must not hold the new player for ever.
        if waits < 3, let coordinator = chain[chain.count - 1].transitionCoordinator ?? replaced.transitionCoordinator {
            let accepted = coordinator.animate(alongsideTransition: nil) { _ in
                MainActor.assumeIsolated { presentPlayer(request, waits: waits + 1, pendingWaits: pendingWaits) }
            }
            if accepted {
                logger.notice("\(request.label, privacy: .public): a player is presented, waiting for the transition in flight (\(describe(), privacy: .public))")
                return
            }
        }
        logger.notice("\(request.label, privacy: .public): replacing the player already presented (\(describe(), privacy: .public))")
        let teardown = players.object(forKey: replaced)
        // The flag covers the synchronous part of the dismissal (the old
        // player's `viewWillDisappear`) and the completion's close — scoped,
        // so a dismissal that never completes cannot leave it set.
        replacing { presenter.dismiss(animated: false) {
            // Held until here: the registered teardown captures its player
            // weakly (the registry's key is weak), and UIKit may already have
            // let go of it.
            replacing { withExtendedLifetime(replaced) { teardown?.close() } }
            presentChecked(request, from: presenter, waits: waits, pendingWaits: pendingWaits)
        } }
    }

    enum PresentStep: Equatable { case present, wait, refuse }

    /// What to do with a player ready to be presented.
    /// - `presenterBusy`: it presented something else meanwhile (a third
    ///   request landing in the gap) — refused, waiting would let the older
    ///   request take over the newer.
    /// - `presenterReady`: `canPresent(from:)`. A sheet on its way out is not
    ///   ready YET: the card menu of « Historique de visionnage » asks the
    ///   root for its cover, SwiftUI closes that sheet first, and on a fast
    ///   server the negotiation landed inside the dismissal — refused, the
    ///   waiting screen came up afterwards with nothing behind it and a dead ✕
    ///   (iPhone recette, 28/12).
    /// - `hostReady`: the iOS shell is in the window. Between the sheet gone
    ///   and the cover up, the root alone would accept — and the cover would
    ///   then have nowhere to go.
    /// Waits by 100 ms steps, up to the same deadline as a pending player.
    nonisolated static func presentStep(
        pendingWaits: Int, presenterReady: Bool, presenterBusy: Bool, hostReady: Bool
    ) -> PresentStep {
        if presenterBusy { return .refuse }
        if presenterReady, hostReady { return .present }
        return pendingWaits < pendingWaitLimit ? .wait : .refuse
    }

    /// The off-window check (NEW-1, see the VLC presenter) and the present.
    /// After a replacement it also refuses a presenter that presented
    /// something else meanwhile: a third request landing in the gap.
    private static func presentChecked(
        _ request: PlayerRequest, from presenter: UIViewController, waits: Int, pendingWaits: Int
    ) {
        // Superseded or closed during a pending / transition wait (or a
        // replacement's dismissal): nothing is presented, the negotiated
        // info is released — once, it was never reported.
        if let isWanted = request.isWanted, !isWanted() {
            request.refuse("no longer wanted (superseded or closed while waiting)")
            return
        }
        switch presentStep(
            pendingWaits: pendingWaits, presenterReady: canPresent(from: presenter),
            presenterBusy: presenter.presentedViewController != nil, hostReady: request.isHostReady?() ?? true
        ) {
        case .present:
            break
        case .wait:
            if pendingWaits == 0 {
                logger.notice("\(request.label, privacy: .public): \(String(describing: type(of: presenter)), privacy: .public) is on its way out, or the player's screen not up yet — waiting")
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                presentPlayer(request, waits: waits, pendingWaits: pendingWaits + 1)
            }
            return
        case .refuse:
            request.refuse("\(String(describing: type(of: presenter))) cannot present")
            return
        }
        // ONE live player: every other one is torn down before this one is
        // built — the one just dismissed above (its teardown already ran,
        // so this is a no-op) and, above all, one UIKit no longer has in any
        // chain. A player presented from an inbound fiche's cover that went
        // away with it saw no dismissal and played on headless — sound
        // included —, its progress reports naming it « playing », under a
        // `/Stop` that could not reach it (bench 27/11, a film then a channel
        // 0.05 s apart, about one pair in ten). The pending wait above
        // guarantees none of them can still land afterwards.
        let others = (players.keyEnumerator().allObjects as? [UIViewController]) ?? []
        let closed = replacing { others.filter { players.object(forKey: $0)?.close() == true } }
        if !closed.isEmpty {
            logger.notice("\(request.label, privacy: .public): closed \(closed.count, privacy: .public) other player(s) still live (\(closed.map { String(describing: type(of: $0)) }.joined(separator: ", "), privacy: .public))")
        }
        let player = request.build()
        players.object(forKey: player)?.presenter = presenter
        players.object(forKey: player)?.presentRequestedAt = Date()
        presenter.present(player, animated: true) { [weak player] in
            if let player { players.object(forKey: player)?.presented = true }
        }
    }

    /// How long a player's presentation may stay pending (deferred by UIKit
    /// behind another transition) before a new one stops waiting for it.
    nonisolated static let presentationDeadline: TimeInterval = 4

    /// 100 ms steps of the wait behind a pending presentation: the deadline.
    nonisolated static let pendingWaitLimit = Int(presentationDeadline * 10)

    /// `overlayOnly`: an `.overFullScreen` player (VLC), never a full-screen
    /// one — see `dismissPresentations`.
    private static func hasPendingPlayer(overlayOnly: Bool = false) -> Bool {
        let registered = (players.keyEnumerator().allObjects as? [UIViewController]) ?? []
        return registered.contains {
            players.object(forKey: $0)?.isPending == true
                && (!overlayOnly || $0.modalPresentationStyle != .fullScreen)
        }
    }

    private static func hasUnlandedPlayer() -> Bool {
        let registered = (players.keyEnumerator().allObjects as? [UIViewController]) ?? []
        return registered.contains {
            players.object(forKey: $0)?.isUnlanded == true && $0.modalPresentationStyle != .fullScreen
        }
    }

    /// Whether `dismissPresentations` waits (one 100 ms step) for a player
    /// whose presentation is in flight — bounded by the same deadline that
    /// judges a present dropped.
    nonisolated static func waitsForLandingPlayer(pendingWaits: Int, overlayPlayerPending: Bool) -> Bool {
        overlayPlayerPending && pendingWaits < pendingWaitLimit
    }

    private static func mainRootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return nil
        }
        let windows = scene.windows.filter { !($0 is ToastPassthroughWindow) }
        return (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
    }

    /// Hands back the server resources of a `PlaybackInfo` that will never get
    /// a stop report — a failed open, an abandoned negotiation, a superseded
    /// re-resolve. `stopEncoding` fires unconditionally: the engine may have
    /// pulled enough for the server to have started a job before failing.
    nonisolated static func releaseServerSession(_ info: PlaybackInfo, client: any PlaybackAPI) {
        let liveStreamId = info.liveStreamId
        let playSessionId = info.playSessionId
        guard liveStreamId != nil || playSessionId != nil else { return }
        Task.detached {
            if let liveStreamId {
                await client.closeLiveStream(liveStreamId: liveStreamId)
            }
            if let playSessionId {
                await client.stopEncoding(playSessionId: playSessionId)
            }
        }
    }
}

/// What a player closed by a replacement (`PlayerPresentation`'s sweep, an
/// in-chain replace, `dismissPresentations`) owes the server — pure, so the
/// one-close rule is testable without presenting anything.
enum PlayerReplacementTeardown: Equatable, Sendable {
    /// Already torn down by its own dismissal path: nothing, ever again.
    case none
    /// Never loaded, so never reported: release the negotiated info (its
    /// one close) and skip the teardown — nothing was started.
    case releaseUnreported
    /// Reported: its stop report is the one close, then the teardown.
    case stopReported

    static func action(isTearingDown: Bool, hasReporter: Bool) -> Self {
        if isTearingDown { return .none }
        return hasReporter ? .stopReported : .releaseUnreported
    }
}

extension UIAlertAction.Style {
    /// The action that closes one of the player's alerts. On Apple TV it is
    /// `.cancel`, the only one the Menu key runs: without it Menu does nothing
    /// at all behind the alert (the presenter stands down). iOS keeps its own.
    static func runByMenu(iOS style: Self) -> Self {
        #if os(tvOS)
        .cancel
        #else
        style
        #endif
    }
}
