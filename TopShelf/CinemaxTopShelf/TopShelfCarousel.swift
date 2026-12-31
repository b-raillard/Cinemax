import Foundation
#if !CINEMAX_EXTENSION
// `EpisodeSpoilerRule`, which the extension compiles from source.
import CinemaxKit
#endif

/// What the Apple TV's full-screen shelf shows, decided without TVServices or
/// the network: which titles, in which order, and what each one says.
/// `ContentProvider` runs the queries and copies the answers into
/// `TVTopShelfCarouselItem`s.
///
/// Compiled into the extension AND, by source, into the tvOS app — only so
/// `TopShelfCarouselTests` can reach it (an extension is not a test host).
enum TopShelfCarousel {
    static let limit = 8
    /// Places « À suivre » and the recent additions each keep when they have
    /// something to show: eight titles in progress would otherwise hide both.
    static let reservedPlaces = 2
    /// The `fields` of every query. `OfficialRating` is what the age cap reads
    /// (`/Shows/NextUp` never returns it unasked); `MediaSources` carries the
    /// streams of every version.
    static let fields = "OfficialRating,Overview,Genres,MediaSources"

    // MARK: - Server answers

    /// Everything but the id is optional: one odd title must not cost the shelf.
    struct Item: Decodable, Sendable, ExtensionCappedItem {
        let id: String
        let name: String?
        let type: String?
        let seriesName: String?
        let seriesId: String?
        let parentIndexNumber: Int?
        let indexNumber: Int?
        let officialRating: String?
        private(set) var overview: String?
        let genres: [String]?
        let runTimeTicks: Int64?
        let premiereDate: String?
        let productionYear: Int?
        let userData: UserData?
        let mediaSources: [MediaSource]?
        private(set) var imageTags: [String: String]?
        private(set) var backdropImageTags: [String]?
        let parentBackdropItemId: String?
        let parentBackdropImageTags: [String]?
        private(set) var parentThumbItemId: String?
        let parentThumbImageTag: String?
        let parentLogoItemId: String?
        let parentLogoImageTag: String?
        private(set) var seriesPrimaryImageTag: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", type = "Type", seriesName = "SeriesName", seriesId = "SeriesId"
            case parentIndexNumber = "ParentIndexNumber", indexNumber = "IndexNumber"
            case officialRating = "OfficialRating", overview = "Overview", genres = "Genres"
            case runTimeTicks = "RunTimeTicks", premiereDate = "PremiereDate", productionYear = "ProductionYear"
            case userData = "UserData", mediaSources = "MediaSources"
            case imageTags = "ImageTags", backdropImageTags = "BackdropImageTags"
            case parentBackdropItemId = "ParentBackdropItemId", parentBackdropImageTags = "ParentBackdropImageTags"
            case parentThumbItemId = "ParentThumbItemId", parentThumbImageTag = "ParentThumbImageTag"
            case parentLogoItemId = "ParentLogoItemId", parentLogoImageTag = "ParentLogoImageTag", seriesPrimaryImageTag = "SeriesPrimaryImageTag"
        }

        /// An episode and its series are one work: the shelf shows it once.
        var workId: String { seriesId ?? id }

