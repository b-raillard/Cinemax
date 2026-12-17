import Foundation
import Get
import JellyfinAPI
import OSLog

private let liveTvAdminLogger = Logger(subsystem: "com.cinemax", category: "LiveTvAdmin")

extension JellyfinAPIClient {
    // MARK: - Devices

    public func getDevices() async throws -> [DeviceInfoDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getDevices())
        return response.value.items ?? []
    }

    public func deleteDevice(id: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.deleteDevice(id: [id]))
    }

    // MARK: - Admin

    public func getUserByID(id: String) async throws -> UserDto {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getUserByID(userID: id))
        return response.value
    }

    public func createUserByName(name: String, password: String?) async throws -> UserDto {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let body = CreateUserByName(name: name, password: password)
        let response = try await client.send(Paths.createUserByName(body))
        return response.value
    }

    public func updateUser(id: String, user: UserDto) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.updateUser(userID: id, user))
    }

    public func updateUserPolicy(id: String, policy: UserPolicy) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.updateUserPolicy(userID: id, policy))
    }

    public func updateUserPassword(id: String, newPassword: String, resetPassword: Bool) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        // Admin-as-another-user password resets don't require the target user's
        // current password — the server trusts the admin's session, so we send
        // only `newPw` (and `resetPassword` to clear without setting a new one).
        let body = UpdateUserPassword(
            currentPassword: nil,
            currentPw: nil,
            isResetPassword: resetPassword,
            newPw: resetPassword ? nil : newPassword
        )
        _ = try await client.send(Paths.updateUserPassword(userID: id, body))
    }

    public func deleteUser(id: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.deleteUser(userID: id))
    }

    public func getMediaFolders() async throws -> [BaseItemDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getMediaFolders())
        return response.value.items ?? []
    }

    public func getActivityLogEntries(startIndex: Int, limit: Int, minDate: Date?) async throws -> (entries: [ActivityLogEntry], total: Int) {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetLogEntriesParameters(startIndex: startIndex, limit: limit, minDate: minDate)
        let response = try await client.send(Paths.getLogEntries(parameters: params))
        return (response.value.items ?? [], response.value.totalRecordCount ?? 0)
    }

    public func getSystemInfo() async throws -> SystemInfo {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getSystemInfo)
        return response.value
    }

    // MARK: - Plugins

    public func getInstalledPlugins() async throws -> [PluginInfo] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getPlugins)
        return response.value
    }

    public func enablePlugin(id: String, version: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.enablePlugin(pluginID: id, version: version))
    }

    public func disablePlugin(id: String, version: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.disablePlugin(pluginID: id, version: version))
    }

    public func uninstallPlugin(id: String, version: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.uninstallPluginByVersion(pluginID: id, version: version))
    }

    // MARK: - Plugin catalog

    public func getPluginCatalog() async throws -> [PackageInfo] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getPackages)
        return response.value
    }

    public func installPackage(name: String, assemblyGuid: String?, version: String?, repositoryURL: String?) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.InstallPackageParameters(
            assemblyGuid: assemblyGuid,
            version: version,
            repositoryURL: repositoryURL
        )
        _ = try await client.send(Paths.installPackage(name: name, parameters: params))
    }

    // MARK: - Scheduled tasks

    public func getScheduledTasks(includeHidden: Bool) async throws -> [TaskInfo] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        // `isHidden == false` requests visible-only; `nil` returns everything.
        let response = try await client.send(Paths.getTasks(isHidden: includeHidden ? nil : false))
        return response.value
    }

    public func startTask(id: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.startTask(taskID: id))
    }

    public func stopTask(id: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.stopTask(taskID: id))
    }

    // MARK: - Encoding options (named configuration)

    public func getEncodingOptions() async throws -> EncodingOptions {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getNamedConfiguration(key: "encoding"))
        return try JSONDecoder().decode(EncodingOptions.self, from: response.value)
    }

    public func updateEncodingOptions(_ options: EncodingOptions) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        // Round-trip through AnyJSON — SDK's named-configuration endpoint is
        // type-erased so we can't hand it an EncodingOptions directly.
        let data = try JSONEncoder().encode(options)
        let anyJSON = try JSONDecoder().decode(AnyJSON.self, from: data)
        _ = try await client.send(Paths.updateNamedConfiguration(key: "encoding", anyJSON))
    }

    // MARK: - Network configuration

    public func getNetworkConfiguration() async throws -> NetworkConfiguration {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getNamedConfiguration(key: "network"))
        return try JSONDecoder().decode(NetworkConfiguration.self, from: response.value)
    }

    public func updateNetworkConfiguration(_ config: NetworkConfiguration) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let data = try JSONEncoder().encode(config)
        let anyJSON = try JSONDecoder().decode(AnyJSON.self, from: data)
        _ = try await client.send(Paths.updateNamedConfiguration(key: "network", anyJSON))
    }

    // MARK: - Logs

    public func getServerLogs() async throws -> [LogFile] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getServerLogs)
        return response.value
    }

    public func getLogFileContents(name: String) async throws -> String {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getLogFile(name: name))
        return response.value
    }

    // MARK: - API keys
    //
    // We intentionally do not cache key responses (unlike resume/latest) — the
    // list is small, changes at admin speed, and we don't want stale revoked
    // keys lingering in memory longer than necessary.

    public func getApiKeys() async throws -> [AuthenticationInfo] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getKeys)
        return response.value.items ?? []
    }

    public func createApiKey(app: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.createKey(app: app))
    }

    public func revokeApiKey(key: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.revokeKey(key: key))
    }

    // MARK: - Live TV sources
    //
    // Uncached: the list changes at admin speed and is read right after a
    // change. Every change drops the `livetv-channels-` cache, whose 60 s
    // would otherwise hide the server's new channel list.

    public func getLiveTvSources() async throws -> [LiveTvSource] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getNamedConfiguration(key: "livetv"))
        // Only `TunerHosts` is decoded: a quirk anywhere else in the blob (a
        // listing provider's fields) must not blank the sources list.
        let options = try JSONDecoder().decode(LiveTvTunerHostsOnly.self, from: response.value)
        return (options.tunerHosts ?? []).compactMap(LiveTvSource.init(host:))
    }

    @discardableResult
    public func addLiveTvM3USource(url: String, name: String?, tunerCount: Int) async throws -> String? {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let body = LiveTvSourceRequest.m3u(url: url, name: name, tunerCount: tunerCount)
        let saved: TunerHostInfo
        do {
            saved = try await client.send(Paths.addTunerHost(body)).value
        } catch let Get.APIError.unacceptableStatusCode(code) where code == 400 || code == 404 || code == 500 {
            // The server reads the list during the POST: a missing file
            // answers 404, an unreachable address 500 (10.11, measured).
            throw JellyfinError.liveTvSourceUnreadable
        }
        cache.invalidate(prefix: "livetv-channels-")
        return saved.id.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func removeLiveTvSource(id: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.deleteTunerHost(id: id))
        cache.invalidate(prefix: "livetv-channels-")
    }

    // MARK: - Live TV guides
    //
    // Uncached like the sources. Every write drops what the guide feeds
    // (`invalidateLiveTvGuide`); the refresh it triggers on the server is
    // what actually changes the programmes, and the admin re-reads once it ends.

    public func getLiveTvGuides() async throws -> [LiveTvGuide] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getNamedConfiguration(key: "livetv"))
        return try LiveTvGuide.list(fromLiveTvConfiguration: response.value)
    }

    public func addLiveTvXmltvGuide(url: String) async throws -> LiveTvGuide {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let body = ListingsProviderInfo(enableAllTuners: true, path: url, type: "xmltv")
        let saved: ListingsProviderInfo
        do {
            saved = try await client.send(Paths.addListingProvider(
                parameters: Paths.AddListingProviderParameters(isValidateListings: true), body)).value
        } catch let Get.APIError.unacceptableStatusCode(code) where code == 400 || code == 404 || code == 500 {
            // `validateListings`: a missing server file answers 404 and is not
            // saved (10.11, measured); an address is saved without being read.
            throw JellyfinError.liveTvGuideUnreadable
        }
        invalidateLiveTvGuide()
        guard let id = saved.id, !id.isEmpty else { throw JellyfinError.malformedRecord }
        return LiveTvGuide(id: id, type: saved.type ?? "xmltv", path: saved.path ?? url)
    }

    public func removeLiveTvGuide(id: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.deleteListingProvider(id: id))
        invalidateLiveTvGuide()
    }

    public func getLiveTvGuideChannels(guideId: String) async throws -> LiveTvGuideChannels {
        guard let (client, serverURL) = getConnection(),
              var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)
        else { throw JellyfinError.notConnected }
        components.setEndpointPath("/LiveTv/ChannelMappingOptions", preservingBasePathOf: serverURL)
        components.queryItems = [URLQueryItem(name: "providerId", value: guideId)]
        guard let url = components.url else { throw JellyfinError.notConnected }
        var request = URLRequest(url: url)
        request.setValue(
            Self.mediaBrowserAuthorization(configuration: client.configuration, token: client.accessToken),
            forHTTPHeaderField: "Authorization")
        Self.applyAcceptLanguage(to: &request, languageCode: getPreferredLanguage())
        request.timeoutInterval = Self.guideChannelsTimeout
        let (data, response) = try await Self.guideChannelsSession.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            throw Self.guideChannelsError(status: status, notify: { self.notifyIfUnauthorized($0) })
        }
        let options = try JSONDecoder().decode(ChannelMappingOptionsDto.self, from: data)
        return LiveTvGuideChannels(options: options)
    }

    /// A mapping-options answer that is not a 2xx. Only the ORIGIN's own
    /// verdicts mean the server tried to read the guide and could not —
    /// 400, 404, 500 (10.11, measured 10/12: an address that refuses → 500
    /// in 20 ms; one that never answers → 500 after the server's own 100 s):
    /// `liveTvGuideUnreadable`, the add removes the guide. Anything else is
    /// NO verdict — a reverse proxy giving up while the server is still
    /// reading a large guide (Cloudflare 524 at 100 s, nginx 504 at 60 s),
    /// 408, 429, 502, 503, 52x… — an ordinary error: the guide is kept. A 401
    /// is the session, not the guide: the expiry flow is told.
    static func guideChannelsError(status: Int, notify: (Error) -> Void) -> Error {
        switch status {
        case 400, 404, 500:
            return JellyfinError.liveTvGuideUnreadable
        case 401:
            let error = JellyfinError.unauthorized
            notify(error)
            return error
        default:
            return Get.APIError.unacceptableStatusCode(status)
        }
    }

    /// Longer than the server's own 100 s read of a guide address that never
    /// answers, so the SERVER's verdict (an HTTP error) arrives instead of a
    /// client timeout that tells nothing.
    static let guideChannelsTimeout: TimeInterval = 120

    /// The mapping-options read's own session: the SDK client's resource
    /// timeout (60 s) would cut it before the server answers. Ephemeral,
    /// cache-less and trust-delegated like `playbackInfoSession`.
    private static let guideChannelsSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = guideChannelsTimeout
        config.timeoutIntervalForResource = guideChannelsTimeout + 10
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: ServerTrustDelegate.shared, delegateQueue: nil)
    }()

    public func linkLiveTvGuideChannels(
        guideId: String, links: [GuideChannelMatcher.Link]
    ) async throws -> LiveTvGuideLinkWrite.Outcome {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        // Read RIGHT BEFORE the write: the save replaces the guide's whole
        // entry, so mappings or settings changed meanwhile must be in it.
        let data = try await client.send(Paths.getNamedConfiguration(key: "livetv")).value
        let configuration = try JSONDecoder().decode(AnyJSON.self, from: data)
        guard let merge = LiveTvGuideLinkWrite.merged(configuration: configuration, guideId: guideId, links: links)
        else { throw JellyfinError.malformedRecord }
        guard merge.outcome.written > 0 else { return merge.outcome }
        // No `validateListings` / `validateLogin`: a Schedules Direct guide
        // would call its service, and nothing about the guide changes here.
        let request = Request<ListingsProviderInfo>(
            path: "/LiveTv/ListingProviders", method: "POST", body: merge.provider, id: "AddListingProvider")
        let saved = try await client.send(request).value
        invalidateLiveTvGuide()
        if saved.id?.lowercased() == guideId.lowercased() { return merge.outcome }
        // Removed between the read and the write: the server saved the entry
        // as a NEW guide (measured, 10.11). Taken back at once.
        if let savedId = saved.id, !savedId.isEmpty {
            do { _ = try await client.send(Paths.deleteListingProvider(id: savedId)) } catch {
                liveTvAdminLogger.error("Live TV guide link write: re-created guide not taken back: \(error, privacy: .public)")
            }
        }
        throw JellyfinError.malformedRecord
    }

    public func getScheduledTask(id: String) async throws -> TaskInfo {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        return try await client.send(Paths.getTask(taskID: id)).value
    }

    // MARK: - Metadata editor

    public func updateItem(id: String, item: BaseItemDto) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.updateItem(itemID: id, item))
        // Invalidate cached item queries — stale data after a metadata edit
        // is misleading (renamed titles staying renamed only in memory, etc.).
        cache.clear()
    }

    public func refreshItem(
        id: String,
        metadataMode: MetadataRefreshMode,
        imageMode: MetadataRefreshMode,
        replaceAllMetadata: Bool,
        replaceAllImages: Bool
    ) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.RefreshItemParameters(
            metadataRefreshMode: metadataMode,
            imageRefreshMode: imageMode,
            isReplaceAllMetadata: replaceAllMetadata,
            isReplaceAllImages: replaceAllImages
        )
        _ = try await client.send(Paths.refreshItem(itemID: id, parameters: params))
        cache.clear()
    }

    public func deleteItem(id: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.deleteItem(itemID: id))
        cache.clear()
    }

    /// Artwork the metadata providers offer for this item, ranked for display.
    ///
    /// Deliberately **uncached**: its one caller is the picker the user just
    /// opened to choose an image, so serving a stale list is exactly wrong —
    /// and it is an explicit admin action, not a hot path.
    ///
    /// Returns scalars (`RemoteImageCandidate`), never the SDK's
    /// `RemoteImageInfo`, so the result can cross to the `@MainActor` picker
    /// without a region transfer — same discipline as `LibraryAPI.fetchUserData`.
    public func getRemoteImages(
        itemId: String,
        type: JellyfinAPI.ImageType,
        includeAllLanguages: Bool,
        limit: Int,
        preferredLanguage: String?
    ) async throws -> [RemoteImageCandidate] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetRemoteImagesParameters(
            type: type,
            startIndex: 0,
            limit: limit,
            isIncludeAllLanguages: includeAllLanguages
        )
        let response = try await client.send(Paths.getRemoteImages(itemID: itemId, parameters: params))
        let candidates = (response.value.images ?? []).map { info in
            RemoteImageCandidate(
                url: info.url ?? "",
                thumbnailURL: info.thumbnailURL,
                providerName: info.providerName,
                language: info.language,
                width: info.width,
                height: info.height,
                communityRating: info.communityRating,
                voteCount: info.voteCount
            )
        }
        return RemoteImageCatalog.rank(candidates, preferredLanguage: preferredLanguage)
    }

    public func downloadRemoteImage(itemId: String, type: JellyfinAPI.ImageType, imageURL: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.downloadRemoteImage(itemID: itemId, type: type, imageURL: imageURL))
        cache.clear()
    }

    public func deleteItemImage(id: String, type: JellyfinAPI.ImageType, index: Int?) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        // SDK path takes imageType as String (the wire format is the raw value).
        if let index {
            _ = try await client.send(Paths.deleteItemImageByIndex(itemID: id, imageType: type.rawValue, imageIndex: index))
        } else {
            _ = try await client.send(Paths.deleteItemImage(itemID: id, imageType: type.rawValue))
        }
        cache.clear()
    }

    public func searchRemoteMovies(query: MovieInfoRemoteSearchQuery) async throws -> [RemoteSearchResult] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getMovieRemoteSearchResults(query))
        return response.value
    }

    public func searchRemoteSeries(query: SeriesInfoRemoteSearchQuery) async throws -> [RemoteSearchResult] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getSeriesRemoteSearchResults(query))
        return response.value
    }

    public func applyRemoteSearchResult(itemId: String, result: RemoteSearchResult, replaceAllImages: Bool) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.applySearchCriteria(itemID: itemId, isReplaceAllImages: replaceAllImages, result))
        cache.clear()
    }
}

/// `TunerHosts` alone out of the server's `livetv` configuration.
private struct LiveTvTunerHostsOnly: Decodable {
    let tunerHosts: [TunerHostInfo]?

    enum CodingKeys: String, CodingKey {
        case tunerHosts = "TunerHosts"
    }
}
