import Foundation
import Observation
import CinemaxKit
import JellyfinAPI
import OSLog
#if os(iOS)
import Speech
import AVFoundation
#endif

/// Typed voice-search failures so user-facing copy lives in
/// Localizable.strings (localized at the view) instead of being hardcoded
/// English in the speech helper.
/// Result-type scope for the search filter chips. `all` keeps the original
/// movie+series+episode fan-out; the narrowed scopes constrain the server
/// `includeItemTypes` so the candidate set (and ranking) only sees that kind.
enum SearchScope: String, CaseIterable, Identifiable, Sendable {
    case all
    case movies
    case series

    var id: String { rawValue }

    var includeItemTypes: [BaseItemKind] {
        switch self {
        case .all:    [.movie, .series, .episode]
        case .movies: [.movie]
        case .series: [.series]
        }
    }

    var localizationKey: String {
        switch self {
        case .all:    "search.filter.all"
        case .movies: "search.filter.movies"
        case .series: "search.filter.series"
        }
    }

    /// What the Seerr section may list under this chip — people and
    /// collections are already dropped by the decoder.
    var seerrKinds: Set<SeerrMediaKind> {
        switch self {
        case .all:    [.movie, .tv]
        case .movies: [.movie]
        case .series: [.tv]
        }
    }
}

enum VoiceSearchPermissionError: Sendable {
    case microphoneDenied
    case speechRecognitionDenied
    case recognizerUnavailable

    var localizationKey: String {
        switch self {
        case .microphoneDenied: "search.voice.microphoneDenied"
        case .speechRecognitionDenied: "search.voice.speechDenied"
        case .recognizerUnavailable: "search.voice.unavailable"
        }
    }
}

// MARK: - Speech Recognition Helper (iOS only)

#if os(iOS)
/// Wraps SFSpeechRecognizer + AVAudioEngine outside of @Observable to avoid
/// Sendable issues with Swift 6 strict concurrency.
@MainActor
final class SpeechRecognitionHelper {
    private var speechRecognizer: SFSpeechRecognizer? = SFSpeechRecognizer(locale: Locale.current)
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()

    /// Auto-stops capture once the user goes quiet. Buffer-based recognition
    /// never reports `isFinal` on its own (that only happens after `endAudio()`),
    /// so we restart this timer on every partial transcript and stop when it fires.
    /// `silenceTimeout` is the gap-between-words cutoff; `initialTimeout` is the
    /// longer grace before the FIRST word — server-side recognition
    /// (`requiresOnDeviceRecognition = false`) has network latency, and the short
    /// timeout armed up front would kill the session before any transcript landed.
    private var silenceTimer: Task<Void, Never>?
    private let silenceTimeout: Duration = .milliseconds(1500)
    private let initialTimeout: Duration = .seconds(5)

    var onTranscript: ((String) -> Void)?
    var onStopped: (() -> Void)?
    var onPermissionError: ((VoiceSearchPermissionError) -> Void)?

    func requestPermissionsAndStart() {
        Task { @MainActor [weak self] in
            // RULE — the TCC permission callbacks (SFSpeechRecognizer /
            // AVAudioApplication) fire on TCC's own background dispatch queue. If
            // the completion closure lives in a `@MainActor` context it inherits
            // that isolation, and Swift 6 inserts an executor assertion at the
            // block's entry (`_swift_task_checkIsolatedSwift`) which traps with
            // `dispatch_assert_queue_fail` ("Block was expected to execute on
            // queue"). Bridging through `nonisolated static` continuation helpers
            // means the callback runs with NO actor isolation to assert — we only
            // hop back to the MainActor here, after `await`. Same root cause as the
            // `MPMediaItemArtwork` rule in CLAUDE.md.
            let speechStatus = await SpeechRecognitionHelper.requestSpeechAuthorization()
            guard let self else { return }
            guard speechStatus == .authorized else {
                self.onPermissionError?(.speechRecognitionDenied)
                return
            }
            let micGranted = await SpeechRecognitionHelper.requestRecordPermission()
            guard micGranted else {
                self.onPermissionError?(.microphoneDenied)
                return
            }
            self.startListening()
        }
    }

    /// `nonisolated` so the underlying TCC completion handler executes outside any
    /// actor — see the isolation RULE in `requestPermissionsAndStart`.
    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func requestRecordPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func startListening() {
        recognitionTask?.cancel()
        recognitionTask = nil

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            onPermissionError?(.recognizerUnavailable)
            return
        }

