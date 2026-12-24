# Live TV setup by QR code (lot 2) — implementation plan

**Goal:** step 1 of the Apple TV setup assistant shows a QR code; an iPhone / iPad that scans it opens the same assistant on the same server; the Apple TV notices the result by itself.

**Spec:** `docs/superpowers/specs/2026-12-12-live-tv-setup-assistant-design.md`, « QR shortcut (Apple TV, optional) » and « Owner's answers » 2–3. The spec wins over this plan. Points marked (call) are the supervisor's, not the owner's.

## Constraints

- The QR is never mandatory: the address field keeps the first focus and the whole setup stays possible on the Apple TV alone.
- The payload carries the Jellyfin server id only (public in `/System/Info/Public`): no address, token, user or account name.
- A custom scheme can be emitted by any app, page or printed code: the link NAVIGATES only. It never adds, switches server, or signs in without the user's own tap; it never skips a code / parental check (`AppState.switchTo` → `.locked`).
- `cinemax://` stays; the extensions go on emitting it. `jellyglass` is ADDED to `CFBundleURLSchemes` in `project.yml` (iOS + tvOS), then `xcodegen generate`.
- No sleep in tests, no `UserDefaults.standard`, strings in fr / en / de, no focusable `.disabled`, design-system tokens only, no grey `.primary` button.

## Tasks

### 1. The link
- `DeepLinkRoute.liveTvSetup(serverId: String)`; form `jellyglass://live-tv-setup/{serverId}`; both custom schemes parse every route alike; the Universal Link host does NOT accept this verb (call: spec says no Universal Link in this version). The id is validated (32 hex or GUID, `AppState.isValidItemId`'s rule), compared dash- and case-insensitively. Extra segments → nil; query and fragment are never read.
- One builder of the URL (`DeepLinkRoute.liveTvSetupURL(serverId:)`), round-trip tested against the parser.

### 2. Arrival on iPhone / iPad — pure decision, then wiring
`LiveTvSetupLinkArrival.decision(...)`, pure:
| Situation | Result |
|---|---|
| active server is the linked one, signed in, policy known and may manage | open (`LiveTvSettingsRoute.open`: the existing route — an already configured server therefore lands on the sources list) |
| same server, policy not read yet | wait (kept pending until the user is refreshed, never decided on « unknown ») |
| same server, may not manage | « Réservé à un administrateur » |
| another active server, the linked one known with a session | ask « Passer sur {name} ? »; on yes, the SAME switch path as « Mes serveurs » (code / parental lock included), then decide again |
| known but signed out, unknown, or nobody signed in | « Connecte-toi d'abord à ce serveur » (wording to match the app's tone) |
- The active server's id: `serverInfo?.serverID`, else the active entry's `serverID`; both empty → learn it through the existing public ping, never guess.
- Cold launch works (the link arrives before `MainTabView` mounts: same `initial: true` lesson as `pendingDeepLinkItemId`). A pending link does not survive a sign-out or an account change.
- Whatever is presented over the tabs is closed first (`PlayerPresentation.dismissPresentations`), EXCEPT an assistant already open: a second scan leaves it and its typed text alone.
- tvOS parses the link and does nothing with it (call).

### 3. The QR on Apple TV, step 1 only
- To the right of the form: white tile, the code, a short title « Configurer depuis l'iPhone » and one line telling what to do and the condition (JellyGlass signed in to this server on the phone). Not focusable; the form's focus path (field → advanced → Continuer, Menu) is unchanged, also with « Options avancées » open.
- `CIFilter.qrCodeGenerator`, integer upscaling without smoothing, black on white in BOTH themes with a 4-module quiet zone, readable from a sofa (measure: decode the simulator screenshot with Vision / CIDetector at full size AND downscaled to a third).
- No server id → no QR, and the form takes its present full width.
- Accessibility: one combined element, the image described by its purpose.

### 4. The Apple TV follows
- While step 1 with the QR is on screen and neither a list read nor an add runs here: read the source list every 5 s (existing admin call). Cancelled on leaving the step, the page, the tab, on backgrounding and on an account change; a failed read is skipped silently; the clock is injected for the tests.
- Pure diff: baseline (empty by definition) → a source appears. The iPhone's assistant takes a channel-less list BACK about 3 s after adding it, so a source alone is not success (call): finished = a source present AND at least one channel; or the same source still there after 60 s.
- Finished → the assistant closes to the sources list (which is reloaded), a toast says the channels were added from another device, the guide-refresh follow-up is joined (`.resume`), availability is refreshed; the bar is released by the existing `holdsTabBar`, « TV » arrives by itself. The guide may land later than the source: the list must show it without a manual reload (use the follow-up; do not add a second poll if it already covers this — check).
- Text typed on the TV meanwhile is dropped (call): the server is configured, a first setup is over.

### 5. Docs
`Shared/Screens/Settings/CLAUDE.md`, `Shared/Screens/Admin/CLAUDE.md` (assistant), `Widgets/CLAUDE.md` (deep links), `docs/rules/live-tv.md` if touched; `docs/recette/live-tv.md` § 12 (QR-01…), its « Hors périmètre » line; the spec's status; this plan copied to `docs/superpowers/plans/`.

## Review focus
1. The link while the iPhone is on the login screen, on the server setup screen, on « Qui regarde ? », during playback, with a sheet or the assistant already open.
2. Two entries of the same Jellyfin server (LAN and public address), or several accounts on it.
3. A forged link with another server's id must do nothing but show a message or a question.
4. The TV left on step 1 for an hour: 5 s reads stop in the background; no log line with an address.
5. The iPhone adds list + guide while the TV user presses « Continuer ».
