import Foundation
import JellyfinAPI

enum SeasonalThemePolicy {
    /// The season on screen — choice × date; the tier enters BEFORE, through
    /// `effectiveSetting` (`SeasonalThemeController.reevaluate` composes the
    /// two). A non-empty `forcedID` naming a catalogue season wins over
    /// everything, the choice and the tier included (the Debug page's recette
    /// tool); otherwise `.off` means none, a forced choice (Halloween) its
    /// season at any date, and `.automatic` the season whose window contains
    /// `date`.
    static func activeTheme(
        on date: Date, calendar: Calendar, setting: SeasonalSetting,
        forcedID: String, catalogue: [SeasonalTheme]
    ) -> SeasonalTheme? {
        if !forcedID.isEmpty, let forced = catalogue.first(where: { $0.id == forcedID }) {
            return forced
        }
        switch setting {
        case .off:
            return nil
        case .automatic:
            return catalogue.first { $0.window.contains(date, calendar: calendar) }
        case let forced:
            return catalogue.first { $0.id == forced.forcedSeasonID }
        }
    }

    /// What the choice amounts to for this tier — what Réglages shows as
    /// selected. A forced season the tier refuses (a Pro user back to free:
    /// refund, end of family sharing) reads as `.automatic`: the stored value
    /// is KEPT (a transient « free » reading at launch must not wipe a Pro's
    /// choice, and the Pro coming back brings it back without a tap), and
    /// nothing is taken away in season — Automatique shows that season too.
    static func effectiveSetting(_ setting: SeasonalSetting, allowsForced: Bool) -> SeasonalSetting {
        setting.forcedSeasonID != nil && !allowsForced ? .automatic : setting
    }
}

enum AmbiancePolicy {
    /// The opening burst: full density, because people start a film within
    /// 20–30 s of opening the app and the player shows none of this.
    static let introDuration: TimeInterval = 30

    /// 1 during the opening, then about a third; halved on Apple TV, where a
    /// pumpkin crossing the focused card gets in the way of the remote.
    static func density(elapsed: TimeInterval, isTV: Bool) -> Double {
        (elapsed < introDuration ? 1 : 0.35) * (isTV ? 0.5 : 1)
    }

    /// How many of a plane's `dense` bats fly at that density — never none.
    static func batCount(dense: Int, elapsed: TimeInterval, isTV: Bool) -> Int {
        max(1, Int((Double(dense) * density(elapsed: elapsed, isTV: isTV)).rounded()))
    }

    /// Nothing moves when the user turned ambiance off, or when the app's
    /// motion effects / the system's Reduce Motion say no (`motionEnabled` is
    /// the combined `\.motionEffectsEnabled`). Off means ABSENT, not frozen.
    static func effects(theme: SeasonalTheme?, ambianceEnabled: Bool, motionEnabled: Bool) -> Set<AmbianceEffect> {
        guard let theme, ambianceEnabled, motionEnabled else { return [] }
        return theme.ambiance
    }
}

enum SeasonalOffer {
    /// What accepting `theme` on `date` changes on screen: nothing yet, until
    /// the returned day — `nil` in season, where the app turns over at once.
    /// After the season it is the next one's start.
    static func startsLater(_ theme: SeasonalTheme, on date: Date, calendar: Calendar) -> MonthDay? {
        theme.window.contains(date, calendar: calendar) ? nil : theme.window.start
    }
}

enum SeasonRowMatcher {
    /// Case and accents folded — « Épouvante » = « epouvante », « Noël » = « noel ».
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The server's spelling of the first candidate it carries, or `nil`.
    static func match(candidates: [String], in serverGenres: [String]) -> String? {
        for candidate in candidates {
            let key = fold(candidate)
            if let hit = serverGenres.first(where: { fold($0) == key }) { return hit }
        }
        return nil
    }
}

extension SeasonRowFilter {
    /// Whether one of the keyword's hits belongs in the row — see the type.
    func keeps(name: String?, originalTitle: String?, genres: [String], tags: [String]) -> Bool {
        let fold = SeasonRowMatcher.fold
        let key = fold(keyword)
        let foldedTags = tags.map(fold)
        guard foldedTags.contains(key) else { return false }
        let foldedGenres = Set(genres.map(fold))
        guard foldedGenres.isDisjoint(with: excludedGenres.map(fold)) else { return false }
        if !foldedGenres.isDisjoint(with: signGenres.map(fold)) { return true }
        let fragments = signTagFragments.map(fold)
        if foldedTags.contains(where: { tag in tag != key && fragments.contains { tag.contains($0) } }) {
            return true
        }
        let words = titleWords.map(fold)
        return [name, originalTitle].compactMap { $0.map(fold) }
            .contains { title in words.contains { title.contains($0) } }
    }

    /// The hits kept, in the server's order (newest first).
    func kept(_ items: [BaseItemDto]) -> [BaseItemDto] {
        items.filter {
            keeps(name: $0.name, originalTitle: $0.originalTitle, genres: $0.genres ?? [], tags: $0.tags ?? [])
        }
    }
}

enum SeasonRowMix {
    /// Keyword hits first (the season's own titles), then the genre's newest,
    /// deduplicated; films and series then alternate so neither kind crowds
    /// the other out of the row.
    static func merge(tagged: [BaseItemDto], genre: [BaseItemDto], limit: Int) -> [BaseItemDto] {
        var seen = Set<String>()
        let pool = (tagged + genre).filter { item in
            guard let id = item.id else { return true }
            return seen.insert(id).inserted
        }
        var series = pool.filter { $0.type == .series }[...]
        var others = pool.filter { $0.type != .series }[...]
        var mixed: [BaseItemDto] = []
        while mixed.count < limit, !(series.isEmpty && others.isEmpty) {
            if let item = others.popFirst() { mixed.append(item) }
            if mixed.count < limit, let item = series.popFirst() { mixed.append(item) }
        }
        return mixed
    }
}
