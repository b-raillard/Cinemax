import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

// MARK: - Mock API Client

final class MockAPIClient: APIClientProtocol, @unchecked Sendable {

    // MARK: - UserPreferencesAPI

    /// Keyed `"\(userId ?? "me")|\(id)|\(client)"`.
    var displayPreferences: [String: DisplayPreferencesDto] = [:]
    private(set) var updateDisplayPreferencesCalls: [(id: String, client: String, userId: String?, prefs: DisplayPreferencesDto)] = []

    private func displayPreferencesKey(_ id: String, _ client: String, _ userId: String?) -> String {
        "\(userId ?? "me")|\(id)|\(client)"
    }

    /// Runs inside every `getDisplayPreferences` before it answers, so a test
    /// can hold a read open with a `TestLatch` (the Seerr session's generations).
    var onGetDisplayPreferences: (@Sendable () async -> Void)?
    /// The id of every entity read, in order.
    private(set) var displayPreferencesReads: [String] = []

    func getDisplayPreferences(id: String, client: String, userId: String?) async throws -> DisplayPreferencesDto {
        recordLock.withLock { displayPreferencesReads.append(id) }
        if let hook = recordLock.withLock({ onGetDisplayPreferences }) { await hook() }
        return recordLock.withLock { displayPreferences[displayPreferencesKey(id, client, userId)] }
            ?? DisplayPreferencesDto(client: client, id: id)
    }

    /// Runs at the head of every `updateDisplayPreferences` (with the user id),
    /// so a test can hold a write open.
    var onUpdateDisplayPreferences: (@Sendable (String?) async -> Void)?
    /// Users whose `updateDisplayPreferences` throws.
    var failingUpdateUserIds: Set<String> = []

    func updateDisplayPreferences(_ prefs: DisplayPreferencesDto, id: String, client: String, userId: String?) async throws {
        if let hook = recordLock.withLock({ onUpdateDisplayPreferences }) { await hook(userId) }
        if let userId, recordLock.withLock({ failingUpdateUserIds.contains(userId) }) {
            throw URLError(.cannotConnectToHost)
        }
        recordLock.withLock {
            displayPreferences[displayPreferencesKey(id, client, userId)] = prefs
            updateDisplayPreferencesCalls.append((id, client, userId, prefs))
        }
    }

    // MARK: - Call tracking

    /// Serializes every mutation of the call-recording state below. View
    /// models fan out concurrent TaskGroup calls into this mock (Home
    /// phase-1, the genre-row chunk-of-6, the season-episode dedupe), and an
    /// unsynchronized `Array.append` / `+= 1` from parallel tasks corrupts
    /// the heap — intermittent SIGSEGV in `Array.append` mid-suite. Tests
    /// READ the recorded state only after awaiting the work (task joins give
    /// happens-before), so locking the writes is sufficient.
    private let recordLock = NSLock()

    var connectCalled = false
    var authenticateCalled = false
    var reconnectCalled = false

    // MARK: - Stubs

    var stubbedServerInfo = ServerInfo(name: "Mock Server", serverID: "mock-id", version: "10.0.0", url: URL(string: "http://localhost:8096")!)
    var stubbedSession = UserSession(userID: "user1", username: "Test User", accessToken: "mock-token", serverID: "mock-id")
    var stubbedResumeItems: [BaseItemDto] = []
    var stubbedLatestItems: [BaseItemDto] = []
    /// What a `getItems` carrying `tags` answers (the season row's keywords).
    var stubbedTaggedItems: [BaseItemDto] = []
    var stubbedSearchResults: [BaseItemDto] = []
    var stubbedPersonResults: [BaseItemDto] = []
    var stubbedItems: [BaseItemDto] = []
    var stubbedTotalCount = 0
    var stubbedGenres: [String] = []
    var stubbedUserViews: [BaseItemDto] = []

    /// Called by `getEpisodes(seriesId:seasonId:userId:)` when set, so tests can
    /// inject per-season delays or cancellation-sensitive behavior. Falls back to
    /// an empty array when nil.
    var getEpisodesHandler: (@Sendable (String) async throws -> [BaseItemDto])?

    /// Called by `searchItems(userId:searchTerm:limit:)` when set, so tests can
    /// inject cancellation-sensitive delays. Falls back to `stubbedSearchResults`.
    var searchItemsHandler: (@Sendable (String) async throws -> [BaseItemDto])?

    /// Called by `searchPersons(userId:searchTerm:limit:)` when set, so a test
    /// can fail the person fetch independently of the title fetch. Falls back to
    /// `stubbedPersonResults`.
    var searchPersonsHandler: (@Sendable (String) async throws -> [BaseItemDto])?

    /// Called by `getItems(...)` when set, keyed on `startIndex`, so pagination
    /// tests can return a different page per call. Falls back to the flat
    /// `stubbedItems`/`stubbedTotalCount` pair when nil.
    var getItemsHandler: (@Sendable (Int?) async throws -> ([BaseItemDto], Int))?

    // MARK: - Error control

    var shouldThrow = false
    var stubbedError: Error = MockError.genericFailure

    // MARK: - APIClientProtocol

    /// Holds `connectToServer` open (the handshake of `beginReLogin`) until
    /// opened — the race window, never a sleep.
    var connectGate: TestLatch?

    /// One `connectToServer(url:dialURL:)` call: the identity and the route dialled.
    struct ConnectCall: Equatable {
        let url: URL
        let dialURL: URL?
    }

    /// Every `connectToServer(url:dialURL:)` the code performed, in order.
    private(set) var connectCalls: [ConnectCall] = []

    func connectToServer(url: URL, dialURL: URL?) async throws -> ServerInfo {
        recordLock.withLock { connectCalls.append(ConnectCall(url: url, dialURL: dialURL)) }
        // Gate, throw and identity reset stay in the one-argument handshake.
        let info = try await connectToServer(url: url)
        recordLock.withLock { self.dialURL = dialURL }
        return info
    }

    /// Answers `connectToServer(url:)` per URL when set (the scheme-less
    /// https → http retry), instead of the uniform `shouldThrow`.
    var connectHandler: (@Sendable (URL) async throws -> ServerInfo)?

    /// Every URL `connectToServer(url:)` was asked for, in order.
    private(set) var connectedURLs: [URL] = []

    func connectToServer(url: URL) async throws -> ServerInfo {
        recordLock.withLock {
            connectCalled = true
            connectedURLs.append(url)
        }
        await connectGate?.wait()
        if let connectHandler {
            let info = try await connectHandler(url)
            recordLock.withLock {
                identityURL = url
                dialURL = nil
            }
            return info
        }
        if shouldThrow { throw stubbedError }
        // The real client's contract: the identity moves, the dial resets.
        recordLock.withLock {
            identityURL = url
            dialURL = nil
        }
        return stubbedServerInfo
    }

    /// The version a `fetchServerInfo` teaches the client, as the real one does.
    var versionTaughtByServerInfo: ServerVersion?
    /// Holds `fetchServerInfo`'s answer back while set and closed.
    var serverInfoLatch: TestLatch?
    func fetchServerInfo() async throws -> ServerInfo {
        await serverInfoLatch?.wait()
        if shouldThrow { throw stubbedError }
        if let versionTaughtByServerInfo { recordLock.withLock { learnedVersion = versionTaughtByServerInfo } }
        return stubbedServerInfo
    }

    /// Every `reconnect` the code performed, in order — the multi-server switch
    /// tests assert both the count (one commit, not a storm) and the target.
    private(set) var reconnectedURLs: [URL] = []
    private(set) var reconnectedTokens: [String] = []

    /// The version the "client" currently knows. Mirrors the real client's
    /// contract: a reconnect onto a DIFFERENT URL forgets it.
    var learnedVersion: ServerVersion?
    func knownServerVersion() -> ServerVersion? { recordLock.withLock { learnedVersion } }

    /// Every `setDialURL` the code performed, in order (`nil` = back to the
    /// identity).
    private(set) var dialURLs: [URL?] = []
    /// The dial URL in force: the last `setDialURL`, reset by `reconnect` —
    /// the real client's contract.
    private var dialURL: URL?

    func setDialURL(_ dialURL: URL?) {
        recordLock.withLock {
            dialURLs.append(dialURL)
            self.dialURL = dialURL
        }
    }

    func currentDialURL() -> URL? { recordLock.withLock { dialURL } }

    /// The server the "client" is on: the last `reconnect` / `connectToServer`.
    private(set) var identityURL: URL?
    /// Every identity-bound dial the client REFUSED (another server, or no
    /// connection) — the real client's `setDialURL(_:forIdentity:)` contract.
    private(set) var refusedDialURLs: [URL?] = []

    func setDialURL(_ dialURL: URL?, forIdentity identity: URL) {
        recordLock.withLock {
            guard let current = identityURL,
                  ServerURLNormalizer.dedupKey(current) == ServerURLNormalizer.dedupKey(identity) else {
                refusedDialURLs.append(dialURL)
                return
            }
            dialURLs.append(dialURL)
            self.dialURL = dialURL
        }
    }

