# Live TV — PR 1, the player in live mode — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Jellyfin Live TV channel plays in JellyGlass on iPhone, iPad, iPhone Duo and Apple TV, with a live HUD, zapping, and a server stream released on every zap and close.

**Architecture:** The negotiation learns three channel rules through a pure `PlaybackNegotiationPolicy`; `PlaybackInfo` carries `isLive`. `VLCStreamPresenter` stays one class and reads its live rules from a new pure `LivePlaybackPolicy` (stop, pause, programme progress) plus one new argument on `PlaybackEndPolicy.decide`. Zapping re-uses `navigateToEpisode` with a channel navigator built on the existing `EpisodeRef` / `EpisodeNavigator` types. `PlaybackReporter` owns the release of the live stream.

**Tech Stack:** Swift 6, SwiftUI + UIKit player, CinemaxKit (jellyfin-sdk-swift 3.2.0), SwiftVLC 1.0.0, swift-testing, xcodegen.

**Spec:** `docs/superpowers/specs/2026-11-26-live-tv-design.md` (validated 2026-11-27). This plan covers its « Order of work » item 1 only. PR 2 (the TV tab) and PR 3 (administration) get their own plans once this one has passed its acceptance task.

## Global Constraints

- Branch `claude/live-tv-player` cut from `origin/main`. FIRST set the spike aside: the working tree of `claude/live-tv-spike` carries an uncommitted edit of `JellyfinAPIClient+Playback.swift` (`git stash push -m live-tv-spike -- Packages/CinemaxKit/Sources/CinemaxKit/Networking/JellyfinAPIClient+Playback.swift`), or Task 1 starts on `.tvChannel` lines that are already there. That branch is never merged; its two negotiation lines are redone here under test. Line numbers below are `main` at `be7e22dd`.
- Channels come from Jellyfin's Live TV only. No address typed into the app.
- Watching is never behind a paid gate.
- Live mode is on when the media source says `isInfiniteStream == true`, never from the item kind alone.
- A channel always plays in the VLC engine, whatever `SettingsKey.forceNativeAVPlayer` says.
- A profile under an age cap plays no channel at all.
- Every user-visible string goes through `loc.localized` with FR / EN / DE entries; quoted French below is the exact copy.
- « EN DIRECT » is accent-coloured, not red. No borders. tvOS focus = ring + slight scale.
- `VLCStreamPresenter.swift` is not split; every live control exists in BOTH iOS constraint sets (regular and table mode).
- New Swift files need `xcodegen generate`. Tests: full suite only (`-only-testing` runs nothing); tvOS-only assertions under `#if os(tvOS)`; no sleeps (`reporter.drain()`, `eventually`).
- Simulators: bench ones only (100C3BBA, F4886AAA, iPad B5858AA8, Duo 29BF9705), on `127.0.0.1:8097` → `jf-bench`. Never D5222D2F or 5AB90411, never the « reviewer » account, no playback on the owner's personal account.
- **Commits:** the owner's standing rule is « commit only when asked ». Each task ends on a checkpoint; commit there only if the owner allowed per-task commits at handoff. Nothing is pushed and no PR is opened without being asked.
- Test command (iOS): `set -o pipefail; xcodebuild test -project Cinemax.xcodeproj -scheme Cinemax -destination 'platform=iOS Simulator,id=<100C3BBA full UDID>' -skipPackagePluginValidation 2>&1 | grep -E 'Suite "|✘|Test run with'`. tvOS: same with `-scheme CinemaxTV` and the Apple TV simulator, run after the iOS one (never in parallel).

## Review Focus

Each line is covered twice: its pure rule by a unit test, its WIRING in the presenter by a named bench step of Task 11 — the presenter is a UIKit class no unit test drives, and a green policy test alone proves nothing about it.

1. **A tuner that allows one stream.** Zapping must close the old stream before the next negotiation opens one, and a zap overtaken by another must release what it negotiated. Reporter order tested in Task 4; wiring in Task 11 steps 2 and 3.
2. **A stream that cuts mid-play.** One re-negotiation at the live edge, then « La chaîne ne répond plus »; never autoplay of the next channel, never « Lecture impossible ». Policy tested in Task 3; wiring in Task 11 step 4.
3. **A capped profile reaching a channel through an inbound « Lire sur… ».** Refused before any stream opens. Policy tested in Task 1; wiring in Task 11 step 7.
4. **The native engine selected in Réglages.** The channel still opens in the VLC presenter. Policy tested in Task 6; wiring in Task 11 step 7.
5. **A pause longer than 10 s, and a wake from sleep.** Both re-open at the live edge, never at a held position. `resumeAction` tested in Task 3; pause and wake wiring in Task 11 step 5.

Also covered where they live: a channel with no guide (Task 7, `programProgress` returns nil), and a server that answers zero media sources (Task 1, no static fallback).

---

### Task 1: Negotiation rules for a channel

