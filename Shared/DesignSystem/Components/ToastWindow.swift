import SwiftUI
import UIKit

/// Hosts `ToastOverlay` in its own window, ABOVE the app's window.
///
/// **Why a window and not an overlay in the view tree:** every sheet, cover
/// and UIKit modal (the VLC player included) is presented ABOVE the root
/// SwiftUI hierarchy, so a root `ToastOverlay` drew underneath all of them — a
/// toast raised from inside « Mes serveurs », « Changer de compte », the admin
/// editors or the player was only seen once the modal was gone (measured
/// 2026-09-23). A window one level above `.normal` sits above every
/// presentation of the app's own window, whichever raised the toast, so no
/// modal has to remember to mount its own overlay.
///
/// The window never becomes key, passes every touch outside the toast pill
/// through (`ToastPassthroughWindow`), and on tvOS takes no input at all: a
/// second window holding a focusable button would compete with the focus
/// engine, and on tvOS a toast is read, not tapped.
struct ToastWindowHost: UIViewRepresentable {
    let toasts: ToastCenter
    let loc: LocalizationManager
    let themeManager: ThemeManager
    let seasonal: SeasonalThemeController

    func makeUIView(context: Context) -> ToastWindowInstallerView {
        let view = ToastWindowInstallerView()
        view.isUserInteractionEnabled = false
        view.toasts = toasts
        view.makeRoot = { [toasts, loc, themeManager, seasonal] window in
            AnyView(ToastWindowRoot(window: window)
                .environment(toasts)
                .environment(loc)
                .environment(themeManager)
                .environment(seasonal))
        }
        return view
    }

    func updateUIView(_ uiView: ToastWindowInstallerView, context: Context) {}
}

/// Zero-size view whose only job is to learn which `UIWindowScene` the app
/// runs in, then install the toast window there once.
final class ToastWindowInstallerView: UIView {
    var makeRoot: ((ToastPassthroughWindow) -> AnyView)?
    var toasts: ToastCenter?
    private var toastWindow: ToastPassthroughWindow?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard toastWindow == nil, let scene = window?.windowScene, let makeRoot else { return }
        let overlay = ToastPassthroughWindow(windowScene: scene)
        overlay.windowLevel = .normal + 1
        overlay.backgroundColor = .clear
        let host = ToastHostingController(rootView: makeRoot(overlay))
        host.appWindow = window
        host.view.backgroundColor = .clear
        overlay.rootViewController = host
        #if os(tvOS)
        overlay.isUserInteractionEnabled = false
        #endif
        overlay.isHidden = false
        toastWindow = overlay
        #if os(iOS)
        // Above the app only while a toast is up, behind it otherwise. UIKit
        // asks the TOP window for the status bar and the home indicator, and
        // re-asks when a controller is presented or dismissed in THAT window,
        // never for one in the window below, whatever this one forwards: the
        // clock stayed over the film, and a player closed by an inbound link
        // left the whole app without a status bar (recette 2026-12-31, A32).
        // Behind, the app's window answers, as in any app; each change of
        // level asks again by hand, which UIKit does not do on iPad: a player
        // opened under a toast kept the clock for the whole film (2027-01-01).
        // Behind and not hidden: SwiftUI animates
        // nothing in a hidden window, the pill popped in without its slide.
        if let toasts {
            Task { [weak overlay, weak host] in
                for await isUp in Observations({ toasts.current != nil }) {
                    // The pill's way out (`ToastOverlay`'s spring) stays seen.
                    if !isUp { try? await Task.sleep(for: .milliseconds(600)) }
                    guard let overlay else { return }
                    overlay.windowLevel = toasts.current == nil ? .normal - 1 : .normal + 1
                    host?.appTop?.setNeedsStatusBarAppearanceUpdate()
                }
            }
        }
        // While a toast is up, the status bar is answered by THIS window,
        // forwarding to the app's top controller — whose answer follows the
        // app window's style. A switch in Réglages → Apparence re-asks while
        // the app window still has the OLD style (this window's override lands
        // first), and nothing asks again once the app window has changed: the
        // glyphs stayed white over a light app until relaunch. Re-ask then.
        window?.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak host] (_: UIWindow, _: UITraitCollection) in
            host?.setNeedsStatusBarAppearanceUpdate()
        }
        #endif
    }
}

