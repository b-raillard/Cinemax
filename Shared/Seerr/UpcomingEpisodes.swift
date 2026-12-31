import Foundation
import OSLog
import JellyfinAPI
import CinemaxKit

private let logger = Logger(subsystem: "com.cinemax", category: "Upcoming")

/// Whose next episode « Prochainement » announces (`home.upcomingScope`).
enum UpcomingScope: String, CaseIterable, Identifiable {
    /// Every library series still running.
    case all
    /// Those the user has started or marked favourite.
    case followed

    var id: String { rawValue }

    /// Absent or unknown reads as `all`.
    init(stored: String) { self = Self(rawValue: stored) ?? .all }

    static let icon = "play.tv"
    var labelKey: String { "settings.homePage.upcomingScope.\(rawValue)" }

    /// Without Seerr the choice would do nothing: it is not shown.
    static func isOffered(rowIsOn: Bool, source: UpcomingSource) -> Bool { rowIsOn && source == .seerr }
}

/// « Prochainement » (Home): the next episode of the library's series.
/// Pure. A Jellyfin without TheTVDB's plugin holds no future episode at all,
/// so the dates come from Seerr (`GET /tv/{id}`, `nextEpisodeToAir`), merged
/// with the virtual episodes of a server that has the plugin.
enum UpcomingEpisodes {
    /// Cards on the rail.
    static let railLimit = 20
    /// What is asked of `/Shows/Upcoming`: more than the rail draws, because
    /// its FILES dated ahead are left out — and read, so that an episode the
    /// library already holds is not announced.
    static let serverLimit = 100
    /// Series asked of Seerr at most, one call each.
    static let maxSeries = 150
    /// Calls in flight at once.
    static let maxConcurrentLookups = 5
    /// Answers kept at most, on the device and in the account's copy.
    static let maxAnswers = 500

    // MARK: When a series is asked again

    /// One answer of Seerr, « nothing announced » included.
    struct Answer: Equatable, Codable {
        var episode: SeerrNextEpisode?
        var askedAt: Date
        /// The day the last dated episode aired (`yyyy-MM-dd`), kept while
        /// Seerr announces nothing after it.
        var lastAirDate: String?
        /// Seerr refused this series: `episode` is its last real answer, and
        /// this delay replaces the table's.
        var retryHours: Int?
    }

    /// What Seerr says of one series.
    enum Outcome: Equatable, Sendable {
        /// `nil`: nothing announced, or a series it does not know (404).
        case next(SeerrNextEpisode?)
        /// A 500 on that series, or an answer that cannot be read. Seerr says
        /// « Unable to retrieve series. » for an id TMDb does not know AND
        /// while TMDb does not answer it (3.5.1, `server/routes/tv.ts`): never
        /// proof there is nothing.
        case refused
    }

    private static let day: TimeInterval = 86_400

    /// Daily for this many days after an episode aired: the time TMDb takes to
    /// date the next one. Weekly otherwise.
    private static let dailyDays = 14

    /// Whether Seerr is asked about a series: never asked, a week after the
    /// answer, once its date has passed, then daily for `dailyDays` while it
    /// says nothing new.
    static func isDue(_ answer: Answer?, now: Date, timeZone: TimeZone = .current) -> Bool {
        guard let answer else { return true }
        let asked = believed(answer, now: now).askedAt
        if let hours = answer.retryHours { return now >= asked + TimeInterval(hours) * 3600 }
        let weekly = asked + 7 * day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let aired = airDay(answer.episode?.airDate ?? answer.lastAirDate, timeZone: timeZone),
              let passed = calendar.date(byAdding: .day, value: 1, to: aired),
              let dailyEnd = calendar.date(byAdding: .day, value: dailyDays + 1, to: aired) else { return now >= weekly }
        if asked < passed { return now >= min(weekly, passed) }
        return now >= (asked + day < dailyEnd ? asked + day : weekly)
    }