**Files:**
- Create: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/PlaybackNegotiationPolicy.swift`
- Modify: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/JellyfinAPIClient+Playback.swift` (`forcedTranscode` :85, `body.mediaSourceID` :103, the `buildDirectStreamURL` call sites :129 :160 and the whole hand-built static path that starts at :236 — « Option B », which also holds sites :237 :243 :258 —, the two `PlaybackInfo(` constructions :219 :267, `enforceContentAgeCap` :288)
- Modify: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/PlaybackInfo.swift`
- Test: `Tests/CinemaxKitTests/PlaybackNegotiationPolicyTests.swift` (new)

**Interfaces:**
- Produces:
  ```swift
  public enum PlaybackNegotiationPolicy {
      public struct Plan: Equatable, Sendable {
          public let forcesTranscode: Bool
          public let sendsMediaSourceId: Bool
          public let allowsStaticFallback: Bool
          public let usesVLCProfile: Bool
          public init(forcesTranscode: Bool, sendsMediaSourceId: Bool, allowsStaticFallback: Bool, usesVLCProfile: Bool)
      }
      public static func plan(itemKind: BaseItemKind?, engine: VideoPlaybackEngine,
                              seekHeavyContainer: Bool, forceTranscode: Bool) -> Plan
      /// A channel carries no rating: any active cap refuses it.
      public static func channelRefusedByAgeCap(itemKind: BaseItemKind?, hasAgeCap: Bool) -> Bool
  }
  ```
  `PlaybackInfo` gains `public let isLive: Bool` (init parameter `isLive: Bool = false`, last). It is set from `mediaSource.isInfiniteStream == true` in both constructions.

- [ ] **Step 1: Write the failing tests** — suite `"Playback negotiation policy"`:
  - `channelPlan`: `plan(itemKind: .tvChannel, engine: .native, seekHeavyContainer: false, forceTranscode: false)` == `Plan(forcesTranscode: true, sendsMediaSourceId: false, allowsStaticFallback: false, usesVLCProfile: true)`.
  - `moviePlanUnchanged`: `.movie` + `.vlc` + not seek-heavy → `forcesTranscode false, sendsMediaSourceId true, allowsStaticFallback true, usesVLCProfile true`; `.movie` + `.native` → `usesVLCProfile false`; `.movie` + `.vlc` + seek-heavy → `forcesTranscode true`; `.movie` + `.native` + seek-heavy → `forcesTranscode false`; `forceTranscode: true` → `forcesTranscode true`.
  - `channelUnderCap`: `channelRefusedByAgeCap(.tvChannel, hasAgeCap: true)` true; `(.tvChannel, false)` false; `(.movie, true)` false.
  - `liveFlagDefaultsOff`: a `PlaybackInfo` built without `isLive` has `isLive == false`.
- [ ] **Step 2: Run the suite, expect a compile failure** (type not found).
- [ ] **Step 3: Implement the policy and the `isLive` field.**
- [ ] **Step 4: Wire `_getPlaybackInfo`.** Compute the plan once after `initialMediaSource`. Use it for `forcedTranscode`, for the profile choice (`usesVLCProfile` replaces `engine == .vlc` there), and for `body.mediaSourceID`. When `!plan.allowsStaticFallback`, throw `JellyfinError.playbackFailed("No playable live stream")` at :129, at :160, and in ONE guard just before :236 — the transcode answer (« Option A ») is the only way a channel plays; the hand-built static address that follows is the known 500. In `enforceContentAgeCap`, throw the error it already throws for an over-cap item when `channelRefusedByAgeCap` is true (`hasAgeCap` = `maxAge > 0`, which that function already reads — an unrated item passes today, `ContentRatingClassifier.swift:70`).
- [ ] **Step 5: Run the suite, expect `✔ Suite "Playback negotiation policy"`.**
- [ ] **Step 6: Checkpoint.**

### Task 2: The channel list and the channel navigator

**Files:**
- Create: `Packages/CinemaxKit/Sources/CinemaxKit/Models/LiveChannel.swift`
- Create: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/JellyfinAPIClient+LiveTv.swift` (declares the conformance there, per the slice RULE)
- Modify: `Packages/CinemaxKit/Sources/CinemaxKit/Networking/APIClientProtocol.swift` (`LiveTvAPI` protocol + its default; add it to the `APIClientProtocol` typealias)
- Create: `Shared/Screens/VideoPlayer/LiveChannelNavigation.swift`
- Test: `Tests/CinemaxKitTests/LiveChannelTests.swift` (new)

**Interfaces:**
- Produces:
  ```swift
  public struct LiveChannel: Sendable, Identifiable, Equatable {
      public let id: String
      public let name: String
      public let number: String?
      public let logoTag: String?
      public let isFavorite: Bool
      public let programTitle: String?
      public let programStart: Date?
      public let programEnd: Date?
      public init(dto: BaseItemDto)   // nil-safe; id "" is dropped by the caller
  }
  public protocol LiveTvAPI: Sendable {
      /// Favourites first, then by number — the ONE channel order of the app.
      func getLiveTvChannels(userId: String) async throws -> [LiveChannel]
  }
  public extension LiveTvAPI { func getLiveTvChannels(userId: String) async throws -> [LiveChannel] { [] } }

  enum LiveChannelNavigation {
      /// Wraps around: after the last channel comes the first.
      static func build(for channelId: String, in channels: [LiveChannel])
          -> (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)
      static func title(for channel: LiveChannel) -> String   // "12 · Banc Direct", or the name alone
  }
  typealias LiveChannelProvider = @Sendable () async -> [LiveChannel]
  ```
