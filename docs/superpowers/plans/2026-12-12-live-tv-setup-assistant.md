# Live TV setup assistant (lot 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A three-step first-setup assistant for Live TV (channels → guide → summary) on iPhone, iPad and Apple TV, replacing the sources screen's empty state.

**Architecture:** A pure M3U probe (CinemaxKit) and a small device-side reader give an ADVISORY verdict on the typed address; the server's answer at « Tout ajouter » is the verdict. A pure step machine (`LiveTvSetupFlow`) holds the flow; an `@Observable` model (`LiveTvSetupModel`) runs it against the EXISTING `AdminLiveTvViewModel`, which gains two parameterised entry points. iOS shows a three-page sheet; tvOS shows three in-place settings pages.

**Tech Stack:** SwiftUI, Swift 6 strict concurrency, swift-testing, `URLSession.bytes`.

**Spec:** `docs/superpowers/specs/2026-12-12-live-tv-setup-assistant-design.md` (read it first, including « Calls made after the builder check » and « Measured on the bench »). Out of scope: the QR shortcut and the `jellyglass://` scheme (lot 2).

## Global Constraints

- Worktree `/Users/braillard/projets/perso/jellyfin/Cinemax-lib-hub`, branch `claude/library-hub-tab`. Run `git rev-parse --show-toplevel` before any git command. Never push, never open a PR. Never stage `_artifacts/`.
- Read before editing: root `CLAUDE.md`, `Shared/Screens/Settings/CLAUDE.md`, `Shared/Screens/Admin/CLAUDE.md`, `Shared/DesignSystem/CLAUDE.md`, `docs/rules/live-tv.md`, `Packages/CinemaxKit/CLAUDE.md`.
- Who sees the assistant: `LiveTvSettingsVisibility.canManage` only. Never Pro-gated.
- « Nothing configured » = `AdminLiveTvViewModel.isEmpty` (no source AND no guide). Otherwise the existing forms, untouched.
- An address is never logged, never stored outside the flow's memory, and is always SHOWN through `LiveTvSourceAddress.displayed`.
- The device-side read uses its OWN `URLSession(configuration: .ephemeral)` with `urlCache = nil`, `httpCookieStorage = nil`, `httpShouldSetCookies = false`; never the Jellyfin client, its token or its headers. Cap **8 MiB** (`8 * 1024 * 1024` bytes), timeout **10 s**, cancelled when the step is left.
- « N chaînes trouvées » only for a list read to its END; N = number of UNIQUE stream addresses.
- Only a body that was read and is not a list is an error under the field; a server path, a transport-security block, a timeout, the cap, any non-2xx status → « Le serveur vérifiera la liste à l'ajout ».
- Once the list is added it is never added a second time by the assistant.
- All strings through `loc.localized`, counts through `loc.counted` with a `.one` sibling in fr / en / de; `scripts/check-localization-parity.py` must pass. No hardcoded text. No grey `.primary` button; a short label rather than truncation.
- tvOS: in-place pages (no cover, no sheet), no « Coller », every state keeps one focusable control, Menu walks back one step.
- `@Observable` properties carry no `didSet`/`willSet`. Tests never write `UserDefaults.standard`, never sleep to wait for async work, and wrap iOS-only types in `#if os(iOS)`.
- New Swift files need `xcodegen generate` (the hook runs it); never edit `project.pbxproj` by hand. SwiftLint `--strict` with the baseline must stay clean.
- Verification per task: `set -o pipefail; xcodebuild test -project Cinemax.xcodeproj -scheme Cinemax -destination 'platform=iOS Simulator,id=62236A12-94BF-4587-B223-24B7817399BA' -skipPackagePluginValidation` and the same with `-scheme CinemaxTV` / `id=652A0C9E-3162-4978-AEE1-2B2E48205B61`, one after the other (never in parallel), reading `✔ Test run with N tests` and `** TEST SUCCEEDED **`. Never `-only-testing`.
- Simulators allowed for looking at the app: iPhone `100C3BBA-9C66-4671-85E5-31E6C7DDBE27`, iPad `B5858AA8-2DEA-4D27-AE0D-C327C5F5234A`, Apple TV `F4886AAA-D6B7-4BB1-8DED-9A495DB53E52`; always pass the UDID; never any other device. Bench server only (user « bench »); the bench token is read from `~/jf-bench/token` into an env variable, never printed or written.
- Commit per task, message in English, trailer `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **An address carrying credentials** (`get.php?username=…&password=…`): it must appear nowhere unmasked — summary, errors, logs, VoiceOver labels. Test in Task 4 (summary text) and Task 2 (no logging API takes the address).
2. **Guide fails after the list was added**, then the user goes back and presses the main button again: exactly ONE `addLiveTvM3USource` call in total. Test in Task 4.
3. **Guide saved, unreadable, and the rollback failed** (`unreadableStillListed`): no retry offered (a retry would add a second guide). Test in Task 4.
4. **A list larger than the cap, or a slow host**: verdict « server will check », no count, the flow continues. Test in Task 2.
5. **The assistant left while a call runs** (sheet dismissed, Menu on Apple TV, account switch): no crash, no write into a new session's screen, drafts of the existing forms untouched. Test in Task 3 (existing forms' flags unchanged) and looked at on device in Task 7.

---

### Task 1: M3U probe (pure, CinemaxKit)

**Files:**
- Create: `Packages/CinemaxKit/Sources/CinemaxKit/Models/M3UProbe.swift`
- Test: `Tests/CinemaxKitTests/LiveTvSetupTests.swift` (new file; suite `"Live TV setup: M3U probe"`)

**Interfaces — Produces:**

```swift
public struct M3UProbe: Sendable, Equatable {
    public struct Reading: Sendable, Equatable {
        public let channelCount: Int          // unique stream addresses
        public let guideAddress: String?      // first http(s) value of url-tvg / x-tvg-url
    }
    public init()
    /// One line of the list, without its line break. Order matters.
    public mutating func feed(_ line: String)
    /// The guide address as soon as the header line was fed (valid on a partial read).
    public var guideAddress: String? { get }
    /// `nil` = what was fed is not a list (no `#EXTM3U` first line and no `#EXTINF`).
    public var reading: Reading? { get }
    public static func read(_ text: String) -> Reading?   // splits on \n and \r\n, feeds every line
}
```

Rules: a BOM and surrounding whitespace on the first line are ignored; `#EXTM3U` and attribute names are matched case-insensitively; attribute values are read between double quotes; the header value is split on `,` and the first element that `LiveTvSourceAddress.validated` accepts AND that starts with `http://` or `https://` (case-insensitive) is kept; a stream address is a non-empty line not starting with `#`; a list with `#EXTINF` lines but no `#EXTM3U` header still counts as a list.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func countsUniqueStreamAddresses() {
    let r = M3UProbe.read("#EXTM3U\n#EXTINF:-1,Un\nhttp://h/a\n#EXTINF:-1,Deux\nhttp://h/b\n#EXTINF:-1,Bis\nhttp://h/a\n")
    #expect(r == .init(channelCount: 2, guideAddress: nil))
}
@Test func readsGuideHeaderBothSpellings() {
    #expect(M3UProbe.read("#EXTM3U url-tvg=\"https://g/x.xml\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == "https://g/x.xml")
    #expect(M3UProbe.read("#EXTM3U x-tvg-url=\"https://g/y.xml.gz\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == "https://g/y.xml.gz")
}
@Test func guideHeaderTakesFirstWebAddress() {
    #expect(M3UProbe.read("#EXTM3U url-tvg=\"guide.xml,https://g/1.xml,https://g/2.xml\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == "https://g/1.xml")
    #expect(M3UProbe.read("#EXTM3U url-tvg=\"/config/guide.xml\"\n#EXTINF:-1,A\nhttp://h/a")?.guideAddress == nil)
}
@Test func toleratesBomCrlfAndCase() {
    #expect(M3UProbe.read("\u{FEFF}#extm3u URL-TVG=\"https://g/x.xml\"\r\n#EXTINF:-1,A\r\nhttp://h/a\r\n") == .init(channelCount: 1, guideAddress: "https://g/x.xml"))
}
@Test func htmlOrEmptyIsNotAList() {
    #expect(M3UProbe.read("<!DOCTYPE html><html>…") == nil)
    #expect(M3UProbe.read("") == nil)
}
@Test func headerlessListStillCounts() {
    #expect(M3UProbe.read("#EXTINF:-1,A\nhttp://h/a\n")?.channelCount == 1)
}
@Test func headerOnlyIsAnEmptyList() {
    #expect(M3UProbe.read("#EXTM3U\n") == .init(channelCount: 0, guideAddress: nil))
}
@Test func guideAddressAvailableAfterHeaderOnly() {
    var p = M3UProbe(); p.feed("#EXTM3U url-tvg=\"https://g/x.xml\"")
    #expect(p.guideAddress == "https://g/x.xml")
}
```

- [ ] **Step 2: Run the iOS suite; expect a compile failure (`M3UProbe` unknown).**
- [ ] **Step 3: Implement `M3UProbe` as specified.**
- [ ] **Step 4: Run iOS then tvOS suites; expect `Suite "Live TV setup: M3U probe"` passing.**
- [ ] **Step 5: Commit** — `Live TV setup: a pure M3U probe (unique count, guide header)`.

---

### Task 2: Device-side list reader and its verdict

**Files:**
- Create: `Shared/Screens/Admin/LiveTv/LiveTvListReader.swift` (check how `AdminLiveTvViewModel.swift` is made available to tvOS — the tvOS page uses it — and place / gate the new file the same way)
- Test: `Tests/CinemaxKitTests/LiveTvSetupTests.swift` (suite `"Live TV setup: list verdict"`)

**Interfaces — Consumes:** `M3UProbe` (Task 1), `LiveTvSourceAddress.validated`.

**Produces:**

```swift
enum LiveTvListVerdict: Sendable, Equatable {
    case read(channels: Int, guideAddress: String?)   // read to its end
    case serverWillCheck(guideAddress: String?)        // the device cannot settle it
    case notAList                                      // read, and it is not a list
}