    func reconnect(url: URL, accessToken: String) {
        recordLock.withLock {
            dialURL = nil
            identityURL = url
            if reconnectedURLs.last != url { learnedVersion = nil }
            reconnectCalled = true
            reconnectedURLs.append(url)
            reconnectedTokens.append(accessToken)
        }
    }

    func authenticate(username: String, password: String) async throws -> UserSession {
        recordLock.withLock { authenticateCalled = true }
        if shouldThrow { throw stubbedError }
        return stubbedSession
    }

    var stubbedValidity: SessionValidity = .valid
    var validateSessionDelayMs: UInt64 = 0
    private(set) var validateSessionCallCount = 0
    func validateSession() async -> SessionValidity {
        recordLock.withLock { validateSessionCallCount += 1 }
        if validateSessionDelayMs > 0 {
            try? await Task.sleep(nanoseconds: validateSessionDelayMs * 1_000_000)
        }
        return stubbedValidity
    }

    var stubbedQuickConnectEnabled = false
    /// Thrown by `isQuickConnectEnabled` when set: the probe did not get through.
    var quickConnectEnabledError: (any Error)?
    func isQuickConnectEnabled() async throws -> Bool {
        if let quickConnectEnabledError { throw quickConnectEnabledError }
        return stubbedQuickConnectEnabled
    }
    func initiateQuickConnect() async throws -> QuickConnectRequest {
        if shouldThrow { throw stubbedError }
        return QuickConnectRequest(code: "123456", secret: "secret")
    }
    /// Called by `quickConnectAuthorized(secret:)` when set, with the 1-based
    /// poll index, so tests can throw for the first N polls (transient-failure
    /// resilience). Falls back to an immediate `true`.
    var quickConnectAuthorizedHandler: (@Sendable (Int) async throws -> Bool)?
    private var pollCount = 0
    /// Lock-guarded on READ too (unlike the other counters): the Quick Connect
    /// tests poll it live from the main actor while the VM's poll Task is still
    /// writing it, so "read only after awaiting the work" doesn't apply here.
    var quickConnectPollCount: Int { recordLock.withLock { pollCount } }
    func quickConnectAuthorized(secret: String) async throws -> Bool {
        let index = recordLock.withLock { () -> Int in
            pollCount += 1
            return pollCount
        }
        if let quickConnectAuthorizedHandler {
            return try await quickConnectAuthorizedHandler(index)
        }
        return true
    }
    func authenticateWithQuickConnect(secret: String) async throws -> UserSession {
        if shouldThrow { throw stubbedError }
        return stubbedSession
    }
    private(set) var authorizeQuickConnectCalls: [String] = []
    var stubbedAuthorizeQuickConnectResult = true
    func authorizeQuickConnect(code: String) async throws -> Bool {
        recordLock.withLock { authorizeQuickConnectCalls.append(code) }
        if shouldThrow { throw stubbedError }
        return stubbedAuthorizeQuickConnectResult
    }

    func getPublicUsers() async throws -> [UserDto] { [] }
    /// The administrator's user list (`getUsers`).
    var stubbedUsers: [UserDto] = []
    var getUsersError: (any Error)?
    func getUsers() async throws -> [UserDto] {
        if let error = recordLock.withLock({ getUsersError }) { throw error }
        return recordLock.withLock { stubbedUsers }
    }
    var stubbedActiveSessions: [SessionInfoDto] = []
    /// What the age cap leaves of « En direct »; everything by default.
    var titlesPassingAgeCapHandler: (@Sendable ([BaseItemDto]) throws -> [BaseItemDto])?
    func titlesPassingAgeCap(_ items: [BaseItemDto], userId: String) async throws -> [BaseItemDto] {
        try titlesPassingAgeCapHandler?(items) ?? items
    }
    /// Fails `/Sessions` alone, the rest of the mock answering normally.
    var activeSessionsError: (any Error)?
    /// Every `getActiveSessions` call's `controllableByUserId`, in order —
    /// `nil` entries are the unfiltered (admin) shape.
    private(set) var activeSessionsQueries: [String?] = []
    /// Holds `getActiveSessions` open until opened — keeps Home's phase 2 in
    /// flight (« En direct ») so a test can see a reload return before it.
    var activeSessionsGate: TestLatch?

    func getActiveSessions(activeWithinSeconds: Int, controllableByUserId: String?) async throws -> [SessionInfoDto] {
        recordLock.withLock { activeSessionsQueries.append(controllableByUserId) }
        if let activeSessionsGate { await activeSessionsGate.wait() }
        if shouldThrow { throw stubbedError }
        if let error = recordLock.withLock({ activeSessionsError }) { throw error }
        return stubbedActiveSessions
    }
    func getDevices() async throws -> [DeviceInfoDto] { [] }
    func deleteDevice(id: String) async throws {}

    // MARK: - Remote control ("Play on…")

    var stubbedControllableSessions: [SessionInfoDto] = []
    var controllableSessionsError: Error?
    private(set) var controllableSessionsCallCount = 0
    /// Every `playOnSession` call, in order. Read the fields individually — the
    /// tuple isn't `Equatable`.
    private(set) var playOnSessionCalls: [(sessionId: String, itemIds: [String], startPositionTicks: Int?, mediaSourceId: String?)] = []
    var playOnSessionError: Error?

    func getControllableSessions(userId: String, cached: Bool) async throws -> [SessionInfoDto] {
        recordLock.withLock { controllableSessionsCallCount += 1 }
        if let controllableSessionsError { throw controllableSessionsError }
        return stubbedControllableSessions
    }

    func playOnSession(
        sessionId: String,
        itemIds: [String],
        startPositionTicks: Int?,
        mediaSourceId: String?
    ) async throws {
        recordLock.withLock {
            playOnSessionCalls.append((sessionId, itemIds, startPositionTicks, mediaSourceId))
        }
        if let playOnSessionError { throw playOnSessionError }
    }

    /// « Reprendre ici »: the stop and the message sent to the source, in order
    /// (`"message:<session>:<text>"`, `"stop:<session>"`).
    private(set) var handoffCalls: [String] = []
    var stopSessionError: Error?

    func stopSession(sessionId: String) async throws {
        recordLock.withLock { handoffCalls.append("stop:\(sessionId)") }
        if let stopSessionError { throw stopSessionError }
    }

    func sendMessage(sessionId: String, header: String, text: String, timeoutMs: Int?) async throws {
        recordLock.withLock { handoffCalls.append("message:\(sessionId):\(text)") }
    }

    // MARK: - Admin

    var stubbedUserByID: UserDto = UserDto()
    var stubbedCreatedUser: UserDto = UserDto()
    var stubbedMediaFolders: [BaseItemDto] = []
    var stubbedActivityLogEntries: [ActivityLogEntry] = []
    var stubbedActivityLogTotal: Int = 0
    var stubbedSystemInfo: SystemInfo = SystemInfo()

    /// Called by `getUserByID(id:)` when set, with the id asked for, so a test
    /// can answer per account and hold one answer open (a late refresh).
    /// Falls back to `stubbedUserByID`.
    var getUserByIDHandler: (@Sendable (String) async throws -> UserDto)?

    func getUserByID(id: String) async throws -> UserDto {
        if shouldThrow { throw stubbedError }
        if let getUserByIDHandler { return try await getUserByIDHandler(id) }
        return stubbedUserByID
    }
    func createUserByName(name: String, password: String?) async throws -> UserDto {
        if shouldThrow { throw stubbedError }
        return stubbedCreatedUser
    }
    func updateUser(id: String, user: UserDto) async throws {
        if shouldThrow { throw stubbedError }
    }
    /// Every policy `updateUserPolicy` was asked to write, in order.
    private(set) var updatedUserPolicies: [UserPolicy] = []
    func updateUserPolicy(id: String, policy: UserPolicy) async throws {
        if shouldThrow { throw stubbedError }
        updatedUserPolicies.append(policy)
    }
    func updateUserPassword(id: String, newPassword: String, resetPassword: Bool) async throws {
        if shouldThrow { throw stubbedError }
    }
    func deleteUser(id: String) async throws {
        if shouldThrow { throw stubbedError }
    }
    func getMediaFolders() async throws -> [BaseItemDto] {
        if shouldThrow { throw stubbedError }
        return stubbedMediaFolders
    }
    func getActivityLogEntries(startIndex: Int, limit: Int, minDate: Date?) async throws -> (entries: [ActivityLogEntry], total: Int) {
        if shouldThrow { throw stubbedError }
        return (stubbedActivityLogEntries, stubbedActivityLogTotal)
    }
    func getSystemInfo() async throws -> SystemInfo {
        if shouldThrow { throw stubbedError }
        return stubbedSystemInfo
    }

    // MARK: - Admin P2

    var stubbedPlugins: [PluginInfo] = []
    var stubbedPackages: [PackageInfo] = []
    var stubbedTasks: [TaskInfo] = []
    var stubbedEncodingOptions: EncodingOptions = EncodingOptions()