- Request: `Paths.getLiveTvChannels(parameters: .init(userID:, enableImages: true, enableImageTypes: [.primary], enableUserData: true, sortBy: [.sortName], enableFavoriteSorting: true, isAddCurrentProgram: true))`. Cache key `livetv-channels-<userId>`, 60 s, **NOT** listed in `userDataCachePrefixes` (`JellyfinAPIClient.swift:166`): every stop report sweeps that list, so each zap would empty the cache. PR 2's favourite write will invalidate the key by name. Whether `sortName` orders channels by number is the server's business: read the returned order on the bench in Task 6 step 4 and sort by number on the device if it does not.

- [ ] **Step 1: Write the failing tests** — suite `"Live channels"`:
  - `mapsDto`: a `BaseItemDto` with `id "c1"`, `name "Banc Direct"`, `channelNumber "12"`, `userData.isFavorite true`, `currentProgram` (name « Journal », start, end) maps to the matching `LiveChannel`.
  - `mapsChannelWithoutGuide`: no `currentProgram` → the three programme fields are nil.
  - `navigatorWraps`: for `[a, b, c]`, `build(for: "c")` gives previous `b`, next `a`; `navigator("a")` returns `(c, b)`.
  - `singleChannelHasNoNeighbours`: one channel → previous and next nil, navigator non-nil.
  - `unknownChannel`: an id absent from the list → `(nil, nil, nil)`.
  - `titleWithAndWithoutNumber`: `"12 · Banc Direct"` / `"Banc Direct"`.
- [ ] **Step 2: Run, expect a compile failure.**
- [ ] **Step 3: Implement** the model, the slice, the client method and `LiveChannelNavigation`. Run `xcodegen generate`.
- [ ] **Step 4: Run, expect `✔ Suite "Live channels"`.**
- [ ] **Step 5: Checkpoint.**

### Task 3: The live policy (pure)

**Files:**
- Create: `Shared/Screens/VideoPlayer/LivePlaybackPolicy.swift`
- Modify: `Shared/Screens/VideoPlayer/PlaybackEndDecision.swift` (`PlaybackEndPolicy.decide` :109)
- Test: `Tests/CinemaxKitTests/LivePlaybackPolicyTests.swift` (new); extend `PlaybackEndDecisionTests.swift`

**Interfaces:**
- Produces:
  ```swift
  // PlaybackEndPolicy.decide gains a last parameter: isLive: Bool = false
  enum LivePlaybackPolicy {
      static let pauseHoldLimit: TimeInterval = 10
      enum ResumeAction: Equatable { case resume, reopenAtLiveEdge }
      static func resumeAction(pausedFor seconds: TimeInterval?) -> ResumeAction   // nil → .resume
      enum FailureAction: Equatable { case ignore, renegotiate, giveUp }
      /// `.ignore` while a re-open is already in flight or the alert is up:
      /// the abandoned stream's own trailing stop must not count as a second failure.
      static func failureAction(didRenegotiate: Bool, reopenInFlight: Bool, alertShowing: Bool) -> FailureAction
      /// 0…1, or nil without a guide or outside the programme's window.
      static func programProgress(start: Date?, end: Date?, now: Date) -> Double?
      /// A live stream never reports a position.
      static func reportedPositionTicks(isLive: Bool, ticks: Int?) -> Int?
  }
  ```

- [ ] **Step 1: Write the failing tests.**
  - In `PlaybackEndDecisionTests`, `liveStopNearItsGrowingLengthIsNotAnEnd`: `decide(isTearingDown: false, secondsSincePlayStart: 30, currentMs: 29_500, lengthMs: 30_000, mediaConfirmedOpen: true, isAdaptiveStream: true, isLive: true)` == `.unexpectedStop` (the same call with `isLive: false` is `.ended` — assert both). `liveNeverEnds`: with `lengthMs: 0` and `isLive: true`, opened, 30 s in → `.unexpectedStop`. `liveKeepsTheGuards`: tearing down → `.ignore`; not opened + adaptive + 0.2 s → `.recheck`; not opened + adaptive + 5 s → `.failedOpen`.
  - Suite `"Live playback policy"`: `resumeAction(pausedFor: 10)` `.resume`, `10.1` `.reopenAtLiveEdge`, `nil` `.resume`; `failureAction(didRenegotiate: false, reopenInFlight: false, alertShowing: false)` `.renegotiate`, `(true, false, false)` `.giveUp`, `(false, true, false)` `.ignore`, `(true, true, false)` `.ignore`, `(true, false, true)` `.ignore`; `programProgress` for 20:30→22:05 at 21:17:30 == 0.5 (± 0.001), nil when start or end is nil, nil before start and after end, nil when end ≤ start; `reportedPositionTicks(isLive: true, ticks: 5)` nil, `(false, 5)` 5.
- [ ] **Step 2: Run, expect failures.**
- [ ] **Step 3: Implement.** In `decide`, the live branch sits after the `minPlayDuration` guard and before `guard lengthMs > 0`: `if isLive { return mediaConfirmedOpen ? .unexpectedStop : .ignore }`.
- [ ] **Step 4: Run, expect both suites green.** `xcodegen generate` first.
- [ ] **Step 5: Checkpoint.**