enum LiveTvListReadPolicy {
    /// `false` for a server path (`/config/…`, `C:\…`, `\\nas\…`): no request is made.
    nonisolated static func mayAttempt(_ validatedAddress: String) -> Bool
    nonisolated static let byteCap = 8 * 1024 * 1024
    nonisolated static let timeout: TimeInterval = 10
    /// What a finished attempt means.
    nonisolated static func verdict(status: Int?, probe: M3UProbe, reachedEnd: Bool, failed: Bool) -> LiveTvListVerdict
}

protocol LiveTvListReading: Sendable {
    func read(_ validatedAddress: String) async -> LiveTvListVerdict
}

struct LiveTvListReader: LiveTvListReading { init() }   // the URLSession one
```

`verdict` table: `failed` (any thrown error, cancellation, timeout) → `.serverWillCheck(guideAddress: probe.guideAddress)`; `status` outside 200…299 → `.serverWillCheck(guideAddress: nil)`; `reachedEnd == false` (cap hit) → `.serverWillCheck(guideAddress: probe.guideAddress)`; `reachedEnd` and `probe.reading == nil` → `.notAList`; otherwise `.read`.

`LiveTvListReader.read`: `mayAttempt` false → `.serverWillCheck(guideAddress: nil)` with no request; otherwise `session.bytes(for:)` with `timeoutInterval = timeout`, iterate `.lines`, feed the probe, count bytes (line UTF-8 count + 1) and stop at `byteCap`; `session.invalidateAndCancel()` at the end. No `Logger` call may interpolate the address or the error's URL (log `"list read failed"` with the error CODE only).

- [ ] **Step 1: Write the failing tests** (pure table + policy):

```swift
@Test func serverPathsAreNeverRequested() {
    #expect(!LiveTvListReadPolicy.mayAttempt("/config/livetv/list.m3u"))
    #expect(!LiveTvListReadPolicy.mayAttempt("C:\\tv\\list.m3u"))
    #expect(LiveTvListReadPolicy.mayAttempt("https://host/list.m3u"))
}
@Test func verdictTable() {
    var list = M3UProbe(); ["#EXTM3U url-tvg=\"https://g/x.xml\"", "#EXTINF:-1,A", "http://h/a"].forEach { list.feed($0) }
    var html = M3UProbe(); html.feed("<html>")
    #expect(LiveTvListReadPolicy.verdict(status: 200, probe: list, reachedEnd: true, failed: false) == .read(channels: 1, guideAddress: "https://g/x.xml"))
    #expect(LiveTvListReadPolicy.verdict(status: 200, probe: list, reachedEnd: false, failed: false) == .serverWillCheck(guideAddress: "https://g/x.xml"))
    #expect(LiveTvListReadPolicy.verdict(status: 200, probe: html, reachedEnd: true, failed: false) == .notAList)
    #expect(LiveTvListReadPolicy.verdict(status: 404, probe: html, reachedEnd: true, failed: false) == .serverWillCheck(guideAddress: nil))
    #expect(LiveTvListReadPolicy.verdict(status: 401, probe: M3UProbe(), reachedEnd: true, failed: false) == .serverWillCheck(guideAddress: nil))
    #expect(LiveTvListReadPolicy.verdict(status: nil, probe: M3UProbe(), reachedEnd: false, failed: true) == .serverWillCheck(guideAddress: nil))
}
@Test func capAndTimeoutValues() {
    #expect(LiveTvListReadPolicy.byteCap == 8_388_608)
    #expect(LiveTvListReadPolicy.timeout == 10)
}
@Test func readerSkipsServerPathWithoutNetwork() async {
    #expect(await LiveTvListReader().read("/config/livetv/list.m3u") == .serverWillCheck(guideAddress: nil))
}
```

- [ ] **Step 2: Run; expect compile failure.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run iOS then tvOS suites; both pass.**
- [ ] **Step 5: Real read, once, by hand** against the bench list served over HTTP (find the bench's stream host in `~/jf-bench/config/livetv/test.m3u`; serve a copy of that file from a throwaway `python3 -m http.server` on 127.0.0.1 started and stopped by you) from a temporary `@Test` you do NOT commit: expect `.read(channels: 2, guideAddress: nil)`. Report the observed value.
- [ ] **Step 6: Commit** — `Live TV setup: device-side list read, advisory verdict`.

---

### Task 3: Parameterised entry points on `AdminLiveTvViewModel`

**Files:**
- Modify: `Shared/Screens/Admin/LiveTv/AdminLiveTvViewModel.swift` (`add` ~l.279, `addGuide` ~l.357)
- Test: `Tests/CinemaxKitTests/LiveTvSetupTests.swift` (suite `"Live TV setup: view model entry points"`; reuse the mock client and helpers of `LiveTvAdminRefreshTests` in `LiveTvTabTests.swift`)

**Produces:**

```swift
enum SourceAddOutcome: Equatable {
    case added
    case invalid(LiveTvSourceAddress.Problem)
    case refused(message: String)          // already user-facing (« liste illisible » or mapped error)
}
enum GuideAddOutcome: Equatable {
    case added                             // includes « saved, linking failed » — the list's note says it
    case invalid(LiveTvSourceAddress.Problem)
    case failed(message: String, stillListed: Bool)   // stillListed = saved, unreadable, rollback failed
}
func addSource(address: String, name: String, tunerCount: Int,
               using apiClient: any AdminAPI, loc: LocalizationManager) async -> SourceAddOutcome
