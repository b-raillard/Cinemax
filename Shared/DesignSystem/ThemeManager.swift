import SwiftUI
import UIKit

// MARK: - Theme Manager
//
// Single source of truth for dynamic theming: accent color and dark/light mode.
// Injected as an @Observable into the environment from AppNavigation.
// Always read accent slots through `themeManager.accent` / `.accentContainer` /
// `.accentDim` / `.onAccent`, never via static `CinemaColor` tokens.

@MainActor @Observable
final class ThemeManager {

    // MARK: - Persisted Properties

    @ObservationIgnored
    @AppStorage(SettingsKey.accentColor) private var _accentColorKey: String = SettingsKey.Default.accentColor

    var accentColorKey: String {
        get {
            _ = _accentRevision
            return _accentColorKey
        }
        set {
            _accentColorKey = newValue
            _accentRevision += 1
            startRainbowIfNeeded()
        }
    }

    @ObservationIgnored
    @AppStorage(SettingsKey.darkMode) private var _darkModeEnabled: Bool = SettingsKey.Default.darkMode

    var darkModeEnabled: Bool {
        get { _darkModeEnabled }
        set {
            _darkModeEnabled = newValue
            _accentRevision += 1
        }
    }

    @ObservationIgnored
    @AppStorage(SettingsKey.uiScale) private var _uiScale: Double = SettingsKey.Default.uiScale

    /// Global UI text scale factor (0.8 – 1.4). Changing this re-renders all views.
    var uiScale: Double {
        get { _uiScale }
        set {
            _uiScale = min(1.4, max(0.8, newValue))
            CinemaScale.invalidateFactorCache()
            _accentRevision += 1
        }
    }

    /// Tracked revision counter — triggers SwiftUI updates when AppStorage values change.
    private var _accentRevision: Int = 0

    /// Tracked rainbow tick — bumped 10×/s by the rainbow task, and read ONLY
    /// by the rainbow branch of the accent getters. Kept apart from
    /// `_accentRevision` so the ticks reach the views that paint the accent and
    /// nothing else: while it shared the counter, `colorScheme` re-ran the root
    /// `AppNavigation.body` ten times a second (Instruments, lot 8 — audit P7).
    private var _rainbowTick: Int = 0

    /// The active season's accent (`SeasonalThemeController` → `AppNavigation`).
    /// Replaces the DISPLAYED accent — rainbow included — and never touches
    /// `accentColorKey`, which comes back as soon as the season ends.
    private var _seasonAccent: AccentOption.Palette?

    var isSeasonAccentActive: Bool { _seasonAccent != nil }

    func setSeasonAccent(_ palette: AccentOption.Palette?) {
        guard palette != _seasonAccent else { return }
        _seasonAccent = palette
        _accentRevision += 1
        // `isRainbow` depends on the season: stop the tick for its duration,
        // restart it when the season hands the rainbow back.
        startRainbowIfNeeded()
    }

    // MARK: - Rainbow Easter Egg
    //
    // When `accentColorKey == "rainbow"`, a Task on the main actor advances
    // `_rainbowHue` and bumps `_rainbowTick`, which forces every view reading
    // `themeManager.accent`/`.accentContainer`/`.accentDim` to re-evaluate.
    // That's effectively the whole app tree, so we tick at 10 Hz (100 ms) rather
    // than 30 Hz to keep the cost bounded, and compensate with a larger per-tick
    // hue step so the visible cycle speed is unchanged (~5.5 s full rotation).
    // The task also self-pauses when the user has disabled Motion Effects and
    // exits as soon as the accent is switched away from rainbow.

    @ObservationIgnored private var _rainbowHue: Double = 0
    @ObservationIgnored private var rainbowTask: Task<Void, Never>?

    @ObservationIgnored
    @AppStorage(SettingsKey.motionEffects) private var _motionEffectsSetting: Bool = SettingsKey.Default.motionEffects

