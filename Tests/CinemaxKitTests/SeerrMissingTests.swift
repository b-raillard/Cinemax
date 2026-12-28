import Foundation
import Testing
import JellyfinAPI
@testable import CinemaxKit
@testable import Cinemax

// MARK: - Fixtures

private func movie(_ id: Int, _ status: SeerrMediaStatus? = nil, requests: [SeerrRequestSummary] = []) -> SeerrTitle {
    SeerrTitle(
        kind: .movie, tmdbId: id, title: "M\(id)",
        mediaInfo: status.map { SeerrMediaInfo(status: $0, requests: requests) })
}

private func tvTitle(_ id: Int) -> SeerrTitle {
    SeerrTitle(kind: .tv, tmdbId: id, title: "T\(id)")
}

private func creditKey(_ title: SeerrTitle) -> String {
    "\(title.kind.rawValue)-\(title.tmdbId)"
}

private func show(
    seasons: [Int], info: SeerrMediaInfo? = nil
) -> SeerrTVDetails {
    SeerrTVDetails(
        tmdbId: 9, name: "S", seasons: seasons.map { SeerrSeason(seasonNumber: $0, episodeCount: 8) },
        mediaInfo: info)
}

private func owned(_ providers: [String: String], _ type: BaseItemKind = .movie) -> BaseItemDto {
    var item = BaseItemDto()
    item.type = type
    item.providerIDs = providers
    return item
}

/// A session connected as Alice on a fresh stub; the op closures under test
/// never reach the network.
@MainActor
private func connectedSession() async -> (SeerrSession, AppState) {
    let bench = await requestBench()
    return (bench.session, bench.app)
}