    /// An answer dated ahead of this clock (another device's) counts as a week
    /// old: shown, but due, and any other one wins. Five minutes are two
    /// clocks, not a wrong date.
    private static func believed(_ answer: Answer, now: Date) -> Answer {
        guard answer.askedAt > now + 300 else { return answer }
        var answer = answer
        answer.askedAt = Date(timeIntervalSince1970: (now - 7 * day).timeIntervalSince1970.rounded(.down))
        return answer
    }

    /// What is remembered of `outcome`. A refusal keeps the last answer and is
    /// asked again in an hour when Seerr answered for NO series of the pass
    /// (TMDb out of its reach), in a day otherwise, then weekly.
    static func answer(
        _ outcome: Outcome, after previous: Answer?, anyAnswered: Bool, now: Date, timeZone: TimeZone = .current
    ) -> Answer {
        // Whole seconds, as the account's copy holds them — and later than the
        // answer it replaces, or that one (a clock slightly ahead, two forced
        // passes at once) would win the merge.
        let second = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let asked = previous.map { max(second, believed($0, now: now).askedAt + 1) } ?? second
        guard case .next(let episode) = outcome else {
            return Answer(
                episode: previous?.episode, askedAt: asked, lastAirDate: previous?.lastAirDate,
                retryHours: (previous?.retryHours).map { $0 < 24 ? 24 : 7 * 24 } ?? (anyAnswered ? 24 : 1))
        }
        var answer = Answer(episode: episode, askedAt: asked)
        if episode?.airDate == nil, let last = previous?.episode?.airDate ?? previous?.lastAirDate,
           let day = airDay(last, timeZone: timeZone), day <= now {
            answer.lastAirDate = last
        }
        return answer
    }

    /// Per series the latest answer wins. Not renewed for sixty days, or past
    /// `maxAnswers`: dropped.
    static func merged(_ left: [Int: Answer], _ right: [Int: Answer], now: Date) -> [Int: Answer] {
        let all = left.mapValues { believed($0, now: now) }
            .merging(right.mapValues { believed($0, now: now) }) { $1.askedAt > $0.askedAt ? $1 : $0 }
            .filter { now.timeIntervalSince($0.value.askedAt) <= 60 * day }
        guard all.count > maxAnswers else { return all }
        let latest = all.sorted { ($0.value.askedAt, $0.key) > ($1.value.askedAt, $1.key) }.prefix(maxAnswers)
        return Dictionary(uniqueKeysWithValues: latest.map { ($0.key, $0.value) })
    }

    /// The first instant of a `yyyy-MM-dd` day, in the device's time zone.
    private static func airDay(_ raw: String?, timeZone: TimeZone) -> Date? {
        raw.flatMap { try? Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().parse($0) }
    }

    // MARK: Which series

    /// The series `scope` announces, the followed ones FIRST (`capped` cuts
    /// from the end). The same series held in two libraries counts once.
    static func candidates(_ series: [BaseItemDto], scope: UpcomingScope, resumeSeriesIds: Set<String>) -> [BaseItemDto] {
        let followed = followed(series, resumeSeriesIds: resumeSeriesIds)
        guard scope == .all else { return followed }
        var known = Set(followed.compactMap(SeerrMissing.tmdbId(of:)))
        return followed + series.filter { item in
            isRunning(item) && SeerrMissing.tmdbId(of: item).map { known.insert($0).inserted } == true
        }
    }

    /// Not ended, and Seerr can be asked: it has a TMDb id.
    private static func isRunning(_ item: BaseItemDto) -> Bool {
        item.id != nil && SeerrMissing.tmdbId(of: item) != nil && item.status != SeriesStatus.ended.rawValue
    }

    /// Running series the user has started (an episode watched or under way)
    /// or marked favourite.
    /// `resumeSeriesIds`: the series of « Reprendre » — an episode under way
    /// counts nowhere on its series.
    static func followed(_ series: [BaseItemDto], resumeSeriesIds: Set<String>) -> [BaseItemDto] {
        series.filter { item in
            guard let id = item.id, isRunning(item) else { return false }
            let data = item.userData
            let watched = (item.recursiveItemCount ?? 0) - (data?.unplayedItemCount ?? item.recursiveItemCount ?? 0)
            return watched > 0 || data?.isPlayed == true || data?.isFavorite == true || resumeSeriesIds.contains(id)
        }
    }