func addGuide(address: String, using apiClient: any AdminAPI, loc: LocalizationManager) async -> GuideAddOutcome
```

`addSource` does everything `add()` does after validation (the API call, `didAddSource = true`, `load`, `scheduleChannelRefresh`, `linkGuidesAfterSourceChange`, `isAdding`) but never reads or writes `draftAddress` / `draftName` / `draftTunerCount` / `addressProblem` / `addErrorMessage` / `showAddSheet`. `add()` becomes: call `addSource` with the drafts, map the outcome onto those fields exactly as today. Same split for the guide: `addGuide(address:…)` owns `guideAddStep`, the linker token, the rollback, `loadGuides`, `followGuideRefresh`; it never touches `draftGuideAddress` / `guideAddressProblem` / `addGuideErrorMessage` / `showAddGuideSheet`; a busy guide operation (`isGuideBusy`) returns `.failed(message: loc.localized("error.generic"), stillListed: false)`. `addGuide()` maps the outcome back. The behaviour of both existing forms must be unchanged — every existing test stays green untouched.

- [ ] **Step 1: Write the failing tests:** `addSource` success → `.added`, one `addLiveTvM3USource` call with the given values, `showAddSheet` and the drafts unchanged from sentinel values set before the call; unreadable list (`JellyfinError.liveTvSourceUnreadable`) → `.refused(message: loc.localized("admin.liveTv.add.unreadable"))`; `"ftp://x"` → `.invalid(.unsupported)` with zero API calls; `addGuide(address:)` success → `.added`; `getLiveTvGuideChannels` throwing `liveTvGuideUnreadable` with a working removal → `.failed(_, stillListed: false)` and one `removeLiveTvGuide`; same with the removal throwing → `.failed(_, stillListed: true)`; `showAddGuideSheet` and `draftGuideAddress` unchanged in all three.
- [ ] **Step 2: Run; expect compile failure.**
- [ ] **Step 3: Implement the split.**
- [ ] **Step 4: Run iOS then tvOS suites; all pass, including every pre-existing `Live TV admin…` suite.**
- [ ] **Step 5: Commit** — `Live TV admin: add a source / a guide by value, the forms' drafts untouched`.