/// `connectedSession`, parameterised by the user's Seerr permissions and the
/// server's partial-requests switch, and handing back the stub so a test can
/// queue the answers to the POSTs it triggers.
@MainActor
private func requestBench(
    permissions: Int = 32, partialRequests: Bool = true
) async -> (session: SeerrSession, app: AppState, stub: StubSeerrTransport) {
    let url = URL(string: "http://192.168.1.20:5055")!
    let jellyfin = URL(string: "https://maison.local")!
    let api = MockAPIClient()
    api.displayPreferences["me|\(SeerrUserConfig.preferencesId)|\(SeerrUserConfig.client)"] =
        SeerrUserConfig.merged(SeerrUserConfig(isEnabled: true, url: url), into: nil)
    let keychain = MockKeychain()
    keychain.savedServers = [ServerEntry(
        id: "S1", name: "Maison", url: jellyfin, serverID: "srv",
        accessToken: "tokA", userId: "A", username: "A", lastUsedAt: Date(timeIntervalSince1970: 1_000))]
    keychain.savedActiveServerId = "S1"
    let app = AppState(apiClient: api, keychain: keychain)
    app.settingsDefaults = .isolatedForTesting()
    app.loadServersFromKeychain()
    app.serverURL = jellyfin
    app.hasServer = true
    app.isAuthenticated = true
    app.accessToken = "tokA"
    app.currentUserId = "A"
    var user = UserDto()
    user.id = "A"
    user.policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
    app.currentUser = user

    let stub = StubSeerrTransport([
        .response(status: 200, body: #"{"mediaServerType":2,"partialRequestsEnabled":\#(partialRequests)}"#),
        .response(status: 200, body: #"{"id":7,"permissions":\#(permissions),"jellyfinUserId":"A","displayName":"Alice"}"#),
    ])
    let storage = MockKeychain()
    storage.saveSeerrSessions(["S1|A": SeerrBoundSecret(value: "abc", origin: url)])
    let session = SeerrSession(storage: storage, defaults: .isolatedForTesting(), transport: stub, signInPause: {})
    session.proAllowsProvider = { true }
    session.activeAccountKeyProvider = { [app] in app.activeAccountKey }
    await session.reload(appState: app)
    return (session, app, stub)
}

/// `status`: 1 = pending (what an ordinary user's POST answers), 2 = approved
/// (what Seerr answers a user it auto-approves).
private func created(_ type: String = "movie", id: Int = 1, status: Int = 1) -> StubSeerrTransport.Reply {
    .response(status: 201, body: """
    {"id":\(id),"status":\(status),"type":"\(type)","createdAt":"2026-11-01T10:00:00Z","updatedAt":"2026-11-01T10:00:00Z",
    "requestedBy":{"id":7,"permissions":32},"media":{"tmdbId":1,"status":3}}
    """)
}

@MainActor
private func sentBody(_ stub: StubSeerrTransport, _ index: Int) -> [String: Any]? {
    stub.requests.filter { $0.httpMethod == "POST" }[safe: index]?.httpBody
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private final class CallFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    var didFire: Bool { lock.withLock { fired } }
    func fire() { lock.withLock { fired = true } }
}

// MARK: - Suite

@MainActor
@Suite("Seerr missing")
struct SeerrMissingTests {

    // MARK: loadSection

    @Test("a slow Seerr hides its section once the deadline passes")
    func slowSeerrSkeletonExpires() async {
        let (session, _) = await connectedSession()
        let started = TestLatch()
        let gate = TestLatch()

        let load = Task {
            await session.loadSection(deadline: { await gate.wait() }) { _, _ -> [Int] in
                started.open()
                // Never served: parked until the race cancels it.
                let parked = TestLatch()
                await withTaskCancellationHandler { await parked.wait() } onCancel: { parked.open() }
                try Task.checkCancellation()
                return [1]
            }
        }
        await started.wait()
        gate.open()

        #expect(await load.value == .hidden)
    }

    @Test("an answer lands as loaded, before the deadline")
    func answerWinsTheRace() async {
        let (session, _) = await connectedSession()
        let never = TestLatch()

        let section = await session.loadSection(deadline: {
            await withTaskCancellationHandler { await never.wait() } onCancel: { never.open() }
        }) { _, _ -> [Int] in [1, 2] }

        #expect(section == .loaded([1, 2]))
    }

    @Test("an account switch during the call yields nil, not hidden")
    func staleSectionIsNil() async {
        let (session, app) = await connectedSession()
        let never = TestLatch()

        let section = await session.loadSection(deadline: {
            await withTaskCancellationHandler { await never.wait() } onCancel: { never.open() }
        }) { [app] _, _ -> [Int] in
            await MainActor.run { app.currentUserId = "B" }
            return [1]
        }

        #expect(section == nil)
    }

    @Test("an error hides the section")
    func errorIsHidden() async {
        let (session, _) = await connectedSession()
        let never = TestLatch()

        let section = await session.loadSection(deadline: {
            await withTaskCancellationHandler { await never.wait() } onCancel: { never.open() }
        }) { _, _ -> [Int] in throw SeerrError.unreachable }

        #expect(section == .hidden)
    }

    @Test("no account means nil and no call")
    func noAccountIsNil() async {
        let session = SeerrSession(
            storage: MockKeychain(), defaults: .isolatedForTesting(),
            transport: StubSeerrTransport(), signInPause: {})
        let called = CallFlag()

        let section = await session.loadSection { _, _ -> [Int] in called.fire(); return [] }

        #expect(section == nil)
        #expect(!called.didFire)
    }

    @Test("a deadline bounds an op that ignores cancellation", .timeLimit(.minutes(1)))
    func deadlineBoundsAnOpThatIgnoresCancellation() async {
        let (session, _) = await connectedSession()
        let started = TestLatch()
        let release = TestLatch()
        let returned = CallFlag()

        let load = Task {
            await session.loadSection(deadline: {}) { _, _ -> [Int] in
                started.open()
                await release.wait()
                returned.fire()
                return [1]
            }
        }
        await started.wait()

        #expect(await load.value == .hidden)
        #expect(!returned.didFire)
        release.open()
    }

    // MARK: Missing titles

    @Test("Jellyfin wins by TMDb id")
    func jellyfinWinsByTmdbId() {
        let result = SeerrMissing.titles([movie(1), movie(2)], owned: [SeerrOwnedKey(kind: .movie, tmdbId: 1)])
        #expect(result.map(\.title.tmdbId) == [2])
    }

    @Test("available, partially available and blocklisted titles are dropped")
    func availableAndBlocklistedDropped() {
        let result = SeerrMissing.titles(
            [movie(1, .partiallyAvailable), movie(2, .available), movie(3, .blocklisted), movie(4, .pending)],
            owned: [])
        #expect(result.map(\.title.tmdbId) == [4])
    }

    @Test("a deleted title stays missing and can be requested again")
    func deletedStaysMissing() {
        let result = SeerrMissing.titles([movie(1, .deleted)], owned: [])
        #expect(result.map(\.badge) == [.request])
    }

    @Test("duplicates collapse and Seerr's order is kept")
    func duplicatesCollapse() {
        let result = SeerrMissing.titles([movie(3), movie(1), movie(3)], owned: [])
        #expect(result.map(\.title.tmdbId) == [3, 1])
    }

    @Test("the owned ids read a lowercase provider key and skip non-numbers")
    func ownedIdsReadLowercaseKey() {
        let ids = SeerrMissing.ownedTmdbIds([
            owned(["tmdb": "10"]), owned(["Tmdb": "11"], .series), owned(["TMDB": "12"]),
            owned(["Tmdb": "tt1"]), owned(["Imdb": "13"]), owned(["Tmdb": "14"], .episode), BaseItemDto(),
        ])
        #expect(ids == [.init(kind: .movie, tmdbId: 10), .init(kind: .tv, tmdbId: 11), .init(kind: .movie, tmdbId: 12)])
    }

    @Test("the TMDb collection id: `TmdbCollection` on a film or a BoxSet, Jellyfin's `Tmdb` on a BoxSet only")
    func tmdbCollectionId() {
        #expect(SeerrMissing.tmdbCollectionId(of: owned(["TmdbCollection": "1241", "Tmdb": "671"])) == 1241)
        #expect(SeerrMissing.tmdbCollectionId(of: owned(["tmdbcollection": "1241"])) == 1241)
        // A film's `Tmdb` is the FILM's id, never its saga's.
        #expect(SeerrMissing.tmdbCollectionId(of: owned(["Tmdb": "671"])) == nil)
        #expect(SeerrMissing.tmdbCollectionId(of: owned(["Tmdb": "1241"], .boxSet)) == 1241)
        #expect(SeerrMissing.tmdbCollectionId(of: owned(["Tmdb": "9", "TmdbCollection": "1241"], .boxSet)) == 1241)
        #expect(SeerrMissing.tmdbCollectionId(of: owned(["TmdbCollection": "x"], .boxSet)) == nil)
        #expect(SeerrMissing.tmdbCollectionId(of: owned(["Tmdb": "1241"], .series)) == nil)
    }

    // MARK: Badges

    @Test("badge: no info, unknown or no request asks for the title")
    func requestBadge() {
        #expect(SeerrMissing.badge(nil) == .request)
        #expect(SeerrMissing.badge(SeerrMediaInfo(status: .unknown)) == .request)
        #expect(SeerrMissing.badge(SeerrMediaInfo(status: .deleted)) == .request)
    }

    @Test("badge: the latest request decides")
    func latestRequestDecides() {
        func info(_ requests: [SeerrRequestSummary]) -> SeerrMediaInfo {
            SeerrMediaInfo(status: .pending, requests: requests)
        }
        #expect(SeerrMissing.badge(info([.init(id: 1, status: .pending)])) == .pending)
        #expect(SeerrMissing.badge(info([.init(id: 1, status: .approved)])) == .processing)
        #expect(SeerrMissing.badge(info([.init(id: 1, status: .completed)])) == .processing)
        #expect(SeerrMissing.badge(info([.init(id: 5, status: .declined), .init(id: 2, status: .pending)])) == .declined)
        #expect(SeerrMissing.badge(info([.init(id: 2, status: .declined), .init(id: 5, status: .pending)])) == .pending)
        #expect(SeerrMissing.badge(SeerrMediaInfo(status: .processing)) == .processing)
        #expect(SeerrMissing.badge(SeerrMediaInfo(status: .pending)) == .pending)
    }

    @Test("a declined request shows the declined badge")
    func declinedBadge() {
        let info = SeerrMediaInfo(status: .unknown, requests: [.init(id: 1, status: .declined)])
        #expect(SeerrMissing.badge(info) == .declined)
    }

    // MARK: Seasons

    @Test("a pending season comes from the request, not from mediaInfo.seasons")
    func pendingSeasonFromRequestNotMediaSeasons() {
        let info = SeerrMediaInfo(status: .pending, seasons: [], requests: [.init(id: 1, status: .pending, seasons: [1])])
        let result = SeerrMissing.seasons(show(seasons: [1, 2], info: info), ownedSeasonNumbers: [], includeSpecials: false)
        #expect(result.map(\.seasonNumber) == [1, 2])
        #expect(result.map(\.badge) == [.pending, .request])
        #expect(result.first?.id == "tv-9-s1")
    }

    @Test("a missing season carries its own poster, else the series' one, nil when neither exists")
    func seasonPoster() {
        let seasons = [
            SeerrSeason(seasonNumber: 1, episodeCount: 8, posterPath: "/s1.jpg"),
            SeerrSeason(seasonNumber: 2, episodeCount: 8),
        ]
        let withSeries = SeerrTVDetails(tmdbId: 9, name: "S", seasons: seasons, mediaInfo: nil, posterPath: "/show.jpg")
        #expect(SeerrMissing.seasons(withSeries, ownedSeasonNumbers: [], includeSpecials: false)
            .map(\.posterPath) == ["/s1.jpg", "/show.jpg"])
        let bare = SeerrTVDetails(tmdbId: 9, name: "S", seasons: seasons, mediaInfo: nil)
        #expect(SeerrMissing.seasons(bare, ownedSeasonNumbers: [], includeSpecials: false).map(\.posterPath) == ["/s1.jpg", nil])
    }

    @Test("specials only when enabled")
    func specialsOnlyWhenEnabled() {
        let tv = show(seasons: [0, 1])
        #expect(SeerrMissing.seasons(tv, ownedSeasonNumbers: [], includeSpecials: false).map(\.seasonNumber) == [1])
        #expect(SeerrMissing.seasons(tv, ownedSeasonNumbers: [], includeSpecials: true).map(\.seasonNumber) == [0, 1])
    }

    @Test("owned and available seasons are dropped, a processing one is badged")
    func ownedAndAvailableSeasonsDropped() {
        let info = SeerrMediaInfo(status: .partiallyAvailable, seasons: [
            .init(seasonNumber: 2, status: .available), .init(seasonNumber: 3, status: .partiallyAvailable),
            .init(seasonNumber: 4, status: .processing),
        ])
        let result = SeerrMissing.seasons(
            show(seasons: [1, 2, 3, 4, 5], info: info), ownedSeasonNumbers: [1], includeSpecials: false)
        #expect(result.map(\.seasonNumber) == [4, 5])
        #expect(result.map(\.badge) == [.processing, .request])
    }

    @Test("a deleted season can be requested again, past its completed request")
    func deletedSeasonIsRequestable() {
        let done = SeerrRequestSummary(id: 1, status: .completed, seasons: [3])
        let deleted = SeerrMediaInfo(status: .partiallyAvailable, seasons: [.init(seasonNumber: 3, status: .deleted)], requests: [done])
        #expect(SeerrMissing.seasons(show(seasons: [3], info: deleted), ownedSeasonNumbers: [], includeSpecials: false)
            .map(\.badge) == [.request])
        let again = SeerrMediaInfo(
            status: .partiallyAvailable, seasons: [.init(seasonNumber: 3, status: .deleted)],
            requests: [done, .init(id: 2, status: .pending, seasons: [3])])
        #expect(SeerrMissing.seasons(show(seasons: [3], info: again), ownedSeasonNumbers: [], includeSpecials: false)
            .map(\.badge) == [.pending])
        let older = SeerrMediaInfo(
            status: .partiallyAvailable, seasons: [.init(seasonNumber: 3, status: .deleted)],
            requests: [.init(id: 1, status: .declined, seasons: [3]), .init(id: 2, status: .completed, seasons: [3])])
        #expect(SeerrMissing.seasons(show(seasons: [3], info: older), ownedSeasonNumbers: [], includeSpecials: false)
            .map(\.badge) == [.request])
    }

    @Test("a failed season request reads as processing")
    func failedSeasonRequestIsProcessing() {
        let info = SeerrMediaInfo(status: .pending, requests: [.init(id: 1, status: .failed, seasons: [1])])
        #expect(SeerrMissing.seasons(show(seasons: [1], info: info), ownedSeasonNumbers: [], includeSpecials: false)
            .map(\.badge) == [.processing])
    }

    @Test("ownership is per kind")
    func ownershipIsPerKind() {
        let series = SeerrTitle(kind: .tv, tmdbId: 42, title: "T")
        let result = SeerrMissing.titles([series, movie(42)], owned: [SeerrOwnedKey(kind: .movie, tmdbId: 42)])
        #expect(result.map(\.id) == ["tv-42"])
    }

    // MARK: Actor page

    @Test("an actor's credits: the cast only, in Seerr's order")
    func actorUsesCastOnly() {
        let credits = SeerrCombinedCredits(cast: [movie(3), tvTitle(5), movie(1)], crew: [movie(7), tvTitle(8)])
        let titles = SeerrMissing.creditTitles(credits, person: SeerrPerson(knownForDepartment: "Acting"))
        #expect(titles.map(creditKey) == ["movie-3", "tv-5", "movie-1"])
    }

    @Test("a director's crew credits follow the cast; a title credited twice is listed once")
    func directorAddsCrew() {
        let credits = SeerrCombinedCredits(
            cast: [movie(3)], crew: [movie(7), movie(3), tvTitle(3), movie(7), tvTitle(9)])
        let titles = SeerrMissing.creditTitles(credits, person: SeerrPerson(knownForDepartment: "Directing"))
        // TV 3 is not film 3: the ids overlap across kinds.
        #expect(titles.map(creditKey) == ["movie-3", "movie-7", "tv-3", "tv-9"])
    }

    @Test("an unknown or empty department: the cast only (fail closed)")
    func unknownDepartmentIsCastOnly() {
        let credits = SeerrCombinedCredits(cast: [movie(3)], crew: [movie(7)])
        #expect(SeerrMissing.creditTitles(credits, person: SeerrPerson()).map(creditKey) == ["movie-3"])
        #expect(SeerrMissing.creditTitles(credits, person: SeerrPerson(knownForDepartment: "")).map(creditKey)
            == ["movie-3"])
    }

    @Test("the person's owned titles are dropped, per kind; what Seerr has available too")
    func ownedDropped() {
        let credits = SeerrCombinedCredits(
            cast: [movie(3), tvTitle(3), tvTitle(5), movie(8, .available), movie(9, .pending)], crew: [])
        let ownedIds = SeerrMissing.ownedTmdbIds([owned(["Tmdb": "3"]), owned(["Tmdb": "5"], .series)])
        let missing = SeerrMissing.titles(
            SeerrMissing.creditTitles(credits, person: SeerrPerson(knownForDepartment: "Acting")), owned: ownedIds)
        #expect(missing.map(\.id) == ["tv-3", "movie-9"])
        #expect(missing.map(\.badge) == [.request, .pending])
    }

    @Test("a deleted title with old completed requests is requestable")
    func deletedWithOldRequestsIsRequestable() {
        let info = SeerrMediaInfo(status: .deleted, requests: [.init(id: 1, status: .completed, seasons: [])])
        #expect(SeerrMissing.badge(info) == .request)
    }

    // MARK: Poster

    @Test("the poster URL keeps the sub-path of a hosted Seerr")
    func posterURLKeepsSubPath() {
        let base = URL(string: "https://h/seerr")!
        #expect(SeerrImages.posterURL(path: "/x.jpg", seerrBase: base, cacheImages: true)?.absoluteString
                == "https://h/seerr/imageproxy/tmdb/t/p/w300/x.jpg")
        #expect(SeerrImages.posterURL(path: "/x.jpg", seerrBase: base, cacheImages: false)?.absoluteString
                == "https://image.tmdb.org/t/p/w300/x.jpg")
        #expect(SeerrImages.posterURL(path: nil, seerrBase: base, cacheImages: true) == nil)
    }

    /// A missing-title card without a poster URL draws the bare outline.
    @Test("a session with no Seerr client gives a card no poster")
    func noClientNoPoster() {
        let session = SeerrSession(
            storage: MockKeychain(), defaults: .isolatedForTesting(),
            transport: StubSeerrTransport([]), signInPause: {})
        #expect(session.posterURL("/x.jpg") == nil)
    }
}