    /// The `limit` series watched most recently; `recentSeriesIds` is that
    /// order (repeats allowed), the others follow in the library's own.
    static func capped(_ series: [BaseItemDto], recentSeriesIds: [String], limit: Int = maxSeries) -> [BaseItemDto] {
        guard series.count > limit else { return series }
        let rank = Dictionary(recentSeriesIds.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let ranked = series.enumerated().sorted {
            let left = $0.element.id.flatMap { rank[$0] } ?? .max
            let right = $1.element.id.flatMap { rank[$0] } ?? .max
            return left == right ? $0.offset < $1.offset : left < right
        }
        return ranked.prefix(limit).map(\.element)
    }

    // MARK: Cards

    /// Seerr's answer as the episode the rail draws; `nil` without a date.
    /// The air date is a calendar DAY: read in the device's time zone, so the
    /// card prints the very day TMDb gives.
    static func episode(_ next: SeerrNextEpisode, of series: BaseItemDto, timeZone: TimeZone = .current) -> BaseItemDto? {
        guard let seriesId = series.id, let date = airDay(next.airDate, timeZone: timeZone) else { return nil }
        var episode = BaseItemDto(id: "next-\(seriesId)", type: .episode)
        episode.seriesID = seriesId
        episode.seriesName = series.name
        episode.parentIndexNumber = next.seasonNumber
        episode.indexNumber = next.episodeNumber
        episode.premiereDate = date
        episode.parentBackdropItemID = seriesId
        episode.parentBackdropImageTags = series.backdropImageTags
        return episode
    }

    /// The rail: `server` is `/Shows/Upcoming` as answered, `announced` what
    /// Seerr knows. Of the server's, only VIRTUAL episodes are to come — the
    /// others are files already in the library, and take Seerr's same episode
    /// off with them. One card per series, its earliest date, today included.
    static func rail(
        server: [BaseItemDto], announced: [BaseItemDto], now: Date = Date(), calendar: Calendar = .current
    ) -> [BaseItemDto] {
        let today = calendar.startOfDay(for: now)
        let held = server.filter { $0.locationType != .virtual }
        let candidates = server.filter { $0.locationType == .virtual }
            + announced.filter { next in !held.contains { $0.holds(next) } }
        var earliest: [String: BaseItemDto] = [:]
        for item in candidates {
            guard let series = item.seriesID ?? item.id, let date = item.premiereDate, date >= today else { continue }
            // On a tie the server's own stays: it comes first.
            if let known = earliest[series]?.premiereDate, known <= date { continue }
            earliest[series] = item
        }
        let sorted = earliest.values.sorted {
            let left = ($0.premiereDate ?? .distantFuture, $0.seriesName ?? "")
            let right = ($1.premiereDate ?? .distantFuture, $1.seriesName ?? "")
            return left < right
        }
        return Array(sorted.prefix(railLimit))
    }
}

private extension BaseItemDto {
    /// This file is (or, a double episode, includes) `episode`.
    func holds(_ episode: BaseItemDto) -> Bool {
        guard let seriesID, seriesID == episode.seriesID, let parentIndexNumber,
              parentIndexNumber == episode.parentIndexNumber,
              let first = indexNumber, let wanted = episode.indexNumber else { return false }
        return wanted >= first && wanted <= max(first, indexNumberEnd ?? first)
    }
}

/// Seerr's answers as kept on disk (`HomeSnapshotStore`, Caches), one file per
/// account: eighty series asked again at every launch kept the rail away for
/// 13 s on a Seerr answering in 800 ms. TMDb ids, episode numbers and dates —
/// no credential, no address. It draws the rail; `UpcomingAccountCopy` spares
/// the other devices the asking.
struct UpcomingAnswers: DiskSnapshot, Equatable {
    static let currentVersion = 1
    static let page = "upcoming"