    func getInstalledPlugins() async throws -> [PluginInfo] {
        if shouldThrow { throw stubbedError }
        return stubbedPlugins
    }
    func enablePlugin(id: String, version: String) async throws {
        if shouldThrow { throw stubbedError }
    }
    func disablePlugin(id: String, version: String) async throws {
        if shouldThrow { throw stubbedError }
    }
    func uninstallPlugin(id: String, version: String) async throws {
        if shouldThrow { throw stubbedError }
    }
    func getPluginCatalog() async throws -> [PackageInfo] {
        if shouldThrow { throw stubbedError }
        return stubbedPackages
    }
    func installPackage(name: String, assemblyGuid: String?, version: String?, repositoryURL: String?) async throws {
        if shouldThrow { throw stubbedError }
    }
    /// Per-call scripting of `getScheduledTasks` (0-based call index): call N
    /// suspends on `scheduledTasksGates[N]` when set, then answers.
    var scheduledTasksGates: [Int: TestLatch] = [:]
    private(set) var scheduledTasksCallCount = 0

    func getScheduledTasks(includeHidden: Bool) async throws -> [TaskInfo] {
        if shouldThrow { throw stubbedError }
        let gate = recordLock.withLock {
            defer { scheduledTasksCallCount += 1 }
            return scheduledTasksGates[scheduledTasksCallCount]
        }
        if let gate { await gate.wait() }
        return stubbedTasks
    }
    func startTask(id: String) async throws {
        if shouldThrow { throw stubbedError }
        recordLock.withLock { startedTaskIds.append(id) }
    }
    func stopTask(id: String) async throws {
        if shouldThrow { throw stubbedError }
    }
    func getEncodingOptions() async throws -> EncodingOptions {
        if shouldThrow { throw stubbedError }
        return stubbedEncodingOptions
    }
    func updateEncodingOptions(_ options: EncodingOptions) async throws {
        if shouldThrow { throw stubbedError }
    }

    // MARK: - Admin P3a (Network / Logs / API Keys)

    var stubbedNetworkConfiguration: NetworkConfiguration = NetworkConfiguration()
    var stubbedServerLogs: [LogFile] = []
    var stubbedLogFileContents: String = ""
    var stubbedApiKeys: [AuthenticationInfo] = []

    func getNetworkConfiguration() async throws -> NetworkConfiguration {
        if shouldThrow { throw stubbedError }
        return stubbedNetworkConfiguration
    }
    func updateNetworkConfiguration(_ config: NetworkConfiguration) async throws {
        if shouldThrow { throw stubbedError }
    }
    func getServerLogs() async throws -> [LogFile] {
        if shouldThrow { throw stubbedError }
        return stubbedServerLogs
    }
    func getLogFileContents(name: String) async throws -> String {
        if shouldThrow { throw stubbedError }
        return stubbedLogFileContents
    }
    func getApiKeys() async throws -> [AuthenticationInfo] {
        if shouldThrow { throw stubbedError }
        return stubbedApiKeys
    }
    func createApiKey(app: String) async throws {
        if shouldThrow { throw stubbedError }
        // Same shape as the server's own answer (see `AdminApiKeysViewModel.listable`).
        stubbedApiKeys.append(AuthenticationInfo(
            accessToken: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            appName: app, dateCreated: Date(), id: 0, isActive: false
        ))
    }
    func revokeApiKey(key: String) async throws {
        if shouldThrow { throw stubbedError }
    }

    // MARK: - Live TV (channels, programmes)

    var stubbedLiveChannels: [LiveChannel] = []
    /// Thrown by `getLiveTvChannels` when set (the other calls are unaffected).
    var liveChannelsError: Error?
    private(set) var liveChannelsCallCount = 0
    var stubbedAiringPrograms: [LiveProgramme] = []
    var airingProgramsError: Error?
    private(set) var airingProgramsCallCount = 0

    /// Runs inside every `getLiveTvChannels`, after it is counted and before it
    /// answers, so a test can hold the read open with a `TestLatch`.
    var onGetLiveTvChannels: (@Sendable () async -> Void)?

    /// Honours cancellation like a real request (NSURLErrorDomain -999), on
    /// entry and once the held read lets go: a read made from a cancelled
    /// task must fail here as it does against a server.
    func getLiveTvChannels(userId: String) async throws -> [LiveChannel] {
        let hook = recordLock.withLock {
            liveChannelsCallCount += 1
            return onGetLiveTvChannels
        }
        try Task.checkCancellation()
        if let hook { await hook() }
        try Task.checkCancellation()
        return try recordLock.withLock {
            if let liveChannelsError { throw liveChannelsError }
            return stubbedLiveChannels
        }
    }
    /// Every `invalidateLiveTvChannels` call (the mock caches nothing).
    private(set) var liveChannelsInvalidationCount = 0
    /// Runs inside every `invalidateLiveTvChannels`, after it is counted.
    var onInvalidateLiveTvChannels: (@Sendable () -> Void)?

    func invalidateLiveTvChannels() {
        let hook = recordLock.withLock {
            liveChannelsInvalidationCount += 1
            return onInvalidateLiveTvChannels
        }
        hook?()
    }
    /// Honours cancellation like a real request (see `getLiveTvChannels`).
    func getAiringPrograms(userId: String) async throws -> [LiveProgramme] {
        recordLock.withLock { airingProgramsCallCount += 1 }
        try Task.checkCancellation()
        return try recordLock.withLock {
            if let airingProgramsError { throw airingProgramsError }
            return stubbedAiringPrograms
        }
    }

    var stubbedChannelPrograms: [LiveProgramme] = []
    var channelProgramsError: Error?
    /// Every `getChannelPrograms` call, in order: the channel and the `until` asked.
    private(set) var channelProgramsRequests: [(channelId: String, until: Date)] = []

    func getChannelPrograms(channelId: String, userId: String, until: Date) async throws -> [LiveProgramme] {
        try recordLock.withLock {
            channelProgramsRequests.append((channelId, until))
            if let channelProgramsError { throw channelProgramsError }
            return stubbedChannelPrograms
        }
    }

    // MARK: - Admin Live TV sources

    var stubbedLiveTvSources: [LiveTvSource] = []
    /// Thrown by `addLiveTvM3USource` only (the list itself still loads).
    var addLiveTvSourceError: Error?
    private(set) var addedLiveTvSources: [(url: String, name: String?, tunerCount: Int)] = []
    /// When set, `addLiveTvM3USource` records the add, then suspends here.
    var addLiveTvSourceGate: TestLatch?
    /// When set, `addLiveTvXmltvGuide` records the add, then suspends here.
    var addLiveTvGuideGate: TestLatch?
    private(set) var removedLiveTvSourceIds: [String] = []
    private(set) var startedTaskIds: [String] = []

    /// Per-call scripting of `getLiveTvSources` (0-based call index): call N
    /// suspends on `liveTvSourcesGates[N]` when set, then throws
    /// `liveTvSourcesErrors[N]` when set — two overlapping loads, held open.
    var liveTvSourcesGates: [Int: TestLatch] = [:]
    var liveTvSourcesErrors: [Int: Error] = [:]
    private(set) var liveTvSourcesCallCount = 0

    func getLiveTvSources() async throws -> [LiveTvSource] {
        if shouldThrow { throw stubbedError }
        let (gate, error): (TestLatch?, Error?) = recordLock.withLock {
            let index = liveTvSourcesCallCount
            liveTvSourcesCallCount += 1
            return (liveTvSourcesGates[index], liveTvSourcesErrors[index])
        }
        if let gate { await gate.wait() }
        if let error { throw error }
        return recordLock.withLock { stubbedLiveTvSources }
    }
    /// The ids `addLiveTvM3USource` answered, in order (the server's POST answer).
    private(set) var createdLiveTvSourceIds: [String] = []
    /// When set, `addLiveTvM3USource` saves the source but answers no id.
    var addLiveTvSourceAnswersNoId = false
    /// Thrown by `removeLiveTvSource` only.
    var removeLiveTvSourceError: Error?
    /// When set, `removeLiveTvSource` records the removal, then suspends here.
    var removeLiveTvSourceGate: TestLatch?

    @discardableResult
    func addLiveTvM3USource(url: String, name: String?, tunerCount: Int) async throws -> String? {
        if shouldThrow { throw stubbedError }
        if let addLiveTvSourceError { throw addLiveTvSourceError }
        let answered: String? = recordLock.withLock {
            let id = UUID().uuidString
            addedLiveTvSources.append((url, name, tunerCount))
            stubbedLiveTvSources.append(LiveTvSource(
                id: id, kind: .m3u, url: url, friendlyName: name, tunerCount: tunerCount
            ))
            guard !addLiveTvSourceAnswersNoId else { return nil }
            createdLiveTvSourceIds.append(id)
            return id
        }
        if let addLiveTvSourceGate { await addLiveTvSourceGate.wait() }
        return answered
    }
    func removeLiveTvSource(id: String) async throws {
        if shouldThrow { throw stubbedError }
        if let removeLiveTvSourceError { throw removeLiveTvSourceError }
        recordLock.withLock {
            removedLiveTvSourceIds.append(id)
            stubbedLiveTvSources.removeAll { $0.id == id }
        }
        if let removeLiveTvSourceGate { await removeLiveTvSourceGate.wait() }
    }

