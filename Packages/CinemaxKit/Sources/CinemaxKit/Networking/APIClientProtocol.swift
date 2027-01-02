import Foundation
import JellyfinAPI

// MARK: - Domain sub-protocols
//
// The API surface is split into cohesive domains so that narrow consumers
// (e.g. `PlaybackReporter`, `NowPlayingInfoController`) can depend on just the slice
// they need instead of the full `APIClientProtocol`. Every existing call site
// that takes `APIClientProtocol` keeps working — it still composes all of them.

/// Server connection, identity, and cache management.
public protocol ServerAPI: Sendable {
    func connectToServer(url: URL) async throws -> ServerInfo
    func fetchServerInfo() async throws -> ServerInfo
    func reconnect(url: URL, accessToken: String)
    /// Drops every cached response (used by Settings → Server → Refresh Catalogue).
    func clearCache()
    /// Installs a maximum content age (years) applied to every subsequent item
    /// query — content rated above that age is hidden. Pass `0` to disable.
    /// `maxOfficialRating` is used on endpoints that support it (`/Items`);
    /// the rest are filtered client-side via `ContentRatingClassifier` so the
    /// limit holds uniformly across Home, Library, Search, Similar, Next Up,
    /// and Episodes.
    func applyContentRatingLimit(maxAge: Int)

    /// Installs a callback fired whenever any session-scoped API call returns
    /// HTTP 401 (token expired, revoked, or password reset elsewhere). Used
    /// by `AppState` to drive lazy session-expiry recovery — clear keychain,
    /// flip `isAuthenticated`, surface a toast, route back to login. The
    /// callback is invoked from whatever actor the failing call ran on, so
    /// it MUST be `@Sendable` and cannot capture MainActor state directly;
    /// bridge through `NotificationCenter` if it needs to mutate UI state.
    func setOnUnauthorized(_ callback: @escaping @Sendable () -> Void)

    /// Installs the app-wide witness of the server's presence, told `false` by
    /// every request of the current connection that found nobody
    /// (`ServerOutage`), then `true` by the first one that gets an answer
    /// again. Same rules as `setOnUnauthorized` for the callback.
    func setOnServerOutcome(_ callback: @escaping @Sendable (_ wasThere: Bool) -> Void)

    /// Authoritatively re-checks whether the current access token is still
    /// valid, by hitting an authenticated endpoint (`GET /Users/Me`). This is
    /// the "confirm before logout" probe: a single ambiguous 401 from a hot
    /// path no longer tears the session down — `AppState` calls this first and
    /// only logs out on a confirmed `.invalid`. Never throws; a network error
    /// maps to `.indeterminate` (keep the session).
    func validateSession() async -> SessionValidity

    /// Installs the language every request asks the server to answer in
    /// (`Accept-Language`). Jellyfin 12.0 localizes per request from it —
    /// the media-stream `DisplayTitle`s the track pickers print, activity
    /// strings — while 10.x ignores the header, so no version gate is needed.
    /// Takes the app's own language code (`"fr"` / `"en"`); an already-built
    /// client is rebuilt in place so the change applies without a re-login.
    func setPreferredLanguage(_ languageCode: String?)

    /// The connected server's version, once learned (`connectToServer` /
    /// `fetchServerInfo`, including the cache-hit path), else `nil`. The UI
    /// layer needs it to gate a control on the server's own capabilities —
    /// `serverSupports(_:)` stays internal because it collapses "too old" and
    /// "not known yet" into one `false`, and a gate that must distinguish the
    /// two (a feature REMOVED by a later version, e.g.
    /// `ServerVersion.upnpPortForwarding`) has to see the `nil`.
    func knownServerVersion() -> ServerVersion?

    /// Uploads a diagnostic document to the server's own log directory and
    /// returns the file name it was given, or `nil` when the server refused or
    /// nothing could be sent.
    ///
    /// The one channel that gets a log off a tvOS device: the diagnostics
    /// export is iOS-only (no share sheet, no MetricKit), so an Apple TV's
    /// OSLog is unreachable to the person watching. Best effort by
    /// construction — see the implementation for why a refusal is a legitimate
    /// server configuration rather than an error to surface.
    func uploadDiagnostics(_ document: String) async -> String?

    /// Repoints the TRANSPORT at `dialURL` — the server's local address while
    /// the route owner has chosen it — keeping the identity URL, the token and
    /// the learned version. `nil` = dial the identity. Every `reconnect` and
    /// `connectToServer(url:)` resets it to `nil`.
    func setDialURL(_ dialURL: URL?)

    /// `setDialURL` refused (a no-op, no client rebuild) unless the client's
    /// current identity is the same server as `identity`. The route owner's
    /// only entry point: a dial is never installed on a foreign identity.
    func setDialURL(_ dialURL: URL?, forIdentity identity: URL)

    /// The base the client dials now (the identity when no dial URL is set),
    /// `nil` before any connection.
    func currentDialURL() -> URL?

    /// `connectToServer(url:)` probing through `dialURL` (`nil` = `url`):
    /// `url` stays the server's identity, and the returned `ServerInfo.url`
    /// is `url` whatever was dialled.
    func connectToServer(url: URL, dialURL: URL?) async throws -> ServerInfo
}

public extension ServerAPI {
    /// Default no-op so test mocks that don't care about 401 flow keep
    /// compiling without an explicit override.
    func setOnUnauthorized(_ callback: @escaping @Sendable () -> Void) {}

    /// Default no-op: a mock has no connection to speak of.
    func setOnServerOutcome(_ callback: @escaping @Sendable (_ wasThere: Bool) -> Void) {}

    /// Default no-op: mocks and headless conformers have no HTTP session to
    /// tag, and the app never reads the value back through the protocol.
    func setPreferredLanguage(_ languageCode: String?) {}

    /// Default for conformers that don't model auth — `.indeterminate` keeps
    /// the session (never a false logout).
    func validateSession() async -> SessionValidity { .indeterminate }

    /// Default `nil`: a mock has no server to have learned a version from, and
    /// every gate must already handle "unknown".
    func knownServerVersion() -> ServerVersion? { nil }

    /// Default `nil`: a mock has no server to upload to, and every caller must
    /// already treat "no file name" as the ordinary outcome.
    func uploadDiagnostics(_ document: String) async -> String? { nil }

    /// Default no-op: a mock has no transport to repoint.
    func setDialURL(_ dialURL: URL?) {}

    /// Default no-op: a mock has no transport to repoint.
    func setDialURL(_ dialURL: URL?, forIdentity identity: URL) {}

    /// Default `nil`: a mock dials nothing.
    func currentDialURL() -> URL? { nil }

    /// Default: a conformer without a separate transport just connects to the
    /// identity.
    func connectToServer(url: URL, dialURL: URL?) async throws -> ServerInfo {
        try await connectToServer(url: url)
    }
}

/// Authentication, user listing, and active-session queries.
public protocol AuthAPI: Sendable {
    func authenticate(username: String, password: String) async throws -> UserSession

    /// Changes the SIGNED-IN user's own password.
    ///
    /// Deliberately NOT `AdminAPI.updateUserPassword`, which is an admin
    /// resetting somebody else's and carries no `currentPassword`. That slice is
    /// a privilege boundary gated on `AppState.isAdministrator`, so routing a
    /// self-service change through it would put an ordinary user's own password
    /// change behind an admin gate — and hand the server a payload that omits
    /// the proof of identity it is entitled to ask for.
    func changeOwnPassword(userId: String, currentPassword: String, newPassword: String) async throws

    /// The server's known languages, for the audio / subtitle preference
    /// pickers. Two-letter ISO codes are what `UserConfiguration` stores.
    func getCultures() async throws -> [ServerCulture]

    /// The signed-in user's playback preferences, as the server holds them.
    func getUserConfiguration(userId: String) async throws -> UserPlaybackPreferences
    /// Replaces them. Read-modify-write on the server's own configuration, so
    /// the fields this app does not surface are preserved.
    func updateUserConfiguration(userId: String, preferences: UserPlaybackPreferences) async throws

