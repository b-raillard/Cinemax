import CinemaxKit
import Foundation
import JellyfinAPI

/// The filters of « Trier et filtrer » that depend on the server or on what
/// the library holds. Pure.
enum LibraryFilterChoices {
    /// The community ratings offered as a floor.
    static let ratings = [6, 7, 8]

    /// Films on every server; a series — and a library whose kinds are not
    /// known — only where the server looks at the episodes' width: before, a
    /// series never matched. An unknown version is an old one.
    nonisolated static func offers4K(itemType: BaseItemKind?, version: ServerVersion?) -> Bool {
        itemType == .movie || version?.supports(.seriesResolutionFilter) == true
    }

    /// One language of the library: one chip, whatever the codes its files
    /// wrote (`fre`, `fra`, `fr-FR`).
    struct Language: Equatable, Identifiable {
        /// `LanguageKey`'s, or `unspecified`.
        let id: String
        let name: String
        /// The server's own codes, to send back.
        let codes: [String]
    }

    /// The key of the tracks that name no language (`und`, `mul`, `zxx`).
    static let unspecified = ""

    /// By name in `locale`; the tracks without a language come last. Empty when
    /// no track names one: there would be nothing to choose between.
    nonisolated static func languages(codes: [String], locale: Locale, unspecifiedName: String) -> [Language] {
        let byKey = Dictionary(grouping: codes) { LanguageKey.of($0) ?? unspecified }
        let named = byKey.filter { $0.key != unspecified }.map { key, codes in
            Language(id: key, name: name(of: key, locale: locale), codes: codes.sorted())
        }.sorted { $0.name.compare($1.name, options: .caseInsensitive, locale: locale) == .orderedAscending }
        guard !named.isEmpty else { return [] }
        guard let unnamed = byKey[unspecified] else { return named }
        return named + [Language(id: unspecified, name: unspecifiedName, codes: unnamed.sorted())]
    }

    /// « Français »: a chip starts with a capital. A code nobody can name is
    /// shown as it is.
    private nonisolated static func name(of key: String, locale: Locale) -> String {
        guard let name = locale.localizedString(forLanguageCode: key), !name.isEmpty, name != key else {
            return key.uppercased()
        }
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }
}