    // MARK: - Admin Live TV guides

    var stubbedLiveTvGuides: [LiveTvGuide] = []
    /// Thrown by `getLiveTvGuides` only (the sources still load).
    var liveTvGuidesError: Error?
    /// Thrown by `addLiveTvXmltvGuide` only.
    var addLiveTvGuideError: Error?
    /// Answered by `getLiveTvGuideChannels`; thrown instead when set.
    var stubbedGuideChannels = LiveTvGuideChannels(tunerChannels: [], guideChannels: [], mappedTunerChannelIds: [])
    var guideChannelsError: Error?
    /// Tuner channel ids that make the WHOLE link write fail.
    var failingGuideLinkTunerIds: Set<String> = []
    private(set) var addedLiveTvGuideURLs: [String] = []
    private(set) var removedLiveTvGuideIds: [String] = []
    private(set) var linkedGuideChannels: [(guideId: String, tunerChannelId: String, guideChannelId: String)] = []
    /// Every `getLiveTvGuideChannels` call (the mapping-options read), by guide id.
    private(set) var guideChannelsReadIds: [String] = []
    /// Guide ids whose mapping-options read throws `stubbedError`.
    var unreadableGuideIds: Set<String> = []
    /// `getScheduledTask` answers these in order, then repeats the last one.
    var stubbedTaskReads: [TaskInfo] = []
    private(set) var scheduledTaskReadCount = 0
    private(set) var liveTvGuideInvalidationCount = 0

    func getLiveTvGuides() async throws -> [LiveTvGuide] {
        if shouldThrow { throw stubbedError }
        return try recordLock.withLock {
            if let liveTvGuidesError { throw liveTvGuidesError }
            return stubbedLiveTvGuides
        }
    }
    func addLiveTvXmltvGuide(url: String) async throws -> LiveTvGuide {
        if shouldThrow { throw stubbedError }
        if let addLiveTvGuideError { throw addLiveTvGuideError }
        let guide = recordLock.withLock {
            addedLiveTvGuideURLs.append(url)
            let guide = LiveTvGuide(id: "guide-\(addedLiveTvGuideURLs.count)", type: "xmltv", path: url)
            stubbedLiveTvGuides.append(guide)
            return guide
        }
        if let addLiveTvGuideGate { await addLiveTvGuideGate.wait() }
        return guide
    }
    /// Thrown by `removeLiveTvGuide` only.
    var removeLiveTvGuideError: Error?

    func removeLiveTvGuide(id: String) async throws {
        if shouldThrow { throw stubbedError }
        if let removeLiveTvGuideError { throw removeLiveTvGuideError }
        recordLock.withLock {
            removedLiveTvGuideIds.append(id)
            stubbedLiveTvGuides.removeAll { $0.id == id }
        }
    }
    /// When set, `getLiveTvGuideChannels` records the read, then suspends
    /// here before answering (the server's ~100 s read of a dead guide).
    var guideChannelsGate: TestLatch?

    func getLiveTvGuideChannels(guideId: String) async throws -> LiveTvGuideChannels {
        if shouldThrow { throw stubbedError }
        let gate = recordLock.withLock {
            guideChannelsReadIds.append(guideId)
            return guideChannelsGate
        }
        if let gate { await gate.wait() }
        return try recordLock.withLock {
            if let guideChannelsError { throw guideChannelsError }
            if unreadableGuideIds.contains(guideId) { throw stubbedError }
            return stubbedGuideChannels
        }
    }
    /// Runs at the start of every `linkLiveTvGuideChannels` (one per write).
    var onLinkGuideChannel: (@MainActor @Sendable () -> Void)?

    /// Calls of `linkLiveTvGuideChannels` — one per guide linked, whatever
    /// the number of links.
    private(set) var guideLinkWriteCount = 0

    /// The ONE write of a guide's links: the hook runs once before it, and a
    /// failing tuner id fails the whole write (all or nothing, like the save
    /// of the guide on the server).
    func linkLiveTvGuideChannels(guideId: String, links: [GuideChannelMatcher.Link]) async throws -> LiveTvGuideLinkWrite.Outcome {
        if let hook = recordLock.withLock({ onLinkGuideChannel }) { await hook() }
        if shouldThrow { throw stubbedError }
        return try recordLock.withLock {
            guideLinkWriteCount += 1
            if links.contains(where: { failingGuideLinkTunerIds.contains($0.tunerChannelId) }) { throw stubbedError }
            linkedGuideChannels += links.map { (guideId, $0.tunerChannelId, $0.guideChannelId) }
            return LiveTvGuideLinkWrite.Outcome(written: links.count, alreadyHeld: 0)
        }
    }
    func getScheduledTask(id: String) async throws -> TaskInfo {
        if shouldThrow { throw stubbedError }
        return recordLock.withLock {
            defer { scheduledTaskReadCount += 1 }
            guard !stubbedTaskReads.isEmpty else { return TaskInfo(id: id, key: "RefreshGuide", state: .idle) }
            return stubbedTaskReads[min(scheduledTaskReadCount, stubbedTaskReads.count - 1)]
        }
    }
    func invalidateLiveTvGuide() {
        recordLock.withLock { liveTvGuideInvalidationCount += 1 }
    }

    // MARK: - Admin P3b (Metadata)

    var stubbedRemoteResults: [RemoteSearchResult] = []

    func updateItem(id: String, item: BaseItemDto) async throws {
        if shouldThrow { throw stubbedError }
    }
    func refreshItem(id: String, metadataMode: MetadataRefreshMode, imageMode: MetadataRefreshMode, replaceAllMetadata: Bool, replaceAllImages: Bool) async throws {
        if shouldThrow { throw stubbedError }
    }
    func deleteItem(id: String) async throws {
        if shouldThrow { throw stubbedError }
    }
    var stubbedRemoteImages: [RemoteImageCandidate] = []

    /// Optional barrier letting a test hold `getRemoteImages` mid-flight and
    /// supersede it. The race is a network round-trip wide, so it is not
    /// reachable by gesture automation — same reason `PaginatedLoaderInterlockTests`
    /// holds its window open explicitly instead of hoping to cross it.
    var remoteImagesGate: (@Sendable () async -> Void)?

    func getRemoteImages(
        itemId: String,
        type: JellyfinAPI.ImageType,
        includeAllLanguages: Bool,
        limit: Int,
        preferredLanguage: String?
    ) async throws -> [RemoteImageCandidate] {
        if let remoteImagesGate { await remoteImagesGate() }
        if shouldThrow { throw stubbedError }
        return stubbedRemoteImages
    }

    /// Records every applied artwork so a test can assert WHICH image was
    /// pinned, not merely that something was.
    var downloadedImages: [(itemId: String, type: JellyfinAPI.ImageType, imageURL: String)] = []

    func downloadRemoteImage(itemId: String, type: JellyfinAPI.ImageType, imageURL: String) async throws {
        if shouldThrow { throw stubbedError }
        downloadedImages.append((itemId: itemId, type: type, imageURL: imageURL))
    }
    func deleteItemImage(id: String, type: JellyfinAPI.ImageType, index: Int?) async throws {
        if shouldThrow { throw stubbedError }
    }
    func searchRemoteMovies(query: MovieInfoRemoteSearchQuery) async throws -> [RemoteSearchResult] {
        if shouldThrow { throw stubbedError }
        return stubbedRemoteResults
    }
    func searchRemoteSeries(query: SeriesInfoRemoteSearchQuery) async throws -> [RemoteSearchResult] {
        if shouldThrow { throw stubbedError }
        return stubbedRemoteResults
    }
    func applyRemoteSearchResult(itemId: String, result: RemoteSearchResult, replaceAllImages: Bool) async throws {
        if shouldThrow { throw stubbedError }
    }

    // MARK: - Cache

    private(set) var clearCacheCallCount = 0
    private(set) var appliedRatingLimits: [Int] = []

    func clearCache() {
        recordLock.withLock { clearCacheCallCount += 1 }
    }

    func applyContentRatingLimit(maxAge: Int) {
        recordLock.withLock { appliedRatingLimits.append(maxAge) }
    }