    /// Whether the server has Quick Connect enabled. The login UI hides the
    /// Quick Connect affordance when this is `false` (or the call fails) so we
    /// never offer a flow the server will reject.
    func isQuickConnectEnabled() async throws -> Bool
    /// Initiates a Quick Connect request, returning the user-facing `code` and
    /// the polling `secret`.
    func initiateQuickConnect() async throws -> QuickConnectRequest
    /// Polls a Quick Connect request. Returns `true` once the user has approved
    /// the code from another signed-in session.
    func quickConnectAuthorized(secret: String) async throws -> Bool
    /// Exchanges an approved Quick Connect `secret` for a full session, and
    /// reconfigures the client with the new token (mirrors `authenticate`).
    func authenticateWithQuickConnect(secret: String) async throws -> UserSession
    /// Authorizes a pending Quick Connect request — the counterpart of
    /// `initiateQuickConnect`, run from an *already signed-in* session. The new
    /// device that initiated `code` then receives a session for the current
    /// user. Authorizes for whoever owns the access token (no `userId` sent, so
    /// a user can only approve sign-ins as themselves). Returns the server's
    /// boolean result — `false` means the code was unknown or already expired.
    func authorizeQuickConnect(code: String) async throws -> Bool

    func getPublicUsers() async throws -> [UserDto]
    func getUsers() async throws -> [UserDto]
    /// `GET /Sessions`. Pass `controllableByUserId` for a NON-ADMIN caller —
    /// see `LiveSessionsRow.sessionsQueryUserId` for why: without it the server
    /// limits the answer to the caller's own sessions whatever their policy says.
    func getActiveSessions(activeWithinSeconds: Int, controllableByUserId: String?) async throws -> [SessionInfoDto]
    /// Lists devices registered on the server. For non-admin users the server
    /// returns only the caller's own devices; admins receive every device.
    func getDevices() async throws -> [DeviceInfoDto]
    /// Revokes every access token tied to `deviceId`, logging that device out.
    func deleteDevice(id: String) async throws
}

/// How much of each item a `getItems` query asks the server for (audit P8).
///
/// `.detail` is the historical request — `overview`, `genres` and `childCount`
/// — and stays the default, because a query that can feed a hero, a synopsis
/// or a genre line needs them. `.card` asks for `childCount` alone: a poster
/// card prints a title, a year, a rating, a season / item count and a status
/// badge, none of which comes from `overview` or `genres`, and a synopsis is
/// by far the heaviest field of a `BaseItemDto`. Only pass `.card` from a
/// query whose items are drawn as cards and nothing else — the detail screen
/// always re-fetches its own item by id, so a card's lean DTO never reaches it.
/// `.cardWithProviderIds` is `.card` plus `ProviderIds` (the TMDb id): asked
/// only where a Seerr section must tell the owned cards from the missing ones
/// (a fiche's collection rows), and only while that section may show.
/// `.cardWithMatchFields` is `.card` plus `Tags`, `Genres` and `OriginalTitle`:
/// what a season row's filter reads on the device (« Films de Noël »,
/// `SeasonRowFilter`), asked only by that row's one keyword query.
/// `.genreArtwork` is `Genres` and the backdrop tag, WITHOUT the userData nor
/// the other images: the one batch the search screen's genre tiles are built
/// from (`SearchGenreWall`). Never for something drawn as a card.
public enum ItemFieldSet: Sendable, Equatable {
    case detail
    case card
    case cardWithProviderIds
    case cardWithMatchFields
    case genreArtwork
}

/// What one `searchItems` pass asks for beyond the items themselves.
public struct SearchItemsExtras: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// `totalRecordCount` — a second, `COUNT` query server-side, for a caller
    /// that READS the total (see the `enableTotalRecordCount` RULE).
    public static let totalRecordCount = Self(rawValue: 1 << 0)
    /// `ProviderIds` (the TMDb id) on each item — asked only by the search
    /// screen while its Seerr section is visible, to tell owned titles from
    /// missing ones.
    public static let providerIds = Self(rawValue: 1 << 1)
}

/// Library queries: items, genres, search, series/seasons/episodes.
public protocol LibraryAPI: Sendable {
    func getResumeItems(userId: String, limit: Int) async throws -> [BaseItemDto]
    /// Shows that just received episodes: a grouped `/Items/Latest` scoped to
    /// `[.episode]`, filtered back down to `.series`.
    ///
    /// Home's "Recently Added" rail is the union of this and a date-added
    /// `getItems` over `[.movie, .series]` (`HomeViewModel.mergeRecentlyAdded`),
    /// each with its own budget. It is deliberately NOT a bare
    /// `/Items/Latest`: unscoped, that endpoint scans raw items — episodes
    /// included — and groups them under their series, so a library ingesting
    /// one show's back catalogue fills the whole scan with its episodes and
    /// they collapse into a SINGLE card. The row then looks empty while
    /// faithfully reporting that the newest N items all belong to one series.
    /// The unscoped wrapper that made that mistake reachable was deleted on
    /// 2026-09-10 (it had no caller), which is what turns the rule from a
    /// convention into something the API surface no longer lets you express.
    func getSeriesWithRecentEpisodes(userId: String, limit: Int) async throws -> [BaseItemDto]
    func getItems(
        userId: String,
        parentId: String?,
        includeItemTypes: [BaseItemKind]?,
        sortBy: [ItemSortBy]?,
        sortOrder: [JellyfinAPI.SortOrder]?,
        genres: [String]?,
        /// Years, 4K, minimum rating, languages — see `ItemMediaFilter`.
        mediaFilter: ItemMediaFilter,
        isFavorite: Bool?,
        filters: [ItemFilter]?,
        nameStartsWithOrGreater: String?,
        limit: Int?,
        startIndex: Int?,
        /// `false` tells the server not to COUNT the full matching set (a
        /// second query over the whole match); `totalCount` is then the size of
        /// the returned page, not of the match. Only a caller that reads
        /// the count needs `true`: `PaginatedLoader` (it derives `hasLoadedAll`
        /// from it) and `MediaLibraryViewModel`'s header. See the
        /// implementation for the rest of the contract.
        enableTotalRecordCount: Bool,
        /// Which optional fields to ask for — see `ItemFieldSet`.
        fieldSet: ItemFieldSet
    ) async throws -> (items: [BaseItemDto], totalCount: Int)
    /// Newest-first items carrying ANY of `tags` — Jellyfin imports TMDb's
    /// keywords as tags (« halloween », « vampire »). Same filters as
    /// `getItems` (parental rating included), no count. `fieldSet` is `.card`,
    /// or `.cardWithMatchFields` for a row that sorts the hits on the device
    /// (« Films de Noël »). Uncached, like `getItems`.
    func getTaggedItems(
        userId: String, tags: [String], includeItemTypes: [BaseItemKind], limit: Int, fieldSet: ItemFieldSet
    ) async throws -> [BaseItemDto]
    func getGenres(userId: String, parentId: String?, includeItemTypes: [BaseItemKind]?) async throws -> [String]
    /// The audio and subtitle languages present in a library (a series' are its
    /// episodes'), for « Trier et filtrer ». Asked ONLY of a server known to be
    /// 12.0+ (`ServerVersion.mediaLanguageFilters`): below it, and while the
    /// version is unknown, the answer is empty without a request. It reads every
    /// track of the library: never on the path of a page or of the sheet.
    /// Cached 10 min per user, library and kind. The default lists none.
    func getMediaLanguages(userId: String, parentId: String?, includeItemTypes: [BaseItemKind]) async throws -> MediaLanguageCodes
    func getUserViews(userId: String) async throws -> [BaseItemDto]
    func getItem(userId: String, itemId: String) async throws -> BaseItemDto
    func getSimilarItems(itemId: String, userId: String, limit: Int) async throws -> [BaseItemDto]
    /// Callers go through the extension's `enableTotalRecordCount:` /
    /// `includeProviderIds:` labels; see `SearchItemsExtras`.
    func searchItems(userId: String, searchTerm: String, includeItemTypes: [BaseItemKind], limit: Int, extras: SearchItemsExtras) async throws -> [BaseItemDto]