    var version = Self.currentVersion
    /// By TMDb id.
    var answers: [Int: UpcomingEpisodes.Answer]
}

/// The same answers in the Jellyfin ACCOUNT, so that a person's iPhone, iPad
/// and Apple TV ask Seerr once between them: a DisplayPreferences entity of
/// its own, as `TrackPreferenceSync`'s. No plugin, no admin right.
enum UpcomingAccountCopy {
    static let preferencesId = "jellyglass-upcoming"
    static let client = "jellyglass"
    static let preferenceKey = "answers"

    /// Compact: up to `maxAnswers` of them.
    private struct Entry: Codable {
        /// Asked at, in seconds since 1970.
        var t: Int
        // Season, episode, air date.
        var s: Int?
        var e: Int?
        var d: String?
        /// `Answer.lastAirDate`.
        var l: String?
        /// `Answer.retryHours`.
        var r: Int?
    }

    static func encode(_ answers: [Int: UpcomingEpisodes.Answer]) -> String? {
        let entries = answers.map { id, answer in
            (String(id), Entry(
                t: Int(answer.askedAt.timeIntervalSince1970), s: answer.episode?.seasonNumber,
                e: answer.episode?.episodeNumber, d: answer.episode?.airDate, l: answer.lastAirDate, r: answer.retryHours))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(Dictionary(uniqueKeysWithValues: entries))).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Anything unreadable is an empty copy, never an error.
    static func decode(_ value: String?) -> [Int: UpcomingEpisodes.Answer] {
        guard let data = value?.data(using: .utf8),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return entries.reduce(into: [:]) { answers, item in
            guard let id = Int(item.key) else { return }
            let entry = item.value
            var episode: SeerrNextEpisode?
            if let season = entry.s, let number = entry.e {
                episode = SeerrNextEpisode(seasonNumber: season, episodeNumber: number, airDate: entry.d)
            }
            answers[id] = UpcomingEpisodes.Answer(
                episode: episode, askedAt: Date(timeIntervalSince1970: TimeInterval(entry.t)),
                lastAirDate: entry.l, retryHours: entry.r)
        }
    }
}

/// What a « Prochainement » card says of its episode.
struct UpcomingEpisodeLabel {
    /// « S01:E03 · Le 3 janv. 2027 », then without the year, then in digits:
    /// the first that fits is drawn.
    let subtitles: [String]
    /// « Andor, saison 1, épisode 3, Le 3 janv. 2027 ».
    let spoken: String

    @MainActor
    init(_ episode: BaseItemDto, loc: LocalizationManager) {
        func airs(_ style: Date.FormatStyle) -> String? {
            episode.premiereDate.map { loc.localized("home.upcoming.airs", $0.formatted(style.locale(loc.locale))) }
        }
        let date = airs(Date.FormatStyle(date: .abbreviated, time: .omitted))
        let digits = episode.premiereDate?.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(loc.locale))
        subtitles = [date, airs(.dateTime.day().month(.abbreviated)), digits].compactMap { date in
            date.map { [episode.seasonEpisodeCode, $0].compactMap { $0 }.joined(separator: " · ") }
        }
        spoken = [episode.spokenCardLabel(localize: { loc.localized($0) }), date].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Where the dates of « Prochainement » come from for this account — what the
/// row's help says in Réglages. Pure.
enum UpcomingSource: Equatable {
    case seerr
    /// Not set up, not signed in, not enabled for the account, or no Pro.
    case needsSeerr
    /// Jellyfin alone: an account capped by age, which never hears of Seerr —
    /// or one whose configuration could not be read yet (launched offline).
    case server

    static func of(
        ageCapped: Bool, proAllows: Bool, config: SeerrUserConfig?, connection: SeerrSession.Connection
    ) -> Self {
        if ageCapped { return .server }
        guard proAllows else { return .needsSeerr }
        guard let config else { return .server }
        guard SeerrAccess.showsBrowse(proAllows: true, ageCapped: false, config: config, isOnline: true) else {
            return .needsSeerr
        }
        switch connection {
        // Set up, and only not answering: signing in is not what is missing.
        case .connected, .unavailable: return .seerr
        case .notConnected, .notLinked, .keyRefused: return .needsSeerr
        }
    }

