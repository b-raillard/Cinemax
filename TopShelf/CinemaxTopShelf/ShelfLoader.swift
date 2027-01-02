import Foundation
import os
import Security
#if !CINEMAX_EXTENSION
import CinemaxKit
#endif

private let logger = Logger(subsystem: "com.cinemax", category: "TopShelf")

/// Reads the session snapshot the app publishes to the shared Keychain access
/// group (`ExtensionSessionBridge` in CinemaxKit — keep the service / account /
/// group / JSON shape in sync; the extension stays dependency-free).
///
/// The Apple TV's shelf, from the server's answers to the pages on disk:
/// everything but handing it to tvOS (`ContentProvider`).
///
/// Shared by SOURCE with the tvOS app, which composes the pages itself on its
/// way out (`ShelfPreparation`): the extension is given little memory and three
/// seconds, the app neither. Same session, same queries, same file names, so
/// the extension finds the pages ready; what it composes itself is a draft.
enum ShelfLoader {
    struct Session: Codable, Equatable, Sendable {
        let serverURL: URL
        let accessToken: String
        let userId: String
        /// The app's `privacy.maxContentAge` ceiling. Optional so a blob written
        /// by a build predating it still decodes — keep in sync with
        /// `ExtensionSessionBridge.Session`.
        let maxContentAge: Int?
        /// The approved certificate of a self-signed server, or `nil`. Optional
        /// for the same reason — keep in sync with `ExtensionSessionBridge.Session`.
        /// In a session returned by `dialing(_:)`, the pin of the address dialled.
        let pinnedCertificateSHA256: String?
        /// The server's LAN address, its Jellyfin `Id` and the LAN certificate's
        /// pin — what `dialing(_:)` probes. Optional for the same reason; keep
        /// the three names in sync with `ExtensionSessionBridge.Session`.
        let localServerURL: URL?
        let serverID: String?
        let localPinnedCertificateSHA256: String?
        /// « Masquer les spoilers » (`EpisodeSpoilerRule`). Optional for the same
        /// reason; keep the name in sync with `ExtensionSessionBridge.Session`.
        let hidesSpoilers: Bool?
    }

    typealias Item = TopShelfCarousel.Item

    private struct ItemsResponse: Decodable, Sendable {
        let items: [Item]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    enum Composer: String, Sendable {
        case `extension`, app

        /// What composing may add to the answer, downloads included. The shelf
        /// waits for the extension; nobody waits for the app.
        /// Eight pages took the app 12 s on an A15, downloads included. Should
        /// the system stop it first, what is done is kept.
        var budget: Duration { self == .extension ? .seconds(3) : .seconds(20) }

        /// The picture asked of the server, in pixels across, the best first.
        /// The page is 3840 wide, which the extension's 24 MB cannot afford.
        var backdropWidths: [Int] { self == .extension ? [1920, 1280] : [3840, 1920, 1280] }
    }

    struct Shelf: Sendable {
        let outcome: TopShelfCarousel.Outcome
        /// By item id. A title missing here has no page that says its name.
        let pages: [String: URL]
        let session: Session
        fileprivate let start: Date
        fileprivate let folder: ShelfPictureFolder?

        /// Once the shelf is handed over: the pages it no longer shows go. A
        /// server that does not answer says nothing of them.
        func cleanUp() {
            if case .unreachable = outcome { return }
            folder?.keepOnly(Set(pages.values.map(\.lastPathComponent)), usedBefore: start)
        }
    }