    func getSeasons(seriesId: String, userId: String) async throws -> [BaseItemDto]
    func getEpisodes(seriesId: String, seasonId: String, userId: String) async throws -> [BaseItemDto]
    /// A season's episodes as (id, title) pairs only — what prev/next episode
    /// navigation needs. **Prefer this over `getEpisodes` wherever the full DTO
    /// is not read**: the same season measured 9.0× smaller without the fields
    /// `getEpisodes` asks for. Its cache key is outside `userDataCachePrefixes`
    /// because the payload carries no userData at all; see the implementation.
    func getEpisodeRefs(seriesId: String, seasonId: String, userId: String) async throws -> [EpisodeReference]
    /// Every AVAILABLE episode of a series, all seasons, as (id, title, season
    /// number) in the server's order — what prev/next needs to cross a season
    /// boundary. One light request; missing (virtual) episodes are left out.
    /// Feed it to `seriesEpisodeChain` rather than to the navigator directly.
    func getSeriesEpisodeRefs(seriesId: String, userId: String) async throws -> [EpisodeReference]
    /// Every episode file of a series as (season, first, last) — no fields, no
    /// userData, no images. Read by the missing-episodes check only.
    func getEpisodeNumbering(seriesId: String, userId: String) async throws -> [EpisodeNumbering]
    func getNextUp(seriesId: String, userId: String) async throws -> BaseItemDto?

    /// Next-up episodes across ALL in-progress series (the global "Next Up"
    /// rail on Home). Unlike `getNextUp(seriesId:)` this omits the series
    /// filter, so the server returns the next unwatched episode for every show
    /// the user has started.
    func getNextUpEpisodes(userId: String, limit: Int) async throws -> [BaseItemDto]
    /// « Retirer de À suivre »: drops the series from the next-up rail until
    /// its next-up episode changes (`NextUpHiddenList`, stored in the
    /// account's display preferences — every device of the account follows).
    func hideFromNextUp(seriesId: String, episodeId: String, userId: String) async throws
    /// Episodes due to air soon. Carries a default no-op so hand-written test
    /// mocks need not stub a rail they don't exercise — the `SyncPlayAPI`
    /// pattern.
    func getUpcomingEpisodes(userId: String, limit: Int) async throws -> [BaseItemDto]
    /// Every series of the library with what says whether the user follows it:
    /// its status, TMDb id, favourite mark and episode counts (all / unwatched).
    func getSeriesProgress(userId: String) async throws -> [BaseItemDto]
    /// `items` without what the age cap hides, an episode judged on its series'
    /// rating too — for a list that is not one of these queries (« En direct »:
    /// what other people watch). Throws when a series' rating could not be read. The
    /// default hides nothing: test mocks have no cap.
    func titlesPassingAgeCap(_ items: [BaseItemDto], userId: String) async throws -> [BaseItemDto]
    /// Server-held trailers for an item. Same default-no-op reasoning.
    func getLocalTrailers(itemId: String, userId: String) async throws -> [BaseItemDto]

    /// Clears the user's played/progress state for the given item. Used by
    /// Privacy & Security → Clear Continue Watching to drop resume points
    /// without leaking what was being watched.
    func markItemUnplayed(itemId: String, userId: String) async throws

    /// Marks the item as fully played (watched). For a series or season the
    /// server cascades the state to every child episode. Counterpart to
    /// `markItemUnplayed`. `datePlayed` is the day it was watched: with `nil`
    /// the server keeps the date the item already has, or takes its own clock.
    /// A date also counts as one more play. The REQUIREMENT carries the date
    /// (callers without one use the two-argument form of the extension): on
    /// the extension alone, a mock or an existential would lose it.
    func markItemPlayed(itemId: String, userId: String, datePlayed: Date?) async throws

    /// Marks/unmarks the item as a user favorite (heart).
    func setFavorite(itemId: String, userId: String, favorite: Bool) async throws

    /// Fresh userData for one item via the lightweight
    /// `GET /UserItems/{id}/UserData`, or `nil` when the server predates it
    /// (< 10.10) or its version isn't known yet. **Prefer `fetchUserData`** —
    /// it owns the fallback, so a call site can't accidentally ship the
    /// "returns nil on old servers" branch as "no refresh happened".
    ///
    /// Carries a default implementation returning `nil` so hand-written mocks
    /// keep compiling and transparently exercise the full-item fallback.
    func getItemUserData(itemId: String, userId: String) async throws -> UserItemDataDto?

    /// Fresh userData of SEVERAL items by id, in one light request (per 100
    /// ids), uncached — what puts a page of posters' watched marks right
    /// without re-running the queries behind its rows. An id the server does
    /// not answer for is absent.
    func getUserData(itemIds: [String], userId: String) async throws -> [String: UserItemDataDto]

    /// Drops every cached answer that carries userData (watched marks, resume
    /// positions, next up). For a change made ELSEWHERE — another device while
    /// this app was away — and what a watched mark drops.
    func invalidateUserDataCaches()

    /// Filmography for a person (persons are items — fetch the person's own
    /// bio via `getItem` with the person id). `includeProviderIds`: each
    /// item's TMDb id, asked only while the actor page's Seerr section may
    /// show — what tells an owned title from a missing one.
    func getPersonItems(personId: String, userId: String, limit: Int, includeProviderIds: Bool) async throws -> [BaseItemDto]

    /// Persons matching `searchTerm`, for the search screen's person row.
    /// Returns `BaseItemDto` (persons are Jellyfin items), so scoring and image
    /// URLs work exactly as they do for titles — no second result model.
    func searchPersons(userId: String, searchTerm: String, limit: Int) async throws -> [BaseItemDto]

    /// BoxSet collections containing the given item. Uses the server's
    /// reverse-lookup endpoint when the server is KNOWN to be 12.0+
    /// (`ServerVersion.collectionsReverseLookup`); 10.x servers — and an
    /// unknown version — fall back to matching `tmdbCollectionId` against the
    /// boxset list, without probing the endpoint.
    func getCollections(containingItemId: String, tmdbCollectionId: String?, userId: String) async throws -> [BaseItemDto]

    /// BoxSet collections whose members live in the given libraries, merged
    /// and name-sorted. Issued ONLY when the server is KNOWN to be 12.0+
    /// (`ServerVersion.libraryScopedCollections`): a 10.x server ignores
    /// `parentId` for BoxSets and would answer with every collection it has,
    /// so below the threshold — and while the version is unknown — this
    /// returns `[]` without a round-trip. Empty `libraryIds` also answers `[]`.
    func getLibraryCollections(userId: String, libraryIds: [String]) async throws -> [BaseItemDto]
}

/// Playback: stream resolution, intro/outro segments, and Jellyfin progress reporting.
public protocol PlaybackAPI: Sendable {
    /// `mediaSourceId` pins a specific version of a multi-source item (the
    /// user's pick from the detail screen's version row). `nil` — the common
    /// case — lets `MediaSourceQuality` rank the sources and choose, which is
    /// also what the badge row describes. A stale id falls back to the ranked
    /// pick rather than failing playback.
    func getPlaybackInfo(
        itemId: String,
        userId: String,
        maxBitrate: Int,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        mediaSourceId: String?
    ) async throws -> PlaybackInfo

    func getMediaSegments(itemId: String, includeSegmentTypes: [MediaSegmentType]?) async throws -> [MediaSegmentDto]

