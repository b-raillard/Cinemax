import Foundation
import JellyfinAPI

// MARK: - Live TV
//
// The conformance is declared here, not in the aggregate list in
// `APIClientProtocol.swift` — same RULE as `+SyncPlay.swift` / `+Playlists.swift`.

extension JellyfinAPIClient: LiveTvAPI {
    /// The channel list's cache key prefix (`livetv-channels-<userId>`).
    static let liveTvChannelsCachePrefix = "livetv-channels-"

    public func invalidateLiveTvChannels() {
        cache.invalidate(prefix: Self.liveTvChannelsCachePrefix)
    }

    /// The airing list's and the schedules' cache key prefixes.
    static let liveTvGuideCachePrefixes = ["livetv-airing-", "livetv-programs-"]

    public func invalidateLiveTvGuide() {
        cache.invalidate(prefix: Self.liveTvChannelsCachePrefix)
        for prefix in Self.liveTvGuideCachePrefixes { cache.invalidate(prefix: prefix) }
    }

    /// The ONE channel order of the app, built HERE on the device (`LiveChannelOrder`):
    /// favourites first, then every other channel, each group by channel number,
    /// then name. `enableFavoriteSorting` is deliberately NOT sent: Jellyfin's
    /// favourite sort (`IsFavoriteOrLiked`) also ranks every channel the account
    /// has user data for — played once, or starred then un-starred — ahead of the
    /// rest, so watching a channel reshuffled the list (finding F1). The SDK has no
    /// channel-number sort key, and the device order is total, so the server's
    /// `SortName` order only makes its answer deterministic; 10.11 and 12.0 end in
    /// the same list. The cache holds the ordered list.
    ///
    /// Cached 60 s under `livetv-channels-<userId>`. The key is deliberately NOT
    /// in `userDataCachePrefixes`: every stop report sweeps that list, so each
    /// zap would empty the cache. The favourite write (`setFavorite`) drops the
    /// `livetv-channels-` prefix by name (`favoriteInvalidationPrefixes`).
    /// An EMPTY answer is not cached (`LiveTvCachePolicy.cachesChannelList`):
    /// it is what a server answers while it is still reading a just-added source.
    public func getLiveTvChannels(userId: String) async throws -> [LiveChannel] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let cacheKey = "\(Self.liveTvChannelsCachePrefix)\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [LiveChannel] = cache.get(cacheKey) { return cached }
        let params = Paths.GetLiveTvChannelsParameters(
            userID: userId,
            enableImages: true,
            enableImageTypes: [.primary],
            enableUserData: true,
            sortBy: [.sortName],
            isAddCurrentProgram: true
        )
        do {
            let response = try await client.send(Paths.getLiveTvChannels(parameters: params))
            let channels = LiveChannelOrder.sorted((response.value.items ?? [])
                .map(LiveChannel.init(dto:))
                .filter { !$0.id.isEmpty })
            if LiveTvCachePolicy.cachesChannelList(count: channels.count) {
                cache.set(cacheKey, value: channels, ttl: 60, stamp: cacheStamp)
            }
            return channels
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// Every programme on air now, in ONE request; the category flags are read
    /// on the device — never a server-side `isMovie` / `isSports` … filter.
    /// Cached under `livetv-airing-<userId>` until the first listed programme
    /// ends (`LiveTvCachePolicy.ttl`, at most 60 s), OUTSIDE
    /// `userDataCachePrefixes` for the same reason as the channel list.
    public func getAiringPrograms(userId: String) async throws -> [LiveProgramme] {
        let params = Paths.GetLiveTvProgramsParameters(
            userID: userId,
            isAiring: true,
            enableImages: true,
            imageTypeLimit: 1,
            enableImageTypes: [.primary],
            enableUserData: false,
            fields: [.overview],
            enableTotalRecordCount: false
        )
        return try await fetchPrograms(params, cacheKey: "livetv-airing-\(userId)")
    }

    /// One channel's guide from now to `until`, sorted by start. Cached under
    /// `livetv-programs-<channelId>-<userId>` like `getAiringPrograms`.
    public func getChannelPrograms(channelId: String, userId: String, until: Date) async throws -> [LiveProgramme] {
        let params = Paths.GetLiveTvProgramsParameters(
            channelIDs: [channelId],
            userID: userId,
            maxStartDate: until,
            minEndDate: Date(),
            sortBy: [.startDate],
            sortOrder: [.ascending],
            enableImages: true,
            fields: [.overview],
            enableTotalRecordCount: false
        )
        return try await fetchPrograms(params, cacheKey: "livetv-programs-\(channelId)-\(userId)")
    }

    private func fetchPrograms(
        _ params: Paths.GetLiveTvProgramsParameters, cacheKey: String
    ) async throws -> [LiveProgramme] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [LiveProgramme] = cache.get(cacheKey) { return cached }
        do {
            let response = try await client.send(Paths.getLiveTvPrograms(parameters: params))
            let programmes = (response.value.items ?? [])
                .map(LiveProgramme.init(dto:))
                .filter { !$0.id.isEmpty && !$0.channelId.isEmpty }
            let ttl = LiveTvCachePolicy.ttl(ends: programmes.map(\.end), now: Date())
            if ttl > 0 {
                cache.set(cacheKey, value: programmes, ttl: ttl, stamp: cacheStamp)
            }
            return programmes
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }
}
