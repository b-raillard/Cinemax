# Live TV — PR 2, the « TV » tab — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A user whose server has Live TV finds what is on now and opens a channel from a « TV » page — a tab by itself in the default bar on iPad and Apple TV, a custom-menu entry on every device — with « Toutes les chaînes », « Programme de la chaîne », favourites that follow the account, and Réglages → « TV en direct ».

**Architecture:** CinemaxKit gains a scalars-only `LiveProgramme` and two programme reads on `LiveTvAPI` (airing now in ONE request; one channel until the end of tomorrow), cached by a pure `LiveTvCachePolicy` that never outlives a programme's end. Every pure decision (who sees Live TV, the rows built from `IsMovie` / `IsSports` / `IsKids` / `IsNews`, the schedule days, the tab bar with « TV ») is a small policy type with swift-testing tests. One process-singleton store, `LiveTvStore` (`@MainActor @Observable`), holds availability, channels and airing programmes; `MenuConfigStore`, Réglages and the page read it. The page re-uses `ContentRow`, the hero primitives (`HeroBackdropImage`, `heroBackdropBleed`, `heroAdaptiveText`) and `PlayLink`; the player is untouched except the favourite star (Task 8).

**Tech Stack:** Swift 6, SwiftUI, CinemaxKit (jellyfin-sdk-swift 3.2.0), swift-testing, xcodegen.

**Spec:** `docs/superpowers/specs/2026-11-26-live-tv-design.md` (validated 2026-11-27): « The « TV » tab », « Configuration » → « Mine, on every device », Constraints, Left to the builder. This plan is « Order of work » item 2. PR 3 (guide, XMLTV, HDHomeRun add, status line) gets its own plan. **Where the spec and the rulings below disagree, the rulings win.**

## Owner's rulings (2026-11-29) — override the spec and this plan

