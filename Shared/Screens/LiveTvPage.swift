import Foundation
import CinemaxKit

/// A channel on the TV tab: the channel, what airs on it now (nil without a
/// guide) and how far through it is.
struct LiveTvTile: Identifiable, Equatable {
    let channel: LiveChannel
    let programme: LiveProgramme?
    let progress: Double?

    var id: String { channel.id }
}

/// What the TV hero draws behind its text (owner, 10/12): the programme's
/// image when it has one, else the CHANNEL — its logo, large on a plate, or
/// its name when it has no logo either. The film-strip placeholder said
/// nothing on a server with channels and no guide.
enum LiveTvHeroBackdrop: Equatable {
    case programmeImage
    case channelLogo
    case channelName

    static func resolve(_ tile: LiveTvTile) -> Self {
        if tile.programme?.imageTag != nil { return .programmeImage }
        return tile.channel.logoTag != nil ? .channelLogo : .channelName
    }

    /// The small logo tile beside « EN DIRECT »: over a programme's image
    /// only — otherwise the backdrop already shows the channel.
    var showsLogoTile: Bool { self == .programmeImage }
}

/// What the TV tab shows, decided from the channel list (the ONE order,
/// favourites first) and the programmes airing now. Pure: no view, no clock.
struct LiveTvPage: Equatable {
    /// Walking the one order (owner, 11/12 — what airs now, when we know it):
    /// the first channel whose airing programme has an image, else the first
    /// channel airing a programme, else the first channel. No sort of its
    /// own, no memory of the last channel watched. nil when there is no
    /// channel.
    let hero: LiveTvTile?
    /// « Vos chaînes favorites »: the favourites, in list order. Empty hides the row.
    let favourites: [LiveChannel]
    /// « En direct ».
    let onNow: [LiveTvTile]
    /// The non-empty category rows, in `Category` order.
    let categories: [(LiveProgramme.Category, [LiveTvTile])]
    /// False when no programme is left airing once the time filter ran.
    let hasGuide: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hero == rhs.hero && lhs.favourites == rhs.favourites && lhs.onNow == rhs.onNow
            && lhs.hasGuide == rhs.hasGuide && lhs.categories.count == rhs.categories.count
            && zip(lhs.categories, rhs.categories).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    /// A programme airs at `now` when it has not ended and has started — a nil
    /// bound is unknown, never a reason to drop it.
    static func isAiring(_ programme: LiveProgramme, now: Date) -> Bool {
        if let end = programme.end, end <= now { return false }
        if let start = programme.start, start > now { return false }
        return true
    }

    static func build(channels: [LiveChannel], airing: [LiveProgramme], now: Date) -> Self {
        let live = airing.filter { isAiring($0, now: now) }
        let favourites = channels.filter(\.isFavorite)
        guard !live.isEmpty else {
            let tiles = channels.map { LiveTvTile(channel: $0, programme: nil, progress: nil) }
            return Self(hero: tiles.first,
                              favourites: favourites, onNow: tiles, categories: [], hasGuide: false)
        }
        var byChannel: [String: LiveProgramme] = [:]
        for programme in live where byChannel[programme.channelId] == nil {
            byChannel[programme.channelId] = programme
        }
        func tile(_ channel: LiveChannel) -> LiveTvTile {
            let programme = byChannel[channel.id]
            let progress = programme.flatMap {
                LivePlaybackPolicy.programProgress(start: $0.start, end: $0.end, now: now)
            }
            return LiveTvTile(channel: channel, programme: programme, progress: progress)
        }
        let tiles = channels.map(tile)
        let airingTiles = tiles.filter { $0.programme != nil }
        let rows = LiveProgramme.Category.allCases.compactMap { category -> (LiveProgramme.Category, [LiveTvTile])? in
            let inRow = airingTiles.filter { $0.programme?.categories.contains(category) == true }
            return inRow.isEmpty ? nil : (category, inRow)
        }
        let hero = airingTiles.first { $0.programme?.imageTag != nil } ?? airingTiles.first ?? tiles.first
        return Self(hero: hero, favourites: favourites, onNow: airingTiles,
                          categories: rows, hasGuide: true)
    }
}