    @MainActor
    static func of(_ seerr: SeerrSession, proAccess: ProFeatureAccess?) -> Self {
        of(ageCapped: seerr.isAgeCapped, proAllows: proAccess?.allows(.requests) ?? true,
           config: seerr.config, connection: seerr.connection)
    }

    func helpKey(scope: UpcomingScope) -> String {
        switch self {
        case .seerr: SettingsHelp.key(scope == .all ? "homeUpcoming" : "homeUpcoming.followed")
        case .needsSeerr: SettingsHelp.key("homeUpcoming.needsSeerr")
        case .server: SettingsHelp.key("homeUpcoming.server")
        }
    }
}

/// What Réglages → Debug says of « Prochainement »'s answers, and whether Seerr
/// may be asked for them all.
enum UpcomingRefreshStatus: Equatable {
    case off
    /// Its dates do not come from Seerr: what the « Page d'accueil » switch says.
    case notSeerr(helpKey: String)
    case running
    case failed
    case none
    /// Series Seerr answered for, and when it last did.
    case answered(Int, latest: Date)

    static let icon = "calendar.badge.clock"

    var canRefresh: Bool {
        switch self {
        case .failed, .none, .answered: true
        case .off, .notSeerr, .running: false
        }
    }

    static func of(
        rowIsOn: Bool, source: UpcomingSource, scope: UpcomingScope,
        refresh: UpcomingEpisodesModel.Refresh, answers: [Int: UpcomingEpisodes.Answer]
    ) -> Self {
        guard rowIsOn else { return .off }
        guard source == .seerr else { return .notSeerr(helpKey: source.helpKey(scope: scope)) }
        switch refresh {
        case .running: return .running
        case .failed: return .failed
        case .idle:
            // A refusal is not an answer.
            let dates = answers.values.filter { $0.retryHours == nil }.map(\.askedAt)
            return dates.max().map { .answered(dates.count, latest: $0) } ?? .none
        }
    }

    @MainActor
    func text(_ loc: LocalizationManager) -> String {
        switch self {
        case .off: return loc.localized("settings.debug.upcoming.off")
        case .notSeerr(let key): return loc.localized(key)
        case .running: return loc.localized("settings.debug.upcoming.running")
        case .failed: return loc.localized("settings.debug.upcoming.failed")
        case .none: return loc.localized("settings.debug.upcoming.none")
        case .answered(let count, let latest):
            let day = latest.formatted(.dateTime.day().month(.abbreviated).locale(loc.locale))
            let time = latest.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(loc.locale))
            return loc.localized("settings.debug.upcoming.answered", loc.counted("settings.debug.upcoming.series", count), day, time)
        }
    }
}

/// Seerr's half of « Prochainement », loaded once Seerr is connected — after
/// Home's first load, never in its way. Silent: a failure leaves the rail as
/// it stands.
///
/// Its own task, not a view's `.task` (cancelled when a fiche covers Home).
@MainActor
@Observable
final class UpcomingEpisodesModel {
    /// The active account's Seerr, set by the screen. `nil` ⇒ nothing asked.
    @ObservationIgnored var seerr: SeerrSession?
    /// Whether Seerr may be asked — `SeerrSession.isVisible` with the screen's
    /// Pro gate and network, wired by the screen.
    @ObservationIgnored var allowsSeerr: @MainActor () -> Bool = { false }
    /// `SeerrSession.loadSection`'s deadline — injectable for the tests.
    @ObservationIgnored var deadline: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(6)) }

