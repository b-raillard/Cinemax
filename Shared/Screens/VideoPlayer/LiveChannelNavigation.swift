import CinemaxKit

/// The async source of the channel list a live player zaps through.
typealias LiveChannelProvider = @Sendable () async -> [LiveChannel]

/// The neighbours of a channel and the navigator to zap with — what both play
/// entry points take up front. A named type rather than the 3-tuple the episode
/// navigation still returns (that one predates the `large_tuple` lint and is
/// baselined; a new one would not be).
struct LiveChannelNavigationResult: Sendable {
    let previous: EpisodeRef?
    let next: EpisodeRef?
    let navigator: EpisodeNavigator?

    static let empty = Self(previous: nil, next: nil, navigator: nil)
}

/// Channel zapping expressed through the episode navigator the players already
/// understand: previous / next with wrap-around.
enum LiveChannelNavigation {
    /// Wraps around: after the last channel comes the first.
    static func build(for channelId: String, in channels: [LiveChannel]) -> LiveChannelNavigationResult {
        guard channels.contains(where: { $0.id == channelId }) else { return .empty }
        return result(for: channelId, neighbours: neighbourLookup(channels))
    }

    /// The player's zapping after a favourite star landed: rebuilt from the
    /// FRESH list (favourites first, the ONE order) around the channel headed
    /// to, so previous / next zap in the order the panel and the page show.
    /// `nil` when that list does not name the channel (or is empty): the
    /// player then keeps the navigator it has — a re-read never takes zapping
    /// away.
    static func rebuiltAfterStar(heading channelId: String, fresh: [LiveChannel]) -> LiveChannelNavigationResult? {
        let rebuilt = build(for: channelId, in: fresh)
        return rebuilt.navigator == nil ? nil : rebuilt
    }

    /// O(n): one index shared by every row — replaces a per-row `build` (O(n²)
    /// over a whole list). Same answer as `build(for:in:)` for every id.
    static func buildAll(_ channels: [LiveChannel]) -> [String: LiveChannelNavigationResult] {
        let neighbours = neighbourLookup(channels)
        var all: [String: LiveChannelNavigationResult] = [:]
        all.reserveCapacity(channels.count)
        for channel in channels where all[channel.id] == nil {
            all[channel.id] = result(for: channel.id, neighbours: neighbours)
        }
        return all
    }

    private static func neighbourLookup(_ channels: [LiveChannel]) -> EpisodeNavigator {
        let refs = channels.map { EpisodeRef(id: $0.id, title: title(for: $0)) }
        let indexByID = Dictionary(refs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return { id in
            guard let index = indexByID[id], refs.count > 1 else {
                return indexByID[id] == nil ? nil : (nil, nil)
            }
            return (refs[(index - 1 + refs.count) % refs.count], refs[(index + 1) % refs.count])
        }
    }

    private static func result(for channelId: String, neighbours: @escaping EpisodeNavigator) -> LiveChannelNavigationResult {
        let around = neighbours(channelId)
        return LiveChannelNavigationResult(previous: around?.0, next: around?.1, navigator: neighbours)
    }

    /// Where a press on previous / next goes: the neighbour of the channel the
    /// player is HEADING to — the target of the zap still in flight, else the
    /// one on screen. Counting from the channel on screen instead sent five
    /// quick « next » to the same neighbour. `nil` when there is none.
    static func zapTarget(from headingId: String, forward: Bool, navigator: EpisodeNavigator) -> EpisodeRef? {
        guard let around = navigator(headingId) else { return nil }
        return forward ? around.1 : around.0
    }

    /// "12 · Banc Direct", or the name alone.
    static func title(for channel: LiveChannel) -> String {
        guard let number = channel.number, !number.isEmpty else { return channel.name }
        return "\(number) · \(channel.name)"
    }
}
