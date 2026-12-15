# Live TV — a « TV » tab on Jellyfin's Live TV (2026-11-26)

Decided with the product owner on 2026-11-26, after three mocked proposals (canvas « TV en direct — propositions », https://claude.ai/artifact/TWBoRXofvtvAx8QD7LEbyi) and a playback spike on the bench the same evening (memory `project_live_tv_proposals`). **Status: validated by the owner on 2026-11-27, with the five proposals of the last section.** Read once by a builder and once by a verification pass against the code, the SDK and the bench (2026-11-26); their findings are folded in, and what could not be checked is listed. File references were taken on `main` at `be7e22dd`.

## Why

Live TV is the one whole Jellyfin domain the app has never touched: `livetv` is excluded from every library surface (`LibraryView.nonVideoCollectionTypes`, `Shared/Navigation/MenuConfig.swift:31`). Owners of a tuner or an M3U list cannot watch their channels in JellyGlass today.

The owner wants a first version that looks like the rest of the app and is cheap to build: « C puisque c'est déjà des éléments d'interface existants. Pour la première version et faire le POC, c'est le plus cohérent ».

## Decisions (product owner)

| Question | Answer |
|---|---|
| Where the channels come from | **Jellyfin's Live TV only** (decided 2026-11-24). No M3U / Xtream typed into the app: that is the model Apple removes under guideline 5.2.x. |
| Which proposal | **C · « À l'antenne »**: a hero and rows, like Home. |
| Entry point | **A dedicated entry in the menu** (« une nouvelle entrée, un menu spécifique pour la télé »), not only a Home row. |
| Recordings (DVR, timers) | **Out** of this version. |
| Server configuration (sources, guide) | **In** this version, **for everyone** — not a Pro feature. The server still requires an administrator. |
| The owner's own server | Has no Live TV. Test streams will be looked at together during the owner's own tests. |

## Goals, non-goals, anti-goals

- **Goals.** Watch a channel on iPhone, iPad, iPhone Duo and Apple TV. Find what is on now. Change channel without leaving the player. Let an administrator add a source and a guide from the iPhone or iPad.
- **Non-goals (this version).** Recordings and timers. The time grid (proposal B). Timeshift (pausing live and catching up). « Regarder ensemble » on a channel. Channel previews that play in the list. Sending a channel to another device with « Lire sur… ».
- **Anti-goals.** Any path that plays a stream without a Jellyfin server. A paid gate on watching (« la lecture n'est jamais payante »). A tab that shows for a server with no Live TV.

## What the spike established (bench `jf-bench` 10.11.0, iPhone simulator, 2026-11-26)

Throwaway branch `claude/live-tv-spike` (uncommitted, never to be merged). Two looping test channels served from the Mac (`~/jf-bench/livehls/start.sh`), an M3U tuner and a hand-written XMLTV guide on the bench.

1. **The app cannot play a channel today** (« Lecture impossible »), for two reasons in `_getPlaybackInfo` (`Packages/CinemaxKit/.../JellyfinAPIClient+Playback.swift`):
   - it sends `mediaSourceID` = the channel's static source, and the server answers with **zero** media sources;
   - the fallback address `/Videos/{id}/stream?static=true` answers **500** for a channel.
2. **Two changes make it play**: no `mediaSourceID` for a `tvChannel`, and the HLS profile forced (as for seek-heavy containers). The server copies the video, it does not re-encode (`IsVideoDirect = true`).
3. **Timings — measured by sending the app a new « play » command each time, NOT through the player's own channel change** (`navigateToEpisode`), which is the path this design builds on. They are an order of magnitude, to be measured again in PR 1. Player open 4.5–5 s. Zap, command to picture: 6 s; 9.4 s when the server has to open the stream (it waits 3 s before probing). Server alone: first HLS segment 0.6 s, `stream.ts` remux with `LiveStreamId` 1.5 s. The time is lost in the player, not on the server.
4. **libVLC reports a duration that grows** (0:24 / −0:05): the scrub bar and ±10 s stay live. The server's own signal is reliable: `IsInfiniteStream = true`, `RunTimeTicks = nil` (confirmed on the bench's channel items).
5. **Live streams are probably not released.** The server log shows one close early on, then four reported stops followed by no close while the « consumer count » climbed to 3. So the stop report alone does not release a live stream here. To be proven and fixed in PR 1.
6. **Playback reports can fail**: four 500s (a database constraint) on `/Sessions/Playing/Progress` and `/Stopped` for a channel, shortly after a guide refresh. Cause unknown.
7. **`isMovie=true` did not filter** on 10.11.0 (the news programme came back too), while `isNews=true` did. Two programmes only, so weak evidence — but enough not to rely on server-side category filters.
8. **Not verified at all.** Jellyfin 12. Apple TV. A real device. A stream that cuts. A real tuner (HDHomeRun). The favourite write on a channel. The native AVPlayer engine.

The public Akamai test stream quoted on 2026-11-06 is dead (its variant answers 404).

## What the user sees

### The « TV » tab

- **Visible only when the server has Live TV**: the user's policy has `EnableLiveTvAccess` and the channel list is not empty. `GET /LiveTv/Info` → `IsEnabled` is NOT the test (it was true on the bench with no tuner at all). Unknown or failed = hidden, as for `ServerVersion` gates.
- **Hidden for a profile under an age cap (validated, question 5).** A channel carries no rating, so `enforceContentAgeCap` lets every channel through and the channel queries take no rating filter: a capped profile would watch everything. Until that has a real answer, Live TV does not exist for a capped profile.
- **Place in the bar (validated, question 1).** Facts: `MenuConfigStore.maxEnabledTabs` is 5 on every device; the `default` menu mode is a fixed set of five tabs with no toggle; only `custom` mode has an editor, and in `custom + library` mode `livetv` views are filtered out. So « an optional entry like Films and Séries » would exist only for users who switched to the custom menu — which does not meet « une nouvelle entrée, un menu spécifique pour la télé ». Decided: on **iPad and Apple TV**, where the bar has room, the cap becomes 6 and « TV » (id `livetv`, icon `antenna.radiowaves.left.and.right`, key `tab.liveTV`) joins the default bar by itself when the server has Live TV; on **iPhone** the bar stays at five, « TV » is offered in the custom menu (both kinds), and a Home row « À l'antenne » — on by default, distinct from the existing « En direct » row of live sessions — opens the same page.
- **The page** (boards `C-iPhone`, `C-iPad`, `C-TV`):
  - **Hero**: the last channel watched on this device, else the first favourite, else channel 1. Channel logo, « EN DIRECT », programme title, start / end with a progress bar, « Regarder » (accent) and « Programme de la chaîne ».
  - **« Vos chaînes »**: favourite channels as logo tiles. Hidden when there is none.
  - **« En ce moment »**: 16:9 cards, one per channel airing a programme, with the channel logo and the programme's progress.
  - **« Films », « Sport », « Jeunesse », « Info » en ce moment**: one row each, only when the guide classifies at least one airing programme that way. Built on the device from the flags each programme carries (`IsMovie`, `IsSports`, `IsKids`, `IsNews`) in ONE airing-programmes request, not from server-side filters (spike item 7).
  - **« Toutes les chaînes »**: a button in the header that pushes the plain list (number, logo, name, current programme, progress — proposal A's row), with « Favoris » as its one filter.
- **Without a guide** the page still works: the hero and the cards show the channel name in place of a programme title, no progress bar, and the category rows are absent. « Toutes les chaînes » is then the main surface.
- **« Programme de la chaîne »**: a pushed list of that channel's programmes from now to the end of tomorrow. A programme on air opens the player; a later one shows its synopsis only (no reminder, no recording).
- **Favourites**: a star on a channel (list row, context menu, player) writes Jellyfin's own favourite on the channel item, so it follows the account.

### The player in live mode

One player, a mode — not a second player. Live mode is on when the media source says `isInfiniteStream == true` (a new field on `PlaybackInfo`, which has `liveStreamId` but not this one today), never from the item kind alone.

**A channel always plays in the VLC engine — builder's call**, even when the user chose the native AVPlayer engine: the live HUD is built once, and tvOS's system transport bar has no place for it. The forced-HLS negotiation applies to the VLC engine only.

| Regular control | In live mode |
|---|---|
| Scrub bar, elapsed / remaining | The programme's progress (start → end from the guide), **not draggable**. Without a guide: no bar, « EN DIRECT » only. |
| ±10 s, double-tap seek, hold-to-speed, speed menu | Absent. |
| Previous / next episode | **Previous / next channel**, always in the same order whatever opened the player (hero, card, list, an inbound « Lire sur… »): the server's channel list with favourites first (`enableFavoriteSorting`), then by number. |
| Resume position, « Reprendre » | None. Nothing is written as a resume point; the channel never enters « Reprendre ». |
| Chapters, skip intro / credits, next-up card, sleep timer « fin de l'épisode » | Absent. |
| Title | Channel logo + number + name, programme title beneath. |
| — | **« Chaînes »**: a panel over the picture (right side on iPhone landscape and iPad, a strip on Apple TV, the lower deck on a Duo in table mode) listing channels with what is on; choosing one zaps. |

- **Pause — builder's call**: kept. A short pause (up to 10 s) resumes where it stopped, a few seconds behind live; a longer one, or a resume that fails, re-opens the stream **at the live edge**. There is no catch-up and no « back to live » button.
- **Zapping** re-uses the episode-change path (`navigateToEpisode`), fed by a channel navigator in place of the episode one: report the stop, **close the live stream explicitly**, negotiate the next, open. The loading state names the channel being opened.
- **Stream release** belongs to `PlaybackReporter` (the playback-session lifecycle RULE): on a live stream its stop also calls `closeLiveStream` (which exists, `JellyfinAPIClient+Playback.swift`), on zap and on close alike. PR 1 proves it on the server log (consumer count back to 0).
- **A stream that stops.** Today the policy would get this wrong: `lengthMs` is libVLC's own growing length, so a stop near the playlist's end reads as `.ended` (`PlaybackEndDecision.swift:138`) and `handlePlaybackEnded` would autoplay the next item — the next channel — or close silently. Live mode therefore gets **its own branch before the length test**: a stop on a live stream that had opened is always an unexpected stop → one re-negotiation at the live edge, then « La chaîne ne répond plus » with « Réessayer » / « Fermer ». A live stream never « ends » and never autoplays.
- **What the forced-HLS path inherits, and what live mode changes**: no late subtitle download; a retry, a rebuild after sleep and a wake re-resolve all re-open **at the live edge**, never « at the held position »; the picture-stall and feed-stall watchdogs stay.
- **Around the player**: Now Playing shows the channel and the programme, with no skip or seek commands; an inbound Playstate seek is ignored; PiP stays; the sleep timer keeps its durations and loses « fin de l'épisode »; a channel is never offered by « Reprendre ici ».
- **Apple TV**: with the HUD hidden, up / down zaps to the previous / next channel; a click shows the info bar and the strip. With the HUD or the strip shown, the arrows move focus as today. Menu closes the strip, then the player.
- **iPhone Duo, table mode**: picture on the upper half, the deck carries channel info, previous / pause / next, subtitles, audio and the channel list (board `P-Duo`). Every live control exists in both HUD constraint sets, per the table-mode RULE.
- **Subtitles and audio**: the existing pickers. Track memory (`TrackPreference`) is not written for a channel.

### Configuration

- **Mine, on every device** — Réglages → « TV en direct » (shown only when the tab's visibility test passes):
  - « Rangée « À l'antenne » sur l'Accueil » (on).
  - « Reprendre la dernière chaîne » (on): the hero and « Regarder » start on the last channel watched on this device.
  - « Chaînes favorites » → the channel list with stars.
  - The tab itself is switched in the existing menu editor, not here.
  - Hiding and reordering channels is **not** in this version: Jellyfin has no per-user channel order, and a device-local one would disagree with the web client.
- **The server's, iPhone and iPad only** — « TV en direct » for administrators whose policy also has `EnableLiveTvManagement` (reached from Réglages → « TV en direct » → « Sources et guide » whatever the tier, and also listed inside Administration — question 2):
  - Status: enabled or not, channel count, last guide refresh.
  - **Sources**: list, add, remove. Types: M3U list (address or server path, optional name, simultaneous streams) and HDHomeRun (address) — the two types the bench reports. `POST` / `DELETE /LiveTv/TunerHosts`; there is no list endpoint, the sources and the guides are read from `GET /System/Configuration/livetv`.
  - **Guide**: list, add, remove an XMLTV file or address (`/LiveTv/ListingProviders`); « Actualiser le guide » runs the `RefreshGuide` scheduled task and shows its progress.
  - Not in this version: Schedules Direct sign-in, channel ↔ guide mapping, per-source advanced options (user agent, DTS, looping).
- **When Live TV is not configured**: the tab, the Home row and Réglages → « TV en direct » are all hidden, so a non-administrator sees nothing at all — the « Demandez à l'administrateur… » message of board `S-Vide` is dropped. The empty state exists only on the administrator's page, with « Configurer le serveur ».
- **Apple TV**: preferences only. The status line says where the sources are set (JellyGlass on iPhone / iPad, or Jellyfin's web interface).

## Approaches considered

| | A · Chaînes d'abord | B · Guide d'abord | **C · À l'antenne (chosen)** |
|---|---|---|---|
| First screen | The channel list | The time grid | A hero and rows |
| Cost | Lowest | Highest: a two-axis grid and its tvOS focus, no reusable component | Middle: `ContentRow`, `WideCard`, the hero |
| Without a guide | Fully usable | Meaningless | Thin — hence the « Toutes les chaînes » list |

The owner chose C for its fit with the existing interface. A's row survives as « Toutes les chaînes »; B's grid is the natural second version and nothing here blocks it.

For playback, three addresses were tried on the bench: the static address (500), the HLS address (plays), a `stream.ts` remux (plays, faster server-side). **HLS is the starting point** because it is the path the player already handles for forced transcodes; the remux is a later optimisation if the zap time needs it (question 4).

## Constraints

- **CinemaxKit**: a new `LiveTvAPI` slice (channels, programmes, recommended programmes, info, favourite) with no-op defaults, its conformance declared in its own `JellyfinAPIClient+LiveTv.swift`; the admin calls go on `AdminAPI`. Programme lists are time-bound: cache them briefly (≤ 60 s) and never past a programme's end.
- **Localization**: every string in FR / EN / DE; counts through `loc.counted`; times through `loc.locale`.
- **Design system**: `Shared/DesignSystem/CLAUDE.md` rules. No borders, accent is the only colour, tvOS focus = ring + slight scale. « EN DIRECT » is accent, not red.
- **tvOS**: Menu-button routing through `TVBackCoordinator`; the strip must not trap focus.
- **Player**: `VLCStreamPresenter` stays one class (`reference_vlc_presenter_split_decision`); live rules go into pure policy types with tests (`PlaybackEndPolicy`, a new `LivePlaybackPolicy`), the way `SeekMachine` and `PictureStallPolicy` were added.
- **Remote control**: an inbound « Lire sur… » naming a channel must play it (that is what the spike used). Today an inbound play routes through `MediaDetailScreen` (`docs/rules/remote-control.md`), which has no channel fiche: a channel goes straight to the player. Sending one is out of scope.
- **Server floor**: 10.9, as everywhere. The spike ran on 10.11 only; 12.x is to be run before the first PR that touches playback.
- **New files** need `xcodegen generate`; new area rules go to `Shared/Screens/VideoPlayer/CLAUDE.md` and a new `docs/rules/live-tv.md`.

## Order of work

Three PRs, each testable alone on the bench.

1. **Player** — the two negotiation fixes, `isInfiniteStream` on `PlaybackInfo`, the channel list of `LiveTvAPI` (zapping needs it), live mode of the HUD (iOS regular + table mode, tvOS), zapping and the « Chaînes » panel, the stopped-stream rule, stream release. It must end with three numbers on the bench, measured on the real zap path: zap time, consumer count after ten zaps, and the same on Jellyfin 12. Reached through a Debug-only « Chaînes (essai) » row in Réglages → Debug and through an inbound « Lire sur… », until PR 2 lands.
2. **The TV tab** — the rest of `LiveTvAPI`, the menu entry, the page, « Toutes les chaînes », « Programme de la chaîne », favourites, the Home row, Réglages → « TV en direct ».
3. **Administration** — sources and guide.

## Left to the builder

- The exact request set and cache keys of `LiveTvAPI`.
- The zap animation and the loading state between two channels.
- Card and tile sizes per device, from the boards.
- Whether the Home row re-uses `LiveSessionsRow`'s placement or sits after « Reprendre ».
- The wording of every string not quoted above.

## Questions put to the owner — all five proposals accepted on 2026-11-27

The text below is the question as asked; in each, the proposal is now the decision (six tabs on iPad / Apple TV and the custom-menu entry + Home row on iPhone; the second door in Réglages; zap under 3 s on the bench; stream release blocks PR 1; no Live TV for a capped profile).

1. **The tab's place.** The bar holds five tabs everywhere and the default one is full. Proposal: six tabs on iPad and Apple TV, where « TV » appears by itself when the server has Live TV; on iPhone, five tabs as today, « TV » in the custom menu, and a Home row « À l'antenne » on by default. The alternative on iPhone is « TV » in the default bar in place of another tab — which one?
2. **The administration page's door.** Administration is the one Pro-gated door (not yet effective, the Pro launch being on hold), and no admin screen checks the tier behind it. « Pour tout le monde » therefore needs a second door for a free administrator: proposal, Réglages → « TV en direct » → « Sources et guide », visible to administrators on iPhone and iPad whatever the tier, the same page also listed inside Administration. Confirm, or should it simply follow Administration?
3. **Zap time.** About 6 s in the spike, on a path that is not the final one. Target proposed: under 3 s on the bench; if HLS cannot reach it, try the `stream.ts` remux. Is 3 s the right bar?
4. **Stream release** is a blocker for PR 1: with a tuner limited to two streams, a leak blocks after two zaps. Assumed yes.
5. **Profiles under an age cap** get no Live TV at all in this version (channels carry no rating). Acceptable, or is a per-channel answer wanted from the start?
