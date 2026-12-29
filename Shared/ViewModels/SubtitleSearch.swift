import CinemaxKit
import Foundation
import JellyfinAPI
import Observation

/// The file subtitles are searched for: one version of a film or an episode.
struct SubtitleSearchTarget: Identifiable, Hashable {
    /// The film or the episode — what is read again to see the new track.
    let itemId: String
    /// The version's own id. On the server a version is a video of its own, and
    /// its media source id IS that video's id: searching and downloading with it
    /// is what puts the file beside the right version.
    let fileId: String
    let title: String
    /// Named only when there is a choice of versions.
    let versionName: String?
    /// The subtitle tracks the page knows of.
    let tracks: [MediaStream]

    var id: String { fileId }

    /// `nil` for what the server cannot search: it handles films and episodes
    /// held as one video file, and answers an empty list for anything else.
    init?(item: BaseItemDto, source: MediaSourceInfo?, versionName: String? = nil) {
        guard item.type == .movie || item.type == .episode, item.locationType != .virtual,
              let itemId = item.id, let source, let fileId = source.id,
              source.videoType == nil || source.videoType == .videoFile else { return nil }
        self.itemId = itemId
        self.fileId = fileId
        self.title = item.episodeLabel ?? item.name ?? ""
        self.versionName = versionName
        tracks = SubtitleSearchPolicy.subtitles(of: source)
    }
}

/// One language of the search, named in the app's language.
struct SubtitleSearchLanguage: Identifiable, Equatable {
    /// `LanguageKey`'s two letters.
    let id: String
    /// What the server is asked with: three letters wherever it gave them. The
    /// OpenSubtitles plugin splits its own ids on hyphens, so a regional code
    /// (`pt-br`) would find results that then never download.
    let requestCode: String
    let name: String
}

/// The decisions of the subtitle search, without a view or a server.
enum SubtitleSearchPolicy {
    /// The server's own rule: an administrator, or the right given to the
    /// account (off by default). Unknown policy ⇒ no.
    static func isAllowed(isAdministrator: Bool, policy: UserPolicy?) -> Bool {
        isAdministrator || policy?.enableSubtitleManagement == true
    }

    static func subtitles(of source: MediaSourceInfo) -> [MediaStream] {
        (source.mediaStreams ?? []).filter { $0.type == .subtitle }
    }

    /// The account's subtitle language, else the app's.
    static func defaultLanguage(account: String?, app: String) -> String {
        LanguageKey.of(account) ?? LanguageKey.of(app) ?? app
    }

    /// One entry per language: the server also lists regional variants, which
    /// share the main one's three-letter code. `needed` is always offered, so
    /// the choice stands before the server's list lands, or without it.
    static func languages(
        _ cultures: [ServerCulture], needed: [String], locale: Locale
    ) -> [SubtitleSearchLanguage] {
        var seen: Set<String> = []
        let all = cultures.map { ($0.code, $0.threeLetterCode, $0.displayName) } + needed.map { ($0, nil, $0) }
        return all.compactMap { code, threeLetters, fallback -> SubtitleSearchLanguage? in
            guard let key = LanguageKey.of(code), seen.insert(key).inserted else { return nil }
            return SubtitleSearchLanguage(
                id: key, requestCode: threeLetters ?? key, name: name(ofLanguage: key, locale: locale) ?? fallback)
        }
        .sorted { $0.name.compare($1.name, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) == .orderedAscending }
    }