---

### Task 4: Step machine and the model that runs it

**Files:**
- Create: `Shared/Screens/Admin/LiveTv/LiveTvSetupFlow.swift` (pure struct + `LiveTvSetupModel`)
- Test: `Tests/CinemaxKitTests/LiveTvSetupTests.swift` (suites `"Live TV setup: flow"`, `"Live TV setup: model"`)

**Consumes:** `LiveTvListVerdict`, `LiveTvListReading` (Task 2); `addSource` / `addGuide(address:)` and their outcomes (Task 3).

**Produces:**

```swift
struct LiveTvSetupFlow: Equatable {
    enum Step: Equatable { case channels, guide, summary, done }
    enum GuideChoice: Equatable { case address, none }
    enum Result: Equatable {
        case complete                      // list + guide
        case channelsOnly                  // « Sans guide » chosen
        case guideFailed(message: String)  // list added, guide not — retry offered
        case guideStillListed(message: String) // list added, unreadable guide still on the server — no retry
    }
    var step: Step = .channels
    var address = ""; var name = ""; var tunerCount = 0
    var verdict: LiveTvListVerdict?
    var guideAddress = ""; var guideChoice: GuideChoice = .address
    var guideWasFoundInList = false
    private(set) var sourceAdded = false
    var result: Result?

    mutating func channelsChecked(_ verdict: LiveTvListVerdict)   // .notAList stays on .channels; else → .guide, pre-fills guideAddress from the verdict when it is empty
    mutating func guideChosen(_ choice: GuideChoice)              // → .summary
    mutating func back()                                          // summary → guide; guide → channels unless sourceAdded (then stays); channels: no-op
    var canGoBack: Bool { get }
    mutating func sourceWasAdded()
    mutating func sourceWasRefused()                              // → .channels, verdict cleared
    mutating func finished(_ result: Result)                      // .complete/.channelsOnly/.guideStillListed → .done; .guideFailed stays on .summary
    /// What « Tout ajouter » must still do.
    var pendingWork: (addSource: Bool, addGuide: Bool) { get }
    /// The summary's lines, addresses masked through `LiveTvSourceAddress.displayed`.
    func summaryAddress() -> String
    func summaryGuideAddress() -> String?
}

@MainActor @Observable
final class LiveTvSetupModel {
    private(set) var flow = LiveTvSetupFlow()
    private(set) var isChecking = false
    private(set) var isAdding = false
    private(set) var addressProblem: LiveTvSourceAddress.Problem?
    private(set) var guideAddressProblem: LiveTvSourceAddress.Problem?
    private(set) var listError: String?        // under the address field (not a list / refused by the server)
    @ObservationIgnored private(set) var checkTask: Task<Void, Never>?

    init(reader: any LiveTvListReading = LiveTvListReader())
    func setAddress(_:) ; func setName(_:) ; func setTunerCount(_:) ; func setGuideAddress(_:)   // plain mutators
    func continueFromChannels(loc: LocalizationManager)          // validates, runs the reader in `checkTask`, then flow.channelsChecked
    func chooseGuide(_ choice: LiveTvSetupFlow.GuideChoice)       // validates the guide address when .address
    func back()                                                   // cancels a running check
    func addEverything(viewModel: AdminLiveTvViewModel, using apiClient: any AdminAPI, loc: LocalizationManager) async
    func continueWithoutGuide()                                   // after .guideFailed → finished(.channelsOnly)
    func cancel()                                                 // leaving the assistant: cancels the check
}
```