- **R1** The tab is NOT shown at launch from a stored answer, for now: it appears only once the server has confirmed Live TV in THIS session. Nothing is persisted for that purpose (the C2 seeding proposal is dropped).
- **R2** On iPad / Apple TV, « TV » never adds itself to a CUSTOMISED menu; the default, uncustomised bar still gains it by itself (spec).
- **R3** NO « À l'antenne » row on Home, on any device (it would slow Home's display; live stays apart). C7 is overturned; the old Task 9 (Home row), its setting, strings and gate are gone.
- **R4** A profile whose parental rating is capped ON THE SERVER (`policy.maxParentalRating != nil`) also loses Live TV, like the app's age cap.
- **R5** (controller's call, reversible) The hero is the FIRST channel of the page's order (favourites first, then the server's channel order) — no « last watched » memory, no special case for the channel numbered 1. The « Reprendre la dernière chaîne » setting and the per-account last-channel key go with it.

## Global Constraints

- Branch `claude/live-tv-admin` as it stands (PR 1 + the admin sources screen, `31f4144c`). Line numbers below are THIS branch on 2026-11-28; locate by symbol when an earlier task moved them.
- Channels come from Jellyfin's Live TV only. Watching is never behind a paid gate; « Sources et guide » is reached whatever the Pro tier.
- **Visible only when the server has Live TV**: policy `EnableLiveTvAccess` AND a non-empty channel list. `GET /LiveTv/Info` → `IsEnabled` is NOT the test. Unknown or failed = hidden until THIS session's first confirmation — no stored answer seeds it (R1); a failed RE-check keeps a yes already confirmed this session, in memory only (Conflict C2). Hidden for a capped profile: app cap (`privacy.maxContentAge > 0`) OR server cap (`maxParentalRating`), the same test as `SeerrAccess.isAgeCapped` (`SeerrAccess.swift:10`) — call it, never a second definition (R4).
- **No Live TV surface on Home** (R3): no row, no `HomeViewModel` / `HomeScreen` change, no Home setting key.
- « EN DIRECT » is accent (`themeManager.accent`), never red. No borders. No grey `.primary` `CinemaButton` (it does not exist — `.accent` / `.ghost` only). tvOS focus = ring + slight scale (`CinemaTVCardButtonStyle`, `TVFilterRowButtonStyle`). Short labels through `ViewThatFits`, never truncation.
- Every string through `loc.localized` in FR / EN / DE (§ Strings); counts through `loc.counted` with a `.one` sibling in every table, listed in `PluralRuleTests`; times through `loc.locale` (`Date.FormatStyle(...).locale(loc.locale)`), never `.formatted()` bare.
- **Root RULEs that bind the page**: the outer stack holding `ContentRow`s is a plain `VStack`, never a `LazyVStack` (black-tab RULE); `ForEach` over elements with `id: \.id`, never over an index snapshot; `navigationDestination` hoisted out of lazy containers; a pushed destination is a standalone `View` with its own `@Environment`; iOS full-bleed hero clamped with `containerRelativeFrame(.vertical) { min(h, length * 0.6) }`; toolbar items without `.buttonStyle(.glass)`.
- tvOS Menu: ONE owner (`MainTabView`'s `.onExitCommand`, `TVBackCoordinator`). The page is only ever a TAB ROOT (default bar or custom entry) → never `.tvPushedScreen()`. Pushed-only screens (« Toutes les chaînes », « Programme de la chaîne ») carry `.tvPushedScreen()` themselves.
- `AppNavigation.body` is at the type checker's limit: a new root link goes in an existing modifier / `bootstrap()` method, never inline; only a **Release** build of BOTH schemes proves it.
- `onCurrentUserRefreshed` / `onAgeCapChanged` (`AppNavigation.swift:291` / `:306`) are single closures: EXTEND them; a second assignment silently drops Seerr.
- New Swift files need `xcodegen generate`. Tests: full suite only (`-only-testing` runs nothing); a test touching an iOS-only type under `#if os(iOS)`; view models read an injected `UserDefaults.isolatedForTesting()`; no sleeps (`eventually`, `TestLatch`).
- Simulators: bench ones only — iPhone 100C3BBA, iPad B5858AA8, Duo 29BF9705, Apple TV F4886AAA (driving) / D8FA6F76 (`xcodebuild test` only). They reach `jf-bench` (10.11, port 8096) through the relay `127.0.0.1:8097`; `jf12-spike` (12.0) on 8196. Never D5222D2F / 5AB90411, never the « reviewer » account, no playback on the owner's personal account.
- **Commits:** none. Each task ends on a **Checkpoint** (house rules: stop and report; the controller snapshots the tree). Nothing pushed, no PR, unless the owner asks.
- Test commands: `house-rules.md` of this folder (iOS 100C3BBA, then tvOS D8FA6F76, never in parallel).

## Review Focus

Each failure mode is pinned twice: its pure rule by a unit test, its wiring by a named bench case of Task 12.

1. **A server that LOOKS like it has Live TV but does not, for this user** (Info `IsEnabled` true with no tuner, `EnableLiveTvAccess` off, an app or server age cap, a failed fetch): no tab, no menu-editor row, no Réglages entry. `LiveTvAvailability.decide` tested in Task 2; bench TAB-03…06.
2. **« TV » joining the bar while it is on screen** — the documented 5 ↔ 6 `UIMoreNavigationController` hazard on a compact-width iPad, and a tvOS bar rebuild under focus; plus a custom menu where a hidden `livetv` entry still eats a slot, or where « TV » switches itself on (R2). `MenuTabPolicy` tested in Task 3 (never more than `capacity` tabs, a hidden entry counts for nothing, `livetv` ensured DISABLED); bench TAB-01, TAB-07…09.
3. **A programme shown past its end** — the cache serving it, the hero / cards / list keeping it. `LiveTvCachePolicy.ttl` (never past the earliest end) tested in Task 1, `LiveTvPage.build` dropping ended programmes in Task 4; bench PAGE-05.
4. **A favourite that does not stick** — the 60 s `livetv-channels-` cache (outside `userDataCachePrefixes`) serving the old star and the old order (and so the old hero, R5), and a player whose zap order disagrees with its own panel after a star. `favoriteInvalidationPrefixes` tested in Task 1, `LiveChannelNavigation.buildAll` in Task 4; bench FAV-02, FAV-04.
5. **A free administrator on an unconfigured server locked out** — Réglages → « TV en direct » hidden because there is no channel, Administration behind the Pro. `LiveTvSettingsVisibility` tested in Task 9; bench SET-04.

Also covered where they live: a guide with no programme at all and a mixed guide (Task 4), a channel absent from the navigator (Task 4, `buildAll` covers every listed channel), the selected « TV » tab vanishing (Task 3), a starred channel never leaking into « Favoris » — kept although it names Home: a leak would put a channel on Home, against R3 (every favourites query asks `Movie,Series` — `FavoritesScreen.swift:79`, `HomeViewModel.swift:575` and `:987`, `JellyfinLite.swift:187`; bench FAV-03).

---

### Task 1: Programme reads, cache expiry, favourite invalidation (CinemaxKit)

**Files:**
- Create: `Packages/CinemaxKit/Sources/CinemaxKit/Models/LiveProgramme.swift`
- Modify: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/APIClientProtocol.swift` (`LiveTvAPI` :835–842)
- Modify: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/JellyfinAPIClient+LiveTv.swift` (after `getLiveTvChannels` :15–40)
- Modify: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/JellyfinAPIClient+Library.swift` (`setFavorite` :830–847)
- Test: `Tests/CinemaxKitTests/LiveChannelTests.swift` (append suites)

**Interfaces:**
- Produces:
  ```swift
  public struct LiveProgramme: Sendable, Identifiable, Equatable {
      public enum Category: String, Sendable, CaseIterable { case movies, sports, kids, news }   // row order
      public let id: String
      public let channelId: String
      public let title: String
      public let overview: String?
      public let start: Date?
      public let end: Date?
      public let imageTag: String?          // Primary
      public let categories: Set<Category>  // from IsMovie / IsSports / IsKids / IsNews
      public init(dto: BaseItemDto)          // id "" or channelId "" dropped by the caller
  }
  public enum LiveTvCachePolicy {
      public static let ceiling: TimeInterval = 60
      /// min(ceiling, earliest future end − now); 0 (= do not cache) when an end has passed or none is known… see step 1.
      public static func ttl(ends: [Date?], now: Date) -> TimeInterval
      /// 23:59:59.999 tomorrow in `calendar` (device time zone).
      public static func endOfTomorrow(now: Date, calendar: Calendar) -> Date
  }
  public protocol LiveTvAPI: Sendable {
      func getLiveTvChannels(userId: String) async throws -> [LiveChannel]
      /// Every programme on air now, ONE request (`GET /LiveTv/Programs?isAiring=true`), flags read on the device.
      func getAiringPrograms(userId: String) async throws -> [LiveProgramme]
      /// One channel, from now to `until`, sorted by start.
      func getChannelPrograms(channelId: String, userId: String, until: Date) async throws -> [LiveProgramme]
  }
  // defaults: [] for both, like getLiveTvChannels
  extension JellyfinAPIClient { internal static func favoriteInvalidationPrefixes(itemId: String) -> [String] }
  ```
- Requests: airing = `Paths.getLiveTvPrograms(parameters: .init(userID:, isAiring: true, enableImages: true, imageTypeLimit: 1, enableImageTypes: [.primary], enableUserData: false, fields: [.overview], enableTotalRecordCount: false))`; channel = `.init(channelIDs: [id], userID:, minEndDate: now, maxStartDate: until, sortBy: [.startDate], sortOrder: [.ascending], enableImages: true, fields: [.overview], enableTotalRecordCount: false)`. Cache keys `livetv-airing-<userId>` and `livetv-programs-<channelId>-<userId>`, TTL from `LiveTvCachePolicy.ttl`, both OUTSIDE `userDataCachePrefixes` (`JellyfinAPIClient.swift:166`, same reason as the channel list). Spike item 7: no server-side `isMovie` filter, ever.
- `setFavorite` keeps its signature (`LibraryAPI`, `APIClientProtocol.swift:322`) and invalidates `favoriteInvalidationPrefixes(itemId:)` = `["resume-", "item-<id>-", "livetv-channels-"]`, then nothing else. That is the PR 1 promise (`docs/rules/live-tv.md:37`), kept by name. See Conflict C4 for why there is no favourite member on `LiveTvAPI`.
- **An EMPTY channel list is not cached** (`getLiveTvChannels`, `+LiveTv.swift:34`): `[]` is exactly what a server answers while it is still reading a just-added source, and caching it 60 s would hide the channels from the re-check of Task 9. A non-empty answer keeps its 60 s.

- [ ] **Step 1: Probe the server before writing anything** (`jf-bench` 10.11 and `jf12-spike` 12.0, `curl` with a bench API key passed by environment variable, never in a file). With the test M3U + XMLTV guide of 30-min slots loaded: `GET /LiveTv/Programs?isAiring=true&userId=…&fields=Overview` — record (a) whether `IsMovie` / `IsSports` / `IsKids` / `IsNews` are present per programme and which XMLTV `<category>` values the server maps to each (Live TV options `MovieCategories` / `SportsCategories` / `KidsCategories` / `NewsCategories`), (b) the default page size (is anything missing without `limit`?), (c) `StartDate` / `EndDate` encoding (UTC `Z`?), (d) `ChannelId` present. Then `POST /UserFavoriteItems/{channelId}` and `GET /LiveTv/Channels?userId=…&enableFavoriteSorting=true`: does the favourite stick and move the channel first (spec item 8, never verified — R5's hero depends on it)? Then set a max parental rating on a bench account: does `/LiveTv/Channels` still list every channel (R4 input)? Same on 12.0. Record the facts at the top of this task; if `isAiring` is ignored, flags are absent on 12.0, or favourites do not sort first, stop and report before Step 3.
- [ ] **Step 2: Write the failing tests** — suite `"Live programmes"` (append to `LiveChannelTests.swift`):
  - `mapsDto`: `BaseItemDto(id: "p1", channelID: "c1", name: "Journal", overview: "…", startDate:, endDate:, isMovie: true, isNews: true, imageTags: ["Primary": "t"])` → `categories == [.movies, .news]`, `imageTag == "t"`. `mapsNoFlags`: all four nil → `[]`.
  - `ttlStopsAtTheEarliestEnd`: ends now+20 s and now+600 s → 20; ends all > 60 s away → 60; an end already passed → 0; `ends: []` → 60 (no guide: nothing time-bound); a nil end among them is ignored.
  - `endOfTomorrow`: 2026-11-28 23:30 Europe/Paris → 2026-11-29 23:59:59.999 Paris; a date the day before the DST change (2027-03-27 10:00) → 2027-03-28 23:59:59.999 local.
  - `favoriteWriteDropsTheChannelList`: `favoriteInvalidationPrefixes(itemId: "c1")` contains `"livetv-channels-"` and `"item-c1-"`.
  - `emptyListIsNotCached`: a pure `LiveTvCachePolicy.cachesChannelList(count:)` — 0 → false, 1 → true (the client method reads it).
- [ ] **Step 3: Run, expect a compile failure.**
- [ ] **Step 4: Implement** the model, the policy, the two reads (drop programmes with an empty `id` / `channelId`; `notifyIfUnauthorized` on failure like `getLiveTvChannels`), the protocol members + defaults, the invalidation. `xcodegen generate`.
- [ ] **Step 5: Run the iOS suite, expect `✔ Suite "Live programmes"`.**
- [ ] **Step 6: Checkpoint.**

### Task 2: Who sees Live TV — `LiveTvAvailability` and `LiveTvStore`

**Files:**
- Create: `Shared/ViewModels/LiveTvStore.swift` (store + `LiveTvAvailability`)
- Modify: `Shared/Navigation/AppNavigation.swift` (`private static let sharedLiveTv` beside :29; `RootEnvironment` :1154 one `.environment`; `bootstrap()` :252 — extend `onCurrentUserRefreshed` :291 and `onAgeCapChanged` :306; `accountDidChange` :630; the `currentUserId` observer :675–690)
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (new — `xcodegen generate`)

**Interfaces:**
- Produces:
  ```swift
  enum LiveTvAvailability {
      /// policyAllows nil = account not loaded; channelCount nil = not asked / failed;
      /// ageCapped = SeerrAccess.isAgeCapped(deviceMaxAge:policy:) (app cap OR server maxParentalRating, R4).
      /// Unknown ⇒ true only when this session already CONFIRMED yes (in memory — a flaky foreground must
      /// not pull the tab from the bar; nothing stored, R1), else false. A definite no (policy off, cap, empty list) ⇒ false at once.
      static func decide(policyAllows: Bool?, ageCapped: Bool, channelCount: Int?, confirmedThisSession: Bool) -> Bool
      /// Ask the server at all? No request without the right or under a cap.
      static func shouldProbe(policyAllows: Bool?, ageCapped: Bool) -> Bool
  }
  @MainActor @Observable final class LiveTvStore {
      private(set) var isAvailable = false
      private(set) var channels: [LiveChannel] = []
      private(set) var airing: [LiveProgramme] = []
      private(set) var airingLoaded = false            // a guide answer exists (empty = no guide)
      func refresh(using appState: AppState) async     // policy → channels → isAvailable (equality-guarded writes)
      func refreshAiring(using appState: AppState) async
      func reset()                                      // sign-out / account switch: everything back to hidden
      var onAvailabilityChanged: @MainActor (Bool) -> Void
  }
  ```
- No setting key, nothing persisted (R1, R5).
- Wiring: `refresh` runs from the extended `onCurrentUserRefreshed` (launch and every foreground, policy — `maxParentalRating` included — freshly read), `onAgeCapChanged`, after `accountDidChange` (`reset()` first), and after an admin add / remove (Task 9). `onAvailabilityChanged` → `MenuConfigStore.setLiveTvAvailable` (Task 3).

- [ ] **Step 1: Write the failing tests** — suite `"Live TV availability"` (args `policyAllows, ageCapped, channelCount, confirmedThisSession`): `(true, false, 3, false)` true; `(true, false, 0, true)` false (an empty list is a definite no; Info alone never counts); `(false, false, 3, true)` false; `(nil, false, 3, false)` false; `(true, false, nil, false)` false (first answer failed — nothing seeds it, R1); `(true, false, nil, true)` **true** (a failed RE-check keeps the confirmed yes); `(true, true, 3, true)` false. Cap input: `isAgeCapped(deviceMaxAge: 12, policy: nil)` and `(0, policy with maxParentalRating 10)` both true → hidden (R4). `shouldProbe(false, false)` false, `(true, true)` false, `(nil, false)` false, `(true, false)` true. Store, `MockAPIClient`, policy allowing: a fresh store → `isAvailable` false before any answer; 2 channels → true; next refresh throws → still true, `onAvailabilityChanged` not called; next refresh `[]` → false, called once; policy now carrying `maxParentalRating` → false, no channel request; `reset()` → false and the session's confirmation forgotten (a throw after it stays false).
- [ ] **Step 2: Run, expect a compile failure.**
- [ ] **Step 3: Implement** the policy and the store; `xcodegen generate`.
- [ ] **Step 4: Wire `AppNavigation`** (extend the two closures, `accountDidChange`, the environment) and build iOS AND tvOS in **Release** (`-configuration Release`) — the root chain must still type-check.
- [ ] **Step 5: Run the iOS suite, expect `✔ Suite "Live TV availability"`.**
- [ ] **Step 6: Checkpoint.**

### Task 3: « TV » in the menu

**Files:**
- Modify: `Shared/Navigation/MenuConfig.swift` (`MenuEntry` ids :51–55; `maxEnabledTabs` :163; `applyCap` :244; `activate` :310 profile load; `defaultContentTypeEntries` :389; `toggleInternal` :446; `makeLibraryDefaultEntries` :641; `mergeLibraryEntries` :691 / :699; `computeResolvedTabs` :733; `defaultResolved` :746; `builtinTab` :775; `ResolvedTab.Destination` :110)
- Modify: `Shared/Navigation/MainTabView.swift` (`destinationView` :507; comment at :142 on the cap), `Shared/Navigation/AppNavigation.swift` (`sharedMenuConfig` :29 construction)
- Modify: `Shared/Screens/Settings/MenuSettingsScreen.swift` (labels :39–43, icons :56–60; hide the row while unavailable)
- Test: `Tests/CinemaxKitTests/MenuConfigStoreTests.swift` (append suite)

**Interfaces:**
- Produces:
  ```swift
  extension MenuEntry { static let liveTvID = "livetv" }
  enum MenuTabPolicy {
      /// 6 on iPad and Apple TV (idiom), 5 on iPhone — never the size class (Conflict C1).
      static func capacity(isPadOrTV: Bool) -> Int
      /// Default mode: the canonical five, plus « TV » after « Séries » when available AND capacity > 5.
      static func defaultIDs(liveTvAvailable: Bool, capacity: Int) -> [String]
      /// Adds `livetv` DISABLED before Search when missing — on every device: a custom menu is the
      /// user's own arrangement, « TV » joins only the DEFAULT bar by itself (R2).
      static func ensureLiveTvEntry(_ entries: [MenuEntry]) -> [MenuEntry]
      /// Enabled entries counted against the cap; a hidden `livetv` counts for nothing.
      static func enabledCount(_ entries: [MenuEntry], liveTvAvailable: Bool) -> Int
      /// The tab to show when the selected one left the bar (« TV » is the first tab that can
      /// vanish while selected): Home, else the first tab; unchanged when still listed.
      static func selection(after selected: String, in tabIDs: [String]) -> String
  }
  // MenuConfigStore: init(capacity: Int = MenuTabPolicy.capacity(isPadOrTV: …current idiom…)),
  //   `maxEnabledTabs` becomes the instance `capacity`; func setLiveTvAvailable(_ available: Bool) (recompute, no persist)
  // ResolvedTab: id "livetv", icon "antenna.radiowaves.left.and.right", titleKey "tab.liveTV", destination .liveTv
  ```
- The `livetv` entry is ensured in BOTH lists at every profile load (`activate`, `init` seed) and in `mergeLibraryEntries`' built-in pass (:699, which appends built-ins ENABLED — `livetv` must go through `ensureLiveTvEntry` instead). Library mode keeps `livetv` views excluded (`nonVideoCollectionTypes` :31): the built-in entry IS the way in, both kinds. `resolveContentType` / `resolveLibrary` drop it while unavailable. `setLiveTvAvailable` mutates no stored entry (a server that loses Live TV gets the same menu back when it returns).
- `MainTabView.destinationView` `.liveTv` → `LiveTvScreen()` (Task 5). Until Task 5 lands, a placeholder `EmptyStateView` keeps the build green.
- `MainTabView` today never repairs `selectedTabID` when its tab leaves the list (only writers: :117, :226). Add ONE `onChange(of: tabs)` inside each platform's layout function (not on `body`) applying `MenuTabPolicy.selection(after:in:)` — on tvOS against `displayedTabs`, on iOS against `resolvedTabs`.

- [ ] **Step 1: Write the failing tests** — suite `"Menu with Live TV"`: `capacity(true)` 6, `(false)` 5; `defaultIDs(true, 6)` == `[home, movies, series, livetv, search, settings]`; `(true, 5)` == the five without `livetv`; `(false, 6)` the five; a store built with `capacity: 6`, default mode, `setLiveTvAvailable(true)` → 6 resolved tabs, `(false)` → 5, and two identical calls publish once (equality guard). `ensureLiveTvEntry` on the five stored defaults → `livetv` inserted DISABLED before search; already present (enabled, moved first) → unchanged; a library-mode list from `mergeLibraryEntries` → `livetv` present and disabled. A custom store with `capacity: 6` and a free slot, `setLiveTvAvailable(true)` → `livetv` NOT resolved (R2). `selection(after: "livetv", in: [home, movies, search, settings])` == `home`; without home → the first id; `selection(after: "movies", in: …movies…)` unchanged. Cap: custom content-type, capacity 5, `livetv` enabled while unavailable → `toggle(moviesID)` after disabling it is not refused (`enabledCount` ignores the hidden entry); while available, a 6th enable on capacity 5 → `.refusedCapReached`. Library mode: a `livetv` collection view never appears as a library tab; the built-in entry resolves to `.liveTv`. Existing suites green (they build stores with the default; pass `capacity: 5` explicitly in the old ones so the tvOS bundle — capacity 6 — runs them unchanged).
- [ ] **Step 2: Run, expect failures.**
- [ ] **Step 3: Implement the policy and the store changes** (capacity at init, `ensureLiveTvEntry` at every profile load and in the library merge, `setLiveTvAvailable`).
- [ ] **Step 4: Wire the views**: `destinationView`, the selection repair, the editor row (shown only while `LiveTvStore.isAvailable`; label `tab.liveTV`, icon as above).
- [ ] **Step 5: Run iOS then tvOS suites.**
- [ ] **Step 6: Checkpoint.**

### Task 4: The page model (pure)

**Files:**
- Create: `Shared/Screens/LiveTvPage.swift` (models + policies; no view)
- Modify: `Shared/Screens/VideoPlayer/LiveChannelNavigation.swift` (add `buildAll`)
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (append)

**Interfaces:**
- Produces:
  ```swift
  struct LiveTvTile: Identifiable, Equatable { let channel: LiveChannel; let programme: LiveProgramme?; let progress: Double?; var id: String { channel.id } }
  struct LiveTvPage: Equatable {
      let hero: LiveTvTile?                    // the first channel of the ONE order (R5), nil when no channel
      let favourites: [LiveChannel]            // « Vos chaînes », empty ⇒ row hidden
      let onNow: [LiveTvTile]                  // « En ce moment »
      let categories: [(LiveProgramme.Category, [LiveTvTile])]   // non-empty only, Category order
      let hasGuide: Bool
      static func build(channels: [LiveChannel], airing: [LiveProgramme], now: Date) -> LiveTvPage
  }
  enum LiveTvRefresh { static func nextDelay(airing: [LiveProgramme], now: Date) -> TimeInterval }  // via LivePlaybackPolicy.programmeRefreshDelay(earliest end)
  extension LiveChannelNavigation {
      /// O(n): one index shared by every row — replaces the trial screen's per-row build (O(n²), docs/rules/live-tv.md:76).
      static func buildAll(_ channels: [LiveChannel]) -> [String: LiveChannelNavigationResult]
  }
  ```
- Decisions: tiles follow the ONE channel order (`getLiveTvChannels`, favourites first), never the guide's; the hero is `channels.first` — no sort of its own, no memory (R5); a programme whose `end ≤ now` or `start > now` is dropped; progress through `LivePlaybackPolicy.programProgress` (`LivePlaybackPolicy.swift:47`). **No guide** (no programme LEFT once the time filter ran — an empty answer, or every programme outside `start ≤ now < end` through clock skew; `hasGuide` is defined on the filtered set) ⇒ `onNow` = every channel by name, `hasGuide = false`, no categories. **Mixed guide** ⇒ `onNow` = the channels that air something (spec wording); the others stay reachable through « Toutes les chaînes ». A programme with several flags appears in each of its rows.

- [ ] **Step 1: Write the failing tests** — suite `"Live TV page"`: `heroIsTheFirstOfTheOrder` (list [c3★, c1, c2] → c3; no favourite [c1, c2] → c1); `heroEmpty` → nil. `rowsFromFlags`: 3 channels, programmes movie+news on c1, sports on c2, none on c3 → `onNow` == [c1, c2], `categories` == [(.movies,[c1]), (.sports,[c2]), (.news,[c1])], no `.kids` row. `endedDropped`: a programme ended 1 s ago → absent everywhere, its channel's tile without programme. `noGuide`: `airing == []` → `hasGuide == false`, `onNow.count == 3`, every `progress == nil`, `categories.isEmpty`. `skewedGuide`: every programme ended 5 min ago → the same no-guide page (never an empty page). `favouritesRow`: only `isFavorite` channels, in list order. `orderIsTheChannelOrder`: guide returned c2 before c1 → tiles c1, c2. `nextDelay`: earliest end in 90 s → 91; no guide → 60. `buildAllMatchesBuild`: for 5 channels, every `buildAll[id]` equals `build(for: id, in:)` (previous / next ids), single channel → no neighbours, wraps.
- [ ] **Step 2: Run, expect a compile failure.**
- [ ] **Step 3: Implement.** `xcodegen generate`.
- [ ] **Step 4: Run, expect `✔ Suite "Live TV page"`.**
- [ ] **Step 5: Checkpoint.**

### Task 5: The « TV » page

**Files:**
- Create: `Shared/Screens/LiveTvScreen.swift` (screen), `Shared/Screens/LiveTvHeroSection.swift`, `Shared/DesignSystem/Components/LiveChannelTile.swift` (logo tile + 16:9 programme card)
- Modify: `Shared/Navigation/MainTabView.swift` (`.liveTv` → `LiveTvScreen()`)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings`

**Interfaces:**
- Consumes: `LiveTvStore`, `LiveTvPage.build`, `LiveChannelNavigation.buildAll`, `PlayLink(itemId:title:previousEpisode:nextEpisode:episodeNavigator:liveChannels:)` (`PlayLink.swift:187–212`).
- Produces: `struct LiveTvScreen: View` (standalone, own `@Environment`s); `struct LiveTvHeroSection: View { let tile: LiveTvTile; let navigation: LiveChannelNavigationResult; let provider: LiveChannelProvider; let onSchedule: () -> Void; let onAllChannels: (() -> Void)? }`; `struct LiveChannelLogoTile: View` (1:1, logo or `LiveChannelRow.initials`, `LiveChannelPanel.swift:44`); `struct LiveProgrammeCard: View` (16:9 like `WideCard`: `Color.clear` driver + `CinemaLazyImage` overlay, `.clipped()` then `.contentShape(Rectangle())`, logo badge bottom-leading, `ProgressBarView` when `progress != nil`, title = programme or channel name, subtitle = channel name or nothing, `reservesTextLines`).
- Layout: plain `VStack(spacing: 0)` in a `ScrollView`: hero (`.id` scroll anchor, tvOS tab-pill RULE), « Vos chaînes », « En ce moment », the category rows, through `ContentRow` (page-column padding, `sectionTitleFont`). Hero: programme image (Primary of the programme) else `BackdropFallbackView`, `heroBackdropBleed(clearInLightMode: true)` + `heroAdaptiveText`, iOS height clamp, `.layoutBoundDynamicType()` on the hero only; logo, « EN DIRECT » (accent), programme title (channel name without guide), « 20:30 – 22:05 » + progress (none without guide), « Regarder » (`CinemaButton .accent`, a `PlayLink`) and « Programme de la chaîne » (`.ghost`, `ViewThatFits` → « Programme »). « Toutes les chaînes »: iOS trailing toolbar item (`list.bullet`, no glass style); **tvOS: a third hero button** (Conflict C6). Destinations (`allChannels`, `schedule(channel)`) hoisted to the screen root via ONE `navigationDestination(item:)` on an enum.
- Data: `.task(id: isVisible)` → `store.refreshAiring` + a one-shot re-arm at `LiveTvRefresh.nextDelay` while visible; iOS `.refreshable`; tvOS re-asks on arrival (no pull-to-refresh). Errors: `ErrorStateView(userFacingMessage)` only when nothing is on screen. Every row's `PlayLink` takes the `buildAll` navigation and a provider re-reading `getLiveTvChannels`.
- tvOS: hero buttons ONE full-width `.focusSection()` with `.defaultFocus` on « Regarder » (the hero focus RULE of `docs/rules/home.md`, reused as the pattern only); rows `.scrollClipDisabled()`; cards `CinemaTVCardButtonStyle`; a tab root, so no `.tvPushedScreen()` here.
- VoiceOver: hero one header « TV en direct, <chaîne>, <programme>, de … à … »; each card `liveTv.card.a11y`; « EN DIRECT » read as `player.live.badge.a11y`.

- [ ] **Step 1: Add the strings** (§ Strings, page group) and run `python3 scripts/check-localization-parity.py`.
- [ ] **Step 2: Build the views** against Task 4's model; `xcodegen generate`.
- [ ] **Step 3: Run the iOS suite, build tvOS.**
- [ ] **Step 4: Look at it** on iPad B5858AA8 and Apple TV F4886AAA against boards `C-iPad` / `C-TV` (canvas TWBoRXofvtvAx8QD7LEbyi): with the guide, without it (Task 12 « no guide » recipe), dark and light, largest Dynamic Type (hero title capped, rows scale). Run `tvos-focus-reviewer` and `accessibility-reviewer` on the diff; fix what they confirm.
- [ ] **Step 5: Checkpoint.**

### Task 6: « Toutes les chaînes »

**Files:**
- Create: `Shared/Screens/LiveChannelListScreen.swift`
- Modify: `Resources/*/Localizable.strings`
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (append)

**Interfaces:**
- Produces: `struct LiveChannelListScreen: View { init(filter: LiveChannelListFilter = .all, starsEditable: Bool = true) }`; `enum LiveChannelListFilter: Equatable { case all, favourites; func apply(_ channels: [LiveChannel]) -> [LiveChannel] }`; `@MainActor @Observable final class LiveFavouriteToggle { func toggle(_ channel: LiveChannel, using appState: AppState, toasts: ToastCenter, loc: LocalizationManager) async; func isFavorite(_ channel: LiveChannel) -> Bool }` — optimistic flag, rolled back with `toasts.error` on failure, then `store.refresh` and `.cinemaxFavoritesChanged`.
- Row (proposal A): number (accent, monospaced), logo / initials, name, current programme + progress (`LivePlaybackPolicy.programmeTitle` — never past its end), star button (`star` / `star.fill`, accent, 44 pt, its own `accessibilityLabel` « Ajouter aux favoris » / « Retirer des favoris »). The row's play area is a `PlayLink`; the star is a SIBLING, never nested in it (`ZStack`/`HStack` siblings, like `AdminItemMenu`). `LazyVStack` of rows is fine here (no grid nested), destinations hoisted. Header: `loc.counted("liveTv.channelCount", n)` and the « Favoris » chip (`.isSelected` trait; it toggles between `.favourites` and `.all` whatever the opening filter — the Réglages entry of Task 9 opens on `.favourites`). Empty favourites → `EmptyStateView` (`liveTv.favourites.empty.*`). tvOS: rows `TVFilterRowButtonStyle`, star reachable as a second focusable at the row's trailing edge, `.tvPushedScreen()`.

- [ ] **Step 1: Write the failing tests** — `filterFavourites` (only starred, list order), `filterAll` (identity); `LiveFavouriteToggle` with a `MockAPIClient` whose `setFavorite` throws: the flag flips at once, comes back after the failure, one error toast; succeeding: flag stays, `store.refresh` called once.
- [ ] **Step 2: Run, expect failures.**
- [ ] **Step 3: Implement**, `xcodegen generate`. A `LazyVStack` of `PlayLink` rows is safe: the iOS `PlayLink` is a `NavigationLink` with an inline destination (`PlayLink.swift:234`), not a `navigationDestination`, and existing lazy rows already draw it (Home's, cited as evidence only); the trial screen's plain `VStack` was for « a handful of channels », not a constraint.
- [ ] **Step 4: Run iOS, build tvOS.**
- [ ] **Step 5: Look at it** with 2 and with 40 channels (bench M3U duplicated) on iPhone 100C3BBA and Apple TV; VoiceOver reads « Chaîne 12, Banc Direct, Journal » then the star.
- [ ] **Step 6: Checkpoint.**

### Task 7: « Programme de la chaîne »

**Files:**
- Create: `Shared/Screens/LiveChannelScheduleScreen.swift`
- Modify: `Resources/*/Localizable.strings`
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (append)

**Interfaces:**
- Produces: `struct LiveChannelScheduleScreen: View { let channel: LiveChannel }`; `enum LiveSchedule { enum Day: Equatable { case today, tomorrow }; enum State: Equatable { case onAir(progress: Double), later }; static func sections(_ programmes: [LiveProgramme], now: Date, calendar: Calendar) -> [(Day, [LiveProgramme])]; static func state(of: LiveProgramme, now: Date) -> State? }` (nil = ended, dropped).
- Reads `getChannelPrograms(channelId:userId:until: LiveTvCachePolicy.endOfTomorrow(now:calendar: .current))`. On-air row: « EN DIRECT » + progress, a `PlayLink` to the CHANNEL (with `buildAll` navigation). Later row: start time, title; tap → synopsis sheet (iOS `.sheet`, `.medium` / `.large`; tvOS full-screen cover with the ONE cover chrome — header title + accent `action.done` + `.focusSection()`, `onExitCommand`; the cover re-injects `AppState`, `LocalizationManager`, `ThemeManager`, `LiveTvStore` by hand, like every cover here): title, « Demain, 20:30 – 22:05 », overview, nothing else (no reminder, no recording). Empty → `EmptyStateView(liveTv.schedule.empty.*)`. `.tvPushedScreen()`; destinations hoisted; the list re-reads at `LiveTvRefresh.nextDelay` while visible.

- [ ] **Step 1: Write the failing tests**: programmes 20:00–20:30 (ended), 20:30–21:00 (on air at 20:45 → `.onAir(0.5)`), 23:30–00:30 (today: by START), tomorrow 08:00 → sections `[(today, [p2, p3]), (tomorrow, [p4])]`; a programme after `endOfTomorrow` is never requested (assert on the mock's received `until`).
- [ ] **Step 2: Run, expect failures.**
- [ ] **Step 3: Implement**, `xcodegen generate`.
- [ ] **Step 4: Run iOS, build tvOS.**
- [ ] **Step 5: Checkpoint.**

### Task 8: Favourites everywhere — context menu, player star, card playback

**Files:**
- Create: `Shared/Screens/LiveChannelContextMenu.swift` (a `ViewModifier`)
- Modify: `Shared/Screens/CardActionPresenter.swift` (`CardPlaybackRequest` :8 gains `liveChannels: LiveChannelProvider? = nil`, threaded to `VideoPlayerView` / `VideoPlayerCoordinator.play`, which already take it)
- Modify: `Shared/Screens/VideoPlayer/VLCStreamPresenter.swift` (`applyLiveMode` :6428, both iOS constraint sets — `makeRegularHUDConstraints` / `makeTabletopHUDConstraints` —, the tvOS info panel `buildInfoPanel`, `liveHeadingId` :895), `Shared/Screens/VideoPlayer/PlayerAccessibility.swift`
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (append)

**Interfaces:**
- Produces: `.liveChannelContextMenu(channel:navigation:provider:onSchedule:)` — « Regarder » (`CardActionPresenter` — a context menu cannot push a `PlayLink`), « Programme de la chaîne », « Ajouter / Retirer des favoris » (`LiveFavouriteToggle`). It reads every `@Observable` it needs on the MODIFIER and re-injects them into the menu (`MediaCardContextMenu.swift:199–205` pattern — a context menu drops the environment, P0 of PR #109). Applied to logo tiles, programme cards, hero (iOS) and list rows.
- Player: iOS `favouriteButton` (`star` / `star.fill`), present in BOTH constraint sets, shown only when `isLive` with a provider, label from `PlayerHUDAccessibility`; tvOS an info-panel row « Ajouter aux favoris » / « Retirer des favoris ». The write is `apiClient.setFavorite` (the presenter already holds `LibraryAPI` — no slice widening). **After it lands**: re-read the provider (cache dropped in Task 1), rebuild `episodeNavigator` / previous / next through `LiveChannelNavigation.build(for: liveHeadingId, in: fresh)` and `refreshEpisodeButtons()` — otherwise prev / next would zap in the OLD order while the panel shows the new one (ONE-order RULE). A failed write puts the glyph back and shows `showNotice`. No live rule changes.

- [ ] **Step 1: Write the failing test** `starRebuildsTheOrder`: channels [a, b, c] (none favourite), c starred → fresh list [c, a, b]; `LiveChannelNavigation.build(for: "a", in: fresh)` gives previous c, next b (asserts the rebuild input the presenter uses; the wiring is bench FAV-04).
- [ ] **Step 2: Implement the context menu and the `CardPlaybackRequest` field**; apply the menu to tiles, cards, hero, rows.
- [ ] **Step 3: Implement the player star** (both iOS constraint sets, tvOS info panel, VoiceOver labels, the navigator rebuild).
- [ ] **Step 4: Run iOS, build tvOS.**
- [ ] **Step 5: Look at it** on 100C3BBA landscape, the Duo in table mode (`debug.simulateTabletop` + `player.tabletopHUDLocked`), Apple TV; `tvos-focus-reviewer` on the presenter diff.
- [ ] **Step 6: Checkpoint.**

### Task 9: Réglages → « TV en direct », the admin door, the post-add note

**Files:**
- Create: `Shared/Screens/Settings/LiveTvSettingsScreen.swift`
- Modify: `Shared/Screens/Settings/SettingsScreen.swift` (`SettingsCategory` :14–47 gains `liveTV` after `.playback`, icon `antenna.radiowaves.left.and.right`; `visibleCases` :149 gains `showsLiveTV:`), `SettingsScreen+iOS.swift` (:99), `SettingsScreen+tvOS.swift` (:286), `SettingsNavCoordinator` if the tvOS sub-level needs it
- Modify: `Shared/Screens/Admin/LiveTv/AdminLiveTvScreen.swift` (`addedNote` :110–123), `AdminLiveTvViewModel.swift` (after `add` / `remove`: `store.refresh` now and once 30 s later, one task)
- Test: `Tests/CinemaxKitTests/MenuConfigStoreTests.swift` (`SettingsCategoryTests` :690–696, append), `LiveTvTabTests.swift`

**Interfaces:**
- Produces: `enum LiveTvSettingsVisibility { static func showsCategory(available: Bool, canManage: Bool, isTVOS: Bool) -> Bool  /* available || (canManage && !isTVOS) */; static func showsSourcesDoor(canManage: Bool, isTVOS: Bool) -> Bool }` (`canManage` = `AdminLiveTvViewModel.canManage(policy)`, `AdminLiveTvViewModel.swift:49`, read at the iOS call site).
- Page (no switch left — R3 and R5 removed both): row « Chaînes favorites » → `LiveChannelListScreen(filter: .favourites)` (iOS push / tvOS cover with cover chrome; its chip reaches every channel — the one route on a default iPhone menu), iOS row « Sources et guide » → `AdminLiveTvScreen()` (no `ProFeatureAccess`, no badge) when `showsSourcesDoor`; tvOS, for a manager, a read-only line `settings.liveTv.sources.tvNote`. An available-false manager sees only the door (Conflict C3). Menu editor not duplicated here.
- Post-add note: `admin.liveTv.add.note` becomes « … : %1$@ » where `%1$@` = `admin.liveTv.add.where.tab` (« l'onglet « TV » ») when `menuConfig.resolvedTabs` holds `livetv`, else `admin.liveTv.add.where.menu` (the custom-menu path — iPhone, or a customised iPad / Apple TV menu, R2). The format arguments change in all three tables (parity script).

- [ ] **Step 1: Write the failing tests**: `showsCategory(true, false, true)` true; `(false, true, false)` true; `(false, true, true)` false; `(false, false, false)` false; `showsSourcesDoor(true, true)` false. `visibleCases(…, showsLiveTV: true)` places `.liveTV` right after `.playback` on both platforms; `false` → absent; existing expectations updated.
- [ ] **Step 2: Run, expect failures.**
- [ ] **Step 3: Implement** the category, the page (a standalone pushed `View`; the tvOS favourites cover re-injects `AppState`, `LocalizationManager`, `ThemeManager`, `ToastCenter`, `LiveTvStore` by hand), the door, the note; strings; `xcodegen generate`.
- [ ] **Step 4: Run iOS then tvOS suites.**
- [ ] **Step 5: Look at it** at the largest Dynamic Type (`SettingsRowAdaptiveLayout`) and on tvOS (pill reachable, landing still opens on « Apparence » — TV-06).
- [ ] **Step 6: Checkpoint.**

### Task 10: Remove the Debug « Chaînes (essai) »

Only once bench TAB-01 / PAGE-01 (Task 12) has played a channel FROM THE TAB on iPhone (custom menu) and Apple TV.

**Files:**
- Delete: `Shared/Screens/Settings/LiveChannelsTrialScreen.swift`
- Modify: `SettingsScreen.swift` (:322 `showLiveChannelsTrial`, :629 cover, :637 sheet), `SettingsScreen+iOS.swift` (:658, :673–680), `SettingsScreen+tvOS.swift` (:795–799), `Resources/*/Localizable.strings` (`settings.debug.liveChannels*`), `docs/recette/live-tv.md` (OUV-01…03 now say « depuis l'onglet TV »)

- [ ] **Step 1: Delete** the file and its three entry points, `xcodegen generate`; `grep -rn 'LiveChannelsTrial\|settings.debug.liveChannels' Shared Resources Tests` → nothing.
- [ ] **Step 2: Run iOS then tvOS suites**, parity script.
- [ ] **Step 3: Checkpoint.**

### Task 11: Rules

**Files:**
- Modify: `docs/rules/live-tv.md` (new « The TV tab » section; strike the PR 2 deferrals :9, :37, :76; :110 — the capped profile's « above the age limit » wording on an inbound channel — stays, explicitly deferred: the tab hides Live TV from that profile, only « Lire sur… » still reaches the refusal), `Shared/Navigation/CLAUDE.md` (custom-menu section: capacity per idiom, the built-in `livetv` entry ensured disabled, availability input), `Shared/Screens/Settings/CLAUDE.md` (the `.liveTV` category; no new key), `Shared/Screens/Admin/CLAUDE.md` (last sentence of the « TV en direct » RULE :32 — the note now names the tab or the custom menu; the Réglages door), `Shared/Screens/CLAUDE.md` (new screens → `docs/rules/live-tv.md`; trial row gone), `Packages/CinemaxKit/CLAUDE.md` (Live TV slice: the two reads, `LiveTvCachePolicy`, `setFavorite` drops `livetv-channels-`), root `CLAUDE.md` (project tree only)

- [ ] **Step 1: Write the RULEs**, one line each with its test: visibility = policy + channels, hidden until this session confirms (nothing stored, R1), a failed re-check keeps a confirmed yes, capped (app OR server, `isAgeCapped`) hidden; « TV » never switches itself on in a customised menu (R2); no Live TV surface on Home (R3, owner 29/11 — in `live-tv.md`, the area it governs); the hero is the first channel of the ONE order (R5); an empty channel list is never cached; the bar's capacity is the idiom's, never the size class; a hidden `livetv` entry counts for nothing; programme caches never outlive an end; rows built on the device from flags, never server filters; one channel order on the page too; a favourite write drops `livetv-channels-` and the player rebuilds its navigator after a star.
- [ ] **Step 2: `ls -l CLAUDE.md`** < 45 KB.
- [ ] **Step 3: Checkpoint.**

### Task 12: Acceptance on the bench

Cases extend the test book `docs/recette/live-tv.md` (new section « 10. Onglet TV », IDs TAB / PAGE / LST / SCH / FAV / SET). Preparation: restart `jf-bench`; `~/jf-bench/livehls/start.sh`; the M3U gains `tvg-logo` on one channel of two (logos were never seen on screen, PAN-06) and is duplicated to 40 channels for LST-02; the XMLTV guide has 30-min slots with `<category>` values from Task 1's probe (one Movie, one Sports, one Kids, one News, one uncategorised); « no guide » = remove the listing provider, or a second account on a server whose guide is empty. Every case on iPhone 100C3BBA, iPad B5858AA8, Apple TV F4886AAA unless stated.

- [ ] **TAB-01** iPad + Apple TV, default menu: « TV » 4th of 6, after « Séries »; opens the page; a channel plays from it. iPhone: 5 tabs, no « TV »; Réglages → Interface → Menu principal → custom (content type, then library): « TV » offered, off by default; switched on → a tab. iPad + Apple TV with a custom menu and a free slot: « TV » offered, stays off (R2).
- [ ] **TAB-02** iPhone custom menu with 5 enabled: enabling « TV » is refused with the cap toast.
- [ ] **TAB-03** A server without Live TV (`jf12-spike` before its tuner, or the tuner removed): no tab, no menu-editor row, no Réglages entry, even though `/LiveTv/Info` says `IsEnabled`.
- [ ] **TAB-04** Account with `EnableLiveTvAccess` off (Admin → Users): nothing; on → everything after a foreground.
- [ ] **TAB-05** Device age cap 12+ (Privacy): tab, editor row, entry disappear at once (`onAgeCapChanged`); lifted → back. Server cap: a max parental rating set on the account (Admin → Users) → nothing after a foreground; cleared → back (R4).
- [ ] **TAB-06** Server unreachable at launch (relay stopped): hidden, also on a device that showed « TV » in the previous run (nothing stored, R1); relay back + foreground → shown.
- [ ] **TAB-07** iPad Split View at its narrowest (compact width) while the tab appears (admin adds the source from the iPhone): no crash, no jump to the first tab; note whether the « More » overflow shows.
- [ ] **TAB-08** Apple TV: availability flips while focus is in a Home row (any focused row of the first tab — tvOS focus, not Live TV on Home), then with the menu editor open (Réglages → Interface → Menu): focus stays where it was; the bar catches up when the editor closes.
- [ ] **TAB-09** Cold launch timing: how long until « TV » appears on iPad and Apple TV, and whether focus moved — kept as input for the owner, R1 being « for now ».
- [ ] **PAGE-01** Hero: no favourite → the first channel of the list; after starring « Banc Ciné » → it (favourites first); watching another channel does not change it (R5). « Regarder » plays the hero's channel; zapping goes in the ONE order.
- [ ] **PAGE-02** « Vos chaînes » absent without favourites; present after a star. « En ce moment » one card per airing channel with logo and progress; category rows only for the flags present (no « Jeunesse » row when no kids programme).
- [ ] **PAGE-03** No guide: hero and cards show channel names, no bar, no category rows; « Toutes les chaînes » reachable.
- [ ] **PAGE-04** Logos: the logo channel shows it (tile, card badge, hero, list, player panel); the other its initials.
- [ ] **PAGE-05** Stay on the page across a slot change (30 min): within a minute of the end the programme, progress and rows move; a title is never shown past its end.
- [ ] **PAGE-06** Light mode, dark mode, every Dynamic Type size up to AX5 (iPhone): no truncated button label (« Programme » short form), hero title capped, rows readable; VoiceOver: hero, cards, « EN DIRECT ».
- [ ] **PAGE-07** tvOS focus: arriving on the tab lands on « Regarder »; Down reaches every row; Up from the first row reaches the hero then the tab bar; « Toutes les chaînes » reachable; Menu on the tab root → Accueil (the bar's first tab, `TVBackCoordinator`), on Accueil → minimise.
- [ ] **LST-01** « Toutes les chaînes »: number, logo, name, programme, progress; « Favoris » filter; empty favourites state. Menu pops it (tvOS).
- [ ] **LST-02** 40 channels: scroll smooth, a row's play → its channel with the right previous / next (no O(n²) build: open time of the list measured in the log).
- [ ] **SCH-01** « Programme de la chaîne » from hero, context menu, list: today then tomorrow, ends tomorrow night; on-air row plays; a later row shows its synopsis only; Menu closes the synopsis cover then the page (tvOS).
- [ ] **FAV-01** Star from the list, the context menu (iOS long-press, tvOS long select) and the player: Jellyfin web shows the channel as favourite (follows the account); the channel moves first in the list, the panel and the zap order.
- [ ] **FAV-02** Star then reopen « Toutes les chaînes » within 60 s: the new star and order (cache dropped by name).
- [ ] **FAV-03** « Favoris » of Home / Réglages → Compte never lists a channel (kept: a leak would put Live TV on Home, R3).
- [ ] **FAV-04** Star a channel MID-PLAYBACK, then zap previous / next: the zap follows the panel's new order.
- [ ] **SET-01** Réglages → « TV en direct » after « Lecture » on both platforms; « Chaînes favorites » opens the list with stars, its chip off lists every channel and a row plays (the default-iPhone route).
- [ ] **SET-02** Admin with « Gérer la TV en direct » on iPhone / iPad: « Sources et guide » opens the sources page, with « Palier simulé » on free (no Pro sheet). Apple TV: the explanatory line only.
- [ ] **SET-03** After adding a source: the note names the tab on iPad (default menu), the custom menu on iPhone; the channels appear without a relaunch (within the 30 s re-check).
- [ ] **SET-04** Free admin, server with NO channel: Réglages → « TV en direct » shows only « Sources et guide »; adding the first source from there makes the tab appear (iPad / Apple TV default menu) and the editor row (iPhone).
- [ ] **J12-01** On `jf12-spike`: TAB-01, PAGE-01…03, SCH-01, FAV-01 again.
- [ ] **Full suites** iOS then tvOS, both schemes in Release, SwiftLint `--strict` with the baseline, `scripts/check-localization-parity.py`. Report what was not verified: a real device, a real tuner (HDHomeRun), a real XMLTV provider, VoiceOver on a device, a guide of several days.

---

## Strings (FR is exact; EN / DE natural, German « du »)

| Key | FR | EN | DE |
|---|---|---|---|
| `tab.liveTV` | TV | TV | TV |
| `liveTv.watch` | Regarder | Watch | Ansehen |
| `liveTv.schedule` / `.short` | Programme de la chaîne / Programme | Channel schedule / Schedule | Senderprogramm / Programm |
| `liveTv.allChannels` | Toutes les chaînes | All channels | Alle Sender |
| `liveTv.yourChannels` | Vos chaînes | Your channels | Deine Sender |
| `liveTv.onNow` | En ce moment | On now | Läuft gerade |
| `liveTv.category.movies` / `.sports` / `.kids` / `.news` | Films en ce moment / Sport en ce moment / Jeunesse en ce moment / Info en ce moment | Movies on now / Sport on now / Kids on now / News on now | Filme gerade / Sport gerade / Kinder gerade / Nachrichten gerade |
| `liveTv.timeRange` | %1$@ – %2$@ | %1$@ – %2$@ | %1$@–%2$@ |
| `liveTv.card.a11y` | %1$@, %2$@, en direct | %1$@, %2$@, live | %1$@, %2$@, live |
| `liveTv.hero.a11y` | TV en direct, %1$@ | Live TV, %1$@ | Live-TV, %1$@ |
| `liveTv.channelCount` / `.one` | %d chaînes / %d chaîne | %d channels / %d channel | %d Sender / %d Sender |
| `liveTv.filter.favourites` | Favoris | Favorites | Favoriten |
| `liveTv.favourites.empty.title` | Aucune chaîne favorite | No favorite channels | Keine Lieblingssender |
| `liveTv.favourites.empty.subtitle` | Ajoutez une chaîne aux favoris avec son étoile. | Star a channel to find it here. | Markiere einen Sender mit dem Stern, um ihn hier zu finden. |
| `liveTv.favourite.failed` | Impossible de modifier les favoris | Couldn't update favorites | Favoriten konnten nicht geändert werden |
| (reused) | `detail.favorite.add` / `.remove`, `player.live.badge`, `player.live.badge.a11y`, `player.live.programme.a11y`, `player.live.channels.row.a11y`, `error.generic`, `action.retry`, `action.done` | | |
| `liveTv.schedule.today` / `.tomorrow` | Aujourd'hui / Demain | Today / Tomorrow | Heute / Morgen |
| `liveTv.schedule.empty.title` | Pas de programme | No schedule | Kein Programm |
| `liveTv.schedule.empty.subtitle` | Le guide n'annonce rien sur cette chaîne d'ici demain soir. | The guide lists nothing on this channel until tomorrow night. | Der Programmführer zeigt für diesen Sender bis morgen Abend nichts an. |
| `liveTv.schedule.later.a11y` | %1$@, à %2$@ | %1$@, at %2$@ | %1$@, um %2$@ |
| `settings.liveTv` | TV en direct | Live TV | Live-TV |
| `settings.liveTv.favourites` | Chaînes favorites | Favorite channels | Lieblingssender |
| `settings.liveTv.sources` | Sources et guide | Sources and guide | Quellen und Programmführer |
| `settings.liveTv.sources.tvNote` | Les sources et le guide se règlent dans JellyGlass sur iPhone ou iPad, ou dans l'interface web de Jellyfin. | Sources and the guide are set up in JellyGlass on iPhone or iPad, or in Jellyfin's web interface. | Quellen und Programmführer richtest du in JellyGlass auf iPhone oder iPad ein, oder in der Weboberfläche von Jellyfin. |
| `admin.liveTv.add.note` (args change) | Les chaînes apparaîtront dès que le serveur aura lu la liste (cela peut prendre un moment), dans %1$@. | Channels will appear once the server has read the list (this can take a moment), in %1$@. | Die Sender erscheinen, sobald der Server die Liste gelesen hat (das kann etwas dauern), unter %1$@. |
| `admin.liveTv.add.where.tab` / `.menu` | l'onglet « TV » / le menu personnalisé (Réglages → Interface → Menu principal) | the “TV” tab / the custom menu (Settings → Interface → Main Menu) | dem Tab „TV“ / dem eigenen Menü (Einstellungen → Oberfläche → Hauptmenü) |
| `player.live.favourite.add` / `.remove` (VoiceOver) | Ajouter la chaîne aux favoris / Retirer la chaîne des favoris | Add channel to favorites / Remove channel from favorites | Sender zu Favoriten hinzufügen / Sender aus Favoriten entfernen |

`liveTv.channelCount` joins `PluralRuleTests`. Keys removed in Task 10: `settings.debug.liveChannels`, `.empty.title`, `.empty.subtitle`.

## Conflicts found (spec ↔ code), with the proposed ruling

- **C1 — « the cap becomes 6 » has nothing to raise in default mode.** `.default` is the hard-coded `defaultResolved` (`MenuConfig.swift:746`) with no cap; `maxEnabledTabs` (:163) only drives toggles, defaults and the library merge. *Ruling:* a per-idiom `capacity` (6 iPad / Apple TV, 5 iPhone) used both by `defaultIDs` and by the custom-mode cap. Idiom, NOT size class: a size-class capacity would add / remove a tab on every Split View resize — the very live 5 ↔ 6 mutation the cap RULE guards against. Accepted cost: a compact-width iPad shows « More » with six tabs (the same tolerated static overflow as a >5 library menu); bench TAB-07 checks the live flip.
- **C2 — « unknown = hidden » makes « TV » pop into the bar at EVERY cold start** (a live mutation on iPad, a bar rebuild under focus on tvOS) a second or so after launch, and read literally on every foreground it would pull the tab from under the user on one flaky request (a live 6 → 5 → 6). *Ruling:* the session's FIRST answer follows the spec (unknown ⇒ hidden); a failed RE-check keeps a yes confirmed this session (in memory); a definite no hides at once (Task 2). The seeding proposal (a stored last answer) is **dropped by the owner (R1, « for now »)**; the pop-in is measured (TAB-09) for a later decision.
- **C3 — a free admin on an unconfigured server cannot reach « Sources et guide ».** Spec lines 90 and 101 hide Réglages → « TV en direct » without Live TV, line 96 puts the door inside it, Administration is Pro-gated. *Ruling:* the category also shows to a manager on iPhone / iPad (`LiveTvSettingsVisibility`), holding only the door until channels exist.
- **C4 — the favourite is specified on `LiveTvAPI`; it already exists on `LibraryAPI`** (`setFavorite`, `APIClientProtocol.swift:322`, `+Library.swift:830`), and the player holds `LibraryAPI` but not `LiveTvAPI` (widening a leaf controller's slice is refused by the diagnostics RULE). *Ruling:* no new member; `setFavorite` also drops `livetv-channels-` by name. Same for « recommended programmes » and « info » in the slice list: not needed by this PR (one airing request; visibility not from `Info`) — left to PR 3 if its status line needs `Info`.
- **C5 — the player's navigator is fixed at open** (`VLCStreamPresenter.swift:95`, :987), while a star reorders the list favourites first. *Ruling:* the star rebuilds the navigator after the write (Task 8), so zap and panel keep ONE order.
- **C6 — tvOS « Toutes les chaînes » « in the header»**: a top-trailing button competes with « Regarder » for the screen-open focus (top-leading pick RULE). *Ruling:* a third hero button on tvOS; header toolbar item on iOS.
- **C7 — OVERTURNED by the owner (R3, 2026-11-29).** Was: the Home row « À l'antenne » on every device. Now: no Home row anywhere.
- **C8 — « En ce moment » with a MIXED guide** (some channels without programmes): spec says « one per channel airing a programme ». *Ruling:* kept; the others are in « Toutes les chaînes ». Without any guide, one card per channel (spec's no-guide variant).
- **C9 — the brief says « commit » per step; PR 1's plan and the owner say Checkpoint.** *Ruling:* Checkpoint. **C10 — the bench is `127.0.0.1:8096`, the simulators reach it through the relay 8097** (memory `reference_bench_sims_relay_8097`): both kept, as stated in Global Constraints.

## Open point for the owner (not a feature of this plan)

**iPhone discoverability with a default menu is now weak.** With the Home row gone (R3), an iPhone user reaches Live TV only (a) by switching the menu to custom (Réglages → Interface → Menu principal), enabling « TV » — off by default — and, with five tabs already on, disabling another first (TAB-02); or (b) through Réglages → « TV en direct » → « Chaînes favorites », whose « Favoris » chip must be turned off to list every channel. Nothing on a default iPhone says Live TV exists. Same on a customised iPad / Apple TV menu (R2). The five earlier questions are all answered (R1–R5).
