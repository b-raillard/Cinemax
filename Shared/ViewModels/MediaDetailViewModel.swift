import SwiftUI
import OSLog
import CinemaxKit
import JellyfinAPI
#if canImport(WidgetKit)
import WidgetKit
#endif

private let logger = Logger(subsystem: "com.cinemax", category: "MediaDetail")

/// What one `/collection/{id}` answer brings the fiche: the saga's name and
/// the films the library lacks.
/// One Seerr read a fiche shares between its sections and seasons
/// (`MediaDetailViewModel.seerrSeries` / `seerrOpenIssues`).
private struct SeerrFicheRead<Value: Sendable> {
    let snapshot: SeerrSession.Snapshot
    /// The series read (`nil` for the open reports, which are the account's).
    let tmdbId: Int?
    let id: Int
    let task: Task<Value, Error>
}

private struct SeerrSagaAnswer: Equatable, Sendable {
    let name: String
    let missing: [SeerrMissingTitle]
}

@MainActor @Observable
final class MediaDetailViewModel {
    var item: BaseItemDto?
    var similarItems: [BaseItemDto] = []
    /// The work on screen is rated above the Privacy & Security age cap.
    ///
    /// Lists never show such a title — `getItems` / search filter server-side,
    /// the other rails locally — but a fiche can also be reached BY ID, with no
    /// list in between: an inbound « Lire sur… » from another account, a Watch
    /// Together queue, a saved Siri shortcut, a `cinemax://` link. Those routes
    /// used to open the fiche and start playback on their own, so an adult
    /// holding the remote-control permission could start an 18-rated film on a
    /// child's capped Apple TV with no interaction at all. The fiche now shows
    /// a restricted state instead, and the automatic playback is refused.
    private(set) var isAgeRestricted = false
    /// The episode this fiche was opened FOR, when it was reached by an
    /// episode's id and resolved up to its series — kept as fetched.
    ///
    /// `episodes` used to hold only the first season (plus the next-up one), so
    /// a request naming an episode of any other season — « Lire sur… », a Watch
    /// Together queue, a Siri shortcut — was looked up there, not found, and
    /// fell through to the series' next-up: the wrong episode played, and in a
    /// group this participant drifted out of step with everybody else. The
    /// fiche now opens on the episode's own season (`initialSeasonId`), but the
    /// playback request still reads this field: the user may have switched
    /// season before it is consumed, and a season missing from the series'
    /// list falls back to the first one.
    private(set) var requestedEpisode: BaseItemDto?
    /// The side task filling `similarItems` (see `loadSimilar`). Internal so a
    /// test can await it instead of racing it.
    private(set) var similarTask: Task<Void, Never>?
    var seasons: [BaseItemDto] = []
    var episodes: [BaseItemDto] = []
    /// Bumped each time `selectSeason` lands a new season's episodes, and only
    /// then: the fiche animates the episode list on it, so a refresh of the
    /// season on screen (return from the player, marking watched) never slides.
    private(set) var seasonSwapCount = 0
    var selectedSeasonId: String?
    var nextUpEpisode: BaseItemDto?
    /// The last next-up request THREW (as opposed to answering « nothing next
    /// up »). The Play button then leaves the choice of episode to the
    /// playback-time resolution, which asks again, instead of restarting the
    /// series from its first episode on a network hiccup.
    private(set) var nextUpLoadFailed = false
    /// Episodes from the next-up episode's season, when it differs from the currently displayed season.
    /// Used so episodeNavigation can build prev/next refs for the resume action button.
    var nextUpEpisodes: [BaseItemDto] = []
    /// Every available episode of the series, all seasons (lean refs) — what
    /// lets an episode's prev/next cross a season boundary. Empty until it
    /// lands, or when the request failed: the maps then stop at the season.
    private(set) var seriesEpisodeRefs: [EpisodeReference] = []
    /// Bumped on every rebuild of the navigation maps. The fiche's `Equatable`
    /// sub-views (play buttons, episode rows / cards) compare it: they cannot
    /// compare the navigator closure itself, and a mid-season episode has the
    /// SAME prev/next ids in the season chain and in the series-wide one — so
    /// without it they kept the season-only navigator they were first built
    /// with, and the season's last episode ended on the end-of-series card.
    private(set) var navigationRevision = 0
    /// The side task filling `seriesEpisodeRefs` (see `loadSeriesNavigation`).
    /// Internal so a test can await it instead of racing it.
    private(set) var seriesNavigationTask: Task<Void, Never>?
    /// Precomputed episode navigation map — O(1) lookups by episode ID.
    var episodeNavigationMap: [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] = [:]
    /// Same map but for nextUpEpisodes (cross-season next-up).
    var nextUpNavigationMap: [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] = [:]
    var isLoading = true
    var errorMessage: String?
    /// The error behind `errorMessage`: the error page tries again by itself
    /// when the server was not there (`ServerErrorView`).
    private(set) var loadFailure: (any Error)?

    // The resolved type after loading (episode/season → series)
    var resolvedType: BaseItemKind = .movie

    /// User favorite state (heart). Mirrors `item.userData.isFavorite`,
    /// flipped optimistically by `toggleFavorite`.
    var isFavorite = false

    /// User watched state (checkmark). Mirrors `item.userData.isPlayed`,
    /// flipped optimistically by `togglePlayed`. For a series this is true
    /// only when every episode has been played.
    var isPlayed = false

    /// BoxSet collection containing this movie ("Part of: …") and its other
    /// members. Empty when the item belongs to no collection (or the server
    /// can't resolve one — see `LibraryAPI.getCollections`).
    var collectionName: String?
    var collectionItems: [BaseItemDto] = []

    /// What a BoxSet CONTAINS — the opposite direction from `collectionItems`,
    /// which answers "which other films share this one's collection".
    ///
    /// A collection's fiche used to borrow a work's chrome wholesale: title,
    /// Lecture, favorite / watched / playlist, "Similar titles" — with no year,
    /// runtime, genre or overview (a BoxSet carries none), and, worse, no list
    /// of what it holds, which is the only thing anyone opens it for.
    var collectionChildren: [BaseItemDto] = []

    /// Jellyfin sessions this user can send the item to ("Play on…"). Resolved
    /// after the main load, like `loadCollection`, so a slow or failing
    /// `/Sessions` never delays the detail render. Empty ⇒ no affordance drawn,
    /// which is the ordinary case: a session only exists while Jellyfin is
    /// actually running on the other device.
    var remoteTargets: [RemotePlayTarget] = []
    /// Trailers the server holds for this item. Empty is the ordinary case —
    /// most libraries have none — and the button renders only when it isn't,
    /// which is what teaches the user the precondition.
    var localTrailers: [BaseItemDto] = []

    /// The version the user picked from the detail screen's version row, when
    /// the item carries several media sources. `nil` ⇒ play whatever
    /// `MediaSourceQuality` ranks highest.
    ///
    /// Deliberately **session-scoped and not persisted**: the standing "always
    /// give me the smaller file" preference is already served by `render4K`'s
    /// bitrate cap, so what's left is genuinely a one-off ("play the other cut
    /// just now"). Reverts to the ranked default next time the screen is
    /// opened. Plain stored property with no `didSet` — see the `@Observable`
    /// RULE in CLAUDE.md.
    ///
    /// Keyed by the id of the item the pick applies to — the RESOLVED play
    /// target, which for a series is its next-up episode (12.0 lets episodes
    /// carry alternate versions). A single `String?` would leak a pick made
    /// for episode 4 onto episode 5 once playback advanced next-up; keyed, the
    /// row simply finds no pick for the new target and shows the ranked
    /// default again. Mutated only through `selectMediaSource(_:for:)`.
    private(set) var selectedMediaSourceIds: [String: String] = [:]

    /// The user's version pick for `itemId`, or `nil` for the ranked default.
    func selectedMediaSourceId(for itemId: String) -> String? {
        selectedMediaSourceIds[itemId]
    }

    /// Records the version the Play button should open for `itemId`.
    func selectMediaSource(_ sourceId: String, for itemId: String) {
        selectedMediaSourceIds[itemId] = sourceId
    }

    /// Generation counter to discard stale season results on rapid selection.
    private var seasonGeneration: Int = 0

    /// Generation counter shared by `load` and `refreshAfterPlayback` so a
    /// still-running full load and a post-playback refresh can't interleave and
    /// clobber each other's `@Observable` writes. Bumped at each entry; every
    /// pass re-checks it after each await cluster and bails (writing nothing,
    /// not even `isLoading`) once superseded.
    private var loadGeneration: Int = 0
    /// A `load()` is running. A refresh that arrives meanwhile must not
    /// supersede it — it re-reads only what playback moves, so the seasons, the
    /// episodes and the side tasks would never come (a link opened over a
    /// playing film) — and is run once the load is done (`refreshAfterLoad`).
    @ObservationIgnored private var isLoadRunning = false
    @ObservationIgnored private var refreshAfterLoad = false

