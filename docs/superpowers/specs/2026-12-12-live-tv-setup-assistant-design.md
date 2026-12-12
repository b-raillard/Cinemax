# Live TV setup assistant — design

Status: APPROVED by the owner on 2026-12-12 (the three questions answered, see the end). Nothing is built.
Parent spec: `2026-11-26-live-tv-design.md`. Rules: `docs/rules/live-tv.md`, `Shared/Screens/Settings/CLAUDE.md`.

## Intent

Setting up Live TV today means knowing that a « source » is an M3U address, a « guide » an XMLTV address, and adding each in its own form. The stream and the guide necessarily come from the user, so the app cannot remove the work — it can make it one guided path: paste one address, be told what was found, confirm.

## Decisions made by the owner (12/12)

- Variant **B**: a three-step assistant — channels, guide, summary.
- Variant **C** in addition, as an OPTION: a QR code on the Apple TV that opens the assistant on an iPhone.
- The QR code is never mandatory: **the Apple TV must be able to do the whole setup alone**.

## Goals

- First setup of Live TV in one flow on iPhone, iPad and Apple TV.
- The address is checked before the user leaves the flow; a bad address is reported where it was typed.
- When the list names its guide (`url-tvg` / `x-tvg-url`), the guide step is pre-filled.
- A partial result is said plainly (« Chaînes ajoutées, guide non ajouté ») with a retry.

## Non-goals

- No new source types (HDHomeRun, Xtream). M3U + XMLTV only, as today.
- No change to who may configure: `LiveTvSettingsVisibility.canManage` (administrator with Live TV management), not Pro-gated.
- The existing add-source / add-guide forms stay, as the expert path and for a second source.
- No channel editing, no manual guide mapping beyond what exists.

## Anti-goals

- The assistant must never store, log or display an address unmasked (`LiveTvSourceAddress.displayed`); a QR payload never carries an address, a token or a credential.
- It must never claim « N chaînes trouvées » on a number the app did not actually read.
- It must not play, proxy or keep the list's content (App Review 5.2.x: the app counts lines and reads one header, nothing else).

## Constraints found in the code

- Jellyfin has no dry-run: `POST /LiveTv/TunerHosts` IS the check — it reads the list, refuses and saves nothing if it cannot, saves and queues the guide refresh if it can (measured on 10.11.0 only). Channels appear about 12 s after an add.
- The app may be unable to read a list the server can read (a path on the server, a plain `http://` public host blocked by transport security, a host only the server reaches).
- No M3U parser exists in the app.
- tvOS has no clipboard: « Coller » cannot exist on Apple TV. Pasting there goes through the iPhone's Continuity keyboard, which tvOS offers by itself.
- tvOS settings use in-place pages (`SettingsNavCoordinator`), not covers; Menu inside a cover leaves a text field in its editing session (finding of 12/12).
- Deep links today: `cinemax://item/{id}`, `/home`, and the same two Universal Link paths. The system Camera opens `cinemax://` only when the app is installed; a Universal Link needs a new path in the site's association file (another repository) and a fallback page.
- The realtime socket is open only while remote control is enabled and ignores task / library events; the TV page re-reads availability only when the tab appears or the app returns to the foreground.

## Approaches considered

1. **A — one screen** (address → verified result → add). Fewest taps; no room to explain the guide. Not chosen by the owner.
2. **B — three steps** (chosen). More room to explain, two more taps.
3. **C — QR from the Apple TV** (chosen as an option on top of B). Needs an iPhone signed in to the same server as a manager, so it cannot be the only path.

Verification, three ways:
- (a) server only: add the tuner at step 1 and wait ~12 s for the count. Honest, slow, and leaves a tuner behind if the user abandons.
- (b) app only: fails on every list the device cannot reach.
- (c) **app first as advice, server as the verdict** (my call): the device tries to read the list; if it can, it shows the count and the guide header; if it cannot, it says the server will check at the end. The add at « Tout ajouter » is the verdict either way.

## The design

### Flow (all platforms)

1. **Chaînes.** One address field (+ « Coller » on iPhone / iPad). « Continuer » runs the device-side read:
   - read OK → « N chaînes trouvées » (unique stream addresses, as the server merges duplicates), guide header remembered;
   - cannot read → « Le serveur vérifiera la liste à l'ajout », no count shown;
   - malformed address → error under the field, stay on the step. (Amended 2026-12-12, decided by the owner: a 200 whose body is not a list — HTML, empty — is NOT an error any more; it takes the « Le serveur vérifiera… » path and the server judges at « Tout ajouter ».)
   « Options avancées » holds the name and « Flux simultanés » (default « Illimité »).
2. **Guide.** Pre-filled with the list's own guide when the header was read (« Trouvé dans la liste »); otherwise an empty XMLTV field. « Sans guide » is always offered.
3. **Récapitulatif.** Masked addresses, the count when known, then « Tout ajouter »: add the tuner → on refusal go back to step 1 with the existing « liste illisible » message; then add the guide → on failure keep the tuner and say « Chaînes ajoutées, guide non ajouté » with « Réessayer » / « Continuer sans guide »; then the existing guide-refresh follow-up shows progress and the final « N chaînes sur M ont un programme ».

