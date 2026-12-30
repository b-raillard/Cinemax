# Platforms

iOS (iPhone), iPadOS, and tvOS share tokens and components. Divergence is at the layout + input-model level — never at the style-token level.

---

## At a glance

|  | iPhone | iPad | tvOS |
| --- | --- | --- | --- |
| Shell | `TabView` (bottom bar) | `NavigationSplitView` (sidebar) | `TabView` (top bar) |
| Input | Touch | Touch + pointer (hover) | Siri Remote (focus engine) |
| Focus indicator | system defaults | `.hoverEffect(.lift)` | 3 pt accent ring + 1.06 scale + accent halo |
| Toggle affordance | `CinemaToggleIndicator` in `Button` | same as iPhone | same, but via `tvSettingsFocusable(colorScheme:)` |
| Video player dismissal | `PlayerHostingVC.viewWillDisappear(isBeingDismissed:)` | same as iPhone | `TVDismissDelegate` (no child VC embedding) |
| Alert style | SwiftUI `.alert` OK; `UIAlertController` inside playback | same | Always `UIAlertController` |
| Base font multiplier | 1.0 | 1.0 | 1.4 |
| UI scale range | 0.8 – 1.3 (user) | 0.8 – 1.3 (user) | 0.8 – 1.3 (user, compounds with 1.4) |
| Dynamic Type | Yes (`.xSmall … .accessibility2`) | Yes | No |
| Settings top-level | bottom tab | split sidebar item | top tab |
| Modal sheets | `.sheet(item:)` | `.sheet(item:)` (adapts to form) | `.sheet(item:)` + focus discipline |
| Alphabetical jump bar | Yes | Yes | No |
| Hover effects | No | Yes | No (focus instead) |

---

## iOS (iPhone)

### Layout form

`AdaptiveLayout.form(horizontalSizeClass: .compact)`:
- `posterCardWidth` 140, `wideCardWidth` 280
- Grids: 3 flexible columns, 16 gap (poster); 2 flexible columns, `spacing3` gap (browse genre)
- `horizontalPadding` `spacing3` (16)
- `readingMaxWidth` none (fill)
- `heroHeight` 360, `detailBackdropHeight` 310

### Navigation

- Root `TabView` in `MainTabView` — bottom bar.
- Detail screens pushed via `NavigationStack` + `navigationDestination(item:)`.
- **Caveat**: destinations that need to observe an `@Observable` environment object must be standalone `View` structs with their own `@Environment` properties. Extension methods returning `some View` render in a separate context and won't re-render from observable changes.

### Playback

- `VLCStreamPresenter` (libVLC through SwiftVLC) presented as a UIKit modal — the only engine (the native `AVPlayerViewController` fallback was removed, 2026-12).
- Picture-in-Picture through SwiftVLC's `PiPVideoView` (libVLC pixel buffers → `AVPictureInPictureController`), MKV included.
- **No AirPlay video**: libVLC has no AirPlay video output — never add a route button to the player (AirPlay RULE in `Shared/Screens/VideoPlayer/CLAUDE.md`).
- Subtitles are drawn by libVLC (embedded tracks, external files, and on a transcode the text subtitles `LateSubtitles` downloads).
- Voice search briefly flips audio category to `.record`; do not start voice search during active playback.

### Input

- Touch only on iPhone.
- `AlphabeticalJumpBar` appears on the right edge of library screens when sort is A→Z name and `items.count > 20`.

---

## iPadOS

Same codebase as iPhone, but distinguished by size class + iPad-specific affordances.

### Layout form

`AdaptiveLayout.form(horizontalSizeClass: .regular)`:
- `posterCardWidth` 180, `wideCardWidth` 380
- Grids: `.adaptive(minimum: 160)` (poster) — column count scales with container width including sidebar, split view, Stage Manager
- `horizontalPadding` `spacing6` (32)
- `readingMaxWidth` 900 — prose capped at this, centered
- `heroHeight` 500, `detailBackdropHeight` 460

### Navigation

