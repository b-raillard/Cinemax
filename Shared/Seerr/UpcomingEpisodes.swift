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
    /// How long an answer stands: dates move by the day, Home reloads by the
    /// minute.
    static let answerLifetime: TimeInterval = 6 * 3600

    /// One answer of Seerr, « nothing announced » included.
    struct Answer: Equatable, Codable {
        let episode: SeerrNextEpisode?
        let askedAt: Date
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
        let style = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
        guard let seriesId = series.id, let raw = next.airDate, let date = try? style.parse(raw) else { return nil }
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
/// no credential, no address.
struct UpcomingAnswers: DiskSnapshot, Equatable {
    static let currentVersion = 1
    static let page = "upcoming"

    var version = Self.currentVersion
    /// By TMDb id.
    var answers: [Int: UpcomingEpisodes.Answer]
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
    /// Bumped by every `load`: a pass compares it with its own.
    @ObservationIgnored private var generation = 0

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
        if !episodes.isEmpty { episodes = [] }
    }

    /// Asks again what is no longer fresh; what is on screen stays meanwhile.
    func load(using api: any LibraryAPI, userId: String, scope: UpcomingScope) {
        if scope != self.scope {
            self.scope = scope
            publish()
        }
        guard allowsSeerr(), let seerr, let current = seerr.snapshot() else { return }
        task?.cancel()
        generation += 1
        let pass = generation
        task = Task { await read(using: api, userId: userId, seerr: seerr, for: current, pass: pass) }
    }

    /// Everything in flight has landed (tests).
    func settle() async { await task?.value }

    private func read(
        using api: any LibraryAPI, userId: String, seerr: SeerrSession, for current: SeerrSession.Snapshot, pass: Int
    ) async {
        // Seerr just failed to answer: nothing is asked, of Jellyfin either.
        guard !seerr.isDown, let series = try? await api.getSeriesProgress(userId: userId) else { return }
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
        guard !isStale() else { return }
        snapshot = current
        library = (series, Set(resume))
        // At once what is known — of an earlier launch too, even hours old —
        // before the wait for the rest.
        seerr.restoreNextEpisodes()
        publish()

        let ids = asked.compactMap(SeerrMissing.tmdbId(of:)).filter { !seerr.hasFreshNextEpisode(tmdbId: $0) }
        guard !ids.isEmpty else { return }
        await ask(ids, seerr: seerr)
        // Superseded or not: what was answered stands. Signed out: nothing is kept.
        if seerr.isCurrent(current), allowsSeerr() { seerr.saveNextEpisodes() }
        guard !isStale() else { return }
        publish()
    }

    /// Draws the chosen series Seerr has answered for. One that failed keeps
    /// its last answer, however old.
    private func publish() {
        guard let seerr, let snapshot, seerr.isCurrent(snapshot) else { return }
        let found = UpcomingEpisodes.candidates(library.series, scope: scope, resumeSeriesIds: library.resumeIds).compactMap { item in
            SeerrMissing.tmdbId(of: item).flatMap { seerr.nextEpisodes[$0]?.episode }
                .flatMap { UpcomingEpisodes.episode($0, of: item) }
        }
        if episodes != found { episodes = found }
    }

    /// A sliding window, as every per-title lookup of Seerr.
    private func ask(_ tmdbIds: [Int], seerr: SeerrSession) async {
        let deadline = self.deadline
        await withTaskGroup(of: (Int, MissingSection<SeerrTVDetails>?).self) { group in
            var queued = tmdbIds.dropFirst(UpcomingEpisodes.maxConcurrentLookups).makeIterator()
            func start(_ id: Int) {
                group.addTask {
                    (id, await seerr.loadSection(deadline: deadline) { [try await $0.tv(tmdbId: id, $1)] })
                }
            }
            tmdbIds.prefix(UpcomingEpisodes.maxConcurrentLookups).forEach(start)
            while let (id, answer) = await group.next() {
                if case .loaded(let details)? = answer { seerr.rememberNextEpisode(details.first?.nextEpisodeToAir, tmdbId: id) }
                if !Task.isCancelled, let next = queued.next() { start(next) }
            }
        }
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