    /// `nil` = nobody is signed in.
    static func load(as composer: Composer) async -> Shelf? {
        let folder = ShelfPictureFolder(appGroup: appGroup)
        guard let session = readSession() else {
            folder?.removeAll()
            logger.error("TopShelf ▸ no session snapshot in the shared Keychain group (app not opened since install, or keychain-access-group not shared)")
            return nil
        }
        let start = Date.now
        logger.info("TopShelf ▸ session ok host=\(session.serverURL.host() ?? "?", privacy: .public)")
        // « At home, the LAN first » for the queries and for the pictures the
        // composed pages are made from. An image the SYSTEM fetches keeps the
        // public URL (`session`): no delegate reaches that fetch, so a
        // self-signed LAN certificate would blank artwork the public address
        // serves today.
        let dialed = await dialing(session)
        logger.info("TopShelf ▸ route \(ExtensionServerRoute.routeClass(publicURL: session.serverURL, dialURL: dialed.serverURL), privacy: .public)")
        async let inProgressFetch = fetchInProgress(session: dialed)
        async let nextUpFetch = fetchNextUp(session: dialed)
        async let recentlyAddedFetch = fetchRecentlyAdded(session: dialed)
        let answers = await [inProgressFetch, nextUpFetch, recentlyAddedFetch]
        // The titles' own ratings are checked; now their series' (one request,
        // only with a cap). Too slow counts as failed: the episodes are left out.
        let shown = await ExtensionAgeCap.passing(answers, maxAge: dialed.maxContentAge ?? 0) { endpoint, query in
            await TopShelfCarousel.within(secondaryBudget) { await get(endpoint, query, session: dialed) }
        }
        let (inProgress, nextUp, recentlyAdded) = (shown[0], shown[1], shown[2])
        logger.info("TopShelf ▸ in progress \(count(inProgress), privacy: .public), next up \(count(nextUp), privacy: .public), recently added \(count(recentlyAdded), privacy: .public)")
        let outcome = TopShelfCarousel.outcome(
            inProgress: inProgress, nextUp: nextUp, recentlyAdded: recentlyAdded,
            hidesSpoilers: session.hidesSpoilers ?? false
        )
        guard case .titles(let entries) = outcome, let folder, folder.prepare() else {
            return Shelf(outcome: outcome, pages: [:], session: session, start: start, folder: folder)
        }
        let pages = await ShelfPictureQueue.shared.run {
            await composedPages(for: entries, as: composer, in: folder, session: session, dialed: dialed)
        }
        // The app empties the folder with the session; a page finished after
        // that must not outlive it.
        guard readSession() == session else {
            folder.removeAll()
            return Shelf(outcome: outcome, pages: [:], session: session, start: start, folder: folder)
        }
        return Shelf(outcome: outcome, pages: pages, session: session, start: start, folder: folder)
    }

    /// How long the shelf waits for « À suivre » and the recent additions: a
    /// slow one is left out rather than holding back what is in progress.
    private static let secondaryBudget: Duration = .seconds(4)

    private static func count(_ items: [Item]?) -> String {
        items.map { String($0.count) } ?? "FAILED"
    }

    /// A copy of `stored` whose `serverURL` is the address to dial — the LAN
    /// one when `ExtensionServerRoute`'s probe proves it is this server over a
    /// local connection, the public one otherwise — with the pin that goes
    /// with it (bound to each request by `send(_:session:)`). Same as the widget's
    /// `JellyfinLite.dialing(_:)`.
    private static func dialing(_ stored: Session) async -> Session {
        let dial = await ExtensionServerRoute.dialURL(
            publicURL: stored.serverURL,
            localURL: stored.localServerURL,
            serverID: stored.serverID,
            localPin: stored.localPinnedCertificateSHA256
        )
        let endpoint = ExtensionServerRoute.endpoint(
            publicURL: stored.serverURL,
            publicPin: stored.pinnedCertificateSHA256,
            dialURL: dial,
            localPin: stored.localPinnedCertificateSHA256
        )
        let dialed = Session(
            serverURL: endpoint.serverURL,
            accessToken: stored.accessToken,
            userId: stored.userId,
            maxContentAge: stored.maxContentAge,
            pinnedCertificateSHA256: endpoint.pinnedCertificateSHA256,
            localServerURL: stored.localServerURL,
            serverID: stored.serverID,
            localPinnedCertificateSHA256: stored.localPinnedCertificateSHA256,
            hidesSpoilers: stored.hidesSpoilers
        )
        return dialed
    }

    // MARK: - Composed pages

    private static let appGroup = "group.com.cinemax.shared"
    /// Titles whose pictures are downloaded at the same time: the first ones
    /// get the whole road, so a short budget still ends with whole pages.
    private static let downloadsAhead = 3

    struct Page: Sendable {
        let picture: ShelfPicture
        let name: String
        let draftName: String
        let plainName: String