### Task 4: Reports and stream release

**Files:**
- Modify: `Shared/Screens/VideoPlayer/PlaybackReporter.swift` (`reportStart` :197, `reportStop` :225, progress :396)
- Modify: `Shared/Screens/VideoPlayer/VLCStreamPresenter.swift` (`navigateToEpisode` :5160–5183)
- Test: `Tests/CinemaxKitTests/PlaybackReporterTests.swift` (extend; `CountingPlaybackAPI` already keeps an ordered call log — add `closeLiveStream` to it; add `isLive:` to `PlaybackInfo.stubbed`)

**Interfaces:**
- Consumes: `PlaybackInfo.isLive`, `LivePlaybackPolicy.reportedPositionTicks`.
- Produces:
  - `reportStop(reason:)` becomes `@discardableResult func reportStop(reason: PlaybackStopReason = .sessionEnded) -> Task<Void, Never>?` (it returns the task `enqueue` already creates, :319).
  - On a live `info` the enqueued work is, in this order: the stop report with `positionTicks: nil` and `liveStreamId: nil`, then `closeLiveStream(liveStreamId:)`, then `stopEncoding`. **The reporter is the ONE owner of the close for a reported session, latched per SESSION, not per stream id** (`private var liveRelease: (playSessionId: String, task: Task<Void, Never>)?`, cleared by `reportStart`): a server may hand the same `liveStreamId` back for A → B → A, « Réessayer », a long pause or a wake, and a latch on the id would then swallow the new session's stop — a leak. A second stop for the SAME `playSessionId` — a second zap before the first negotiation returned, « Fermer » after a give-up — sends neither a second stop nor a second close, and **returns the release task already in flight**, so whoever awaits it still waits for the first close. Which of the two calls carries the id is pinned by Step 1's probe. `PlayerPresentation.releaseServerSession` keeps its role for a stream that was negotiated but never reported.
  - `reportBackgroundProgress` (:299) and the periodic progress carry nil ticks when live.
  - `static let liveReleaseTimeout: TimeInterval = 3` and `func awaitLiveRelease(_ task: Task<Void, Never>?) async` — awaits that one task, bounded by the timeout. `drain()` stays a test seam and is NOT used by the app (it waits for the whole chain, pings included).
  - `navigateToEpisode`, when `info.isLive`: call `beginOpenLoading()` **synchronously, before the first await** (it is what makes the end gate ignore the outgoing stream's stop — `lastPlayStart = nil`, :1028; the existing retry does the same and says why, :6044); then `let stop = reporter?.reportStop(reason: .episodeSwap)`, `await reporter?.awaitLiveRelease(stop)`, re-check `gen == navGeneration`, and only then `getPlaybackInfo`. The non-live path is unchanged.
  - Both stale guards after the negotiation (:5196 and the one after `PlaybackAudioSession.activate()`, :5243) call `releaseServerSession(vlcInfo)` before returning when the negotiated info is live: a zap overtaken by the next one must not leave its stream open.

- [ ] **Step 1: Probe the server before writing anything** (bench `jf-bench`, `~/jf-bench/livehls/start.sh`, `curl` with the bench token). Open a channel (`POST /Items/{id}/PlaybackInfo` with `AutoOpenLiveStream`), note `LiveStreamId` and the consumer count in `docker logs jf-bench`; send ONE successful `POST /Sessions/Playing/Stopped` carrying that `LiveStreamId`; read the count. Then open twice (two play sessions on one channel) and note whether the id repeats. Record three facts at the top of this task: does a successful stop with the id release (then the spike's leak was its failed stops, and the explicit close must NOT decrement a second time — send the stop WITHOUT the id and let the close carry it), does a stop without the id leave the stream open, does the id repeat across sessions. The order pinned below (stop without the id, then one close) is the default; change it here if the probe says otherwise.
- [ ] **Step 2: Write the failing tests.**
  - `liveStopClosesTheStream`: live info with `liveStreamId "ls1"`; `reportStart`, `reportStop`, `await drain()`; the call log ends `["stopped", "closeLiveStream:ls1", "stopEncoding"]`, the stop's ticks are nil and its `liveStreamId` argument is nil (the close alone carries the id).
  - `liveReportsNoPosition`: start and a periodic progress on a live info both carry nil ticks.
  - `regularStopDoesNotClose`: a non-live info with a `liveStreamId` keeps today's behaviour (no `closeLiveStream` from the reporter).
  - `aSecondStopForTheSameSessionIsSilent`: two `reportStop(reason: .episodeSwap)` on the same live info → one `"stopped"`, one `"closeLiveStream:ls1"`; with a mock whose close is held by a `TestLatch`, `await awaitLiveRelease(secondCallsTask)` does not return before the latch opens.
  - `aNewSessionOnTheSameStreamIdIsReleasedAgain`: stop session `p1` (stream `ls1`), `reportStart` a second live info `p2` with the SAME `ls1`, stop it → two `"stopped"`, two `"closeLiveStream:ls1"`.
  - `awaitLiveReleaseReturnsOnceClosed`: after `await awaitLiveRelease(reportStop(...))` the log already holds `"closeLiveStream:ls1"` (no `drain`); with a mock whose close never returns, it comes back within `liveReleaseTimeout` + 1 s.
  - `backgroundProgressCarriesNoPositionWhenLive`.
  The order « close, then negotiate » inside `navigateToEpisode` is NOT unit-testable; it is proven on the server log in Task 11 step 2.
- [ ] **Step 3: Run, expect failures.**
- [ ] **Step 4: Implement** the reporter change, the ordered zap in `navigateToEpisode` and the two releases on its stale guards.
- [ ] **Step 5: Run, expect `✔ Suite` for the reporter suite, no regression.**
- [ ] **Step 6: Checkpoint.**

### Task 5: Live behaviour in the presenter — stop, retry, pause, wake

**Files:**
- Modify: `Shared/Screens/VideoPlayer/VLCStreamPresenter.swift` (both `PlaybackEndPolicy.decide` calls :5709 :4759; `handlePlaybackError` :5980; `reResolveAndResume` :6295; `giveUpAfterSpentRecovery` :1317; `handleFailedEpisodeNav` :5277; `enginePlay` / `enginePause` :996–997 and the two direct `player.pause()` at :1316 :6490; the resume seek :6477; the audio-switch re-anchor :4097; the hardware-keyboard arrows :5503; `attachLateSubtitles` :4805; `fetchSegments` / `fetchChapters` calls)
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings`
- Test: none new (rules tested in Task 3, wiring checked in Task 11)

**Interfaces:**
- Consumes: `LivePlaybackPolicy`, `PlaybackEndPolicy.decide(isLive:)`, Task 4's ordered stop.
- Produces, inside the view controller: `private var isLive: Bool { info.isLive }`, `private var liveDidRenegotiate = false`, `private var liveReopenInFlight = false`, `private var livePausedAt: Date?`, and `private func reopenLive(reason: String)` — Task 4's ordered zap for the CURRENT channel (`beginOpenLoading()` first, stop, await the release, negotiate, open), keeping previous / next as they are; it sets `liveReopenInFlight` for its duration. **When its negotiation throws** (the likely outcome of a dead source: `beginOpenLoading()` has already silenced the end gate, so nothing else would ever fire), it clears `liveReopenInFlight`, ends the loading state and goes straight to the « La chaîne ne répond plus » alert — no second attempt, no spinner left turning. `navigateToEpisode` resets `liveDidRenegotiate = false`; so does the 1 s progress tick once the re-opened stream has played 30 s.
- Strings: `player.live.unresponsive.title` = « La chaîne ne répond plus », `player.live.retry` = « Réessayer », `player.live.close` = « Fermer », `player.live.badge` = « EN DIRECT », `player.live.opening` = « Ouverture de %@… », `player.live.zapFailed` = « Impossible d'ouvrir %@ ».

- [ ] **Step 1: Add the string keys** in the three languages and run `python3 scripts/check-localization-parity.py`. This task adds no unit test: its rules were tested in Task 3, and what it wires is checked on the bench (Task 11 steps 4 and 5).
- [ ] **Step 2: Wire the presenter.**
  - Pass `isLive: isLive` at both `decide` call sites.
  - `handlePlaybackEnded` is left alone: with Task 3, `decide` never answers `.ended` for a live stream, and that is its only caller (:5728).
  - `handlePlaybackError`: a live branch before `PlaybackRetryPolicy.decide`, on `failureAction(didRenegotiate:reopenInFlight:alertShowing:)`. `.ignore` → return. `.renegotiate` → `liveDidRenegotiate = true; reopenLive(reason:)`. `.giveUp` → `reporter?.reportStop()` (the latched close of Task 4), then an alert titled `player.live.unresponsive.title` with « Réessayer » (`liveDidRenegotiate = false; reopenLive`) and « Fermer » (`closePlayer(.system)`). No « Lecture impossible », no diagnostics upload. `giveUpAfterSpentRecovery` (:1317) lands in the same branch when live.
  - **One fork for every « re-open at the held position »**: at the top of `reResolveAndResume` (:6295), inside its `reResolve.begin()` / `end()` gate so the watchdogs stand down, `if isLive { reopenLive(reason:); return true }`. That one line covers the wake, the route change, the picture-stall and the feed-stall rebuilds — and it matters on a one-stream tuner, because the regular path negotiates the new stream BEFORE releasing the old one (:6331 then :6411).
  - `handleFailedEpisodeNav` (:5277), when live: the old channel is already closed, so its manual branch must not re-send `reportStart`; show the toast `player.live.zapFailed` with the channel's name and `reopenLive` the channel that was playing — once: if that re-open fails too, it ends on the alert above, never back in `handleFailedEpisodeNav`.
  - `enginePause` and the two direct `player.pause()` (:1316, :6490) stamp `livePausedAt`; `enginePlay` asks `resumeAction(pausedFor:)` and calls `reopenLive` on `.reopenAtLiveEdge`.
  - No seek on a live stream: the resume seek (:6477), the audio-switch re-anchor (:4097) and the hardware-keyboard arrows (:5503) are skipped when live.
  - `attachLateSubtitles`, `fetchSegments`, `fetchChapters` and the next-up card are skipped when live. (`rememberForTitle` already returns on a transcode, :4546 — nothing to add.)
  - PiP: the system's own ±10 s and pause go through SwiftVLC, not through `seeks` / `enginePause`. Not readable from the code: checked on a real iPhone at the owner's tests, listed as unverified until then.
- [ ] **Step 3: Run the full iOS suite, expect no `✘`.**
- [ ] **Step 4: Checkpoint.**

### Task 6: A channel always opens in the VLC presenter; the Debug entry

**Files:**
- Create: `Shared/Screens/VideoPlayer/PlayerEngineChoice.swift`
- Modify: `Shared/Screens/VideoPlayerView.swift` (:118–203), `Shared/ViewModels/VideoPlayerCoordinator.swift` (:47–138), `Shared/Screens/PlayLink.swift` (pass-through), `Shared/Screens/VideoPlayer/VLCStreamPresenter.swift` (`init` :63, the VC `init` :751)
- Create: `Shared/Screens/Settings/LiveChannelsTrialScreen.swift`
- Modify: `Shared/Screens/Settings/SettingsScreen.swift` + `+iOS.swift` + `+tvOS.swift` (Debug category), `Shared/Screens/MediaDetailScreen.swift` (`consumeIntentPlaybackRequest` :1298), `Resources/*/Localizable.strings`
- Test: `Tests/CinemaxKitTests/LivePlaybackPolicyTests.swift` (extend)

**Interfaces:**
- Produces:
  ```swift
  enum PlayerEngineChoice {
      /// The engine to NEGOTIATE with — the user's setting.
      static func negotiationEngine(forceNative: Bool) -> VideoPlaybackEngine
      /// The presenter to OPEN, once the negotiation answered.
      /// `openedAsChannel`: the caller passed a channel provider. A channel whose
      /// source forgot `isInfiniteStream` still got a VLC-shaped answer (Task 1).
      static func presenterEngine(forceNative: Bool, isLive: Bool, openedAsChannel: Bool) -> VideoPlaybackEngine
  }
  ```
  `VLCStreamPresenter.init`, `VideoPlayerView.init`, `VideoPlayerCoordinator.play` and `PlayLink` gain `liveChannels: LiveChannelProvider? = nil`.
- `LiveChannelsTrialScreen`: a plain list of `getLiveTvChannels` (number, name, current programme), each row a `PlayLink` built with `LiveChannelNavigation.build` and `liveChannels` = a closure re-fetching the list. Reached from a Debug-category row « Chaînes (essai) » (`settings.debug.liveChannels`), iOS and tvOS. Empty list → `EmptyStateView`.
- Inbound « Lire sur… »: the route through `MediaDetailScreen` stays. In `consumeIntentPlaybackRequest`, AFTER its age-cap guard (:1316), a `.tvChannel` item awaits `getLiveTvChannels` (the navigator is synchronous and both entry points take previous / next up front), then plays with the same navigator and provider; if that fetch fails the channel still plays, without zapping. The modal fiche dismisses itself when that player closes — a channel has no fiche. The spec's « straight to the player » is met this way rather than by a second route: Task 10 records it.

- [ ] **Step 1: Write the failing test** `aChannelOpensInVLC`: `presenterEngine(forceNative: true, isLive: true, openedAsChannel: false)` == `.vlc`; `(true, false, true)` == `.vlc`; `(true, false, false)` == `.native`; `(false, false, false)` == `.vlc`; `negotiationEngine(forceNative: true)` == `.native`.
- [ ] **Step 2: Implement.** Both call sites negotiate first with `negotiationEngine`, then branch on `presenterEngine(forceNative:isLive: info.isLive, openedAsChannel: liveChannels != nil)` (Task 1 already returns a VLC-shaped answer for a channel whatever the engine asked). On tvOS the native branch at :121 moves behind the same test.
- [ ] **Step 3: Run the iOS suite, then build tvOS** (`xcodebuild build -scheme CinemaxTV …`), expect `** BUILD SUCCEEDED **`.
- [ ] **Step 4: Play « Banc Direct » on the bench** (`~/jf-bench/livehls/start.sh`, simulator 100C3BBA, Debug → « Chaînes (essai) »), once with the native engine selected. Expect picture and sound in the VLC HUD. Note the order the list comes back in.
- [ ] **Step 5: The same on Jellyfin 12** (`jf12-spike`, port 8196, after adding the same M3U tuner and guide there) — the spec wants 12 run before the playback work goes further, so a negotiation difference shows now and not in Task 11.
- [ ] **Step 6: Checkpoint.**

### Task 7: The live HUD on iOS — regular and table mode

**Files:**
- Modify: `Shared/Screens/VideoPlayer/VLCStreamPresenter.swift` (`buildIOSTransport` :2290, `makeRegularHUDConstraints` :2443, `makeTabletopHUDConstraints` :3580, `applyHUDStyle` :3659, `refreshTabletopValues` :3724, `refreshEpisodeButtons`, the gesture recognisers for double-tap seek and hold-to-speed)
- Modify: `Shared/Screens/VideoPlayer/PlayerAccessibility.swift`, `NowPlayingInfoController.swift` (:50), `RemotePlaystateRouter` consumer in the presenter, `Resources/*/Localizable.strings`
- Test: `Tests/CinemaxKitTests/LivePlaybackPolicyTests.swift` (extend)

**Interfaces:**
- Consumes: `LivePlaybackPolicy.programProgress`, the current `LiveChannel` (from the provider, refreshed on open and on each zap).
- Produces: `private func applyLiveMode()` called at open and after each `navigateToEpisode`; `private var liveBadge: UILabel`, `private var liveProgress: UIProgressView`, `private var channelLogoView: UIImageView` and `private var openingLabel: UILabel` (each present in BOTH constraint sets; `setLoading` drives a spinner only today, :1003, so the opening label is a new view beside it); `NowPlayingInfoController.attach(itemId:title:subtitle: String? = nil, durationSeconds:isLive: Bool = false)` setting `MPNowPlayingInfoPropertyIsLiveStream`, and its `update(elapsed:duration:rate:)` (:75) publishing neither elapsed nor duration when live; `private func refreshLiveProgramme()` re-reading the channel from the provider.
- Live mode: `slider`, `timeLabel`, `durationLabel`, `skipBackButton`, `skipFwdButton`, `speedButton`, `chaptersButton`, the chapter strip and `skipButton` are hidden; double-tap seek and hold-to-speed do nothing; `prevButton` / `nextButton` keep their place and carry the labels « Chaîne précédente » / « Chaîne suivante »; the title is the channel's logo (through `AuthenticatedImageFetch`, the name alone when there is none) + `LiveChannelNavigation.title`, the programme title beneath, and Now Playing shows the same two lines; `liveBadge` shows « EN DIRECT » in accent; `liveProgress` shows `programProgress` (hidden when nil) with the start and end times beside it, formatted with `loc.locale`; an inbound Playstate seek is ignored; `openingLabel` reads `player.live.opening` with the channel name while a channel opens. `refreshLiveProgramme` runs at open, after each zap, and once at the current programme's `programEnd` (a one-shot timer re-armed each time; every 60 s when there is no guide), bypassing the 60 s list cache when the cached programme has ended — a title is never shown past its end.

- [ ] **Step 1: Write the failing test** `liveHidesTheSeekControls` against a small pure helper `LivePlaybackPolicy.hiddenControls(isLive:) -> Set<PlayerControl>` (enum `PlayerControl { scrub, time, skipBack, skipForward, speed, chapters, skipSegment, nextUp }`): all eight when live, empty otherwise. `applyLiveMode` reads this set, so both constraint sets hide the same controls.
- [ ] **Step 2: Implement** the helper and `applyLiveMode` for both constraint sets, the VoiceOver strings, Now Playing.
- [ ] **Step 3: Run the iOS suite.**
- [ ] **Step 4: Look at it** on 100C3BBA (landscape) and on the Duo 29BF9705 in table mode (`debug.simulateTabletop` + `player.tabletopHUDLocked`), against boards `P-iPhone` and `P-Duo`: screenshots of the HUD with and without a guide (remove the guide's programmes by picking « Banc Ciné » after its last slot, or regenerate `guide.xml`). Largest Dynamic Type must not clip the title.
- [ ] **Step 5: Checkpoint.**

### Task 8: The live HUD on Apple TV

**Files:**
- Modify: `Shared/Screens/VideoPlayer/VLCStreamPresenter.swift` (`HiddenHUDIntent` :2597, `hiddenHUDIntent(for:)` :2599, `pressesBegan` :2623, `buildTVTransport` :2739, `buildInfoPanel` :2881)
- Test: `Tests/CinemaxKitTests/LivePlaybackPolicyTests.swift` (extend, `#if os(tvOS)`)

**Interfaces:**
- Produces: `HiddenHUDIntent` and its mapping become `internal` (they are `private` today, and a test cannot build a `UIPress`): `static func hiddenHUDIntent(pressType: UIPress.PressType?, keyCode: UIKeyboardHIDUsage?, isLive: Bool) -> HiddenHUDIntent`, the `UIPress` overload forwarding to it with the keyboard mapping of :2607. `HiddenHUDIntent` gains `.zapPrevious`, `.zapNext` and `.revealWithChannels`. When live: `.upArrow` → `.zapPrevious`, `.downArrow` → `.zapNext`, left / right → `.revealOnly` (no skip), `.select` → `.revealWithChannels` (the info bar and the strip, per the spec; play / pause stays on the remote's own button); when not live, today's mapping.
- Live mode: `tvScrub` is replaced by the programme progress (not focusable), `tvSpeedButton` and the speed / delay entries that need a seekable stream are hidden from the info panel, `tvPrevButton` / `tvNextButton` zap.

- [ ] **Step 1: Write the failing test** `hiddenHUDArrowsZapOnLive` (`#if os(tvOS)`): the five live mappings above, plus the unchanged non-live ones (`.select` → `.playPause`, up / down → `.revealOnly`).
- [ ] **Step 2: Implement.**
- [ ] **Step 3: Run the tvOS suite**, expect `✔ Test run with` N > 0 and the new test.
- [ ] **Step 4: Look at it** on the Apple TV simulator against board `P-TV`: up / down with the HUD hidden zaps; Menu closes the player.
- [ ] **Step 5: Checkpoint.**

### Task 9: The « Chaînes » panel

**Files:**
- Modify: `Shared/Screens/VideoPlayer/VLCStreamPresenter.swift`
- Create: `Shared/Screens/VideoPlayer/LiveChannelPanel.swift` (SwiftUI list hosted like the existing option panels)
- Modify: `Resources/*/Localizable.strings`, `PlayerAccessibility.swift`

**Interfaces:**
- Consumes: `LiveChannelProvider`, `LiveChannelNavigation`, `navigateToEpisode`.
- Produces: `struct LiveChannelPanel: View { let channels: [LiveChannel]; let currentId: String; let onPick: (LiveChannel) -> Void }`; an iOS button `channelsButton` (« Chaînes », `list.bullet`) present in both constraint sets and shown only when live with a provider; on tvOS a click with the HUD shown offers the strip as the first focusable row.
- Placement: right side on iPhone landscape and iPad; the lower deck on a Duo in table mode; a strip above the control bar on Apple TV. Each row: number, logo, name, programme title, progress. The current channel is marked with the accent. Picking a row closes the panel and zaps. Menu on tvOS closes the strip first, then the player — in the presenter's own `handleMenu` (:2942), which is where the player routes Menu; `TVBackCoordinator` is not involved inside it. The panel reloads its list on each opening (60 s cache).

- [ ] **Step 1: Implement the view and its three placements.**
- [ ] **Step 2: Run the iOS suite and build tvOS.**
- [ ] **Step 3: Look at it** against boards `P-Zap`, `P-Duo`, `P-TV`; with VoiceOver, each row reads « chaîne, programme ». Run the `tvos-focus-reviewer` and `accessibility-reviewer` agents on the diff and fix what they confirm.
- [ ] **Step 4: Checkpoint.**

### Task 10: Rules

**Files:**
- Create: `docs/rules/live-tv.md`
- Modify: `Shared/Screens/VideoPlayer/CLAUDE.md`, `Packages/CinemaxKit/CLAUDE.md`, `Shared/Screens/CLAUDE.md` (owner of the new screens), root `CLAUDE.md` (the area table row and the project tree only), `docs/rules/remote-control.md` (a channel has no fiche: the modal one dismisses itself when the player closes)

- [ ] **Step 1: Write the RULEs** this PR creates, one line each with its test: no `mediaSourceID` and no static fallback for a channel; live = `isInfiniteStream`; a channel always in VLC; the reporter closes the live stream and a zap awaits it; a live stop is never an end; every re-open is at the live edge; one channel order.
- [ ] **Step 2: `ls -l CLAUDE.md`** — the root file stays under 45 KB.
- [ ] **Step 3: Checkpoint.**

### Task 11: Acceptance on the bench

- [ ] **Step 1: Zap time, Jellyfin 10.11** (`jf-bench`, simulator 100C3BBA, `~/jf-bench/livehls/start.sh`). Zap ten times between the two channels with the HUD buttons. Measure each zap from the tap to the first picture in the app log (`log stream --predicate 'subsystem == "com.cinemax"'`, the « ouvert en » line). **Target: median under 3 s.** No « retry » line may appear during a zap (the outgoing stream's stop read as a failure).
- [ ] **Step 2: Release.** A → B → A → B, then close:  `docker logs jf-bench 2>&1 | grep -iE 'live ?stream|consumer'`: each zap shows ONE close, and it precedes the next open; after closing the player the consumer count is 0.
- [ ] **Step 3: One stream only.** With the tuner's simultaneous-stream limit set to 1: ten zaps succeed; five zaps in two seconds (tvOS up / down) end on the last channel asked, count back to 0 after close.
- [ ] **Step 4: A cut.** `~/jf-bench/livehls/stop.sh` during playback: exactly one re-open attempt, then « La chaîne ne répond plus » within 30 s — no endless spinner —, never the next channel and never « Lecture impossible »; a zap towards the dead channel shows « Impossible d'ouvrir … » and ends the same way; « Réessayer » after `start.sh` plays again.
- [ ] **Step 5: Pause and wake.** A 5 s pause resumes in place; a 15 s pause re-opens at the live edge (the mire's clock jumps); lock the simulator for a minute during playback, unlock: it re-opens at the live edge with one close and one open on the server.
- [ ] **Step 6: Two viewers.** Two bench simulators on the same channel: one zaps away, the other keeps playing (a close must not take the shared tuner stream from it).
- [ ] **Step 7: The capped profile and the native engine.** A bench profile with an age cap gets a refusal from an inbound « Lire sur… », with no open on the server; with the native engine selected the channel plays in the VLC HUD.
- [ ] **Step 8: Jellyfin 12** (`jf12-spike`, port 8196): steps 1 to 4 again.
- [ ] **Step 9: Apple TV and Duo** simulators: open, zap, close; consumer count 0.
- [ ] **Step 10: If the zap median misses 3 s**, stop and report the numbers to the owner with the spec's fallback (the `stream.ts` remux with `LiveStreamId`, 1.5 s server-side in the spike) — a change of approach, not a silent addition.
- [ ] **Step 11: Full suites** iOS then tvOS, SwiftLint `--strict` with the baseline, `scripts/check-localization-parity.py`. Report the three numbers (zap median, consumer count after ten zaps, the same on 12) and what was not verified: a real device, a real tuner, PiP's system controls, « Reprendre ici » never offering a channel (its filter was not found in the code review of this plan — read `Shared/Entitlements` / the continuity code before claiming it).
