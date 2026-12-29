import Foundation
import CinemaxKit

/// « J'ai tout vu jusqu'ici »: what to mark, in which order, with which dates.
///
/// The order and the dates ARE the feature: « À suivre » is the episode after
/// the one watched most RECENTLY (`NextUpCorrection`), and the server keeps the
/// date an episode already carries unless it is sent one. So everything older
/// goes first and the chosen episode last, each with its own date, from one
/// clock — the chosen one is stamped even when it is already watched.
struct WatchedUpToPlan: Equatable, Sendable {
    /// A mark to send. Episodes already watched are in none of them: a dated
    /// mark would replace the day they were really watched.
    enum Step: Equatable, Sendable {
        /// A previous season none of whose episodes is watched. One call when
        /// the server's own list of that season is exactly `episodeIds`
        /// (`marksSeasonAtOnce`), one per episode otherwise.
        case season(id: String, episodeIds: [String])
        case episode(id: String)

        var episodeIds: [String] {
            switch self {
            case .season(_, let ids): ids
            case .episode(let id): [id]
            }
        }
    }

    let steps: [Step]
    /// Episodes that go from « not watched » to « watched ».
    let changedCount: Int

    /// One episode is what « Marquer comme vu » does without asking.
    var needsConfirmation: Bool { changedCount > 1 }

    /// `nil` for a special (its chain is its own: « up to here » says nothing
    /// about the seasons), and for an episode the list does not know.
    /// `seasons` are the series' seasons with their number, `watched` the ids
    /// already watched.
    init?(
        upTo episodeId: String, in all: [EpisodeReference],
        seasons: [(id: String, number: Int?)], watched: Set<String>
    ) {
        guard let target = all.first(where: { $0.id == episodeId }), let last = target.season, last != 0 else { return nil }
        let chain = SeriesEpisodeOrder.chain(all, specials: false)
        guard let index = chain.firstIndex(where: { $0.id == episodeId }) else { return nil }
        let before = chain[..<index]

        var steps: [Step] = []
        for (number, episodes) in Self.bySeason(before) {
            let unwatched = episodes.map(\.id).filter { !watched.contains($0) }
            let ids = seasons.filter { $0.number == number }.map(\.id)
            if number != last, unwatched.count == episodes.count, unwatched.count > 1, ids.count == 1 {
                steps.append(.season(id: ids[0], episodeIds: unwatched))
            } else {
                steps += unwatched.map { .episode(id: $0) }
            }
        }
        steps.append(.episode(id: episodeId))
        self.steps = steps
        changedCount = Set(steps.flatMap(\.episodeIds)).subtracting(watched).count
    }

    /// The date of the step at `index`: the last one is `now`, each earlier one
    /// a second older. Whole seconds — the date travels without fractions.
    func date(ofStep index: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(steps.count - 1 - index))
    }

    /// Whether marking the season itself marks the episodes meant and nothing
    /// else. The server cascades over ITS list of the season, which also holds
    /// the missing episodes of an account that displays them, and the specials
    /// aired during the season (server option « display specials within
    /// seasons »).
    static func marksSeasonAtOnce(meant: [String], serverList: [EpisodeReference]?) -> Bool {
        guard let serverList else { return false }
        return Set(serverList.map(\.id)) == Set(meant)
    }

    private static func bySeason(_ episodes: ArraySlice<EpisodeReference>) -> [(number: Int, episodes: [EpisodeReference])] {
        var groups: [(number: Int, episodes: [EpisodeReference])] = []
        // The chain is in season order; an episode without a season number
        // closes it, so it never comes before one that has one.
        for episode in episodes {
            guard let number = episode.season else { continue }
            if groups.last?.number == number {
                groups[groups.count - 1].episodes.append(episode)
            } else {
                groups.append((number, [episode]))
            }
        }
        return groups
    }
}

/// What the season's button offers, from the marks of its episodes.
enum SeasonMarkChoices: Equatable, Sendable {
    /// Nothing watched, nothing started: « Marquer la saison comme vue ».
    case watched
    /// Everything watched: « Marquer la saison comme non vue ».
    case unwatched
    /// In between: both, chosen in the question that follows.
    case both

    static func make(_ episodes: [(isPlayed: Bool, positionTicks: Int)]) -> Self {
        if !episodes.isEmpty, episodes.allSatisfy(\.isPlayed) { return .unwatched }
        return episodes.contains { $0.isPlayed || $0.positionTicks > 0 } ? .both : .watched
    }
}