        /// « Masquer les spoilers » (`EpisodeSpoilerRule`): the series' backdrop or
        /// no picture, and no synopsis. Taken off the title ITSELF, so the page
        /// drawn, its file name, the picture tvOS fetches and the summary
        /// VoiceOver reads all follow.
        func hidingSpoilers(_ isEnabled: Bool) -> Self {
            guard EpisodeSpoilerRule.hides(
                isEpisode: type == "Episode", isPlayed: userData?.isPlayed ?? false, enabled: isEnabled
            ) else { return self }
            var item = self
            item.overview = nil
            item.imageTags = nil
            item.backdropImageTags = nil
            item.parentThumbItemId = nil
            item.seriesPrimaryImageTag = nil
            return item
        }
    }

    struct UserData: Decodable, Sendable {
        let playbackPositionTicks: Int64?
        let isPlayed: Bool?
        enum CodingKeys: String, CodingKey { case playbackPositionTicks = "PlaybackPositionTicks", isPlayed = "Played" }
    }

    struct MediaSource: Decodable, Sendable {
        let defaultAudioStreamIndex: Int?
        let mediaStreams: [MediaStream]?
        enum CodingKeys: String, CodingKey {
            case defaultAudioStreamIndex = "DefaultAudioStreamIndex", mediaStreams = "MediaStreams"
        }
    }

    struct MediaStream: Decodable, Sendable {
        let type: String?
        let index: Int?
        let width: Int?
        let height: Int?
        let videoRange: String?
        let videoRangeType: String?
        let profile: String?
        let displayTitle: String?
        enum CodingKeys: String, CodingKey {
            case type = "Type", index = "Index", width = "Width", height = "Height"
            case videoRange = "VideoRange", videoRangeType = "VideoRangeType"
            case profile = "Profile", displayTitle = "DisplayTitle"
        }
    }

    // MARK: - Which titles

    enum Source: Equatable, Sendable { case inProgress, nextUp, recentlyAdded }

    struct Entry: Sendable {
        let item: Item
        let source: Source
    }

    enum Outcome: Sendable {
        case titles([Entry])
        /// The server answered and has nothing to show: the static image.
        case nothing
        /// No query was answered at all.
        case unreachable
    }

    /// `nil` = that query failed or was given up on. A missing answer only
    /// costs its own titles. Spoilers go last: which titles are shown does not
    /// depend on them.
    static func outcome(inProgress: [Item]?, nextUp: [Item]?, recentlyAdded: [Item]?, hidesSpoilers: Bool) -> Outcome {
        if inProgress == nil, nextUp == nil, recentlyAdded == nil { return .unreachable }
        let entries = merge(inProgress: inProgress ?? [], nextUp: nextUp ?? [], recentlyAdded: recentlyAdded ?? [])
            .map { Entry(item: $0.item.hidingSpoilers(hidesSpoilers), source: $0.source) }
        return entries.isEmpty ? .nothing : .titles(entries)
    }

    /// In progress, then next up, then recently added; one entry per work, the
    /// first source winning. The last two keep `reservedPlaces` each, and any
    /// place they do not need goes back to the titles before them.
    ///
    /// A title with no artwork at all would be an empty full-screen page: only
    /// one the user has actually started is kept.
    static func merge(inProgress: [Item], nextUp: [Item], recentlyAdded: [Item]) -> [Entry] {
        var seen = Set<String>()
        func entries(_ items: [Item], _ source: Source) -> [Entry] {
            items
                .filter { source == .inProgress || artwork(for: $0) != nil }
                .filter { seen.insert($0.workId).inserted }
                .map { Entry(item: $0, source: source) }
        }
        let started = entries(inProgress, .inProgress)
        let following = entries(nextUp, .nextUp)
        let added = entries(recentlyAdded, .recentlyAdded)

        let keptForAdded = min(reservedPlaces, added.count)
        let keptForFollowing = min(reservedPlaces, following.count)
        var result = Array(started.prefix(limit - keptForFollowing - keptForAdded))
        result += following.prefix(limit - keptForAdded - result.count)
        result += added.prefix(limit - result.count)
        return result
    }

    /// The two « recently added » answers as one list, like Home's row: a show
    /// that just received episodes, then a new title, in turn — so the few
    /// places the shelf has left show both kinds. `nil` when both failed.
    static func recentlyAdded(shows: [Item]?, titles: [Item]?) -> [Item]? {
        if shows == nil, titles == nil { return nil }
        // A server that ignores `groupItems` answers with bare episodes.
        let shows = (shows ?? []).filter { $0.type == "Series" }
        let titles = titles ?? []
        return (0..<max(shows.count, titles.count)).flatMap { index in
            [shows, titles].compactMap { index < $0.count ? $0[index] : nil }
        }
    }

    // MARK: - How it is shown

    enum Style: Equatable, Sendable {
        /// The buttons from the first instant, and no text at all.
        case buttonsAtOnce
        /// Nothing at first; a press brings the buttons and the summary.
        case detailsOnPress
    }

    /// One style for the whole shelf. The buttons at once, as long as every page
    /// says its own title: over a bare picture that style never would, not even
    /// after a press.
    static func style(pages: Int, entries: Int) -> Style {
        pages == entries ? .buttonsAtOnce : .detailsOnPress
    }

    // MARK: - What each title says

    /// The line above the title. The remaining time reads as on Home
    /// (`home.remainingTime.*`), and is left out under a minute.
    static func contextTitle(_ entry: Entry, _ language: Language) -> String {
        switch entry.source {
        case .nextUp:
            return language.text(fr: "À suivre", en: "Next Up", de: "Als Nächstes")
        case .recentlyAdded:
            return language.text(fr: "Ajouté récemment", en: "Recently Added", de: "Neu hinzugefügt")
        case .inProgress:
            let resume = language.text(fr: "Reprendre", en: "Resume", de: "Fortsetzen")
            return remainingMinutes(entry.item).map { "\(resume) · \(remainingTime(minutes: $0, language))" } ?? resume
        }
    }

    static func remainingMinutes(_ item: Item) -> Int? {
        guard let runtime = item.runTimeTicks, let position = item.userData?.playbackPositionTicks,
              position > 0, position < runtime else { return nil }
        let minutes = Int((runtime - position) / 600_000_000)
        return minutes > 0 ? minutes : nil
    }

    static func remainingTime(minutes: Int, _ language: Language) -> String {
        if minutes >= 60 {
            let hours = minutes / 60, rest = minutes % 60
            return language.text(
                fr: "\(hours) h \(rest) min restantes",
                en: "\(hours)h \(rest)m remaining",
                de: "noch \(hours) Std. \(rest) Min."
            )
        }
        return language.text(
            fr: minutes > 1 ? "\(minutes) min restantes" : "\(minutes) min restante",
            en: "\(minutes)m remaining",
            de: "noch \(minutes) Min."
        )
    }

    /// An episode goes by its series; the summary says which episode it is.
    static func title(_ item: Item) -> String {
        nonEmpty(item.seriesName) ?? nonEmpty(item.name) ?? ""
    }

    static func synopsis(_ item: Item) -> String? {
        nonEmpty(item.overview?.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    /// Drawn in the `.details` style only (`style(pages:entries:)`), after a
    /// press, about four lines: the title, why it is here and which episode,
    /// then what is left for the synopsis — on one run, a line break would cost
    /// a line. A page with all that written on it (`isOnPicture`) says nothing
    /// twice: the episode's own name, and the synopsis.
    static func summary(_ entry: Entry, _ language: Language, isOnPicture: Bool) -> String? {
        let item = entry.item
        let head: [String?] = if isOnPicture {
            [nonEmpty(item.seriesName) == nil ? nil : nonEmpty(item.name)]
        } else {
            [
                nonEmpty(title(item)),
                [contextTitle(entry, language), episodeLine(item)].compactMap { $0 }.joined(separator: " · ")
            ]
        }
        return nonEmpty((head + [synopsis(item)]).compactMap { $0 }.joined(separator: "\n"))
    }

    /// « S1:E2 · Deux hommes morts », or whichever half the server knows.
    static func episodeLine(_ item: Item) -> String? {
        guard nonEmpty(item.seriesName) != nil else { return nil }
        let parts = [episodeCode(item), nonEmpty(item.name)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func episodeCode(_ item: Item) -> String? {
        guard nonEmpty(item.seriesName) != nil,
              let season = item.parentIndexNumber, let episode = item.indexNumber else { return nil }
        return "S\(season):E\(episode)"
    }

    static func genre(_ item: Item) -> String? {
        item.genres?.lazy.compactMap(nonEmpty).first
    }

    static func duration(_ item: Item) -> TimeInterval {
        TimeInterval(item.runTimeTicks ?? 0) / 10_000_000
    }

    /// The release date when it falls in the production year (or no year is
    /// known), the 1 January of that year otherwise: a festival premiere a year
    /// early must not contradict the year the fiche shows. At noon UTC, so no
    /// time zone turns it into the previous year.
    static func creationDate(_ item: Item) -> Date? {
        let premiere = item.premiereDate.map { $0.prefix(10).split(separator: "-").compactMap { Int($0) } } ?? []
        var parts = DateComponents(year: item.productionYear, month: 1, day: 1, hour: 12)
        if premiere.count == 3, item.productionYear == nil || item.productionYear == premiere[0] {
            parts = DateComponents(year: premiere[0], month: premiere[1], day: premiere[2], hour: 12)
        }
        guard parts.year != nil, let utc = TimeZone(identifier: "UTC") else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: parts)
    }

    // MARK: - Picture and sound

    enum Resolution: Int, Sendable { case highDefinition = 1, ultraHD }
    enum Range: Int, Sendable { case hdr = 1, dolbyVision }

    struct Quality: Equatable, Sendable {
        var resolution: Resolution?
        var range: Range?
        var atmos = false
    }

    /// The marks of the version the app would play: the best picture first,
    /// then ITS default audio track. Same thresholds as CinemaxKit's
    /// `MediaSourceQuality` (the fiche's badges), which cannot be linked here.
    static func quality(_ item: Item) -> Quality {
        func rank(_ quality: Quality) -> [Int] {
            [quality.resolution?.rawValue ?? 0, quality.range?.rawValue ?? 0, quality.atmos ? 1 : 0]
        }
        return (item.mediaSources ?? []).map(quality(of:))
            .max { rank($0).lexicographicallyPrecedes(rank($1)) } ?? Quality()
    }

    private static func quality(of source: MediaSource) -> Quality {
        let streams = source.mediaStreams ?? []
        var quality = Quality()
        if let video = streams.first(where: { $0.type == "Video" }) {
            let width = video.width ?? 0, height = video.height ?? 0
            if width >= 3800 || height >= 2100 {
                quality.resolution = .ultraHD
            } else if width >= 1200 || height >= 700 {
                quality.resolution = .highDefinition
            }
            let type = video.videoRangeType?.uppercased() ?? ""
            if type.hasPrefix("DOVI") {
                quality.range = .dolbyVision
            } else if type.hasPrefix("HDR10") || type == "HLG" || video.videoRange?.uppercased() == "HDR" {
                quality.range = .hdr
            }
        }
        let audio = streams.filter { $0.type == "Audio" }
        let played = audio.first { $0.index != nil && $0.index == source.defaultAudioStreamIndex } ?? audio.first
        quality.atmos = [played?.profile, played?.displayTitle]
            .contains { $0?.localizedCaseInsensitiveContains("atmos") == true }
        return quality
    }

    // MARK: - Artwork

    struct Artwork: Equatable, Sendable {
        let itemId: String
        let type: String
    }

    /// The title's own backdrop, the series' one, a thumb, then whatever
    /// primary image there is — chosen from the tags the server sent, since the
    /// SYSTEM fetches the picture and a 404 there is a blank page.
    static func artwork(for item: Item) -> Artwork? {
        if item.backdropImageTags?.isEmpty == false { return Artwork(itemId: item.id, type: "Backdrop") }
        if let parent = item.parentBackdropItemId, item.parentBackdropImageTags?.isEmpty == false {
            return Artwork(itemId: parent, type: "Backdrop")
        }
        if item.imageTags?["Thumb"] != nil { return Artwork(itemId: item.id, type: "Thumb") }
        if let parent = item.parentThumbItemId { return Artwork(itemId: parent, type: "Thumb") }
        if item.imageTags?["Primary"] != nil { return Artwork(itemId: item.id, type: "Primary") }
        if let series = item.seriesId, item.seriesPrimaryImageTag != nil { return Artwork(itemId: series, type: "Primary") }
        return nil
    }

    // MARK: - Language

    enum Language: Sendable {
        case french, english, german

        /// The device's first preferred language the app ships, English
        /// otherwise — the app's `AppLanguage` reading.
        init(preferred tags: [String]) {
            for tag in tags {
                switch tag.prefix(2).lowercased() {
                case "fr": self = .french; return
                case "en": self = .english; return
                case "de": self = .german; return
                default: continue
                }
            }
            self = .english
        }

        func text(fr: String, en: String, de: String) -> String {
            switch self {
            case .french: fr
            case .english: en
            case .german: de
            }
        }
    }

    // MARK: - Time

    /// `operation`'s answer, or `nil` once `duration` has passed. The loser is
    /// cancelled, so `operation` must honour cancellation (URLSession does).
    static func within<Value: Sendable>(
        _ duration: Duration,
        _ operation: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: duration)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = await group.next() else { return nil }
            return first
        }
    }

    /// `fetch`'s answer within `budget`, then `refine`'s reading of it within
    /// `refinement` — or the time left of `budget` when that is shorter. A
    /// refinement that comes too late, or not at all, leaves the answer as
    /// fetched: it never costs it.
    static func refined<Value: Sendable>(
        budget: Duration, refinement: Duration,
        fetch: @escaping @Sendable () async -> Value?,
        refine: @escaping @Sendable (Value) async -> Value?
    ) async -> Value? {
        let start = ContinuousClock.now
        guard let fetched = await within(budget, fetch) else { return nil }
        let left = min(refinement, budget - start.duration(to: .now))
        guard left > .zero else { return fetched }
        return await within(left) { await refine(fetched) } ?? fetched
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