    /// Reports that playback has started. Fire-and-forget; errors are silently ignored.
    func reportPlaybackStart(itemId: String, mediaSourceId: String?, playSessionId: String?, positionTicks: Int?, playMethod: PlayMethod) async
    /// Reports current playback position. Fire-and-forget; errors are silently ignored.
    func reportPlaybackProgress(itemId: String, mediaSourceId: String?, playSessionId: String?, positionTicks: Int?, isPaused: Bool, playMethod: PlayMethod) async
    /// Reports that playback has stopped at the given position. Fire-and-forget; errors are silently ignored.
    /// `liveStreamId` — when non-nil, tells the server to release the live
    /// stream it opened for this session.
    func reportPlaybackStopped(itemId: String, mediaSourceId: String?, playSessionId: String?, positionTicks: Int?, liveStreamId: String?) async

    /// Kills the server-side encoding job backing this play session. Idempotent
    /// server-side — a no-op when the session wasn't transcoding — so callers
    /// fire it unconditionally rather than trying to guess.
    func stopEncoding(playSessionId: String) async

    /// Keeps this play session's server-side encoding job alive. Only meaningful
    /// on a transcoding session — a no-op otherwise.
    func pingPlaybackSession(playSessionId: String) async

    /// Releases a live stream opened by a PlaybackInfo negotiation whose
    /// playback never started. The nominal path doesn't need this — the
    /// `liveStreamId` handed to the stop report is enough.
    func closeLiveStream(liveStreamId: String) async
}

/// Empty default implementations, same discipline as `SyncPlayAPI`: hand-written
/// conformances (test mocks) shouldn't have to stub session-lifecycle calls they
/// don't exercise.
public extension PlaybackAPI {
    func stopEncoding(playSessionId: String) async {}
    func pingPlaybackSession(playSessionId: String) async {}
    func closeLiveStream(liveStreamId: String) async {}
}

/// Admin-only operations: user management, activity log, system info, media
/// folders. Calls return 401/403 when the authenticated user isn't an
/// administrator — view models gate entry on `AppState.isAdministrator` so the
/// privileged surfaces never render for non-admins in the first place.
///
/// Device and session listing already live on `AuthAPI` (the server returns the
/// full fleet when the caller is admin, the caller's own devices otherwise), so
/// admin screens reuse those methods rather than duplicating them here.
public protocol AdminAPI: Sendable {
    /// Fetch a single user by id. Used by the admin user detail screen to
    /// re-hydrate the full `UserDto` (including `policy` and `configuration`)
    /// before editing.
    func getUserByID(id: String) async throws -> UserDto
    /// Create a new user. `password` is optional — Jellyfin allows passwordless
    /// accounts guarded by server policy.
    func createUserByName(name: String, password: String?) async throws -> UserDto
    /// Replace a user's profile (name, auto-login flag, etc.). Policy and
    /// password live on their own dedicated endpoints.
    func updateUser(id: String, user: UserDto) async throws
    /// Replace a user's policy (permissions, library access, parental rating).
    func updateUserPolicy(id: String, policy: UserPolicy) async throws
    /// Set a user's password. `resetPassword: true` clears without replacing —
    /// the user is prompted to set a new one on their next login.
    func updateUserPassword(id: String, newPassword: String, resetPassword: Bool) async throws
    /// Permanently delete a user. Callers must confirm client-side; the server
    /// also enforces "cannot delete the last admin".
    func deleteUser(id: String) async throws

    /// Lists every media folder (library) on the server. Used by the user
    /// access tab to render the per-library grant checklist.
    func getMediaFolders() async throws -> [BaseItemDto]

    /// Paginated activity log. `minDate` filters to entries newer than the
    /// given timestamp; pass `nil` to fetch everything.
    func getActivityLogEntries(startIndex: Int, limit: Int, minDate: Date?) async throws -> (entries: [ActivityLogEntry], total: Int)

    /// Server system info (version, OS, hardware) — admin-only because it
    /// exposes paths and architecture.
    func getSystemInfo() async throws -> SystemInfo

    // MARK: Plugins

    /// Lists installed plugins. Each entry carries `status` (`.active`,
    /// `.disabled`, `.restart`, etc.) and a `canUninstall` flag.
    func getInstalledPlugins() async throws -> [PluginInfo]
    /// Enables a previously-disabled plugin. Server may need a restart.
    func enablePlugin(id: String, version: String) async throws
    /// Disables a plugin without uninstalling. Server may need a restart.
    func disablePlugin(id: String, version: String) async throws
    /// Uninstalls a specific version of a plugin. Server may need a restart.
    func uninstallPlugin(id: String, version: String) async throws

    // MARK: Plugin catalog

    /// Lists packages available from server-configured repositories.
    /// `PackageInfo.versions` holds the installable build list.
    func getPluginCatalog() async throws -> [PackageInfo]
    /// Installs a package by name. `version` and `repositoryURL` are optional —
    /// omitted means "latest from any configured repo".
    func installPackage(name: String, assemblyGuid: String?, version: String?, repositoryURL: String?) async throws

    // MARK: Scheduled tasks

    /// Lists server scheduled tasks. Visible-only by default (`isHidden: false`).
    func getScheduledTasks(includeHidden: Bool) async throws -> [TaskInfo]
    /// Starts a task. Fire-and-forget — the server runs it asynchronously;
    /// `getScheduledTasks()` reflects the new state on next poll.
    func startTask(id: String) async throws
    /// Cancels a running task.
    func stopTask(id: String) async throws

    // MARK: Server config (named)

    /// Fetches the server's encoding config. Returns the raw `EncodingOptions`
    /// decoded from the named-configuration blob.
    func getEncodingOptions() async throws -> EncodingOptions
    /// Replaces the server's encoding config. Round-trips through `AnyJSON`
    /// since the SDK's named-configuration endpoint is type-erased.
    func updateEncodingOptions(_ options: EncodingOptions) async throws

    // MARK: Network config

    /// Fetches the server's network config (ports, base URL, LAN subnets, etc.).
    /// Returns the raw `NetworkConfiguration` decoded from the named-configuration blob.
    func getNetworkConfiguration() async throws -> NetworkConfiguration
    /// Replaces the server's network config. Caution: mis-setting ports or
    /// published URLs can lock clients out of the server — the screen surfaces
    /// that risk in a footer before save.
    func updateNetworkConfiguration(_ config: NetworkConfiguration) async throws

    // MARK: Logs

    /// Lists server log files (name, size, timestamps). Newest first.
    func getServerLogs() async throws -> [LogFile]
    /// Fetches the full contents of a log file by name. Can be large —
    /// callers should truncate before rendering.
    func getLogFileContents(name: String) async throws -> String

    // MARK: API Keys
    //
    // Security-sensitive. Jellyfin returns key tokens in list responses
    // (unlike the "show-once" patterns in AWS IAM etc.), so treating these
    // as recoverable is fine — but we still mask by default in the UI.
    // Never log values, never send to analytics, never embed in URLs.

    /// Lists all API keys registered on the server. Each entry carries the
    /// full `accessToken` — UI code MUST treat it as secret.
    func getApiKeys() async throws -> [AuthenticationInfo]
    /// Creates a new API key scoped to the given app label. The server
    /// returns `Void`; the caller is expected to refetch and show the
    /// newest entry to the user.
    func createApiKey(app: String) async throws
    /// Revokes a key by its token value. Irreversible on the server side
    /// — clients using the revoked key start getting 401s immediately.
    func revokeApiKey(key: String) async throws

    // MARK: Live TV sources
    //
    // The server has no list endpoint for its sources: they are read from the
    // `livetv` named configuration (`TunerHosts`). Gated on the policy's
    // `EnableLiveTvManagement` as well as `IsAdministrator`.