    // Call counters — let tests assert which fetches a targeted refresh touches.
    private(set) var getResumeItemsCallCount = 0
    /// The letter the last `/Items` page was anchored on — `nil` for an
    /// ordinary page. Drives the A–Z jump-bar tests (defect M).
    private(set) var lastNameAnchor: String?
    private(set) var getGenresCallCount = 0
    /// The scope the last `getGenres` was asked for — `nil` means server-wide.
    /// A scoped library must never ask server-wide (defect L).
    private(set) var lastGenresParentId: String?
    /// Count of `getItems` calls scoped to favorites (`isFavorite == true`),
    /// distinguishing the Favorites-row fetch from genre-row fetches.
    private(set) var favoriteFetchCount = 0
    /// Every `getItems` call's `startIndex`/`limit`, in order — lets pagination
    /// tests assert the loader requested the right page (`PaginatedLoader`
    /// passes `items.count` as `startIndex`).
    private(set) var getItemsCalls: [(startIndex: Int?, limit: Int?)] = []
    /// Full query shape of every `getItems` call, so a test can assert WHAT was
    /// asked for and not just how it was paginated. Kept separate from
    /// `getItemsCalls` so existing pagination assertions stay untouched.
    private(set) var getItemsQueries: [(
        /// The `parentId` asked for — nil for a query over the whole user
        /// (Home's rails, the hub's Collections rubrique).
        parentId: String?,
        includeItemTypes: [BaseItemKind]?,
        sortBy: [ItemSortBy]?,
        sortOrder: [JellyfinAPI.SortOrder]?,
        isFavorite: Bool?,
        limit: Int?,
        /// Whether the caller asked the server to COUNT the match. A caller
        /// that paginates (or prints a total) must leave this `true`; one that
        /// only renders a fixed page should pass `false`.
        enableTotalRecordCount: Bool,
        /// Recorded so a test can pick out a genre-row query unambiguously —
        /// the library's fan-out issues one per genre and they are otherwise
        /// indistinguishable from the grid's own query.
        genres: [String]?,
        /// The season row's keyword query.
        tags: [String]?,
        /// Recorded so Home's « last played » seed query (`[.isPlayed]`) can
        /// be told apart from every other movie/episode query.
        filters: [ItemFilter]?,
        /// Lean (`.card`) vs full (`.detail`) fields — audit P8.
        fieldSet: ItemFieldSet
    )] = []

    /// When set, a `getItems` carrying the `.isPlayed` filter answers with this
    /// list instead of `stubbedItems` — the « Parce que vous avez vu » seed.
    /// Opt-in so watched-history suites (same filter) keep their own stub.
    var stubbedLastPlayedItems: [BaseItemDto]?

    /// `enableTotalRecordCount` of every `searchItems` call, in order.
    private(set) var searchCountFlags: [Bool] = []
    /// `includeProviderIds` of every `searchItems` call, in order.
    private(set) var searchProviderIdFlags: [Bool] = []

    /// Holds `getResumeItems` open until opened — keeps Home's phase 1 in
    /// flight so a test can observe what is on screen meanwhile.
    var resumeGate: TestLatch?

    func getResumeItems(userId: String, limit: Int) async throws -> [BaseItemDto] {
        recordLock.withLock { getResumeItemsCallCount += 1 }
        if let resumeGate { await resumeGate.wait() }
        // As `URLSession`: a caller that left while it waited gets nothing.
        if Task.isCancelled { throw URLError(.cancelled) }
        if shouldThrow { throw stubbedError }
        return stubbedResumeItems
    }

    /// Shows that just received episodes — the second source of Home's
    /// "Recently Added" row.
    var stubbedSeriesWithRecentEpisodes: [BaseItemDto] = []
    /// Dedicated flag, never `shouldThrow`: several suites turn that on while
    /// expecting this source to keep succeeding, and the row's whole point is
    /// that its two sources fail independently.
    var seriesWithRecentEpisodesShouldThrow = false
    private(set) var seriesWithRecentEpisodesCallCount = 0
    private(set) var seriesWithRecentEpisodesLimits: [Int] = []
    func getSeriesWithRecentEpisodes(userId: String, limit: Int) async throws -> [BaseItemDto] {
        recordLock.withLock {
            seriesWithRecentEpisodesCallCount += 1
            seriesWithRecentEpisodesLimits.append(limit)
        }
        if seriesWithRecentEpisodesShouldThrow { throw stubbedError }
        return stubbedSeriesWithRecentEpisodes
    }

    func getItems(
        userId: String, parentId: String?, includeItemTypes: [BaseItemKind]?,
        sortBy: [ItemSortBy]?, sortOrder: [JellyfinAPI.SortOrder]?,
        genres: [String]?, mediaFilter: ItemMediaFilter, isFavorite: Bool?,
        filters: [ItemFilter]?, nameStartsWithOrGreater: String?,
        limit: Int?, startIndex: Int?, enableTotalRecordCount: Bool,
        fieldSet: ItemFieldSet
    ) async throws -> (items: [BaseItemDto], totalCount: Int) {
        recordLock.withLock {
            if isFavorite == true { favoriteFetchCount += 1 }
            lastNameAnchor = nameStartsWithOrGreater
            mediaFilters.append(mediaFilter)
            getItemsCalls.append((startIndex: startIndex, limit: limit))
            getItemsQueries.append((
                parentId: parentId,
                includeItemTypes: includeItemTypes, sortBy: sortBy,
                sortOrder: sortOrder, isFavorite: isFavorite, limit: limit,
                enableTotalRecordCount: enableTotalRecordCount, genres: genres,
                tags: nil, filters: filters, fieldSet: fieldSet
            ))
        }
        await passGate()
        if shouldThrow || (genreItemsShouldThrow && genres != nil) { throw stubbedError }
        if let handler = getItemsHandler {
            return try await handler(startIndex)
        }
        if let lastPlayed = stubbedLastPlayedItems, filters?.contains(.isPlayed) == true {
            return (lastPlayed, lastPlayed.count)
        }
        // Home's "Recently Added" rail is a date-added query over movies and
        // series (it used to be `/Items/Latest`, which let one show's episode
        // import collapse the whole row into a single grouped card). Routed by
        // query shape so it keeps its own stub — the favorites rail issues the
        // same query plus `isFavorite`, which is what tells the two apart.
        if includeItemTypes == [.movie, .series], isFavorite == nil {
            return (stubbedLatestItems, stubbedLatestItems.count)
        }
        return (stubbedItems, stubbedTotalCount)
    }

    func getTaggedItems(
        userId: String, tags: [String], includeItemTypes: [BaseItemKind], limit: Int, fieldSet: ItemFieldSet
    ) async throws -> [BaseItemDto] {
        recordLock.withLock {
            getItemsQueries.append((
                parentId: nil,
                includeItemTypes: includeItemTypes, sortBy: [.dateCreated],
                sortOrder: [.descending], isFavorite: nil, limit: limit,
                enableTotalRecordCount: false, genres: nil,
                tags: tags, filters: nil, fieldSet: fieldSet
            ))
        }
        await passGate()
        if shouldThrow { throw stubbedError }
        return stubbedTaggedItems
    }

    func getGenres(userId: String, parentId: String?, includeItemTypes: [BaseItemKind]?) async throws -> [String] {
        recordLock.withLock {
            getGenresCallCount += 1
            lastGenresParentId = parentId
        }
        if shouldThrow { throw stubbedError }
        return stubbedGenres
    }

    /// Every `getItems` call's `mediaFilter`, in order.
    private(set) var mediaFilters: [ItemMediaFilter] = []

    var stubbedMediaLanguages = MediaLanguageCodes()
    /// Dedicated flag, never `shouldThrow`: the list fails alone.
    var mediaLanguagesShouldThrow = false
    /// Holds the answer, for a sheet closed before it.
    var mediaLanguagesGate: TestLatch?
    private(set) var mediaLanguagesCalls: [(parentId: String?, includeItemTypes: [BaseItemKind])] = []
    func getMediaLanguages(
        userId: String, parentId: String?, includeItemTypes: [BaseItemKind]
    ) async throws -> MediaLanguageCodes {
        recordLock.withLock { mediaLanguagesCalls.append((parentId, includeItemTypes)) }
        if let mediaLanguagesGate { await mediaLanguagesGate.wait() }
        if mediaLanguagesShouldThrow { throw stubbedError }
        return stubbedMediaLanguages
    }

    func getUserViews(userId: String) async throws -> [BaseItemDto] {
        if shouldThrow { throw stubbedError }
        return stubbedUserViews
    }

    /// Count of `getItem` calls + an optional per-itemId handler so tests can
    /// inject fresh userData / delays / cancellation-sensitive behavior
    /// (mirrors `getEpisodesHandler`). Falls back to an empty `BaseItemDto`.
    private(set) var getItemCallCount = 0
    var getItemHandler: (@Sendable (String) async throws -> BaseItemDto)?
    func getItem(userId: String, itemId: String) async throws -> BaseItemDto {
        recordLock.withLock { getItemCallCount += 1 }
        if let handler = getItemHandler {
            return try await handler(itemId)
        }
        if shouldThrow { throw stubbedError }
        return BaseItemDto()
    }

    /// What `getUserData(itemIds:)` answers, by id — the ids asked for and
    /// absent here are absent from the answer, as on a server.
    var stubbedUserData: [String: UserItemDataDto] = [:]
    private(set) var getUserDataRequests: [[String]] = []
    func getUserData(itemIds: [String], userId: String) async throws -> [String: UserItemDataDto] {
        recordLock.withLock { getUserDataRequests.append(itemIds) }
        if shouldThrow { throw stubbedError }
        return stubbedUserData.filter { itemIds.contains($0.key) }
    }