// MARK: - Request flow

@MainActor
@Suite("Seerr request flow")
struct SeerrRequestFlowTests {
    private let loc = LocalizationManager()
    private let series = SeerrTitle(kind: .tv, tmdbId: 90228, title: "Série")

    @Test("without partial requests every missing season is sent, whatever the selection")
    func nonPartialSendsAllMissingSeasons() async {
        let bench = await requestBench(partialRequests: false)
        bench.stub.enqueue(created("tv"))
        let presenter = SeerrRequestPresenter()
        let toasts = ToastCenter()
        await presenter.submit(
            .series(series, seasons: [2, 3, 4], preselected: [4]), selection: [4],
            session: bench.session, loc: loc, toasts: toasts)
        #expect(sentBody(bench.stub, 0)?["seasons"] as? [Int] == [2, 3, 4])
        #expect(presenter.badge(for: "tv-90228", default: .request) == .pending)
        #expect(presenter.badge(for: "tv-90228-s3", default: .request) == .pending)
    }

    @Test("with partial requests only the selection is sent, in order")
    func partialSendsTheSelection() async {
        let bench = await requestBench(permissions: 128)
        bench.stub.enqueue(created("tv", status: 2))
        let presenter = SeerrRequestPresenter()
        await presenter.submit(
            .series(series, seasons: [2, 3, 4], preselected: []), selection: [4, 2],
            session: bench.session, loc: loc, toasts: ToastCenter())
        #expect(sentBody(bench.stub, 0)?["seasons"] as? [Int] == [2, 4])
        #expect(presenter.badge(for: "tv-90228-s2", default: .request) == .processing)
        #expect(presenter.badge(for: "tv-90228-s3", default: .request) == .request)
        #expect(presenter.badge(for: "tv-90228", default: .request) == .processing)
    }