        init(_ picture: ShelfPicture, serverURL: URL, userId: String) {
            self.picture = picture
            name = picture.fileName(serverURL: serverURL, userId: userId)
            // With no artwork at all, the extension's page is as good as any.
            draftName = picture.backdrop == nil ? name : picture.fileName(serverURL: serverURL, userId: userId, .draft)
            plainName = picture.fileName(serverURL: serverURL, userId: userId, .plain)
        }

        /// What this composer calls the page it made with everything on it.
        func wholeName(by composer: Composer) -> String { composer == .app ? name : draftName }

        /// Before anything is made. A draft left alone here is no longer used:
        /// the clean-up takes it once the full page is handed over.
        func found(by composer: Composer, in folder: ShelfPictureFolder) -> ShelfTrace.Page {
            if folder.use(name) { return .reused }
            return composer == .extension && folder.use(draftName) ? .draft(nil) : .waiting
        }
    }

    /// The page of each title, by item id, in the shelf's order: the one already
    /// there, or drawn now, or — late, failed, short of memory — its text on a
    /// plain ground until the next load tries again. The extension is content
    /// with a draft; the app makes the full page in its place, or leaves it.
    private static func composedPages(
        for entries: [TopShelfCarousel.Entry], as composer: Composer,
        in folder: ShelfPictureFolder, session: Session, dialed: Session
    ) async -> [String: URL] {
        let clock = ContinuousClock(), start = clock.now, deadline = start + composer.budget
        let pages = entries.map { ShelfPicture($0, language).map { Page($0, serverURL: session.serverURL, userId: session.userId) } }
        let info = Bundle.main.infoDictionary
        let build = info?["CFBundleVersion"] as? String ?? "?"
        // The app is never stopped for its memory here: its runs do not count.
        let interruptions = composer == .extension ? folder.interruptions(build: build) : 0
        var trace = ShelfTrace(
            composer: composer.rawValue,
            version: "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(build))", start: .now
        )
        trace.interruptions = interruptions
        trace.before = .now
        trace.pages = pages.map { page in
            page?.found(by: composer, in: folder) ?? .missing(.name)
        }
        func note(_ index: Int, _ page: ShelfTrace.Page) {
            trace.pages[index] = page
            trace.after = .now
            trace.milliseconds = start.duration(to: clock.now).milliseconds
            folder.write(trace)
        }
        func means() -> ShelfPicture.Means {
            ShelfPicture.means(
                widths: composer.backdropWidths, available: os_proc_available_memory(),
                isLimited: isMemoryLimited, interruptions: interruptions
            )
        }
        /// Counted, so that a build stopped while drawing asks for less.
        func draw(_ page: Page, _ downloads: Downloads?, to name: String) -> Bool {
            if composer == .extension { folder.willDraw(build: build) }
            defer { if composer == .extension { folder.didDraw(build: build) } }
            return ShelfPictureRenderer.render(
                .init(page.picture), backdrop: downloads.map { .init(url: $0.backdrop.url, width: $0.width) }, logo: downloads?.logo?.url,
                scratch: folder.url("scratch-\(UUID().uuidString)"), output: folder.url(name)
            )
        }

        folder.write(trace)
        let missing = pages.indices.filter { trace.pages[$0] == .waiting }
        var downloads: [Int: (width: Int, task: Task<Downloads?, Never>)] = [:]
        defer { downloads.values.forEach { $0.task.cancel() } }
        for (place, index) in missing.enumerated() {
            // The app is out of background time: what is done is kept.
            guard !Task.isCancelled, let page = pages[index] else { break }
            let drawingStart = clock.now
            for ahead in missing[place...].prefix(downloadsAhead) where downloads[ahead] == nil && clock.now < deadline {
                guard let picture = pages[ahead]?.picture, picture.backdrop != nil, case .picture(let width) = means() else { continue }
                downloads[ahead] = (width, Task { await download(picture, width: width, session: dialed) })
            }
            // What the page lacks, `nil` = nothing.
            var lack: ShelfTrace.Reason?
            var found: Downloads?
            if page.picture.backdrop != nil {
                // Past the deadline, not even a picture that is there: drawing takes time too.
                if let (_, task) = downloads[index], clock.now < deadline {
                    found = await TopShelfCarousel.within(clock.now.duration(to: deadline)) {
                        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                    }
                    if found?.isWhole != true { lack = clock.now < deadline ? .download : .time }
                } else {
                    lack = clock.now < deadline ? .memory : .time
                }
            }
            let width = found == nil ? 0 : downloads.removeValue(forKey: index)?.width ?? 0
            // Asked again: the memory may have gone since the download began.
            switch means() {
            case .picture(let affordable) where affordable >= width: break
            case .plain where found == nil: break
            default: (found, lack) = (nil, .memory)
            }
            // The draft has the picture: better than what would be drawn here.
            if lack == nil || (found != nil && !folder.contains(page.draftName)) {
                note(index, .drawing(width: width))
                if draw(page, found, to: lack == nil ? page.wholeName(by: composer) : page.plainName) {
                    note(index, lack.map { .plain($0) }
                        ?? .composed(width: width, milliseconds: drawingStart.duration(to: clock.now).milliseconds))
                    continue
                }
                lack = .write
            }
            let reason = lack ?? .write
            if folder.use(page.draftName) {
                note(index, .draft(reason))
            } else if folder.use(page.plainName) {
                note(index, .plain(reason))
            } else if means() == .none {
                note(index, .missing(.memory))
            } else {
                note(index, .drawing(width: 0))
                note(index, draw(page, nil, to: page.plainName) ? .plain(reason) : .missing(.write))
            }
        }
        trace.after = .now
        trace.milliseconds = start.duration(to: clock.now).milliseconds
        trace.isFinished = !Task.isCancelled
        folder.write(trace)
        logger.info("TopShelf ▸ \(trace.text.split(separator: "\n").joined(separator: ", "), privacy: .public)")

        var urls: [String: URL] = [:]
        for (index, entry) in entries.enumerated() {
            guard let page = pages[index] else { continue }
            switch trace.pages[index] {
            case .reused: urls[entry.item.id] = folder.url(page.name)
            case .composed: urls[entry.item.id] = folder.url(page.wholeName(by: composer))
            case .draft: urls[entry.item.id] = folder.url(page.draftName)
            case .plain: urls[entry.item.id] = folder.url(page.plainName)
            case .waiting, .drawing, .missing: break
            }
        }
        return urls
    }

