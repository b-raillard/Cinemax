import CinemaxKit

/// The async source of the channel list a live player zaps through.
typealias LiveChannelProvider = @Sendable () async -> [LiveChannel]

/// Channel zapping expressed through the episode navigator the players already
/// understand: previous / next with wrap-around.
enum LiveChannelNavigation {
    /// Wraps around: after the last channel comes the first.
    static func build(for channelId: String, in channels: [LiveChannel])
        -> (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?) {
        guard channels.contains(where: { $0.id == channelId }) else { return (nil, nil, nil) }
        let refs = channels.map { EpisodeRef(id: $0.id, title: title(for: $0)) }
        let indexByID = Dictionary(refs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let neighbours: @Sendable (String) -> (EpisodeRef?, EpisodeRef?)? = { id in
            guard let index = indexByID[id], refs.count > 1 else {
                return indexByID[id] == nil ? nil : (nil, nil)
            }
            return (refs[(index - 1 + refs.count) % refs.count], refs[(index + 1) % refs.count])
        }
        let around = neighbours(channelId)
        return (around?.0, around?.1, neighbours)
    }

    /// "12 · Banc Direct", or the name alone.
    static func title(for channel: LiveChannel) -> String {
        guard let number = channel.number, !number.isEmpty else { return channel.name }
        return "\(number) · \(channel.name)"
    }
}