    @Test("a duplicate flips the card to pending and says so")
    func duplicateFlipsToPending() async {
        let bench = await requestBench()
        bench.stub.enqueue(.response(status: 409, body: #"{"message":"Request for this media already exists."}"#))
        let presenter = SeerrRequestPresenter()
        let toasts = ToastCenter()
        await presenter.submit(
            .movie(SeerrTitle(kind: .movie, tmdbId: 5, title: "Film")), selection: [],
            session: bench.session, loc: loc, toasts: toasts)
        #expect(presenter.badge(for: "movie-5", default: .request) == .pending)
        #expect(toasts.current?.title == loc.localized("seerr.request.duplicate"))
    }

    @Test("a refusal leaves the card alone and explains the fix")
    func forbiddenShowsRefusal() async {
        let bench = await requestBench()
        bench.stub.enqueue(.response(status: 403, body: #"{"message":"You do not have permission"}"#))
        bench.stub.enqueue(.response(status: 200, body: #"{"id":7,"permissions":32,"jellyfinUserId":"A"}"#))
        let presenter = SeerrRequestPresenter()
        let toasts = ToastCenter()
        await presenter.submit(
            .movie(SeerrTitle(kind: .movie, tmdbId: 5, title: "Film")), selection: [],
            session: bench.session, loc: loc, toasts: toasts)
        #expect(presenter.badge(for: "movie-5", default: .request) == .request)
        #expect(toasts.current?.title == loc.localized("seerr.request.forbidden.title"))
        #expect(toasts.current?.message == loc.localized("seerr.request.forbidden.fix"))
        // A browse-surface toast never names Seerr, in any language.
        for language in ["fr", "en", "de"] {
            let fix = Bundle.localizedBundle(for: language)
                .localizedString(forKey: "seerr.request.forbidden.fix", value: nil, table: nil)
            #expect(fix != "seerr.request.forbidden.fix", "\(language)")
            #expect(!fix.contains("Seerr"), "\(language): \(fix)")
        }
    }

    @Test("Seerr not answering is said as such, naming Seerr, and the card stays requestable")
    func unreachableSaysTheServiceIsDown() async {
        let bench = await requestBench()
        bench.stub.enqueue(.failure(URLError(.cannotConnectToHost)))
        let presenter = SeerrRequestPresenter()
        let toasts = ToastCenter()
        await presenter.submit(
            .movie(SeerrTitle(kind: .movie, tmdbId: 5, title: "Film")), selection: [],
            session: bench.session, loc: loc, toasts: toasts)
        #expect(presenter.badge(for: "movie-5", default: .request) == .request)
        #expect(toasts.current?.title == loc.localized("seerr.request.failed"))
        #expect(toasts.current?.message == loc.localized("seerr.request.unreachable"))
        #expect(toasts.current?.message != loc.localized("error.generic"))
        for language in ["fr", "en", "de"] {
            let text = Bundle.localizedBundle(for: language)
                .localizedString(forKey: "seerr.request.unreachable", value: nil, table: nil)
            #expect(text != "seerr.request.unreachable", "\(language)")
            #expect(text.contains("Seerr"), "\(language): \(text)")
        }
    }

    @Test("after a request, the badge reads the status Seerr answered, not the permissions")
    func badgeFollowsTheCreatedStatus() async {
        // The permissions say « an admin approves »; Seerr approved at once.
        let bench = await requestBench(permissions: 32)
        bench.stub.enqueue(created(status: 2))
        let presenter = SeerrRequestPresenter()
        await presenter.submit(
            .movie(SeerrTitle(kind: .movie, tmdbId: 5, title: "Film")), selection: [],
            session: bench.session, loc: loc, toasts: ToastCenter())
        #expect(presenter.badge(for: "movie-5", default: .request) == .processing)

        // The permissions say « auto-approved »; Seerr kept it pending.
        let auto = await requestBench(permissions: 128)
        auto.stub.enqueue(created("tv", status: 1))
        let autoPresenter = SeerrRequestPresenter()
        await autoPresenter.submit(
            .series(series, seasons: [2, 3], preselected: []), selection: [2, 3],
            session: auto.session, loc: loc, toasts: ToastCenter())
        #expect(autoPresenter.badge(for: "tv-90228", default: .request) == .pending)
        #expect(autoPresenter.badge(for: "tv-90228-s3", default: .request) == .pending)
    }

    @Test("a withdrawn request gives its card and seasons back to what the section says")
    func withdrawnRequestForgetsItsBadges() async {
        let bench = await requestBench(permissions: 32)
        bench.stub.enqueue(created("tv", status: 1))
        let presenter = SeerrRequestPresenter()
        await presenter.submit(
            .series(series, seasons: [2, 3], preselected: []), selection: [2, 3],
            session: bench.session, loc: loc, toasts: ToastCenter())
        #expect(presenter.badge(for: "tv-90228-s2", default: .request) == .pending)

        let asker = SeerrUser(id: SeerrUserID(rawValue: 7), permissions: .request, jellyfinUserId: "A", displayName: "Alice")
        presenter.forget(SeerrRequest(
            id: 1, status: .pending, kind: .tv, seasons: [2, 3], createdAt: .distantPast, updatedAt: .distantPast,
            requestedBy: asker, media: SeerrRequestMedia(tmdbId: 90228, status: .pending)))

        #expect(presenter.badge(for: "tv-90228", default: .request) == .request)
        #expect(presenter.badge(for: "tv-90228-s2", default: .request) == .request)
        #expect(presenter.badge(for: "tv-90228-s3", default: .declined) == .declined)
        #expect(presenter.requestableSeasons([
            SeerrMissingSeason(seriesTmdbId: 90228, seasonNumber: 2, badge: .request),
        ]) == [2])
    }

    @Test("a 202 is a failure: nothing was available to request")
    func noSeasonsIsAFailure() async {
        let bench = await requestBench()
        bench.stub.enqueue(.response(status: 202, body: #"{"message":"No seasons available to request"}"#))
        let presenter = SeerrRequestPresenter()
        let toasts = ToastCenter()
        await presenter.submit(
            .series(series, seasons: [1], preselected: []), selection: [1],
            session: bench.session, loc: loc, toasts: toasts)
        #expect(presenter.badge(for: "tv-90228", default: .request) == .request)
        #expect(toasts.current?.title == loc.localized("seerr.request.noSeasons"))
    }

    @Test("several films: one request each, the failure counted in the same toast")
    func filmsPartialFailure() async {
        let bench = await requestBench()
        bench.stub.enqueue(created())
        bench.stub.enqueue(.response(status: 500, body: ""))
        bench.stub.enqueue(created())
        let presenter = SeerrRequestPresenter()
        let toasts = ToastCenter()
        let films = (1...3).map { SeerrTitle(kind: .movie, tmdbId: $0, title: "F\($0)") }
        await presenter.submit(.films(films), selection: [1, 2, 3], session: bench.session, loc: loc, toasts: toasts)
        #expect(bench.stub.requests.filter { $0.httpMethod == "POST" }.count == 3)
        #expect(presenter.badge(for: "movie-1", default: .request) == .pending)
        #expect(presenter.badge(for: "movie-2", default: .request) == .request)
        #expect(presenter.badge(for: "movie-3", default: .request) == .pending)
        #expect(toasts.current?.title == loc.counted("seerr.request.sentFilms", 2))
        #expect(toasts.current?.message == loc.counted("seerr.request.refusedCount", 1))
    }

    @Test("the line under the button depends on who approves")
    func autoApproveLine() {
        let auto = "seerr.request.next.auto"
        let manual = "seerr.request.next.approval"
        #expect(SeerrRequestPresenter.nextStepKey(permissions: SeerrPermissions(rawValue: 2), kind: .movie) == auto)
        #expect(SeerrRequestPresenter.nextStepKey(permissions: SeerrPermissions(rawValue: 128), kind: .tv) == auto)
        #expect(SeerrRequestPresenter.nextStepKey(permissions: SeerrPermissions(rawValue: 256), kind: .movie) == auto)
        #expect(SeerrRequestPresenter.nextStepKey(permissions: SeerrPermissions(rawValue: 256), kind: .tv) == manual)
        #expect(SeerrRequestPresenter.nextStepKey(permissions: SeerrPermissions(rawValue: 32), kind: .movie) == manual)
    }

    @Test("the confirmation reads a season, a range, or a count")
    func seasonLabels() {
        func label(_ s: Set<Int>) -> String {
            SeerrRequestPresenter.seasonsActionTitle(Array(s).sorted(), loc: loc)
        }
        #expect(label([4]) == loc.localized("seerr.request.action.season", 4))
        #expect(label([4, 5, 6]) == loc.localized("seerr.request.action.seasonRange", 4, 6))
        #expect(label([1, 3]) == loc.counted("seerr.request.action.seasons", 2))
    }

    @Test("the confirmation reads « Épisodes spéciaux » for season 0 alone, a count for a run from 0")
    func specialsLabels() {
        func label(_ s: [Int]) -> String { SeerrRequestPresenter.seasonsActionTitle(s, loc: loc) }
        #expect(label([0]) == loc.localized("seerr.request.action.specials"))
        #expect(label([0]) != loc.localized("seerr.request.action.season", 0))
        // « Demander les saisons 0 à 2 » would name a season 0 nobody calls that.
        #expect(label([0, 1, 2]) == loc.counted("seerr.request.action.seasons", 3))
        #expect(label([0, 2]) == loc.counted("seerr.request.action.seasons", 2))
    }

    @Test("without partial requests the label names what is sent")
    func nonPartialLabelMatchesPayload() async {
        let bench = await requestBench(partialRequests: false)
        bench.stub.enqueue(created("tv"))
        let draft = SeerrRequestDraft.series(series, seasons: [2, 3, 4], preselected: [4])
        let effective = SeerrRequestPresenter.effectiveSelection(draft, draft.defaultSelection(partial: false), partial: false)
        #expect(effective == [2, 3, 4])
        #expect(draft.defaultSelection(partial: true) == [4])
        // Even a stray selection of one season labels the whole.
        #expect(SeerrRequestPresenter.effectiveSelection(draft, [4], partial: false) == [2, 3, 4])
        #expect(SeerrRequestPresenter.actionTitle(for: draft, selection: effective, loc: loc)
                != SeerrRequestPresenter.actionTitle(for: draft, selection: [4], loc: loc))
        await SeerrRequestPresenter().submit(
            draft, selection: effective, session: bench.session, loc: loc, toasts: ToastCenter())
        #expect(sentBody(bench.stub, 0)?["seasons"] as? [Int] == [2, 3, 4])
    }

    @Test("films stop going out once the account changed")
    func filmsStopOnAccountSwitch() async {
        let bench = await requestBench()
        let box = KeyBox("S1|A")
        bench.session.activeAccountKeyProvider = { box.value }
        bench.stub.enqueue(created())
        bench.stub.enqueue(created())
        bench.stub.onSend = { box.value = "S1|B" }
        let presenter = SeerrRequestPresenter()
        let toasts = ToastCenter()
        let films = (1...3).map { SeerrTitle(kind: .movie, tmdbId: $0, title: "F\($0)") }
        await presenter.submit(.films(films), selection: [1, 2, 3], session: bench.session, loc: loc, toasts: toasts)
        #expect(bench.stub.requests.filter { $0.httpMethod == "POST" }.count == 1)
        #expect(presenter.badge(for: "movie-1", default: .request) == .request)
        #expect(toasts.current == nil)
    }

    @Test("an account change forgets the overrides and any open draft")
    func resetClearsOverrides() async {
        let bench = await requestBench()
        bench.stub.enqueue(created())
        let presenter = SeerrRequestPresenter()
        let film = SeerrTitle(kind: .movie, tmdbId: 5, title: "Film")
        presenter.present(.movie(film))
        await presenter.submit(.movie(film), selection: [], session: bench.session, loc: loc, toasts: ToastCenter())
        #expect(presenter.badge(for: "movie-5", default: .request) == .pending)
        presenter.present(.movie(film))
        presenter.reset()
        #expect(presenter.badge(for: "movie-5", default: .request) == .request)
        #expect(presenter.draft == nil)
    }
}

private final class KeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var key: String
    init(_ key: String) { self.key = key }
    var value: String {
        get { lock.withLock { key } }
        set { lock.withLock { key = newValue } }
    }
}

// MARK: - Actor page (« Pas encore dans ta bibliothèque »)

/// `/person/{id}/combined_credits` as Seerr answers it: cast and crew entries
/// carrying their `mediaType`, in Seerr's order.
private func creditsBody(cast: [(kind: String, id: Int)], crew: [(kind: String, id: Int)] = []) -> String {
    func list(_ entries: [(kind: String, id: Int)]) -> String {
        entries.map { #"{"mediaType":"\#($0.kind)","id":\#($0.id),"title":"Titre \#($0.id)","name":"Titre \#($0.id)"}"# }
            .joined(separator: ",")
    }
    return #"{"cast":[\#(list(cast))],"crew":[\#(list(crew))]}"#
}

/// Answers Seerr for an actor page: the session's reload (`/settings/public`,
/// `/auth/me`), then `/person/{id}` (`department`) and
/// `/person/{id}/combined_credits` from `credits` — held by that id's gate
/// when one is given. An id missing from `credits` fails its credits call.
private final class PersonSeerrTransport: SeerrTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    private let department: String
    private let credits: [Int: String]
    private let gates: [Int: TestLatch]
    /// Opens when the first credits request reaches the transport.
    let creditsArrived = TestLatch()

    init(department: String = "Acting", credits: [Int: String], gates: [Int: TestLatch] = [:]) {
        self.department = department
        self.credits = credits
        self.gates = gates
    }

    /// Every `/person/…` request, the credits included.
    var personRequestCount: Int {
        lock.withLock { sent }.filter { $0.url?.path.contains("/person/") == true }.count
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { sent.append(request) }
        let path = request.url?.path.replacingOccurrences(of: "/api/v1", with: "") ?? ""
        let body: String
        switch path {
        case "/settings/public":
            body = #"{"mediaServerType":2,"partialRequestsEnabled":true,"enableSpecialEpisodes":false}"#
        case "/auth/me":
            body = #"{"id":7,"permissions":32,"jellyfinUserId":"A","displayName":"Alice"}"#
        case let path where path.hasSuffix("/combined_credits"):
            let id = Int(path.dropFirst("/person/".count).dropLast("/combined_credits".count))
            creditsArrived.open()
            if let id, let gate = gates[id] { await gate.wait() }
            guard let id, let reply = credits[id] else { throw StubSeerrTransport.Exhausted() }
            body = reply
        case let path where path.hasPrefix("/person/"):
            body = #"{"id":1,"knownForDepartment":"\#(department)"}"#
        default:
            throw StubSeerrTransport.Exhausted()
        }
        let url = request.url ?? URL(string: "http://192.168.1.20:5055")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        return (Data(body.utf8), response)
    }
}

/// The section's titles as `kind-tmdbId`, `nil` unless loaded.
private func personEntries(_ section: MissingSection<SeerrMissingTitle>) -> [String]? {
    guard case .loaded(let missing) = section else { return nil }
    return missing.map(\.id)
}

@MainActor
@Suite("Person — missing titles")
struct PersonDetailSeerrModelTests {
    /// Jellyfin owns film 3 and series 5 of person 31.
    private let ownedIds: Set<SeerrOwnedKey> = [.init(kind: .movie, tmdbId: 3), .init(kind: .tv, tmdbId: 5)]

    private func makeModel(
        _ session: SeerrSession, allowed: Bool = true,
        deadline: @escaping @Sendable () async throws -> Void = neverExpires
    ) -> PersonDetailSeerrModel {
        let model = PersonDetailSeerrModel()
        model.seerr = session
        model.allowsSeerr = { allowed }
        model.deadline = deadline
        return model
    }

    @Test("the rest of the person's credits, minus what the library owns, per kind")
    func missingCreditsAfterOwned() async {
        let transport = PersonSeerrTransport(credits: [31: creditsBody(
            cast: [("movie", 3), ("tv", 3), ("movie", 4), ("tv", 5), ("movie", 4)], crew: [("movie", 6)])])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session)

        model.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        await model.task?.value

        // Film 3 and series 5 are owned; series 3 shares the film's number
        // and stays missing; an actor's crew credit is not listed.
        #expect(personEntries(model.section) == ["tv-3", "movie-4"])
        #expect(model.section(for: session.snapshot()) == model.section)
        #expect(model.section(for: SeerrSession.Snapshot(accountKey: "S1|B", generation: 99)) == .hidden)
    }

    @Test("a person primarily crew: the crew credits follow the cast")
    func crewPersonListsCrew() async {
        let transport = PersonSeerrTransport(
            department: "Directing", credits: [31: creditsBody(cast: [("movie", 4)], crew: [("movie", 6), ("tv", 7)])])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session)

        model.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        await model.task?.value

        #expect(personEntries(model.section) == ["movie-4", "movie-6", "tv-7"])
    }

    @Test("the filmography: 200 titles with their TMDb ids while the section may show, the page's 60 lean otherwise")
    func filmographyOwnedSetIsWhole() async throws {
        let api = MockAPIClient()
        let allowed = PersonDetailSeerrModel()
        allowed.allowsSeerr = { true }
        let refused = PersonDetailSeerrModel()

        let shown = try await allowed.filmography(personId: "p", userId: "A", using: api)
        let hidden = try await refused.filmography(personId: "p", userId: "A", using: api)

        // Newest first: a 60 cap would offer a prolific person's older owned titles.
        #expect(api.personItemsLimits == [PersonDetailSeerrModel.ownedSetLimit, PersonDetailSeerrModel.pageLimit])
        #expect(api.personItemsLimits == [200, 60])
        #expect(api.personItemsProviderIdFlags == [true, false])
        #expect(shown.withProviderIds && !hidden.withProviderIds)
    }

    @Test("no TMDb id on the person: no Seerr call, nothing shown")
    func noTmdbIdNoCall() async {
        let transport = PersonSeerrTransport(credits: [31: creditsBody(cast: [("movie", 4)])])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session)

        model.load(tmdbId: nil, owned: ownedIds, fetchedProviderIds: true)
        await model.task?.value

        #expect(model.section == .hidden)
        #expect(transport.personRequestCount == 0)
    }