    /// The channel sources (`TunerHosts`) of the server's `livetv` configuration.
    func getLiveTvSources() async throws -> [LiveTvSource]
    /// Adds an M3U list (`POST /LiveTv/TunerHosts`). The server reads the list
    /// before saving it and queues its own guide refresh; a list it cannot read
    /// throws `JellyfinError.liveTvSourceUnreadable` and nothing is saved. A
    /// body that is not a list is NOT refused: 10.11 saves an HTML page as a
    /// tuner with zero channels (bench, 13/12). Returns the saved tuner's id,
    /// read from the POST's answer (nil if it carries none) — the only way the
    /// setup assistant names the tuner it created.
    @discardableResult
    func addLiveTvM3USource(url: String, name: String?, tunerCount: Int) async throws -> String?
    /// Removes a source (`DELETE /LiveTv/TunerHosts?id=`). The server does NOT
    /// refresh the guide on a removal: its channels stay listed until the next
    /// `RefreshGuide` run — the caller starts one.
    func removeLiveTvSource(id: String) async throws

    // MARK: Live TV guides
    //
    // The guides are the `ListingProviders` of the same `livetv` configuration.
    // Linking the server's channels to a guide is the APP's job
    // (`GuideChannelMatcher`): Jellyfin may match nothing by itself.

    /// The programme guides (`ListingProviders`) of the server's `livetv` configuration.
    func getLiveTvGuides() async throws -> [LiveTvGuide]
    /// Adds an XMLTV guide (`POST /LiveTv/ListingProviders?validateListings=true`,
    /// every tuner). A missing server file is refused (404) and throws
    /// `JellyfinError.liveTvGuideUnreadable`; an unreachable ADDRESS is saved
    /// anyway (only `getLiveTvGuideChannels` finds out). The server queues its
    /// own guide refresh.
    func addLiveTvXmltvGuide(url: String) async throws -> LiveTvGuide
    /// Removes a guide (`DELETE /LiveTv/ListingProviders?id=`); the server
    /// queues its own guide refresh (measured on 10.11).
    func removeLiveTvGuide(id: String) async throws
    /// The server's channels, the guide's channels and the links already held
    /// (`GET /LiveTv/ChannelMappingOptions?providerId=`). The server reads the
    /// guide to answer: one it cannot read throws `liveTvGuideUnreadable`.
    func getLiveTvGuideChannels(guideId: String) async throws -> LiveTvGuideChannels
    /// Links server channels to guide channels in ONE save of the guide
    /// (`LiveTvGuideLinkWrite`): the `livetv` configuration read fresh, the
    /// guide's entry sent back whole with the links added to its mappings
    /// (`POST /LiveTv/ListingProviders`, no validation). The server reads no
    /// channel list for it and queues one guide refresh. Throws when the guide
    /// is no longer listed; nothing is sent when every link is already held.
    func linkLiveTvGuideChannels(guideId: String, links: [GuideChannelMatcher.Link]) async throws -> LiveTvGuideLinkWrite.Outcome
    /// One scheduled task (`GET /ScheduledTasks/{id}`) — the guide refresh's
    /// progress is polled through it.
    func getScheduledTask(id: String) async throws -> TaskInfo

    // MARK: Metadata editor (P3b)

    /// Persists edits to a `BaseItemDto` — name, overview, cast, provider
    /// ids, etc. The server accepts the full DTO and diffs internally, so
    /// callers send the edited object without worrying about change-sets.
    func updateItem(id: String, item: BaseItemDto) async throws
    /// Kicks off a metadata + image refresh. `fullRefresh` passes
    /// `.fullRefresh` for both modes; `replaceAll*` wipes local edits and
    /// re-pulls everything from the active providers.
    func refreshItem(
        id: String,
        metadataMode: MetadataRefreshMode,
        imageMode: MetadataRefreshMode,
        replaceAllMetadata: Bool,
        replaceAllImages: Bool
    ) async throws
    /// Deletes an item from the library. Whether the underlying files are
    /// also removed is controlled by the server's `DeleteContent` policy —
    /// clients can't opt in/out per-call.
    func deleteItem(id: String) async throws

    /// Instructs the server to fetch an image from a URL and attach it to
    /// the item under the given type. Preferred over raw-bytes upload when
    /// the admin has a URL handy — the server does the download, we don't
    /// proxy bytes through the phone.
    ///
    /// Uses `JellyfinAPI.ImageType` (not the narrower `CinemaxKit.ImageType`
    /// exposed by `ImageURLBuilder`) because admin workflows need the full
    /// Jellyfin image-type surface (Disc, Art, BoxRear, Screenshot, …) that
    /// the UI builder doesn't model.
    /// Artwork the metadata providers offer for an item, already ranked for
    /// display. Backs the remote-image picker; `downloadRemoteImage` applies
    /// whichever candidate the user taps.
    func getRemoteImages(
        itemId: String,
        type: JellyfinAPI.ImageType,
        includeAllLanguages: Bool,
        limit: Int,
        preferredLanguage: String?
    ) async throws -> [RemoteImageCandidate]
    func downloadRemoteImage(itemId: String, type: JellyfinAPI.ImageType, imageURL: String) async throws
    /// Deletes an image from an item. `index` is required for image types
    /// that can have multiples (Backdrop); pass `nil` for singleton types.
    func deleteItemImage(id: String, type: JellyfinAPI.ImageType, index: Int?) async throws

    /// Remote-metadata search (TMDB / IMDB / etc.) scoped to movies.
    func searchRemoteMovies(query: MovieInfoRemoteSearchQuery) async throws -> [RemoteSearchResult]
    /// Remote-metadata search scoped to series.
    func searchRemoteSeries(query: SeriesInfoRemoteSearchQuery) async throws -> [RemoteSearchResult]
    /// Applies a remote search result — server overwrites the item's metadata
    /// from the chosen provider entry. `replaceAllImages` is destructive to
    /// any manually-uploaded artwork; surface that in the UI.
    func applyRemoteSearchResult(itemId: String, result: RemoteSearchResult, replaceAllImages: Bool) async throws
}

/// SyncPlay ("Watch Together"): group discovery / membership and realtime
/// transport control. Every method is hand-built over `URLSession` (the SDK
/// doesn't model these endpoints) in `JellyfinAPIClient+SyncPlay.swift`.
///
/// All members carry default implementations below so the many `APIClientProtocol`
/// test mocks keep compiling without an explicit SyncPlay override — only the
/// real client (and any mock that opts in) needs to implement them.
public protocol SyncPlayAPI: RealtimeSocketAPI {
    /// Lists the groups currently open on the server (`GET /SyncPlay/List`).
    func syncPlayListGroups() async throws -> [SyncPlayGroup]
    /// Creates a new group and joins it (`POST /SyncPlay/New`). The server
    /// echoes a `GroupJoined` update over the socket with the authoritative id.
    func syncPlayNewGroup(name: String) async throws
    /// Joins an existing group (`POST /SyncPlay/Join`).
    func syncPlayJoinGroup(groupId: String) async throws
    /// Leaves the current group (`POST /SyncPlay/Leave`).
    func syncPlayLeaveGroup() async throws

    /// Broadcasts a pause to every participant (`POST /SyncPlay/Pause`). The
    /// server echoes the command back — applying that echo is what pauses us.
    func syncPlayPause() async throws
    /// Broadcasts a resume (`POST /SyncPlay/Unpause`).
    func syncPlayUnpause() async throws
    /// Broadcasts a seek to the given tick position (`POST /SyncPlay/Seek`).
    func syncPlaySeek(positionTicks: Int) async throws

    /// Reports this client is ready/playing at a position (`POST /SyncPlay/Ready`).
    func syncPlayReady(positionTicks: Int, isPlaying: Bool, playlistItemId: String?) async throws
    /// Reports this client is buffering (`POST /SyncPlay/Buffering`).
    func syncPlayBuffering(positionTicks: Int, isPlaying: Bool, playlistItemId: String?) async throws

    /// Sets the group's playing queue (`POST /SyncPlay/SetNewQueue`). v1 sends a
    /// single-item queue when the creator starts playback.
    func syncPlaySetNewQueue(itemIds: [String], startPositionTicks: Int) async throws