    /// Two episodes marked in a row: only the last one's re-read is written.
    @ObservationIgnored private var episodeMarkGeneration = 0
    /// « J'ai tout vu jusqu'ici » is sending its marks: a second press waits.
    @ObservationIgnored private var isMarkingUpTo = false

    // MARK: Seerr — « Pas encore dans ta bibliothèque » (series)

    /// The active account's Seerr, set by the screen. `nil` ⇒ no row.
    @ObservationIgnored var seerr: SeerrSession?
    /// Whether the missing seasons may load — `SeerrSession.isVisible` with the
    /// screen's Pro and network inputs, set by the screen (same wiring as the
    /// search). Unwired, it answers `false`: fail closed.
    @ObservationIgnored var allowsSeerr: @MainActor () -> Bool = { false }
    /// `SeerrSession.loadSection`'s deadline — injectable for the tests.
    @ObservationIgnored var seerrDeadline: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(6)) }
    /// The seasons Seerr knows that the library lacks, ascending. A side task
    /// once the owned seasons and episodes are on screen, so nothing above the
    /// episodes moves when it answers. Read through `seerrSeasons(for:)`,
    /// which hides another account's answer.
    private(set) var seerrSeasons: MissingSection<SeerrMissingSeason> = .hidden
    /// The side task filling `seerrSeasons`. Internal so a test can await it.
    private(set) var seerrSeasonsTask: Task<Void, Never>?
    /// The Seerr account and generation `seerrSeasons` was loaded for.
    @ObservationIgnored private var seerrSeasonsSnapshot: SeerrSession.Snapshot?
    /// The `loadGeneration` of the `load()` pass that owns the side tasks it
    /// started — the missing seasons, the collection rows, the saga. Not the
    /// live counter: `refreshAfterPlayback` bumps that one without re-running
    /// them, which would strand a skeleton, or drop a row, for good.
    @ObservationIgnored private var sideTaskGeneration = 0

    /// The series as the request flow names it, or `nil` without a TMDb id.
    var seerrSeriesTitle: SeerrTitle? {
        guard resolvedType == .series, let item, let tmdbId = SeerrMissing.tmdbId(of: item) else { return nil }
        return SeerrTitle(
            kind: .tv, tmdbId: tmdbId, title: item.name ?? "", year: item.productionYear, overview: item.overview)
    }

    /// The row to draw for the account Seerr serves right now
    /// (`SeerrSession.snapshot()`): another profile's never shows.
    func seerrSeasons(for current: SeerrSession.Snapshot?) -> MissingSection<SeerrMissingSeason> {
        // Read FIRST, whatever the guard says: the view must observe the
        // section, or it never re-renders once the section changes.
        let section = seerrSeasons
        guard let current, current == seerrSeasonsSnapshot else { return .hidden }
        return section
    }

    private func setSeerrSeasons(_ section: MissingSection<SeerrMissingSeason>, snapshot: SeerrSession.Snapshot?) {
        seerrSeasonsSnapshot = snapshot
        if seerrSeasons != section { seerrSeasons = section }
    }

    // MARK: Seerr — the missing episodes of the season on screen

    /// The aired episodes the SELECTED season lacks, ascending. Seerr cannot
    /// request them (a partly available season is refused): they are shown,
    /// and reported to the admin. Never a skeleton: `.hidden` until the answer.
    private(set) var seerrEpisodes: MissingSection<SeerrMissingEpisode> = .hidden
    /// The side task filling `seerrEpisodes`. Internal so a test can await it.
    private(set) var seerrEpisodesTask: Task<Void, Never>?
    @ObservationIgnored private var seerrEpisodesSnapshot: SeerrSession.Snapshot?
    /// « Today » for the aired test — injectable for the tests.
    @ObservationIgnored var seerrToday: @MainActor () -> String = { SeerrMissing.today() }
    /// `/tv/{id}` and the open reports, read ONCE per `load()` and shared:
    /// the missing seasons and the missing episodes of every season shown
    /// reuse them (a season change asks its own season alone). Keyed on the
    /// Seerr account they were read for; a failed read is dropped, so the
    /// next season asks again.
    @ObservationIgnored private var seerrSeriesRead: SeerrFicheRead<SeerrTVDetails>?
    @ObservationIgnored private var seerrOpenIssuesRead: SeerrFicheRead<SeerrIssuePage>?
    @ObservationIgnored private var seerrReadCount = 0

    private func seerrSeries(
        tmdbId: Int, snapshot: SeerrSession.Snapshot, _ client: SeerrClient, _ credential: SeerrCredential
    ) async throws -> SeerrTVDetails {
        let read: SeerrFicheRead<SeerrTVDetails>
        if let cached = seerrSeriesRead, cached.snapshot == snapshot, cached.tmdbId == tmdbId {
            read = cached
        } else {
            seerrReadCount += 1
            read = SeerrFicheRead(snapshot: snapshot, tmdbId: tmdbId, id: seerrReadCount, task: Task {
                try await client.tv(tmdbId: tmdbId, credential)
            })
            seerrSeriesRead = read
        }
        do {
            return try await read.task.value
        } catch {
            if seerrSeriesRead?.id == read.id { seerrSeriesRead = nil }
            throw error
        }
    }

    private func seerrOpenIssues(
        snapshot: SeerrSession.Snapshot, _ client: SeerrClient, _ credential: SeerrCredential
    ) async throws -> SeerrIssuePage {
        let read: SeerrFicheRead<SeerrIssuePage>
        if let cached = seerrOpenIssuesRead, cached.snapshot == snapshot {
            read = cached
        } else {
            seerrReadCount += 1
            read = SeerrFicheRead(snapshot: snapshot, tmdbId: nil, id: seerrReadCount, task: Task {
                try await client.issues(filter: .open, take: 100, skip: 0, credential)
            })
            seerrOpenIssuesRead = read
        }
        do {
            return try await read.task.value
        } catch {
            if seerrOpenIssuesRead?.id == read.id { seerrOpenIssuesRead = nil }
            throw error
        }
    }

    /// Where « Masquer pour cette série » is kept — injectable for the tests.
    @ObservationIgnored var defaults: UserDefaults = .standard

    /// This series' missing episodes are hidden on this device: the fiche
    /// shows « Épisodes manquants masqués · Afficher » instead of them.
    private(set) var missingEpisodesHidden = false

    /// Whether the user hid this series' missing episodes on this device.
    func hidesMissingEpisodes(tmdbId: Int) -> Bool {
        (defaults.array(forKey: SettingsKey.seerrHiddenMissingEpisodes) as? [Int] ?? []).contains(tmdbId)
    }

    /// « Masquer pour cette série »: kept on this device, the block goes at once.
    func hideMissingEpisodes() {
        guard let item, let tmdbId = SeerrMissing.tmdbId(of: item) else { return }
        var hidden = defaults.array(forKey: SettingsKey.seerrHiddenMissingEpisodes) as? [Int] ?? []
        if !hidden.contains(tmdbId) { hidden.append(tmdbId) }
        defaults.set(hidden, forKey: SettingsKey.seerrHiddenMissingEpisodes)
        missingEpisodesHidden = true
        seerrEpisodesTask?.cancel()
        setSeerrEpisodes(.hidden, snapshot: nil)
    }

    /// The toast's « Annuler »: the series shows its missing episodes again.
    func unhideMissingEpisodes(using appState: AppState) {
        guard let item, let tmdbId = SeerrMissing.tmdbId(of: item) else { return }
        let hidden = (defaults.array(forKey: SettingsKey.seerrHiddenMissingEpisodes) as? [Int] ?? []).filter { $0 != tmdbId }
        defaults.set(hidden, forKey: SettingsKey.seerrHiddenMissingEpisodes)
        reloadSeerrEpisodes(using: appState, keepsHiddenLine: true)
    }

    /// The missing episodes for the account Seerr serves right now.
    func seerrEpisodes(for current: SeerrSession.Snapshot?) -> [SeerrMissingEpisode] {
        // Read FIRST, whatever the guard says (see `seerrSeasons(for:)`).
        let section = seerrEpisodes
        guard let current, current == seerrEpisodesSnapshot, case .loaded(let missing) = section else { return [] }
        return missing
    }

    private func setSeerrEpisodes(_ section: MissingSection<SeerrMissingEpisode>, snapshot: SeerrSession.Snapshot?) {
        seerrEpisodesSnapshot = snapshot
        if seerrEpisodes != section { seerrEpisodes = section }
    }

    /// Starts (again) the side task for the season on screen — after the first
    /// load and after each season change, once its episodes are written.
    /// `keepsHiddenLine` (« Afficher »): « Épisodes manquants masqués » stays
    /// until the answer, so the block replaces it in one go — tvOS hands the
    /// focus on rather than losing it to an empty gap.
    private func reloadSeerrEpisodes(using appState: AppState, keepsHiddenLine: Bool = false) {
        seerrEpisodesTask?.cancel()
        setSeerrEpisodes(.hidden, snapshot: nil)
        let tmdbId = item.flatMap { SeerrMissing.tmdbId(of: $0) }
        let hidden = resolvedType == .series && tmdbId.map(hidesMissingEpisodes(tmdbId:)) == true
        if missingEpisodesHidden != hidden, hidden || !keepsHiddenLine { missingEpisodesHidden = hidden }
        guard resolvedType == .series, errorMessage == nil, let series = item, let seasonId = selectedSeasonId,
              let seriesId = series.id, let userId = appState.currentUserId else {
            if missingEpisodesHidden != hidden { missingEpisodesHidden = hidden }
            return
        }
        let apiClient = appState.apiClient
        seerrEpisodesTask = Task {
            await loadSeerrEpisodes(for: series, seasonId: seasonId) {
                try await apiClient.getEpisodeNumbering(seriesId: seriesId, userId: userId)
            }
            // Whatever the answer: the line never outlives « Afficher ».
            if missingEpisodesHidden, let tmdbId, !hidesMissingEpisodes(tmdbId: tmdbId) {
                missingEpisodesHidden = false
            }
        }
    }

    private func loadSeerrEpisodes(
        for series: BaseItemDto, seasonId: String,
        numbering: @escaping @Sendable () async throws -> [EpisodeNumbering]
    ) async {
        guard !Task.isCancelled, selectedSeasonId == seasonId,
              let seasonNumber = seasons.first(where: { $0.id == seasonId })?.indexNumber, seasonNumber > 0,
              let tmdbId = SeerrMissing.tmdbId(of: series), !hidesMissingEpisodes(tmdbId: tmdbId),
              allowsSeerr(), let seerr, let snapshot = seerr.snapshot() else { return }
        let owned = SeerrMissing.ownedEpisodeNumbers(episodes)
        // Nothing owned = the episodes did not load: never « everything is missing ».
        guard !owned.isEmpty else { return }
        let today = seerrToday()
        let fileMinutes = SeerrMissing.meanMinutes(episodes)
        let mayReport: Bool = {
            guard case .connected(let user) = seerr.connection else { return false }
            return user.permissions.canReportIssues
        }()
        let section = await seerr.loadSection(deadline: seerrDeadline) { client, credential in
            let all = try await client.seasonEpisodes(tmdbId: tmdbId, seasonNumber: seasonNumber, credential)
            let missing = SeerrMissing.episodes(all, seriesTmdbId: tmdbId, seasonNumber: seasonNumber, owned: owned, today: today)
            // A complete season costs nothing more. Only a gap pays for the
            // check — the series at TMDb and the whole library's numbering
            // (measured on the owner's NAS: 342 KB / 72 ms for 448 episodes).
            guard !missing.isEmpty else { return missing }
            // The series and the open reports are this fiche's, read once
            // and side by side (`seerrSeries` / `seerrOpenIssues`).
            async let details = self.seerrSeries(tmdbId: tmdbId, snapshot: snapshot, client, credential)
            async let library = numbering()
            // What is already reported is never offered again — a second
            // tap, a relaunch, another device (recette 2026-11-11: the same
            // season reported twice). Without MANAGE_ISSUES Seerr lists only
            // the caller's own reports; a failed read offers everything.
            async let reports: SeerrIssuePage? = mayReport
                ? (try? await self.seerrOpenIssues(snapshot: snapshot, client, credential))
                : nil
            let tv = try await details
            let counts = Dictionary(tv.seasons.map { ($0.seasonNumber, $0.episodeCount) }, uniquingKeysWith: max)
            guard SeerrMissing.followsTMDbNumbering(
                try await library, tmdbEpisodeCounts: counts, fileMinutes: fileMinutes, tmdbRunTimes: tv.episodeRunTime
            ) else { return [SeerrMissingEpisode]() }
            guard let open = await reports else { return missing }
            return SeerrMissing.markReported(missing, openIssues: open.results, seriesTmdbId: tmdbId, seasonNumber: seasonNumber)
        }
        guard !Task.isCancelled, selectedSeasonId == seasonId, let section else { return }
        setSeerrEpisodes(section, snapshot: snapshot)
    }

    /// Sends ONE issue to Seerr for `episodes` (all of one season): its media
    /// id comes from `/tv/{id}` (Seerr's own, not TMDb's), the season is named
    /// and the episode numbers ride in `message`. `true` = sent.
    func reportMissingEpisodes(_ episodes: [SeerrMissingEpisode], message: String) async -> Bool {
        guard let first = episodes.first, let seerr else { return false }
        let tmdbId = first.seriesTmdbId
        let seasonNumber = first.seasonNumber
        do {
            try await seerr.perform { client, credential in
                guard let mediaId = try await client.tv(tmdbId: tmdbId, credential).mediaInfo?.id else {
                    throw SeerrError.notFound
                }
                try await client.reportIssue(mediaId: mediaId, seasonNumber: seasonNumber, message: message, credential)
            }
        } catch {
            return false
        }
        // The open reports read for this fiche no longer hold: the next
        // season asks them again.
        seerrOpenIssuesRead = nil
        if case .loaded(let shown) = seerrEpisodes {
            let sent = Set(episodes.map(\.episodeNumber))
            seerrEpisodes = .loaded(SeerrMissing.markReported(shown, numbers: sent))
        }
        return true
    }

    // MARK: Seerr — the missing films of a saga

    /// Where the saga's missing films go: always AFTER what the library shows,
    /// so no owned card moves when Seerr answers.
    enum SagaPlacement: Equatable {
        /// Neither a film nor a collection: no saga.
        case none
        /// BoxSet fiche: a section of its own after « Dans cette collection ».
        case afterCollectionContents
        /// Film shown in a « Fait partie de » row: at that row's END.
        case appendedToPartOfRow
        /// Film with no such row: a row « Pour compléter la saga <nom> » at
        /// the END of the fiche, after « Titres similaires ».
        case endOfFiche
    }

    /// Read at render. Stable once the saga loads: the collection row is
    /// written BEFORE the saga task starts (`collectionTask`).
    var sagaPlacement: SagaPlacement {
        switch resolvedType {
        case .boxSet: .afterCollectionContents
        case .movie: collectionItems.isEmpty ? .endOfFiche : .appendedToPartOfRow
        default: .none
        }
    }

    /// The films of the TMDb collection (the BoxSet's, or the film's) that the
    /// library lacks, in release order. Read through `seerrSaga(for:)`.
    private(set) var seerrSaga: MissingSection<SeerrMissingTitle> = .hidden
    /// Seerr's name for the saga — the title of the row at the fiche's end.
    private(set) var sagaName: String?
    /// The side task filling the collection row (`collectionItems` /
    /// `collectionChildren`), THEN the saga, whose owned set that row is.
    /// Internal so a test can await it.
    private(set) var collectionTask: Task<Void, Never>?
    /// The Seerr account and generation `seerrSaga` was loaded for.
    @ObservationIgnored private var seerrSagaSnapshot: SeerrSession.Snapshot?

    /// The saga to draw for the account Seerr serves right now: another
    /// profile's never shows.
    func seerrSaga(for current: SeerrSession.Snapshot?) -> MissingSection<SeerrMissingTitle> {
        // Read FIRST, whatever the guard says (see `seerrSeasons(for:)`).
        let section = seerrSaga
        guard let current, current == seerrSagaSnapshot else { return .hidden }
        return section
    }

    private func setSeerrSaga(_ section: MissingSection<SeerrMissingTitle>, name: String?, snapshot: SeerrSession.Snapshot?) {
        seerrSagaSnapshot = snapshot
        if sagaName != name { sagaName = name }
        if seerrSaga != section { seerrSaga = section }
    }

    let itemId: String
    let itemType: BaseItemKind

    init(itemId: String, itemType: BaseItemKind) {
        self.itemId = itemId
        self.itemType = itemType
    }

    /// Whether a clean load has already populated this screen. Same latch as
    /// `HomeViewModel` / `MediaLibraryViewModel`, and it exists for the same
    /// reason here: SwiftUI re-runs `.task` when the screen reappears after the
    /// player is popped on iOS.
    private var hasLoaded = false

    /// First load. Idempotent — safe to call from `.task` on every appearance.
    ///
    /// Without the latch the reappearance re-ran the FULL `load()`: measured on
    /// device 2026-08-19, it fired 39 ms before the targeted post-playback
    /// refresh, flipping `isLoading` (which swaps the body for the spinner and
    /// drops the user's scroll position) and re-fetching seasons, episodes,
    /// similar titles and remote targets to display what the targeted refresh
    /// was about to fetch properly. Playback now announces its own userData
    /// change, so a reappearance needs no reload at all — the tier-2 observer
    /// does the small, correct amount of work.
    ///
    /// A failed load leaves the latch clear so the next appearance (or Retry)
    /// tries again.
    func loadInitial(using appState: AppState, loc: LocalizationManager, cardActions: CardActionPresenter? = nil) async {
        if hasLoaded { return }
        await load(using: appState, loc: loc, cardActions: cardActions)
    }

    func load(using appState: AppState, loc: LocalizationManager, cardActions: CardActionPresenter? = nil) async {
        guard let userId = appState.currentUserId else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let asked = ContentScope(appState, defaults: defaults)
        isLoading = true
        isLoadRunning = true
        // Whatever moved before this load, it reads itself.
        refreshAfterLoad = false
        // Nothing else ever cleared it, so after one failure the error screen
        // stood for good: Retry re-ran the load, the load succeeded, and the
        // body still took the `errorMessage` branch (and `hasLoaded` stayed
        // false, so every reappearance re-loaded behind it).
        errorMessage = nil
        loadFailure = nil
        // The missing seasons belong to the pass that loads them: a reload
        // (Retry, an identify's tier-1) never shows the previous answer. The
        // body is the spinner meanwhile, so nothing visibly empties.
        seerrSeasonsTask?.cancel()
        seerrEpisodesTask?.cancel()
        setSeerrEpisodes(.hidden, snapshot: nil)
        collectionTask?.cancel()
        sideTaskGeneration = generation
        setSeerrSeasons(.hidden, snapshot: nil)
        setSeerrSaga(.hidden, name: nil, snapshot: nil)
        seerrSeriesRead = nil
        seerrOpenIssuesRead = nil

        do {
            // The series' own item and its seasons / next-up / episodes need
            // nothing from each other — only the series id — so they go out
            // TOGETHER. They used to run one after the other: the item, then
            // seasons ∥ next-up, then the episodes, i.e. three round trips
            // behind the spinner for a series and four for an episode (whose
            // series item was a fourth sequential fetch). Replayed against a
            // 10.11 server with the app's exact query shapes (6-connection
            // pool, 60 ms RTT, median of 15): series fiche 235 → 162 ms,
            // episode fiche 303 → 225 ms; same requests, same count.
            // Nothing renders before `isLoading` drops, so the order in which
            // the slices land is invisible.
            let loadedItem: BaseItemDto
            var seriesDetailLoaded = false
            if itemType == .series {
                async let itemFetch = appState.apiClient.getItem(userId: userId, itemId: itemId)
                async let seriesDetailFetch: Void = loadSeriesDetail(
                    seriesId: itemId, apiClient: appState.apiClient, userId: userId, generation: generation
                )
                loadedItem = try await itemFetch
                try await seriesDetailFetch
                seriesDetailLoaded = true
            } else {
                loadedItem = try await appState.apiClient.getItem(userId: userId, itemId: itemId)
            }
            guard loadGeneration == generation else { return }

            // Resolve episodes/seasons to their parent series for full detail
            let effectiveType = loadedItem.type ?? itemType
            if effectiveType == .episode || effectiveType == .season,
               let seriesId = loadedItem.seriesID {
                async let seriesFetch = appState.apiClient.getItem(userId: userId, itemId: seriesId)
                async let seriesDetailFetch: Void = loadSeriesDetail(
                    seriesId: seriesId, apiClient: appState.apiClient, userId: userId, generation: generation,
                    preferredSeasonId: effectiveType == .episode ? loadedItem.seasonID : loadedItem.id
                )
                let seriesItem = try await seriesFetch
                try await seriesDetailFetch
                guard loadGeneration == generation else { return }
                item = seriesItem
                requestedEpisode = effectiveType == .episode ? loadedItem : nil
                resolvedType = .series
            } else {
                item = loadedItem
                resolvedType = effectiveType
                requestedEpisode = nil

                if effectiveType == .series, !seriesDetailLoaded {
                    try await loadSeriesDetail(seriesId: itemId, apiClient: appState.apiClient, userId: userId, generation: generation)
                    guard loadGeneration == generation else { return }
                }
            }
        } catch {
            guard loadGeneration == generation else { return }
            logger.error("MediaDetail load failed: \(error.localizedDescription, privacy: .public)")
            // The server left while the fiche was open: it stays as it was,
            // under the sign that says so (`ServerAbsence`).
            // Not under another age cap: a title above it closes, and the rows
            // of any other were read without it.
            if hasLoaded, ServerOutage(error) != nil {
                updateAgeRestriction()
                if isAgeRestricted || loadedScope == ContentScope(appState, defaults: defaults) {
                    isLoading = false
                    isLoadRunning = false
                    return
                }
            }
            errorMessage = loc.userFacingMessage(for: error)
            loadFailure = error
        }

        guard loadGeneration == generation else { return }
        isFavorite = item?.userData?.isFavorite ?? false
        isPlayed = item?.userData?.isPlayed ?? false
        updateAgeRestriction()
        // « Titres similaires » is a side task too. It used to sit on the
        // critical path: `/Similar` is one of the costliest queries a Jellyfin
        // server answers, its row lives below the fold, and the fiche waited
        // for it before painting anything — while a FAILED similar request
        // replaced the whole fiche with the error screen. A collection has
        // nothing to be "similar" to (its members fill that slot), so it asks
        // for nothing.
        if resolvedType != .boxSet, errorMessage == nil, let similarSourceId = item?.id {
            similarTask = Task { await loadSimilar(for: similarSourceId, using: appState) }
        }
        // Cross-season navigation: a side task as well — the fiche paints with
        // the season's own navigation and gains the series-wide chain when
        // this lands. Never on the critical path, silent on failure.
        if resolvedType == .series, errorMessage == nil, let seriesId = item?.id {
            seriesNavigationTask = Task { await loadSeriesNavigation(seriesId: seriesId, using: appState) }
        }
        // The seasons Seerr knows and the library lacks: a side task too, once
        // the owned seasons and episodes are written — never on the critical
        // path, silent on failure.
        if resolvedType == .series, errorMessage == nil, let seriesItem = item {
            seerrSeasonsTask = Task { await loadSeerrSeasons(for: seriesItem, generation: generation) }
        }
        reloadSeerrEpisodes(using: appState)
        // Collections are a movie-only garnish — resolved after the main load
        // so a slow boxset lookup never delays the detail render. The saga's
        // missing films follow in the same task: its owned set is that row.
        if resolvedType == .movie, let movie = item {
            collectionTask = Task { await loadCollection(of: movie, using: appState, generation: generation) }
        }
        // The mirror image, for a collection's OWN fiche: what it contains.
        if resolvedType == .boxSet, let boxSet = item {
            collectionTask = Task { await loadCollectionChildren(of: boxSet, using: appState, generation: generation) }
        }
        // Same discipline for the "Play on…" probe: a side task, so `/Sessions`
        // being slow or unreachable costs the render nothing. Every item kind is
        // sendable, so there's no type guard here.
        Task { await loadRemoteTargets(using: appState, cardActions: cardActions) }
        // tvOS only: `localTrailers` has exactly one consumer, the tvOS action
        // row's trailer button. iOS opens a `remoteTrailers` link instead, so
        // dispatching here would issue a request per detail-screen open whose
        // result nothing reads.
        #if os(tvOS)
        Task { await loadLocalTrailers(using: appState) }
        #endif

        hasLoaded = errorMessage == nil
        loadedScope = hasLoaded ? asked : nil
        isLoading = false
        isLoadRunning = false
        if refreshAfterLoad { await refreshAfterPlayback(using: appState) }
    }

    /// Who the fiche on screen was read for — see `ContentScope`.
    @ObservationIgnored private var loadedScope: ContentScope?

    private func updateAgeRestriction() {
        // A channel carries no rating, so the classifier lets it through: under
        // an active cap it is refused outright, as `getPlaybackInfo` refuses it
        // — here, before an inbound « Lire sur… » fetches anything.
        isAgeRestricted = !passesAgeCap(item?.officialRating)
            || PlaybackNegotiationPolicy.channelRefusedByAgeCap(
                itemKind: item?.type,
                hasAgeCap: defaults.integer(forKey: SettingsKey.privacyMaxContentAge) > 0
            )
    }

    /// Targeted refresh after the player dismisses (tvOS dismiss path). Unlike
    /// `load()` it flips NO `isLoading` (so the screen never flashes back to a
    /// spinner) and re-fetches ONLY the userData-bearing slices: a movie's
    /// userData, or a series' item (userData) + next-up + the visible season's
    /// episodes — fetched concurrently. Similar items and seasons are NOT
    /// re-fetched (watching doesn't change them). All fetches hit the caches
    /// `reportPlaybackStopped` just invalidated, so they return fresh data.
    /// Shares `loadGeneration` with `load()` so the two can't interleave: asked
    /// for while a load runs, it waits for its end.
    ///
    /// The movie branch goes through `fetchUserData`, which on Jellyfin ≥ 10.10
    /// reads `GET /UserItems/{id}/UserData` instead of the whole item — playback
    /// changes nothing else about a movie, and the full DTO carries overview,
    /// people, chapters and media sources we already have. Older servers fall
    /// back to `getItem` inside that helper, so this branch is version-agnostic.
    func refreshAfterPlayback(using appState: AppState) async {
        if isLoadRunning {
            logger.debug("MediaDetail refresh held until the load ends")
            refreshAfterLoad = true
            return
        }
        refreshAfterLoad = false
        guard let userId = appState.currentUserId, let id = item?.id else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let apiClient = appState.apiClient

        if resolvedType == .series {
            let seasonId = selectedSeasonId
            async let itemTask = apiClient.getItem(userId: userId, itemId: id)
            async let nextUpTask = apiClient.getNextUp(seriesId: id, userId: userId)
            async let episodesTask: [BaseItemDto]? = {
                guard let seasonId else { return nil }
                return try? await apiClient.getEpisodes(seriesId: id, seasonId: seasonId, userId: userId)
            }()

            let refreshedItem = try? await itemTask
            let refreshedNextUp: BaseItemDto?
            let nextUpFailed: Bool
            do {
                refreshedNextUp = try await nextUpTask
                nextUpFailed = false
            } catch {
                refreshedNextUp = nil
                nextUpFailed = true
            }
            let refreshedEpisodes = await episodesTask

            guard loadGeneration == generation else { return }
            if let refreshedItem { item = refreshedItem }
            nextUpEpisode = refreshedNextUp
            nextUpLoadFailed = nextUpFailed
            // Only onto the season they were fetched for: the user may have
            // switched season while this was in flight, and `selectSeason`'s
            // own generation does not cover this writer (audit 2026-09-22, B8).
            if let refreshedEpisodes, selectedSeasonId == seasonId {
                episodes = refreshedEpisodes
            }

            // Cross-season next-up (mirrors `loadSeriesDetail`'s cross-season
            // branch): when the refreshed next-up episode lives in a season
            // other than the one on screen, `nextUpNavigationMap` needs that
            // season's episode list to resolve prev/next for it — otherwise
            // the in-player Next Up prev/next buttons silently disappear.
            // When it matches (or there's no next-up), `loadSeriesDetail`
            // never populates `nextUpEpisodes` for that pass either — clear
            // it here so a stale cross-season list from a PRIOR refresh can't
            // leave dangling nav entries pointing at the wrong season.
            let nextUpSeasonId = refreshedNextUp?.seasonID
            // Against the season on screen NOW, not the one captured before the
            // awaits: the user may have switched season meanwhile (B8).
            if let nextUpSeasonId, nextUpSeasonId != selectedSeasonId {
                let refreshedNextUpEpisodes = (try? await apiClient.getEpisodes(
                    seriesId: id, seasonId: nextUpSeasonId, userId: userId
                )) ?? []
                guard loadGeneration == generation else { return }
                nextUpEpisodes = refreshedNextUpEpisodes
            } else {
                nextUpEpisodes = []
            }

            rebuildNavigationMaps()
            isFavorite = item?.userData?.isFavorite ?? false
            isPlayed = item?.userData?.isPlayed ?? false
        } else {
            // A collection's films too: their checks, and where « Tout lire »
            // starts. Only their marks — watching changes nothing else.
            let memberIds = collectionChildren.compactMap(\.id)
            async let membersTask: [String: UserItemDataDto]? = memberIds.isEmpty
                ? nil : try? await apiClient.getUserData(itemIds: memberIds, userId: userId)
            let refreshedUserData = try? await apiClient.fetchUserData(itemId: id, userId: userId)
            let membersData = await membersTask
            guard loadGeneration == generation else { return }
            if let membersData {
                collectionChildren = collectionChildren.map { member in
                    var member = member
                    if let data = member.id.flatMap({ membersData[$0] }) { member.userData = data }
                    return member
                }
            }
            if let refreshedUserData {
                // Splice onto the item we already hold rather than replacing it:
                // `fetchUserData` returns only the userData slice on servers that
                // support the lightweight read, so there is no fresh item to
                // assign — and nothing else about a movie changed anyway.
                item?.userData = refreshedUserData
                isFavorite = refreshedUserData.isFavorite ?? false
                isPlayed = refreshedUserData.isPlayed ?? false
            }
        }
    }

    /// A subtitle file was added to `itemId`: its tracks are read again if this
    /// page holds it — the film itself, or an episode on it.
    func refreshTracks(of itemId: String, using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        if resolvedType == .series {
            guard nextUpEpisode?.id == itemId || (episodes + nextUpEpisodes).contains(where: { $0.id == itemId })
            else { return }
            await refreshAfterPlayback(using: appState)
        } else if item?.id == itemId,
                  let fresh = try? await appState.apiClient.getItem(userId: userId, itemId: itemId),
                  item?.id == itemId {
            item?.mediaSources = fresh.mediaSources
            item?.mediaStreams = fresh.mediaStreams
        }
    }

    /// Optimistic heart toggle — reverted if the server call fails.
    func toggleFavorite(using appState: AppState) async {
        guard let userId = appState.currentUserId, let id = item?.id else { return }
        let target = !isFavorite
        isFavorite = target
        do {
            try await appState.apiClient.setFavorite(itemId: id, userId: userId, favorite: target)
            NotificationCenter.default.post(name: .cinemaxFavoritesChanged, object: nil)
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: "CinemaxFavorites")
            #endif
        } catch {
            logger.error("Favorite toggle failed: \(error.localizedDescription, privacy: .public)")
            isFavorite = !target
        }
    }

    /// Optimistic watched toggle for the resolved item (a movie, or a whole
    /// series). Marking a series played cascades to its episodes server-side,
    /// so the visible season is re-fetched to catch up the per-episode marks.
    func togglePlayed(using appState: AppState) async {
        guard let userId = appState.currentUserId, let id = item?.id else { return }
        let target = !isPlayed
        isPlayed = target
        do {
            if target {
                try await appState.apiClient.markItemPlayed(itemId: id, userId: userId)
            } else {
                try await appState.apiClient.markItemUnplayed(itemId: id, userId: userId)
            }
            // The play chrome (Reprendre, progress bar, the Play target) reads
            // `item.userData` through `resolvedPlayTarget`, NOT `isPlayed`, so
            // flipping the flag alone left « Reprendre » standing on a film just
            // marked watched — and it really did reopen the film mid-way (the
            // defect `OptimisticFlag` fixed for card menus). Splice the change in
            // at once, then re-read server truth: Jellyfin resets the position
            // on BOTH marks (`MarkPlayed(resetPosition: true)`, `MarkUnplayed`),
            // and a series' next-up pointer moves with it.
            if item?.userData != nil {
                item?.userData?.isPlayed = target
                item?.userData?.playbackPositionTicks = 0
            }
            // `object: self` identifies the sender so this screen's own tier-2
            // observer can skip it: the refresh below already re-reads exactly
            // the slices a watched toggle moves.
            NotificationCenter.default.post(name: .cinemaxItemUserDataChanged, object: self)
            await refreshAfterPlayback(using: appState)
        } catch {
            logger.error("Played toggle failed: \(error.localizedDescription, privacy: .public)")
            isPlayed = !target
        }
    }

    /// Marks an entire season as watched, or not watched. The mark on a season
    /// id cascades to every episode server-side, so we optimistically flip all
    /// loaded episodes of the visible season, then re-read — next-up included,
    /// « Lecture » names it. Reverts + surfaces an error toast on failure.
    func markSeason(
        seasonId: String,
        played: Bool,
        using appState: AppState,
        toast: ToastCenter,
        loc: LocalizationManager
    ) async {
        guard let userId = appState.currentUserId else { return }

        // Optimistic: flip every loaded episode of THAT season. The ones on
        // screen may still be the previous season's (`selectSeason` names the
        // season first, and keeps the old list on a failure), and a special can
        // be listed inside a season without being its own.
        let previous = (episodes: episodes, nextUp: nextUpEpisode, nextUpEpisodes: nextUpEpisodes)
        let seasonEpisodes = episodes.filter { $0.seasonID == seasonId }
        for id in seasonEpisodes.compactMap(\.id) { setEpisodePlayed(id: id, played: played) }

        do {
            if played {
                // Not on screen yet: read now, before the mark dates them all.
                var dated = seasonEpisodes
                if dated.isEmpty, let seriesId = item?.id {
                    dated = ((try? await appState.apiClient.getEpisodes(
                        seriesId: seriesId, seasonId: seasonId, userId: userId)) ?? []).filter { $0.seasonID == seasonId }
                }
                try await appState.apiClient.markItemPlayed(itemId: seasonId, userId: userId)
                await dateSeasonEnd(dated, userId: userId, apiClient: appState.apiClient)
            } else {
                try await appState.apiClient.markItemUnplayed(itemId: seasonId, userId: userId)
            }
            toast.success(loc.localized(played ? "detail.season.markedWatched" : "detail.season.markedUnwatched"))
            NotificationCenter.default.post(name: .cinemaxItemUserDataChanged, object: self)
            await refreshAfterPlayback(using: appState)
        } catch {
            logger.error("Season mark failed: \(error.localizedDescription, privacy: .public)")
            if selectedSeasonId == seasonId, !seasonEpisodes.isEmpty { episodes = previous.episodes }
            nextUpEpisode = previous.nextUp
            nextUpEpisodes = previous.nextUpEpisodes
            toast.error(loc.userFacingMessage(for: error))
        }
    }

    /// The season was watched to its END today. Marked without a date, an
    /// episode keeps the one it carries (started or watched long ago), so
    /// « next up » — the one after the most recent — came back into the season.
    /// Never a date on the season itself: the server would give it to every
    /// episode, over the day each was really watched (10.11 and 12.4). A second
    /// ahead, the date travels without fractions and must not fall behind the
    /// ones just given. A failure changes nothing: the season is marked.
    private func dateSeasonEnd(_ episodes: [BaseItemDto], userId: String, apiClient: any APIClientProtocol) async {
        guard let last = episodes.last, let id = last.id,
              let date = NextUpCorrection.markDate(
                for: last.type, lastPlayed: last.userData?.lastPlayedDate, now: .now.addingTimeInterval(1)
              ) else { return }
        try? await apiClient.markItemPlayed(itemId: id, userId: userId, datePlayed: date)
    }

    /// The check on an iPhone / iPad episode card: the card itself says what
    /// happened, so a failure only puts it back.
    func toggleEpisodeWatched(_ episode: BaseItemDto, using appState: AppState) async {
        try? await setEpisodeWatched(episode, played: !(episode.userData?.isPlayed ?? false), using: appState)
    }

    /// Optimistic watched mark of one episode. Flips the local episode payload
    /// so the `Equatable` episode card re-renders immediately; reverts on a
    /// server failure, and throws it for a caller that reports it (the menu).
    func setEpisodeWatched(_ episode: BaseItemDto, played: Bool, using appState: AppState) async throws {
        guard let userId = appState.currentUserId, let id = episode.id else { return }
        let previousTicks = episode.userData?.playbackPositionTicks ?? 0
        setEpisodePlayed(id: id, played: played)
        do {
            if played {
                try await appState.apiClient.markItemPlayed(
                    itemId: id, userId: userId,
                    datePlayed: NextUpCorrection.markDate(for: episode.type, lastPlayed: episode.userData?.lastPlayedDate)
                )
            } else {
                try await appState.apiClient.markItemUnplayed(itemId: id, userId: userId)
            }
        } catch {
            logger.error("Episode watched toggle failed: \(error.localizedDescription, privacy: .public)")
            setEpisodePlayed(id: id, played: !played, positionTicks: previousTicks)
            throw error
        }
        NotificationCenter.default.post(name: .cinemaxItemUserDataChanged, object: self)
        await refreshSeriesPlayedState(using: appState)
    }

    // MARK: « J'ai tout vu jusqu'ici »

    /// What the entry would mark, read from the server when it is asked for:
    /// the season on screen says nothing about the others, and a mark made
    /// elsewhere must not be dated again. `nil` for an episode it cannot
    /// apply to (`WatchedUpToPlan`).
    func watchedUpToPlan(for episodeId: String, using appState: AppState) async throws -> WatchedUpToPlan? {
        guard let userId = appState.currentUserId, let seriesId = item?.id else { return nil }
        let refs = try await appState.apiClient.getSeriesEpisodeRefs(seriesId: seriesId, userId: userId)
        let data = try await appState.apiClient.getUserData(itemIds: refs.map(\.id), userId: userId)
        return WatchedUpToPlan(
            upTo: episodeId, in: refs,
            seasons: seasons.compactMap { season in season.id.map { ($0, season.indexNumber) } },
            watched: Set(data.filter { $0.value.isPlayed ?? false }.keys)
        )
    }

    /// Sends the plan's marks in its order, one at a time, and shows each one
    /// only once the server took it. The first failure stops everything, and
    /// the page is re-read either way: whatever happened, it shows the truth.
    func markWatched(
        _ plan: WatchedUpToPlan, using appState: AppState, toast: ToastCenter, loc: LocalizationManager, now: Date = .now
    ) async {
        guard let userId = appState.currentUserId, let seriesId = item?.id, !isMarkingUpTo else { return }
        isMarkingUpTo = true
        defer { isMarkingUpTo = false }
        let apiClient = appState.apiClient
        var marked = 0
        do {
            for (index, step) in plan.steps.enumerated() {
                let date = plan.date(ofStep: index, now: now)
                var targets = step.episodeIds
                if case .season(let seasonId, let meant) = step {
                    // One light request in place of one mark per episode.
                    let listed = try? await apiClient.getEpisodeRefs(seriesId: seriesId, seasonId: seasonId, userId: userId)
                    if WatchedUpToPlan.marksSeasonAtOnce(meant: meant, serverList: listed) { targets = [seasonId] }
                }
                for id in targets {
                    try await apiClient.markItemPlayed(itemId: id, userId: userId, datePlayed: date)
                    marked += 1
                }
                for id in step.episodeIds { setEpisodePlayed(id: id, played: true) }
            }
            toast.success(plan.needsConfirmation
                ? loc.counted("detail.markUpTo.done", plan.changedCount) : loc.localized("card.markedWatched"))
        } catch {
            logger.error("Watched up to here stopped after \(marked) marks: \(error.localizedDescription, privacy: .public)")
            toast.error(marked > 0 ? loc.localized("detail.markUpTo.partial") : loc.userFacingMessage(for: error))
        }
        if marked > 0 { NotificationCenter.default.post(name: .cinemaxItemUserDataChanged, object: self) }
        await refreshAfterPlayback(using: appState)
    }

    /// The SERIES' own watched state after an episode toggle: the server
    /// derives it from its episodes, and the fiche's series button stayed on
    /// its stale value — the tier-2 notification it posts is one it ignores
    /// itself (recette 2026-10-08, D12-OBS-1). « Lecture » moves too: it opens
    /// the episode after the one just marked. Two light reads, and never the
    /// episodes: a second mark made meanwhile would lose its immediate look.
    private func refreshSeriesPlayedState(using appState: AppState) async {
        guard resolvedType == .series, let userId = appState.currentUserId, let seriesId = item?.id else { return }
        episodeMarkGeneration += 1
        let generation = episodeMarkGeneration
        let load = loadGeneration
        let apiClient = appState.apiClient
        async let dataTask = apiClient.fetchUserData(itemId: seriesId, userId: userId)
        async let nextUpTask = apiClient.getNextUp(seriesId: seriesId, userId: userId)
        let data = try? await dataTask
        // Two optionals: « nothing next up » is an answer, a failure is not.
        var nextUp: BaseItemDto??
        do { nextUp = .some(try await nextUpTask) } catch {}
        guard generation == episodeMarkGeneration, load == loadGeneration, item?.id == seriesId else { return }
        if let data {
            item?.userData = data
            isPlayed = data.isPlayed ?? false
        }
        if let nextUp {
            nextUpEpisode = nextUp
            nextUpLoadFailed = false
        }
    }

    /// Reflects a played-state change in the local episode arrays so the
    /// `Equatable` episode cards re-render. Either mark also clears the
    /// resume position, as Jellyfin does on both, so no « Reprendre » survives
    /// a toggle (a position alone makes a resume — `isResumable`). Only mutates the
    /// existing `userData` (episodes always carry it — fetched with
    /// `enableUserData: true`).
    private func setEpisodePlayed(id: String, played: Bool, positionTicks: Int = 0) {
        func apply(to ep: inout BaseItemDto) {
            guard var userData = ep.userData else { return }
            userData.isPlayed = played
            userData.playbackPositionTicks = positionTicks
            ep.userData = userData
        }
        if let idx = episodes.firstIndex(where: { $0.id == id }) { apply(to: &episodes[idx]) }
        if let idx = nextUpEpisodes.firstIndex(where: { $0.id == id }) { apply(to: &nextUpEpisodes[idx]) }
        if nextUpEpisode?.id == id, var ep = nextUpEpisode {
            apply(to: &ep)
            nextUpEpisode = ep
        }
    }

    /// Loads a BoxSet's members.
    ///
    /// Side task off the critical path and silent on failure, like
    /// `loadCollection` and `loadRemoteTargets`: the hero paints first, and a
    /// collection that comes back empty renders no section rather than an error
    /// over an otherwise-fine screen.
    ///
    /// Sorted by release date so the set reads in the order it was made — the
    /// one ordering a collection has that an alphabetical list destroys.
    ///
    /// A pass a newer `load()` superseded writes nothing (`sideTaskGeneration`).
    /// Then the saga, owned = these members — skipped when Jellyfin could not
    /// answer: Jellyfin decides what is « in the library ».
    private func loadCollectionChildren(of boxSet: BaseItemDto, using appState: AppState, generation: Int) async {
        guard let userId = appState.currentUserId, let id = boxSet.id else { return }
        // ONE decision per pass: the members' fields and whether the saga is
        // asked at all — members fetched without their TMDb ids prove nothing.
        let sagaMayShow = allowsSeerr()
        let members = try? await appState.apiClient.getItems(
            userId: userId,
            parentId: id,
            sortBy: [.premiereDate],
            sortOrder: [.ascending],
            limit: 100,
            enableTotalRecordCount: false,
            fieldSet: Self.memberFieldSet(sagaMayShow: sagaMayShow)
        ).items
        guard !Task.isCancelled, sideTaskGeneration == generation, let members else { return }
        if !members.isEmpty { collectionChildren = members }
        await loadSeerrSaga(
            collectionId: SeerrMissing.tmdbCollectionId(of: boxSet),
            owned: SeerrMissing.ownedTmdbIds(collectionChildren), fetchedProviderIds: sagaMayShow,
            generation: generation)
    }

    /// The BoxSet holding this film (« Fait partie de ») and its other members,
    /// then the saga, owned = that row + the film itself — so neither is ever
    /// offered. Same guard and same Jellyfin-first rule as
    /// `loadCollectionChildren`.
    private func loadCollection(of movie: BaseItemDto, using appState: AppState, generation: Int) async {
        guard let userId = appState.currentUserId, let id = movie.id else { return }
        // ONE decision per pass (see `loadCollectionChildren`): the members'
        // limit and fields, and whether the saga is asked.
        let sagaMayShow = allowsSeerr()
        let tmdbCollectionId = movie.providerIDs?
            .first { $0.key.caseInsensitiveCompare("TmdbCollection") == .orderedSame }?
            .value
        let boxsets = try? await appState.apiClient.getCollections(
            containingItemId: id, tmdbCollectionId: tmdbCollectionId, userId: userId
        )
        guard !Task.isCancelled, sideTaskGeneration == generation, let boxsets else { return }
        if let boxset = boxsets.first, let boxsetId = boxset.id {
            // The whole BoxSet while the saga may show (like a BoxSet fiche's
            // members): this row IS the owned set, and a 20-film cap would
            // offer a film the library holds. Otherwise the row's 20.
            let members = try? await appState.apiClient.getItems(
                userId: userId,
                parentId: boxsetId,
                sortBy: [.premiereDate],
                sortOrder: [.ascending],
                limit: sagaMayShow ? 100 : 20,
                enableTotalRecordCount: false,
                fieldSet: Self.memberFieldSet(sagaMayShow: sagaMayShow)
            ).items
            guard !Task.isCancelled, sideTaskGeneration == generation, let members else { return }
            let others = members.filter { $0.id != id }
            if !others.isEmpty {
                collectionName = boxset.name
                collectionItems = others
            }
        }
        await loadSeerrSaga(
            collectionId: SeerrMissing.tmdbCollectionId(of: movie),
            owned: SeerrMissing.ownedTmdbIds(collectionItems + [movie]), fetchedProviderIds: sagaMayShow,
            generation: generation)
    }

    /// A collection's members carry their TMDb ids only while the saga may
    /// show (`ProviderIds` costs every member's payload); otherwise the lean
    /// card set — nothing reads their synopsis or genres.
    private static func memberFieldSet(sagaMayShow: Bool) -> ItemFieldSet {
        sagaMayShow ? .cardWithProviderIds : .card
    }

    /// The saga's films the library lacks — after the owned ones, never
    /// instead of them. Silent like `loadSeerrSeasons`: no TMDb collection id,
    /// or members fetched without their TMDb ids (`fetchedProviderIds`) ⇒ no
    /// call; an error or the deadline hides it.
    private func loadSeerrSaga(
        collectionId: Int?, owned: Set<SeerrOwnedKey>, fetchedProviderIds: Bool, generation: Int
    ) async {
        guard !Task.isCancelled, sideTaskGeneration == generation else { return }
        guard fetchedProviderIds, let collectionId, allowsSeerr(), let seerr, let snapshot = seerr.snapshot() else {
            setSeerrSaga(.hidden, name: nil, snapshot: nil)
            return
        }
        setSeerrSaga(.loading, name: nil, snapshot: snapshot)
        let section = await seerr.loadSection(deadline: seerrDeadline) { client, credential in
            let collection = try await client.collection(id: collectionId, credential)
            // One answer carrying the name too: `loadSection` hands back a list.
            return [SeerrSagaAnswer(name: collection.name, missing: SeerrMissing.saga(collection, owned: owned))]
        }
        guard !Task.isCancelled, sideTaskGeneration == generation else { return }
        guard case .loaded(let answers) = section, let answer = answers.first else {
            // An error, the deadline, or the account moved (`nil`).
            setSeerrSaga(.hidden, name: nil, snapshot: nil)
            return
        }
        setSeerrSaga(.loaded(answer.missing), name: answer.name.isEmpty ? nil : answer.name, snapshot: snapshot)
    }

    /// Side task, same discipline as `loadRemoteTargets`: having no trailer is
    /// the ordinary outcome, so a failed probe degrades to "no button" and
    /// never to an error over an otherwise-fine screen.
    func loadLocalTrailers(using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        let id = item?.id ?? itemId
        let generation = loadGeneration
        guard let trailers = try? await appState.apiClient.getLocalTrailers(itemId: id, userId: userId) else { return }
        guard generation == loadGeneration else { return }
        localTrailers = trailers
    }

    /// Discovers the sessions the "Play on…" affordance can target.
    ///
    /// **Deliberately silent on failure**: having no target is the ordinary case,
    /// so a failed probe must degrade to "no button" — never to an error state
    /// over an otherwise-fine detail screen. Logged at debug level only.
    ///
    /// Internal rather than private: the picker sheet re-runs the same probe
    /// when it opens (its snapshot has to be fresh at the moment a command is
    /// sent), and the tests exercise this path directly.
    func loadRemoteTargets(using appState: AppState, cardActions: CardActionPresenter? = nil) async {
        guard let userId = appState.currentUserId else { return }
        let generation = loadGeneration
        do {
            // `cached: true` — this probe only decides whether the button is
            // DRAWN, and the sheet re-probes uncached when it opens.
            let sessions = try await appState.apiClient.getControllableSessions(userId: userId, cached: true)
            remoteTargets = RemotePlayTarget.resolve(
                sessions: sessions,
                currentUserId: userId,
                excludingDeviceId: KeychainService.getOrCreateDeviceID()
            )
            // The context menu can't probe before it draws: it reads this
            // count, written only by a real probe. No speculative request is
            // added here.
            //
            // **Guarded on change.** This is root-hosted state that every live
            // card's menu reads, and `@Observable` fires `withMutation` even
            // when the value is identical — so an unguarded write on every
            // detail-screen open (and every retry) invalidated the menu
            // modifier of every card still mounted behind it, each of which
            // then rebuilt. The equality guard is what actually removes that.
            //
            // The generation check covers the narrower case the rest of this
            // view model guards: a superseded pass on THIS instance (a retry, a
            // `refreshAfterPlayback`) must not write. It deliberately does not
            // claim to catch a popped screen — that screen's view model never
            // bumps its generation again, and its `Task` holds `self` alive
            // until the await returns.
            if loadGeneration == generation,
               cardActions?.knownRemoteTargetCount != remoteTargets.count {
                cardActions?.knownRemoteTargetCount = remoteTargets.count
            }
        } catch {
            // Unchanged: having no target is the ordinary case, a failed probe
            // degrades to "no button", never to an error screen.
            // `knownRemoteTargetCount` is deliberately NOT reset to 0 here — a
            // network failure doesn't prove there's no target, and overwriting
            // it would make the menu entry disappear after a mere hiccup.
            logger.debug("Remote targets probe failed: \(error.localizedDescription, privacy: .public)")
            remoteTargets = []
        }
    }

    /// Fans out the series-level fetches in parallel — similar, seasons, and next-up
    /// have no dependencies on each other. Episode lists depend on the resolved
    /// season IDs, so a second (parallel) stage fetches the current season's and
    /// the next-up season's episodes together when they differ.
    ///
    /// `preferredSeasonId` is the season to open on (see `initialSeasonId`) —
    /// `nil` for a series opened as itself, which lands on its next episode's.
    /// That costs no request and no wait: next-up is answered before any
    /// episode list is asked for, and its season's list is then the only one.
    private func loadSeriesDetail(
        seriesId: String,
        apiClient: any APIClientProtocol,
        userId: String,
        generation: Int,
        preferredSeasonId: String? = nil
    ) async throws {
        async let seasonsTask = apiClient.getSeasons(seriesId: seriesId, userId: userId)
        async let nextUpTask = apiClient.getNextUp(seriesId: seriesId, userId: userId)

        let loadedSeasons = try await seasonsTask
        let loadedNextUp: BaseItemDto?
        let nextUpFailed: Bool
        do {
            loadedNextUp = try await nextUpTask
            nextUpFailed = false
        } catch {
            loadedNextUp = nil
            nextUpFailed = true
        }
        guard loadGeneration == generation else { return }
        seasons = loadedSeasons
        nextUpEpisode = loadedNextUp
        nextUpLoadFailed = nextUpFailed

        // Not `loadedSeasons.first` blindly: a fiche reached by an episode's id
        // (`cinemax://item/…` from the widget / Top Shelf, a search result, a
        // favorite) opened on season 1 whatever season the episode was in.
        let preferred = preferredSeasonId ?? loadedNextUp?.seasonID
        guard let seasonId = Self.initialSeasonId(in: loadedSeasons, preferring: preferred) else {
            rebuildNavigationMaps()
            return
        }
        selectedSeasonId = seasonId

        let nextUpSeasonId = loadedNextUp?.seasonID
        if let nextUpSeasonId, nextUpSeasonId != seasonId {
            async let currentEpisodesTask = apiClient.getEpisodes(seriesId: seriesId, seasonId: seasonId, userId: userId)
            async let nextUpEpisodesTask = apiClient.getEpisodes(seriesId: seriesId, seasonId: nextUpSeasonId, userId: userId)
            let loadedEpisodes = try await currentEpisodesTask
            let loadedNextUpEpisodes = (try? await nextUpEpisodesTask) ?? []
            guard loadGeneration == generation else { return }
            episodes = loadedEpisodes
            nextUpEpisodes = loadedNextUpEpisodes
        } else {
            let loadedEpisodes = try await apiClient.getEpisodes(seriesId: seriesId, seasonId: seasonId, userId: userId)
            guard loadGeneration == generation else { return }
            episodes = loadedEpisodes
        }

        rebuildNavigationMaps()
    }

    /// The season a fiche opens on: `preferred` — the season of the episode
    /// (or the season itself) the fiche was opened for — when the series lists
    /// it, else the first one. A preferred season missing from the list (a
    /// hidden specials season, a stale id) falls back rather than showing an
    /// empty episode list.
    static func initialSeasonId(in seasons: [BaseItemDto], preferring preferred: String?) -> String? {
        if let preferred, seasons.contains(where: { $0.id == preferred }) {
            return preferred
        }
        return seasons.first?.id
    }

    /// Whether a rating clears the Privacy & Security cap. Unrated passes —
    /// see `ContentRatingClassifier` for why missing data is not hidden.
    func passesAgeCap(_ rating: String?) -> Bool {
        ContentRatingClassifier.passes(
            rating: rating,
            maxAge: defaults.integer(forKey: SettingsKey.privacyMaxContentAge)
        )
    }

    /// Fills `seriesEpisodeRefs` off the critical path and re-derives the
    /// navigation maps with it. Silent on failure (the maps keep stopping at
    /// the season), dropped if the screen has moved on to another item.
    private func loadSeriesNavigation(seriesId: String, using appState: AppState) async {
        guard let userId = appState.currentUserId,
              let loaded = try? await appState.apiClient.getSeriesEpisodeRefs(seriesId: seriesId, userId: userId)
        else { return }
        guard item?.id == seriesId, loaded != seriesEpisodeRefs else { return }
        seriesEpisodeRefs = loaded
        rebuildNavigationMaps()
    }

    /// Waits for the series-wide chain, `deadline` at most: for a playback
    /// nobody pressed « Lecture » for (« Lire sur… », Siri, Watch Together),
    /// which starts as soon as the page has loaded and hands the player its
    /// neighbours up front — the season's own list ends the series at the end
    /// of the season. Past the deadline that list stands. The loser is not
    /// cancelled: it fills the 300 s cache.
    func waitForSeriesNavigation(
        atMost deadline: Duration = CardEpisodeNavigationResolver.probeDeadline
    ) async {
        guard let task = seriesNavigationTask else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let race = ProbeRace(continuation)
            Task {
                await task.value
                race.resume(())
            }
            Task {
                try? await Task.sleep(for: deadline)
                race.resume(())
            }
        }
    }

    /// Fills « Titres similaires » off the critical path. Silent on failure —
    /// no row, never an error over a fiche that loaded fine — and dropped if
    /// the screen has moved on to another item in the meantime.
    private func loadSimilar(for sourceId: String, using appState: AppState) async {
        guard let userId = appState.currentUserId,
              let loaded = try? await appState.apiClient.getSimilarItems(itemId: sourceId, userId: userId, limit: 12)
        else { return }
        guard item?.id == sourceId else { return }
        if loaded != similarItems { similarItems = loaded }
    }

    /// The seasons Seerr knows (TMDb) that the library lacks — after the owned
    /// ones, never instead of them. Silent: no TMDb id ⇒ no call; an error or
    /// the deadline hides the row, nothing says why (only Settings names
    /// Seerr). A newer `load()` owns the row once it starts: this pass then
    /// writes nothing (it was cancelled, and its generation is no longer the
    /// owner's).
    private func loadSeerrSeasons(for series: BaseItemDto, generation: Int) async {
        // A pass cancelled or superseded before it even ran writes NOTHING —
        // not the skeleton, not `.hidden` over the newer pass's row.
        guard !Task.isCancelled, sideTaskGeneration == generation else { return }
        guard !seasons.isEmpty, let tmdbId = SeerrMissing.tmdbId(of: series),
              allowsSeerr(), let seerr, let snapshot = seerr.snapshot() else {
            setSeerrSeasons(.hidden, snapshot: nil)
            return
        }
        let owned = Set(seasons.compactMap(\.indexNumber))
        let includeSpecials = seerr.publicSettings?.enableSpecialEpisodes ?? false
        setSeerrSeasons(.loading, snapshot: snapshot)
        let section = await seerr.loadSection(deadline: seerrDeadline) { client, credential in
            let details = try await self.seerrSeries(tmdbId: tmdbId, snapshot: snapshot, client, credential)
            return SeerrMissing.seasons(details, ownedSeasonNumbers: owned, includeSpecials: includeSpecials)
                .sorted { $0.seasonNumber < $1.seasonNumber }
        }
        guard !Task.isCancelled, sideTaskGeneration == generation else { return }
        // `nil` = the account moved: nothing of this answer is written, and
        // the skeleton goes rather than wait for the next profile.
        setSeerrSeasons(section ?? .hidden, snapshot: section == nil ? nil : snapshot)
    }

    func selectSeason(_ seasonId: String, seriesId: String, using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        // Re-selecting the season on screen reloads it but must not slide it.
        let isSeasonChange = selectedSeasonId != seasonId
        selectedSeasonId = seasonId
        seasonGeneration += 1
        let expectedGeneration = seasonGeneration
        do {
            let newEpisodes = try await appState.apiClient.getEpisodes(seriesId: seriesId, seasonId: seasonId, userId: userId)
            guard seasonGeneration == expectedGeneration else { return }
            episodes = newEpisodes
            if isSeasonChange { seasonSwapCount += 1 }
            rebuildNavigationMaps()
            reloadSeerrEpisodes(using: appState)
        } catch {
            // Keep existing episodes on error
        }
    }

    /// Rebuilds the precomputed episode navigation maps from current episode lists.
    /// Precomputes the refs + id→index pair once per list so per-episode
    /// population is O(1) instead of re-running compactMap+firstIndex inside
    /// `buildEpisodeNavigation` on every call.
    ///
    /// The series-wide chain wins wherever it knows the episode: the last
    /// episode of a season is followed by the first of the next one. The
    /// season's own list stays underneath as the fallback (request failed, or
    /// an episode newer than the 300 s-cached series list).
    private func rebuildNavigationMaps() {
        navigationRevision &+= 1
        var map = Self.makeNavigationMap(from: episodes)
        let chains = SeriesEpisodeChains(seriesEpisodeRefs)
        for ref in seriesEpisodeRefs {
            guard let pre = chains.precomputed(for: ref.id) else { continue }
            map[ref.id] = buildEpisodeNavigation(for: ref.id, refs: pre.refs, indexByID: pre.indexByID)
        }
        episodeNavigationMap = map
        nextUpNavigationMap = Self.makeNavigationMap(from: nextUpEpisodes)
    }

    private static func makeNavigationMap(
        from episodes: [BaseItemDto]
    ) -> [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] {
        guard !episodes.isEmpty else { return [:] }
        let (refs, indexByID) = precomputeEpisodeRefs(episodes)
        var map: [String: (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?)] = [:]
        map.reserveCapacity(refs.count)
        for ref in refs {
            map[ref.id] = buildEpisodeNavigation(
                for: ref.id, refs: refs, indexByID: indexByID
            )
        }
        return map
    }
}