    /// Read through `episodes(for:)`, which hides another account's.
    private var episodes: [BaseItemDto] = []
    @ObservationIgnored private var snapshot: SeerrSession.Snapshot?
    /// What the last pass read of Jellyfin: a new choice of series is drawn
    /// from it at once, offline and with Seerr down included.
    @ObservationIgnored private var library: (series: [BaseItemDto], resumeIds: Set<String>) = ([], [])
    @ObservationIgnored private var scope = UpcomingScope.all
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The writes to the account's copy, one behind the other.
    @ObservationIgnored private var sharing: Task<Void, Never>?
    /// How long the account's copy may take before Seerr is asked instead.
    @ObservationIgnored var accountTimeout: Duration = .seconds(2)
    /// The answers the rail is drawn from. Those of a pass under way wait for
    /// its end, even when another `load` cuts it short: an incomplete list
    /// would draw an order that moves.
    @ObservationIgnored private var drawn: [Int: UpcomingEpisodes.Answer] = [:]
    @ObservationIgnored private var hasUndrawnAnswers = false
    /// Bumped by every pass, which compares it with its own.
    @ObservationIgnored private var generation = 0

    /// The pass forced from Réglages → Debug.
    enum Refresh: Equatable { case idle, running, failed }
    private(set) var refresh = Refresh.idle
    /// Whose answers it asks for.
    @ObservationIgnored private var forced: SeerrSession.Snapshot?

    func episodes(for current: SeerrSession.Snapshot?) -> [BaseItemDto] {
        // Read FIRST, whatever the guard says: the view must observe it.
        let episodes = self.episodes
        guard let current, current == snapshot else { return [] }
        return episodes
    }

    /// The rail is switched off: forgets everything, asks nothing.
    func clear() {
        task?.cancel()
        task = nil
        generation += 1
        snapshot = nil
        library = ([], [])
        drawn = [:]
        hasUndrawnAnswers = false
        refresh = .idle
        if !episodes.isEmpty { episodes = [] }
    }

    /// Asks again what is due; what is on screen stays meanwhile.
    func load(using api: any LibraryAPI & UserPreferencesAPI, userId: String, scope: UpcomingScope) {
        let isSameScope = scope == self.scope
        if !isSameScope {
            self.scope = scope
            publish()
        }
        guard let seerr, let current = seerr.snapshot() else { return }
        // A forced pass asks for all of it already.
        if refresh == .running, isSameScope, forced == current { return }
        guard allowsSeerr() else { return }
        // A failure stands until Seerr answers: this pass may ask it nothing.
        if refresh == .running || forced != current { refresh = .idle }
        start { [self] pass in
            _ = await read(using: api, userId: userId, seerr: seerr, for: current, pass: pass)
        }
    }

    /// Réglages → Debug: every series of the scope is asked again, due or not,
    /// without the account's copy — which gets the answers as after any pass.
    /// `reconnect` first when Seerr was last seen down.
    func forceRefresh(
        using api: any LibraryAPI & UserPreferencesAPI, userId: String, scope: UpcomingScope,
        reconnect: @escaping @MainActor () async -> Void
    ) {
        guard refresh != .running, let seerr, let current = seerr.snapshot() else { return }
        self.scope = scope
        refresh = .running
        forced = current
        start { [self] pass in
            if seerr.isDown || !allowsSeerr() { await reconnect() }
            let hasAnswered = await read(using: api, userId: userId, seerr: seerr, for: current, pass: pass, isForced: true)
            guard generation == pass else { return }
            refresh = hasAnswered || !seerr.isCurrent(current) ? .idle : .failed
        }
    }

    /// The Debug row's press, both platforms; Home need not have been drawn.
    func forceRefresh(
        seerr: SeerrSession, appState: AppState, proAccess: ProFeatureAccess?, network: NetworkMonitor, scope: UpcomingScope
    ) {
        guard let userId = appState.currentUserId else { return }
        self.seerr = seerr
        allowsSeerr = { seerr.isVisible(proAllows: proAccess?.allows(.requests) ?? true, isOnline: network.isOnline) }
        forceRefresh(using: appState.apiClient, userId: userId, scope: scope) { await seerr.reload(appState: appState) }
    }

    func status(
        _ seerr: SeerrSession, proAccess: ProFeatureAccess?, rowIsOn: Bool, scope: UpcomingScope
    ) -> UpcomingRefreshStatus {
        .of(rowIsOn: rowIsOn, source: .of(seerr, proAccess: proAccess), scope: scope, refresh: refresh, answers: seerr.nextEpisodes)
    }