    /// « Français », capitalised as in a list.
    static func name(ofLanguage key: String, locale: Locale) -> String? {
        guard let name = locale.localizedString(forLanguageCode: key), !name.isEmpty else { return nil }
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    /// The languages a file already has, in its own order; `isForcedOnly` when
    /// nothing in that language covers the whole film. `key` nil: unknown.
    static func present(_ tracks: [MediaStream]) -> [(key: String?, isForcedOnly: Bool)] {
        var order: [String?] = []
        var forcedOnly: [String?: Bool] = [:]
        for track in tracks {
            let key = LanguageKey.of(track.language)
            if forcedOnly[key] == nil { order.append(key) }
            forcedOnly[key] = (forcedOnly[key] ?? true) && track.isForced == true
        }
        return order.map { ($0, forcedOnly[$0] ?? false) }
    }

    /// Those made for this very file first, the rest as the server ranked them.
    static func ordered(_ results: [RemoteSubtitleInfo]) -> [RemoteSubtitleInfo] {
        let usable = results.filter { $0.id?.isEmpty == false }
        return usable.filter { $0.isHashMatch == true } + usable.filter { $0.isHashMatch != true }
    }

    /// Whether a subtitle file was added between two reads. Files only, by
    /// path, since a file may already have a track in that language; the server
    /// numbers every track again when one is added, so an index proves nothing.
    static func hasNewFile(before: [MediaStream], after: [MediaStream]) -> Bool {
        func files(_ tracks: [MediaStream]) -> [String: Int] {
            tracks.filter { $0.isExternal == true }
                .reduce(into: [:]) { $0[$1.path ?? "\($1.language ?? "")|\($1.title ?? "")", default: 0] += 1 }
        }
        let old = files(before)
        return files(after).contains { $0.value > old[$0.key, default: 0] }
    }
}

extension Notification.Name {
    /// A subtitle file landed on the server; `object` is the film's or the
    /// episode's id. The caches holding its tracks are already dropped.
    static let cinemaxSubtitlesAdded = Notification.Name("cinemaxSubtitlesAdded")
}

/// The search of one sheet. A press on « Chercher » is one request: nothing is
/// asked when the language changes, and nothing is retried.
@MainActor
@Observable
final class SubtitleSearchModel {
    enum Phase: Equatable {
        case idle
        case searching
        case results([RemoteSubtitleInfo])
        case failed(String)
    }

    private(set) var languages: [SubtitleSearchLanguage] = []
    private(set) var selected: String
    private(set) var phase = Phase.idle
    /// The search in progress, for the tests to await.
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?

    let target: SubtitleSearchTarget

    init(target: SubtitleSearchTarget, defaultLanguage: String, locale: Locale) {
        self.target = target
        selected = defaultLanguage
        languages = SubtitleSearchPolicy.languages([], needed: [defaultLanguage], locale: locale)
    }

    var language: SubtitleSearchLanguage? { languages.first { $0.id == selected } }

    func loadLanguages(api: any AuthAPI, locale: Locale) async {
        guard let cultures = try? await api.getCultures() else { return }
        languages = SubtitleSearchPolicy.languages(cultures, needed: [selected], locale: locale)
    }

    func select(_ id: String) {
        guard id != selected else { return }
        searchTask?.cancel()
        selected = id
        phase = .idle
    }

    func search(api: any SubtitleSearchAPI, loc: LocalizationManager) {
        guard phase != .searching, let language else { return }
        phase = .searching
        searchTask = Task { [weak self, target] in
            let outcome: Phase
            do {
                let found = try await api.searchRemoteSubtitles(itemId: target.fileId, language: language.requestCode)
                outcome = .results(SubtitleSearchPolicy.ordered(found))
            } catch {
                outcome = .failed(loc.subtitleSearchMessage(for: error))
            }
            guard !Task.isCancelled else { return }
            self?.phase = outcome
        }
    }
}

/// The downloads asked of the server. It outlives the sheet: the server answers
/// « received » at once, whatever happens next, then reads the file again in the
/// background, and only the new track says that it worked.
@MainActor
@Observable
final class SubtitleDownloadCenter {
    static let shared = SubtitleDownloadCenter()

    enum Phase: Equatable {
        case working(subtitleId: String)
        case added
        case failed(subtitleId: String, message: String)

        /// The result it is about, while there is something to say of it.
        var subtitleId: String? {
            switch self {
            case .working(let id), .failed(let id, _): id
            case .added: nil
            }
        }
    }

    /// Who asks: read again before each step, so a download never goes on, nor
    /// reports, on another account or another server.
    struct Session {
        let api: any APIClientProtocol
        let userId: String
        let isCurrent: @MainActor () -> Bool
    }