    /// Fetches the server's UTC round-trip timestamps for clock-offset
    /// estimation (`GET /GetUtcTime`).
    func syncPlayGetUtcTime() async throws -> SyncPlayUtcTime

}

public extension SyncPlayAPI {
    func syncPlayListGroups() async throws -> [SyncPlayGroup] { [] }
    func syncPlayNewGroup(name: String) async throws {}
    func syncPlayJoinGroup(groupId: String) async throws {}
    func syncPlayLeaveGroup() async throws {}
    func syncPlayPause() async throws {}
    func syncPlayUnpause() async throws {}
    func syncPlaySeek(positionTicks: Int) async throws {}
    func syncPlayReady(positionTicks: Int, isPlaying: Bool, playlistItemId: String?) async throws {}
    func syncPlayBuffering(positionTicks: Int, isPlaying: Bool, playlistItemId: String?) async throws {}
    func syncPlaySetNewQueue(itemIds: [String], startPositionTicks: Int) async throws {}
    func syncPlayGetUtcTime() async throws -> SyncPlayUtcTime {
        SyncPlayUtcTime(requestReceptionTime: Date(), responseTransmissionTime: Date())
    }
}

// MARK: - Realtime socket

/// Where and as whom to open Jellyfin's realtime `/socket`, shared by every
/// consumer of it.
///
/// It is an **endpoint**, not a socket: the app is allowed exactly one connection
/// (Jellyfin keys a session on device + client + user, so a second one makes
/// every message arrive twice), and `JellyfinSocketHub` is what owns it. Handing
/// out a socket per slice is precisely the shape that made Watch Together and
/// remote control mutually exclusive.
public protocol RealtimeSocketAPI: Sendable {
    /// `nil` when not connected or unauthenticated.
    func makeRealtimeSocketEndpoint() -> RealtimeSocketEndpoint?
}

public extension RealtimeSocketAPI {
    func makeRealtimeSocketEndpoint() -> RealtimeSocketEndpoint? { nil }
}

// MARK: - Remote control ("Play on…")

/// Driving *another* Jellyfin session — the "Play on…" picker. Deliberately its
/// own slice rather than an addition to `PlaybackAPI` (which reports on *local*
/// playback) or `AuthAPI` (which owns session *listing*): this is the one place
/// the app acts on a device other than itself, and keeping it nameable keeps
/// that blast radius visible.
///
/// Both members carry empty default implementations, on the `SyncPlayAPI` model,
/// so hand-written test mocks compile without stubbing calls they don't exercise.
public protocol RemoteControlAPI: RealtimeSocketAPI {
    /// Sessions the given user is allowed to drive. Uses Jellyfin's
    /// `controllableByUserId` filter, so **no elevated rights are needed** —
    /// unlike the bare `getActiveSessions` query, which the server limits to
    /// the caller's own sessions for a non-admin (see the note on that method).
    /// `cached: true` serves a 30 s TTL — for the on-SCREEN probe that only
    /// decides whether to draw the button. The picker sheet must pass
    /// `false` (the default): its list is what a command is sent against.
    func getControllableSessions(userId: String, cached: Bool) async throws -> [SessionInfoDto]

    /// Tells a session to play an item now (`PlayNow`). Fire-and-forget by
    /// design: this app sends and stops there — see the "Remote control"
    /// section in CLAUDE.md for why the sender keeps no controls.
    func playOnSession(
        sessionId: String,
        itemIds: [String],
        startPositionTicks: Int?,
        mediaSourceId: String?
    ) async throws

    /// Sends a plain message to another session (`POST /Sessions/{id}/Message`).
    ///
    /// This is the ONLY notification primitive Jellyfin offers — there is no
    /// invitation concept — so a Watch Together invite is literally a message
    /// telling someone a session is open. Every other client renders it as a
    /// bare toast, which is exactly what it is; the recipient joins from the
    /// « En direct » row rather than from the message.
    ///
    /// Reaching another user's session requires `/Sessions`, so this is
    /// **admin-only in practice** — `getControllableSessions` returns the
    /// caller's own sessions and nothing else.
    func sendMessage(sessionId: String, header: String, text: String, timeoutMs: Int?) async throws

    /// A message that also carries a Watch Together invitation, which another
    /// JellyGlass says in its own language; any other client shows `text`.
    func sendInvitation(
        _ invitation: SessionInvitation, sessionId: String, header: String, text: String, timeoutMs: Int
    ) async throws

    /// Declares this device's capabilities so the server marks the session
    /// remote-controllable. The receiving counterpart of `playOnSession`, and a
    /// prerequisite for this app appearing in ANY client's target list —
    /// including its own. Pass `false` to withdraw (the user's opt-out).
    func publishCapabilities(supportsMediaControl: Bool) async throws

    /// Tells another of this user's sessions to stop playing
    /// (`POST /Sessions/{id}/Playing/Stop`) — « Reprendre ici » takes the
    /// playback over. The receiver closes its player as for any close.
    func stopSession(sessionId: String) async throws

}

public extension RemoteControlAPI {
    /// No-op default for test mocks. **Never give it a default argument**: a
    /// call that leaned on it (`api.getControllableSessions(userId:)` on an
    /// `any RemoteControlAPI`) bound STATICALLY to this extension method — a
    /// default argument is not part of the requirement — and returned `[]`
    /// without ever reaching the server, whatever the conforming type. That is
    /// how the « Lire sur… » picker said « Aucun appareil disponible » while the
    /// fiche, calling the concrete client, drew the button (2026-09-26).
    func getControllableSessions(userId: String, cached: Bool) async throws -> [SessionInfoDto] { [] }
    func playOnSession(
        sessionId: String,
        itemIds: [String],
        startPositionTicks: Int?,
        mediaSourceId: String?
    ) async throws {}
    func publishCapabilities(supportsMediaControl: Bool) async throws {}
    func sendMessage(sessionId: String, header: String, text: String, timeoutMs: Int?) async throws {}
    func sendInvitation(
        _ invitation: SessionInvitation, sessionId: String, header: String, text: String, timeoutMs: Int
    ) async throws {}
    func stopSession(sessionId: String) async throws {}
}

// MARK: - Playlists

/// Creating playlists and changing their contents. Its own slice rather than an
/// addition to `LibraryAPI` because everything here **writes** to the user's
/// library, where `LibraryAPI` reads it — the same reason `RemoteControlAPI` is
/// separate from `AuthAPI`'s session listing.
///
/// Every member carries a default implementation (the `SyncPlayAPI` model) so
/// the many hand-written `APIClientProtocol` mocks keep compiling without
/// stubbing playlist calls they don't exercise.
public protocol PlaylistAPI: Sendable {
    /// Playlists visible to the user, sorted by name.
    func getPlaylists(userId: String) async throws -> [BaseItemDto]
    /// Creates a playlist seeded with `itemIds`, returning the new playlist id.
    func createPlaylist(name: String, itemIds: [String], userId: String) async throws -> String
    func addToPlaylist(playlistId: String, itemIds: [String], userId: String) async throws
    /// `entryIds` are playlist ENTRY ids (`BaseItemDto.playlistItemID`), not item
    /// ids — an item can appear twice and each occurrence is addressed
    /// separately. Only `getPlaylistItems` populates them.
    func removeFromPlaylist(playlistId: String, entryIds: [String]) async throws
    /// Moves an entry to `newIndex` (0-based), its final place among ALL the
    /// playlist's entries — those the age cap hides included, see
    /// `getPlaylistEntryOrder`. Entry id, as above.
    func movePlaylistItem(playlistId: String, entryId: String, newIndex: Int) async throws
    /// A playlist's contents in playlist order, each carrying its entry id.
    func getPlaylistItems(playlistId: String, userId: String) async throws -> [BaseItemDto]
    /// Whether the user may add, move and remove entries: the playlist's owner,
    /// or someone it is shared with for editing — not an administrator as such,
    /// whom `canDelete` covers.
    func canEditPlaylist(playlistId: String, userId: String) async throws -> Bool
    /// Every entry id in playlist order, those the age cap hides included: what
    /// a move is counted in. `nil` without a cap — `getPlaylistItems` hides
    /// nothing then, and nothing is asked.
    func getPlaylistEntryOrder(playlistId: String, userId: String) async throws -> [String]?
    /// The first `limit` entries of a playlist and how many it holds in all —
    /// what a playlist card needs for its cover and its count, without reading
    /// the whole playlist.
    func getPlaylistPreview(playlistId: String, userId: String, limit: Int) async throws -> PlaylistPreviewPage
    /// Deletes the playlist itself (its contents stay in the library). The
    /// server refuses unless the user owns it or is an administrator — answer
    /// `BaseItemDto.canDelete` before offering it.
    func deletePlaylist(playlistId: String) async throws
    /// Renames the playlist, leaving its entries and its shares untouched.
    func renamePlaylist(playlistId: String, name: String) async throws
}