        let audioSession = AVAudioSession.sharedInstance()
        do {
            // `.duckOthers` is invalid on the `.record` category and makes
            // `setCategory` throw on some routes; the recommended speech-capture
            // setup is `.record` + `.measurement` with no mix options.
            try audioSession.setCategory(.record, mode: .measurement, options: [])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            onPermissionError?(.recognizerUnavailable)
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = false
        recognitionRequest = request

        // `installTap` raises an uncatchable Obj-C `NSException`
        // (`IsFormatSampleRateAndChannelCountValid`) when the input format has a
        // zero sample rate / channel count — which happens if the audio route
        // hasn't settled after activating the session. Validate first and bail
        // gracefully instead of crashing the app.
        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            recognitionRequest = nil
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            onPermissionError?(.recognizerUnavailable)
            return
        }

        // The tap fires on libAudio's real-time render thread. Capture the request
        // directly (NOT `self`, whose stored properties are @MainActor-isolated) and
        // mark the closure `@Sendable` so it stays nonisolated — otherwise it
        // inherits @MainActor and traps with `dispatch_assert_queue_fail` off-main.
        // `append(_:)` is thread-safe; `nonisolated(unsafe)` lets the non-Sendable
        // request cross into the @Sendable closure.
        nonisolated(unsafe) let tapRequest = request
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { @Sendable buffer, _ in
            tapRequest.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            stop()
            return
        }

        // Same isolation rule: the result handler is invoked on a background queue.
        // `@Sendable` keeps it nonisolated; pull out the Sendable values here, then
        // hop to the MainActor to touch UI state. (`@MainActor` classes are Sendable,
        // so `[weak self]` is a legal capture in a @Sendable closure.)
        recognitionTask = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                guard let self else { return }
                // Ignore empty transcripts: when `endAudio()` finalizes on stop, the
                // recognizer can emit a final result with an EMPTY formatted string —
                // forwarding it would wipe `searchText` (and the results) the instant
                // the mic turns off.
                if let transcript, !transcript.isEmpty {
                    self.onTranscript?(transcript)
                    self.bumpSilenceTimer(after: self.silenceTimeout)   // gap between words
                }
                if failed || isFinal { self.stop() }
            }
        }

        // Longer grace before the first transcript so server-recognition latency
        // doesn't trip the cutoff; an empty session still auto-stops after this.
        bumpSilenceTimer(after: initialTimeout)
    }

    /// (Re)starts the silence countdown. Each new transcript pushes it back; when
    /// it elapses with no further speech we stop and the field keeps the result.
    private func bumpSilenceTimer(after timeout: Duration) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        silenceTimer?.cancel()
        silenceTimer = nil
        // `stop()` can arrive from three sources (silence timer, final result, or a
        // manual tap). Bail if we've already torn down so `onStopped` fires once and
        // we don't `removeTap` a bus that no longer has one.
        guard audioEngine.isRunning || recognitionRequest != nil else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        onStopped?()
    }
}
#endif

// MARK: - ViewModel

private let logger = Logger(subsystem: "com.cinemax", category: "Search")

@MainActor @Observable
final class SearchViewModel {
    var searchText = ""
    var results: [BaseItemDto] = []

    /// Persons matching the query, shown as a portrait row above the poster
    /// grid. Populated only in the `.all` scope. The row is drawn only when this
    /// is non-empty, which makes a failed person fetch degrade to "no row"
    /// rather than to an error state — see `search(using:)`.
    var personResults: [BaseItemDto] = []
    var isSearching = false
    var hasSearched = false
    /// True when the last search failed to reach the server (every term fetch
    /// threw) rather than legitimately returning zero matches — lets the view
    /// show a retryable error state distinct from the "no results" empty state.
    var searchFailed = false

    /// The query `results` answers — not the field's text, which has moved on
    /// while the next search runs under the results still on screen.
    private(set) var searchedQuery = ""

    /// Active result-type filter (All / Movies / Series). Changing it re-runs
    /// the current query — the screen fires `search(using:)` from `.onChange`.
    var scope: SearchScope = .all

    /// Most-recent-first queries shown as chips on the empty search screen —
    /// the ACTIVE server's list (`SearchHistoryStore`). Mutate only through
    /// `loadHistory(forServer:)` / `recordRecentSearch` / `clearRecentSearches`
    /// (explicit-mutator pattern — see the `@Observable`+`didSet` RULE). Empty
    /// until the screen calls `loadHistory(forServer:)`: the view model is built
    /// before the screen knows which server it is on, and loading a guess would
    /// flash another server's chips.
    private(set) var recentSearches: [String] = []

