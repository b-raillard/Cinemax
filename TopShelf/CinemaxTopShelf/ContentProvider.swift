import TVServices
import Foundation
import OSLog
import Security

private let logger = Logger(subsystem: "com.cinemax", category: "TopShelf")

// Apple TV Top Shelf: a full-screen carousel above the app icon when the app
// sits in the dock's top row — titles in progress, then next up, then recently
// added. Reads the session snapshot the app publishes to the shared Keychain
// access group (`ExtensionSessionBridge` in CinemaxKit — keep the service /
// account / group / JSON shape in sync; the extension stays dependency-free),
// then runs the queries; what is shown and said is `TopShelfCarousel`'s. Item
// artwork is served straight off the Jellyfin image endpoints (the system
// fetches the URLs itself), and both buttons of an item deep-link via
// cinemax://item/{id}: there is no play link, on purpose (`Shared/Intents/CLAUDE.md`).
/// Stable ObjC name: `NSExtensionPrincipalClass` resolution of Swift
/// module-qualified names ("CinemaxTopShelf.ContentProvider") proved flaky
/// here — the extension process launched and exited within ~60ms without
/// ever instantiating the provider. `@objc(ContentProvider)` + the plain
/// class name in Info.plist removes the demangling dependency entirely.
@objc(ContentProvider)
final class ContentProvider: TVTopShelfContentProvider {
    override init() {
        super.init()
        logger.info("TopShelf ▸ ContentProvider instantiated")
    }

    private struct Session: Codable, Sendable {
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
    }

    private typealias Item = TopShelfCarousel.Item

    private struct ItemsResponse: Decodable, Sendable {
        let items: [Item]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    /// Wraps the framework's non-Sendable completion so it can cross into the
    /// fetch Task (`@unchecked Sendable` box around a once-called handler). Safe:
    /// the handler is invoked exactly once, and TVServices documents no queue
    /// affinity for it.
    private final class HandlerBox: @unchecked Sendable {
        let call: ((any TVTopShelfContent)?) -> Void
        init(call: @escaping ((any TVTopShelfContent)?) -> Void) {
            self.call = call
        }
    }

    // Completion-based override (not the async variant): `TVTopShelfContent`
    // isn't Sendable, so returning it from a nonisolated async override trips
    // strict concurrency. Content is built and handed off inside one Task region.
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        let handler = HandlerBox(call: completionHandler)
        Task { await ContentProvider.run(handler: handler) }
    }