    #if targetEnvironment(simulator)
    private static let isMemoryLimited = false
    #else
    private static let isMemoryLimited = true
    #endif

    /// A downloaded picture, deleted with its last owner — a task given up on
    /// included.
    private final class Download: Sendable {
        let url: URL
        init(url: URL) { self.url = url }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private struct Downloads: Sendable {
        let backdrop: Download
        /// What was asked of the server for it.
        let width: Int
        let logo: Download?
        /// `false` = the logo it should have did not come: such a page is not
        /// kept under the whole one's name.
        let isWhole: Bool
    }

    private static func download(_ picture: ShelfPicture, width: Int, session: Session) async -> Downloads? {
        guard let source = picture.backdrop else { return nil }
        async let backdrop = download(source, maxWidth: width, session: session)
        guard let mark = picture.logo else { return await backdrop.map { Downloads(backdrop: $0, width: width, logo: nil, isWhole: true) } }
        let box = ShelfPictureRenderer.logoPixels
        async let logo = download(mark, maxWidth: Int(box.width), maxHeight: Int(box.height), session: session)
        guard let backdrop = await backdrop else { return nil }
        let found = await logo
        return Downloads(backdrop: backdrop, width: width, logo: found, isWhole: found != nil)
    }

    /// To a file, never into memory.
    private static func download(
        _ source: ShelfPicture.Source, maxWidth: Int, maxHeight: Int? = nil, session: Session
    ) async -> Download? {
        let artwork = TopShelfCarousel.Artwork(itemId: source.itemId, type: source.type)
        guard let url = imageURL(session: session, artwork: artwork, maxWidth: maxWidth, maxHeight: maxHeight) else { return nil }
        let pin = ExtensionServerTrust.pin(serverURL: session.serverURL, fingerprint: session.pinnedCertificateSHA256)
        guard let (file, response) = try? await httpSession.download(
            for: authenticated(url, session: session), delegate: ExtensionServerTrust { pin }
        ) else { return nil }
        let download = Download(url: file)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { return nil }
        return download
    }

