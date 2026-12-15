import Foundation
import JellyfinAPI

/// A guide programme, reduced to what the TV tab needs. `id` / `channelId`
/// are `""` when the server sent none — the client methods drop such entries.
public struct LiveProgramme: Sendable, Identifiable, Equatable {
    /// The four category rows of the TV tab, in row order. Read from the
    /// programme's `IsMovie` / `IsSports` / `IsKids` / `IsNews` flags — which the
    /// server derives from the guide's `<category>` values through its Live TV
    /// options — never asked of the server as a filter.
    public enum Category: String, Sendable, CaseIterable {
        case movies, sports, kids, news
    }

    public let id: String
    public let channelId: String
    public let title: String
    public let overview: String?
    public let start: Date?
    public let end: Date?
    /// The `Primary` image tag, when the server has one.
    public let imageTag: String?
    public let categories: Set<Category>

    public init(dto: BaseItemDto) {
        id = dto.id ?? ""
        channelId = dto.channelID ?? ""
        title = dto.name ?? ""
        overview = dto.overview
        start = dto.startDate
        end = dto.endDate
        imageTag = dto.imageTags?[ImageType.primary.rawValue]
        var categories: Set<Category> = []
        if dto.isMovie == true { categories.insert(.movies) }
        if dto.isSports == true { categories.insert(.sports) }
        if dto.isKids == true { categories.insert(.kids) }
        if dto.isNews == true { categories.insert(.news) }
        self.categories = categories
    }
}

/// How long a Live TV answer may be cached, and how far ahead the guide reads.
public enum LiveTvCachePolicy {
    public static let ceiling: TimeInterval = 60

    /// `min(ceiling, earliest end − now)` over the known ends: an answer is
    /// never served past the first programme it lists ending. `0` (= do not
    /// cache) when one of those ends has already passed (or is now). `nil`
    /// ends are ignored; with no known end nothing in the answer is
    /// time-bound, so it keeps the ceiling.
    public static func ttl(ends: [Date?], now: Date) -> TimeInterval {
        let known = ends.compactMap { $0 }
        guard let earliest = known.min() else { return ceiling }
        let remaining = earliest.timeIntervalSince(now)
        guard remaining > 0 else { return 0 }
        return min(ceiling, remaining)
    }

    /// 23:59:59.999 tomorrow in `calendar` (the device time zone): the start
    /// of today plus two CALENDAR days, minus 1 ms — never `now + 48 h`, which
    /// a daylight-saving change would put an hour off.
    public static func endOfTomorrow(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        let afterTomorrow = calendar.date(byAdding: .day, value: 2, to: today)
            ?? today.addingTimeInterval(2 * 86_400)
        return afterTomorrow.addingTimeInterval(-0.001)
    }

    /// An EMPTY channel list is not cached: `[]` is what a server answers
    /// while it is still reading a just-added source, and caching it would
    /// hide the channels from the next re-check.
    public static func cachesChannelList(count: Int) -> Bool {
        count > 0
    }
}