    /// The app toggle AND the system's Reduce Motion — same rule as the
    /// `\.motionEffectsEnabled` environment value the views read.
    private var _motionEffectsEnabled: Bool {
        MotionEffects.isEnabled(
            appToggle: _motionEffectsSetting,
            systemReduceMotion: UIAccessibility.isReduceMotionEnabled
        )
    }

    var isRainbow: Bool { accentColorKey == "rainbow" && _seasonAccent == nil }

    /// `defaults` is a test seam (`UserDefaults.isolatedForTesting()`); the app
    /// always runs on `.standard`, where every `@AppStorage` view reads the same keys.
    init(defaults: UserDefaults = .standard) {
        __accentColorKey = AppStorage(wrappedValue: SettingsKey.Default.accentColor, SettingsKey.accentColor, store: defaults)
        __darkModeEnabled = AppStorage(wrappedValue: SettingsKey.Default.darkMode, SettingsKey.darkMode, store: defaults)
        __uiScale = AppStorage(wrappedValue: SettingsKey.Default.uiScale, SettingsKey.uiScale, store: defaults)
        __motionEffectsSetting = AppStorage(wrappedValue: SettingsKey.Default.motionEffects, SettingsKey.motionEffects, store: defaults)
        startRainbowIfNeeded()
    }

    deinit {
        rainbowTask?.cancel()
    }

    /// Call when the user toggles Motion Effects so the rainbow animation
    /// starts/stops accordingly. `_motionEffectsEnabled` is `@AppStorage`-backed
    /// so the binding stays in sync, but the already-running task only re-checks
    /// on tick; nudging it here makes the toggle feel immediate.
    func motionEffectsDidChange() {
        startRainbowIfNeeded()
    }

