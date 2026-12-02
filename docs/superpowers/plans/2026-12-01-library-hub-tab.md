# « Bibliothèque » hub tab — Implementation Plan

> **Superseded on 2026-12-01 on two points (owner's decisions after the plan; the code and the rules files are authoritative):**
> - **The second-tap popover was built, then removed by the owner** (it duplicated the title menu): the rubrique changes through the title menu « Films ⌄ » and the iPad sidebar long press. Lines concerned: the Architecture paragraph (« a popover on the tab's second tap »), Task 4's title and its popover steps, the Planner's calls on the second tap.
> - **tvOS Menu button: the rule for EVERY tab replaces « Menu from the pill row goes to Accueil »** (Global Constraints): content → pill row → tab bar on the current tab → suspend; never Accueil (Task 4b, `Shared/Navigation/CLAUDE.md`).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An opt-in « Bibliothèque » tab that replaces Films and Séries in the bar and also opens Collections and Playlists, so « TV » can get a slot on iPhone and iPad without a sixth tab; a « TV » tab the user asked for that stays when the server has no Live TV (« Configurer » / « Retirer du menu »); the Live TV sources page on Apple TV; and, last, two « Quoi de neuf » offers.

**Architecture:** The menu model (`MenuConfigStore` / `MenuProfile` / `MenuTabPolicy`, `Shared/Navigation/MenuConfig.swift`) gains two per-account flags (`libraryHub`, later `liveTvInBar`), the open rubrique, a built-in `library` entry and a « hidden entries » notion that every count, cap, move and resolution goes through — all pure and tested first. A new `LibraryHubScreen` (a plain view inside the tab's own `NavigationStack`) mounts ONE rubrique at a time, reusing `MediaLibraryScreen` and `LibraryFolderBrowseScreen` with view models kept by a `LibraryHubCoordinator` that `MainTabView` holds above the `TabView`. iOS switches rubrique through the title menu and a popover on the tab's second tap; tvOS through a pill row hoisted out of the rubrique so it keeps one identity in every state. `LiveTvStore` learns to tell « unknown » from « absent » from « capped ».

**Tech Stack:** Swift 6 (strict concurrency), SwiftUI (iOS 26+ / tvOS 26+ `Tab(value:)`, `toolbarTitleMenu`, `popover`), CinemaxKit (jellyfin-sdk-swift 3.2.0), swift-testing, xcodegen (pinned).

**Spec:** `docs/superpowers/specs/2026-12-01-library-hub-tab-design.md` (validated 2026-12-01; points 1–7 of its § 11 are rulings). It is the authority; where it says « [proposition] », the owner validated it. Code state: branch `claude/library-hub-tab` on `0fc241cc` (code = `61568f2e`). Line numbers below are that state; locate by symbol once a task has moved them.

## Owner's answers (2026-12-01) — these override the task text below

1. **Apple TV pill row: pinned, with a new Menu-button rule for EVERY tvOS tab (Accueil included).** The row (pills, count, sort, « Filtres ») stays on screen while the page scrolls; navigation inside the page is unchanged. Menu button: a pushed screen / in-place sub-page closes first (unchanged); from the content of a page WITH rubriques → focus goes to the pill row, on the open rubrique; from the pill row, or from the content of a page WITHOUT rubriques → focus goes UP INTO THE TAB BAR on the current tab; from the tab bar → the app suspends. Menu never switches to the Accueil tab any more (today: `TVBackPolicy` `.switchTab(home)` off Accueil, `.suspend` on it). This REPLACES ruling 5. It is a NEW task, « Task 4b — tvOS Menu routing », inserted before Task 5 and gated on a spike proving that focus can be put on the current tab of the bar while the app owns `.onExitCommand` (a memory note says a `nil` handler suspends the app outright). Task 5 consumes its result.
2. **« TV » offered without Live TV on the server: administrators only.** While the server has no Live TV, the « Quoi de neuf » TV offer and the « Afficher l'onglet TV » row are shown only to an administrator (`canManage`); with Live TV available they are shown to everyone (never to an age-capped profile). Applies to Tasks 7, 8, 11.

## Global Constraints

- **The code keeps `Cinemax`** (modules, bundle ids, schemes); user-facing name JellyGlass. No push, no PR, no merge anywhere in this plan. Commit only the paths a task names — `.dd/` is not git-ignored, never `git add -A` / `git add .`; add `Cinemax.xcodeproj/project.pbxproj` only in a task that ran `xcodegen generate`.
- Commit messages end with the line `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Rubriques: Films, Séries, Collections, Playlists — always these four, in this order (spec § 6); an empty one shows its existing empty state.
- Bar capacity is the PLATFORM's (`MenuTabPolicy.capacity(isTV:)`: 6 tvOS, 5 iPhone + iPad, R6). No sixth tab on iPhone / iPad, ever; toggling the hub never crosses 5 ↔ 6 live (spec § 5).
- Old profiles carry none of the new fields and must read as « hub off, TV not asked for » — no existing menu changes (spec § 5).
- `@Observable` stores: no `didSet`; every input-changing mutator ends with `persistActiveProfile()` + `recomputeResolvedTabs()` (Navigation RULE).
- tvOS Menu button: ONE owner (`MainTabView.onExitCommand`); a rubrique change is not a navigation level — Menu from the page content returns focus to the pill row, Menu from the pill row goes to Accueil (owner, 2026-12-01; see « Owner's answers »). `LibraryFolderBrowseScreen` is a tab root inside the hub: never `.tvPushedScreen()` there.
- No nested `NavigationStack` (Settings RULE); no `LazyVStack` around a `LazyVGrid`/`LazyHStack` (root RULE); `navigationDestination` never inside a lazy container.
- `AppNavigation.body` is at the type checker's limit: a new root link is a modifier, a handler body a method. A lot that touches `AppNavigation.swift` ends with a **Release** build of both schemes.
- Strings: `loc.localized` only, FR / EN / DE parity (`python3 scripts/check-localization-parity.py`), French « vous », German « du »; every new key is in the table at the end. « Bibliothèque » keeps both meanings (ruling 6).
- Design system: no borders; anything on `accentContainer` takes `onAccentContainer`; tvOS focus levels from `CinemaTVFocus` only (chip level for pills); `CinemaScale.pt` / `CinemaFont.*`, no bare font literals; no `.buttonStyle(.glass)` on toolbar items; `CinemaButton` styles `.accent` / `.ghost` only.
- Tests: swift-testing, compiled by BOTH bundles (`CinemaxTests`, `CinemaxTVTests`; iOS-only types under `#if os(iOS)`); new suites APPENDED to the files named in each task (no new test file); stores built on `UserDefaults.isolatedForTesting()`; never a sleep (`eventually`, `TestLatch`, awaited tasks). A new Swift file under `Shared/` → `xcodegen generate` in that task.
- Simulators ALLOWED: iPhone `100C3BBA-9C66-4671-85E5-31E6C7DDBE27`, iPad `B5858AA8-2DEA-4D27-AE0D-C327C5F5234A`, iPhone Duo `29BF9705-0E75-43E4-8433-C18666916ABF`, Apple TV `F4886AAA-D6B7-4BB1-8DED-9A495DB53E52` (UI checks), Apple TV `652A0C9E-3162-4978-AEE1-2B2E48205B61` (tests only). Signed in to the local bench: never sign out, never uninstall, never erase, never start playback, never edit server users / policies / sources. Note the menu as found before a check and put it back after.

## Commands (used by every task)

- **iOS tests** — `cd /Users/braillard/projets/perso/jellyfin/Cinemax-lib-hub && mkdir -p ./.dd && set -o pipefail && xcodebuild test -project Cinemax.xcodeproj -scheme Cinemax -destination 'platform=iOS Simulator,id=100C3BBA-9C66-4671-85E5-31E6C7DDBE27' -derivedDataPath ./.dd -skipPackagePluginValidation 2>&1 | tee ./.dd/test-ios.log | grep -E '✔ Test run with|✘|\*\* TEST (SUCCEEDED|FAILED) \*\*'` — passes on `✔ Test run with N tests` (N > 0), no `✘`, `** TEST SUCCEEDED **`; then `grep -c 'Suite "<suite of the task>"' ./.dd/test-ios.log` > 0. Never `-only-testing` (it silently runs 0 swift-testing tests).
- **tvOS tests** — resolve the id once (`xcrun simctl list devices | grep 652A0C9E`), then the same command with `-scheme CinemaxTV -destination 'platform=tvOS Simulator,id=652A0C9E-3162-4978-AEE1-2B2E48205B61'`, log `./.dd/test-tvos.log`. Never in parallel with the iOS run (shared `./.dd`).
- **Release builds** — `set -o pipefail && xcodebuild build -project Cinemax.xcodeproj -scheme Cinemax -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath ./.dd -skipPackagePluginValidation 2>&1 | tail -3`, then the same with `-scheme CinemaxTV -destination 'generic/platform=tvOS Simulator'`; each must print `** BUILD SUCCEEDED **`.
- **Parity** — `python3 scripts/check-localization-parity.py` exits 0.
- **Project** — `xcodegen generate` (pinned version) after adding a Swift file.
- **Look** — install the Debug build from `./.dd` on the named simulator(s) (`xcrun simctl install <udid> <app>`; launch with `xcrun simctl launch <udid> com.cinemax.ios` / `com.cinemax.tvos`, plus launch arguments when a step gives some) and drive them with the session's simulator tools; screenshots with `xcrun simctl io <udid> screenshot <file>`. Always name the device: the tools default to the attached one.

## Review Focus

1. **An old saved menu** (`menu.profiles` written before this feature, one JSON blob for EVERY account): a field that does not decode loses every account's menu at once (`load` is `try?`). Expected: it decodes and resolves to exactly the same tabs. → Task 1 `oldProfileJSONDecodes`, `oldProfileLoadKeepsEveryEnabledEntry`.
2. **The load-time cap counting entries the user cannot see** — the ensured `library` entry while the hub is off, or Films / Séries while it is on — and switching a real tab off. Expected: hidden entries are neither counted nor trimmed. → Task 1 `oldProfileLoadKeepsEveryEnabledEntry`, `capIgnoresHiddenHubEntries`.
3. **Hub switched on or off while the bar is on screen**, from any reachable arrangement, with « TV » asked for or not. Expected: never more tabs than the platform's capacity; on iPhone / iPad never a 6th. → Task 1 `hubToggleNeverExceedsCapacity`, extended in Task 7.
4. **A rubrique not on screen when the catalogue, an item's watched state or a playlist changes, or the account changes under kept view models.** Expected: the rubrique is fresh when reopened, and never shows the previous account's library. → Task 3 `pendingRefreshSubsumes`, `coordinatorRoutesRefreshToHiddenRubriques`, `coordinatorDropsModelsOnProfileChange`, `folderReloadsWhenStale`.
5. **A requested « TV » while Live TV is not known yet** (launch, a failed read, offline) **or the profile is age-capped.** Expected: never the « Retirer du menu » state on an unknown; a capped profile never sees « TV » (R4). → Task 7 `statusTellsUnknownFromAbsent`, `requestedTvStaysButNotForACappedProfile`.

---

## Lot 1 — Model, resolution, setting

### Task 1: Hub flag, `library` entry and hidden-entry resolution (pure + store)

**Files:**
- Modify: `Shared/Navigation/MenuConfig.swift` (`MenuEntry` :47, `MenuProfile` :91, `ResolvedTab.Destination` :115, `MenuTabPolicy` :149, `MenuConfigStore` :237 — init :338, `applyCap` :362, `editableEntries` :406, `activate` :448, `legacyProfileSeed` :504, `toggleInternal` :574, `move`/`movedVisible`/`moveBy` :602–646, persistence :654–691, `reset` :696, `shownEntries`/`resolveContentType`/`builtinTab` :924–966, `load`/`persist` :1005)
- Create: `Shared/Navigation/LibraryHub.swift` (then **Project**)
- Test: `Tests/CinemaxKitTests/MenuConfigStoreTests.swift` (append a top-level `@MainActor @Suite("Menu with library hub")`)

**Interfaces:**
- Produces:
  ```swift
  extension MenuEntry { static let libraryHubID = "library" }      // NOT `libraryID` — clashes with `libraryID(viewId:)`
  ResolvedTab.Destination.libraryHub                                // tab: id "library", icon "books.vertical.fill", titleKey "tab.library"
  struct MenuProfile { …; var libraryHub = false; var libraryHubRubrique: LibraryRubrique? = nil }   // init(from:) in an extension, decodeIfPresent
  enum MenuTabPolicy {
      static func defaultIDs(liveTvAvailable: Bool, capacity: Int, libraryHub: Bool = false) -> [String]
      static func placeLibraryHubEntry(_ entries: [MenuEntry]) -> [MenuEntry]
      static func ensureLibraryHubEntry(_ entries: [MenuEntry], hubOn: Bool) -> [MenuEntry]   // missing → placed (hub on) or inserted DISABLED at that place (hub off)
      static func hiddenEntryIDs(in entries: [MenuEntry], kind: MenuConfigStore.CustomKind,
                                 libraryHub: Bool, liveTvAvailable: Bool) -> Set<String>
      static func enabledCount(_ entries: [MenuEntry], hidden: Set<String>) -> Int   // old (_:liveTvAvailable:) forwards here
      static func moveVisible(_ entries: [MenuEntry], hidden: Set<String>, fromOffsets: IndexSet, toOffset: Int) -> [MenuEntry]
      static func swapVisible(_ entries: [MenuEntry], hidden: Set<String>, id: String, delta: Int) -> [MenuEntry]?
  }
  final class MenuConfigStore {
      init(capacity: Int = …, defaults: UserDefaults = .standard)
      private(set) var libraryHub: Bool
      private(set) var libraryHubRubrique: LibraryRubrique?
      var libraryHubApplies: Bool                  // false only in .custom + .library
      func setLibraryHub(_ on: Bool)
      func setLibraryHubRubrique(_ rubrique: LibraryRubrique)
  }
  // LibraryHub.swift
  enum LibraryRubrique: String, Codable, CaseIterable, Identifiable, Sendable {
      case movies, series, collections, playlists
      var titleKey: String   // tab.movies / tab.tvShows / library.collections / library.playlists
      var icon: String       // film / tv.fill / rectangle.stack.fill / music.note.list
      static var offered: [LibraryRubrique]   // [.movies, .series, .playlists] until Task 6
  }
  enum LibraryHubPolicy { nonisolated static func opened(remembered: LibraryRubrique?, offered: [LibraryRubrique] = LibraryRubrique.offered) -> LibraryRubrique }
  ```

- [ ] **Step 1: Write the failing tests** (store tests build `MenuConfigStore(capacity:defaults: .isolatedForTesting())` and `activate(serverId:knownServerIds:)`; seed profiles by writing JSON into that same `defaults` under `SettingsKey.menuProfiles`):
  - `oldProfileJSONDecodes` — a literal pre-feature JSON (`{"s1":{"mode":"custom","customKind":"contentType","contentTypeEntries":[{"id":"home","enabled":true},…],"libraryEntries":[],"availableViews":[]}}`) decodes as `[String: MenuProfile]`; `libraryHub == false`, `libraryHubRubrique == nil`.
  - `defaultBarWithHub` — `defaultIDs(liveTvAvailable: false, capacity: 5, libraryHub: true) == [home, library, search, settings]`; same with `liveTvAvailable: true, capacity: 5` (no « TV » by itself on iPhone / iPad); `(true, 6, true) == [home, library, livetv, search, settings]`; hub off: unchanged canonical / canonical + « TV » after Séries on 6.
  - `placeLibraryHubEntry` — `[home, movies(off), series(on), search, settings]` → `library` at index 1, enabled; both off → enabled false; no Films/Séries → before Search; an existing `library` is moved, never duplicated; `[]` stays `[]`. `ensureLibraryHubEntry` leaves a present one where it is; a missing one is inserted DISABLED when `hubOn == false`.
  - `libraryEntryOffWhileHubOff` — hub on then off → the stored `library` entry is disabled (a build without this feature counts unknown enabled ids in its load-time cap and would switch Search off — read in `applyCap` at `61568f2e`, not run).
  - `hiddenEntryIDs` — contentType, hub on → contains movies + series, not library; hub off → library only; « TV » added when unavailable (today's rule, Task 7 changes it); `.library` kind → no hub id ever.
  - `moveAndSwapAroundHiddenEntries` — `[home, movies, series, library, search, settings]`, hidden {movies, series}: `moveVisible(from: [3], to: 0)` → `[settings, home, movies, series, library, search]` (each hidden entry rides in front of the next visible one); `swapVisible(id: library, delta: -1)` → visible order `[library, home, search, settings]`, hidden entries at their indices. The existing `reorderAroundHiddenTV` must still pass unchanged.
  - `hubOnDefaultMode` — capacity 5: `setLibraryHub(true)` → `resolvedTabs.map(\.id) == ["home","library","search","settings"]`, the `library` tab's destination `.libraryHub`, icon and title key as above; persisted profile has `libraryHub == true`; off → canonical five.
  - `hubInContentTypeMode` — custom contentType, Séries switched off, hub on → `editableEntries` ids `[home, library, search, settings]`, `library` enabled; hub off → `[home, movies, series, search, settings]` with Séries still off.
  - `hubIgnoredInLibraryMode` — custom + library: hub on changes no tab; `libraryHubApplies == false`.
  - `oldProfileLoadKeepsEveryEnabledEntry` — seeded custom contentType profile with the five enabled (no `library`): after `activate`, the five are still enabled, `library` exists, `resolvedTabs` is the canonical five.
  - `capIgnoresHiddenHubEntries` — hub on, Films + Séries enabled underneath, `library` + home + search + settings enabled: enabling « TV » (available, capacity 5) is accepted — hidden Films/Séries count for nothing.
  - `hubToggleNeverExceedsCapacity` — for capacity 5 and 6, every on/off combination of home, movies, series, search, livetv (settings on) that the cap allows, Live TV available and not: hub on → off → on, after each step `resolvedTabs.count <= capacity`; on capacity 5 never 6.
  - `rubriqueRememberedPerAccount` — `activate(accountKey: "s|a", …)`, `setLibraryHubRubrique(.series)`; account `s|b` → `nil`; back to `s|a` → `.series`; setting it publishes no `resolvedTabs` change (`withObservationTracking`).
  - `resetClearsHub` — hub on, `reset()` → `libraryHub == false`, canonical tabs.
  - `openedRubrique` — `opened(remembered: nil) == .movies`, `(.series) == .series`, `(.collections)` with `offered == [.movies, .series, .playlists]` → `.movies`; `LibraryRubrique.offered == [.movies, .series, .playlists]`.
- [ ] **Step 2: Run iOS tests** — expect a build failure on the missing symbols.
- [ ] **Step 3: Implement.** `defaults` replaces every `UserDefaults.standard` in the store (`load`/`persist`/`legacyProfileSeed`/`persistLegacyFallback` become instance-level or take it). `MenuProfile.init(from:)` with `decodeIfPresent` for the two new keys; the legacy no-profile fallback does not carry them (unreachable on the healthy path). Auto-« TV » in `defaultIDs` keys on a 6-slot platform (`capacity > MenuTabPolicy.otherEntriesCap(capacity:)`), no longer on « a slot is free ». `library` is ensured in `contentTypeEntries` only (init, `activate`, `reset` — never in library lists) through `ensureLibraryHubEntry`; `setLibraryHub(true)` re-places it with `placeLibraryHubEntry` (spec § 5: where the first of Films/Séries was, enabled if either was); switching off disables the `library` entry only — Films and Séries are untouched. Every count, cap, move and resolution of a custom list works on the visible list: `applyCap(to:hidden:)` neither counts nor trims hidden entries (as it already skips « TV »), `toggleInternal` counts with `enabledCount(_:hidden:)` (`enableLimit` is unchanged until Task 7), `move`/`moveBy` call `moveVisible`/`swapVisible`, `resolveContentType` drops hidden entries before `shownEntries`. `setLibraryHubRubrique` persists without recomputing tabs. `reset()` clears `libraryHub`. Update the doc comments of `recomputeResolvedTabs` (mutator list) and `MenuProfile` (per account).
- [ ] **Step 4: Run iOS tests, then tvOS tests** — both green; `Suite "Menu with library hub"` present in both logs; every pre-existing `MenuConfigStore` / `Menu with Live TV` test unchanged and green.
- [ ] **Step 5: Commit** — `git add Shared/Navigation/MenuConfig.swift Shared/Navigation/LibraryHub.swift Tests/CinemaxKitTests/MenuConfigStoreTests.swift Cinemax.xcodeproj/project.pbxproj`; message `Library hub, lot 1: hub flag, library entry, hidden-entry resolution` + trailer.

### Task 2: The setting, the editor row and the hub tab's first screen

**Files:**
- Modify: `Shared/Screens/Settings/MenuSettingsScreen.swift` (`entryLabel`/`entryIcon` :36–72 — a `libraryHubID` case)
- Modify: `Shared/Screens/Settings/MenuSettingsScreen+iOS.swift` (a `hubSection` first in the `List`, before `modeSection`; entries footer variant)
- Modify: `Shared/Screens/Settings/MenuSettingsScreen+tvOS.swift` (a hub row first in `tvBody`, through `tvMenuToggleRow`)
- Modify: `Shared/Navigation/MainTabView.swift` (`destinationView` :527 — `.libraryHub`; tvOS `onChange(of: menuConfig.libraryHub)` next to the `mode`/`customKind` ones :282–300)
- Create: `Shared/Screens/LibraryHubScreen.swift` (then **Project**)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings`
- Docs: `Shared/Navigation/CLAUDE.md` (three-modes list, a hub RULE, the tvOS freeze RULE gains `libraryHub` as structural), `Shared/Screens/CLAUDE.md` (map row: `LibraryHubScreen` → `docs/rules/media-library.md`), `Shared/Screens/Settings/CLAUDE.md` (`menu.profiles` row lists the new profile fields; no new `SettingsKey`)

**Interfaces:**
- Consumes: Task 1 (`setLibraryHub`, `libraryHubApplies`, `LibraryHubPolicy.opened`, `LibraryRubrique`).
- Produces: `struct LibraryHubScreen: View` (no init parameters; reads `MenuConfigStore` from the environment). In this task it shows `LibraryHubPolicy.opened(remembered: menuConfig.libraryHubRubrique)`'s existing screen — `MediaLibraryScreen(itemType: .movie | .series)`, `LibraryFolderBrowseScreen(source: .playlists, title:, isPlaylist: true)` — and no chooser yet (Tasks 4–5).

- [ ] **Step 1: Implement the rows.** iOS: one `Section` at the top, a `CinemaToggleIndicator` row (`menu.libraryHub`) whose button calls `store.setLibraryHub(!store.libraryHub)`; footer `menu.libraryHub.footer`, or `menu.libraryHub.libraryMode` with the row dimmed and its button disabled while `!store.libraryHubApplies`. Entries footer reads `menu.entries.footer.contentType.hub` while the hub is on. tvOS: `tvMenuToggleRow(id: "menu.libraryHub.toggle", icon: "books.vertical.fill", …)` first in `tvBody`, `toasts.success(menu.refresh.confirm)` on flip (it rebuilds the bar, like Mode / Kind); in library mode the row is drawn dimmed, not focusable, with the explanation line under it.
- [ ] **Step 2: Wire the tab.** `.libraryHub` → `LibraryHubScreen()`; tvOS refreshes `displayedTabs` on `menuConfig.libraryHub` even while the editor is open (structural edit, like `mode` / `customKind`).
- [ ] **Step 3: Strings** (table: `tab.library`, `library.playlists`, `menu.libraryHub`, `menu.libraryHub.footer`, `menu.libraryHub.libraryMode`, `menu.entries.footer.contentType.hub`) — **Parity**.
- [ ] **Step 4: Rule files** as listed (the Navigation RULE states: hub = default + contentType only; `library` stored beside Films/Séries, the hub flag decides which are hidden; hidden entries never counted, trimmed or resolved; toggling it is structural on tvOS).
- [ ] **Step 5: iOS tests, then tvOS tests** — green.
- [ ] **Step 6: Look.** iPhone 100C3BBA, then Apple TV F4886AAA — note the menu first. Réglages → Interface → Menu principal: the hub row is first and off; on → bar Accueil · Bibliothèque · Recherche · Réglages, the tab opens Films; custom + « Par type de contenu » → the editor shows « Bibliothèque » where Films was, no Films / Séries rows; « Par bibliothèque » → row dimmed with its line; hub off → the bar is exactly the one noted. tvOS: the bar changes while the editor is open, toast « Menu mis à jour ». Put the noted menu back.
- [ ] **Step 7: Commit** — the files above + `Cinemax.xcodeproj/project.pbxproj`; message `Library hub, lot 1: setting, editor row, hub tab` + trailer.

## Lot 2 — The page on iPhone, iPad, Duo

### Task 3: Kept view models, refreshes routed to hidden rubriques

**Files:**
- Modify: `Shared/Navigation/LibraryHub.swift` (add `LibraryHubCoordinator`)
- Modify: `Shared/ViewModels/MediaLibraryViewModel.swift` (`LibraryRefreshTier`, `LibraryPendingRefresh`, `pendingRefresh`)
- Modify: `Shared/Screens/MovieLibraryScreen.swift` (an init taking a view model; `pendingReload`/`pendingUserDataRefresh` :46–49 move into the VM; `reloadOrDefer`/`refreshUserDataOrDefer`/`.onAppear` :163–199 read it)
- Modify: `Shared/Screens/LibraryFolderBrowseScreen.swift` (explicit init with an optional external VM; `FolderBrowseViewModel.loadIfNeeded` / `markStale`)
- Modify: `Shared/Screens/LibraryHubScreen.swift` (mounts the open rubrique with `.id(rubrique)` from kept models; forwards notifications)
- Modify: `Shared/Navigation/MainTabView.swift` (`@State private var libraryHub = LibraryHubCoordinator()`, `.environment(libraryHub)` on both layouts)
- Test: `Tests/CinemaxKitTests/MediaLibraryRefreshSpanTests.swift` (append `@MainActor @Suite("Library hub kept models")`)

**Interfaces:**
- Consumes: `LibraryRubrique` (Task 1), `MenuConfigStore.activeProfileId`.
- Produces:
  ```swift
  enum LibraryRefreshTier: Equatable, Sendable { case catalogue, userData }
  struct LibraryPendingRefresh: Equatable, Sendable {
      mutating func note(_ tier: LibraryRefreshTier)      // catalogue subsumes userData
      mutating func take() -> LibraryRefreshTier?          // and clears
  }
  MediaLibraryViewModel: @ObservationIgnored var pendingRefresh: LibraryPendingRefresh
  MediaLibraryScreen.init(viewModel: MediaLibraryViewModel, overrideTitle: String? = nil, inHub: Bool = false)
  LibraryFolderBrowseScreen.init(source:title:isPlaylist:viewModel: FolderBrowseViewModel? = nil, inHub: Bool = false)
  FolderBrowseViewModel: func loadIfNeeded(source:using:) async; func markStale()
  @MainActor @Observable final class LibraryHubCoordinator {
      func mediaModel(for rubrique: LibraryRubrique, profileId: String?) -> MediaLibraryViewModel    // .movies / .series
      func folderModel(for rubrique: LibraryRubrique, profileId: String?) -> FolderBrowseViewModel   // .collections / .playlists
      func noteRefresh(_ tier: LibraryRefreshTier, except open: LibraryRubrique)
      func notePlaylistsChanged(except open: LibraryRubrique)
  }
  ```

- [ ] **Step 1: Write the failing tests:**
  - `pendingRefreshSubsumes` — note(.userData), note(.catalogue) → `take() == .catalogue`, then `nil`; note(.userData) → `.userData`.
  - `coordinatorKeepsModelsPerProfile` — same instance (`===`) for the same rubrique and profile; another for the other rubrique; `mediaModel(.series, …).itemType == .series`.
  - `coordinatorDropsModelsOnProfileChange` — a different `profileId` yields new instances; asking the first profile again yields new ones too (nothing of the previous account survives).
  - `coordinatorRoutesRefreshToHiddenRubriques` — `noteRefresh(.catalogue, except: .movies)` → movies' `pendingRefresh.take() == nil`, series' `== .catalogue`.
  - `folderReloadsWhenStale` — `AppState` built as `LibraryCollectionsRowTests.makeAppState` does, `stubbedPlaylists` set: `loadIfNeeded` twice → `getPlaylistsCallCount == 1`; `markStale()` + `loadIfNeeded` → 2; `notePlaylistsChanged(except: .movies)` marks the playlists model stale.
- [ ] **Step 2: iOS tests** — fail to build.
- [ ] **Step 3: Implement.** The existing `MediaLibraryScreen(itemType:parentId:overrideTitle:)` keeps working (it builds its own VM); the new init stores the given VM as the screen's `@State` initial value, so a remount (`.id(rubrique)`) gets the kept one back and `loadInitial` stays latched — no reload, no skeleton. `isVisible` stays screen state; only the pending intent moves to the VM. The hub reads `menuConfig.activeProfileId` for the models, mounts exactly one rubrique, and its own `.onReceive` of `.cinemaxShouldRefreshCatalogue`, `.cinemaxItemUserDataChanged` and `.cinemaxPlaylistsChanged` calls the coordinator for the rubriques NOT mounted (the mounted one handles its own, unchanged). Folder screens in the hub call `loadIfNeeded`; outside the hub they keep `load` on `.task(id: source)`.
- [ ] **Step 4: iOS tests, then tvOS tests** — green, suite present in both logs.
- [ ] **Step 5: Look.** iPhone 100C3BBA, hub OFF: the Films tab loads, a tab round-trip does not replay the skeleton, pull-to-refresh works (no regression from the init change). Hub ON: the Bibliothèque tab shows Films as before. Restore the menu.
- [ ] **Step 6: Commit** — the files above; message `Library hub, lot 2: kept view models, refreshes reach hidden rubriques` + trailer.

### Task 4: Title menu, second-tap popover, iPad sidebar menu

**Files:**
- Modify: `Shared/Navigation/LibraryHub.swift` (`LibraryHubPolicy.retapShowsMenu`; coordinator gains `isRootVisible`, `isMenuPresented`)
- Modify: `Shared/Screens/LibraryHubScreen.swift` (iOS `.toolbarTitleMenu`, root `onAppear`/`onDisappear`, a `LibraryRubriqueMenuList` view for the popover)
- Modify: `Shared/Navigation/MainTabView.swift` (`iOSTabLayout` :468 — selection binding wrapper, `.popover` and `.contextMenu` on the hub `Tab`)
- Modify: `Shared/Screens/LibraryFolderBrowseScreen.swift` (`inHub` → `.inline` title on iOS)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings` (`library.hub.menu`)
- Test: `Tests/CinemaxKitTests/MenuConfigStoreTests.swift` (append to `Menu with library hub`)
- Docs: `docs/rules/media-library.md` (new « Bibliothèque hub » section: one rubrique mounted, kept models, refresh routing, iOS chooser), `Shared/Navigation/CLAUDE.md` (RULE: the iOS second tap is read from the `TabView` selection binding's setter receiving the SAME id; no menu when the hub root is not on screen — the system pops to root; first arrival never opens it)

**Interfaces:**
- Consumes: Task 3 coordinator; `MenuConfigStore.setLibraryHubRubrique`.
- Produces: `nonisolated static func retapShowsMenu(previous: String, new: String, hubTabID: String, hubRootVisible: Bool) -> Bool`; `LibraryHubCoordinator.isRootVisible: Bool`, `isMenuPresented: Bool`; `func select(_ rubrique: LibraryRubrique, in menu: MenuConfigStore)` (writes the rubrique, closes the popover).

- [ ] **Step 1: Write the failing test** `retapPolicy`: `(library→library, root visible) == true`; root not visible → `false`; `home→library` → `false`; `library→home` → `false`; `search→search` (not the hub) → `false`.
- [ ] **Step 2: iOS tests** — fail to build.
- [ ] **Step 3: Implement.** Title menu: `.toolbarTitleMenu { Picker(selection:) { ForEach(LibraryRubrique.offered) { Label(…).tag($0) } }.pickerStyle(.inline) }` (native checkmark on the open one); the hub passes the rubrique's localized title as each screen's title and forces `.inline`. iOS `TabView(selection:)` takes a `Binding` whose setter asks `retapShowsMenu` before assigning (`selectedTabID`, `sensoryFeedback`, deep links unchanged). Every `Tab` carries `.popover(isPresented:)` bound to `libraryHub.isMenuPresented` only for the hub tab (constant `false` otherwise) with `.presentationCompactAdaptation(.popover)`, and `.contextMenu` whose content is the rubrique list for the hub tab only (iPad sidebar long press; picking selects the tab too). tvOS layout untouched.
- [ ] **Step 4: Strings + Parity; rule files.**
- [ ] **Step 5: iOS tests, then tvOS tests** — green.
- [ ] **Step 6: Look.** Hub on. iPhone 100C3BBA: title « Films ⌄ » opens the three rubriques offered so far (Collections joins in Task 6) with Films checked; Séries switches without skeleton on the second visit; second tap on the tab → popover above the bar, pick Playlists; a fiche pushed → second tap pops to the root, no popover; arrival from Accueil → last rubrique, no popover; Dynamic Type at the largest accessibility size → the « Bibliothèque » label still fits (tab label cap). iPad B5858AA8: bar (portrait) popover under the tab; sidebar (landscape) one « Bibliothèque » row, long press lists the rubriques, other rows have no menu. Duo 29BF9705 closed then open (`set_posture`; restore it): popover beside the vertical bar. Read the accessibility tree of the popover (`snapshot_ui`): each row a button named by its rubrique, the open one selected. Not checkable here: iPad compact width, live VoiceOver — say so in the report. Restore the menu.
- [ ] **Step 7: Commit** — the files above; message `Library hub, lot 2: title menu, second-tap popover, sidebar menu` + trailer.

## Lot 2b — tvOS Menu button (owner's rule of 2026-12-01)

### Task 4b: Menu goes to the sub-menu row, then to the tab bar, never to Accueil

**Files:**
- Modify: `Shared/Navigation/TVBackNavigation.swift` (`TVBackDecision`, `TVBackPolicy.decide`, `TVBackCoordinator` sub-menu registration, a `tvSubMenu` view modifier)
- Modify: `Shared/Navigation/MainTabView.swift` (`tvExitCommand` / the single `.onExitCommand(perform:)` — the handler is `nil` whenever the decision is `.system`)
- Modify: `Shared/Screens/LibraryHubScreen.swift` (the stale comment « Menu goes to Accueil »)
- Test: `Tests/CinemaxKitTests/TVBackNavigationTests.swift` (the two existing suites)
- Docs: `Shared/Navigation/CLAUDE.md` (the Menu-button RULE rewritten), `docs/design-system/platforms.md` if it states the old rule

**Interfaces:**
- Consumes: nothing new.
- Produces:
  ```swift
  enum TVBackDecision: Equatable { case goBack, focusSubMenu, system }   // `.switchTab` and `.suspend` are removed
  TVBackPolicy.decide(hasBack: Bool, hasSubMenu: Bool, subMenuHasFocus: Bool) -> TVBackDecision
  TVBackCoordinator: func registerSubMenu(tabID: String, hasFocus: @escaping () -> Bool, focus: @escaping () -> Void)
                     func unregisterSubMenu(tabID: String)
                     func hasSubMenu(in tabID: String) -> Bool; func subMenuHasFocus(in tabID: String) -> Bool; func focusSubMenu(in tabID: String)
  View.tvSubMenu(hasFocus: Bool, focus: @escaping () -> Void) -> some View   // registers for the enclosing `\.tvTabID`, on appear / disappear / change of hasFocus
  ```
  Task 5's pill row calls `.tvSubMenu(hasFocus: focus != nil) { focus = openRubrique }`.

**Measured on the simulator (spike, 2026-12-01) — build on these, do not re-derive:** a `nil` `.onExitCommand` handler from a tab's CONTENT lets the system move focus into the tab bar on the CURRENT tab (the page scrolls to its top); from the BAR it suspends the app. UIKit focus requests to the bar (`requestFocusUpdate(to:)`, `setNeedsFocusUpdate`) move nothing — do not try them. A row outside the scroll view takes focus from a `@FocusState` set in the handler, and the scroll position survives. Reference diff: `scratchpad/biblio/menu-spike/spike.diff` (throwaway).

- [ ] **Step 1: Rewrite the failing tests** in `TVBackPolicyTests`: `hasBack` → `.goBack` whatever the rest; no back + sub-menu + focus NOT in it → `.focusSubMenu`; no back + sub-menu + focus in it → `.system`; no back, no sub-menu → `.system`. Remove the « switch to Accueil » / « suspend on Accueil » cases (the home tab is no longer an input). `TVBackCoordinatorTests`: register / unregister a sub-menu per tab; `clear(tabID:)` drops it; another tab's sub-menu is not seen.
- [ ] **Step 2: tvOS tests** — fail to build.
- [ ] **Step 3: Implement.** Order (owner's wording): something stacked closes first; else the page's sub-menu row takes focus; else the system (bar on the current tab, then suspend). The handler passed to the ONE `.onExitCommand` is `nil` exactly when the decision is `.system`, computed at render time from observable coordinator state (so the coordinator's sub-menu focus flag must be observable). No second `.onExitCommand` anywhere. Nothing switches to the Accueil tab any more; remove `tvHomeTabID` plumbing only where it has no other reader.
- [ ] **Step 4: Rule files** (Navigation RULE: the new order; « `nil` suspends only from the bar — from content the system focuses the current tab »; a page WITH a sub-menu registers it through `.tvSubMenu`).
- [ ] **Step 5: iOS tests, then tvOS tests** — green.
- [ ] **Step 6: Look — Apple TV F4886AAA.** Menu needs a real remote press: rebuild the spike's TEMPORARY ui-testing driver from `scratchpad/biblio/menu-spike/SpikeMenuDriver.swift.txt` (never committed; removed, tree clean, at the end). Check, with a screenshot each: Accueil content → bar on « Accueil », second Menu → tvOS Home; Films (hub off) hero and three rows down → bar on « Films », never Accueil; a fiche pushed → Menu closes it; Recherche, TV and Réglages roots → bar on their own tab; a Réglages sub-page → closes first. Relaunch the app after each suspend. Never Select on « Lecture ».
- [ ] **Step 7: Commit** — the files above; message `tvOS: Menu focuses the sub-menu row, then the tab bar, never Accueil` + trailer.

## Lot 3 — Apple TV pills

### Task 5: The pill row, one identity in every state

**Files:**
- Modify: `Shared/Screens/LibraryHubScreen.swift` (tvOS layout + `LibraryHubPillRow`)
- Modify: `Shared/Screens/MovieLibraryScreen.swift` (`tvTopBar` :589 — its count / sort / Filtres extracted into `LibraryTVSortFilterControls`; `inHub` hides the whole `tvTopBar` in `browseStack` :334 and `filteredView` :441, the letter strip stays; `showSortFilter` :19 → the VM)
- Modify: `Shared/ViewModels/MediaLibraryViewModel.swift` (`var isSortFilterPresented = false`)
- Modify: `Shared/Screens/LibraryFolderBrowseScreen.swift` (tvOS `inHub`: no in-scroll title row :130–143; `playlistManagement` :43 → `FolderBrowseViewModel.managementRequest`)
- Modify: `Shared/Navigation/LibraryHub.swift` (`LibraryHubPolicy.trailingControls(for:)`)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings` (`library.hub.rubriques.a11y`)
- Test: `Tests/CinemaxKitTests/MenuConfigStoreTests.swift` (append to `Menu with library hub`)
- Docs: `docs/rules/media-library.md` (the tvOS top-bar RULE gains the hub variant; the pinned row and why; pill style), `Shared/DesignSystem/CLAUDE.md` only if the ring colour choice needs a line (chip level unchanged)

**Interfaces:**
- Consumes: Tasks 3–4 (coordinator, kept models, `select`).
- Produces: `enum LibraryHubTrailing: Equatable { case sortFilter, newPlaylist, none }`; `nonisolated static func trailingControls(for: LibraryRubrique) -> LibraryHubTrailing` (movies/series → `.sortFilter`, playlists → `.newPlaylist`, collections → `.none`); `struct LibraryTVSortFilterControls: View { let viewModel: MediaLibraryViewModel }` (tvOS); `FolderBrowseViewModel.managementRequest: PlaylistManagementRequest?`.

- [ ] **Step 1: Write the failing test** `trailingControlsPerRubrique` (the mapping above, for all four cases).
- [ ] **Step 2: iOS tests** — fail to build.
- [ ] **Step 3: Implement.** Why the row is hoisted (Open question 1): the spike saw focus escape to the tab bar whenever the row was torn down (skeleton, error, rubrique change); inside the rubrique's own scroll view it cannot keep one identity across rubriques, so it sits above the content and stays at the top while the posters scroll, where today's title row scrolls away with the hero. tvOS hub = `VStack(spacing: 0) { pillRow; content }` — the row is outside every rubrique and every state branch, so it never leaves the hierarchy; `content` is clipped at its top edge only (a mask extended sideways and down, so focused cards still grow), so nothing ever scrolls under the background-less pills. Row: `HStack` of one `Button` per offered rubrique (icon + title, `CinemaScale.pt` sizes as the existing sort pill; open = `accentContainer` / `onAccentContainer`, others `surfaceContainerHigh` / `onSurfaceVariant`), `.buttonStyle(TVFilterChipButtonStyle(accent: isOpen ? themeManager.onAccentContainer : themeManager.accent))` — same chip level, a ring that reads on the filled pill — `.focusEffectDisabled()`, `.hoverEffectDisabled()`, `.focused($focus, equals: rubrique)`, selected trait on the open one; `Spacer`; trailing controls per `trailingControls(for:)` (`LibraryTVSortFilterControls` bound to the kept VM, or the ghost « Nouvelle playlist » setting `managementRequest = .create`). On the row, in this order: padding on `CinemaTVLayout.pagePadding`, `.focusSection()`, then `.defaultFocus($focus, openRubrique, priority: .userInitiated)`. A pill changes the rubrique on click only (`select`); focus stays on it. The row registers as the tab's sub-menu: `.tvSubMenu(hasFocus: focus != nil) { focus = openRubrique }` (Task 4b). No background (top-bar RULE). The sort sheet presents from the rubrique screen through `$viewModel.isSortFilterPresented`. No `.onExitCommand` anywhere.
- [ ] **Step 4: Strings + Parity; rule files.**
- [ ] **Step 5: iOS tests, then tvOS tests** — green.
- [ ] **Step 6: Look — Apple TV F4886AAA**, hub on: first Down from the tab bar lands on the OPEN pill, its ring visible on the filled pill; second Down reaches the hero's buttons; Left / Right walk the pills then sort and Filtres without changing the page; click Séries → page changes, focus stays on Séries; a rubrique's first visit shows its skeleton under the row and focus stays on the pill (not the tab bar); Up from the hero returns to the open pill; scrolling the genre rows leaves the row pinned with nothing drawn under it; Filtres opens the sheet; Playlists: Right reaches « Nouvelle playlist » (do not create one), its empty / loaded state keeps the row focusable; Menu (temporary ui-testing driver, as in Task 4b) from the hero and from three rows down → focus on the OPEN pill, scroll position kept; Menu from the pill row → tab bar on « Bibliothèque »; third Menu → tvOS Home; with the menu editor open, switch the hub tab off then on (kept models are reset, Task 3) → the page is not stale and does not crash; flip the hub in the editor and compare the brief Accueil-hero flash with a Mode flip. Hub off: the Films tab's top bar is unchanged — and note whether the hero backdrop shows behind that title row today; if it does, the pinned row no longer has it behind the pills: put both screenshots in the report for Open question 1. Error state not provoked (would need cutting the network) — say so. Restore the menu.
- [ ] **Step 7: Commit** — the files above; message `Library hub, lot 3: Apple TV rubrique pills` + trailer.

## Lot 4 — Collections

### Task 6: The Collections rubrique (every collection, no limit)

**Files:**
- Modify: `Shared/Screens/LibraryFolderBrowseScreen.swift` (`Source.collections` :23; `FolderBrowseViewModel.load` :281)
- Modify: `Shared/Navigation/LibraryHub.swift` (`offered` → `allCases`)
- Modify: `Shared/Screens/LibraryHubScreen.swift` (route `.collections`)
- Test: `Tests/CinemaxKitTests/CollectionDetailTests.swift` (append `@MainActor @Suite("Library hub collections")`); update `openedRubrique` in `MenuConfigStoreTests.swift`
- Docs: `docs/rules/playlists.md` + the Collections / Playlists RULE in `Shared/Navigation/CLAUDE.md` (a third source), `docs/rules/media-library.md` (hub section: four rubriques)

**Interfaces:**
- Produces: `LibraryFolderBrowseScreen.Source.collections` — `getItems(userId:, includeItemTypes: [.boxSet], sortBy: [.sortName], sortOrder: [.ascending], enableTotalRecordCount: false, fieldSet: .card)`, no `parentId`, no `limit` (Home's « Collections » rail query, `HomeViewModel.swift` ~623, without its `limit: 20`).

- [ ] **Step 1: Write the failing tests:** `collectionsSourceAsksEveryBoxSet` — `stubbedItems` = two BoxSets; `load(source: .collections, …)` → `.loaded` with 2; last `getItemsQueries` entry: `includeItemTypes == [.boxSet]`, `limit == nil`, `sortBy == [.sortName]`, `enableTotalRecordCount == false`, `fieldSet == .card`. `collectionsEmptyIsEmpty` — no items → `.empty`. Update `openedRubrique`: `offered == [.movies, .series, .collections, .playlists]`, `opened(remembered: .collections) == .collections`.
- [ ] **Step 2: iOS tests** — fail.
- [ ] **Step 3: Implement** (the existing collection card and fiche push are reused unchanged).
- [ ] **Step 4: iOS tests, then tvOS tests** — green.
- [ ] **Step 5: Look.** iPhone 100C3BBA and Apple TV F4886AAA: Collections is third in the title menu / popover / pills; it lists the bench's collections (or « Aucune collection pour le moment » with the tvOS row still focusable); a card opens the collection's fiche and Back returns to the rubrique. Restore the menu.
- [ ] **Step 6: Commit** — the files above; message `Library hub, lot 4: Collections rubrique` + trailer.

## Lot 5 — « TV » on request, the empty state

### Task 7: Unknown / absent / capped, and a requested « TV » that stays

**Files:**
- Modify: `Shared/ViewModels/LiveTvStore.swift` (`LiveTvAvailability` :14, `LiveTvStore` :43 — `refresh` :78, `reset` :132, `apply` :147)
- Modify: `Shared/Navigation/MenuConfig.swift` (`MenuProfile.liveTvInBar`; `MenuTabPolicy.defaultIDs` / `hiddenEntryIDs` / `enableLimit` :173; store inputs and mutators; `shownEntries` :924)
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (append `@Suite("Live TV status")`), `Tests/CinemaxKitTests/MenuConfigStoreTests.swift` (rewrite the tests listed in Step 1; append to `Menu with library hub`)
- Docs: `Shared/Navigation/CLAUDE.md` (the « TV » RULE: « hidden » now means capped, or unavailable AND off; a requested « TV » stays; `liveTvInBar`), `docs/rules/live-tv.md` § « The « TV » tab » (R1 reworded: availability is never stored, a REQUESTED tab is shown from the stored request; R2: « TV » still never switches itself on — an explicit request is the user's act; R6: iPhone / iPad gain « TV » in the default bar only through the hub's freed slot and an explicit request), `Shared/Screens/Settings/CLAUDE.md` (`menu.profiles` row: `liveTvInBar`). The old `enabledCount(_:liveTvAvailable:)` wrapper is removed here; its callers pass a hidden set.

**Interfaces:**
- Produces:
  ```swift
  enum LiveTvStatus: Equatable, Sendable { case unknown, available, absent, capped }
  LiveTvAvailability.status(policyAllows: Bool?, ageCapped: Bool, channelCount: Int?, confirmedThisSession: Bool) -> LiveTvStatus
  //   ageCapped → .capped; policy false or 0 channels → .absent; policy true + a count → .available;
  //   else confirmed ? .available : .unknown.  decide(...) == (status == .available), unchanged.
  LiveTvStore: private(set) var status: LiveTvStatus   // .unknown at start, signed out and after reset()
               @ObservationIgnored var onStatusChanged: @MainActor (LiveTvStatus) -> Void   // real changes only
  MenuProfile: var liveTvInBar = false                  // decodeIfPresent
  MenuTabPolicy.defaultIDs(liveTvAvailable:capacity:libraryHub:liveTvRequested: Bool = false, liveTvCapped: Bool = false)
  //   « TV » after Bibliothèque/Séries when (available && 6-slot) || (hub && requested && !capped), and only into a free slot
  MenuTabPolicy.hiddenEntryIDs(in:kind:libraryHub:liveTvAvailable:liveTvCapped: Bool = false)   // livetv hidden iff capped || (!available && !enabled)
  MenuTabPolicy.enableLimit(for:in:liveTvCapped:capacity:)                                      // a shown « TV » = enabled && !capped
  MenuTabPolicy.offersLiveTvInBar(capacity: Int, mode: MenuConfigStore.Mode, libraryHub: Bool,
                                  available: Bool, capped: Bool, inBar: Bool) -> Bool        // 5-slot && default && hub && !capped && (available || inBar)
  MenuConfigStore: private(set) var liveTvCapped: Bool; func setLiveTvCapped(_:)   // input: recompute, no persist
                   private(set) var liveTvInBar: Bool; func setLiveTvInBar(_:)
                   var liveTvRequested: Bool          // default: liveTvInBar; custom: the active list's livetv enabled
                   func removeLiveTvFromMenu()        // default: liveTvInBar = false; custom: livetv off in the active list
  ```

- [ ] **Step 1: Write / rewrite the tests.** New: `statusTellsUnknownFromAbsent` (policy nil / failed read without confirmation → `.unknown`; policy false → `.absent`; 0 channels → `.absent`; capped with channels → `.capped`; policy true + 3 → `.available`; failed read after a confirmation → `.available`); `resetLeavesStatusUnknown` (with the suite's existing store helpers); `iPhoneHubTvOnRequest` (capacity 5, available, hub on → no « TV »; `setLiveTvInBar(true)` → `[home, library, livetv, search, settings]`; available false → still there; `setLiveTvCapped(true)` → gone; uncapped, hub off → canonical five, `liveTvInBar` still true; hub on → back); `tvOSDefaultBarUnchanged` (capacity 6: « TV » only while available, `liveTvInBar` ignored); `requestedTvStaysButNotForACappedProfile` (custom, « TV » on: unavailable → shown; capped → hidden, editor row hidden, counts nothing); `removeUndoesTheRequest` (default, custom contentType, custom library); `offersLiveTvInBarRow` (truth table); `hubToggleNeverExceedsCapacity` extended with `liveTvInBar` on. **Rewritten (their old rule is overturned by spec § 9):** `enabledCountIgnoresHidden` (hidden = capped, or off and unavailable; an enabled « TV » while unavailable now counts), `enabledTvHiddenWhileUnavailable` → `requestedTvStaysWhileUnavailable`, `capIgnoresHiddenTV` → `capCountsARequestedTv` (an enabled « TV » while unavailable holds its slot; capped frees it), `enableLimitPolicy` (line 1052 now passes `liveTvCapped: true`). Unchanged and still green: `reorderAroundHiddenTV`, `loadCapIgnoresTV`, `customFallbackWithoutTV`, `customMenuNeverGainsTV`, `iPadKeepsFiveTabs`, every `Live TV availability` test.
- [ ] **Step 2: iOS tests** — fail.
- [ ] **Step 3: Implement.** Open question 2's reading: « TV » is OFFERED (editor row, `offersLiveTvInBar`) only while Live TV is available, but once asked for it stays in the bar and keeps its editor row whatever the availability (spec § 9) — so after « Retirer du menu » on a server without Live TV it can be put back only once the server has Live TV again, which `liveTv.remove.message` says. `apply(available:)` becomes `apply(status:)`, still the one writer; `isAvailable` and `onAvailabilityChanged` keep their meaning. The never-empty fallback still never adds « TV ». `reset()` also clears `liveTvInBar`. A `#if DEBUG` launch argument `-debug.liveTvForceAbsent YES` maps an `.available` answer to `.absent` (bench check of Task 8 without touching the server; same family as `-debug.livePauseHoldSeconds`).
- [ ] **Step 4: Rule files** as listed.
- [ ] **Step 5: iOS tests, then tvOS tests** — green; `Suite "Live TV status"` in both logs.
- [ ] **Step 6: Commit** — the files above; message `Library hub, lot 5: Live TV status, a requested TV tab stays` + trailer.

### Task 8: « Afficher l'onglet TV », the « Configurer / Retirer du menu » state, root wiring

**Files:**
- Modify: `Shared/Navigation/AppNavigation.swift` (`bootstrap()` :325–328: `liveTv.onStatusChanged` → `menuConfig.setLiveTvCapped(status == .capped)`, plus the initial value — method body, not `body`)
- Modify: `Shared/Screens/Settings/MenuSettingsScreen+iOS.swift` (second row of the hub section when `offersLiveTvInBar`)
- Modify: `Shared/Screens/LiveTvScreen.swift` (`content` :262 — `store.status == .absent` branch)
- Modify: `Shared/Screens/Settings/LiveTvSettingsScreen.swift` (`LiveTvSettingsVisibility.showsConfigure(canManage:isTVOS:)` = `canManage && !isTVOS`; `LiveTvSettingsRoute.open(appState:settingsNav:)`)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings`
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (append to `Live TV settings visibility`: `configureOnlyForAManagerOnIPhoneAndIPad`)
- Docs: `docs/rules/live-tv.md` (the empty state, who sees which button, the DEBUG argument), `Shared/Screens/Settings/CLAUDE.md` (« Afficher l'onglet TV » row; « TV en direct » reached from the tab)

**Interfaces:**
- Consumes: Task 7 (`status`, `onStatusChanged`, `setLiveTvCapped`, `setLiveTvInBar`, `offersLiveTvInBar`, `removeLiveTvFromMenu`).
- Produces: `LiveTvSettingsVisibility.showsConfigure(canManage: Bool, isTVOS: Bool) -> Bool`; `enum LiveTvSettingsRoute { @MainActor static func open(appState: AppState, settingsNav: SettingsNavCoordinator) }` — clears the sub-pages, `selectedCategory = .liveTV`, `pendingDeepLinkTabId = MenuEntry.settingsID` (the `SeerrArrivalWatcher.openRequests` pattern).

- [ ] **Step 1: Write the failing test** `configureOnlyForAManagerOnIPhoneAndIPad` (`showsConfigure(true, false)`; not `(true, true)` — Task 10 flips it; not `(false, _)`).
- [ ] **Step 2: Implement.** The absent state: icon, `liveTv.absent.title`, subtitle (`…subtitle.manager` for a manager), `CinemaButton(.accent)` « Configurer » when `showsConfigure` (→ `LiveTvSettingsRoute.open`), `CinemaButton(.ghost)` « Retirer du menu » for everyone → `.confirmationDialog` (`liveTv.remove.title`, message `liveTv.remove.message` built from `tab.settings` / `settings.interface` / `settings.interface.menu` as `addedNotePlace` does, destructive `liveTv.absent.remove`) → `removeLiveTvFromMenu()`; the tab leaves and `repairSelection` lands on Accueil. `.unknown` keeps today's loading / generic-error states. tvOS: the buttons are the state's focusables. The iOS row « Afficher l'onglet TV » (`CinemaToggleIndicator`, footer `menu.liveTvInBar.footer`) calls `setLiveTvInBar`.
- [ ] **Step 3: Strings + Parity; rule files.**
- [ ] **Step 4: iOS tests, then tvOS tests, then Release builds** — all green, `** BUILD SUCCEEDED **` twice.
- [ ] **Step 5: Look.** iPhone 100C3BBA, default mode: hub off → no « Afficher l'onglet TV » row; hub on → the row; on → bar Accueil · Bibliothèque · TV · Recherche · Réglages; relaunch with `-debug.liveTvForceAbsent YES` → « TV » still in the bar, its page shows the absent state (« Configurer » only if the bench account manages Live TV) — « Configurer » lands on Réglages → TV en direct; « Retirer du menu » → dialog → confirm → « TV » leaves, Accueil selected. iPad B5858AA8: same bar with five tabs, no overflow. Apple TV F4886AAA: FIRST, launched normally, switch « TV » on in a custom menu (the row is offered only while Live TV is available); THEN relaunch with `xcrun simctl launch F4886AAA-D6B7-4BB1-8DED-9A495DB53E52 com.cinemax.tvos -debug.liveTvForceAbsent YES` (iPhone: `xcrun simctl launch 100C3BBA-9C66-4671-85E5-31E6C7DDBE27 com.cinemax.ios -debug.liveTvForceAbsent YES`): absent state with « Retirer du menu » only, focus on it. Relaunch without the argument; restore the menu.
- [ ] **Step 6: Commit** — the files above; message `Library hub, lot 5: TV tab on request, Configurer / Retirer du menu` + trailer.

## Lot 6 — Live TV sources on Apple TV

### Task 9: The sources view model on both platforms

**Files:**
- Modify: `Shared/Screens/Admin/LiveTv/AdminLiveTvViewModel.swift` (drop `#if os(iOS)` :1 / `#endif` :197; add the tuner step)
- Modify: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (drop the `#if os(iOS)` around `Live TV admin changes refresh the channels` :1094–1207 and `Live TV admin re-read reaches the server` :1236–1291; append `tunerCountSteps` to the first)

**Interfaces:**
- Produces: `nonisolated static func steppedTunerCount(_ current: Int, by delta: Int) -> Int` — clamped to `0...99` (0 = « Illimité », the iOS `Stepper` range).

- [ ] **Step 1: Write the failing test** `tunerCountSteps`: `(0, -1) == 0`, `(0, 1) == 1`, `(99, 1) == 99`, `(5, -1) == 4`.
- [ ] **Step 2: Remove the guards; implement.** Nothing else in the view model changes; `AdminLiveTvScreen` stays iOS-only.
- [ ] **Step 3: iOS tests, then tvOS tests** — green; `Suite "Live TV admin changes refresh the channels"` now in the tvOS log too.
- [ ] **Step 4: Commit** — the two files; message `Library hub, lot 6: Live TV sources view model on tvOS` + trailer.

### Task 10: Réglages → TV en direct → Sources on Apple TV

**Files:**
- Create: `Shared/Screens/Settings/LiveTvSourcesTVPage.swift` (tvOS only; then **Project**)
- Modify: `Shared/Screens/Settings/SettingsNavCoordinator.swift` (`var liveTvSourcesPage: LiveTvSourcesTVPage.Page?`)
- Modify: `Shared/Screens/Settings/SettingsScreen+tvOS.swift` (`tvLiveTvDetail` :731 — the door row replaces the note; the page drawn in place; back through `.tvBackAction`, like `requestsPage`)
- Modify: `Shared/Screens/Settings/LiveTvSettingsScreen.swift` (`showsCategory` = `available || canManage`; `showsSourcesDoor` = `canManage`; `showsSourcesNote` removed; `showsConfigure` = `canManage`)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings` (remove `settings.liveTv.sources.tvNote`; add the two stepper labels)
- Test: `Tests/CinemaxKitTests/LiveTvTabTests.swift` (`Live TV settings visibility`: rewrite `categoryShowsWhenAvailableOrForAnIOSManager` → `…OrForAManager`, `sourcesDoorOnlyForAnIOSManager` → `sourcesDoorForAManager`, `configureOnlyForAManagerOnIPhoneAndIPad` → `configureForAManager`)
- Docs: `Shared/Screens/Admin/CLAUDE.md` (« Admin (iOS only) » gains the one exception: the sources page on tvOS, reached from Réglages → TV en direct, same view model, not Pro), `Shared/Screens/Settings/CLAUDE.md` (« TV en direct » bullet: the tvOS door and page; the tvNote is gone), `docs/rules/live-tv.md` (where the code lives)

**Interfaces:**
- Consumes: Task 9; `AdminLiveTvViewModel` (`load`, `beginAdd`, `add`, `remove`, `pendingRemoval`, `addedNotePlace`, `refreshChannels`, `invalidateChannels`).
- Produces: `struct LiveTvSourcesTVPage: View { enum Page: Hashable { case list, add } }` — list: one row per source (type · streams, as iOS) + « Ajouter une source »; add: `GlassTextField` address and name, a streams row with − / + buttons (`steppedTunerCount`), `CinemaButton(.accent)` « Ajouter »; removal through `.confirmationDialog` (`admin.liveTv.remove.*`). The view model is the page's `@State`, its two closures wired as `AdminLiveTvScreen.task` does; the add note uses `addedNotePlace(tabIDs:loc:)`.

- [ ] **Step 1: Rewrite the visibility tests** (manager without Live TV → category on both platforms; door for a manager on both; non-manager without Live TV → no category) — run, fail.
- [ ] **Step 2: Implement.** Every state keeps a focusable (the « Ajouter une source » row in loading / empty / error; the form's fields and buttons); the row in action is never `.disabled` (progress shown in its label); Menu goes add → list → category → landing through `.tvBackAction` only. Not Pro-gated.
- [ ] **Step 3: Strings + Parity; rule files.**
- [ ] **Step 4: iOS tests, then tvOS tests** — green.
- [ ] **Step 5: Look — Apple TV F4886AAA** (the bench account must manage Live TV; if it does not, the category stays as before — report it): Réglages → TV en direct → Sources lists the bench's sources; « Ajouter une source » opens the form; the address field raises the keyboard (leave it with Menu); − stops at « Illimité », + counts up; Menu walks back level by level; on a source row the removal dialog appears — **Cancel** it. Do not submit an add or confirm a removal (bench server). With `-debug.liveTvForceAbsent YES` on a requested « TV »: « Configurer » now shows on tvOS and opens Réglages → TV en direct.
- [ ] **Step 6: Commit** — the files above + `Cinemax.xcodeproj/project.pbxproj`; message `Library hub, lot 6: Live TV sources page on Apple TV` + trailer.

## Lot 7 — « Quoi de neuf » — BLOCKED until the owner validates the illustration mock-ups

Spec § 8 and § 11 point 8: the two illustrations do not exist; `.claude/skills/whats-new/SKILL.md` step 4 forbids inventing them. Nothing in Tasks 1–10 depends on this lot. Before starting: the owner has approved both mock-ups; `MARKETING_VERSION` on `main` and the newest catalogue release are re-read (2.9.0 is proposed: the parent branch is at 2.8.0, 2.8.1 is in review — take the next version above both); the release's total stays within `WhatsNewCatalogue.maxPages` (6) with any other page of that version.

### Task 11 (BLOCKED): Two menu offers in « Quoi de neuf »

**Files:**
- Modify: `Shared/Update/WhatsNewCatalogue.swift` (`WhatsNewOffer` :49 gains `.libraryHub`, `.liveTvTab`; pure `WhatsNewMenuOffers`)
- Modify: `Shared/Navigation/MenuConfig.swift` (`whatsNewSnapshot`, `acceptLiveTvOffer()`)
- Modify: `Shared/Update/WhatsNewScreen.swift` (`offerPending` :89, `acceptOffer` :395, badges; reads `MenuConfigStore` OPTIONALLY)
- Modify: `Shared/Navigation/AppNavigation.swift` (`whatsNewScreen` :571 injects `menuConfig`; the launch resolution drops pages per `WhatsNewMenuOffers.resolving`), `Shared/Screens/Settings/SettingsScreen.swift` (`whatsNewSheet` injects `menuConfig`)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings` (`whatsNew.offer.liveTvTab.full`)
- Test: `Tests/CinemaxKitTests/WhatsNewPolicyTests.swift` (append `@Suite("Offres du menu")`)
- Docs: `Shared/Update/CLAUDE.md` (offer RULE: two menu kinds, their states, both hosts inject the store)

**Interfaces:**
- Produces:
  ```swift
  struct WhatsNewMenuSnapshot: Equatable, Sendable {
      let isSixSlot: Bool; let mode: MenuConfigStore.Mode; let customKind: MenuConfigStore.CustomKind
      let libraryHub: Bool; let liveTvAvailable: Bool; let liveTvCapped: Bool; let liveTvRequested: Bool
      let liveTvSlotFree: Bool       // custom: enabledCount < enableLimit(livetv); default 5-slot: libraryHub
  }
  enum WhatsNewMenuOfferState: Equatable { case pending, enabled, announcement, blocked(noteKey: String) }
  enum WhatsNewMenuOffers {
      static func state(for offer: WhatsNewOffer, menu: WhatsNewMenuSnapshot) -> WhatsNewMenuOfferState?   // nil = not a menu offer
      static func resolving(_ pages: [WhatsNewPage], menu: WhatsNewMenuSnapshot) -> [WhatsNewPage]
  }
  MenuConfigStore: var whatsNewSnapshot: WhatsNewMenuSnapshot; func acceptLiveTvOffer()   // default → setLiveTvInBar(true); custom → livetv on in the active list
  ```
  Rules: `.libraryHub` — enabled when on; pending otherwise; its page dropped in custom + library mode. `.liveTvTab` — page dropped for a capped profile; 6-slot default → `.announcement`; requested → `.enabled`; not available and not requested → `.announcement` (Open question 2); a 5-slot default bar without the hub, or a full custom bar → `.blocked("whatsNew.offer.liveTvTab.full")` (spec § 8, ruling 7: no button, a line pointing at Réglages); else `.pending`. State is read live, so accepting the hub on page 1 makes page 2 pending.

- [ ] **Step 1: Write the failing tests** — one per rule above (`state` and `resolving`), plus: accepting the hub then reading page 2 on a 5-slot default snapshot → `.pending`; « Non merci » changes no snapshot field.
- [ ] **Step 2: Implement** (« Activer » → `setLibraryHub(true)` / `acceptLiveTvOffer()`; « Non merci » → `advance()`; `.enabled` → the « ✓ Activé » chip; `.blocked` → no button, the note line; `.announcement` → a plain page). The pager stays usable when the store is absent (no offer shown).
- [ ] **Step 3: Strings + Parity; rule file.**
- [ ] **Step 4: iOS tests, tvOS tests, Release builds** — green, `** BUILD SUCCEEDED **` twice.
- [ ] **Step 5: Look.** iPhone 100C3BBA and Apple TV F4886AAA, Réglages → Serveur → Nouveautés (replay, stamps nothing): the existing pages — the 2.8.0 Givre offer included — read and behave exactly as before (« Activer » / « Non merci » / « ✓ Activé »); the pager opens without a crash from both hosts.
- [ ] **Step 6: Commit** — the files above; message `Library hub, lot 7: menu offers in Quoi de neuf` + trailer.

### Task 12 (BLOCKED): Pages, illustrations, version

**Files:**
- Modify: `Shared/Update/WhatsNewIllustration.swift` (+ motif files if the existing ones are split per scene) — `.libraryHub`, `.liveTvTab`, ported from the APPROVED mock-ups on the 100 × 100 grid in `MotifInk`
- Modify: `Shared/Update/WhatsNewCatalogue.swift` — new `WhatsNewRelease(version: ServerVersion(2, 9, 0), pages: [libraryHub (iOS, .libraryHub), libraryHubTV (tvOS, .libraryHub), liveTvTab (iOS, .liveTvTab), liveTvTabTV (tvOS, .liveTvTab)])` at the top
- Modify: `project.yml` (`MARKETING_VERSION` → the agreed version — the only version bump of this plan; the hook regenerates the project)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings` (`whatsNew.<id>.title/.body` × 4)
- Test: `Tests/CinemaxKitTests/WhatsNewPolicyTests.swift` (append `WhatsNew290Tests`: iOS pages `[libraryHub, liveTvTab]`, tvOS `[libraryHubTV, liveTvTabTV]`, their offers; the shipped-catalogue tests cover ids and keys)
- Docs: `Shared/Update/CLAUDE.md` (the 2.9.0 reel line)

- [ ] **Step 1: Write the failing release test; Step 2: run it.**
- [ ] **Step 3: Implement** the motifs, the release, the strings, the version.
- [ ] **Step 4: Parity; iOS tests, tvOS tests, Release builds.**
- [ ] **Step 5: Look.** iPhone 100C3BBA, iPad B5858AA8, Duo 29BF9705 and Apple TV F4886AAA, Réglages → Serveur → Nouveautés (replay stamps nothing): the illustrations match the mock-ups; on iPhone, « Non merci » on the hub page → the TV page shows its « barre pleine » line without a button; replay, « Activer » → the bar regroups behind the sheet and the TV page offers « Activer »; Apple TV: the last page carries « Noter JellyGlass ». Restore the menu.
- [ ] **Step 6: Commit** — the files above + `Cinemax.xcodeproj/project.pbxproj`; message `Library hub, lot 7: Quoi de neuf 2.9.0` + trailer.

---

## Planner's calls

- `MenuEntry.libraryHubID = "library"` instead of the spec's `libraryID`: that name already exists as `libraryID(viewId:)`. The stored id is the spec's `"library"`, which is not a `"lib:"` library id.
- `MenuConfigStore` gains a `defaults:` seam (default `.standard`) so new tests use `isolatedForTesting()`; the existing `.serialized` suites stay as they are.
- New `MenuProfile` fields decode with `decodeIfPresent` (one bad field would drop every account's menu); the no-profile legacy fallback does not carry them (unreachable on the healthy path).
- In content-type mode the `library` entry is STORED beside Films / Séries and the hub flag decides which side is hidden: switching the hub on re-places it (spec § 5), switching it off disables it and brings Films and Séries back as they were — no lossy rewrite, and a build without this feature on the same device never sees an enabled unknown entry.
- Hidden entries (hub side, capped or unrequested « TV ») are neither counted, trimmed, moved nor resolved; they keep their place in front of the next visible entry.
- « TV » joins the default bar by itself only on a 6-slot platform (it used to key on « a slot is free », which the hub's 4-tab bar would have opened on iPhone).
- The hub toggle is a structural edit on tvOS (bar refreshes while the editor is open, « Menu mis à jour » toast), like Mode and Kind.
- The open rubrique is stored in the account's `MenuProfile` (per account, pruned with it); the kept view models live in a `LibraryHubCoordinator` held by `MainTabView` above the `TabView` (survives tvOS bar rebuilds, leaves `AppNavigation.body` alone) and are dropped on a profile change.
- All four rubriques keep their models (spec § 2: no reload on a switch); refreshes reach the unmounted ones; folder lists load once and again when stale.
- Lots 1–3 offer Films, Séries and Playlists; Collections joins in lot 4 (`LibraryRubrique.offered`), so no placeholder ships. Lot 1's tab shows the open rubrique without a chooser.
- iOS: the title menu is an inline `Picker` (native checkmark) and the hub forces inline titles; the « fiche pushed » signal for the second tap is the hub root's `onAppear` / `onDisappear`.
- tvOS: the open pill's focus ring is drawn in `onAccentContainer` (same chip level, readable on the filled pill); « Nouvelle playlist » moves to the trailing end of the pill row.
- « Configurer » goes to Réglages → TV en direct (the category, not straight to the sources) and is shown to `canManage` (administrator AND Live TV management — the server refuses the source calls otherwise); on tvOS only once lot 6 exists.
- « Requested » = `liveTvInBar` in the default bar, an enabled entry in a custom one; the « absent » state shows only on a definite no, never on unknown; hub off with `liveTvInBar` on: « TV » leaves the bar, the flag is kept; `reset()` clears both flags.
- A DEBUG-only `-debug.liveTvForceAbsent YES` launch argument lets the simulator show the absent state without editing the bench server.
- The tvOS sources page lives in `Shared/Screens/Settings/` (drawn in place, like the Demandes pages); the add form is its second level. The implementer never submits a source nor confirms a removal on the bench — that is the owner's recette.
- `admin.liveTv.add.where.menu` (« le menu personnalisé (…) ») is left as is: it still names the right page.
- Lot 7: a capped profile's reel drops the TV page; version 2.9.0, re-checked against `main` before the bump.

## New strings (French proposals — the owner reviews before anything ships)

| Key | Lot | French |
|---|---|---|
| `tab.library` | 1 | Bibliothèque |
| `library.playlists` | 1 | Playlists |
| `menu.libraryHub` | 1 | Regrouper Films, Séries, Collections et Playlists |
| `menu.libraryHub.footer` | 1 | Un seul onglet « Bibliothèque » remplace Films et Séries, et donne aussi accès à vos collections et à vos playlists. |
| `menu.libraryHub.libraryMode` | 1 | Le menu par bibliothèque donne déjà un onglet à chaque bibliothèque : le regroupement ne s'y applique pas. |
| `menu.entries.footer.contentType.hub` | 1 | Accueil, Recherche et Réglages sont toujours présents. Bibliothèque peut être activée ou désactivée. |
| `library.hub.menu` | 2 | Choisir une rubrique |
| `library.hub.rubriques.a11y` | 3 | Rubriques de la bibliothèque |
| `menu.liveTvInBar` | 5 | Afficher l'onglet TV |
| `menu.liveTvInBar.footer` | 5 | L'onglet TV prend la place libérée par le regroupement. |
| `liveTv.absent.title` | 5 | Pas de TV en direct sur ce serveur |
| `liveTv.absent.subtitle` | 5 | Ce serveur ne propose pas de chaînes pour le moment. |
| `liveTv.absent.subtitle.manager` | 5 | Ajoutez une liste de chaînes pour proposer la TV en direct. |
| `liveTv.absent.configure` | 5 | Configurer |
| `liveTv.absent.remove` | 5 | Retirer du menu |
| `liveTv.remove.title` | 5 | Retirer l'onglet TV ? |
| `liveTv.remove.message` | 5 | Quand ce serveur proposera la TV en direct, vous pourrez le remettre dans %1$@ → %2$@ → %3$@. |
| `admin.liveTv.add.streams.increase` | 6 | Un flux de plus |
| `admin.liveTv.add.streams.decrease` | 6 | Un flux de moins |
| *(removed)* `settings.liveTv.sources.tvNote` | 6 | — |
| `whatsNew.offer.liveTvTab.full` | 7 | La barre est pleine : faites de la place dans %1$@ → %2$@ → %3$@. |
| `whatsNew.libraryHub.title` | 7 | Un onglet Bibliothèque |
| `whatsNew.libraryHub.body` | 7 | Films, Séries, Collections et Playlists dans un seul onglet, pour faire de la place dans la barre. Touchez de nouveau l'onglet pour changer de rubrique. |
| `whatsNew.libraryHubTV.title` | 7 | Un onglet Bibliothèque |
| `whatsNew.libraryHubTV.body` | 7 | Films, Séries, Collections et Playlists dans un seul onglet : choisissez la rubrique en haut de la page. |
| `whatsNew.liveTvTab.title` | 7 | La TV dans la barre |
| `whatsNew.liveTvTab.body` | 7 | Ajoutez l'onglet TV pour regarder les chaînes de votre serveur Jellyfin. |
| `whatsNew.liveTvTabTV.title` | 7 | La TV en direct |
| `whatsNew.liveTvTabTV.body` | 7 | Les chaînes de votre serveur Jellyfin ont leur onglet « TV ». |

Rubrique titles reuse `tab.movies` (Films), `tab.tvShows` (Séries) and `library.collections` (Collections). If `liveTv.remove.message` is changed by Open question 2's answer, the first clause goes.