/// A playlist's first entries plus its total — see `PlaylistAPI.getPlaylistPreview`.
public struct PlaylistPreviewPage: Sendable {
    /// The first entries, in playlist order.
    public let items: [BaseItemDto]
    /// Every entry the playlist holds, not just `items`.
    public let totalCount: Int

    public init(items: [BaseItemDto], totalCount: Int) {
        self.items = items
        self.totalCount = totalCount
    }
}

public extension PlaylistAPI {
    func getPlaylists(userId: String) async throws -> [BaseItemDto] { [] }
    func createPlaylist(name: String, itemIds: [String], userId: String) async throws -> String { "" }
    func addToPlaylist(playlistId: String, itemIds: [String], userId: String) async throws {}
    func removeFromPlaylist(playlistId: String, entryIds: [String]) async throws {}
    func movePlaylistItem(playlistId: String, entryId: String, newIndex: Int) async throws {}
    func getPlaylistItems(playlistId: String, userId: String) async throws -> [BaseItemDto] { [] }
    func canEditPlaylist(playlistId: String, userId: String) async throws -> Bool { true }
    func getPlaylistEntryOrder(playlistId: String, userId: String) async throws -> [String]? { nil }
    func getPlaylistPreview(playlistId: String, userId: String, limit: Int) async throws -> PlaylistPreviewPage {
        PlaylistPreviewPage(items: [], totalCount: 0)
    }
    func deletePlaylist(playlistId: String) async throws {}
    func renamePlaylist(playlistId: String, name: String) async throws {}
}

// MARK: - User preferences

/// Server-side DisplayPreferences (the per-user Seerr configuration lives
/// there). Conformance is declared in `JellyfinAPIClient+DisplayPreferences.swift`.
public protocol UserPreferencesAPI: Sendable {
    func getDisplayPreferences(id: String, client: String, userId: String?) async throws -> DisplayPreferencesDto
    func updateDisplayPreferences(_ prefs: DisplayPreferencesDto, id: String, client: String, userId: String?) async throws
}

public extension UserPreferencesAPI {
    func getDisplayPreferences(id: String, client: String, userId: String?) async throws -> DisplayPreferencesDto {
        throw JellyfinError.notConnected
    }
    func updateDisplayPreferences(_ prefs: DisplayPreferencesDto, id: String, client: String, userId: String?) async throws {
        throw JellyfinError.notConnected
    }
}

/// Live TV channels. Conformance is declared in `JellyfinAPIClient+LiveTv.swift`.
public protocol LiveTvAPI: Sendable {
    /// The ONE channel order of the app (`LiveChannelOrder`): favourites first, then the others, each group by channel number then name — never play history.
    func getLiveTvChannels(userId: String) async throws -> [LiveChannel]
    /// Every programme on air now, ONE request (`GET /LiveTv/Programs?isAiring=true`), flags read on the device.
    func getAiringPrograms(userId: String) async throws -> [LiveProgramme]
    /// One channel, from now to `until`, sorted by start.
    func getChannelPrograms(channelId: String, userId: String, until: Date) async throws -> [LiveProgramme]
    /// Drops the cached channel list (`livetv-channels-`), so the next
    /// `getLiveTvChannels` asks the server. Used before the admin's delayed
    /// re-read after a source change: the immediate re-read had cached the
    /// server's answer from before it finished processing the change.
    func invalidateLiveTvChannels()
    /// Drops everything the guide feeds: the channel list (its current
    /// programmes), the airing list and every channel's schedule
    /// (`livetv-channels-`, `livetv-airing-`, `livetv-programs-`). Used once a
    /// guide refresh has ended, so the « TV » tab fills without a relaunch.
    func invalidateLiveTvGuide()
}

public extension LiveTvAPI {
    func getLiveTvChannels(userId: String) async throws -> [LiveChannel] { [] }
    /// No-op default (mocks cache nothing). A requirement of the protocol, so
    /// a call on an existential reaches the real client's witness; no default
    /// argument (the protocol-extension trap of « Lire sur… »).
    func invalidateLiveTvChannels() {}
    /// No-op default, same reasons as `invalidateLiveTvChannels`.
    func invalidateLiveTvGuide() {}
    func getAiringPrograms(userId: String) async throws -> [LiveProgramme] { [] }
    func getChannelPrograms(channelId: String, userId: String, until: Date) async throws -> [LiveProgramme] { [] }
}

// MARK: - Subtitle search

/// Finding a missing subtitle through the server's own providers. Open to an
/// administrator or an account with `EnableSubtitleManagement`; anyone else is
/// answered 403 (`JellyfinError.forbidden`). Implemented in
/// `JellyfinAPIClient+Subtitles.swift`.
public protocol SubtitleSearchAPI: Sendable {
    /// What the server's providers hold for one file, in the server's order.
    /// `itemId` names the FILE: a version is a video of its own on the server,
    /// whose id is its media source id. `language` is a three-letter code.
    /// An empty list says nothing of why: nothing found, no provider installed
    /// and a provider in error all answer it.
    func searchRemoteSubtitles(itemId: String, language: String) async throws -> [RemoteSubtitleInfo]
    /// Asks the server to fetch one result and put it beside the file. Success
    /// means « request received » only: the server answers it even when the
    /// provider refused, so the caller reads `getMediaSources` for the track.
    func downloadRemoteSubtitle(itemId: String, subtitleId: String) async throws
    /// An item's versions with their tracks as the server holds them NOW: never
    /// cached, unlike `getItem`.
    func getMediaSources(itemId: String, userId: String) async throws -> [MediaSourceInfo]
}

public extension SubtitleSearchAPI {
    func searchRemoteSubtitles(itemId: String, language: String) async throws -> [RemoteSubtitleInfo] { [] }
    func downloadRemoteSubtitle(itemId: String, subtitleId: String) async throws {}
    func getMediaSources(itemId: String, userId: String) async throws -> [MediaSourceInfo] { [] }
}

// MARK: - Aggregate

/// Umbrella protocol kept as the default dependency type — view models and
/// screens that touch multiple domains (e.g. `HomeViewModel`,
/// `MediaDetailViewModel`) depend on this. Leaf components should prefer the
/// narrower sub-protocol they actually need.
public typealias APIClientProtocol = ServerAPI & AuthAPI & LibraryAPI & PlaybackAPI & AdminAPI & SyncPlayAPI & RemoteControlAPI & PlaylistAPI & UserPreferencesAPI & LiveTvAPI & SubtitleSearchAPI

// MARK: - Default arguments

public extension LibraryAPI {
    func markItemPlayed(itemId: String, userId: String) async throws {
        try await markItemPlayed(itemId: itemId, userId: userId, datePlayed: nil)
    }

    /// Default: pretend the lightweight endpoint doesn't exist. Every mock
    /// inherits this and therefore exercises `fetchUserData`'s fallback, which
    /// is the branch that must keep working on every supported server.
    func getItemUserData(itemId: String, userId: String) async throws -> UserItemDataDto? { nil }

