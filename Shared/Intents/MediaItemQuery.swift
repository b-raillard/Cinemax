#if os(iOS)
import AppIntents
import Foundation
import CinemaxKit
import JellyfinAPI

/// Resolves library items for Siri and the Shortcuts editor.
///
/// Runs **without the app's UI** — see `IntentSessionProvider`. Every entry
/// point rebuilds its own session, because there is no guarantee the app has a
/// scene (or has ever launched) when the system asks.
///
/// No local index backs this: matching goes straight to the server through
/// `LibrarySearchRanker`, the same path the search screen uses. That shared path
/// is what makes a dictated title resolvable — it folds the punctuation and
/// diacritics dictation drops. The cost is that resolution needs the network;
/// offline, the honest answer is "nothing", not a stale guess.
struct MediaItemQuery: EntityStringQuery {

    /// Enough to disambiguate, few enough that a Siri list stays usable and a
    /// picker doesn't turn into an unscrollable dump of a large library.
    private static let maxResults = 12

    /// What a spoken or typed title may match. Mirrors `SearchScope.all`.
    private static let searchableKinds: [BaseItemKind] = [.movie, .series, .episode]

    // MARK: Re-resolving a saved shortcut

    /// **The cross-server guard.** A shortcut built while signed in to one
    /// server must not resolve against another — silently playing a different
    /// item would be worse than failing. Identities that don't belong to the
    /// active server are dropped, and App Intents surfaces that as an
    /// unresolvable parameter.
    func entities(for identifiers: [String]) async throws -> [MediaItemEntity] {
        guard let session = await IntentSessionProvider.makeSession() else { return [] }
        let serverId = session.context.serverId

        var resolved: [MediaItemEntity] = []
        for raw in identifiers {
            guard let parsed = MediaEntityID(rawValue: raw), parsed.belongs(to: serverId) else { continue }
            guard let item = try? await session.api.getItem(
                userId: session.context.userId,
                itemId: parsed.itemId
            ) else { continue }
            if let entity = MediaItemEntity(item: item, serverId: serverId) {
                resolved.append(entity)
            }
        }
        return resolved
    }

    // MARK: Matching a spoken or typed title

    func entities(matching string: String) async throws -> [MediaItemEntity] {
        guard let session = await IntentSessionProvider.makeSession() else { return [] }
        let query = LibrarySearchRanker.sanitize(string)
        guard !query.isEmpty else { return [] }

        let outcome = await LibrarySearchRanker.rank(
            query: query,
            userId: session.context.userId,
            includeItemTypes: Self.searchableKinds,
            includeProviderIds: false,
            api: session.api
        )
        return outcome.items
            .prefix(Self.maxResults)
            .compactMap { MediaItemEntity(item: $0, serverId: session.context.serverId) }
    }

    // MARK: Suggestions

    /// What the Shortcuts editor offers before the user types anything.
    ///
    /// In-progress items first, then the next unwatched episodes — the two
    /// things someone building a shortcut is overwhelmingly likely to want.
    /// Cheap: no search, just the two rails the home screen already loads.
    ///
    /// The system asks several times in a row for one answer: the runs share one
    /// read (`SharedSuggestions`), keyed on the account and its age cap.
    func suggestedEntities() async throws -> [MediaItemEntity] {
        guard let context = IntentSessionProvider.resolveContext(keychain: KeychainService()) else { return [] }
        let key = SharedSuggestions.Key(context: context, maxAge: IntentSessionProvider.contentRatingLimit())
        return await SharedSuggestions.shared.titles(for: key) { await Self.readSuggestions() } ?? []
    }

    /// `nil` when neither rail answered.
    private static func readSuggestions() async -> [MediaItemEntity]? {
        guard let session = await IntentSessionProvider.makeSession() else { return nil }
        let serverId = session.context.serverId
        let userId = session.context.userId

        async let resume = try? session.api.getResumeItems(userId: userId, limit: 10)
        async let nextUp = try? session.api.getNextUpEpisodes(userId: userId, limit: 10)

        let (started, following) = (await resume, await nextUp)
        guard started != nil || following != nil else { return nil }
        let items = (started ?? []) + (following ?? [])

        // An episode is handed over as its series (`init(suggestion:)`), so
        // two episodes of one series collapse into one entry below.
        var seen = Set<String>()
        return items
            .compactMap { MediaItemEntity(suggestion: $0, serverId: serverId) }
            .filter { seen.insert($0.id).inserted }
            .prefix(Self.maxResults)
            .map { $0 }
    }
}

/// One read of Siri's suggestions, shared by the runs the system makes close
/// together: `updateAppShortcutParameters()` asks once per phrase naming a
/// title, one run after the other — about seven small requests each.
actor SharedSuggestions {
    static let shared = SharedSuggestions()

    /// Whose titles they are: an account or an age cap that changed never
    /// hears another's.
    struct Key: Equatable {
        let context: IntentSessionContext
        let maxAge: Int
    }

    /// How long after a read ended its answer still serves.
    static let window: Duration = .seconds(5)

    private struct Read {
        let id = UUID()
        let key: Key
        let task: Task<[MediaItemEntity]?, Never>
        var endedAt: ContinuousClock.Instant?
    }
    private var held: Read?

    /// The answer in flight or just read for `key`, else `read`'s. A failed
    /// read (`nil`) serves only those already waiting for it.
    func titles(
        for key: Key, now: ContinuousClock.Instant = .now,
        read: @escaping @Sendable () async -> [MediaItemEntity]?
    ) async -> [MediaItemEntity]? {
        if let held, held.key == key, held.endedAt.map({ $0.duration(to: now) < Self.window }) ?? true {
            return await held.task.value
        }
        let started = Read(key: key, task: Task { await read() })
        held = started
        let titles = await started.task.value
        if held?.id == started.id {
            if titles == nil { held = nil } else { held?.endedAt = .now }
        }
        return titles
    }

    /// The rails changed: the next run reads again.
    func forget() { held = nil }
}
#endif