    private func startRainbowIfNeeded() {
        rainbowTask?.cancel()
        rainbowTask = nil
        guard isRainbow, _motionEffectsEnabled else { return }
        rainbowTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, self.isRainbow, self._motionEffectsEnabled else { return }
                self.advanceRainbow()
            }
        }
    }

    /// One rainbow step. Internal so `ThemeManagerRainbowTickTests` can drive it
    /// without the 100 ms task.
    func advanceRainbow() {
        _rainbowHue = (_rainbowHue + 0.018).truncatingRemainder(dividingBy: 1.0)
        _rainbowTick += 1
    }

    // MARK: - Dynamic Accent Colors
    //
    // The palette for each accent lives on `AccentOption.palette` — single source of truth.
    // These computed properties just pick the right slice + wrap in `Color.dynamic`.
    // Rainbow mode bypasses the palette and returns HSB colors driven by `_rainbowHue`.

    /// Current palette. Falls back to green if `accentColorKey` is unrecognised (e.g. stale storage).
    private var palette: AccentOption.Palette {
        _seasonAccent ?? (AccentOption(rawValue: accentColorKey) ?? .green).palette
    }

    /// Accent "light" variant — used for text, icons, active indicators.
    /// Light-mode values are deeper/more saturated for ≥4.5:1 contrast on the soft-grey background.
    var accent: Color { accent(onDarkImage: false) }

    /// `onDarkImage`: see `modeColor`.
    func accent(onDarkImage: Bool) -> Color {
        _ = _accentRevision
        if isRainbow {
            _ = _rainbowTick
            return Color(hue: _rainbowHue, saturation: 0.85, brightness: 0.95)
        }
        let p = palette
        return modeColor(light: p.accentLight, dark: p.accentDark, onDarkImage: onDarkImage)
    }

    /// Accent "container" — used for filled button backgrounds, selection highlights.
    /// Mid-tone saturated values work on both light and dark backgrounds.
    var accentContainer: Color { accentContainer(onDarkImage: false) }

    /// `onDarkImage`: see `modeColor`.
    func accentContainer(onDarkImage: Bool) -> Color {
        _ = _accentRevision
        if isRainbow {
            _ = _rainbowTick
            return Color(hue: _rainbowHue, saturation: 0.9, brightness: 0.88)
        }
        let p = palette
        return modeColor(light: p.containerLight, dark: p.containerDark, onDarkImage: onDarkImage)
    }

    /// Dimmed accent — used for hover/pressed states of accent-colored UI.
    var accentDim: Color {
        _ = _accentRevision
        if isRainbow {
            _ = _rainbowTick
            return Color(hue: _rainbowHue, saturation: 0.75, brightness: 0.7)
        }
        let p = palette
        return modeColor(light: p.dimLight, dark: p.dimDark)
    }

    /// On-accent — text/icon color placed on top of `accentContainer`.
    /// Always white in light mode (saturated containers host white); near-black in dark mode.
    var onAccent: Color {
        _ = _accentRevision
        if isRainbow {
            return .white
        }
        let p = palette
        return modeColor(light: p.onAccentLight, dark: p.onAccentDark)
    }

    /// The label colour for anything drawn ON `accentContainer` — CTAs, the
    /// selected chip, the first settings pill, the sheets' close button. White
    /// where it reads, near-black where it does not (yellow, cyan, orange —
    /// see `AccentLabelContrast`). Distinct from `onAccent`, which pairs with
    /// `accent` and is near-black in dark mode by design.
    var onAccentContainer: Color { onAccentContainer(onDarkImage: false) }

    /// `onDarkImage`: see `modeColor`.
    func onAccentContainer(onDarkImage: Bool) -> Color {
        _ = _accentRevision
        let dark: Bool
        if isRainbow {
            _ = _rainbowTick
            let rgb = UIColor(hue: CGFloat(_rainbowHue), saturation: 0.9, brightness: 0.88, alpha: 1)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
            dark = AccentLabelContrast.prefersDarkLabel(red: Double(r), green: Double(g), blue: Double(b))
        } else {
            let p = palette
            // Both modes share the container on every palette but purple and
            // pink, whose dark-mode fills also keep a white label.
            let light = AccentLabelContrast.prefersDarkLabel(hex: p.containerLight)
            let darkMode = AccentLabelContrast.prefersDarkLabel(hex: p.containerDark)
            return modeColor(
                light: p.containerLabelLight ?? (light ? AccentLabelContrast.darkLabel : 0xFFFFFF),
                dark: p.containerLabelDark ?? (darkMode ? AccentLabelContrast.darkLabel : 0xFFFFFF),
                onDarkImage: onDarkImage
            )
        }
        return dark ? Color.dynamic(light: AccentLabelContrast.darkLabel, dark: AccentLabelContrast.darkLabel) : .white
    }

    /// The accent's two values as a colour. Normally trait-driven. On tvOS
    /// under a SEASON accent it follows the APP's mode instead: a focused
    /// `Button` flips its label to the light trait, and a season whose accent
    /// swaps with the mode (« Givre »: frost by night, night blue by day)
    /// then drew focused labels, pills and rings in the OTHER mode's colour —
    /// night blue on the night page. The picker accents keep the trait
    /// behaviour their focus states were tuned on. Reactive: a mode change
    /// bumps `_accentRevision`, which every getter reads first.
    ///
    /// `onDarkImage`: the control stands on a dark image in light mode (the
    /// Home hero, `\.accentOnDarkImage`), where Givre's night blue vanished —
    /// the season's dark-mode value. No effect on the picker accents, nor on
    /// iOS: both follow the trait, which the hero already sets.
    private func modeColor(light: UInt, dark: UInt, onDarkImage: Bool = false) -> Color {
        #if os(tvOS)
        if _seasonAccent != nil {
            let value = darkModeEnabled || onDarkImage ? dark : light
            return Color.dynamic(light: value, dark: value)
        }
        #endif
        return Color.dynamic(light: light, dark: dark)
    }

    // MARK: - Color Scheme

    var colorScheme: ColorScheme? {
        _ = _accentRevision
        return darkModeEnabled ? .dark : .light
    }
}
