import CinemaxKit
import Foundation
import JellyfinAPI

/// What « Films », « Séries » or a library tab last showed on its hero page,
/// shown again only when nobody answers (`MediaLibraryViewModel`). Kept beside
/// Home's, under its rules: `HomeSnapshotStore`. The grid and the filters are
/// not in it.
struct LibrarySnapshot: DiskSnapshot, Equatable {
    static let currentVersion = 1

    var version = Self.currentVersion
    var heroItem: BaseItemDto?
    var totalCount = 0
    var genres: [String] = []
    var itemsByGenre: [String: [BaseItemDto]] = [:]
    var collections: [BaseItemDto] = []

    /// Which library, in the file's name.
    static func page(itemType: BaseItemKind?, parentId: String?) -> String {
        "library-\(itemType?.rawValue ?? "all")-\(parentId ?? "all")"
    }
}