/// The channel search of « Rechercher » (`LiveTvSearchScreen`) and of
/// « Toutes les chaînes » / « Chaînes favorites »: on the device, over what
/// the app already holds (the whole channel list, each with its current
/// programme) — no request. A channel matches when its name, its number or
/// its programme on now — as `LiveChannelRow` prints it, the list's own
/// `programTitle`, never an ended one — contains the query, case, diacritics
/// and punctuation folded by `LibrarySearchRanker.normalize` (« arte » finds
/// « ARTÉ »), and again with the spaces removed (« tf 1 » finds « TF1 »,
/// « france2 » « France 2 »). Every match is kept, in the order given (the
/// one channel order): no ranking, no stop words — a number query is one or
/// two characters. Pure.
enum LiveChannelSearch {
    /// The query folded for matching; nil when nothing is left to search.
    static func normalizedQuery(_ raw: String) -> String? {
        let query = LibrarySearchRanker.normalize(LibrarySearchRanker.sanitize(raw))
        return query.isEmpty ? nil : query
    }

    /// One-shot filter (tests, small lists): `LiveChannelSearchIndex` folded and dropped.
    static func channels(_ channels: [LiveChannel], query: String, now: Date) -> [LiveChannel] {
        LiveChannelSearchIndex(channels, now: now).filter(query)
    }
}

/// The channels with their searchable words folded ONCE — rebuilt when the
/// list (or the clock that ends a programme) changes, not on every keystroke
/// or body pass: 228 channels × 3 strings were folded per render. Pure.
struct LiveChannelSearchIndex {
    private struct Entry {
        let channel: LiveChannel
        let folded: [String]
        let compact: [String]
    }

    private var entries: [Entry] = []

    init() {}

    init(_ channels: [LiveChannel], now: Date) {
        entries = channels.map { channel in
            let programme = LivePlaybackPolicy.programmeTitle(channel.programTitle, end: channel.programEnd, now: now)
            let folded = [channel.name, channel.number, programme].compactMap { $0 }.map(LibrarySearchRanker.normalize)
            return Entry(channel: channel, folded: folded,
                         compact: folded.map { $0.replacingOccurrences(of: " ", with: "") })
        }
    }

    /// The matching channels in index order; every channel for an empty query.
    func filter(_ raw: String) -> [LiveChannel] {
        guard let query = LiveChannelSearch.normalizedQuery(raw) else { return entries.map(\.channel) }
        let compactQuery = query.replacingOccurrences(of: " ", with: "")
        return entries.filter { entry in
            entry.folded.contains { $0.contains(query) } || entry.compact.contains { $0.contains(compactQuery) }
        }.map(\.channel)
    }

    /// The ids `filter` keeps; nil for an empty query (nothing to narrow).
    func matchingIds(_ raw: String) -> Set<String>? {
        guard LiveChannelSearch.normalizedQuery(raw) != nil else { return nil }
        return Set(filter(raw).map(\.id))
    }
}

/// When the tab re-reads the guide.
enum LiveTvRefresh {
    /// Just after the earliest end among the programmes airing now; the
    /// no-guide delay when none is.
    static func nextDelay(airing: [LiveProgramme], now: Date) -> TimeInterval {
        let earliest = airing.filter { LiveTvPage.isAiring($0, now: now) }.compactMap(\.end).min()
        return LivePlaybackPolicy.programmeRefreshDelay(programEnd: earliest, now: now)
    }

    /// The channel list's own guide (« Toutes les chaînes »): the soonest
    /// re-read any channel's programme asks for (`programmeRefreshDelay`, so
    /// an ended programme is retried while the 60 s cache may still serve
    /// it); the no-guide delay without a channel.
    static func nextDelay(channels: [LiveChannel], now: Date) -> TimeInterval {
        channels.map { LivePlaybackPolicy.programmeRefreshDelay(programEnd: $0.programEnd, now: now) }.min()
            ?? LivePlaybackPolicy.noGuideRefreshDelay
    }
}