    /// The DEVICE's language, the one tvOS writes the buttons in. Never
    /// `Locale.preferredLanguages`: in the app it starts with the app's own
    /// language, and the extension would not find the pages it composed.
    static var language: TopShelfCarousel.Language {
        let device = CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication) as? [String]
        return .init(preferred: device ?? Locale.preferredLanguages)
    }

    /// Sole store: the shared, device-only Keychain group the app publishes
    /// to. The legacy plaintext App Group fallback is gone — the app has
    /// written the Keychain copy since 1.0.3, and the app scrubs the old
    /// cleartext blob on its next `publish`.
    private static func readSession() -> Session? {
        readSessionFromKeychain()
    }

    /// Reads the shared session from the Keychain group. Service + account are
    /// hardcoded (the extension can't link CinemaxKit) — keep in sync with
    /// `KeychainService.serviceName` / `sharedSessionAccount`.
    private static func readSessionFromKeychain() -> Session? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String,
              !prefix.isEmpty else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.cinemax.jellyfin",
            kSecAttrAccount as String: "extension_session",
            kSecAttrAccessGroup as String: prefix + "com.cinemax.shared",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    /// JSON fetches go through an EPHEMERAL session, never `URLSession.shared`:
    /// the shared session carries a disk-backed `URLCache`, so authenticated
    /// Jellyfin responses would be written to a cache file in the extension
    /// container. Top Shelf re-queries on every invocation anyway.
    private static let httpSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.waitsForConnectivity = false
        // No session delegate: each request carries its own
        // `ExtensionServerTrust` (`send(_:session:)`, `download`). A picture
        // the SYSTEM fetches (`setImageURL`, a page not composed) reaches no
        // delegate: on such a server that page stays blank.
        return URLSession(configuration: config)
    }()

    /// The task delegate honours the certificate the user approved in the app
    /// for THIS session's address — the LAN pin on the LAN host:port once
    /// `dialing(_:)` chose the LAN, the public pin otherwise. Bound per
    /// request, never read from shared state.
    private static func send(_ request: URLRequest, session: Session) async throws -> (Data, URLResponse) {
        let pin = ExtensionServerTrust.pin(serverURL: session.serverURL, fingerprint: session.pinnedCertificateSHA256)
        return try await httpSession.data(for: request, delegate: ExtensionServerTrust { pin })
    }