`addEverything`: reads `flow.pendingWork`; if `addSource`, calls `viewModel.addSource` — `.refused` → `flow.sourceWasRefused()` + `listError = message`, stop; `.invalid` → `addressProblem`, back to channels, stop; `.added` → `flow.sourceWasAdded()`. Then if the choice is `.none` → `finished(.channelsOnly)`. Else `viewModel.addGuide(address:)` — `.added` → `finished(.complete)`; `.failed(message, stillListed: false)` → `finished(.guideFailed(message:))`; `.failed(message, stillListed: true)` → `finished(.guideStillListed(message:))`; `.invalid` → `guideAddressProblem`, step `.guide`. Re-entrancy: ignored while `isAdding`.

- [ ] **Step 1: Write the failing tests.** Flow: the happy path reaches `.done` with `.complete`; `.notAList` stays on `.channels`; a verdict with a guide address pre-fills `guideAddress` and sets `guideWasFoundInList`, but never overwrites a non-empty one; `back()` from `.guide` after `sourceWasAdded()` stays on `.guide` and `canGoBack == false`; `pendingWork` is `(true, true)` before, `(false, true)` after `sourceWasAdded()`; `summaryAddress()` of `"http://u:p@host/get.php?username=a&password=b"` contains neither `"p@"` nor `"password"`. Model (mock client + a stub `LiveTvListReading` returning a fixed verdict, awaited through `checkTask`): **guide fails, user goes back to the guide step, fixes the address, adds again → `addLiveTvM3USource` called exactly once, `addLiveTvXmltvGuide` twice, result `.complete`**; **`stillListed: true` → result `.guideStillListed`, step `.done`, a second `addEverything` makes no call**; source refused → step `.channels`, `listError` set, `sourceAdded` false; « Sans guide » → zero guide calls, `.channelsOnly`; `continueWithoutGuide()` after `.guideFailed` → `.channelsOnly`, `.done`; the stub verdict `.serverWillCheck(guideAddress: nil)` still advances to `.guide`.
- [ ] **Step 2: Run; expect compile failure.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run iOS then tvOS suites; all pass.**
- [ ] **Step 5: Commit** — `Live TV setup: the step machine and the model that runs it`.

---

### Task 5: Strings, the iPhone / iPad sheet, and its entry

**Files:**
- Modify: `Resources/{fr,en,de}.lproj/Localizable.strings`
- Create: `Shared/Screens/Admin/LiveTv/LiveTvSetupAssistantSheet.swift` (iOS)
- Modify: `Shared/Screens/Admin/LiveTv/AdminLiveTvScreen.swift` (empty state l.28–38, sheets l.82–90)
- Test: `Tests/CinemaxKitTests/LiveTvSetupTests.swift` (suite `"Live TV setup: texts"`, `#if os(iOS)` where the type is iOS-only)