    private static func run(handler: HandlerBox) async {
        logger.info("TopShelf ▸ loadTopShelfContent invoked")
        guard let session = readSession() else {
            logger.error("TopShelf ▸ no session snapshot in the shared Keychain group (app not opened since install, or keychain-access-group not shared)")
            // No session snapshot visible from the extension. Either the app
            // hasn't been opened since install, or the shared
            // keychain-access-group isn't provisioned (each side then
            // writes/reads its own private items). A diagnostic tile beats a
            // silent static image.
            handler.call(diagnosticContent(
                fr: "Ouvrez JellyGlass pour activer cette rangée",
                en: "Open JellyGlass to enable this row",
                de: "Öffne JellyGlass, um diese Reihe zu aktivieren"
            ))
            return
        }
        logger.info("TopShelf ▸ session ok host=\(session.serverURL.host() ?? "?", privacy: .public)")
        // « At home, the LAN first » for the queries. The shelf IMAGES keep
        // the public URL (`session`): the system fetches them from
        // `setImageURL`, which no delegate reaches, so a self-signed LAN
        // certificate would blank artwork the public address serves today.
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
        deliver(
            TopShelfCarousel.outcome(inProgress: inProgress, nextUp: nextUp, recentlyAdded: recentlyAdded),
            session: session,
            handler: handler
        )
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
            localPinnedCertificateSHA256: stored.localPinnedCertificateSHA256
        )
        return dialed
    }

    /// Synchronous tail: builds the (non-Sendable) shelf content and hands it
    /// to the framework callback in one region the isolation checker accepts.
    private static func deliver(_ outcome: TopShelfCarousel.Outcome, session: Session, handler: HandlerBox) {
        switch outcome {
        case .unreachable:
            // Session OK but the server didn't answer (network / auth / TLS).
            handler.call(diagnosticContent(
                fr: "Serveur Jellyfin inaccessible",
                en: "Jellyfin server unreachable",
                de: "Jellyfin-Server nicht erreichbar"
            ))
        case .nothing:
            // Genuinely nothing to show — the static image is correct.
            handler.call(nil)
        case .titles(let entries):
            handler.call(makeContent(entries: entries, session: session))
        }
    }

    /// Single text-only tile naming the failing branch — selecting it opens
    /// the app. Visible only while the shelf is broken/un-activated.
    private static func diagnosticContent(fr: String, en: String, de: String) -> any TVTopShelfContent {
        let item = TVTopShelfSectionedItem(identifier: "cinemax.diagnostic")
        item.title = localized(fr: fr, en: en, de: de)
        item.imageShape = .square
        if let url = URL(string: "cinemax://home") {
            item.displayAction = TVTopShelfAction(url: url)
        }
        let section = TVTopShelfItemCollection(items: [item])
        section.title = "JellyGlass"
        return TVTopShelfSectionedContent(sections: [section])
    }

    private static func makeContent(entries: [TopShelfCarousel.Entry], session: Session) -> any TVTopShelfContent {
        let items = entries.map { entry -> TVTopShelfCarouselItem in
            let item = entry.item
            let shelf = TVTopShelfCarouselItem(identifier: item.id)
            shelf.contextTitle = TopShelfCarousel.contextTitle(entry, language)
            shelf.title = TopShelfCarousel.title(item)
            shelf.summary = TopShelfCarousel.summary(item)
            shelf.genre = TopShelfCarousel.genre(item)
            shelf.duration = TopShelfCarousel.duration(item)
            shelf.creationDate = TopShelfCarousel.creationDate(item)
            shelf.mediaOptions = mediaOptions(TopShelfCarousel.quality(item))
            if let artwork = TopShelfCarousel.artwork(for: item) {
                // `maxWidth` never enlarges: a 1920 px backdrop is served as it
                // is to both scales (measured, 10.11).
                for (traits, width) in [(TVTopShelfItem.ImageTraits.screenScale1x, 1920), (.screenScale2x, 3840)] {
                    shelf.setImageURL(imageURL(session: session, artwork: artwork, maxWidth: width), for: traits)
                }
            }
            if let deepLink = URL(string: "cinemax://item/\(item.id)") {
                shelf.displayAction = TVTopShelfAction(url: deepLink)
                shelf.playAction = TVTopShelfAction(url: deepLink)
            }
            return shelf
        }
        return TVTopShelfCarouselContent(style: .details, items: items)
    }

    private static func mediaOptions(_ quality: TopShelfCarousel.Quality) -> TVTopShelfCarouselItem.MediaOptions {
        var options: TVTopShelfCarouselItem.MediaOptions = []
        switch quality.resolution {
        case .highDefinition: options.insert(.videoResolutionHD)
        case .ultraHD: options.insert(.videoResolution4K)
        case nil: break
        }
        switch quality.range {
        case .hdr: options.insert(.videoColorSpaceHDR)
        case .dolbyVision: options.insert(.videoColorSpaceDolbyVision)
        case nil: break
        }
        if quality.atmos { options.insert(.audioDolbyAtmos) }
        return options
    }

    private static var language: TopShelfCarousel.Language { .init(preferred: Locale.preferredLanguages) }

    private static func localized(fr: String, en: String, de: String) -> String {
        language.text(fr: fr, en: en, de: de)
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
        // `ExtensionServerTrust` (`send(_:session:)`). The shelf IMAGES are
        // fetched by the system (`setImageURL`), which no delegate reaches: on
        // such a server the shelf lists its items but its artwork stays blank.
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

    /// One authenticated GET; nil = it failed (network / auth). No `ApiKey`
    /// query item — auth rides the Authorization header, so the token never
    /// lands in a URL log or cache key.
    private static func get(_ endpoint: String, _ query: [String: String], session: Session) async -> Data? {
        guard var comps = URLComponents(url: session.serverURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = endpointPath(endpoint, serverURL: session.serverURL)
        comps.queryItems = [URLQueryItem(name: "userId", value: session.userId)]
            + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("MediaBrowser Token=\(session.accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await send(request, session: session),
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
    /// Built on the PUBLIC URL even at home (`run` passes the undialled
    /// session): no delegate reaches the system's fetch, so a self-signed LAN
    /// certificate would blank artwork the public address serves.
    private static func imageURL(session: Session, artwork: TopShelfCarousel.Artwork, maxWidth: Int) -> URL? {
        guard var comps = URLComponents(url: session.serverURL, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = endpointPath("/Items/\(artwork.itemId)/Images/\(artwork.type)", serverURL: session.serverURL)
        comps.queryItems = [
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "90")
        ]
        return comps.url
    }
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