    /// When set, `getItemUserData` returns it — simulating a server new enough
    /// to expose `GET /UserItems/{id}/UserData`. Left nil, this type inherits
    /// `LibraryAPI`'s default (`nil` = unsupported), so every pre-existing test
    /// keeps exercising the full-item fallback inside `fetchUserData`.
    var stubbedItemUserData: UserItemDataDto?
    private(set) var getItemUserDataCallCount = 0
    func getItemUserData(itemId: String, userId: String) async throws -> UserItemDataDto? {
        recordLock.withLock { getItemUserDataCallCount += 1 }
        if shouldThrow { throw stubbedError }
        return stubbedItemUserData
    }

    /// Playlists served to the Home rail. `PlaylistAPI` ships default no-op
    /// implementations so hand-written mocks compile without stubbing the
    /// whole slice — this overrides only the read the rail depends on.
    var stubbedPlaylists: [BaseItemDto] = []
    /// `/Shows/Upcoming` — the « Prochainement » rail. The protocol carries a
    /// no-op default, so this exists only for the rail-gating tests, which have
    /// to tell "fetched and empty" from "not fetched".
    var stubbedUpcomingItems: [BaseItemDto] = []
    private(set) var getUpcomingEpisodesCallCount = 0

    func getUpcomingEpisodes(userId: String, limit: Int) async throws -> [BaseItemDto] {
        recordLock.withLock { getUpcomingEpisodesCallCount += 1 }
        if shouldThrow { throw stubbedError }
        return stubbedUpcomingItems
    }

    /// The library's series, for what « Prochainement » follows.
    var stubbedSeriesProgress: [BaseItemDto] = []
    private(set) var getSeriesProgressCallCount = 0
    /// Holds `getSeriesProgress` open until opened.
    var seriesProgressGate: TestLatch?

    func getSeriesProgress(userId: String) async throws -> [BaseItemDto] {
        recordLock.withLock { getSeriesProgressCallCount += 1 }
        if let seriesProgressGate { await seriesProgressGate.wait() }
        if shouldThrow { throw stubbedError }
        return stubbedSeriesProgress
    }

    private(set) var getPlaylistsCallCount = 0
    /// Holds `getPlaylists` open until opened; a caller cancelled meanwhile
    /// then throws, as a cancelled `URLSession` read does.
    var playlistsGate: TestLatch?
    func getPlaylists(userId: String) async throws -> [BaseItemDto] {
        recordLock.withLock { getPlaylistsCallCount += 1 }
        if let playlistsGate {
            await playlistsGate.wait()
            try Task.checkCancellation()
        }
        if shouldThrow { throw stubbedError }
        return stubbedPlaylists
    }

    /// Playlist contents, in playlist order and carrying entry ids.
    var stubbedPlaylistItems: [BaseItemDto] = []
    /// Every `movePlaylistItem` call, in order.
    private(set) var moveCalls: [(entryId: String, newIndex: Int)] = []
    var shouldFailPlaylistMove = false
    func getPlaylistItems(playlistId: String, userId: String) async throws -> [BaseItemDto] {
        await passGate()
        if shouldThrow { throw stubbedError }
        return stubbedPlaylistItems
    }
    /// `nil`: the server does not answer.
    var stubbedCanEditPlaylist: Bool? = true
    func canEditPlaylist(playlistId: String, userId: String) async throws -> Bool {
        guard let stubbedCanEditPlaylist else { throw stubbedError }
        return stubbedCanEditPlaylist
    }
    /// Every entry id, those an age cap hides included. `nil` = no cap.
    var stubbedPlaylistEntryOrder: [String]?
    func getPlaylistEntryOrder(playlistId: String, userId: String) async throws -> [String]? { stubbedPlaylistEntryOrder }
    func movePlaylistItem(playlistId: String, entryId: String, newIndex: Int) async throws {
        recordLock.withLock { moveCalls.append((entryId: entryId, newIndex: newIndex)) }
        if shouldFailPlaylistMove { throw stubbedError }
    }

    /// Every `removeFromPlaylist` call, in order.
    private(set) var removeCalls: [[String]] = []
    var shouldFailPlaylistRemove = false
    func removeFromPlaylist(playlistId: String, entryIds: [String]) async throws {
        recordLock.withLock { removeCalls.append(entryIds) }
        if shouldFailPlaylistRemove { throw stubbedError }
    }

    /// Every `addToPlaylist` call, in order — the ids as they were sent.
    private(set) var addToPlaylistCalls: [(playlistId: String, itemIds: [String])] = []
    var shouldFailPlaylistAdd = false
    func addToPlaylist(playlistId: String, itemIds: [String], userId: String) async throws {
        recordLock.withLock { addToPlaylistCalls.append((playlistId: playlistId, itemIds: itemIds)) }
        if shouldFailPlaylistAdd { throw stubbedError }
    }

    /// Previews per playlist id; an id absent here answers an empty page.
    var stubbedPlaylistPreviews: [String: PlaylistPreviewPage] = [:]
    /// Every `getPlaylistPreview` call's playlist id, in order.
    private(set) var playlistPreviewRequests: [String] = []
    /// Locked read, for polling while a fetch may still be appending.
    var playlistPreviewRequestCount: Int { recordLock.withLock { playlistPreviewRequests.count } }
    /// When set, every preview read waits on it before answering — holds a
    /// fetch "in flight" without guessing its duration with a sleep. The
    /// answer is read BEFORE the wait, so a held fetch returns what the server
    /// held when it was asked (what an overlapping older request would bring).
    var playlistPreviewGate: TestLatch?
    var shouldFailPlaylistPreview = false
    func getPlaylistPreview(playlistId: String, userId: String, limit: Int) async throws -> PlaylistPreviewPage {
        // Read before the request is recorded: a test that waits for the
        // record to appear may change the stubs right after.
        let page = stubbedPlaylistPreviews[playlistId] ?? PlaylistPreviewPage(items: [], totalCount: 0)
        let shouldFail = shouldFailPlaylistPreview
        let gate = playlistPreviewGate
        recordLock.withLock { playlistPreviewRequests.append(playlistId) }
        if let gate { await gate.wait() }
        if shouldFail { throw stubbedError }
        return page
    }

    /// Every `deletePlaylist` / `renamePlaylist` call, in order.
    private(set) var deletedPlaylistIds: [String] = []
    private(set) var renamedPlaylists: [(id: String, name: String)] = []
    func deletePlaylist(playlistId: String) async throws {
        recordLock.withLock { deletedPlaylistIds.append(playlistId) }
        if shouldThrow { throw stubbedError }
    }
    func renamePlaylist(playlistId: String, name: String) async throws {
        recordLock.withLock { renamedPlaylists.append((id: playlistId, name: name)) }
        if shouldThrow { throw stubbedError }
    }

    private(set) var getSimilarItemsCallCount = 0
    /// Every `getSimilarItems` call's seed id and limit, in order.
    private(set) var similarItemsRequests: [(itemId: String, limit: Int)] = []
    var stubbedSimilarItems: [BaseItemDto] = []
    /// Dedicated flag, never `shouldThrow`: the fiche test needs the item to
    /// load while `/Similar` alone fails.
    var similarItemsShouldThrow = false
    func getSimilarItems(itemId: String, userId: String, limit: Int) async throws -> [BaseItemDto] {
        recordLock.withLock {
            getSimilarItemsCallCount += 1
            similarItemsRequests.append((itemId: itemId, limit: limit))
        }
        if similarItemsShouldThrow { throw stubbedError }
        return stubbedSimilarItems
    }

    func searchItems(userId: String, searchTerm: String, includeItemTypes: [BaseItemKind], limit: Int, extras: SearchItemsExtras) async throws -> [BaseItemDto] {
        recordLock.withLock {
            searchCountFlags.append(extras.contains(.totalRecordCount))
            searchProviderIdFlags.append(extras.contains(.providerIds))
        }
        if let handler = searchItemsHandler {
            return try await handler(searchTerm)
        }
        if shouldThrow { throw stubbedError }
        return stubbedSearchResults
    }

    private(set) var searchPersonsCallCount = 0
    func searchPersons(userId: String, searchTerm: String, limit: Int) async throws -> [BaseItemDto] {
        recordLock.withLock { searchPersonsCallCount += 1 }
        if let handler = searchPersonsHandler {
            return try await handler(searchTerm)
        }
        if shouldThrow { throw stubbedError }
        return stubbedPersonResults
    }

    private(set) var getSeasonsCallCount = 0
    var getSeasonsHandler: (@Sendable (String) async throws -> [BaseItemDto])?
    func getSeasons(seriesId: String, userId: String) async throws -> [BaseItemDto] {
        recordLock.withLock { getSeasonsCallCount += 1 }
        if let handler = getSeasonsHandler {
            return try await handler(seriesId)
        }
        return []
    }
    private(set) var getEpisodesCallCount = 0
    func getEpisodes(seriesId: String, seasonId: String, userId: String) async throws -> [BaseItemDto] {
        recordLock.withLock { getEpisodesCallCount += 1 }
        if let handler = getEpisodesHandler {
            return try await handler(seasonId)
        }
        return []
    }

