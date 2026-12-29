import Foundation
import Get
import JellyfinAPI

extension JellyfinAPIClient {
    // MARK: - Users

    public func getPublicUsers() async throws -> [UserDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getPublicUsers)
        return response.value
    }

    public func getUsers() async throws -> [UserDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getUsers())
        return response.value
    }

    /// Returns the active sessions the caller may see. Feeds the « En direct »
    /// row and the lobby's invite list.
    ///
    /// **`controllableByUserId` is not optional for a non-admin caller.**
    /// Jellyfin's `SessionManager.GetSessions` (10.10+, verified on
    /// `release-10.10.z`, `release-10.11.z` and master) applies the account's
    /// `EnableRemoteControlOfOtherUsers` permission ONLY inside the
    /// `controllableUserToCheck` branch; the bare query takes the other branch,
    /// « request isn't from administrator, limit to "own" sessions », whatever
    /// the policy says. So a regular account granted « Voir En direct » still
    /// got an answer containing only itself, which the caller then filtered to
    /// nothing. The decision of which shape to send lives in
    /// `LiveSessionsRow.sessionsQueryUserId`, not here.
    public func getActiveSessions(activeWithinSeconds: Int = 60, controllableByUserId: String? = nil) async throws -> [SessionInfoDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetSessionsParameters(
            controllableByUserID: controllableByUserId,
            activeWithinSeconds: activeWithinSeconds
        )
        let response = try await client.send(Paths.getSessions(parameters: params))
        return response.value
    }

    // MARK: - Media Queries

    /// Continue Watching. **RULE — the query MUST carry `mediaTypes: [.video]`**:
    /// without it a Jellyfin 12.0 server also answers with the **Season and the
    /// Series** of a part-watched episode, and Home renders this list verbatim,
    /// so « Reprendre » drew a season card and a series card next to the episode
    /// — and `heroItem` (`resumeItems.first ?? …`) could land on one of them,
    /// i.e. on an item with no media source to play.
    ///
    /// Measured 2026-09-12 against throwaway servers, the app's exact query
    /// shape: 10.10.7 and 10.11.11 answer `movie, episode`; **12.0.0 answers
    /// `movie, episode, Season 1, the Series`**, the last two at position 0.
    /// The filter is what the 12.0 fixture explains: those two entries carry
    /// `MediaType: "Unknown"` while both playable ones carry `"Video"`.
    ///
    /// `mediaTypes` rather than `includeItemTypes: [.movie, .episode]` or
    /// `excludeItemTypes: [.season, .series]` — all three were measured and all
    /// three fix 12.0. It wins on two counts: the Widget's hand-built copy of
    /// this route (`JellyfinLite.fetchResumeItems`) **already sends
    /// `mediaTypes=Video`**, so this makes the app agree with its own extension
    /// instead of introducing a second spelling of one rule; and it says
    /// "playable video" rather than enumerating kinds, so a future playable kind
    /// is included by default instead of being silently dropped by an allow-list.
    public func getResumeItems(userId: String, limit: Int = 10) async throws -> [BaseItemDto] {
        let maxAge = getMaxContentAge()
        let cacheKey = "resume-\(userId)-\(limit)-\(maxAge)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        // The server's list is cached, the cap applied on the way out: series
        // the server failed to answer for are asked again by the next read.
        if let cached: [BaseItemDto] = cache.get(cacheKey) {
            return try await Array(applyAgeCap(cached, userId: userId).prefix(limit))
        }

        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let params = Paths.GetResumeItemsParameters(
                userID: userId,
                limit: ContentRatingClassifier.queryLimit(shown: limit, maxAge: maxAge),
                fields: Self.heroFields,
                mediaTypes: [.video],
                enableUserData: true,
                // The logo's tag (the series', for an episode): the first of
                // these is Home's hero, which draws it in place of the title.
                enableImageTypes: [.primary, .backdrop, .thumb, .logo]
            )
            let response = try await client.send(Paths.getResumeItems(parameters: params))
            let items = response.value.items ?? []
            cache.set(cacheKey, value: items, ttl: 30, stamp: cacheStamp)
            return try await Array(applyAgeCap(items, userId: userId).prefix(limit))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// What Home's hero writes beyond the default fields, asked with the two
    /// lists that feed it (never a request of its own): the synopsis, which
    /// only the iPad's hero shows.
    private static var heroFields: [ItemFields]? {
        #if os(iOS)
        [.overview]
        #else
        nil
        #endif
    }

    /// Series that have just received episodes, most recent first.
    ///
    /// `/Items/Latest` restricted to episodes with grouping explicitly ON: the
    /// server replaces each episode by its series, so this answers "which shows
    /// got new episodes" rather than "which episodes landed" — a row of posters
    /// wants the show, not an episode still.
    ///
    /// Results are filtered to `.series` deliberately. `isGroupItems` is passed
    /// rather than left to its default so the intent is explicit, and the filter
    /// is the guard for a server that ignores it: better to contribute nothing
    /// than to drop raw episode cards into a poster row.
    public func getSeriesWithRecentEpisodes(userId: String, limit: Int = 8) async throws -> [BaseItemDto] {
        let cacheKey = "latest-episodes-\(userId)-\(limit)-\(getMaxContentAge())"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [BaseItemDto] = cache.get(cacheKey) { return cached }

        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let params = Paths.GetLatestMediaParameters(
                userID: userId,
                fields: Self.heroFields,
                includeItemTypes: [.episode],
                enableImages: true,
                imageTypeLimit: 1,
                enableUserData: true,
                limit: limit,
                isGroupItems: true
            )
            let response = try await client.send(Paths.getLatestMedia(parameters: params))
            let result = applyRatingFilter(response.value).filter { $0.type == .series }
            cache.set(cacheKey, value: result, ttl: 60, stamp: cacheStamp)
            return result
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func getTaggedItems(
        userId: String, tags: [String], includeItemTypes: [BaseItemKind], limit: Int, fieldSet: ItemFieldSet
    ) async throws -> [BaseItemDto] {
        try await queryItems(
            userId: userId, includeItemTypes: includeItemTypes,
            sortBy: [.dateCreated], sortOrder: [.descending], tags: tags,
            limit: limit, enableTotalRecordCount: false, fieldSet: fieldSet
        ).items
    }

    public func getItems(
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
        try await queryItems(
            userId: userId, parentId: parentId, includeItemTypes: includeItemTypes,
            sortBy: sortBy, sortOrder: sortOrder, genres: genres, mediaFilter: mediaFilter,
            isFavorite: isFavorite, filters: filters,
            nameStartsWithOrGreater: nameStartsWithOrGreater,
            limit: limit, startIndex: startIndex,
            enableTotalRecordCount: enableTotalRecordCount, fieldSet: fieldSet
        )
    }

    /// The one `/Items` query behind `getItems` and `getTaggedItems`.
    private func queryItems(
        userId: String,
        parentId: String? = nil,
        includeItemTypes: [BaseItemKind]? = nil,
        sortBy: [ItemSortBy]? = nil,
        sortOrder: [JellyfinAPI.SortOrder]? = nil,
        genres: [String]? = nil,
        tags: [String]? = nil,
        mediaFilter: ItemMediaFilter = ItemMediaFilter(),
        isFavorite: Bool? = nil,
        filters: [ItemFilter]? = nil,
        /// Anchors the page at the first title sorting at or after this string.
        ///
        /// This is what makes the A–Z jump bar work on a paginated grid:
        /// Jellyfin never reports an item's RANK, so "scroll to M" is not
        /// expressible as an offset — but "serve me everything from M onward"
        /// is one request whatever the catalogue's size.
        nameStartsWithOrGreater: String? = nil,
        limit: Int? = nil,
        startIndex: Int? = nil,
        /// Whether the server should also COUNT the full matching set.
        ///
        /// `totalRecordCount` costs the server a second query (a `COUNT` over
        /// the whole match, ignoring `limit`), and most callers never read the
        /// `totalCount` this returns — Home's rails, Search, a person's
        /// filmography and a collection's children all take a fixed-size page
        /// and display it. Only `PaginatedLoader` (which derives
        /// `hasLoadedAll` from it) and `MediaLibraryViewModel` (whose header
        /// prints « 503 films ») need it, so they keep the default.
        ///
        /// Pass `false` and `totalCount` is meaningless: Jellyfin then reports
        /// the size of the page it returned (measured on 10.11 — 40 for a
        /// 40-item page, `QueryResult` falling back to `items.Count`), never
        /// the size of the match. A paginating caller passes `false` only
        /// AFTER its first page, through `PaginatedLoader`, which decides
        /// "counted" from the request and ignores such a total.
        enableTotalRecordCount: Bool = true,
        /// `.card` drops `overview` and `genres` — see `ItemFieldSet`.
        fieldSet: ItemFieldSet = .detail
    ) async throws -> (items: [BaseItemDto], totalCount: Int) {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let maxOfficialRating = ContentRatingClassifier.maxOfficialRatingCode(forAge: getMaxContentAge())
            var params = Paths.GetItemsParameters(
                userID: userId,
                maxOfficialRating: maxOfficialRating,
                startIndex: startIndex,
                limit: limit,
                isRecursive: true,
                sortOrder: sortOrder,
                parentID: parentId,
                includeItemTypes: includeItemTypes,
                filters: filters,
                sortBy: sortBy,
                genres: genres,
                years: mediaFilter.years
            )
            params.isFavorite = isFavorite
            params.tags = tags
            params.nameStartsWithOrGreater = nameStartsWithOrGreater
            // Never `false`: it asks for the titles that are NOT in 4K.
            params.isIs4K = mediaFilter.is4K ? true : nil
            params.minCommunityRating = mediaFilter.minCommunityRating
            params.audioLanguages = mediaFilter.audioLanguages
            params.subtitleLanguages = mediaFilter.subtitleLanguages
            switch fieldSet {
            case .detail: params.fields = [.overview, .genres, .childCount]
            case .card: params.fields = [.childCount]
            case .cardWithProviderIds: params.fields = [.childCount, .providerIDs]
            case .cardWithMatchFields: params.fields = [.childCount, .tags, .genres, .originalTitle]
            case .genreArtwork: params.fields = [.genres]
            }
            params.enableUserData = fieldSet != .genreArtwork
            // The heroes read `.detail`: they draw the logo in place of the
            // title. The rows and grids (`.card…`) never do.
            params.enableImageTypes = switch fieldSet {
            case .detail: [.primary, .backdrop, .thumb, .logo]
            case .genreArtwork: [.backdrop]
            default: [.primary, .backdrop, .thumb]
            }
            params.imageTypeLimit = 1
            params.enableTotalRecordCount = enableTotalRecordCount
            let response = try await client.send(Paths.getItems(parameters: params))
            let result = response.value
            return (result.items ?? [], result.totalRecordCount ?? 0)
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// Fetches available genres for the given item types from the server.
    ///
    /// `parentId` scopes the answer to one library view, and MUST be threaded
    /// by any caller that also scopes its item queries — the cache key carries
    /// it for the same reason. While it didn't, every scoped library shared one
    /// server-wide list: cosmetically ~30 chips leading to "0 films", but the
    /// real damage was that the browse rows are built from the FIRST
    /// `genreLoadLimit` entries of that list, so a library whose own genres sat
    /// outside the server's first 8 rendered no genre row at all (defect L).
    public func getGenres(
        userId: String,
        parentId: String? = nil,
        includeItemTypes: [BaseItemKind]? = nil
    ) async throws -> [String] {
        let itemTypes = includeItemTypes?.map(\.rawValue).sorted().joined(separator: ",") ?? ""
        let cacheKey = "genres-\(userId)-\(parentId ?? "all")-\(itemTypes)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [String] = cache.get(cacheKey) { return cached }

        guard let client = getClient() else { throw JellyfinError.notConnected }

        // Prefer /Genres — it reads the genres table directly. The legacy
        // /Items/Filters scan is recursive and walks every episode under every
        // series, which is very slow and can effectively hang on large
        // libraries. Keep /Items/Filters as a fallback for servers/configs where
        // /Genres returns nothing.
        let genresParams = Paths.GetGenresParameters(
            parentID: parentId,
            includeItemTypes: includeItemTypes,
            userID: userId,
            enableImages: false,
            enableTotalRecordCount: false
        )
        let genresResponse = try await client.send(Paths.getGenres(parameters: genresParams))
        var result = (genresResponse.value.items ?? []).compactMap(\.name)

        if result.isEmpty {
            let filterParams = Paths.GetQueryFiltersParameters(
                userID: userId,
                parentID: parentId,
                includeItemTypes: includeItemTypes,
                isRecursive: true
            )
            let filterResponse = try await client.send(Paths.getQueryFilters(parameters: filterParams))
            result = filterResponse.value.genres?.compactMap(\.name) ?? []
        }

        cache.set(cacheKey, value: result, ttl: 300, stamp: cacheStamp)
        return result
    }

    public func getMediaLanguages(
        userId: String, parentId: String?, includeItemTypes: [BaseItemKind]
    ) async throws -> MediaLanguageCodes {
        guard serverSupports(.mediaLanguageFilters) else { return MediaLanguageCodes() }
        let itemTypes = includeItemTypes.map(\.rawValue).sorted().joined(separator: ",")
        let cacheKey = "languages-\(userId)-\(parentId ?? "all")-\(itemTypes)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: MediaLanguageCodes = cache.get(cacheKey) { return cached }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetQueryFiltersParameters(
            userID: userId, parentID: parentId, includeItemTypes: includeItemTypes, isRecursive: true
        )
        do {
            let filters = try await client.send(Paths.getQueryFilters(parameters: params)).value
            let result = MediaLanguageCodes(
                audio: (filters.audioLanguages ?? []).compactMap(\.value),
                subtitles: (filters.subtitleLanguages ?? []).compactMap(\.value)
            )
            cache.set(cacheKey, value: result, ttl: 600, stamp: cacheStamp)
            return result
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func getUserViews(userId: String) async throws -> [BaseItemDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetUserViewsParameters(userID: userId)
        let response = try await client.send(Paths.getUserViews(parameters: params))
        return response.value.items ?? []
    }

    public func getItem(userId: String, itemId: String) async throws -> BaseItemDto {
        // Short-TTL cache: at playback start the same item is fetched ~3× in a
        // burst (the PlaybackInfo resolve, the chapter/trickplay load, the
        // now-playing metadata enrich). A 10s window collapses that burst into
        // one network round-trip. Every path that mutates this item's userData
        // invalidates the key explicitly so a stale entry is never served: the
        // play-state / favorite mutators, AND `reportPlaybackStopped` (so the
        // detail screen's immediate post-dismiss reload gets the fresh resume
        // position — tvOS reloads synchronously on dismiss).
        //
        // `coalesce` adds in-flight single-flighting so the burst's concurrent
        // callers (which all miss the TTL before the first response lands) share
        // ONE request instead of each firing their own. We coalesce at `Void`:
        // the winning task runs `fetch` (which writes the TTL entry as a side
        // effect) while the others await that same task, then everyone reads the
        // freshly-cached value back — `BaseItemDto` isn't Sendable, so it must
        // never cross the coalescing boundary itself.
        let cacheKey = "item-\(itemId)-\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: BaseItemDto = cache.get(cacheKey) { return cached }
        let fetch: @Sendable () async throws -> BaseItemDto = { [self] in
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let response = try await client.send(Paths.getItem(itemID: itemId, userID: userId))
            cache.set(cacheKey, value: response.value, ttl: 10, stamp: cacheStamp)
            return response.value
        }
        do {
            try await cache.coalesce(key: cacheKey) { _ = try await fetch() }
            if let cached: BaseItemDto = cache.get(cacheKey) { return cached }
            // Rare: the entry was invalidated between the winner's `set` and this
            // read (a concurrent userData mutation). Fetch directly.
            return try await fetch()
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// Lightweight per-item userData read (`GET /UserItems/{id}/UserData`).
    ///
    /// Deliberately **uncached**: its only callers want server truth right after
    /// a mutation, which is exactly the window the 10 s `item-` TTL exists to
    /// serve stale. It is also the reason this isn't just `getItem().userData` —
    /// the response is a handful of scalars instead of a full `BaseItemDto`
    /// carrying overview, genres, people, chapters and media sources.
    ///
    /// Returns `nil` — without touching the network — when the server is older
    /// than `ServerVersion.itemUserDataEndpoint` or its version hasn't been
    /// learned yet. Callers must treat `nil` as "ask for the whole item
    /// instead"; `LibraryAPI.fetchUserData` does exactly that, and is what call
    /// sites should use.
    public func getItemUserData(itemId: String, userId: String) async throws -> UserItemDataDto? {
        guard serverSupports(.itemUserDataEndpoint) else { return nil }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        do {
            return try await client.send(Paths.getItemUserData(itemID: itemId, userID: userId)).value
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func getSimilarItems(itemId: String, userId: String, limit: Int = 12) async throws -> [BaseItemDto] {
        // "More like this" is stable per item — cache 5 min so re-opening a
        // detail screen (or bouncing in/out of the player) doesn't re-fetch it
        // every time. Cache the raw items and apply the rating filter on the way
        // out so a mid-session content-age change is always honored.
        let cacheKey = "similar-\(itemId)-\(userId)-\(limit)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [BaseItemDto] = cache.get(cacheKey) {
            return try await applyAgeCap(cached, userId: userId)
        }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetSimilarItemsParameters(userID: userId, limit: limit)
        let response = try await client.send(Paths.getSimilarItems(itemID: itemId, parameters: params))
        let items = response.value.items ?? []
        cache.set(cacheKey, value: items, ttl: 300, stamp: cacheStamp)
        return try await applyAgeCap(items, userId: userId)
    }

    /// One `/Items` search pass. `LibrarySearchRanker` fans several of these
    /// out per keystroke (the full phrase plus each significant word), so the
    /// per-request budget matters more here than anywhere else: no
    /// `totalRecordCount` (nothing reads a count — results are ranked and
    /// truncated locally), and one image tag of one type, since a search cell
    /// draws a 2:3 poster and nothing else.
    public func searchItems(
        userId: String,
        searchTerm: String,
        includeItemTypes: [BaseItemKind],
        limit: Int,
        extras: SearchItemsExtras
    ) async throws -> [BaseItemDto] {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let maxOfficialRating = ContentRatingClassifier.maxOfficialRatingCode(forAge: getMaxContentAge())
            var params = Paths.GetItemsParameters(
                userID: userId,
                maxOfficialRating: maxOfficialRating,
                limit: limit,
                isRecursive: true,
                searchTerm: searchTerm,
                includeItemTypes: includeItemTypes
            )
            params.enableTotalRecordCount = extras.contains(.totalRecordCount)
            params.enableImageTypes = [.primary]
            params.imageTypeLimit = 1
            // The TMDb id, only while the search screen's Seerr section is
            // visible: what tells an owned title from a missing one.
            if extras.contains(.providerIds) { params.fields = [.providerIDs] }
            let response = try await client.send(Paths.getItems(parameters: params))
            // Defense in depth on top of `maxOfficialRating`: search feeds Siri
            // as well as the screen, and — unlike the paginated grids, whose
            // offsets would drift — it can afford a local pass.
            return applyRatingFilter(response.value.items ?? [])
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func getSeasons(seriesId: String, userId: String) async throws -> [BaseItemDto] {
        // Short-TTL cache mirroring `getEpisodes`: every series-detail open
        // fetches the season list, and re-opening the same series (or bouncing
        // in and out of the player) re-fetches it seconds later. A season's
        // userData carries its watched/progress state, so this key rides the
        // same invalidation as `episodes-` — see `markItemPlayed` /
        // `markItemUnplayed` / `reportPlaybackStopped`.
        let cacheKey = "seasons-\(seriesId)-\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [BaseItemDto] = cache.get(cacheKey) { return cached }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let params = Paths.GetSeasonsParameters(userID: userId, enableUserData: true)
        let response = try await client.send(Paths.getSeasons(seriesID: seriesId, parameters: params))
        let items = response.value.items ?? []
        cache.set(cacheKey, value: items, ttl: 10, stamp: cacheStamp)
        return items
    }

    public func getEpisodes(seriesId: String, seasonId: String, userId: String) async throws -> [BaseItemDto] {
        // Short-TTL cache mirroring `getItem`: a season's episode list is fetched
        // in overlapping bursts (Home's prev/next nav maps for the Continue
        // Watching + Next Up rails, then the detail screen re-fetching the same
        // season). A 10s window collapses those into one round-trip. Every path
        // that mutates episode userData (played state / resume position)
        // invalidates the `episodes-` prefix so a stale watched-mark / progress
        // bar is never served — see `markItemPlayed` / `markItemUnplayed` /
        // `reportPlaybackStopped`.
        let cacheKey = "episodes-\(seasonId)-\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [BaseItemDto] = cache.get(cacheKey) { return applyRatingFilter(cached) }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        // `.mediaSources` rides along so an episode can carry its alternate
        // versions (a 12.0 feature — 10.x returns one source per episode, and
        // the detail screen's Version row stays hidden on a single source).
        let params = Paths.GetEpisodesParameters(userID: userId, fields: [.overview, .mediaSources], seasonID: seasonId, enableUserData: true)
        let response = try await client.send(Paths.getEpisodes(seriesID: seriesId, parameters: params))
        let items = response.value.items ?? []
        cache.set(cacheKey, value: items, ttl: 10, stamp: cacheStamp)
        return applyRatingFilter(items)
    }

    /// Just the (id, title) pairs of a season's episodes, in order — what
    /// episode NAVIGATION needs, and nothing more.
    ///
    /// Separate from `getEpisodes` rather than a parameter on it, because the
    /// two answer different questions and must cache separately. The detail
    /// screen needs the full DTO (overview, media sources, per-episode
    /// userData); Home's navigation maps, `fillMissingEpisodeNavigation` and
    /// `CardEpisodeNavigationResolver` need an ordered list of ids and titles
    /// and throw the rest away. Measured against Jellyfin 12.0 on 2026-09-10,
    /// a 23-episode season of *Arrow* is 164 069 bytes with the fields the app
    /// asks for and 18 292 without — 9.0× — and a single Home load resolves up
    /// to 40 distinct seasons.
    ///
    /// **RULE — this key is deliberately OUTSIDE `userDataCachePrefixes`, and
    /// its TTL is 300 s rather than 10.** The `episodes-` key is swept by every
    /// userData mutator because its payload carries watched marks and resume
    /// positions. This payload carries **none**: `enableUserData: false` and no
    /// `fields`, so there is nothing a played-toggle could make stale. An
    /// episode's id and title change only on a library re-scan. Adding this
    /// prefix to that sweep list would merely re-fetch an identical answer
    /// after every watched toggle anywhere in the app.
    ///
    /// No rating filter, also deliberately: this serves the prev/next buttons
    /// of an episode the user is ALREADY watching, and the list must stay
    /// contiguous — a hole punched in the middle of a season by a rating cap
    /// would make "next" skip an episode rather than refuse to show it.
    /// `getPlaybackInfo` remains the authority on what may actually be played.
    /// The whole series' numbering in ONE light request (`/Shows/{id}/Episodes`
    /// without a season, no fields, no userData, no images) — what the
    /// missing-episodes check needs to tell a library that follows TMDb's
    /// numbering from one that does not. Same cache discipline as
    /// `getEpisodeRefs`: no userData, so outside the userData sweep, 300 s.
    public func getEpisodeNumbering(seriesId: String, userId: String) async throws -> [EpisodeNumbering] {
        let cacheKey = "episodenumbering-\(seriesId)-\(userId)"
        let cacheStamp = cache.stamp()
        if let cached: [EpisodeNumbering] = cache.get(cacheKey) { return cached }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        var params = Paths.GetEpisodesParameters(userID: userId, fields: [], enableUserData: false)
        params.enableImages = false
        do {
            let response = try await client.send(Paths.getEpisodes(seriesID: seriesId, parameters: params))
            let numbering = (response.value.items ?? []).compactMap { item -> EpisodeNumbering? in
                guard item.locationType != .virtual,
                      let season = item.parentIndexNumber, let first = item.indexNumber else { return nil }
                return EpisodeNumbering(season: season, first: first, last: item.indexNumberEnd)
            }
            cache.set(cacheKey, value: numbering, ttl: 300, stamp: cacheStamp)
            return numbering
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func getEpisodeRefs(seriesId: String, seasonId: String, userId: String) async throws -> [EpisodeReference] {
        let cacheKey = "episoderefs-\(seasonId)-\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [EpisodeReference] = cache.get(cacheKey) { return cached }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        var params = Paths.GetEpisodesParameters(userID: userId, fields: [], seasonID: seasonId, enableUserData: false)
        params.enableImages = false
        do {
            let response = try await client.send(Paths.getEpisodes(seriesID: seriesId, parameters: params))
            let refs = (response.value.items ?? []).compactMap { item -> EpisodeReference? in
                guard let id = item.id else { return nil }
                return EpisodeReference(id: id, name: item.name ?? "")
            }
            cache.set(cacheKey, value: refs, ttl: 300, stamp: cacheStamp)
            return refs
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// The whole series in ONE light request (`/Shows/{id}/Episodes` without a
    /// season) — episode navigation must cross a season boundary, and a single
    /// season's list ends the chain at that season's last episode. Same cache
    /// discipline as `getEpisodeRefs` (no userData → outside the userData
    /// sweep, 300 s; no rating filter, the chain must stay contiguous).
    /// Virtual (missing) episodes are dropped: they cannot be played, so they
    /// are no one's "next". Measured on Jellyfin 10.11 (2026-11-19): ~680 bytes
    /// per episode, season-then-episode order, `ParentIndexNumber` and
    /// `LocationType` present with no `fields`.
    public func getSeriesEpisodeRefs(seriesId: String, userId: String) async throws -> [EpisodeReference] {
        let cacheKey = "seriesepisoderefs-\(seriesId)-\(userId)"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [EpisodeReference] = cache.get(cacheKey) { return cached }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        var params = Paths.GetEpisodesParameters(userID: userId, fields: [], enableUserData: false)
        params.enableImages = false
        do {
            let response = try await client.send(Paths.getEpisodes(seriesID: seriesId, parameters: params))
            let refs = (response.value.items ?? []).compactMap { item -> EpisodeReference? in
                guard item.locationType != .virtual, let id = item.id else { return nil }
                return EpisodeReference(id: id, name: item.name ?? "", season: item.parentIndexNumber)
            }
            cache.set(cacheKey, value: refs, ttl: 300, stamp: cacheStamp)
            return refs
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func getNextUp(seriesId: String, userId: String) async throws -> BaseItemDto? {
        // Short-TTL cache mirroring `getEpisodes`: a series-detail open fires
        // this alongside `getItem`/`getSeasons`, and the tvOS post-playback
        // refresh re-fires it seconds later. The raw response is cached as an
        // array (not the resolved optional) so a "nothing next" answer caches as
        // an empty array rather than a double-optional, and the rating filter is
        // applied on the way out so a mid-session content-age change is always
        // honored. The payload is the next episode's userData, so this key rides
        // the same invalidation as `episodes-`. Deliberately scoped to the
        // per-series overload — the global `getNextUpEpisodes` rail stays
        // uncached.
        let cacheKey = "nextup-\(seriesId)-\(userId)"
        let items: [BaseItemDto]
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [BaseItemDto] = cache.get(cacheKey) {
            items = cached
        } else {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let params = Paths.GetNextUpParameters(
                userID: userId,
                limit: 1,
                // The next-up episode is what a series' Play button opens, so
                // its versions are what the Version row must rank (12.0).
                fields: [.mediaSources],
                seriesID: seriesId,
                enableUserData: true
            )
            let response = try await client.send(Paths.getNextUp(parameters: params))
            var fetched = response.value.items ?? []
            // The episode after the most RECENT play wins over the server's
            // reading (`NextUpCorrection`) — here rather than in a caller, so
            // the fiche, the card menus and the playback-time resolution of a
            // series all name the same episode as the « À suivre » rail.
            if let corrected = await correctedNextUp(
                seriesId: seriesId, userId: userId, serverEpisodeId: fetched.first?.id
            ) {
                fetched = [corrected]
            }
            items = fetched
            cache.set(cacheKey, value: items, ttl: 10, stamp: cacheStamp)
        }
        return try await applyAgeCap(items, userId: userId).first
    }

    public func getNextUpEpisodes(userId: String, limit: Int = 20) async throws -> [BaseItemDto] {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            // No `seriesID` ⇒ the server returns the next unwatched episode for
            // every in-progress series (the global rail).
            let params = Paths.GetNextUpParameters(
                userID: userId,
                limit: ContentRatingClassifier.queryLimit(shown: limit, maxAge: getMaxContentAge()),
                enableUserData: true
            )
            let response = try await client.send(Paths.getNextUp(parameters: params))
            // The cap comes AFTER the correction, whose episodes are fetched by
            // id, on no capped route: applied before it, a hidden series came
            // back at the head of the rail.
            let corrected = await correctedNextUpRail(response.value.items ?? [], userId: userId)
            let rail = try await applyAgeCap(corrected, userId: userId)
            // « Retirer de À suivre » — read on every load, never cached: the
            // list is the account's, another device may have just changed it.
            // Unreadable preferences hide nothing.
            let hidden = NextUpHiddenList(try? await getDisplayPreferences(
                id: NextUpHiddenList.preferencesId, client: NextUpHiddenList.client, userId: userId
            ))
            return Array(rail.filter { !hidden.hides(seriesId: $0.seriesID, episodeId: $0.id) }.prefix(limit))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func hideFromNextUp(seriesId: String, episodeId: String, userId: String) async throws {
        // Read-modify-write: a DisplayPreferences write replaces the entity.
        let dto = try await getDisplayPreferences(
            id: NextUpHiddenList.preferencesId, client: NextUpHiddenList.client, userId: userId
        )
        var hidden = NextUpHiddenList(dto)
        hidden.hide(seriesId: seriesId, episodeId: episodeId)
        try await updateDisplayPreferences(
            hidden.merged(into: dto),
            id: NextUpHiddenList.preferencesId, client: NextUpHiddenList.client, userId: userId
        )
    }

    // MARK: - Next-up correction (`NextUpCorrection`)

    /// The played episodes, most recent first — ties towards the higher
    /// episode, so a season marked watched in one tap reads as finished.
    private func recentPlays(userId: String, seriesId: String?, limit: Int) async throws -> [RecentPlay] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        var params = Paths.GetItemsParameters(
            userID: userId,
            limit: limit,
            isRecursive: true,
            sortOrder: [.descending, .descending, .descending],
            parentID: seriesId,
            includeItemTypes: [.episode],
            filters: [.isPlayed],
            sortBy: [.datePlayed, .parentIndexNumber, .indexNumber]
        )
        params.enableUserData = true
        params.enableImages = false
        let response = try await client.send(Paths.getItems(parameters: params))
        return (response.value.items ?? []).compactMap { item in
            guard let id = item.id, let series = item.seriesID,
                  let playedAt = item.userData?.lastPlayedDate else { return nil }
            return RecentPlay(seriesId: series, episodeId: id, playedAt: playedAt)
        }
    }

    /// Episodes by id, in the order asked.
    private func nextUpItems(ids: [String], userId: String, fields: [ItemFields]?) async throws -> [BaseItemDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        var params = Paths.GetItemsParameters(userID: userId)
        params.ids = ids
        params.fields = fields
        params.enableUserData = true
        let items = try await client.send(Paths.getItems(parameters: params)).value.items ?? []
        return ids.compactMap { id in items.first { $0.id == id } }
    }

    /// The episode after the series' most recent play, when it is not the one
    /// the server named. `nil` — the server's answer stands — when nothing was
    /// played inside the window, when that play was the last episode or a
    /// special, and when any of the lookups fails.
    private func correctedNextUp(seriesId: String, userId: String, serverEpisodeId: String?) async -> BaseItemDto? {
        guard let plays = try? await recentPlays(userId: userId, seriesId: seriesId, limit: 1),
              let last = NextUpCorrection.lastPlays(plays, now: Date()).first,
              let refs = try? await getSeriesEpisodeRefs(seriesId: seriesId, userId: userId),
              let next = SeriesEpisodeOrder.successor(of: last.episodeId, in: refs),
              next.id != serverEpisodeId else { return nil }
        return try? await nextUpItems(ids: [next.id], userId: userId, fields: [.mediaSources]).first
    }

    /// Uncut and uncapped: the caller applies the age cap, then the length.
    private func correctedNextUpRail(_ server: [BaseItemDto], userId: String) async -> [BaseItemDto] {
        guard let plays = try? await recentPlays(
            userId: userId, seriesId: nil, limit: NextUpCorrection.recentPlayLimit
        ) else { return server }
        let lastPlays = NextUpCorrection.lastPlays(plays, now: Date())
        guard !lastPlays.isEmpty else { return server }

        // One lean, 300 s-cached list per recently played series — the same
        // `seriesepisoderefs-` entries Home's navigation maps read.
        let successors = await withTaskGroup(of: (String, String?).self) { group in
            for play in lastPlays {
                group.addTask { [self] in
                    let refs = try? await getSeriesEpisodeRefs(seriesId: play.seriesId, userId: userId)
                    return (play.seriesId, refs.flatMap { SeriesEpisodeOrder.successor(of: play.episodeId, in: $0)?.id })
                }
            }
            var found: [String: String] = [:]
            for await (seriesId, next) in group {
                if let next { found[seriesId] = next }
            }
            return found
        }

        var serverNextUp: [String: String] = [:]
        for item in server {
            if let seriesId = item.seriesID, let id = item.id { serverNextUp[seriesId] = id }
        }
        let plan = NextUpCorrection.plan(lastPlays: lastPlays, successors: successors, serverNextUp: serverNextUp)
        guard !plan.corrected.isEmpty,
              let fetched = try? await nextUpItems(ids: plan.corrected.map(\.episodeId), userId: userId, fields: nil)
        else { return server }

        // Corrected series lead: they are the most recently watched, which is
        // also how the server orders the rail.
        let replaced = Set(fetched.compactMap(\.seriesID))
        let rest = server.filter { item in !(item.seriesID.map(replaced.contains) ?? false) }
        return fetched + rest
    }

    /// Episodes the server expects to air soon, for series the user follows.
    ///
    /// Distinct from both other episode rails: Continue Watching holds what was
    /// started, Next Up the next unwatched episode of a started series, and
    /// this one episodes that do not exist yet. Nothing here is playable — the
    /// rail is a calendar, and its cards say when rather than offering a Play.
    public func getUpcomingEpisodes(userId: String, limit: Int = 20) async throws -> [BaseItemDto] {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let params = Paths.GetUpcomingEpisodesParameters(
                userID: userId,
                limit: ContentRatingClassifier.queryLimit(shown: limit, maxAge: getMaxContentAge()),
                enableUserData: true
            )
            let response = try await client.send(Paths.getUpcomingEpisodes(parameters: params))
            return try await Array(applyAgeCap(response.value.items ?? [], userId: userId).prefix(limit))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// Trailers the SERVER holds for an item — files sitting next to the film,
    /// or extras the provider fetched.
    ///
    /// Distinct from `BaseItemDto.remoteTrailers`, which are YouTube/TMDb links:
    /// those need a browser, which tvOS does not have. A local trailer is an
    /// ordinary Jellyfin item with its own media sources, so it plays through
    /// the normal player path on every platform.
    public func getLocalTrailers(itemId: String, userId: String) async throws -> [BaseItemDto] {
        // Probed on every detail-screen open on tvOS, to decide whether to draw
        // the trailer button — and it answers empty for most items. What the
        // server holds beside an item changes only on a library scan, so a
        // 5-minute per-item TTL is generous and still collapses a browsing
        // session (open a title, play, come back) into one request. No userData
        // in the payload, so no mutator has to sweep this key.
        let cacheKey = "trailers-\(itemId)-\(userId)-\(getMaxContentAge())"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [BaseItemDto] = cache.get(cacheKey) { return applyRatingFilter(cached) }
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let response = try await client.send(Paths.getLocalTrailers(itemID: itemId, userID: userId))
            cache.set(cacheKey, value: response.value, ttl: 300, stamp: cacheStamp)
            // Filtered like every other item-returning method here. A trailer is
            // a child of an already-visible item and carries no rating of its
            // own, so this admits them all today — the point is that the
            // discipline is uniform, not that this call needs it.
            return applyRatingFilter(response.value)
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    // MARK: - User Item Data

    public func invalidateUserDataCaches() {
        for prefix in Self.allUserDataCachePrefixes { cache.invalidate(prefix: prefix) }
    }

    /// Ids per `getUserData(itemIds:)` request: 100 × 33 characters keeps the
    /// address well under the 8 KB request line Kestrel accepts.
    private static let userDataBatch = 100

    public func getUserData(itemIds: [String], userId: String) async throws -> [String: UserItemDataDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        var result: [String: UserItemDataDto] = [:]
        do {
            for start in stride(from: 0, to: itemIds.count, by: Self.userDataBatch) {
                var params = Paths.GetItemsParameters(userID: userId)
                params.ids = Array(itemIds[start..<min(start + Self.userDataBatch, itemIds.count)])
                params.enableUserData = true
                params.enableImages = false
                params.enableTotalRecordCount = false
                for item in try await client.send(Paths.getItems(parameters: params)).value.items ?? [] {
                    if let id = item.id, let data = item.userData { result[id] = data }
                }
            }
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
        return result
    }

    public func markItemUnplayed(itemId: String, userId: String) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        _ = try await client.send(Paths.markUnplayedItem(itemID: itemId, userID: userId))
        // Only the resume list depends on play state — leave genres / latest /
        // serverInfo caches intact so the next navigation doesn't refetch them.
        // Also drop this item's short-TTL getItem entry so the detail screen
        // reflects the new play state immediately rather than after 10s, and every
        // userData-bearing series cache (a series-level toggle cascades to every
        // episode's watched mark, and clearing one moves the series' next-up
        // pointer; the mutator only knows the item id, so drop the lot).
        cache.invalidate(prefix: "resume-")
        cache.invalidate(prefix: "item-\(itemId)-")
        for prefix in Self.userDataCachePrefixes { cache.invalidate(prefix: prefix) }
    }

    public func markItemPlayed(itemId: String, userId: String, datePlayed: Date?) async throws {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            _ = try await client.send(Paths.markPlayedItem(itemID: itemId, userID: userId, datePlayed: datePlayed))
            // Marking watched pulls the item out of Continue Watching — drop the
            // resume list so the row catches up, plus this item's short-TTL
            // getItem entry and every userData-bearing series cache (a
            // series-level toggle cascades to every episode's watched mark, and
            // marking one played advances the series' next-up pointer). Other
            // caches stay intact.
            cache.invalidate(prefix: "resume-")
            cache.invalidate(prefix: "item-\(itemId)-")
            for prefix in Self.userDataCachePrefixes { cache.invalidate(prefix: prefix) }
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func setFavorite(itemId: String, userId: String, favorite: Bool) async throws {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            if favorite {
                _ = try await client.send(Paths.markFavoriteItem(itemID: itemId, userID: userId))
            } else {
                _ = try await client.send(Paths.unmarkFavoriteItem(itemID: itemId, userID: userId))
            }
            for prefix in Self.favoriteInvalidationPrefixes(itemId: itemId) {
                cache.invalidate(prefix: prefix)
            }
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// What a favourite write drops, and nothing else. The Favorites row
    /// refetches uncached; the cached surfaces carrying favourite state are the
    /// resume list's userData, this item's short-TTL getItem entry and the Live
    /// TV channel list (favourites first — `livetv-channels-` is OUTSIDE
    /// `userDataCachePrefixes`, so it is dropped here BY NAME). Scoped to those
    /// rather than nuking genres / latest / serverInfo.
    internal static func favoriteInvalidationPrefixes(itemId: String) -> [String] {
        ["resume-", "item-\(itemId)-", "livetv-channels-"]
    }

    // MARK: - Persons

    public func getPersonItems(
        personId: String, userId: String, limit: Int = 60, includeProviderIds: Bool = false
    ) async throws -> [BaseItemDto] {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            let maxOfficialRating = ContentRatingClassifier.maxOfficialRatingCode(forAge: getMaxContentAge())
            var params = Paths.GetItemsParameters(
                userID: userId,
                maxOfficialRating: maxOfficialRating,
                limit: limit,
                isRecursive: true,
                sortOrder: [.descending],
                includeItemTypes: [.movie, .series],
                sortBy: [.premiereDate]
            )
            params.personIDs = [personId]
            // Returns items only — no caller can read a count, so there is no
            // reason to make the server run the COUNT query for one.
            params.enableTotalRecordCount = false
            // The TMDb id, only while the actor page's Seerr section may show:
            // what tells an owned title from a missing one.
            if includeProviderIds { params.fields = [.providerIDs] }
            let response = try await client.send(Paths.getItems(parameters: params))
            return applyRatingFilter(response.value.items ?? [])
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// Persons whose name matches `searchTerm`.
    ///
    /// Returns `BaseItemDto` — persons *are* Jellyfin items — so the same
    /// scoring and image-URL machinery the title results use applies without
    /// conversion. `/Search/Hints` would answer the same question with a
    /// separate `SearchHint` model, forking the search pipeline for no gain.
    ///
    /// No rating filter: a person carries no official rating, and nothing about
    /// a name or portrait reveals catalogue content. The filmography behind it
    /// goes through `getPersonItems`, which is capped.
    public func searchPersons(userId: String, searchTerm: String, limit: Int) async throws -> [BaseItemDto] {
        do {
            guard let client = getClient() else { throw JellyfinError.notConnected }
            var params = Paths.GetPersonsParameters()
            params.userID = userId
            params.searchTerm = searchTerm
            params.limit = limit
            params.enableImages = true
            let response = try await client.send(Paths.getPersons(parameters: params))
            return response.value.items ?? []
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    // MARK: - Collections

    public func getLibraryCollections(userId: String, libraryIds: [String]) async throws -> [BaseItemDto] {
        // Gated on the KNOWN version, never probed (same discipline as
        // `getCollections`): on 10.x the query below is not merely unsupported,
        // it answers with the WHOLE server's collections — one series library
        // would show 58 film sagas — and an unknown version (every cold launch
        // until the background probe lands) must stay silent too.
        guard serverSupports(.libraryScopedCollections), !libraryIds.isEmpty else { return [] }
        var merged: [BaseItemDto] = []
        var seen = Set<String>()
        // Sequential on purpose: one library per tab in practice, two at most
        // (a user with several film libraries), and the order of the result is
        // re-derived below anyway.
        for libraryId in libraryIds {
            let page = try await getItems(
                userId: userId,
                parentId: libraryId,
                includeItemTypes: [.boxSet],
                sortBy: [.sortName],
                sortOrder: [.ascending],
                limit: 40
            )
            for item in page.items {
                guard let id = item.id, seen.insert(id).inserted else { continue }
                merged.append(item)
            }
        }
        return merged.sorted { ($0.name ?? "").localizedCaseInsensitiveCompare($1.name ?? "") == .orderedAscending }
    }

    public func getCollections(containingItemId itemId: String, tmdbCollectionId: String?, userId: String) async throws -> [BaseItemDto] {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        // 12.0+ has a direct reverse lookup (`ServerVersion.collectionsReverseLookup`).
        // Gated on the KNOWN version, never probed: this used to be a speculative
        // `try?` on every server, i.e. one 404 round-trip per detail screen on
        // every 10.x box, and an unknown version (every cold launch until the
        // background probe lands) must take the fallback too.
        if serverSupports(.collectionsReverseLookup) {
            let params = Paths.GetItemCollectionsParameters(userID: userId)
            do {
                let response = try await client.send(Paths.getItemCollections(itemID: itemId, parameters: params))
                return applyRatingFilter(response.value.items ?? [])
            } catch {
                notifyIfUnauthorized(error)
                throw error
            }
        }
        // 10.x (or version not yet known): auto-created collections carry the
        // same TMDb collection provider id as their member movies — match
        // against the boxset list.
        guard let tmdbCollectionId, !tmdbCollectionId.isEmpty else { return [] }
        // That list is the WHOLE server's boxsets, and it was re-fetched on
        // every film's detail screen — on every 10.x server, and during the
        // "version unknown" window of every cold launch. It changes only when
        // someone edits collections, so a 5-minute TTL keyed on the user (and
        // the rating cap, like every key here) collapses a browsing session's
        // worth of those into one request. Cached BEFORE the TMDb match so the
        // entry serves every film, not just this one; the filter and the rating
        // filter both run on the way out.
        let cacheKey = "boxsets-\(userId)-\(getMaxContentAge())"
        let cacheStamp = cache.stamp()   // before the fetch: see APICache.stamp()
        if let cached: [BaseItemDto] = cache.get(cacheKey) {
            return applyRatingFilter(Self.boxsets(cached, matchingTmdbCollectionId: tmdbCollectionId))
        }
        do {
            var params = Paths.GetItemsParameters(
                userID: userId,
                isRecursive: true,
                includeItemTypes: [.boxSet]
            )
            // Only the provider ids are read from this list, plus whatever the
            // resulting CARD needs (name + poster tag, which come with every
            // item). No userData — a collection has none worth reading here —
            // and no image fan-out beyond the primary.
            params.fields = [.providerIDs]
            params.enableUserData = false
            params.enableImageTypes = [.primary]
            params.imageTypeLimit = 1
            let response = try await client.send(Paths.getItems(parameters: params))
            let boxsets = response.value.items ?? []
            cache.set(cacheKey, value: boxsets, ttl: 300, stamp: cacheStamp)
            return applyRatingFilter(Self.boxsets(boxsets, matchingTmdbCollectionId: tmdbCollectionId))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    /// The boxsets of `list` carrying `tmdbCollectionId` as their TMDb
    /// collection provider id — how a 10.x server's auto-created collections
    /// are recognised, since it has no reverse lookup. Shared by the cached and
    /// the freshly-fetched path so the two can't drift; `nonisolated static`
    /// because it only reads its parameters.
    nonisolated static func boxsets(_ list: [BaseItemDto], matchingTmdbCollectionId id: String) -> [BaseItemDto] {
        list.filter { boxset in
            boxset.providerIDs?.contains { key, value in
                key.caseInsensitiveCompare("TmdbCollection") == .orderedSame && value == id
            } ?? false
        }
    }

    // MARK: - Media Segments

    /// Intro / outro segments for an item, or `[]` when the server can't have
    /// them.
    ///
    /// Returns `[]` — without touching the network — below
    /// `ServerVersion.mediaSegments` and while the version hasn't been learned
    /// yet, the same shape as `getItemUserData`. An empty list is already what
    /// the sole consumer (`VLCStreamPresenter`'s skip button) treats as "no skip buttons",
    /// which is also what a 10.9 server's 404 produced: the gate removes a
    /// failed request and a log line per playback, and changes nothing the user
    /// can see. The Intro Skipper plugin is a separate precondition — a 12.0
    /// server without it also answers with an empty list.
    public func getMediaSegments(itemId: String, includeSegmentTypes: [JellyfinAPI.MediaSegmentType]? = nil) async throws -> [MediaSegmentDto] {
        guard serverSupports(.mediaSegments) else { return [] }
        guard let client = getClient() else { throw JellyfinError.notConnected }
        let response = try await client.send(Paths.getItemSegments(itemID: itemId, includeSegmentTypes: includeSegmentTypes))
        return response.value.items ?? []
    }
}
