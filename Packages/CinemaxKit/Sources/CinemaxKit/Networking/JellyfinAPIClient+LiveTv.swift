import Foundation
import JellyfinAPI

// MARK: - Live TV
//
// The conformance is declared here, not in the aggregate list in
// `APIClientProtocol.swift` — same RULE as `+SyncPlay.swift` / `+Playlists.swift`.

extension JellyfinAPIClient: LiveTvAPI {
    /// Favourites first (`enableFavoriteSorting`), then `SortName` as the server orders it — channel-number order on the bench, which Jellyfin does not guarantee. The ONE channel order of the app.
    ///
    /// Cached 60 s under `livetv-channels-<userId>`. The key is deliberately NOT
    /// in `userDataCachePrefixes`: every stop report sweeps that list, so each
    /// zap would empty the cache. No favourite write exists for channels yet; when one is added it must invalidate the `livetv-channels-` key itself — nothing here does.
    public func getLiveTvChannels(userId: String) async throws -> [LiveChannel] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let cacheKey = "livetv-channels-\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [LiveChannel] = cache.get(cacheKey) { return cached }
        let params = Paths.GetLiveTvChannelsParameters(
            userID: userId,
            enableImages: true,
            enableImageTypes: [.primary],
            enableUserData: true,
            sortBy: [.sortName],
            enableFavoriteSorting: true,
            isAddCurrentProgram: true
        )
        do {
            let response = try await client.send(Paths.getLiveTvChannels(parameters: params))
            let channels = (response.value.items ?? [])
                .map(LiveChannel.init(dto:))
                .filter { !$0.id.isEmpty }
            cache.set(cacheKey, value: channels, ttl: 60, stamp: cacheStamp)
            return channels
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }
}