    /// The server `recentSearches` belongs to. `nil` ⇒ not loaded yet, or no
    /// server active (legacy global list).
    private var historyServerId: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Points the history at `serverId`'s list, migrating the legacy global
    /// list into it first if that has never happened. Called by the screen on
    /// appear and on every server switch — cheap (one defaults read), and
    /// equality-guarded so a re-attach with nothing changed fires no render.
    func loadHistory(forServer serverId: String?) {
        loadHistory(serverId: serverId, accountKey: nil)
    }

    /// Multi-account: the list on screen is the ACCOUNT's (`accountKey`,
    /// `<serverId>|<userId>`), seeded once from its server's list; without an
    /// account it is the server's, as before.
    func loadHistory(serverId: String?, accountKey: String?) {
        SearchHistoryStore.migrateLegacyIfNeeded(into: serverId, defaults: defaults)
        SearchHistoryStore.migrateServerListIfNeeded(serverId: serverId, into: accountKey, defaults: defaults)
        let scope = accountKey ?? serverId
        historyServerId = scope
        let list = SearchHistoryStore.load(serverId: scope, defaults: defaults)
        if list != recentSearches { recentSearches = list }
    }

    // Voice search state (iOS only)
    var isListening = false
    var showPermissionAlert = false
    var permissionError: VoiceSearchPermissionError?

    /// Readable (not writable) outside the type so a test can await the
    /// debounced search instead of sleeping past the debounce.
    private(set) var searchTask: Task<Void, Never>?

    // MARK: Seerr — « Pas encore dans ta bibliothèque »