    /// The lean (id, title) episode list. Counted SEPARATELY from
    /// `getEpisodesCallCount` so a test can prove which of the two a navigation
    /// path asks for — that distinction is the whole point of the split (the
    /// full DTO measured 9.0× larger on one season).
    private(set) var getEpisodeRefsCallCount = 0
    /// Season id → refs. Falls back to mapping `getEpisodesHandler`'s answer so
    /// existing fixtures keep working without being rewritten.
    var getEpisodeRefsHandler: (@Sendable (String) async throws -> [EpisodeReference])?

    var stubbedEpisodeNumbering: [EpisodeNumbering] = []
    private(set) var getEpisodeNumberingCallCount = 0
    func getEpisodeNumbering(seriesId: String, userId: String) async throws -> [EpisodeNumbering] {
        recordLock.withLock { getEpisodeNumberingCallCount += 1 }
        return stubbedEpisodeNumbering
    }

    func getEpisodeRefs(seriesId: String, seasonId: String, userId: String) async throws -> [EpisodeReference] {
        recordLock.withLock { getEpisodeRefsCallCount += 1 }
        if let handler = getEpisodeRefsHandler {
            return try await handler(seasonId)
        }
        if let handler = getEpisodesHandler {
            return try await handler(seasonId).compactMap { item in
                item.id.map { EpisodeReference(id: $0, name: item.name ?? "") }
            }
        }
        return []
    }
    /// Series id → every episode of the series. With no handler the call
    /// THROWS, so a fixture that only describes one season keeps exercising
    /// the season fallback — and its `getEpisodeRefsCallCount` stays what it was.
    var getSeriesEpisodeRefsHandler: (@Sendable (String) async throws -> [EpisodeReference])?
    private(set) var getSeriesEpisodeRefsCallCount = 0
    func getSeriesEpisodeRefs(seriesId: String, userId: String) async throws -> [EpisodeReference] {
        recordLock.withLock { getSeriesEpisodeRefsCallCount += 1 }
        guard let handler = getSeriesEpisodeRefsHandler else { throw URLError(.badServerResponse) }
        return try await handler(seriesId)
    }
    var stubbedNextUp: BaseItemDto?
    /// Drapeau **dédié**, distinct de `shouldThrow` : plusieurs suites existantes
    /// activent `shouldThrow` tout en laissant `getNextUp` réussir, et les faire
    /// basculer d'un coup changerait leur comportement sans rapport avec ce lot.
    var nextUpShouldThrow = false
    /// When set, `getNextUp` sleeps this long before returning — simulates a
    /// cold-cache / slow-server next-up probe so `CardPlayTargetResolver`'s
    /// deadline race is testable, without touching `nextUpShouldThrow`'s error
    /// path (same "dedicated flag" rationale as that one).
    var nextUpDelay: Duration?
    private(set) var getNextUpCallCount = 0
    /// Incremented only when the call runs all the way through — so a test can
    /// tell "the probe was started" from "the probe was allowed to finish". The
    /// distinction is the whole point of not cancelling the deadline's loser:
    /// `getNextUp` warms its 10 s cache on completion, not on entry.
    ///
    /// Note the `try?` on the sleep below deliberately swallows
    /// `CancellationError`, mirroring a non-cancellable await inside a real
    /// implementation — which is what makes this counter meaningful rather than
    /// a restatement of the cancellation.
    private(set) var getNextUpCompletedCount = 0
    func getNextUp(seriesId: String, userId: String) async throws -> BaseItemDto? {
        recordLock.withLock { getNextUpCallCount += 1 }
        if let nextUpDelay {
            try? await Task.sleep(for: nextUpDelay)
        }
        if nextUpShouldThrow { throw stubbedError }
        recordLock.withLock { getNextUpCompletedCount += 1 }
        return stubbedNextUp
    }
    var stubbedNextUpItems: [BaseItemDto] = []
    /// Only the global « À suivre » fails, everything else answers.
    var nextUpEpisodesShouldThrow = false
    private(set) var getNextUpEpisodesCallCount = 0
    func getNextUpEpisodes(userId: String, limit: Int) async throws -> [BaseItemDto] {
        recordLock.withLock { getNextUpEpisodesCallCount += 1 }
        if shouldThrow || nextUpEpisodesShouldThrow { throw stubbedError }
        return stubbedNextUpItems
    }
    /// (seriesId, episodeId) of every « Retirer de À suivre ».
    private(set) var hideFromNextUpCalls: [[String]] = []
    var hideFromNextUpShouldThrow = false
    func hideFromNextUp(seriesId: String, episodeId: String, userId: String) async throws {
        if hideFromNextUpShouldThrow { throw stubbedError }
        recordLock.withLock { hideFromNextUpCalls.append([seriesId, episodeId]) }
    }
    private(set) var markPlayedCalls: [String] = []
    private(set) var markUnplayedCalls: [String] = []
    func markItemUnplayed(itemId: String, userId: String) async throws { recordLock.withLock { markUnplayedCalls.append(itemId) } }
    /// The date sent with each `markPlayedCalls` entry.
    private(set) var markPlayedDates: [Date?] = []
    /// The mark of this item fails (never recorded).
    var markPlayedFailingId: String?
    func markItemPlayed(itemId: String, userId: String, datePlayed: Date?) async throws {
        if itemId == markPlayedFailingId { throw stubbedError }
        recordLock.withLock {
            markPlayedCalls.append(itemId)
            markPlayedDates.append(datePlayed)
        }
    }
    /// Thrown by `setFavorite` when set (after the call is recorded).
    var setFavoriteError: Error?
    /// Every `setFavorite`, in order.
    private(set) var setFavoriteCalls: [(itemId: String, favorite: Bool)] = []
    /// Runs inside every `setFavorite`, after it is recorded and before it
    /// answers, so a test can hold the write open with a `TestLatch`.
    var onSetFavorite: (@Sendable () async -> Void)?
    func setFavorite(itemId: String, userId: String, favorite: Bool) async throws {
        let hook = recordLock.withLock {
            setFavoriteCalls.append((itemId, favorite))
            return onSetFavorite
        }
        if let hook { await hook() }
        if let error = recordLock.withLock({ setFavoriteError }) { throw error }
    }
    /// `includeProviderIds` / `limit` of every `getPersonItems` call, in order.
    private(set) var personItemsProviderIdFlags: [Bool] = []
    private(set) var personItemsLimits: [Int] = []
    func getPersonItems(personId: String, userId: String, limit: Int, includeProviderIds: Bool) async throws -> [BaseItemDto] {
        recordLock.withLock {
            personItemsProviderIdFlags.append(includeProviderIds)
            personItemsLimits.append(limit)
        }
        await passGate()
        if shouldThrow { throw stubbedError }
        return stubbedPersonItems
    }
    var stubbedPersonItems: [BaseItemDto] = []

    /// Holds the lists' answers: what changes on the device while a request is
    /// out. A failure waits there too, and is decided once let through.
    var listGate: TestLatch?
    private(set) var isHeldAtGate = false
    private func passGate() async {
        guard let listGate else { return }
        isHeldAtGate = true
        await listGate.wait()
    }
    func holdLists() { isHeldAtGate = false; listGate = TestLatch() }
    /// Answers `getCollections` when set (a movie's « Fait partie de »): the
    /// BoxSets containing `containingItemId`. Unset ⇒ none.
    var getCollectionsHandler: (@Sendable (_ itemId: String, _ tmdbCollectionId: String?) async throws -> [BaseItemDto])?
    func getCollections(containingItemId: String, tmdbCollectionId: String?, userId: String) async throws -> [BaseItemDto] {
        guard let handler = getCollectionsHandler else { return [] }
        return try await handler(containingItemId, tmdbCollectionId)
    }

    /// Stub + capture for the library browse layout's « Collections » row.
    /// The real client answers `[]` below 12.0 without a request; the mock
    /// stands in for a 12.0 server and records which library ids were asked.
    var stubbedLibraryCollections: [BaseItemDto] = []
    private(set) var libraryCollectionsRequestedIds: [[String]] = []
    /// Dedicated flags, never `shouldThrow`: one row fails alone.
    var libraryCollectionsShouldThrow = false
    var genreItemsShouldThrow = false
    func getLibraryCollections(userId: String, libraryIds: [String]) async throws -> [BaseItemDto] {
        recordLock.withLock { libraryCollectionsRequestedIds.append(libraryIds) }
        if shouldThrow || libraryCollectionsShouldThrow { throw stubbedError }
        return libraryIds.isEmpty ? [] : stubbedLibraryCollections
    }

    // MARK: - Subtitle search

