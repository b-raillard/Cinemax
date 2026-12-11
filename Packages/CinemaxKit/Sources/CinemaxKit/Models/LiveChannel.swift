import Foundation
import JellyfinAPI

/// A Live TV channel, reduced to what the channel list and the zapping
/// navigator need. `id` is `""` when the server sent none — the client method
/// drops such entries.
public struct LiveChannel: Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let number: String?
    /// The `Primary` image tag (the channel logo), when the server has one.
    public let logoTag: String?
    public let isFavorite: Bool
    public let programTitle: String?
    public let programStart: Date?
    public let programEnd: Date?
    /// The current programme's id and `Primary` image tag — the opening
    /// screen's « Affiche du programme » (`LiveOpeningLoaderPolicy`). Carried
    /// by `/LiveTv/Channels` itself (`isAddCurrentProgram`, images enabled),
    /// so the image rides the list every player entry point already holds.
    public let programId: String?
    public let programImageTag: String?

    public init(dto: BaseItemDto) {
        id = dto.id ?? ""
        name = dto.name ?? ""
        number = dto.channelNumber
        logoTag = dto.imageTags?[ImageType.primary.rawValue]
        isFavorite = dto.userData?.isFavorite ?? false
        programTitle = dto.currentProgram?.name
        programStart = dto.currentProgram?.startDate
        programEnd = dto.currentProgram?.endDate
        programId = dto.currentProgram?.id
        programImageTag = dto.currentProgram?.imageTags?[ImageType.primary.rawValue]
    }
}

/// The ONE channel order of the app, built on the device: favourites first,
/// then every other channel; inside each group the channel NUMBER ascending,
/// compared numerically (« 2 » before « 10 », « 5.9 » before « 5.10 »), a
/// channel without a number after the numbered ones; then the name, then the
/// id (a total order, so two servers answering in different orders give the
/// same list). Play history plays no part: Jellyfin's `enableFavoriteSorting`
/// ranks every channel the account has user data for (played once, or starred
/// then un-starred) ahead of the rest, which reshuffled the list the first
/// time a channel was watched (bench acceptance, finding F1). Pure.
public enum LiveChannelOrder {
    public static func sorted(_ channels: [LiveChannel]) -> [LiveChannel] {
        channels.sorted(by: precedes)
    }

    public static func precedes(_ lhs: LiveChannel, _ rhs: LiveChannel) -> Bool {
        if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
        switch (number(lhs), number(rhs)) {
        case let (left?, right?):
            let byNumber = left.compare(right, options: [.numeric])
            if byNumber != .orderedSame { return byNumber == .orderedAscending }
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case (nil, nil):
            break
        }
        let byName = lhs.name.compare(rhs.name, options: [.numeric, .caseInsensitive, .diacriticInsensitive])
        if byName != .orderedSame { return byName == .orderedAscending }
        return lhs.id < rhs.id
    }

    /// A blank number is no number.
    private static func number(_ channel: LiveChannel) -> String? {
        guard let raw = channel.number?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }
}