**Strings** (fr | en | de):

| Key | fr | en | de |
|---|---|---|---|
| `admin.liveTv.setup.start` | Configurer la TV | Set up TV | TV einrichten |
| `admin.liveTv.setup.step` | Étape %d sur 3 | Step %d of 3 | Schritt %d von 3 |
| `admin.liveTv.setup.channels.title` | Vos chaînes | Your channels | Deine Sender |
| `admin.liveTv.setup.channels.body` | Collez l'adresse de votre liste de chaînes (M3U). Elle vient de votre fournisseur. | Paste the address of your channel list (M3U). Your provider gives it to you. | Füge die Adresse deiner Senderliste (M3U) ein. Du bekommst sie von deinem Anbieter. |
| `admin.liveTv.setup.channels.body.tv` | Saisissez l'adresse de votre liste de chaînes (M3U). Elle vient de votre fournisseur. | Enter the address of your channel list (M3U). Your provider gives it to you. | Gib die Adresse deiner Senderliste (M3U) ein. Du bekommst sie von deinem Anbieter. |
| `admin.liveTv.setup.paste` | Coller | Paste | Einfügen |
| `admin.liveTv.setup.continue` | Continuer | Continue | Weiter |
| `admin.liveTv.setup.checking` | Lecture de la liste… | Reading the list… | Liste wird gelesen … |
| `admin.liveTv.setup.found` / `.one` | %d chaînes trouvées / %d chaîne trouvée | %d channels found / %d channel found | %d Sender gefunden / %d Sender gefunden |
| `admin.liveTv.setup.serverWillCheck` | Le serveur vérifiera la liste à l'ajout. | The server will check the list when it is added. | Der Server prüft die Liste beim Hinzufügen. |
| `admin.liveTv.setup.notAList` | Cette adresse ne renvoie pas une liste de chaînes. | This address does not return a channel list. | Diese Adresse liefert keine Senderliste. |
| `admin.liveTv.setup.advanced` | Options avancées | Advanced options | Erweiterte Optionen |
| `admin.liveTv.setup.guide.title` | Le guide des programmes | The programme guide | Der Programmführer |
| `admin.liveTv.setup.guide.body` | Le guide indique ce qui passe sur chaque chaîne. Son adresse (XMLTV) vient aussi de votre fournisseur. | The guide shows what is on each channel. Its address (XMLTV) also comes from your provider. | Der Programmführer zeigt, was auf jedem Sender läuft. Seine Adresse (XMLTV) kommt ebenfalls von deinem Anbieter. |
| `admin.liveTv.setup.guide.found` | Trouvé dans la liste | Found in the list | In der Liste gefunden |
| `admin.liveTv.setup.guide.none` | Sans guide | No guide | Ohne Programmführer |
| `admin.liveTv.setup.summary.title` | Récapitulatif | Summary | Zusammenfassung |
| `admin.liveTv.setup.summary.noGuide` | Aucun guide | No guide | Kein Programmführer |
| `admin.liveTv.setup.addAll` | Tout ajouter | Add everything | Alles hinzufügen |
| `admin.liveTv.setup.addGuideOnly` | Ajouter le guide | Add the guide | Programmführer hinzufügen |
| `admin.liveTv.setup.adding` | Ajout en cours… | Adding… | Wird hinzugefügt … |
| `admin.liveTv.setup.partial.title` | Chaînes ajoutées, guide non ajouté | Channels added, guide not added | Sender hinzugefügt, Programmführer nicht |
| `admin.liveTv.setup.partial.continue` | Continuer sans guide | Continue without a guide | Ohne Programmführer fortfahren |
| `admin.liveTv.setup.done.title` | La TV est prête | TV is ready | TV ist bereit |
| `admin.liveTv.setup.done.body` | Les chaînes apparaissent dans quelques secondes. | The channels appear in a few seconds. | Die Sender erscheinen in wenigen Sekunden. |
| `admin.liveTv.setup.done.close` | Terminé | Done | Fertig |

Reuse existing keys for the address problems, the tuner-count stepper (« Flux simultanés », « Illimité »), the name field, `action.retry`, `action.cancel`, and the guide-refresh progress / coverage lines (`guideRefreshLabel`, `guideCoverageMessage`) — look them up in `AdminLiveTvScreen.swift`'s existing sheets.

**Produces:** `struct LiveTvSetupAssistantSheet: View { init(viewModel: AdminLiveTvViewModel) }` — a standalone View with its own `@Environment` properties and `@State private var model = LiveTvSetupModel()`; and on the view model `var showSetupAssistant = false` plus `func beginSetup()` (sets it when `isEmpty` and nothing is in flight).