    /// The device's file, for a Debug page opened before any pass has read it
    /// (Seerr down at launch) — behind the same gates.
    func restoreAnswers(_ seerr: SeerrSession, proAccess: ProFeatureAccess?) {
        if UpcomingSource.of(seerr, proAccess: proAccess) == .seerr { seerr.restoreNextEpisodes() }
    }

    /// One pass at a time: the one under way is cut short.
    private func start(_ pass: @escaping @MainActor (Int) async -> Void) {
        let previous = task
        previous?.cancel()
        generation += 1
        let number = generation
        task = Task {
            // What the pass cut short had learnt is not asked again.
            await previous?.value
            await pass(number)
        }
    }

    /// Everything in flight has landed (tests).
    func settle() async {
        await task?.value
        await sharing?.value
    }

    /// `false`: Seerr left a series it was asked about without an answer, or
    /// refused them all.
    private func read(
        using api: any LibraryAPI & UserPreferencesAPI, userId: String, seerr: SeerrSession, for current: SeerrSession.Snapshot,
        pass: Int, isForced: Bool = false
    ) async -> Bool {
        // Seerr just failed to answer: nothing is asked, of Jellyfin either.
        guard !seerr.isDown, let series = try? await api.getSeriesProgress(userId: userId) else { return false }
        // The answer « Reprendre » was just drawn from (30 s cache).
        let resume = ((try? await api.getResumeItems(userId: userId, limit: 20)) ?? []).compactMap(\.seriesID)
        var asked = UpcomingEpisodes.candidates(series, scope: scope, resumeSeriesIds: Set(resume))
        if asked.count > UpcomingEpisodes.maxSeries {
            let recent = await recentlyWatchedSeries(using: api, userId: userId)
            let kept = UpcomingEpisodes.capped(asked, recentSeriesIds: resume + recent)
            logger.info("Upcoming: \(asked.count - kept.count, privacy: .public) series beyond \(kept.count, privacy: .public) are not asked")
            asked = kept
        }
        func isStale() -> Bool { Task.isCancelled || generation != pass || !seerr.isCurrent(current) || !allowsSeerr() }
        guard !isStale() else { return false }
        if snapshot != current { hasUndrawnAnswers = false }
        snapshot = current
        library = (series, Set(resume))
        // At once what is known — of an earlier launch too, however old — then
        // once more when everything is in, never card by card: the order would
        // move.
        seerr.restoreNextEpisodes()
        if !hasUndrawnAnswers { drawn = seerr.nextEpisodes }
        publish()

        func wanted() -> [Int] {
            asked.compactMap(SeerrMissing.tmdbId(of:)).filter { isForced || seerr.isNextEpisodeDue(tmdbId: $0) }
        }
        var ids = wanted()
        var hasAnswered = true
        if !ids.isEmpty {
            if !isForced {
                // Another device may have asked already.
                let copy = await api.customPreference(
                    UpcomingAccountCopy.preferenceKey, id: UpcomingAccountCopy.preferencesId,
                    client: UpcomingAccountCopy.client, userId: userId, timeout: accountTimeout)
                guard !isStale() else { return false }
                hasUndrawnAnswers = true
                seerr.rememberNextEpisodes(UpcomingAccountCopy.decode(copy))
                ids = wanted()
            }
            hasUndrawnAnswers = true
            let answers = await ask(ids, seerr: seerr)
            // Superseded or not: what was answered stands. Signed out: nothing is kept.
            guard seerr.isCurrent(current), allowsSeerr() else { return false }
            seerr.rememberNextEpisodes(answers)
            seerr.saveNextEpisodes()
            if refresh == .failed, !answers.isEmpty { refresh = .idle }
            if !answers.isEmpty { share(using: api, userId: userId, seerr: seerr, for: current) }
            hasAnswered = answers.count == Set(ids).count && (ids.isEmpty || answers.values.contains { $0.retryHours == nil })
        }
        guard !isStale() else { return false }
        hasUndrawnAnswers = false
        drawn = seerr.nextEpisodes
        publish()
        return hasAnswered
    }

