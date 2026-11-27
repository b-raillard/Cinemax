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

    public init(dto: BaseItemDto) {
        id = dto.id ?? ""
        name = dto.name ?? ""
        number = dto.channelNumber
        logoTag = dto.imageTags?[ImageType.primary.rawValue]
        isFavorite = dto.userData?.isFavorite ?? false
        programTitle = dto.currentProgram?.name
        programStart = dto.currentProgram?.startDate
        programEnd = dto.currentProgram?.endDate
    }
}