- `NavigationSplitView` — sidebar on one side, detail on the other.
- Same `navigationDestination(item:)` push semantics as iPhone.

### Multitasking & orientation

- `UIRequiresFullScreen` was removed with the iOS 26 bump. iPad split view / Stage Manager is allowed at runtime.
- **Hero/backdrop layouts and playback-through-resize have not been hardened for resized iPad windows**. Expect visual glitches on non-full-window iPad until that work ships.
- iPhone and iPad orientation lists both include `UIInterfaceOrientationPortraitUpsideDown` to silence the "all orientations must be supported" warning introduced alongside the Full-Screen deprecation.

### Input

- Touch + pointer. `.hoverEffect(.lift)` on focusable cards (from `.cinemaFocus()` when motion is enabled) gives a gentle scale/shadow when the pointer is over them.
- When motion is disabled, the fallback is `.hoverEffect(.highlight)` (dim only).

---

## tvOS

### Layout

- Top tabs in `TabView`.
- Horizontal scroll rows must use `.scrollClipDisabled()` so the 1.06× focus scale isn't clipped at row edges.
- Page outer padding comes from `CinemaTVLayout.pagePadding` — never a literal. It is **0**: the content starts at the safe area's own edge, 80 pt from the screen's (owner's choice « C », 2026-12-30; 112 more before). What is laid out from the SCREEN's edge (a view that ignores the safe area) takes `screenPagePadding` (80) instead. Every full-page surface uses it: grids, heroes, top bars, in-scroll titles, and the rails among them (`ContentRow` takes it on tvOS). All the tvOS metrics live in that enum; see the layout-token RULE in CLAUDE.md.

### Focus model

- `@FocusState` + `.focusEffectDisabled()` + `.hoverEffectDisabled()` — Cinemax draws its own focus indicator, suppressing the system's halo.
- **There are exactly two focus levels, and their numbers live in `CinemaTVFocus` (`TVButtonStyles.swift`) — never as literals in a style.**
  - **Card** (poster, still, tile, CTA): 3 pt accent `strokeBorder` at full opacity with radius `.large`, an accent halo over a darker ambient shadow, and it grows 1.06×. No white background.
  - **Row / chip** (settings row, filter chip, season tab, episode zone, playlist row): the SAME accent stroke width and opacity, plus a brightness lift, and it does NOT grow — a full-width row that scales visibly shifts its own content sideways, and a chip that grows crowds its `FlowLayout` neighbours.
  - A new focusable control picks one of the two. It does not invent a third.
- Settings-row focus: `tvSettingsFocusable(isFocused:, accent:, colorScheme:)` — **always** pass `colorScheme: themeManager.darkModeEnabled ? .dark : .light` (see [colors.md § tvOS focus caveat](./colors.md#tvos-focus-caveat)).

### Button styles

- Cards: `CinemaTVCardButtonStyle` — 1.06 focus scale, 0.97 press scale, +0.08 brightness lift. Round portraits (`CastCircle`) add their own circular accent ring since the rectangular `cinemaFocus()` doesn't fit a circle.
- Buttons: `CinemaTVButtonStyle(cinemaStyle:)` — the card level's scale and ring, plus a 3 pt lift (safe here: a button is self-contained, unlike a poster card whose title sits outside it), a light ring on the already-saturated `.accent` style, 0.95 press scale, ghost fill brightens on focus. Wrapped by `CinemaButton`.
- Chips: `TVFilterChipButtonStyle(accent:)` — the row level: accent stroke + brightness on focus, no scale. `TVFilterRowButtonStyle` is its full-width rounded-rectangle twin. Both, like every row treatment, are paired with `.focusEffectDisabled()` AND `.hoverEffectDisabled()` at the call site.

### Rules (non-negotiable)

1. **One focusable unit per row** — never individually focusable sub-items.
2. **Accent picker / language row** use `onMoveCommand` (left/right cycles values, select cycles) rather than nested focusable items.
3. **The player owns its focus environment**: `VLCStreamPresenter` is a plain `UIViewController` — it draws its own focusable HUD, cards and overlays, and does override `preferredFocusEnvironments`. (The `AVPlayerViewController` constraints — a locked focus environment, `contextualActions` as the only in-player button — went with the native engine, 2026-12.)
4. **Menu button**: ONE owner, `MainTabView`'s `.onExitCommand` (`TVBackPolicy` + `TVBackCoordinator`) — never an `.onExitCommand` inside tab content; a settings page closes through `.tvBackAction` (the ancestor wins, so an inner handler would never run). Rule and measurements: `Shared/Navigation/CLAUDE.md`. Modals keep their own `.onExitCommand { dismiss() }`.
5. **Scroll-to-top on tab entry**: wrap landing-screen content in `ScrollViewReader` with a `.id("screen.top")` sentinel; `proxy.scrollTo("screen.top", anchor: .top)` in `.onTVTabEntry { }` so the top tab bar shows after a tab switch. Never on a pop: the page stays on the card that opened the fiche (`Shared/Navigation/CLAUDE.md`).

### Playback

**The engine is VLC.** `VLCStreamPresenter` handles online playback on both platforms; there is no AVKit fallback (removed 2026-12).

**`VLCStreamPresenter` (custom transport).** A plain `UIViewController` hosting the libVLC surface, so it owns its focus environment outright.

- Transport is hand-built: `TVScrubBar` (focusable; clickpad ±10 s and Siri Remote touch-surface scrubbing), a focusable control bar, and an always-on chapter strip that expands on focus.
- The scrub bar draws a mark per chapter boundary. There is deliberately **no** buffered-range indicator: libVLC exposes a buffer fill rate, not a range in the timeline.
- The HUD carries the series poster and a "Series · S1E4" line above the title, filled from the `getItem` the chapter fetch already makes.
- Overlays are custom focusable cards — the next-episode countdown and the end-of-series card. Their buttons take focus normally; the card claims `preferredFocusEnvironments` and hides the HUD while it is up.
- The five option pickers (audio, subtitles, speed, audio delay, subtitle delay) raise `TVOptionPanel`, a trailing glass sheet with focusable rows — not a system action sheet. One funnel, `presentPicker`, so all five share it. The picture keeps the left two thirds of the screen, which is what makes syncing a delay against what is on screen possible at all.
- Menu peels one layer at a time: info panel → HUD → dismiss, keyed on `controlsContainer.alpha` (the visual truth, never a flag).

### Typography

- Base font multiplier 1.4 on top of the user's UI scale (see [typography.md](./typography.md#the-scale-system)).
- Dynamic Type is not applied on tvOS.
- No `UIFontMetrics` in the tvOS render path.

### Assets

- App icon: `Resources/Assets.xcassets/App Icon & Top Shelf Image.brandassets/` — 3-layer parallax imagestack + Top Shelf (1920 × 720) + Top Shelf Wide (2320 × 720).
- In-app logo: `AppLogo.imageset` uses `app_logo_tv.png` on tvOS — the front parallax layer only, transparent background. Don't apply `.clipShape` to the tvOS logo.

---

## Cross-platform conventions

### Presenting modals over the player

Do not present a SwiftUI sheet on top of the video player. The player (`VLCStreamPresenter`) is a UIKit view controller; stacking SwiftUI modal presentation on top produces focus + dismissal bugs on both platforms.

Instead:
- **tvOS**: `UIAlertController` presented from the player VC.
- **iOS**: `UIAlertController` or custom UIKit view added to `playerVC.view`.

### Audio sessions

`PlaybackAudioSession.activate()` sets `.playback + .moviePlayback` (off the main actor, awaited) before the engine opens, and `deactivate()` uses `.notifyOthersOnDeactivation` at teardown. Required on iOS for lock-screen continuation (`UIBackgroundModes = [audio]` in `project.yml` — never `airplay`, an invalid key).

### Image URLs

Use `ImageURLBuilder.screenPixelWidth` for backdrops — not a literal `1920`. The value adapts per device (Retina scale, iPad vs iPhone, tvOS 4K).