    @Test("not allowed, or the filmography fetched without its TMDb ids: no Seerr call")
    func notAllowedNoCall() async {
        let transport = PersonSeerrTransport(credits: [31: creditsBody(cast: [("movie", 4)])])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)

        let refused = makeModel(session, allowed: false)
        refused.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        await refused.task?.value
        // Without the owned ids nothing could be subtracted: never asked.
        let blind = makeModel(session)
        blind.load(tmdbId: 31, owned: [], fetchedProviderIds: false)
        await blind.task?.value

        #expect(refused.section == .hidden)
        #expect(blind.section == .hidden)
        #expect(transport.personRequestCount == 0)
    }

    @Test("a failed credits call hides the section")
    func failureHides() async {
        let transport = PersonSeerrTransport(credits: [:])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session)

        model.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        await model.task?.value

        #expect(model.section == .hidden)
    }

    @Test("one deadline bounds both calls: slow credits hide the section once it passes")
    func deadlineBoundsBothCalls() async {
        let gate = TestLatch()
        let deadline = TestLatch()
        let transport = PersonSeerrTransport(credits: [31: creditsBody(cast: [("movie", 4)])], gates: [31: gate])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session, deadline: { await deadline.wait() })

        model.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        await transport.creditsArrived.wait()
        #expect(model.section == .loading)
        deadline.open()
        await model.task?.value
        gate.open()

        #expect(model.section == .hidden)
    }

    @Test("a superseded pass writes nothing")
    func supersededPassDropped() async {
        let gate = TestLatch()
        let transport = PersonSeerrTransport(
            credits: [31: creditsBody(cast: [("movie", 4)]), 32: creditsBody(cast: [("movie", 8)])], gates: [31: gate])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session)

        model.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        await transport.creditsArrived.wait()
        let first = model.task
        model.load(tmdbId: 32, owned: ownedIds, fetchedProviderIds: true)
        await model.task?.value
        gate.open()
        await first?.value

        #expect(personEntries(model.section) == ["movie-8"])
    }

    @Test("a reset hides the section, and the pass in flight writes nothing")
    func resetDropsThePassInFlight() async {
        let gate = TestLatch()
        let transport = PersonSeerrTransport(credits: [31: creditsBody(cast: [("movie", 4)])], gates: [31: gate])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session)

        model.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        await transport.creditsArrived.wait()
        let first = model.task
        model.reset()
        gate.open()
        await first?.value

        #expect(model.section == .hidden)
    }

    @Test("a pass cancelled before it starts writes nothing — not even the skeleton")
    func cancelledPassWritesNothing() async {
        let transport = PersonSeerrTransport(credits: [31: creditsBody(cast: [("movie", 4)])])
        let (_, session) = await seerrBench(api: MockAPIClient(), transport: transport)
        let model = makeModel(session)

        model.load(tmdbId: 31, owned: ownedIds, fetchedProviderIds: true)
        model.task?.cancel()
        await model.task?.value

        #expect(model.section == .hidden)
        #expect(transport.personRequestCount == 0)
    }
}