    static let checkInterval: Duration = .seconds(2)
    /// How long the track may take to appear. The server queues the reading of
    /// the file: a library scan under way makes it wait.
    static let patience: Duration = .seconds(90)

    private(set) var phases: [String: Phase] = [:]
    /// The file whose sheet is open: it shows a failure itself.
    @ObservationIgnored var fileOnScreen: String?
    @ObservationIgnored private(set) var tasks: [String: Task<Void, Never>] = [:]
    /// The wait and the clock, for the tests.
    @ObservationIgnored var pause: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    @ObservationIgnored var now: @MainActor () -> ContinuousClock.Instant = { .now }

    func isWorking(on target: SubtitleSearchTarget) -> Bool {
        if case .working = phases[target.id] { return true }
        return false
    }

    /// Forgets how the last download ended; one in progress stays.
    func clearOutcome(of target: SubtitleSearchTarget) {
        if !isWorking(on: target) { phases[target.id] = nil }
    }

    func start(
        _ subtitleId: String, for target: SubtitleSearchTarget, session: Session,
        loc: LocalizationManager, toast: ToastCenter
    ) {
        guard !isWorking(on: target) else { return }
        phases[target.id] = .working(subtitleId: subtitleId)
        tasks[target.id] = Task { [self] in
            let outcome = await download(subtitleId, for: target, session: session, loc: loc)
            tasks[target.id] = nil
            phases[target.id] = outcome
            switch outcome {
            case .added:
                session.api.invalidateUserDataCaches()
                NotificationCenter.default.post(name: .cinemaxSubtitlesAdded, object: target.itemId)
                toast.success(loc.localized("subtitles.search.added"), message: loc.localized("subtitles.search.added.message"))
            case .failed(_, let message) where fileOnScreen != target.id:
                toast.error(loc.localized("subtitles.search.failed"), message: message, duration: 8)
            default:
                break
            }
        }
    }

    /// One request to the provider, never repeated: it counts them. `nil` when
    /// the account changed meanwhile.
    private func download(
        _ subtitleId: String, for target: SubtitleSearchTarget, session: Session, loc: LocalizationManager
    ) async -> Phase? {
        func tracks() async throws -> [MediaStream]? {
            try await session.api.getMediaSources(itemId: target.itemId, userId: session.userId)
                .first { $0.id == target.fileId }.map(SubtitleSearchPolicy.subtitles)
        }
        func failed(_ message: String) -> Phase? {
            session.isCurrent() ? .failed(subtitleId: subtitleId, message: message) : nil
        }
        let notAdded = loc.localized("subtitles.search.failed.message")
        let before: [MediaStream]
        do {
            guard let known = try await tracks() else { return failed(notAdded) }
            before = known
        } catch {
            return failed(loc.subtitleSearchMessage(for: error))
        }
        guard session.isCurrent() else { return nil }
        do {
            try await session.api.downloadRemoteSubtitle(itemId: target.fileId, subtitleId: subtitleId)
        } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
            // The server goes on fetching without us: the track decides.
        } catch JellyfinError.malformedRecord {
            // An id that cannot be sent: another result may be.
            return failed(notAdded)
        } catch {
            return failed(loc.subtitleSearchMessage(for: error))
        }

        let deadline = now().advanced(by: Self.patience)
        while session.isCurrent() {
            // The time is read BEFORE the check: back from the background past
            // the deadline, the server is still asked once.
            let isLast = now() >= deadline
            if let after = try? await tracks(), session.isCurrent(),
               SubtitleSearchPolicy.hasNewFile(before: before, after: after) { return .added }
            if isLast { return failed(notAdded) }
            await pause(Self.checkInterval)
        }
        return nil
    }
}

extension LocalizationManager {
    func subtitleSearchMessage(for error: Error) -> String {
        if case JellyfinError.forbidden = error { return localized("subtitles.search.forbidden") }
        return userFacingMessage(for: error)
    }
}
