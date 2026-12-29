import Foundation

/// What an `/Items` query asks of the year, the rating and the files. One value
/// rather than five parameters on `LibraryAPI.getItems`; the empty one sends
/// nothing.
///
/// The languages are read by 12.0 only (`ServerVersion.mediaLanguageFilters`):
/// an older server ignores them and answers with EVERY title (measured on
/// 10.11.0), so a caller offers them only where `getMediaLanguages` answers.
public struct ItemMediaFilter: Sendable, Equatable {
    public var years: [Int]?
    /// Only what has a 4K file. A series counts from 12.0 on, by its episodes.
    public var is4K: Bool
    /// The community rating's floor, itself included. An unrated title is out.
    public var minCommunityRating: Double?
    /// Any of these audio languages, as `getMediaLanguages` wrote them.
    public var audioLanguages: [String]
    /// Any of these subtitle languages, likewise.
    public var subtitleLanguages: [String]

    public init(
        years: [Int]? = nil,
        is4K: Bool = false,
        minCommunityRating: Double? = nil,
        audioLanguages: [String] = [],
        subtitleLanguages: [String] = []
    ) {
        self.years = years
        self.is4K = is4K
        self.minCommunityRating = minCommunityRating
        self.audioLanguages = audioLanguages
        self.subtitleLanguages = subtitleLanguages
    }
}

/// The languages a library's files carry, in the server's own codes: a filter
/// must send them back untouched (12.0 lists `fre` for a file whose track reads
/// `fra`). `und` stands for the tracks that name none.
public struct MediaLanguageCodes: Sendable, Equatable {
    public var audio: [String]
    public var subtitles: [String]

    public init(audio: [String] = [], subtitles: [String] = []) {
        self.audio = audio
        self.subtitles = subtitles
    }
}