    /// Writes what this device knows into the account's copy, after reading it
    /// back (another device may have written since). Refused: the device goes
    /// on with its file, and the next answers try again.
    private func share(
        using api: any UserPreferencesAPI, userId: String, seerr: SeerrSession, for current: SeerrSession.Snapshot
    ) {
        let previous = sharing
        sharing = Task {
            await previous?.value
            await api.mergeCustomPreference(
                UpcomingAccountCopy.preferenceKey, id: UpcomingAccountCopy.preferencesId,
                client: UpcomingAccountCopy.client, userId: userId
            ) { stored in
                guard seerr.isCurrent(current), allowsSeerr() else { return nil }
                let value = UpcomingAccountCopy.encode(UpcomingEpisodes.merged(
                    seerr.nextEpisodes, UpcomingAccountCopy.decode(stored), now: seerr.now()))
                return value == stored ? nil : value
            }
        }
    }

    /// Draws the chosen series Seerr has answered for. One that failed keeps
    /// its last answer, however old.
    private func publish() {
        guard let seerr, let snapshot, seerr.isCurrent(snapshot) else { return }
        let found = UpcomingEpisodes.candidates(library.series, scope: scope, resumeSeriesIds: library.resumeIds).compactMap { item in
            SeerrMissing.tmdbId(of: item).flatMap { drawn[$0]?.episode }
                .flatMap { UpcomingEpisodes.episode($0, of: item) }
        }
        if episodes != found { episodes = found }
    }

    /// A sliding window, as every per-title lookup of Seerr. A series Seerr
    /// did not answer for (unreachable, too slow) is not in the result.
    private func ask(_ tmdbIds: [Int], seerr: SeerrSession) async -> [Int: UpcomingEpisodes.Answer] {
        let deadline = self.deadline
        var outcomes: [Int: UpcomingEpisodes.Outcome] = [:]
        await withTaskGroup(of: (Int, MissingSection<UpcomingEpisodes.Outcome>?).self) { group in
            var queued = tmdbIds.dropFirst(UpcomingEpisodes.maxConcurrentLookups).makeIterator()
            func start(_ id: Int) {
                group.addTask {
                    (id, await seerr.loadSection(deadline: deadline) { client, credential in
                        do {
                            return [.next(try await client.tv(tmdbId: id, credential).nextEpisodeToAir)]
                        } catch SeerrError.notFound {
                            return [.next(nil)]
                        } catch SeerrError.http(500) {
                            return [.refused]
                        } catch is DecodingError {
                            return [.refused]
                        }
                    })
                }
            }
            tmdbIds.prefix(UpcomingEpisodes.maxConcurrentLookups).forEach(start)
            while let (id, answer) = await group.next() {
                if case .loaded(let outcome)? = answer { outcomes[id] = outcome.first }
                if !Task.isCancelled, let next = queued.next() { start(next) }
            }
        }
        let anyAnswered = outcomes.values.contains { $0 != .refused }
        return Dictionary(uniqueKeysWithValues: outcomes.map { id, outcome in
            (id, UpcomingEpisodes.answer(outcome, after: seerr.nextEpisodes[id], anyAnswered: anyAnswered, now: seerr.now()))
        })
    }

    /// Only past `maxSeries`: Jellyfin gives no usable « last watched » on a
    /// series (10.11.0: `SeriesDatePlayed` sorts by name, and its
    /// `LastPlayedDate` is not its episodes'), so the watched episodes say it.
    private func recentlyWatchedSeries(using api: any LibraryAPI, userId: String) async -> [String] {
        let watched = try? await api.getItems(
            userId: userId, includeItemTypes: [.episode], sortBy: [.datePlayed], sortOrder: [.descending],
            filters: [.isPlayed], limit: 200, enableTotalRecordCount: false, fieldSet: .card
        )
        return (watched?.items ?? []).compactMap(\.seriesID)
    }
}