**Behaviour:**
- `AdminLiveTvScreen`: `emptyActionTitle` → `admin.liveTv.setup.start`, `onEmptyAction` → `viewModel.beginSetup()`; a third `.sheet(isPresented: $viewModel.showSetupAssistant)`. The toolbar « + » keeps `beginAdd()`.
- Sheet: `NavigationStack` with one page per `flow.step`, header « Étape n sur 3 », toolbar « Annuler » (hidden on `.done`). Step 1: `GlassTextField`-style address field (URL keyboard, no autocorrection, no capitalisation), a « Coller » button reading `UIPasteboard.general.string`, the problem / `listError` under the field, a `DisclosureGroup` « Options avancées » (name + the existing stepper), the accent button « Continuer » showing `admin.liveTv.setup.checking` while `isChecking`. Step 2: the verdict line on top (`found` via `loc.counted`, or `serverWillCheck`), the guide field with the « Trouvé dans la liste » caption when `guideWasFoundInList`, accent « Continuer », ghost « Sans guide ». Step 3: masked addresses, the count when known, accent « Tout ajouter » (or « Ajouter le guide » when `pendingWork.addSource == false`); on `.guideFailed` the partial title, the message, « Réessayer » and « Continuer sans guide ». `.done`: title, body, the view model's guide-refresh progress line and coverage note when a guide was added, « Terminé » (also shown for `.guideStillListed`, with its message above and no retry).
- `.interactiveDismissDisabled(model.isAdding)`; dismissal calls `model.cancel()`.
- Dynamic Type: follow `Shared/DesignSystem/CLAUDE.md`; buttons use `CinemaButton` styles (accent / ghost), never `.primary`.

- [ ] **Step 1: Tests** — every key of the table resolves in fr / en / de to a string different from its key; `loc.counted("admin.liveTv.setup.found", 1)` in French contains « 1 chaîne trouvée » and for 0 « 0 chaîne trouvée »; add the `.one` key to `PluralRuleTests`' list; `beginSetup()` sets `showSetupAssistant` only when `isEmpty`.
- [ ] **Step 2: Run; expect failures.**
- [ ] **Step 3: Add the strings, build the sheet, wire the screen.**
- [ ] **Step 4: Run `python3 scripts/check-localization-parity.py`, then iOS and tvOS suites.**
- [ ] **Step 5: Look at it** on iPhone `100C3BBA…` and iPad `B5858AA8…` against the bench. The bench already has a source and a guide: record them (ids, addresses) BEFORE anything, remove both through the app or the API to reach the empty state, run the whole assistant with the bench's own list path and guide path (server paths → « Le serveur vérifiera… »), then once with the list served over HTTP from 127.0.0.1 (→ « 2 chaînes trouvées »), once with a wrong guide address (→ partial state → retry), then restore the bench exactly as recorded and verify. Screenshot every step; say what you did not see.
- [ ] **Step 6: Commit** — `Live TV setup: the three-step assistant on iPhone and iPad`.

---

### Task 6: Apple TV pages

**Files:**
- Create: `Shared/Screens/Settings/LiveTvSetupTVPages.swift` (tvOS)
- Modify: `Shared/Screens/Settings/LiveTvSourcesTVPage.swift` (`Page` enum l.23, `body` switch l.72, empty state l.194, `focusPage`), `Shared/Screens/Settings/SettingsNavCoordinator.swift` only if a new reset is needed (the page enum already resets through `liveTvSourcesPage = nil`)
- Test: `Tests/CinemaxKitTests/LiveTvSetupTests.swift` (`#if os(tvOS)` suite `"Live TV setup: tvOS pages"`)

**Produces:** `LiveTvSourcesTVPage.Page` gains `case setup`; `struct LiveTvSetupTVPages: View { init(viewModel: AdminLiveTvViewModel, model: LiveTvSetupModel, onClose: @escaping () -> Void) }`. The `LiveTvSetupModel` is `@State` on `LiveTvSourcesTVPage` (it survives the page switch, like the view model). A pure helper for Menu:

```swift
enum LiveTvSetupTVBack {
    enum Action: Equatable { case stepBack, closeAssistant, ignore }
    nonisolated static func action(step: LiveTvSetupFlow.Step, canGoBack: Bool, isAdding: Bool) -> Action
}
```
`isAdding` → `.ignore`; `.channels` → `.closeAssistant`; `.done` → `.closeAssistant`; `canGoBack` → `.stepBack`; otherwise (`.guide` after the list was added) → `.closeAssistant`.