/// The toast window's root controller, which answers every system-chrome
/// question with the APP window's answer.
///
/// A visible full-screen window above the app is a candidate when UIKit asks
/// who decides the status bar and the home indicator. A plain
/// `UIHostingController` would say "shown" over the VLC player, which asks
/// for both hidden (review of 142db6e, lot 9). Forwarding to the app window's
/// top-most presented controller keeps the player — or a sheet — in charge.
final class ToastHostingController: UIHostingController<AnyView> {
    weak var appWindow: UIWindow?

    #if os(iOS)
    fileprivate var appTop: UIViewController? {
        var top = appWindow?.rootViewController
        // One on its way out no longer answers: the player's closing asks here.
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    override var prefersStatusBarHidden: Bool { appTop?.prefersStatusBarHidden ?? false }
    override var preferredStatusBarStyle: UIStatusBarStyle { appTop?.preferredStatusBarStyle ?? .default }
    override var prefersHomeIndicatorAutoHidden: Bool { appTop?.prefersHomeIndicatorAutoHidden ?? false }
    #endif
}

#if os(iOS)
extension UIWindowScene {
    /// The player opens and closes in the app's window; with a toast up, the
    /// TOP window answers for the status bar and iPad does not re-ask it: the
    /// clock stayed over the film for the toast's whole stay, and was missing
    /// from Home as long once the player had closed (2027-01-01).
    func askStatusBarAgain() {
        for window in windows { window.rootViewController?.setNeedsStatusBarAppearanceUpdate() }
    }
}
#endif

/// Lets every touch that does not land on the toast itself reach the app's
/// window below.
///
/// The toast's frame is REPORTED by SwiftUI (`toastFrame`, window
/// coordinates) rather than inferred from the hit view: SwiftUI hosts its
/// content in internal subviews, so "the hit is the hosting view" is not a
/// reliable test for empty space — measured, it let a tap on the toast's ✕
/// fall through to the sheet button underneath.
final class ToastPassthroughWindow: UIWindow {
    var toastFrame: CGRect = .zero

    /// Never key: the keyboard and the responder chain belong to the app's
    /// window, and every « top view controller » lookup takes the key window
    /// (see `PlayerPresentation.topMostViewController`).
    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard toastFrame.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

/// The window's root: the same `ToastOverlay`, with the two environment
/// values the app root would have given it recomputed here — a separate
/// window inherits nothing from the SwiftUI tree.
private struct ToastWindowRoot: View {
    weak var window: ToastPassthroughWindow?

    @Environment(ThemeManager.self) private var themeManager
    @Environment(SeasonalThemeController.self) private var seasonal
    @AppStorage(SettingsKey.motionEffects) private var motionEffects: Bool = SettingsKey.Default.motionEffects
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        ToastOverlay(onToastFrameChange: { window?.toastFrame = $0 })
            // The scene trait already reaches this window; set explicitly too,
            // so the pill never depends on the bridge alone.
            .environment(\.seasonID, seasonal.activeTheme?.id)
            .environment(\.motionEffectsEnabled, MotionEffects.isEnabled(
                appToggle: motionEffects,
                systemReduceMotion: systemReduceMotion
            ))
            // `CinemaColor` resolves through `UITraitCollection`, i.e. the
            // WINDOW's interface style, so the app's own dark/light choice has
            // to be pushed onto this window explicitly.
            .onAppear { applyStyle() }
            // `colorScheme`, not `darkModeEnabled`: the latter reads an
            // `@ObservationIgnored` store and is not tracked, so a switch made in
            // Réglages → Apparence never reached this window until relaunch.
            .onChange(of: themeManager.colorScheme) { _, _ in applyStyle() }
    }

    private func applyStyle() {
        window?.overrideUserInterfaceStyle = themeManager.darkModeEnabled ? .dark : .light
    }
}