    func getMediaLanguages(
        userId: String, parentId: String?, includeItemTypes: [BaseItemKind]
    ) async throws -> MediaLanguageCodes { MediaLanguageCodes() }

    /// Default: nothing known (mocks stub what they need).
    func getUserData(itemIds: [String], userId: String) async throws -> [String: UserItemDataDto] { [:] }

    /// No-op default (mocks cache nothing). A requirement of the protocol, so
    /// a call on an existential reaches the real client's witness.
    func invalidateUserDataCaches() {}

    /// Fresh userData for `itemId`, whatever the server supports: the
    /// lightweight read when available, a full `getItem` otherwise.
    ///
    /// Takes ids and returns a DTO rather than accepting the item and handing
    /// back an updated copy: passing a non-`Sendable` `BaseItemDto` *into* a
    /// nonisolated async call from a `@MainActor` view model is a region
    /// transfer of a value the main actor still holds. Returning one is fine
    /// (freshly decoded, disconnected region) — which is why the splice happens
    /// at the call site, on the actor that owns the item.
    func fetchUserData(itemId: String, userId: String) async throws -> UserItemDataDto? {
        if let light = try await getItemUserData(itemId: itemId, userId: userId) { return light }
        return try await getItem(userId: userId, itemId: itemId).userData
    }

    func getResumeItems(userId: String, limit: Int = 10) async throws -> [BaseItemDto] {
        try await getResumeItems(userId: userId, limit: limit)
    }
    func getSeriesWithRecentEpisodes(userId: String, limit: Int = 8) async throws -> [BaseItemDto] {
        try await getSeriesWithRecentEpisodes(userId: userId, limit: limit)
    }
    func getItems(
        userId: String,
        parentId: String? = nil,
        includeItemTypes: [BaseItemKind]? = nil,
        sortBy: [ItemSortBy]? = nil,
        sortOrder: [JellyfinAPI.SortOrder]? = nil,
        genres: [String]? = nil,
        mediaFilter: ItemMediaFilter = ItemMediaFilter(),
        isFavorite: Bool? = nil,
        filters: [ItemFilter]? = nil,
        nameStartsWithOrGreater: String? = nil,
        limit: Int? = nil,
        startIndex: Int? = nil,
        enableTotalRecordCount: Bool = true,
        fieldSet: ItemFieldSet = .detail
    ) async throws -> (items: [BaseItemDto], totalCount: Int) {
        try await getItems(
            userId: userId, parentId: parentId, includeItemTypes: includeItemTypes,
            sortBy: sortBy, sortOrder: sortOrder, genres: genres, mediaFilter: mediaFilter,
            isFavorite: isFavorite, filters: filters,
            nameStartsWithOrGreater: nameStartsWithOrGreater,
            limit: limit, startIndex: startIndex,
            enableTotalRecordCount: enableTotalRecordCount,
            fieldSet: fieldSet
        )
    }
    func getGenres(
        userId: String,
        parentId: String? = nil,
        includeItemTypes: [BaseItemKind]? = nil
    ) async throws -> [String] {
        try await getGenres(userId: userId, parentId: parentId, includeItemTypes: includeItemTypes)
    }
    func getSimilarItems(itemId: String, userId: String, limit: Int = 12) async throws -> [BaseItemDto] {
        try await getSimilarItems(itemId: itemId, userId: userId, limit: limit)
    }
    func getUpcomingEpisodes(userId: String, limit: Int) async throws -> [BaseItemDto] { [] }
    func getSeriesProgress(userId: String) async throws -> [BaseItemDto] { [] }
    func getLocalTrailers(itemId: String, userId: String) async throws -> [BaseItemDto] { [] }
    func titlesPassingAgeCap(_ items: [BaseItemDto], userId: String) async throws -> [BaseItemDto] { items }

    func getNextUpEpisodes(userId: String, limit: Int = 20) async throws -> [BaseItemDto] {
        try await getNextUpEpisodes(userId: userId, limit: limit)
    }
    func searchItems(
        userId: String,
        searchTerm: String,
        includeItemTypes: [BaseItemKind] = [.movie, .series, .episode],
        limit: Int = 20,
        enableTotalRecordCount: Bool = true,
        includeProviderIds: Bool = false
    ) async throws -> [BaseItemDto] {
        var extras: SearchItemsExtras = []
        if enableTotalRecordCount { extras.insert(.totalRecordCount) }
        if includeProviderIds { extras.insert(.providerIds) }
        return try await searchItems(
            userId: userId, searchTerm: searchTerm, includeItemTypes: includeItemTypes,
            limit: limit, extras: extras
        )
    }
    func getPersonItems(
        personId: String, userId: String, limit: Int = 60, includeProviderIds: Bool = false
    ) async throws -> [BaseItemDto] {
        try await getPersonItems(personId: personId, userId: userId, limit: limit, includeProviderIds: includeProviderIds)
    }
}

public extension AuthAPI {
    func getActiveSessions(activeWithinSeconds: Int = 60, controllableByUserId: String? = nil) async throws -> [SessionInfoDto] {
        try await getActiveSessions(activeWithinSeconds: activeWithinSeconds, controllableByUserId: controllableByUserId)
    }

    // Empty defaults so hand-written test mocks need not stub what they don't
    // exercise — the `SyncPlayAPI` pattern.
    /// Throws rather than succeeding: `AuthAPI` is core, not an optional
    /// feature slice, and a conformer that forgets this would otherwise have
    /// the UI report "password changed" while nothing happened. The other
    /// defaults here answer with empty data, which reads as "nothing to show".
    func changeOwnPassword(userId: String, currentPassword: String, newPassword: String) async throws {
        throw JellyfinError.notConnected
    }
    func getCultures() async throws -> [ServerCulture] { [] }
    func getUserConfiguration(userId: String) async throws -> UserPlaybackPreferences { .init() }
    func updateUserConfiguration(userId: String, preferences: UserPlaybackPreferences) async throws {}
}

public extension AdminAPI {
    func getActivityLogEntries(startIndex: Int = 0, limit: Int = 50, minDate: Date? = nil) async throws -> (entries: [ActivityLogEntry], total: Int) {
        try await getActivityLogEntries(startIndex: startIndex, limit: limit, minDate: minDate)
    }
    func createUserByName(name: String, password: String? = nil) async throws -> UserDto {
        try await createUserByName(name: name, password: password)
    }
    func updateUserPassword(id: String, newPassword: String, resetPassword: Bool = false) async throws {
        try await updateUserPassword(id: id, newPassword: newPassword, resetPassword: resetPassword)
    }
}

public extension PlaybackAPI {
    func getMediaSegments(itemId: String, includeSegmentTypes: [MediaSegmentType]? = nil) async throws -> [MediaSegmentDto] {
        try await getMediaSegments(itemId: itemId, includeSegmentTypes: includeSegmentTypes)
    }
    func getPlaybackInfo(
        itemId: String,
        userId: String,
        maxBitrate: Int = 40_000_000,
        audioStreamIndex: Int? = nil,
        subtitleStreamIndex: Int? = nil,
        mediaSourceId: String? = nil
    ) async throws -> PlaybackInfo {
        try await getPlaybackInfo(
            itemId: itemId, userId: userId, maxBitrate: maxBitrate,
            audioStreamIndex: audioStreamIndex, subtitleStreamIndex: subtitleStreamIndex,
            mediaSourceId: mediaSourceId
        )
    }
}

// MARK: - Conformance

extension JellyfinAPIClient: ServerAPI, AuthAPI, LibraryAPI, PlaybackAPI, AdminAPI {}
// `SyncPlayAPI` conformance is declared in `JellyfinAPIClient+SyncPlay.swift`.
// `RemoteControlAPI` in `JellyfinAPIClient+RemoteControl.swift`.
// `PlaylistAPI` in `JellyfinAPIClient+Playlists.swift`.