**Behaviour:**
- The list page's empty state gains an action row « Configurer la TV » (first in focus order when `isEmpty`), which sets `settingsNav.liveTvSourcesPage = .setup`. « Ajouter une source » stays.
- The three steps render in place inside the same page (no cover, no sheet), same texts as iOS with `channels.body.tv`, no « Coller ». Read how `form` / `guideForm` build their address field, focus (`addressFocusRequest`, `Field`) and the stepper, and reuse those builders or their pattern; read the finding of 12/12 on Menu and text fields in `Shared/Screens/Settings/CLAUDE.md` before choosing where Menu is handled, and follow the existing tvOS back routing (`TVBackPolicy` / `TVBackCoordinator`, `Shared/Navigation/CLAUDE.md`) the way the existing `.add` page does.
- Every state keeps one focusable control (while checking / adding: the button stays focusable and ignores presses). Default focus: the address field on steps 1 and 2 (when empty), the main button on step 3 and on `.done`.
- Leaving (`.closeAssistant`, or `closeSubPages` / `closeAccountScopedPages`) calls `model.cancel()`; an account change must not leave a model holding the previous account's addresses — reset it where the page's view model is reset for an account change (see suite `"Live TV sources page per account"`).

- [ ] **Step 1: Tests** — the `LiveTvSetupTVBack` table above, one `#expect` per row.
- [ ] **Step 2: Run tvOS; expect compile failure.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run iOS then tvOS suites.**
- [ ] **Step 5: Look at it** on Apple TV `F4886AAA…` against the bench (same record → empty → run → restore discipline as Task 5): first focus on each step, typing an address, Menu on each step, Menu during « Ajout en cours… », the partial state, `.done`, then the list showing the source and the guide. Screenshots; say what you did not see.
- [ ] **Step 6: Commit** — `Live TV setup: the assistant on Apple TV, in place`.

---

### Task 7: « Configurer » opens the assistant; rules and recette

**Files:**
- Modify: `Shared/Screens/Settings/LiveTvSettingsScreen.swift` (`LiveTvSettingsRoute`, l.46–52), `Shared/Screens/Settings/SettingsNavCoordinator.swift`, `Shared/Screens/Admin/LiveTv/AdminLiveTvScreen.swift`, `Shared/Screens/Settings/LiveTvSourcesTVPage.swift`
- Modify docs: `Shared/Screens/Settings/CLAUDE.md` (amend the « category only » RULE for this one case; the assistant's rules), `docs/rules/live-tv.md`, `docs/recette/live-tv.md` (new section « 12. Assistant de mise en place »)
- Test: `Tests/CinemaxKitTests/LiveTvSetupTests.swift` (suite `"Live TV setup: Configure route"`) and the existing `"Live TV settings route"` suite updated

**Produces:** `SettingsNavCoordinator.pendingLiveTvSetup: Bool` (plain `var`, cleared by `closeSubPages()` — set AFTER it in the route — and by `closeAccountScopedPages()`); `LiveTvSettingsRoute.open` sets it; a pure decision:

```swift
enum LiveTvSetupArrival {
    /// After the sources screen's first load.
    nonisolated static func opensAssistant(pending: Bool, isEmpty: Bool, canManage: Bool) -> Bool   // all three
}
```

**Behaviour:** « Configurer » still lands in Réglages → « TV en direct »; with the flag set, the app continues to the sources screen (iOS: push `AdminLiveTvScreen` from `LiveTvSettingsScreen` — read how the « Sources et guide » door navigates and drive the same state; tvOS: `liveTvSourcesPage = .list`), and once that screen's first `load` has finished it consumes the flag and, when `opensAssistant` is true, opens the assistant (`beginSetup()` / `.setup`). Something already configured → the flag is consumed and the user is simply on the sources screen.

- [ ] **Step 1: Tests** — `opensAssistant` truth table (true only for `(true, true, true)`); `LiveTvSettingsRoute.open` leaves `pendingLiveTvSetup == true`, `selectedCategory == .liveTV`; `closeAccountScopedPages()` clears it.
- [ ] **Step 2: Run; expect failures.**
- [ ] **Step 3: Implement, then update the three docs so they describe the code at HEAD** (who sees the assistant, the verdict rules, the 8 MiB / 10 s read, « never added twice », the tvOS in-place pages, the amended « Configurer » RULE; recette rows for each step, each verdict, the partial state, Menu on Apple TV, « Configurer » from the TV tab).
- [ ] **Step 4: Full verification** — parity script, SwiftLint `--strict` with the baseline (`scripts/check-swiftlint-baseline.py`), iOS suite, tvOS suite, `git diff --check`. Report the `✔ Test run with N tests` lines.
- [ ] **Step 5: Look at it** — with the bench emptied (record first, restore after): « Configurer » on the TV tab's empty state on iPhone and on Apple TV opens the assistant at step 1; with the bench configured, it lands on the sources list.
- [ ] **Step 6: Commit** — `Live TV setup: « Configurer » opens the assistant; rules and recette`.

---

## Not covered by this plan (say so in the final report)

- Jellyfin 12 behaviour of the add chain (measured on 10.11 only).
- The QR shortcut and `jellyglass://` (lot 2).
- VoiceOver, large Dynamic Type, EN / DE on screen, a real Siri Remote — to list as « not verified » unless looked at.