The add, rollback, linking and refresh-watch logic is the existing `AdminLiveTvViewModel` — the assistant orchestrates it, it does not reimplement it.

### Where it appears

- First setup (no source, no guide): the assistant replaces the empty state of the sources screen on iOS and of the tvOS sources page. « Configurer » on the TV tab's absent state opens it directly (the « category only » RULE in `Shared/Screens/Settings/CLAUDE.md` is amended for this one case).
- Later: « Ajouter une source » keeps the existing short form; the assistant is offered again only while nothing is configured.

### Platforms

- iPhone / iPad: a sheet with three pages.
- Apple TV: three in-place settings pages (no cover), Menu walks back one step, every state keeps something focusable. Typing is the remote keyboard or the iPhone keyboard tvOS proposes. No « Coller ».

### QR shortcut (Apple TV, optional)

- Shown on step 1 of the Apple TV assistant: « Configurer depuis l'iPhone », with the QR beside the address field — the field stays usable.
- Payload: a `jellyglass://` link carrying only the Jellyfin server id. Nothing secret.
- On the iPhone: same server and manager → the assistant opens; server known but not active → offer to switch; unknown server or signed out → « Connectez-vous d'abord à ce serveur »; not a manager → « Réservé à un administrateur ».
- The TV follows by polling the source list every 5 s while the QR is on screen; when a new source appears it joins the guide-refresh follow-up and refreshes Live TV availability, and the TV tab appears by itself.
- Seen by Live TV managers only (my call).

### Pure, unit-tested parts

The M3U probe (header, unique count, « not a list »), whether the device may attempt the read, the mapping of a read result to a step-1 verdict, the step machine and its outcomes (including the partial state), the setup deep link parse, the iPhone arrival decision, the TV-follow diff.

## Left to the builder

File layout, view decomposition, exact strings (fr/en/de, counts through `loc.counted`), animation, how the polling is cancelled.

## Owner's answers (12/12)

1. **The app may download the list itself** to count channels and read its guide header (never stored, never played). It happens in ONE case only: an administrator typed that address in the assistant and pressed « Continuer ». The app ships no list, suggests none, and reads nothing in the background.
2. **QR link: a custom scheme, spelled `jellyglass://`**, not `cinemax://` — the owner wants the product name. `jellyglass` is ADDED to `CFBundleURLSchemes` beside `cinemax` (iOS and tvOS); `cinemax://` stays, the widgets, the Top Shelf and the Control Center control emit it. `DeepLinkRoute` reads both schemes the same way. No Universal Link in the first version.
3. **Build order: the assistant on the three devices first (lot 1), the QR shortcut in a second lot.** The `jellyglass` scheme ships with lot 2.

## Calls made after the builder check (12/12) — mine, for the owner to check

- **« Nothing configured »** = no source AND no guide (`AdminLiveTvViewModel.isEmpty`). A guide left without a source is not a first setup: the existing forms serve it.
- **State owner**: the assistant's state lives with the sources screen / page that presents it (its `AdminLiveTvViewModel`), not in a hoisted store. « Configurer » carries ONE pending flag on `SettingsNavCoordinator`; the sources screen consumes it after its first load and opens the assistant only if still nothing is configured.
- **After the list is added, it is never added twice.** The flow remembers it: going back from the summary reaches the guide step only, the channels step is locked, and the main button redoes the guide alone. Closing the assistant at that point leaves the ordinary sources list, which shows the source.
- **Guide « saved but unreadable and still listed »** (the rollback failed): no blind retry — the assistant says so and ends on the sources list, where the guide can be removed.
- **Device-side read limits**: a dedicated ephemeral `URLSession` (no cache, no cookies, none of the Jellyfin client's headers or token), streamed line by line, capped at 8 MiB and 10 s, cancelled on leaving the step, the address never logged.
- **Verdicts**: no body is an error under the field any more (amended 2026-12-12, decided by the owner: some providers serve the list only to players they recognise and answer something else to our client, while the Jellyfin server reads it fine — a 200 with no `#EXTM3U` / `#EXTINF` is « Le serveur vérifiera… », and the server's refusal at « Tout ajouter » brings the user back to step 1). Everything the device cannot settle — a server path, a body that is not a list, transport security, a timeout, the cap, any non-2xx status — is « Le serveur vérifiera la liste à l'ajout ». A count is shown only for a list read to its end.
- **Guide header**: `url-tvg` or `x-tvg-url` on the `#EXTM3U` line; the first comma-separated value that is an `http(s)` address; anything else is dropped silently.
- **Seam**: `AdminLiveTvViewModel` gains parameterised entry points returning an outcome; the existing drafts-based `add()` / `addGuide()` call them, their behaviour unchanged.

## Measured on the bench (12/12, Jellyfin 10.11, three runs)

- Tuner add, guide add and the mapping read chained with no wait: the mapping options list the new tuner's channels at once (54–112 ms). **« Tout ajouter » needs no wait before linking.**
- The channel list itself shows them 2–4 s later; channels sharing one stream address are merged there (hence « unique stream addresses » for the count).

## Not measured yet

- The same chain on Jellyfin 12 (the owner's server is 12.4; the local 12 bench was not running).
- Whether the owner's own list carries a guide header.