    /// The active account's Seerr, set by the screen. `nil` ⇒ no section.
    @ObservationIgnored var seerr: SeerrSession?
    /// Whether the Seerr section may load — `SeerrSession.isVisible` with the
    /// screen's Pro and network inputs, set by the screen. Read before the
    /// library fetch (TMDb ids are asked for only then) AND again once the
    /// results are written. Unwired, it answers `false`: fail closed.
    @ObservationIgnored var allowsSeerr: @MainActor () -> Bool = { false }
    /// `SeerrSession.loadSection`'s deadline — injectable for the tests.
    @ObservationIgnored var seerrDeadline: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(6)) }
    /// Below the library results, never above: `.loading` only once they are
    /// written. Read through `seerrSection(for:)`, which hides another
    /// account's section.
    private(set) var seerrSection: MissingSection<SeerrMissingTitle> = .hidden
    /// The Seerr account and generation `seerrSection` was loaded for.
    @ObservationIgnored private var seerrSnapshot: SeerrSession.Snapshot?

    /// The section to draw for the account Seerr serves right now
    /// (`SeerrSession.snapshot()`): another profile's never shows, even once
    /// that profile's own Seerr is connected.
    func seerrSection(for current: SeerrSession.Snapshot?) -> MissingSection<SeerrMissingTitle> {
        // Read FIRST, whatever the guard says: the view must observe the
        // section, or it never re-renders once the section changes.
        let section = seerrSection
        guard let current, current == seerrSnapshot else { return .hidden }
        return section
    }

    private func setSeerrSection(_ section: MissingSection<SeerrMissingTitle>, snapshot: SeerrSession.Snapshot?) {
        seerrSnapshot = snapshot
        if seerrSection != section { seerrSection = section }
    }

    #if os(iOS)
    private let speechHelper = SpeechRecognitionHelper()
    private var hasBoundSpeechCallbacks = false

    /// Binds the speech helper's callbacks once per view-model lifetime. Re-binding on
    /// every toggle is wasteful — old closures are replaced but their captured
    /// `appState` / `self` stack up briefly during tear-down, which the audit flagged
    /// as a latent leak. Guarding on `hasBoundSpeechCallbacks` keeps a single stable
    /// set of closures; `stop()` clears them on the helper side.
    func setupSpeechCallbacks(using appState: AppState) {
        guard !hasBoundSpeechCallbacks else { return }
        hasBoundSpeechCallbacks = true
        speechHelper.onTranscript = { [weak self] transcript in
            self?.searchText = transcript
            self?.search(using: appState)
        }
        speechHelper.onStopped = { [weak self] in
            self?.isListening = false
        }
        speechHelper.onPermissionError = { [weak self] error in
            // `toggleListening` flips `isListening` optimistically, before the TCC
            // prompts resolve. Every bail-out in the helper (speech denied, mic
            // denied, recognizer/session/audio-route unavailable) reports here and
            // returns WITHOUT reaching `stop()` — whose idempotency guard would
            // early-return before `onStopped` anyway, since nothing ever started.
            // So this is the single place that has to clear the flag, or the mic
            // pill keeps pulsing "listening" while nothing is recording.
            self?.isListening = false
            self?.permissionError = error
            self?.showPermissionAlert = true
        }
    }
    #endif

    // MARK: - Genre tiles

    /// Whose genre tiles these are. A switch of account or a new age limit
    /// changes it, and tiles built for another key are never drawn.
    struct GenreWallKey: Hashable, Sendable {
        let accountKey: String?
        let maxContentAge: Int
    }

    /// Kept for the session: the pictures do not change from one visit to the
    /// next. `needsRetry` after a failure (no tiles, no message) or a refresh:
    /// asked again when the screen comes back.
    private var genreWall: GenreWall?

    private struct GenreWall {
        let key: GenreWallKey
        let tiles: [SearchGenreTile]
        var needsRetry = false
    }

    /// The tiles to draw for `key`; `nil` while they load (placeholders), empty
    /// when there is nothing to show.
    func genreTiles(for key: GenreWallKey) -> [SearchGenreTile]? {
        guard let genreWall, genreWall.key == key else { return nil }
        return genreWall.tiles
    }

    /// ONE request for the whole wall (`SearchGenreWall.batchLimit` titles),
    /// through `getItems`, which applies the age limit: neither a genre nor a
    /// picture above it can come out.
    func loadGenres(for key: GenreWallKey, using appState: AppState) async {
        if let genreWall, genreWall.key == key, !genreWall.needsRetry { return }
        guard let userId = appState.currentUserId else { return }
        do {
            let items = try await appState.apiClient.getItems(
                userId: userId,
                includeItemTypes: [.movie, .series],
                sortBy: [.dateCreated],
                sortOrder: [.descending],
                limit: SearchGenreWall.batchLimit,
                enableTotalRecordCount: false,
                fieldSet: .genreArtwork
            ).items
            guard !Task.isCancelled else { return }
            genreWall = GenreWall(key: key, tiles: SearchGenreWall.tiles(from: SearchGenreWall.titles(from: items)))
        } catch {
            guard !Task.isCancelled else { return }
            logger.warning("Search genres fetch failed: \(error.localizedDescription, privacy: .public)")
            genreWall = GenreWall(key: key, tiles: genreTiles(for: key) ?? [], needsRetry: true)
        }
    }

    /// The catalogue changed (`.cinemaxShouldRefreshCatalogue`): the next
    /// `loadGenres` asks again. The tiles on screen stay meanwhile.
    func invalidateGenres() {
        genreWall?.needsRetry = true
    }

    // MARK: - Surprise Me

    /// Two specialized entry points (vs. one parameterized) so the `[BaseItemKind]`
    /// literal is captured locally — Swift 6 strict concurrency raises a "sending
    /// non-Sendable value" diagnostic when the array is built from a function
    /// parameter and sent across the actor boundary into the API call.
    func fetchRandomMovie(using appState: AppState) async -> BaseItemDto? {
        guard let userId = appState.currentUserId else { return nil }
        do {
            let response = try await appState.apiClient.getItems(
                userId: userId,
                includeItemTypes: [.movie],
                sortBy: [.random],
                limit: 1,
                enableTotalRecordCount: false
            )
            return response.items.first
        } catch {
            return nil
        }
    }

    func fetchRandomSeries(using appState: AppState) async -> BaseItemDto? {
        guard let userId = appState.currentUserId else { return nil }
        do {
            let response = try await appState.apiClient.getItems(
                userId: userId,
                includeItemTypes: [.series],
                sortBy: [.random],
                limit: 1,
                enableTotalRecordCount: false
            )
            return response.items.first
        } catch {
            return nil
        }
    }

    // MARK: Watched marks

    /// A title's mark or position changed (`.cinemaxItemUserDataChanged`): the
    /// results on screen take the server's, in place, the search not run again.
    func refreshUserData(using appState: AppState) async {
        let ids = results.compactMap(\.id)
        guard !ids.isEmpty, let userId = appState.currentUserId,
              let fresh = try? await appState.apiClient.getUserData(itemIds: ids, userId: userId) else { return }
        // On the results as they are NOW: another search may have answered.
        results = results.map { item in
            guard let id = item.id, let data = fresh[id] else { return item }
            var copy = item
            copy.userData = data
            return copy
        }
    }

    // MARK: Text search
    //
    // Input hygiene and the whole ranking path live in `LibrarySearchRanker` so
    // this screen and the App Intents entity query score candidates identically.

    /// Another account, or another age cap: what is on screen was let through
    /// for the previous one. It goes NOW, server there or not, and the query is
    /// asked again.
    func audienceChanged(using appState: AppState) {
        results = []
        personResults = []
        hasSearched = false
        searchedQuery = ""
        setSeerrSection(.hidden, snapshot: nil)
        search(using: appState)
    }

    func search(using appState: AppState) {
        searchTask?.cancel()
        let query = LibrarySearchRanker.sanitize(searchText)

        guard !query.isEmpty else {
            results = []
            personResults = []
            hasSearched = false
            searchFailed = false
            isSearching = false
            searchedQuery = ""
            setSeerrSection(.hidden, snapshot: nil)
            return
        }

        let api = appState.apiClient
        let includeItemTypes = scope.includeItemTypes
        let seerrKinds = scope.seerrKinds
        // The person row belongs to the unfiltered scope only — a type filter
        // that surfaces something other than the requested type isn't a filter.
        // Narrowed scopes don't even spend the request.
        let includePersons = scope == .all
        // The server the query runs against, captured NOW: a switch landing
        // while it is in flight must not file this query under the new server.
        // The list the query is filed under is the one on screen when it
        // started (the account's, or the server's without multi-account).
        let historyServer = historyServerId
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }

            guard let self else { return }
            guard let userId = appState.currentUserId else {
                self.isSearching = false
                return
            }
            // The field moved on without telling us: SwiftUI's `onChange` can
            // skip a value when several land in one burst (tvOS, four letters
            // in 25 ms: `search()` saw « dun », the field read « dune », and
            // the screen kept « dun »'s answer — recette 2026-11-10). The
            // debounce is over, so what the field holds NOW is the query.
            guard LibrarySearchRanker.sanitize(self.searchText) == query else {
                self.search(using: appState)
                return
            }
            // The TMDb ids cost bytes on every keystroke: asked for only when
            // the Seerr section is going to load.
            let withProviderIds = self.allowsSeerr()
            let seerr = withProviderIds ? self.seerr : nil
            let seerrSnapshot = seerr?.snapshot()
            let deadline = self.seerrDeadline
            self.isSearching = true

            // Two independent fetches, run concurrently. A failing person search
            // must never degrade the main result, so `searchFailed` — which
            // drives the retryable error screen — stays driven by the titles
            // alone; `rankPersons` swallows its own error into an empty array.
            async let titles = LibrarySearchRanker.rank(
                query: query, userId: userId, includeItemTypes: includeItemTypes,
                includeProviderIds: withProviderIds, api: api)
            async let persons: [BaseItemDto] = includePersons
                ? LibrarySearchRanker.rankPersons(query: query, userId: userId, api: api)
                : []

            // Seerr is asked at the same time as the library — only the
            // SUBTRACTION needs the library's answer — so its section lands
            // at max(library, Seerr), not library + Seerr. Still drawn only
            // once the results are written (`showSeerrSection`).
            async let candidates: MissingSection<SeerrSearchPage>? = Self.seerrCandidates(
                query: query, seerr: seerrSnapshot == nil ? nil : seerr, deadline: deadline)

            let outcome = await titles
            let people = await persons
            // Cancelled: the newer search — or the emptied field — owns
            // `isSearching`. Clearing it here switched the newer one's spinner
            // off and showed the genre tiles again between two letters.
            guard !Task.isCancelled else { return }
            // BEFORE the Seerr phase: the results are no longer « searching »
            // once the library has answered.
            self.isSearching = false
            self.results = outcome.items
            self.personResults = people
            self.searchFailed = outcome.failed
            self.hasSearched = true
            self.searchedQuery = query
            // Only remember queries that produced something — a typo midway
            // through "missio" shouldn't pollute the history, and the debounce
            // already collapses keystroke noise into the final query. A failed
            // fetch never records (the query may be perfectly valid).
            if !outcome.failed && !outcome.items.isEmpty {
                self.recordRecentSearch(query, serverId: historyServer)
            }
            // Without the TMDb ids nothing tells an owned title from a missing one.
            guard withProviderIds, !outcome.failed, self.allowsSeerr(), let seerr, let seerrSnapshot,
                  seerr.isCurrent(seerrSnapshot) else {
                self.setSeerrSection(.hidden, snapshot: nil)
                return
            }
            self.setSeerrSection(.loading, snapshot: seerrSnapshot)
            let answer = await candidates
            // A newer search owns the section now.
            guard !Task.isCancelled else { return }
            await self.showSeerrSection(
                answer, query: query, owned: SeerrMissing.ownedTmdbIds(outcome.items), kinds: seerrKinds,
                snapshot: seerrSnapshot)
        }
    }

    /// Seerr's first page of matches for `query`, unfiltered (one element:
    /// `loadSection` hands back a list). `nil` session ⇒ nothing asked.
    private static func seerrCandidates(
        query: String, seerr: SeerrSession?, deadline: @escaping @Sendable () async throws -> Void
    ) async -> MissingSection<SeerrSearchPage>? {
        guard let seerr else { return nil }
        return await seerr.loadSection(deadline: deadline) { client, credential in
            [try await client.searchPage(query, page: 1, credential)]
        }
    }

    /// The Seerr matches the library lacks, under the library results.
    /// Silent: an error or the deadline hides the section, nothing says why
    /// (only Settings names Seerr). `nil` = the account moved: nothing of the
    /// answer is written, and the skeleton goes rather than wait for the next
    /// profile.
    ///
    /// Seerr pages by 20: when the library owns EVERYTHING the first page
    /// offers and there is a second, that one is asked too — once, never
    /// further — so a well-stocked library still gets a proposal (owner,
    /// 2026-11-10). The skeleton stays meanwhile.
    private func showSeerrSection(
        _ answer: MissingSection<SeerrSearchPage>?, query: String, owned: Set<SeerrOwnedKey>,
        kinds: Set<SeerrMediaKind>, snapshot: SeerrSession.Snapshot
    ) async {
        guard case .loaded(let pages) = answer, let first = pages.first else {
            setSeerrSection(.hidden, snapshot: answer == nil ? nil : snapshot)
            return
        }
        var missing = SeerrMissing.titles(first.results.filter { kinds.contains($0.kind) }, owned: owned)
        if missing.isEmpty, first.totalPages > 1, let seerr {
            let more: MissingSection<SeerrTitle>? = await seerr.loadSection(deadline: seerrDeadline) { client, credential in
                try await client.searchPage(query, page: 2, credential).results
            }
            guard !Task.isCancelled else { return }
            guard let more else {
                setSeerrSection(.hidden, snapshot: nil)
                return
            }
            if case .loaded(let found) = more {
                missing = SeerrMissing.titles(found.filter { kinds.contains($0.kind) }, owned: owned)
            }
        }
        setSeerrSection(.loaded(missing), snapshot: snapshot)
    }

    // MARK: Recent searches

    /// Whether history capture is enabled (Privacy & Security toggle).
    /// Read straight from UserDefaults because `@AppStorage` can't live on an
    /// `@Observable` class; `object(forKey:)` keeps the default-true semantics
    /// (`bool(forKey:)` would default to false for fresh installs).
    private var isHistoryEnabled: Bool {
        defaults.object(forKey: SettingsKey.searchSaveHistory) as? Bool
            ?? SettingsKey.Default.searchSaveHistory
    }

    /// Files `query` under the server it was run against. When that is not the
    /// list on screen (a switch landed mid-search), the stored list is updated
    /// and the chips are left alone.
    private func recordRecentSearch(_ query: String, serverId: String?) {
        guard isHistoryEnabled else { return }
        let showing = serverId == historyServerId
        let base = showing ? recentSearches : SearchHistoryStore.load(serverId: serverId, defaults: defaults)
        let list = SearchHistoryStore.recording(query, into: base)
        SearchHistoryStore.save(list, serverId: serverId, defaults: defaults)
        if showing { recentSearches = list }
    }

    /// Clears the list on screen — this server's only.
    func clearRecentSearches() {
        recentSearches = []
        SearchHistoryStore.clear(serverId: historyServerId, defaults: defaults)
    }

    // MARK: Voice search (iOS only)

    #if os(iOS)
    func toggleListening(using appState: AppState) {
        if isListening {
            stopListening()
        } else {
            setupSpeechCallbacks(using: appState)
            isListening = true
            speechHelper.requestPermissionsAndStart()
        }
    }

    func stopListening() {
        speechHelper.stop()
        isListening = false
    }
    #endif
}