    private static func authenticated(_ url: URL, session: Session) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("MediaBrowser Token=\(session.accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// One authenticated GET; nil = it failed (network / auth). No `ApiKey`
    /// query item — auth rides the Authorization header, so the token never
    /// lands in a URL log or cache key.
    private static func get(_ endpoint: String, _ query: [String: String], session: Session) async -> Data? {
        guard var comps = URLComponents(url: session.serverURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = endpointPath(endpoint, serverURL: session.serverURL)
        comps.queryItems = [URLQueryItem(name: "userId", value: session.userId)]
            + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        guard let (data, resp) = try? await send(authenticated(url, session: session), session: session),
              (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { return nil }
        return data
    }

    /// The Apple TV shelf is the family screen: without this, a title rated
    /// above the user's cap reached it with no interaction at all (#230). Every
    /// query goes through it, and every one asks for `OfficialRating`
    /// EXPLICITLY (`TopShelfCarousel.fields`): `/UserItems/Resume` returns it
    /// unasked, `/Shows/NextUp` on no supported server. Only the title's OWN
    /// rating: `run` then checks the series' of every episode.
    private static func passingCap(_ items: [Item], _ session: Session) -> [Item] {
        items.filter { ContentRatingClassifier.passes(rating: $0.officialRating, maxAge: session.maxContentAge ?? 0) }
    }

    /// More than the shelf shows when a cap will drop some (`ExtensionAgeCap`).
    private static func queryLimit(_ shown: Int, _ session: Session) -> Int {
        ExtensionAgeCap.queryLimit(shown: shown, maxAge: session.maxContentAge ?? 0)
    }

    private static func fetchInProgress(session: Session) async -> [Item]? {
        await get("/UserItems/Resume", [
            "limit": String(queryLimit(TopShelfCarousel.limit, session)), "mediaTypes": "Video", "fields": TopShelfCarousel.fields
        ], session: session)
        .flatMap { try? JSONDecoder().decode(ItemsResponse.self, from: $0) }
        .map { passingCap($0.items, session) }
    }

    /// The server's rail, then the app's own reading of it (`ExtensionNextUp`,
    /// shared with the widget) when that comes in time: it costs one request
    /// per recently watched series, five at most here. Late, the server's rail
    /// stays.
    private static func fetchNextUp(session: Session) async -> [Item]? {
        await TopShelfCarousel.refined(budget: secondaryBudget, refinement: .seconds(2)) {
            await get("/Shows/NextUp", [
                "limit": String(queryLimit(TopShelfCarousel.limit, session)), "fields": TopShelfCarousel.fields
            ], session: session)
            .flatMap { try? JSONDecoder().decode(ItemsResponse.self, from: $0) }
            .map { passingCap($0.items, session) }
        } refine: { server in
            await ExtensionNextUp.corrected(
                server,
                fields: TopShelfCarousel.fields,
                limit: queryLimit(TopShelfCarousel.limit, session),
                maxSeries: 5,
                passingCap: { passingCap($0, session) },
                fetch: { await get($0, $1, session: session) }
            )
        }
    }

    /// New films and series, and the series that just received episodes — a
    /// long-owned series keeps its own old creation date, so the first query
    /// alone never brings it back. Same two queries as the widget. Each has its
    /// own deadline: a slow one does not cost the other.
    private static func fetchRecentlyAdded(session: Session) async -> [Item]? {
        @Sendable func latest(_ query: [String: String], limit: Int) async -> [Item]? {
            // `/Items/Latest` answers with a bare array, not the envelope.
            await get("/Items/Latest", query.merging([
                "limit": String(queryLimit(limit, session)), "fields": TopShelfCarousel.fields
            ]) { $1 }, session: session)
            .flatMap { try? JSONDecoder().decode([Item].self, from: $0) }
            .map { passingCap($0, session) }
        }
        async let shows = TopShelfCarousel.within(secondaryBudget) {
            await latest(["includeItemTypes": "Episode", "groupItems": "true"], limit: 4)
        }
        async let titles = TopShelfCarousel.within(secondaryBudget) {
            await latest(["includeItemTypes": "Movie,Series"], limit: TopShelfCarousel.limit)
        }
        return await TopShelfCarousel.recentlyAdded(shows: shows, titles: titles)
    }

    /// These URLs are handed to `TVTopShelfCarouselItem.setImageURL`, i.e. the
    /// SYSTEM fetches them, so no header can ride along — and none is needed:
    /// `GET /Items/{id}/Images/{type}` carries no `[Authorize]` on any supported
    /// server (verified 10.9 → 12.0), which is why the app's own posters load
    /// with no auth at all. The `ApiKey` this used to append bought nothing and
    /// put a non-expiring token in PineBoard's cache and in every reverse-proxy
    /// access log on each shelf refresh (audit 2026-09-22, S5).
    ///
    /// For the system, built on the PUBLIC URL even at home (`makeContent` gets
    /// the undialled session): no delegate reaches the system's fetch, so a self-signed LAN
    /// certificate would blank artwork the public address serves.
    static func imageURL(session: Session, artwork: TopShelfCarousel.Artwork, maxWidth: Int, maxHeight: Int? = nil) -> URL? {
        guard var comps = URLComponents(url: session.serverURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = endpointPath("/Items/\(artwork.itemId)/Images/\(artwork.type)", serverURL: session.serverURL)
        comps.queryItems = [
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "90")
        ] + (maxHeight.map { [URLQueryItem(name: "maxHeight", value: String($0))] } ?? [])
        return comps.url
    }
}

private extension Duration {
    var milliseconds: Int { Int(self / .milliseconds(1)) }
}

/// Sets the request path while preserving the server's base path (a server
/// hosted at `https://host/jellyfin` would otherwise lose `/jellyfin` and
/// 404). Mirrors `URLComponents.setEndpointPath` in CinemaxKit — kept in
/// sync manually because this extension can't link the package.
private func endpointPath(_ endpoint: String, serverURL: URL) -> String {
    let base = serverURL.path
    if base.isEmpty || base == "/" { return endpoint }
    let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
    return trimmed + endpoint
}