// MARK: - One presentation context at a time (I3)

/// The deep-link fiche is a modal over the tabs: the root-hosted sheets cannot
/// present over it, so it hosts its own — and the root stands down meanwhile.
@MainActor
@Suite("Root-hosted flows inside the deep-link modal")
struct ModalPresentationHostTests {
    private let film = SeerrTitle(kind: .movie, tmdbId: 5, title: "Film")

    @Test("a Seerr request raised while the modal is up is presented by the modal only")
    func seerrRequestHasOneHost() {
        let presenter = SeerrRequestPresenter()
        presenter.present(.movie(film))
        #expect(presenter.draft(for: .root) == .movie(film))     // no modal: the root presents

        presenter.modalChanged(isUp: true)
        #expect(presenter.draft == nil)                           // a modal arriving takes no root draft in
        presenter.present(.movie(film))
        #expect(presenter.draft(for: .root) == nil)
        #expect(presenter.draft(for: .modal) == .movie(film))

        // The modal leaves with its request: the root never raises it afterwards.
        presenter.modalChanged(isUp: false)
        #expect(presenter.draft == nil)
        #expect(presenter.draft(for: .root) == nil)
        presenter.present(.movie(film))
        #expect(presenter.draft(for: .root) == .movie(film))
    }

    /// The stand-down is an ASSIGNMENT from `MainTabView.deepLinkFallback`,
    /// never a count of appear / disappear events: one unpaired appear left a
    /// counter at 1 and silenced every root-hosted request until relaunch.
    @Test("repeated « up » signals never leave the root silenced once the modal is gone")
    func repeatedSignalsCannotStrandTheRoot() {
        let seerr = SeerrRequestPresenter()
        let playlists = AddToPlaylistPresenter()
        for _ in 0..<3 {                      // a fiche replaced by another fiche, re-sent states
            seerr.modalChanged(isUp: true)
            playlists.modalChanged(isUp: true)
        }
        seerr.present(.movie(film))
        playlists.present(itemId: "item", title: "Film")
        #expect(seerr.draft(for: .root) == nil)
        #expect(playlists.request(for: .root) == nil)

        seerr.modalChanged(isUp: false)       // once, as `deepLinkFallback` goes nil
        playlists.modalChanged(isUp: false)
        seerr.present(.movie(film))
        playlists.present(itemId: "item", title: "Film")
        #expect(seerr.draft(for: .root) == .movie(film))
        #expect(playlists.request(for: .root)?.itemId == "item")
    }

    /// « Lecture » in the card menu of a similar title or of an actor's page,
    /// inside a fiche opened by a widget: the root asked for the player and
    /// nothing came up until the fiche was closed.
    @Test("a card's playback and « Lire sur… » follow the same rule")
    func cardActionsHaveOneHost() {
        let presenter = CardActionPresenter()
        let playback = CardPlaybackRequest(
            itemId: "item", title: "Film", startTime: nil, previousEpisode: nil, nextEpisode: nil, episodeNavigator: nil)
        let remotePlay = RemotePlayIntent(itemId: "item", title: "Film", startPositionTicks: nil, mediaSourceId: nil)
        func raise() {
            presenter.present(playback: playback)
            presenter.present(remotePlay: remotePlay)
        }
        raise()
        #expect(presenter.playback(for: .root)?.itemId == "item")
        #expect(presenter.remotePlay(for: .root)?.itemId == "item")

        presenter.modalChanged(isUp: true)
        #expect(presenter.playback == nil && presenter.remotePlay == nil)
        raise()
        #expect(presenter.playback(for: .root) == nil)
        #expect(presenter.remotePlay(for: .root) == nil)
        #expect(presenter.playback(for: .modal)?.itemId == "item")
        #expect(presenter.remotePlay(for: .modal)?.itemId == "item")

        presenter.modalChanged(isUp: false)
        #expect(presenter.playback == nil && presenter.remotePlay == nil)
        raise()
        #expect(presenter.playback(for: .root)?.itemId == "item")
        #expect(presenter.remotePlay(for: .root)?.itemId == "item")
    }

    @Test("« Ajouter à une playlist » follows the same rule")
    func playlistRequestHasOneHost() {
        let presenter = AddToPlaylistPresenter()
        presenter.present(itemId: "item", title: "Film")
        #expect(presenter.request(for: .root)?.itemId == "item")

        presenter.modalChanged(isUp: true)
        #expect(presenter.request == nil)
        presenter.present(itemId: "item", title: "Film")
        #expect(presenter.request(for: .root) == nil)
        #expect(presenter.request(for: .modal)?.itemId == "item")

        presenter.modalChanged(isUp: false)
        #expect(presenter.request == nil)
        presenter.present(itemId: "item", title: "Film")
        #expect(presenter.request(for: .root)?.itemId == "item")
    }

    /// A locked « Admin » tapped in a fiche opened by a link did nothing, and
    /// the Pro sheet came up over Accueil once the fiche was closed.
    @Test("the Pro sheet of a refused gate follows the same rule")
    func proSheetHasOneHost() {
        let access = ProFeatureAccess { .free }
        access.admit(.shortcuts)
        // An intent refused at a cold launch raises it before the tabs mount:
        // their first « no modal » must not take it away.
        access.modalChanged(isUp: false)
        #expect(access.upsell(for: .root) == .shortcuts)

        access.modalChanged(isUp: true)
        #expect(access.upsell == nil)
        access.admit(.administration)
        #expect(access.upsell(for: .root) == nil)
        #expect(access.upsell(for: .modal) == .administration)

        access.modalChanged(isUp: false)
        #expect(access.upsell == nil)
        access.admit(.administration)
        #expect(access.upsell(for: .root) == .administration)
    }
}

@Suite("Seerr — missing episodes (pure)")
struct SeerrMissingEpisodesTests {
    private func episode(_ number: Int, aired: String?) -> SeerrEpisode {
        SeerrEpisode(episodeNumber: number, name: "E\(number)", airDate: aired)
    }

    @Test("a file covering several episodes owns them all")
    func multiEpisodeFilesOwnTheirRange() {
        var double = BaseItemDto()
        double.indexNumber = 1
        double.indexNumberEnd = 2
        var single = BaseItemDto()
        single.indexNumber = 4
        #expect(SeerrMissing.ownedEpisodeNumbers([double, single, BaseItemDto()]) == [1, 2, 4])
    }

    @Test("missing = aired and not owned; no date, a later date, episode 0 and repeats are left out")
    func onlyAiredUnownedEpisodes() {
        let all = [
            episode(3, aired: "2021-01-15"), episode(1, aired: "2021-01-01"), episode(2, aired: "2021-01-08"),
            episode(2, aired: "2021-01-08"), episode(0, aired: "2020-12-25"),
            episode(4, aired: "2026-11-11"), episode(5, aired: "2026-11-12"), episode(6, aired: nil), episode(7, aired: ""),
        ]
        let missing = SeerrMissing.episodes(all, seriesTmdbId: 9, seasonNumber: 2, owned: [1], today: "2026-11-11")
        #expect(missing.map(\.episodeNumber) == [2, 3, 4])
        #expect(missing.first?.id == "tv-9-s2-e2")
    }

    @Test("a still is kept as a path, whether Seerr sends a path or a whole TMDb URL")
    func stillPaths() throws {
        #expect(SeerrEpisode.imagePath("https://image.tmdb.org/t/p/original//Ai2.jpg") == "/Ai2.jpg")
        #expect(SeerrEpisode.imagePath("/abc.jpg") == "/abc.jpg")
        #expect(SeerrEpisode.imagePath("abc.jpg") == "/abc.jpg")
        #expect(SeerrEpisode.imagePath("") == nil)
        #expect(SeerrEpisode.imagePath(nil) == nil)
        let body = #"{"episodes":[{"episodeNumber":4,"name":"Quatre","airDate":"2011-05-08","stillPath":"https://image.tmdb.org/t/p/original//q.jpg"}]}"#
        let season = try JSONDecoder().decode(SeerrSeasonEpisodes.self, from: Data(body.utf8))
        let missing = SeerrMissing.episodes(season.episodes, seriesTmdbId: 1, seasonNumber: 1, owned: [1], today: "2026-11-11")
        #expect(missing.first?.stillPath == "/q.jpg")
        #expect(missing.first?.airDate == "2011-05-08")
    }