    var searchSubtitlesHandler: (@Sendable (_ itemId: String, _ language: String) async throws -> [RemoteSubtitleInfo])?
    func searchRemoteSubtitles(itemId: String, language: String) async throws -> [RemoteSubtitleInfo] {
        recordLock.withLock { searchSubtitlesCalls.append((itemId, language)) }
        return try await searchSubtitlesHandler?(itemId, language) ?? []
    }
    private(set) var searchSubtitlesCalls: [(itemId: String, language: String)] = []

    var downloadSubtitleHandler: (@Sendable () async throws -> Void)?
    private(set) var downloadSubtitleCalls: [(itemId: String, subtitleId: String)] = []
    func downloadRemoteSubtitle(itemId: String, subtitleId: String) async throws {
        recordLock.withLock { downloadSubtitleCalls.append((itemId, subtitleId)) }
        try await downloadSubtitleHandler?()
    }

    /// Gets the number of this read, from 1.
    var mediaSourcesHandler: (@Sendable (_ read: Int) async throws -> [MediaSourceInfo])?
    private(set) var mediaSourcesReadCount = 0
    func getMediaSources(itemId: String, userId: String) async throws -> [MediaSourceInfo] {
        let read = recordLock.withLock { mediaSourcesReadCount += 1; return mediaSourcesReadCount }
        return try await mediaSourcesHandler?(read) ?? []
    }

    // MARK: - Media Segments

    func getMediaSegments(itemId: String, includeSegmentTypes: [MediaSegmentType]?) async throws -> [MediaSegmentDto] { [] }

    // `PlayMethod` is disambiguated with `CinemaxKit.` prefix because JellyfinAPI
    // exports a type of the same name; Swift can't tell which one the protocol
    // signature refers to without the explicit module qualifier.
    func reportPlaybackStart(itemId: String, mediaSourceId: String?, playSessionId: String?, positionTicks: Int?, playMethod: CinemaxKit.PlayMethod) async {}
    func reportPlaybackProgress(itemId: String, mediaSourceId: String?, playSessionId: String?, positionTicks: Int?, isPaused: Bool, playMethod: CinemaxKit.PlayMethod) async {}
    func reportPlaybackStopped(itemId: String, mediaSourceId: String?, playSessionId: String?, positionTicks: Int?, liveStreamId: String?) async {}

    /// Set: the negotiation waits on it, as a silent server makes it.
    var playbackInfoGate: TestLatch?
    private(set) var playbackInfoCallCount = 0
    private(set) var stoppedEncodings: [String] = []
    func stopEncoding(playSessionId: String) async {
        recordLock.withLock { stoppedEncodings.append(playSessionId) }
    }

    func getPlaybackInfo(
        itemId: String, userId: String, maxBitrate: Int,
        audioStreamIndex: Int?, subtitleStreamIndex: Int?,
        mediaSourceId: String?
    ) async throws -> PlaybackInfo {
        recordLock.withLock { playbackInfoCallCount += 1 }
        await playbackInfoGate?.wait()
        if shouldThrow { throw stubbedError }
        return PlaybackInfo(
            url: URL(string: "http://localhost/stream")!,
            playSessionId: "session1",
            // Echo the requested version back so tests can assert the override
            // reached the API rather than being dropped in the plumbing.
            mediaSourceId: mediaSourceId ?? itemId,
            playMethod: .directStream,
            audioTracks: [], subtitleTracks: [],
            selectedAudioIndex: nil, selectedSubtitleIndex: nil,
            authToken: "mock-token"
        )
    }
}

// MARK: - Mock Keychain

final class MockKeychain: SecureStorageProtocol, SeerrSecretStorage, @unchecked Sendable {
    private var storedSeerrSessions: [String: SeerrBoundSecret] = [:]
    private var storedSeerrAPIKeys: [String: SeerrBoundSecret] = [:]
    func seerrSessions() -> [String: SeerrBoundSecret] { storedSeerrSessions }
    func saveSeerrSessions(_ s: [String: SeerrBoundSecret]) { storedSeerrSessions = s }
    func seerrAPIKeys() -> [String: SeerrBoundSecret] { storedSeerrAPIKeys }
    func saveSeerrAPIKeys(_ k: [String: SeerrBoundSecret]) { storedSeerrAPIKeys = k }

    var savedAccessToken: String?
    var savedServerURL: URL?
    var savedSession: UserSession?
    var shouldThrowOnSave = false

    func saveAccessToken(_ token: String) throws {
        if shouldThrowOnSave { throw MockError.genericFailure }
        savedAccessToken = token
    }
    func getAccessToken() -> String? { savedAccessToken }
    func deleteAccessToken() { savedAccessToken = nil }

    func saveServerURL(_ url: URL) throws {
        if shouldThrowOnSave { throw MockError.genericFailure }
        savedServerURL = url
    }
    func getServerURL() -> URL? { savedServerURL }
    func deleteServerURL() { savedServerURL = nil }

    func saveUserSession(_ session: UserSession) throws {
        if shouldThrowOnSave { throw MockError.genericFailure }
        savedSession = session
    }
    func getUserSession() -> UserSession? { savedSession }
    func deleteUserSession() { savedSession = nil }

    /// Mirrors `KeychainService.clearAll()`: the legacy trio only. The
    /// multi-server registry deliberately survives a logout.
    func clearAll() {
        savedAccessToken = nil
        savedServerURL = nil
        savedSession = nil
    }

    // MARK: - Multi-server registry (in-memory)

    var savedServers: [ServerEntry] = []
    var savedActiveServerId: String?

    func getServers() -> [ServerEntry] { savedServers }

    func saveServers(_ entries: [ServerEntry]) throws {
        if shouldThrowOnSave { throw MockError.genericFailure }
        savedServers = entries
    }

    func getActiveServerId() -> String? { savedActiveServerId }

    func saveActiveServerId(_ id: String?) { savedActiveServerId = id }

    // `migrateToMultiServerIfNeeded()` is deliberately NOT overridden — the
    // `SecureStorageProtocol` extension carries the one implementation, so a
    // migration test drives the exact code `KeychainService` runs in production.
}

// MARK: - Error

enum MockError: Error {
    case genericFailure
}

// MARK: - Isolated UserDefaults

extension UserDefaults {
    /// A fresh, empty store for one test. Suites run in parallel, and a test
    /// writing `.standard` (a rail switched off, a genre pick) leaked into
    /// every other suite reading the same key at that moment (audit
    /// 2026-09-22, T2). Absent keys resolve to `SettingsKey.Default`, i.e.
    /// exactly what an untouched `.standard` gave before.
    static func isolatedForTesting() -> UserDefaults {
        let name = "cinemax.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

// MARK: - Signed-in AppState

extension AppState {
    /// A signed-in `AppState` on `api` and a fresh `MockKeychain` — what most
    /// view-model suites need. Pass `userId: nil` for a signed-out one. A suite
    /// needing more (a registry, a policy, isolated defaults) builds its own.
    static func forTesting(api: MockAPIClient, userId: String? = "user1") -> AppState {
        let appState = AppState(apiClient: api, keychain: MockKeychain())
        appState.currentUserId = userId
        return appState
    }
}

// MARK: - Deterministic waiting (audit 2026-09-22, T3)

/// Polls `condition` until it holds, and returns as soon as it does — never a
/// fixed sleep sized for the slowest CI host. Bounded by `timeout` so a
/// regression fails instead of hanging; the caller still `#expect`s the
/// condition afterwards, so a timeout surfaces as an ordinary failure.
///
/// For work that exposes no seam to await. Prefer awaiting the work itself
/// (`PlaybackReporter.drain()`, a view model's task) or a `TestLatch`.
/// `isolation` keeps the check on the caller's actor, so the closure may read
/// main-actor state from a `@MainActor` suite.
@discardableResult
func eventually(
    timeout: Duration = .seconds(5),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
        guard clock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// A one-shot latch usable from any isolation, mock handlers included:
/// `wait()` suspends until `open()` has been called, and returns at once
/// afterwards. Holds a race window open on purpose instead of guessing its
/// width with a sleep — the `PaginatedLoaderInterlockTests` gate, made
/// `Sendable` for `@Sendable` mock handlers.
final class TestLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var nextId = 0
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]

    func open() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            let pending = Array(waiters.values)
            waiters = [:]
            return pending
        }
        for waiter in toResume { waiter.resume() }
    }

    /// Suspends until `open()` — or until `timeout`, so a regression that
    /// never reaches the code opening the latch makes the test FAIL on its
    /// assertions instead of hanging the whole job. A latch that times out
    /// behaves as if opened for that waiter only.
    func wait(timeout: Duration = .seconds(10)) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let id: Int? = lock.withLock {
                if isOpen { return nil }
                nextId += 1
                waiters[nextId] = continuation
                return nextId
            }
            guard let id else { continuation.resume(); return }
            Task {
                try? await Task.sleep(for: timeout)
                let expired = self.lock.withLock { self.waiters.removeValue(forKey: id) }
                expired?.resume()
            }
        }
    }
}