    @Test("missing episodes take their place among the owned ones")
    @MainActor
    func interleave() {
        func owned(_ number: Int?, _ id: String) -> BaseItemDto {
            var dto = BaseItemDto()
            dto.id = id
            dto.indexNumber = number
            return dto
        }
        func missing(_ number: Int) -> SeerrMissingEpisode {
            SeerrMissingEpisode(seriesTmdbId: 1, seasonNumber: 1, episodeNumber: number, name: "E\(number)")
        }
        let slots = MediaDetailEpisodeSlot.interleave(
            owned: [owned(1, "a"), owned(3, "c"), owned(nil, "x"), owned(6, "f")],
            missing: [missing(7), missing(2), missing(4), missing(5)])
        #expect(slots.map(\.id) == ["owned-a", "tv-1-s1-e2", "owned-c", "owned-x", "tv-1-s1-e4", "tv-1-s1-e5", "owned-f", "tv-1-s1-e7"])
        #expect(MediaDetailEpisodeSlot.interleave(owned: [owned(1, "a")], missing: []).map(\.id) == ["owned-a"])
    }

    @Test("a missing episode's air date reads in the app's language")
    func airDateText() {
        let fr = MissingEpisodeLook.airDate("2011-05-08", locale: Locale(identifier: "fr_FR"))
        #expect(fr?.contains("2011") == true && fr?.contains("mai") == true)
        // A calendar day: the same day west of UTC (« 8 », never « 7 »).
        #expect(fr?.contains("8") == true && fr?.contains("7") == false)
        #expect(MissingEpisodeLook.airDate("pas une date", locale: Locale(identifier: "fr_FR")) == nil)
        #expect(MissingEpisodeLook.airDate(nil, locale: Locale(identifier: "fr_FR")) == nil)
    }

    @Test("missing episodes show only when the library numbers the series as TMDb does")
    func followsTMDbNumbering() {
        func files(_ season: Int, _ numbers: ClosedRange<Int>) -> [EpisodeNumbering] {
            numbers.map { EpisodeNumbering(season: season, first: $0) }
        }
        let counts = [1: 13, 2: 22, 5: 13]
        let trust = { (n: [EpisodeNumbering], minutes: Double?, runTimes: [Int]) in
            SeerrMissing.followsTMDbNumbering(n, tmdbEpisodeCounts: counts, fileMinutes: minutes, tmdbRunTimes: runTimes)
        }
        // A real gap, numbered as TMDb: shown.
        #expect(trust(files(1, 1...3) + files(2, 1...22), 45, [45]))
        // Season 0 is never compared.
        #expect(trust(files(0, 1...40) + files(1, 1...13), nil, []))
        // A number past TMDb's count (« L'Agence tous risques » S1: 13 files up to 14).
        #expect(!trust(files(1, 2...14), nil, []))
        // More files than TMDb counts.
        #expect(!trust(files(2, 1...23), nil, []))
        // « 501 » for S05E01 (« Sons of Anarchy »), and a season TMDb does not have (« S20 »).
        #expect(!trust(files(5, 501...513), nil, []))
        #expect(!trust(files(1, 1...13) + [EpisodeNumbering(season: 20, first: 1)], nil, []))
        // A two-episode file counts both.
        #expect(!trust([EpisodeNumbering(season: 1, first: 1, last: 14)], nil, []))
        // Compilations: files 3× TMDb's longest episode (« Un gars, une fille »: 33 min vs 6).
        #expect(!trust(files(1, 1...3), 33, [6]))
        #expect(trust(files(1, 1...3), 33, [40, 52, 4, 7]))
        #expect(trust(files(1, 1...3), 33, []))
    }

    @Test("the mean length of episodes, in minutes")
    func meanMinutes() {
        var a = BaseItemDto(); a.runTimeTicks = 600_000_000 * 20
        var b = BaseItemDto(); b.runTimeTicks = 600_000_000 * 40
        #expect(SeerrMissing.meanMinutes([a, b, BaseItemDto()]) == 30)
        #expect(SeerrMissing.meanMinutes([BaseItemDto()]) == nil)
    }

    @Test("today is the device's day in the Gregorian calendar, zero-padded")
    func todayIsZeroPadded() {
        let utc = TimeZone(identifier: "UTC")!
        #expect(SeerrMissing.today(Date(timeIntervalSince1970: 0), timeZone: utc) == "1970-01-01")
        // The device's zone decides the day, west of UTC as well.
        #expect(SeerrMissing.today(Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "America/Los_Angeles")!) == "1969-12-31")
    }

    @Test("reporting needs CREATE_ISSUES or MANAGE_ISSUES; an admin passes")
    func reportPermission() {
        #expect(!SeerrPermissions.request.canReportIssues)
        #expect(SeerrPermissions.createIssues.canReportIssues)
        #expect(SeerrPermissions.manageIssues.canReportIssues)
        #expect(SeerrPermissions.admin.canReportIssues)
    }

    @Test("a season's episodes decode lossily, and the media info carries Seerr's own id")
    func decoding() throws {
        let body = #"{"episodes":[{"episodeNumber":1,"name":"Un","airDate":"2021-01-01"},{"name":"sans numéro"},{"episodeNumber":3}]}"#
        let season = try JSONDecoder().decode(SeerrSeasonEpisodes.self, from: Data(body.utf8))
        #expect(season.episodes == [
            SeerrEpisode(episodeNumber: 1, name: "Un", airDate: "2021-01-01"),
            SeerrEpisode(episodeNumber: 3, name: "", airDate: nil),
        ])
        let info = try JSONDecoder().decode(SeerrMediaInfo.self, from: Data(#"{"id":77,"status":4}"#.utf8))
        #expect(info.id == 77)
    }
}

// MARK: - The season's request row (« À demander pour Noël »)

@Suite("Season request row")
@MainActor
struct SeasonRequestRowTests {
    private let row = SeasonRequestRow(titleKey: "t", keywordId: 207_317, minimumVotes: 300, excludedGenreIds: [27])

    private func page(_ results: [String], totalPages: Int) -> StubSeerrTransport.Reply {
        .response(status: 200, body: #"{"page":1,"totalPages":\#(totalPages),"results":[\#(results.joined(separator: ","))]}"#)
    }

    private func film(_ id: Int, genres: [Int] = [35], status: Int? = nil, type: String = "movie") -> String {
        let info = status.map { #","mediaInfo":{"status":\#($0)}"# } ?? ""
        return #"{"id":\#(id),"mediaType":"\#(type)","title":"EN \#(id)","releaseDate":"2024-11-27","genreIds":\#(genres),"posterPath":"/en\#(id).jpg"\#(info)}"#
    }

    private func details(_ id: Int) -> StubSeerrTransport.Reply {
        .response(status: 200, body: #"{"id":\#(id),"title":"FR \#(id)","posterPath":"/fr\#(id).jpg","overview":"Résumé \#(id)"}"#)
    }

    private func model(_ session: SeerrSession, allows: Bool = true) -> SeasonRequestsModel {
        let model = SeasonRequestsModel()
        model.seerr = session
        model.allowsSeerr = { allows }
        model.today = { "2026-11-20" }
        return model
    }

    @Test("Christmas carries the row as data; Halloween has none")
    func catalogue() {
        #expect(SeasonalThemeCatalogue.halloween.requestRow == nil)
        let christmas = SeasonalThemeCatalogue.christmas.requestRow
        #expect(christmas?.keywordId == 207_317)
        #expect(christmas?.minimumVotes == 50)
        #expect(christmas?.excludedGenreIds == [27])
        #expect(christmas?.titleKey == "season.christmas.requestRow")
    }

    @Test("The row needs its season, the season row's switch and a visible Seerr")
    func whoSeesTheRow() {
        let christmas = SeasonalThemeCatalogue.christmas
        #expect(SeasonRequests.row(season: christmas, rowSwitch: true, seerrVisible: true) == christmas.requestRow)
        #expect(SeasonRequests.row(season: christmas, rowSwitch: false, seerrVisible: true) == nil)
        #expect(SeasonRequests.row(season: christmas, rowSwitch: true, seerrVisible: false) == nil)
        #expect(SeasonRequests.row(season: SeasonalThemeCatalogue.halloween, rowSwitch: true, seerrVisible: true) == nil)
        #expect(SeasonRequests.row(season: nil, rowSwitch: true, seerrVisible: true) == nil)
    }

    @Test("The query: keyword, newest first, released by today, the vote floor, every original language, the page")
    func query() {
        let items = SeasonRequests.discovery(for: row, page: 3, today: "2026-11-20").queryItems
        #expect(items.map(\.name) == ["keywords", "sortBy", "primaryReleaseDateLte", "voteCountGte", "language", "page"])
        #expect(items.map(\.value) == ["207317", "primary_release_date.desc", "2026-11-20", "300", "all", "3"])
    }

    @Test("Discover sends `language=all`, never the app's language")
    func noLanguageOnDiscover() async throws {
        let stub = StubSeerrTransport([page([], totalPages: 1)])
        let client = SeerrClient(baseURL: URL(string: "http://192.168.1.20:5055")!, languageCode: "fr", transport: stub)
        _ = try await client.discoverMovies(
            SeasonRequests.discovery(for: row, page: 1, today: "2026-11-20"), .session(cookie: "abc"))
        let url = try #require(stub.requests.first?.url)
        #expect(url.path == "/api/v1/discover/movies")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.filter { $0.name == "language" }.map(\.value) == ["all"])
        #expect(items.contains { $0.name == "keywords" })
    }

    @Test("Kept: films, no excluded genre, not in the library; a requested one keeps its badge")
    func filter() {
        let candidates = [
            SeerrTitle(kind: .movie, tmdbId: 1, title: "A", genreIds: [35, 10_751]),
            SeerrTitle(kind: .movie, tmdbId: 2, title: "Terrifier", genreIds: [27]),
            SeerrTitle(kind: .movie, tmdbId: 3, title: "Mixed", genreIds: [35, 27]),
            SeerrTitle(kind: .tv, tmdbId: 4, title: "Series", genreIds: [35]),
            SeerrTitle(kind: .movie, tmdbId: 5, title: "Owned", mediaInfo: SeerrMediaInfo(status: .available, requests: [])),
            SeerrTitle(kind: .movie, tmdbId: 6, title: "Asked", mediaInfo: SeerrMediaInfo(status: .pending, requests: [])),
            SeerrTitle(kind: .movie, tmdbId: 7, title: "No genres"),
        ]
        let kept = SeasonRequests.titles(candidates, row: row)
        #expect(kept.map(\.title.tmdbId) == [1, 6, 7])
        #expect(kept.map(\.badge) == [.request, .pending, .request])
    }

    @Test("First page: filtered, then each card takes the app-language title and poster")
    func firstPageIsLocalised() async {
        let bench = await requestBench()
        bench.stub.enqueue(page([film(1, genres: [27]), film(2, status: 5), film(3, status: 2)], totalPages: 1))
        bench.stub.enqueue(details(3))
        let model = model(bench.session)
        model.load(row)
        await model.settle()
        let titles = model.titles(for: bench.session.snapshot())
        #expect(titles.map(\.title.tmdbId) == [3])
        #expect(titles.first?.title.title == "FR 3")
        #expect(titles.first?.title.posterPath == "/fr3.jpg")
        #expect(titles.first?.title.overview == "Résumé 3")
        #expect(titles.first?.badge == .pending)
        // The list, then ONE lookup — nothing for the two cards left out.
        #expect(bench.stub.requests.dropFirst(2).compactMap(\.url?.path) == ["/api/v1/discover/movies", "/api/v1/movie/3"])
        // Another account's snapshot draws nothing.
        #expect(model.titles(for: nil).isEmpty)
    }

    @Test("Paging: a page that brings no card asks the next; the last page ends it; ids never repeat")
    func paging() async {
        let bench = await requestBench()
        for id in [1, 9] {
            bench.session.rememberTitle(.init(title: "FR \(id)", posterPath: nil), kind: .movie, tmdbId: id)
        }
        // The first pass reads on to fill the row: page 2 holds horror and a
        // film already listed, page 3 a new one, and it is the last.
        bench.stub.enqueue(page([film(1)], totalPages: 3))
        bench.stub.enqueue(page([film(8, genres: [27]), film(1)], totalPages: 3))
        bench.stub.enqueue(page([film(9)], totalPages: 3))
        let model = model(bench.session)
        model.load(row)
        await model.settle()
        #expect(model.titles(for: bench.session.snapshot()).map(\.title.title) == ["FR 1", "FR 9"])
        #expect(!model.isLoadingMore)
        // Past the last page the grid asks nothing more.
        let sent = bench.stub.requests.count
        model.loadMoreIfNeeded(onAppearOf: "movie-9")
        await model.settle()
        #expect(bench.stub.requests.count == sent)
        let pages = bench.stub.requests.dropFirst(2).compactMap { request in
            request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "page" }?.value
        }
        #expect(pages == ["1", "2", "3"])
    }

    @Test("The first pass fills the row to 20 across pages, then stops; the grid's load-more goes one page further")
    func firstPassFillsTheRow() async {
        let bench = await requestBench()
        for id in 1...40 {
            bench.session.rememberTitle(.init(title: "FR \(id)", posterPath: nil), kind: .movie, tmdbId: id)
        }
        // A library that holds most of the season: 8 new films per page of 20.
        func ownedPage(_ ids: ClosedRange<Int>, owned: Int) -> StubSeerrTransport.Reply {
            page(ids.map { film($0) } + (0..<owned).map { film(1_000 + $0 * 7 + ids.lowerBound, status: 5) }, totalPages: 9)
        }
        bench.stub.enqueue(ownedPage(1...8, owned: 12))
        bench.stub.enqueue(ownedPage(9...16, owned: 12))
        bench.stub.enqueue(ownedPage(17...24, owned: 12))
        let model = model(bench.session)
        model.load(row)
        await model.settle()
        #expect(SeasonRequests.rowLimit == 20)
        #expect(model.titles(for: bench.session.snapshot()).map(\.title.tmdbId) == Array(1...24))
        // Three pages read for the row, never a fourth.
        #expect(bench.stub.requests.dropFirst(2).count == 3)
        // The grid: ONE more page, at its first new card.
        bench.stub.enqueue(ownedPage(25...32, owned: 12))
        model.loadMoreIfNeeded(onAppearOf: "movie-24")
        await model.settle()
        #expect(model.titles(for: bench.session.snapshot()).count == 32)
        #expect(bench.stub.requests.dropFirst(2).count == 4)
    }

    @Test("The first pass gives up after its page budget, with what it found")
    func firstPassBudget() async {
        let bench = await requestBench()
        bench.session.rememberTitle(.init(title: "FR 1", posterPath: nil), kind: .movie, tmdbId: 1)
        bench.stub.enqueue(page([film(1)], totalPages: 50))
        for index in 1..<SeasonRequests.maxPagesFirstPass {
            bench.stub.enqueue(page([film(500 + index, status: 5)], totalPages: 50))
        }
        let model = model(bench.session)
        model.load(row)
        await model.settle()
        #expect(model.titles(for: bench.session.snapshot()).map(\.title.tmdbId) == [1])
        #expect(bench.stub.requests.dropFirst(2).count == SeasonRequests.maxPagesFirstPass)
    }

    @Test("A refresh keeps the cards until the new page lands, and for good when it fails")
    func refreshKeepsWhatIsOnScreen() async {
        let bench = await requestBench()
        for id in [1, 2] {
            bench.session.rememberTitle(.init(title: "FR \(id)", posterPath: nil), kind: .movie, tmdbId: id)
        }
        bench.stub.enqueue(page([film(1)], totalPages: 1))
        let model = model(bench.session)
        model.load(row)
        await model.settle()
        // A failed refresh: the row stays.
        bench.stub.enqueue(.response(status: 500, body: "{}"))
        model.load(row)
        #expect(model.titles(for: bench.session.snapshot()).map(\.title.tmdbId) == [1])
        await model.settle()
        #expect(model.titles(for: bench.session.snapshot()).map(\.title.tmdbId) == [1])
        // One that answers replaces the list — it does not append to it.
        bench.stub.enqueue(page([film(2)], totalPages: 1))
        model.load(row)
        #expect(model.titles(for: bench.session.snapshot()).map(\.title.tmdbId) == [1])
        await model.settle()
        #expect(model.titles(for: bench.session.snapshot()).map(\.title.tmdbId) == [2])
    }

    @Test("No row, or Seerr not visible: nothing is asked")
    func nothingAskedWithoutTheGates() async {
        let bench = await requestBench()
        let hidden = model(bench.session, allows: false)
        hidden.load(row)
        await hidden.settle()
        let outOfSeason = model(bench.session)
        outOfSeason.load(nil)
        await outOfSeason.settle()
        #expect(bench.stub.requests.count == 2)
        #expect(hidden.titles(for: bench.session.snapshot()).isEmpty)
    }

    @Test("A failure leaves the row absent, and a newer load wins over an older one")
    func failureAndSupersededLoad() async {
        let bench = await requestBench()
        bench.stub.enqueue(.response(status: 500, body: "{}"))
        let model = model(bench.session)
        model.load(row)
        await model.settle()
        #expect(model.titles(for: bench.session.snapshot()).isEmpty)

        bench.session.rememberTitle(.init(title: "FR 1", posterPath: nil), kind: .movie, tmdbId: 1)
        bench.stub.enqueue(page([film(1)], totalPages: 1))
        model.load(row)
        model.load(nil)     // the season's switch went off before the answer
        await model.settle()
        #expect(model.titles(for: bench.session.snapshot()).isEmpty)
    }
}
