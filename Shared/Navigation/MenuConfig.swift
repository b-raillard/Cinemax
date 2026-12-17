import SwiftUI
import OSLog
import CinemaxKit
import JellyfinAPI

private let menuLog = Logger(subsystem: "com.cinemax", category: "Menu")

// MARK: - LibraryView snapshot

/// Snapshot of one Jellyfin user library/view, persisted as JSON in
/// `UserDefaults` so the menu can re-render offline before a fresh
/// `getUserViews()` lands.
struct LibraryView: Codable, Equatable, Hashable {
    let id: String
    let name: String
    /// Raw `collectionType` from Jellyfin ("movies" | "tvshows" | "mixed" |
    /// "homevideos" | "music" | "books" | "photos" | …). `nil` for some
    /// special folders. Only video kinds are exposed in the menu picker.
    let collectionType: String?

    /// Non-video collection types that should be excluded — music, books,
    /// photos, and Jellyfin's special "Collections" (BoxSets) folder which
    /// only contains BoxSet entries (not playable as a flat grid). Anything
    /// else (`movies`, `tvshows`, `homevideos`, **and `nil`**) is treated as
    /// potentially video-bearing and surfaced in the picker. `nil` covers
    /// libraries created with type "Mixed Content" or "Other" — common for
    /// home setups that mix movies/series/recordings in one folder.
    // `boxsets` and `playlists` are intentionally NOT excluded: they carry
    // video content and are surfaced as folder-browse tabs (Collections /
    // Playlists) via `libraryTab(for:)` → `.libraryFolders`.
    static let nonVideoCollectionTypes: Set<String> = [
        "music", "musicvideos", "books", "photos",
        "livetv", "folders", "trailers"
    ]

    var isVideoLibrary: Bool {
        guard let collectionType else { return true }
        return !Self.nonVideoCollectionTypes.contains(collectionType)
    }
}

// MARK: - MenuEntry

/// One entry in the customizable menu. `id` doubles as identity, persistence
/// key, and as the lookup key from `ResolvedTab.destination` back to user
/// intent.
struct MenuEntry: Codable, Identifiable, Equatable, Hashable {
    let id: String
    var enabled: Bool

    static let homeID = "home"
    static let searchID = "search"
    static let settingsID = "settings"
    static let moviesID = "movies"
    static let seriesID = "series"
    /// « TV » (Live TV). A built-in entry ensured DISABLED in both lists
    /// (`MenuTabPolicy.ensureLiveTvEntry`), hidden for a capped profile, or
    /// while off and the account has no Live TV (switched on, it is a request
    /// and stays — `MenuTabPolicy.hiddenEntryIDs`); the server's own `livetv` view is never a library tab
    /// (`LibraryView.nonVideoCollectionTypes`) — this entry is the way in.
    static let liveTvID = "livetv"
    /// « Bibliothèque » (the library hub). A built-in entry of the content-type
    /// list only, ensured there (`MenuTabPolicy.ensureLibraryHubEntry`): shown
    /// while the hub is on, in place of Films and Séries, hidden (and disabled)
    /// while it is off. Not `libraryID` — that name builds `lib:` ids.
    static let libraryHubID = "library"

    /// Always present in custom mode. Toggle attempts are silently ignored.
    /// Only Settings is strictly mandatory — without it the user couldn't
    /// reach this configuration screen again. Home and Search are
    /// non-mandatory but default to enabled.
    static let mandatoryIDs: Set<String> = [settingsID]

    static let libraryIDPrefix = "lib:"
    static func libraryID(viewId: String) -> String { libraryIDPrefix + viewId }

    var isMandatory: Bool { Self.mandatoryIDs.contains(id) }
    var libraryViewID: String? {
        id.hasPrefix(Self.libraryIDPrefix)
            ? String(id.dropFirst(Self.libraryIDPrefix.count))
            : nil
    }
}

// MARK: - MenuProfile

/// The whole menu configuration for ONE account (`<serverId>|<userId>`, or a
/// bare `ServerEntry.id` for a profile saved before multi-account).
///
/// Menu state is per-server at least because library ids are: surfacing server
/// A's libraries as tabs means nothing on server B. Everything else (mode,
/// custom kind, content-type entry order, the library hub and its open
/// rubrique) rides along so each account keeps a complete, independent menu —
/// see `MenuConfigStore.activate(accountKey:serverId:knownProfileIds:)`. A
/// never-seen account is seeded once from its server's profile;
/// `mergeLibraryEntries` drops the libraries the signed-in account can't see.
///
/// Decoded by hand (`init(from:)`, extension below): a profile saved before the
/// hub carries neither `libraryHub` nor `libraryHubRubrique` (nor, before lot 5,
/// `liveTvInBar`) and must read as « hub off, no rubrique, « TV » not asked
/// for » — `menu.profiles` is ONE blob for every account, so a field that
/// failed to decode would lose every menu at once.
struct MenuProfile: Codable, Equatable {
    var mode: MenuConfigStore.Mode
    var customKind: MenuConfigStore.CustomKind
    var contentTypeEntries: [MenuEntry]
    var libraryEntries: [MenuEntry]
    var availableViews: [LibraryView]
    /// The « Bibliothèque » hub tab replaces Films and Séries (default and
    /// content-type modes; ignored in library mode).
    var libraryHub = false
    /// The hub's rubrique last opened; `nil` = never opened.
    var libraryHubRubrique: LibraryRubrique?
    /// « TV » asked for in the DEFAULT bar of a 5-slot device (iPhone, iPad):
    /// set by the « Quoi de neuf » offer or Réglages → Menu principal, undone by
    /// « Retirer du menu ». Shown with the hub on, whatever the availability,
    /// never for a capped profile (`MenuTabPolicy.defaultIDs`); ignored on
    /// Apple TV, whose default bar gains « TV » by itself.
    var liveTvInBar = false

    /// What a newly added server starts from. Deliberately NOT inherited from
    /// the server the user is currently on: library entries can't transfer, and
    /// a half-inherited menu is harder to explain than a clean default.
    static let factoryDefault = Self(
        mode: .default,
        customKind: .contentType,
        contentTypeEntries: MenuConfigStore.defaultContentTypeEntries,
        libraryEntries: [],
        availableViews: []
    )
}

extension MenuProfile {
    /// In an extension so the memberwise init survives. The two hub keys and
    /// `liveTvInBar` are optional; an unknown rubrique (written by a later build) reads as `nil`
    /// rather than failing the whole profile dictionary.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(MenuConfigStore.Mode.self, forKey: .mode)
        customKind = try container.decode(MenuConfigStore.CustomKind.self, forKey: .customKind)
        contentTypeEntries = try container.decode([MenuEntry].self, forKey: .contentTypeEntries)
        libraryEntries = try container.decode([MenuEntry].self, forKey: .libraryEntries)
        availableViews = try container.decode([LibraryView].self, forKey: .availableViews)
        libraryHub = try container.decodeIfPresent(Bool.self, forKey: .libraryHub) ?? false
        // `try?` flattens: absent, or not a known rubrique → nil.
        libraryHubRubrique = try? container.decodeIfPresent(LibraryRubrique.self, forKey: .libraryHubRubrique)
        liveTvInBar = try container.decodeIfPresent(Bool.self, forKey: .liveTvInBar) ?? false
    }
}

// MARK: - ResolvedTab

/// What `MainTabView` actually renders. Built from the user's `MenuConfigStore`
/// state and (in library mode) the cached `availableViews` list.
struct ResolvedTab: Identifiable, Hashable {
    enum Destination: Hashable {
        case home
        case search
        case settings
        case mediaLibrary(BaseItemKind)
        case libraryView(id: String, name: String, kind: BaseItemKind?)
        /// A folder-of-folders library (Collections / Playlists). Items inside
        /// are themselves folders, so this routes to `LibraryFolderBrowseScreen`
        /// which lists the folders and drills into each one's contents — unlike
        /// `libraryView`, whose cards open item detail directly.
        case libraryFolders(id: String, name: String, isPlaylist: Bool)
        /// « TV » — the Live TV page.
        case liveTv
        /// « Bibliothèque » — the library hub (Films, Séries, Collections,
        /// Playlists in one tab).
        case libraryHub
    }

    let id: String
    let icon: String
    /// Localization key — preferred when set (`tab.home` etc.).
    let titleKey: String?
    /// Literal title — used for user-named library tabs.
    let title: String?
    let destination: Destination

    @MainActor
    func displayTitle(_ loc: LocalizationManager) -> String {
        if let titleKey { return loc.localized(titleKey) }
        return title ?? ""
    }
}

// MARK: - MenuTabPolicy

/// Live TV's three inputs to the menu, as the store holds them
/// (`liveTvAvailable`, `liveTvCapped`, `liveTvCanManage`) — one value so a
/// decision taking all three keeps a short signature, every field required.
struct LiveTvMenuInputs: Equatable, Sendable {
    let available: Bool
    let capped: Bool
    let canManage: Bool
}

/// Pure decisions about the bar's size and the « TV » tab. Every input is
/// passed in; `MenuConfigStore` applies them.
enum MenuTabPolicy {
    /// 6 on Apple TV, 5 on iPhone AND iPad (owner's ruling 30/11/2026,
    /// « Apple TV seulement pour l'instant »): the iPad bar stays as it was
    /// before Live TV — « TV » never joins it by itself and is reached through
    /// the custom menu, like on iPhone. A pure function of the platform so both
    /// values stay testable from either test bundle; never the size class.
    nonisolated static func capacity(isTV: Bool) -> Int {
        isTV ? 6 : 5
    }

    /// The cap every entry OTHER than « TV » keeps on every device: 5, as
    /// before Live TV (owner's ruling on review I1, 29/11). The 6th slot of the
    /// Apple TV bar exists for « TV » alone — automatic library fills, a newly
    /// added library and a manual toggle stay within five.
    nonisolated static func otherEntriesCap(capacity: Int) -> Int {
        min(capacity, 5)
    }

    /// Whether the bar has a slot for « TV » alone — Apple TV's 6th (R6).
    /// There « TV » joins the default bar by itself while available; on a
    /// 5-slot bar (iPhone, iPad) only on request, in the slot the hub frees.
    nonisolated static func hasLiveTvSlot(capacity: Int) -> Bool {
        capacity > otherEntriesCap(capacity: capacity)
    }

    /// How many entries may be enabled once `id` is switched on — enabling it
    /// fits while `enabledCount + 1 <= enableLimit`. « TV » may take the bar's
    /// whole `capacity`; any other entry `otherEntriesCap`, plus the slot of a
    /// SHOWN « TV » (enabled and not capped — an enabled « TV » is asked for
    /// and stays without Live TV, spec § 9), never past `capacity`. With « TV »
    /// off this is exactly the pre-Live-TV cap of 5. Also the number the
    /// « Maximum %d » toast prints.
    nonisolated static func enableLimit(
        for id: String, in entries: [MenuEntry], liveTvCapped: Bool, capacity: Int
    ) -> Int {
        guard id != MenuEntry.liveTvID else { return capacity }
        let tvShown = !liveTvCapped && entries.contains { $0.id == MenuEntry.liveTvID && $0.enabled }
        return min(capacity, otherEntriesCap(capacity: capacity) + (tvShown ? 1 : 0))
    }

    /// Whether Réglages → Menu principal (and « Quoi de neuf ») propose
    /// « Afficher l'onglet TV » for the DEFAULT bar: only on a 5-slot bar (Apple
    /// TV's default gains « TV » by itself), only with the hub on (it frees the
    /// slot), never to a capped profile (R4); then while the server has Live
    /// TV, while « TV » is already asked for (to take it back out), or to a
    /// manager who can set Live TV up (owner, 01/12: without Live TV on the
    /// server, proposed to administrators only). `canManage` is
    /// `LiveTvSettingsVisibility.canManage`.
    nonisolated static func offersLiveTvInBar(
        capacity: Int, mode: MenuConfigStore.Mode, libraryHub: Bool, inBar: Bool, liveTv: LiveTvMenuInputs
    ) -> Bool {
        !hasLiveTvSlot(capacity: capacity) && mode == .default && libraryHub && !liveTv.capped
            && (liveTv.available || inBar || liveTv.canManage)
    }

    /// Whether the app runs on Apple TV (the platform, fixed at compile time).
    nonisolated static var isTV: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    /// Default mode: the canonical five — or, with the library hub, Accueil,
    /// Bibliothèque, Recherche, Réglages — plus « TV » after « Séries » (after
    /// « Bibliothèque » with the hub):
    /// - on a 6-slot bar (Apple TV) while available, by itself — a request
    ///   changes nothing there (spec § 9: no Live TV on the server, no tab);
    /// - on a 5-slot bar (iPhone, iPad) only when ASKED for (`liveTvRequested`,
    ///   the profile's `liveTvInBar`) with the hub on and the profile not
    ///   capped — then whatever the availability: a requested « TV » stays and
    ///   shows its empty state without Live TV.
    /// Only ever into a free slot: never past `capacity`. The slot the hub
    /// frees never lets « TV » in by itself.
    nonisolated static func defaultIDs(
        liveTvAvailable: Bool, capacity: Int, libraryHub: Bool = false,
        liveTvRequested: Bool = false, liveTvCapped: Bool
    ) -> [String] {
        var ids = libraryHub
            ? [MenuEntry.homeID, MenuEntry.libraryHubID, MenuEntry.searchID, MenuEntry.settingsID]
            : [MenuEntry.homeID, MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.searchID, MenuEntry.settingsID]
        let wanted = hasLiveTvSlot(capacity: capacity)
            ? liveTvAvailable
            : libraryHub && liveTvRequested && !liveTvCapped
        if wanted, ids.count < capacity,
           let after = ids.firstIndex(of: libraryHub ? MenuEntry.libraryHubID : MenuEntry.seriesID) {
            ids.insert(MenuEntry.liveTvID, at: after + 1)
        }
        return ids
    }

    /// Places the `library` entry where the first of Films / Séries is (else
    /// before Search, else before Settings, else last), enabled if either of
    /// them is — the hub switched on (spec § 5). An existing `library` entry is
    /// moved there, never duplicated, and its flag re-derived. Films and Séries
    /// themselves are untouched (hidden while the hub is on). An empty list
    /// stays empty.
    nonisolated static func placeLibraryHubEntry(_ entries: [MenuEntry]) -> [MenuEntry] {
        guard !entries.isEmpty else { return entries }
        let merged: Set<String> = [MenuEntry.moviesID, MenuEntry.seriesID]
        var result = entries.filter { $0.id != MenuEntry.libraryHubID }
        let enabled = result.contains { merged.contains($0.id) && $0.enabled }
        let index = result.firstIndex { merged.contains($0.id) }
            ?? result.firstIndex { $0.id == MenuEntry.searchID }
            ?? result.firstIndex { $0.id == MenuEntry.settingsID }
            ?? result.endIndex
        result.insert(MenuEntry(id: MenuEntry.libraryHubID, enabled: enabled), at: index)
        return result
    }

    /// Adds the `library` entry when missing — placed by `placeLibraryHubEntry`,
    /// and DISABLED while the hub is off: a build without the hub counts an
    /// unknown enabled id in its load-time cap and would switch a real tab off.
    /// A present entry is left where and as it is. Content-type list only.
    nonisolated static func ensureLibraryHubEntry(_ entries: [MenuEntry], hubOn: Bool) -> [MenuEntry] {
        guard !entries.contains(where: { $0.id == MenuEntry.libraryHubID }) else { return entries }
        let placed = placeLibraryHubEntry(entries)
        guard !hubOn else { return placed }
        return placed.map { $0.id == MenuEntry.libraryHubID ? MenuEntry(id: $0.id, enabled: false) : $0 }
    }

    /// The ids among `entries` the user cannot see in this list: Films and
    /// Séries while the hub is on, `library` while it is off (content-type list
    /// only — the hub never applies to a library list), and « TV » when the
    /// profile is capped (R4, whatever its flag) or when it is OFF while Live
    /// TV is unavailable and the account cannot set it up — an enabled « TV »
    /// is a request and stays, editor row included (spec § 9), and a manager
    /// (`liveTvCanManage`, owner 01/12: without Live TV on the server « TV » is
    /// proposed to administrators only) keeps the row to switch it on. So
    /// after « Retirer du menu » on a server without Live TV a non-manager is
    /// offered it again only once the server has it. Every count, cap, move
    /// and resolution of a custom list skips them.
    nonisolated static func hiddenEntryIDs(
        in entries: [MenuEntry], kind: MenuConfigStore.CustomKind, libraryHub: Bool, liveTvAvailable: Bool,
        liveTvCapped: Bool, liveTvCanManage: Bool = false
    ) -> Set<String> {
        let tvEnabled = entries.contains { $0.id == MenuEntry.liveTvID && $0.enabled }
        let tvHidden = liveTvCapped || (!liveTvAvailable && !tvEnabled && !liveTvCanManage)
        var hidden: Set<String> = tvHidden ? [MenuEntry.liveTvID] : []
        if kind == .contentType {
            hidden.formUnion(libraryHub ? [MenuEntry.moviesID, MenuEntry.seriesID] : [MenuEntry.libraryHubID])
        }
        return hidden.intersection(entries.map(\.id))
    }

    /// Enabled entries counted against the cap; a hidden entry counts for nothing.
    nonisolated static func enabledCount(_ entries: [MenuEntry], hidden: Set<String>) -> Int {
        entries.filter { $0.enabled && !hidden.contains($0.id) }.count
    }

    /// Moves within the VISIBLE list (`fromOffsets` / `toOffset` are its
    /// positions); each hidden entry rides in front of the visible entry that
    /// followed it (trailing hidden entries stay last).
    nonisolated static func moveVisible(
        _ entries: [MenuEntry], hidden: Set<String>, fromOffsets: IndexSet, toOffset: Int
    ) -> [MenuEntry] {
        var riders: [String: [MenuEntry]] = [:]
        var pending: [MenuEntry] = []
        var visible: [MenuEntry] = []
        for entry in entries {
            if hidden.contains(entry.id) {
                pending.append(entry)
            } else {
                riders[entry.id] = pending
                pending = []
                visible.append(entry)
            }
        }
        visible.move(fromOffsets: fromOffsets, toOffset: toOffset)
        return visible.flatMap { (riders[$0.id] ?? []) + [$0] } + pending
    }

    /// Swaps `id` with its VISIBLE neighbour at `delta` (-1 = up, +1 = down);
    /// hidden entries are stepped over and keep their indices. `nil` when
    /// nothing moves (hidden or unknown `id`, no neighbour there).
    nonisolated static func swapVisible(
        _ entries: [MenuEntry], hidden: Set<String>, id: String, delta: Int
    ) -> [MenuEntry]? {
        let shown = entries.filter { !hidden.contains($0.id) }
        guard let index = shown.firstIndex(where: { $0.id == id }) else { return nil }
        let target = index + delta
        guard shown.indices.contains(target),
              let from = entries.firstIndex(where: { $0.id == id }),
              let to = entries.firstIndex(where: { $0.id == shown[target].id }) else { return nil }
        var copy = entries
        copy.swapAt(from, to)
        return copy
    }

    /// Adds `livetv` DISABLED before Search (else before Settings, else last)
    /// when missing — on every device: a custom menu is the user's own
    /// arrangement, « TV » joins only the DEFAULT bar by itself (R2). An empty
    /// list is a library list never populated yet and stays empty, so
    /// `ensureLibraryEntriesPopulated` still sees it as such.
    nonisolated static func ensureLiveTvEntry(_ entries: [MenuEntry]) -> [MenuEntry] {
        guard !entries.isEmpty, !entries.contains(where: { $0.id == MenuEntry.liveTvID }) else { return entries }
        var result = entries
        let index = result.firstIndex { $0.id == MenuEntry.searchID }
            ?? result.firstIndex { $0.id == MenuEntry.settingsID }
            ?? result.endIndex
        result.insert(MenuEntry(id: MenuEntry.liveTvID, enabled: false), at: index)
        return result
    }

    enum DeepLinkTabOutcome: Equatable {
        case select(String)
        case searchUnavailable
        case ignore
    }

    /// What a tab request (`AppState.pendingDeepLinkTabId`) does with the
    /// bar as it is: the tab selected when listed; a missing Search — only a
    /// Siri / Shortcuts search asks for it — is `.searchUnavailable` (the
    /// caller drops the query and says so, recette 16/12 IPH2-3: kept armed,
    /// it ran at the next opening of the tab); any other missing tab ignored.
    nonisolated static func deepLinkTab(_ requested: String, in tabIDs: [String]) -> DeepLinkTabOutcome {
        if tabIDs.contains(requested) { return .select(requested) }
        return requested == MenuEntry.searchID ? .searchUnavailable : .ignore
    }

    /// The tab to show when the selected one left the bar (« TV » is the first
    /// tab that can vanish while selected): Home, else the first tab;
    /// unchanged when still listed (or when there is nothing to pick from).
    nonisolated static func selection(after selected: String, in tabIDs: [String]) -> String {
        guard !tabIDs.contains(selected), let first = tabIDs.first else { return selected }
        return tabIDs.contains(MenuEntry.homeID) ? MenuEntry.homeID : first
    }

    /// Whether a change of the tvOS bar's tabs moves the index of the tab
    /// that is selected once the change is applied (`selection(after:in:)`
    /// — a removed selection falls back to Accueil / the first tab). UIKit
    /// reuses the bar's hosting controllers by POSITION, so a moved selected
    /// index leaves the pill on the controller that was shown and focus dead
    /// (probe logs, 12/12): `MainTabView` rebuilds the bar exactly then, and
    /// keeps it otherwise (« TV » appended after launch must not reload
    /// Accueil). The cold-launch seed (`old` empty) is no move: nothing was
    /// shown yet.
    nonisolated static func selectedIndexMoved(old: [String], new: [String], selected: String) -> Bool {
        guard !old.isEmpty else { return false }
        let target = selection(after: selected, in: new)
        guard let newIndex = new.firstIndex(of: target) else { return false }
        return old.firstIndex(of: target) != newIndex
    }
}

// MARK: - MenuConfigStore

/// Owns the user's customizable menu configuration and resolves it into the
/// list of tabs `MainTabView` should render. Backed by `UserDefaults` so it
/// survives launches and works offline.
@MainActor @Observable
final class MenuConfigStore {

    enum Mode: String, Codable, CaseIterable, Identifiable {
        case `default`, custom
        var id: String { rawValue }
    }

    enum CustomKind: String, Codable, CaseIterable, Identifiable {
        case contentType, library
        var id: String { rawValue }
    }

    /// Hard cap on the number of enabled entries — the bar's capacity,
    /// `MenuTabPolicy.capacity(isTV:)`: 5 on iPhone and iPad, 6 on Apple TV
    /// (platform, never size class). On iPhone it matches the native tab
    /// bar in compact width — beyond 5, `TabView` instantiates a
    /// `UIMoreNavigationController` to host an overflow page, and any tab
    /// list mutation crossing the threshold tears it down and dumps the
    /// user back to the first tab (an UIKit lifecycle quirk we can't
    /// override from SwiftUI). Refusing the toggle past it keeps `TabView`
    /// inside its happy-path and avoids that whole class of bug. A hidden
    /// « TV » entry counts for nothing (`MenuTabPolicy.enabledCount`). Every
    /// entry other than « TV » keeps the cap of 5 (`MenuTabPolicy
    /// .otherEntriesCap` / `.enableLimit`): the 6th slot is « TV »'s alone.
    let capacity: Int

    /// The limit a refused toggle of `id` hit — the number the « Maximum %d »
    /// toast prints (`MenuTabPolicy.enableLimit`).
    func enableLimit(for id: String) -> Int {
        let entries = customKind == .contentType ? contentTypeEntries : libraryEntries
        return MenuTabPolicy.enableLimit(for: id, in: entries, liveTvCapped: liveTvCapped, capacity: capacity)
    }

    /// Whether the active account has Live TV (`LiveTvStore.isAvailable`,
    /// mirrored by the root through `setLiveTvAvailable`). Not persisted and
    /// never written into an entry: a server that loses Live TV gets the same
    /// menu back when it returns.
    private(set) var liveTvAvailable = false

    /// Whether the active profile is age-capped (`LiveTvStore.status ==
    /// .capped`, R4), mirrored by the root through `setLiveTvCapped`
    /// (`LiveTvMenuLink.connect`). An input like `liveTvAvailable`: never
    /// persisted, never written into an entry — a capped profile never sees
    /// « TV », even one it asked for, and gets its request back once uncapped.
    private(set) var liveTvCapped = false

    /// Whether the signed-in account can set Live TV up
    /// (`LiveTvSettingsVisibility.canManage`: administrator AND Live TV
    /// management), fed by the root through `setLiveTvCanManage`
    /// (`LiveTvMenuLink.syncCanManage`). An input: never persisted. Keeps the
    /// custom editor's « TV » row for a manager on a server without Live TV
    /// (`MenuTabPolicy.hiddenEntryIDs`); the default bar's row reads it too.
    private(set) var liveTvCanManage = false

    /// « TV » asked for in the DEFAULT bar (`MenuProfile.liveTvInBar`, per
    /// account; 5-slot bars with the hub only — `MenuTabPolicy.defaultIDs`).
    /// Only `setLiveTvInBar(_:)`, `removeLiveTvFromMenu()` and `reset()` write it.
    private(set) var liveTvInBar = false

    /// Whether the user has asked for « TV » in the arrangement in use: the
    /// default bar's `liveTvInBar`, or the active custom list's `livetv` entry
    /// switched on. What « Retirer du menu » undoes (`removeLiveTvFromMenu`).
    var liveTvRequested: Bool {
        switch mode {
        case .default: return liveTvInBar
        case .custom:
            let entries = customKind == .contentType ? contentTypeEntries : libraryEntries
            return entries.contains { $0.id == MenuEntry.liveTvID && $0.enabled }
        }
    }

    // Stored properties — no `didSet` on purpose. Mixing `@Observable` macro
    // with `didSet` can cause subtle propagation issues: the macro instruments
    // the setter via `withMutation { ... }`, but a `didSet` body running
    // afterwards may race with the SwiftUI dependency-tracking commit phase
    // (especially on collections of `Codable` value types). All persistence
    // is performed explicitly inside the mutator methods below — single
    // responsibility, deterministic ordering, no hidden side effects.
    var mode: Mode
    var customKind: CustomKind
    var contentTypeEntries: [MenuEntry]
    var libraryEntries: [MenuEntry]
    /// Cache of last-fetched video libraries. Persisted so library mode still
    /// renders on an offline launch without a network call.
    var availableViews: [LibraryView]
    /// The « Bibliothèque » hub tab is on (`MenuProfile.libraryHub`, per
    /// account). Only `setLibraryHub(_:)` writes it.
    private(set) var libraryHub: Bool
    /// The hub's rubrique last opened (`MenuProfile.libraryHubRubrique`).
    /// Only `setLibraryHubRubrique(_:)` writes it; it is no input of the bar.
    private(set) var libraryHubRubrique: LibraryRubrique?

    /// Whether the hub setting means anything for the current arrangement:
    /// everywhere but `.custom + .library`, where every library is already its
    /// own tab (spec § 5).
    var libraryHubApplies: Bool {
        !(mode == .custom && customKind == .library)
    }

    /// Memoized final tab list for `MainTabView` — the resolution of `mode` /
    /// `customKind` / entry arrays / `availableViews`. Recomputed by
    /// `recomputeResolvedTabs()` at the end of every mutator that changes an
    /// input (see that method); consumers read this stored value so Observation
    /// re-renders them exactly when the resolved tabs change. `private(set)` so
    /// only the store's mutators can publish a new value.
    ///
    /// No truncation/cap — SwiftUI's `TabView` on iPhone in compact width
    /// natively creates an overflow ("More") tab when the count exceeds 5,
    /// rendered with the iOS 26 liquid-glass treatment. We don't replace that
    /// behaviour with a custom synthetic tab.
    private(set) var resolvedTabs: [ResolvedTab] = []

    /// Id of the server whose `MenuProfile` is currently loaded into the five
    /// properties above (`ServerEntry.id`). `nil` until the first `activate`.
    private(set) var activeProfileId: String?

    var isLoadingViews: Bool = false
    /// Last `refreshAvailableViews()` failure, kept as the raw `Error` so the
    /// store stays UI-agnostic. **Never render this directly** (RULE: never
    /// surface a raw error description) — the two render sites map it through
    /// `LocalizationManager.userFacingMessage(for:)`; the raw value is logged
    /// at the catch site instead.
    var lastFetchError: (any Error)?

    /// Every registered server's menu, keyed by `ServerEntry.id`. The five
    /// observable properties above are a working copy of `profiles[activeProfileId]`,
    /// written back by `persistActiveProfile()` on every mutation.
    private var profiles: [String: MenuProfile]

    /// Where the profiles (and the legacy keys) are read and written —
    /// `.standard` in the app, an isolated suite in tests.
    private let defaults: UserDefaults

    private var apiClient: (any LibraryAPI)?
    private var userId: String?
    /// Monotonic id for refreshAvailableViews — newest call wins (see method).
    private var refreshGeneration = 0

    /// Loads the profile dictionary but NOT any particular profile: which
    /// server is active is `AppState`'s answer, and it isn't known this early
    /// (`restoreSession` reads it from the Keychain inside `AppNavigation`'s
    /// `.task`). `activate(serverId:knownServerIds:)` swaps the real profile in
    /// before `MainTabView` ever renders — nothing displays the menu until
    /// `hasCheckedSession && isAuthenticated`.
    ///
    /// The seed is the legacy global menu when one exists, NOT the factory
    /// default: if the registry never resolves an active server (see
    /// `persistActiveProfile`), this seed is the menu the user keeps looking
    /// at, and showing them the factory default instead would be a visible
    /// regression against the pre-profiles behaviour.
    init(capacity: Int = MenuTabPolicy.capacity(isTV: MenuTabPolicy.isTV), defaults: UserDefaults = .standard) {
        self.capacity = capacity
        self.defaults = defaults
        self.profiles = Self.load([String: MenuProfile].self, forKey: SettingsKey.menuProfiles, from: defaults) ?? [:]
        let seed = Self.legacyProfileSeed(from: defaults) ?? MenuProfile.factoryDefault
        self.mode = seed.mode
        self.customKind = seed.customKind
        self.contentTypeEntries = MenuTabPolicy.ensureLibraryHubEntry(
            MenuTabPolicy.ensureLiveTvEntry(seed.contentTypeEntries), hubOn: seed.libraryHub)
        self.libraryEntries = MenuTabPolicy.ensureLiveTvEntry(seed.libraryEntries)
        self.availableViews = seed.availableViews
        self.libraryHub = seed.libraryHub
        self.libraryHubRubrique = seed.libraryHubRubrique
        self.liveTvInBar = seed.liveTvInBar
        // Seed the memoized tab list from the restored state (all stored
        // properties are initialized by this point).
        recomputeResolvedTabs()
    }

    /// Trims the enabled flags of `entries` so the total enabled count does
    /// not exceed `capacity`. Mandatory entries always stay enabled;
    /// excess non-mandatory entries get their `enabled` flipped to false,
    /// starting from the tail of the list. « TV » is neither counted nor
    /// trimmed, WHATEVER Live TV's availability: the cap applied at a profile
    /// load must never switch off an entry the user had on to make room for
    /// « TV » — and launch timing decides whether availability is known yet.
    /// The bar still never exceeds `capacity` through « TV » (`shownEntries`).
    /// The budget is `MenuTabPolicy.otherEntriesCap` (5): « TV » is the only
    /// entry that may be the 6th. Likewise a `hidden` entry
    /// (`MenuTabPolicy.hiddenEntryIDs` — Films and Séries under the hub, the
    /// `library` entry without it) is neither counted nor trimmed: the user
    /// cannot see it, so it must not cost a tab they can.
    private func applyCap(to entries: [MenuEntry], hidden: Set<String>) -> [MenuEntry] {
        let mandatoryEnabled = entries.filter { $0.isMandatory && $0.enabled }.count
        let nonMandatoryBudget = max(0, MenuTabPolicy.otherEntriesCap(capacity: capacity) - mandatoryEnabled)
        var nonMandatoryUsed = 0
        return entries.map { entry in
            if !entry.enabled || entry.isMandatory { return entry }
            if entry.id == MenuEntry.liveTvID || hidden.contains(entry.id) { return entry }
            if nonMandatoryUsed < nonMandatoryBudget {
                nonMandatoryUsed += 1
                return entry
            }
            return MenuEntry(id: entry.id, enabled: false)
        }
    }

    // MARK: - Setters with side effects

    /// Use these in UI bindings so persistence and downstream effects fire on
    /// every write. Direct `store.mode = …` on the property still mutates
    /// in-memory state but **won't persist** — callers must go through here.
    func setMode(_ value: Mode) {
        mode = value
        persistActiveProfile()
        recomputeResolvedTabs()
    }

    func setCustomKind(_ value: CustomKind) {
        customKind = value
        if value == .library { ensureLibraryEntriesPopulated() }
        persistActiveProfile()
        recomputeResolvedTabs()
    }

    /// Live TV came or went for the active account (`LiveTvStore`'s
    /// `onAvailabilityChanged`, wired in `AppNavigation.bootstrap()`).
    /// Recomputes the bar; persists nothing and mutates no stored entry.
    func setLiveTvAvailable(_ available: Bool) {
        guard liveTvAvailable != available else { return }
        liveTvAvailable = available
        recomputeResolvedTabs()
    }

    /// The active profile became age-capped or stopped being (`LiveTvStore`'s
    /// `onStatusChanged`: `.capped`, wired by `LiveTvMenuLink.connect` in
    /// `AppNavigation.bootstrap()`). Recomputes the bar; persists nothing and
    /// mutates no stored entry — the request survives the cap.
    func setLiveTvCapped(_ capped: Bool) {
        guard liveTvCapped != capped else { return }
        liveTvCapped = capped
        recomputeResolvedTabs()
    }

    /// The signed-in account became a Live TV manager or stopped being one
    /// (`LiveTvMenuLink.syncCanManage`). Recomputes; persists nothing and
    /// mutates no stored entry.
    func setLiveTvCanManage(_ canManage: Bool) {
        guard liveTvCanManage != canManage else { return }
        liveTvCanManage = canManage
        recomputeResolvedTabs()
    }

    /// Asks for « TV » in the default bar, or takes the request back, for the
    /// active account (« Quoi de neuf », Réglages → Menu principal). Persists.
    func setLiveTvInBar(_ on: Bool) {
        guard liveTvInBar != on else { return }
        liveTvInBar = on
        persistActiveProfile()
        recomputeResolvedTabs()
    }

    /// « Retirer du menu »: undoes exactly what the request did, in the
    /// arrangement in use — the default bar's `liveTvInBar`, else the active
    /// custom list's `livetv` entry switched off (the other list untouched).
    func removeLiveTvFromMenu() {
        switch mode {
        case .default:
            setLiveTvInBar(false)
        case .custom:
            let keyPath: ReferenceWritableKeyPath<MenuConfigStore, [MenuEntry]> =
                customKind == .contentType ? \.contentTypeEntries : \.libraryEntries
            let entries = self[keyPath: keyPath]
            guard entries.contains(where: { $0.id == MenuEntry.liveTvID && $0.enabled }) else { return }
            self[keyPath: keyPath] = entries.map {
                $0.id == MenuEntry.liveTvID ? MenuEntry(id: $0.id, enabled: false) : $0
            }
            persistActiveProfile()
            recomputeResolvedTabs()
        }
    }

    /// What « Quoi de neuf »'s two menu offers read (`WhatsNewMenuOffers`),
    /// live — the pager re-reads it on every render.
    var whatsNewSnapshot: WhatsNewMenuSnapshot {
        let slotFree: Bool
        let slotFreeWithHub: Bool
        let liveTv = LiveTvMenuInputs(available: liveTvAvailable, capped: liveTvCapped, canManage: liveTvCanManage)
        switch mode {
        case .default:
            slotFree = MenuTabPolicy.offersLiveTvInBar(
                capacity: capacity, mode: mode, libraryHub: libraryHub, inBar: liveTvInBar, liveTv: liveTv)
            slotFreeWithHub = !libraryHub && MenuTabPolicy.offersLiveTvInBar(
                capacity: capacity, mode: mode, libraryHub: true, inBar: liveTvInBar, liveTv: liveTv)
        case .custom:
            let entries = customKind == .contentType ? contentTypeEntries : libraryEntries
            slotFree = hasLiveTvRoom(in: entries, kind: customKind, libraryHub: libraryHub)
            // The hub only ever applies to the content-type list.
            slotFreeWithHub = customKind == .contentType && !libraryHub
                && hasLiveTvRoom(in: MenuTabPolicy.placeLibraryHubEntry(entries), kind: .contentType, libraryHub: true)
        }
        return WhatsNewMenuSnapshot(
            isSixSlot: MenuTabPolicy.hasLiveTvSlot(capacity: capacity), mode: mode, customKind: customKind,
            libraryHub: libraryHub, liveTvAvailable: liveTvAvailable, liveTvCapped: liveTvCapped,
            liveTvRequested: liveTvRequested, liveTvSlotFree: slotFree, liveTvSlotFreeWithHub: slotFreeWithHub,
            liveTvCanManage: liveTvCanManage,
            liveTvShown: resolvedTabs.contains { $0.destination == .liveTv })
    }

    /// Whether `entries` hold a « TV » entry that could be switched on within
    /// the cap — the custom list's half of the « TV » offer, read for the
    /// list as it is and for the list the hub would make.
    private func hasLiveTvRoom(in entries: [MenuEntry], kind: CustomKind, libraryHub: Bool) -> Bool {
        let hidden = MenuTabPolicy.hiddenEntryIDs(in: entries, kind: kind, libraryHub: libraryHub,
                                                  liveTvAvailable: liveTvAvailable, liveTvCapped: liveTvCapped,
                                                  liveTvCanManage: liveTvCanManage)
        return entries.contains { $0.id == MenuEntry.liveTvID }
            && MenuTabPolicy.enabledCount(entries, hidden: hidden)
                < MenuTabPolicy.enableLimit(for: MenuEntry.liveTvID, in: entries, liveTvCapped: liveTvCapped,
                                            capacity: capacity)
    }

    /// « Quoi de neuf »'s « Activer » on the « TV » page: the default bar's
    /// request (`setLiveTvInBar(true)`), or « TV » ticked in the active custom
    /// list through `toggle` — its cap check, not a second one. Nothing when
    /// already asked for.
    func acceptLiveTvOffer() {
        switch mode {
        case .default:
            setLiveTvInBar(true)
        case .custom:
            let entries = customKind == .contentType ? contentTypeEntries : libraryEntries
            guard entries.contains(where: { $0.id == MenuEntry.liveTvID && !$0.enabled }) else { return }
            toggle(MenuEntry.liveTvID)
        }
    }

    /// « Quoi de neuf »'s answer to one of its menu offers — the pager's only
    /// way into the menu. « Activer » (`accepted`) switches the offer on: the
    /// hub (`setLibraryHub(true)`) or « TV » (`acceptLiveTvOffer()`). « Non
    /// merci » changes nothing at all: an offer never switches anything on by
    /// itself (owner, 02/12). « Activer et regrouper » (the « TV » page in
    /// `.pendingWithHub`, read from the same pure state the page shows) turns
    /// the hub on THEN « TV », in one call — the bar settles once. It cannot
    /// land half done: `.pendingWithHub` is only read when the list the hub
    /// makes has room for « TV » (`liveTvSlotFreeWithHub`, the same cap check
    /// `toggle` applies) — proved over every arrangement by
    /// `mergeAcceptAlwaysLands`, so there is no rollback branch.
    func answerWhatsNewOffer(_ offer: WhatsNewOffer, accepted: Bool) {
        guard accepted else { return }
        switch offer {
        case .libraryHub: setLibraryHub(true)
        case .liveTvTab:
            guard WhatsNewMenuOffers.state(for: .liveTvTab, menu: whatsNewSnapshot) == .pendingWithHub else {
                acceptLiveTvOffer()
                return
            }
            setLibraryHub(true)
            acceptLiveTvOffer()
        case .seasonalTheme, .deviceLanguage, .appLanguage: break
        }
    }

    /// Switches the « Bibliothèque » hub tab on or off for the active account.
    /// On: the `library` entry is re-placed where the first of Films / Séries
    /// is, enabled if either is (`MenuTabPolicy.placeLibraryHubEntry`). Off:
    /// only the `library` entry is disabled — Films and Séries come back
    /// exactly as they were — and « TV » is switched off when they fill the
    /// bar (`shownEntries` would leave it out: ticked in the editor, absent
    /// from the bar — recette 16/12, IPH2-2). Never touches a library list.
    func setLibraryHub(_ on: Bool) {
        guard on != libraryHub else { return }
        libraryHub = on
        contentTypeEntries = on
            ? MenuTabPolicy.placeLibraryHubEntry(contentTypeEntries)
            : contentTypeEntries.map {
                $0.id == MenuEntry.libraryHubID ? MenuEntry(id: $0.id, enabled: false) : $0
            }
        if !on {
            let hidden = hiddenIDs(in: contentTypeEntries, kind: .contentType)
            let others = contentTypeEntries.filter {
                $0.enabled && $0.id != MenuEntry.liveTvID && !hidden.contains($0.id)
            }
            if !liveTvCapped, others.count >= capacity {
                contentTypeEntries = contentTypeEntries.map {
                    $0.id == MenuEntry.liveTvID ? MenuEntry(id: $0.id, enabled: false) : $0
                }
            }
        }
        persistActiveProfile()
        recomputeResolvedTabs()
    }

    /// Remembers the hub's open rubrique for the active account. Persists;
    /// recomputes nothing — the rubrique is no input of the bar.
    func setLibraryHubRubrique(_ rubrique: LibraryRubrique) {
        guard rubrique != libraryHubRubrique else { return }
        libraryHubRubrique = rubrique
        persistActiveProfile()
    }

    /// The active list as the editor shows it: without its hidden entries
    /// (`MenuTabPolicy.hiddenEntryIDs` — « TV » when capped, or off while Live
    /// TV is unavailable to a non-manager; Films and Séries under the hub,
    /// `library` without it). `move` / `moveBy` take positions in THIS list.
    var editableEntries: [MenuEntry] {
        let entries = customKind == .contentType ? contentTypeEntries : libraryEntries
        let hidden = hiddenIDs(in: entries, kind: customKind)
        return entries.filter { !hidden.contains($0.id) }
    }

    /// The entries of a `kind` list the user cannot see right now.
    private func hiddenIDs(in entries: [MenuEntry], kind: CustomKind) -> Set<String> {
        MenuTabPolicy.hiddenEntryIDs(in: entries, kind: kind, libraryHub: libraryHub,
                                     liveTvAvailable: liveTvAvailable, liveTvCapped: liveTvCapped,
                                     liveTvCanManage: liveTvCanManage)
    }

    func attach(apiClient: any LibraryAPI, userId: String?) {
        self.apiClient = apiClient
        self.userId = userId
    }

    /// Loads `serverId`'s menu profile into the observable properties, and
    /// collects the profiles of servers that are no longer registered.
    ///
    /// **RULE — `AppNavigation` must declare its `onChange(of: activeServerId)`
    /// BEFORE its `currentUserId` observer.** A server switch mutates both in
    /// one transaction and SwiftUI delivers same-transaction handlers in
    /// declaration order; the `currentUserId` observer is the single owner of
    /// `refreshAvailableViews()`, which merges into `libraryEntries` and
    /// persists. Refreshing before the profile is swapped would merge server
    /// B's libraries into server A's profile and then save it there.
    ///
    /// - Parameters:
    ///   - serverId: `ServerEntry.id` of the server to make active. `nil`
    ///     (signed out, no registry) keeps the loaded profile: the menu isn't
    ///     reachable while signed out, and re-logging into the same server must
    ///     find its arrangement intact.
    ///   - knownServerIds: every currently registered server. An **empty** set
    ///     means "registry not hydrated", never "no servers" — pruning against
    ///     it would wipe every profile.
    func activate(serverId: String?, knownServerIds: Set<String>) {
        activate(accountKey: nil, serverId: serverId, knownProfileIds: knownServerIds)
    }

    /// Multi-account: the profile is the ACCOUNT's (`<serverId>|<userId>`), so
    /// each member of a household keeps their own tabs. An account with no
    /// profile yet is seeded once from its server's (the arrangement of
    /// whoever was signed in before multi-account), never shared with it.
    /// `knownProfileIds` holds both server ids and account keys
    /// (`AppState.knownMenuProfileIds`); the prune rule is unchanged.
    func activate(accountKey: String?, serverId: String?, knownProfileIds: Set<String>) {
        guard let serverId else { return }
        let profileId = accountKey ?? serverId
        guard profileId != activeProfileId else { return }
        let knownServerIds = knownProfileIds

        // Evaluated BEFORE the prune: the legacy seed must run only when no
        // profile was ever written, not when a prune happens to empty the dict.
        let isFirstEverActivation = profiles.isEmpty
        var dirty = false

        if !knownServerIds.isEmpty {
            let orphans = profiles.keys.filter { $0 != profileId && !knownServerIds.contains($0) }
            if !orphans.isEmpty {
                for orphan in orphans { profiles.removeValue(forKey: orphan) }
                dirty = true
            }
        }

        let profile: MenuProfile
        if let stored = profiles[profileId] {
            profile = stored
        } else if profileId != serverId, var serverProfile = profiles[serverId] {
            // First activation of this account: start from its server's menu
            // — its arrangement, never its « TV » request, which is the
            // account's own act: `liveTvInBar` cleared and a ticked custom
            // « TV » switched off in both lists (the rest kept as it is).
            serverProfile.liveTvInBar = false
            serverProfile.contentTypeEntries = Self.liveTvSwitchedOff(serverProfile.contentTypeEntries)
            serverProfile.libraryEntries = Self.liveTvSwitchedOff(serverProfile.libraryEntries)
            profile = serverProfile
            profiles[profileId] = serverProfile
            dirty = true
        } else if isFirstEverActivation, let legacy = Self.legacyProfileSeed(from: defaults) {
            // One-shot upgrade path: the single global menu this install was
            // using becomes the first server's profile. Every later server
            // starts from factory defaults.
            profile = legacy
            profiles[profileId] = legacy
            dirty = true
        } else {
            profile = .factoryDefault
        }

        activeProfileId = profileId
        mode = profile.mode
        customKind = profile.customKind
        libraryHub = profile.libraryHub
        libraryHubRubrique = profile.libraryHubRubrique
        liveTvInBar = profile.liveTvInBar
        // Enforce the cap on restored state — defensive against snapshots
        // saved before the cap existed. « TV » is ensured (disabled) in both
        // lists, `library` in the content-type list only — a profile saved
        // before them lacks them. Hidden entries cost no slot in the cap.
        let contentType = MenuTabPolicy.ensureLibraryHubEntry(
            MenuTabPolicy.ensureLiveTvEntry(profile.contentTypeEntries), hubOn: profile.libraryHub)
        contentTypeEntries = applyCap(to: contentType, hidden: hiddenIDs(in: contentType, kind: .contentType))
        let library = MenuTabPolicy.ensureLiveTvEntry(profile.libraryEntries)
        libraryEntries = applyCap(to: library, hidden: hiddenIDs(in: library, kind: .library))
        availableViews = profile.availableViews

        if dirty { persistProfiles() }
        recomputeResolvedTabs()
    }

    /// `entries` with « TV » off, everything else as it was.
    private static func liveTvSwitchedOff(_ entries: [MenuEntry]) -> [MenuEntry] {
        entries.map { $0.id == MenuEntry.liveTvID && $0.enabled ? MenuEntry(id: $0.id, enabled: false) : $0 }
    }

    /// The pre-multi-server global menu (`SettingsKey.menu*`), read once to
    /// seed the first activated server. Non-destructive: the legacy keys are
    /// left in place, mirroring `KeychainService.migrateToMultiServerIfNeeded`.
    /// Returns `nil` when this install never wrote a menu configuration. The
    /// legacy menu predates the hub: the seed carries none of its fields.
    private static func legacyProfileSeed(from defaults: UserDefaults) -> MenuProfile? {
        let legacyKeys = [
            SettingsKey.menuMode, SettingsKey.menuCustomKind,
            SettingsKey.menuContentTypeEntries, SettingsKey.menuLibraryEntries,
            SettingsKey.menuCachedViews
        ]
        guard legacyKeys.contains(where: { defaults.object(forKey: $0) != nil }) else { return nil }
        // A partially-written legacy state falls back exactly where the old
        // `init` did, so there is no special case for it.
        return MenuProfile(
            mode: Mode(rawValue: defaults.string(forKey: SettingsKey.menuMode) ?? "") ?? .default,
            customKind: CustomKind(rawValue: defaults.string(forKey: SettingsKey.menuCustomKind) ?? "") ?? .contentType,
            contentTypeEntries: load([MenuEntry].self, forKey: SettingsKey.menuContentTypeEntries, from: defaults)
                ?? defaultContentTypeEntries,
            libraryEntries: load([MenuEntry].self, forKey: SettingsKey.menuLibraryEntries, from: defaults) ?? [],
            availableViews: load([LibraryView].self, forKey: SettingsKey.menuCachedViews, from: defaults) ?? []
        )
    }

    // MARK: - Defaults

    /// `nonisolated` so `MenuProfile.factoryDefault` — a plain value type with
    /// no isolation — can read it. Safe: `[MenuEntry]` is Sendable (escape
    /// hatch #3 in CLAUDE.md).
    nonisolated static let defaultContentTypeEntries: [MenuEntry] = [
        .init(id: MenuEntry.homeID, enabled: true),
        .init(id: MenuEntry.moviesID, enabled: true),
        .init(id: MenuEntry.seriesID, enabled: true),
        .init(id: MenuEntry.searchID, enabled: true),
        .init(id: MenuEntry.settingsID, enabled: true)
    ]

    // MARK: - Mutations

    /// Flips `enabled` on the entry with `id`. Mandatory entries (home/search/
    /// settings) are silent no-ops — UI grays them out as a hint.
    ///
    /// All mutators build a fresh copy and assign back through the property
    /// setter. In-place mutating methods (`Array.move`, `Array[i].x = …`,
    /// `Array.swapAt`) sometimes fail to deliver an `@Observable` change
    /// notification to downstream views — the macro instruments the property
    /// setter, but `mutating` calls on stored properties of value types can
    /// bypass it depending on how the optimiser folds the access. Copy +
    /// reassign always goes through the setter, so `MainTabView`'s
    /// `resolvedTabs` read re-evaluates immediately after a reorder/toggle.
    /// Outcome of a toggle attempt — UI uses this to decide whether to play
    /// haptic / show a "max reached" toast.
    enum ToggleResult {
        /// The entry is now enabled.
        case enabled
        /// The entry is now disabled.
        case disabled
        /// Toggle refused — would have pushed enabled count past
        /// `capacity`. UI should show a toast.
        case refusedCapReached
        /// No-op (mandatory entry, or entry id not found).
        case noChange
    }

    @discardableResult
    func toggle(_ id: String) -> ToggleResult {
        guard !MenuEntry.mandatoryIDs.contains(id) else { return .noChange }
        switch customKind {
        case .contentType:
            return toggleInternal(id, in: \.contentTypeEntries)
        case .library:
            return toggleInternal(id, in: \.libraryEntries)
        }
    }

    private func toggleInternal(
        _ id: String,
        in keyPath: ReferenceWritableKeyPath<MenuConfigStore, [MenuEntry]>
    ) -> ToggleResult {
        var copy = self[keyPath: keyPath]
        guard let idx = copy.firstIndex(where: { $0.id == id }) else { return .noChange }
        let wantsEnable = !copy[idx].enabled
        if wantsEnable {
            let currentEnabled = MenuTabPolicy.enabledCount(copy, hidden: hiddenIDs(in: copy, kind: customKind))
            // `currentEnabled` doesn't include the flip-target yet (still
            // disabled in `copy`); enabling pushes the count to + 1. Only
            // « TV » may be the 6th (`MenuTabPolicy.enableLimit`). Hidden
            // entries count for nothing.
            if currentEnabled + 1 > MenuTabPolicy.enableLimit(
                for: id, in: copy, liveTvCapped: liveTvCapped, capacity: capacity
            ) {
                return .refusedCapReached
            }
        }
        copy[idx].enabled.toggle()
        self[keyPath: keyPath] = copy
        persistActiveProfile()
        recomputeResolvedTabs()
        return wantsEnable ? .enabled : .disabled
    }

    /// iOS native `.onMove` bridge — applies to whichever list is active.
    /// Offsets are positions in `editableEntries` (the list the editor shows);
    /// each hidden entry stays in front of the entry it preceded
    /// (`MenuTabPolicy.moveVisible`).
    func move(fromOffsets: IndexSet, toOffset: Int) {
        switch customKind {
        case .contentType:
            contentTypeEntries = MenuTabPolicy.moveVisible(
                contentTypeEntries, hidden: hiddenIDs(in: contentTypeEntries, kind: .contentType),
                fromOffsets: fromOffsets, toOffset: toOffset)
        case .library:
            libraryEntries = MenuTabPolicy.moveVisible(
                libraryEntries, hidden: hiddenIDs(in: libraryEntries, kind: .library),
                fromOffsets: fromOffsets, toOffset: toOffset)
        }
        persistActiveProfile()
        recomputeResolvedTabs()
    }

    /// tvOS bridge — swap with the VISIBLE neighbor at `delta` offset
    /// (-1 = up, +1 = down); a hidden entry is stepped over, never swapped
    /// with (a press that visibly did nothing) — `MenuTabPolicy.swapVisible`.
    func moveBy(_ id: String, delta: Int) {
        let keyPath: ReferenceWritableKeyPath<MenuConfigStore, [MenuEntry]> =
            customKind == .contentType ? \.contentTypeEntries : \.libraryEntries
        let entries = self[keyPath: keyPath]
        guard let swapped = MenuTabPolicy.swapVisible(
            entries, hidden: hiddenIDs(in: entries, kind: customKind), id: id, delta: delta
        ) else { return }
        self[keyPath: keyPath] = swapped
        // Only reached on a successful swap — the guard above returns early
        // when nothing moved, so this never persists/recomputes for a no-op.
        persistActiveProfile()
        recomputeResolvedTabs()
    }

    // MARK: - Persistence (explicit)

    /// Writes the working copy back into the active server's profile. The ONLY
    /// persistence path — every mutator ends with it. While no profile is
    /// active it falls back to the legacy global keys rather than dropping the
    /// write; see the guard below.
    private func persistActiveProfile() {
        guard let activeProfileId else {
            // No server to key on. This is reachable while signed in — the
            // multi-server migration returns early when its Keychain write
            // throws, leaving `getActiveServerId()` nil while the legacy
            // mirror still restores a session — and dropping the write there
            // would lose the edit silently. Fall back to the legacy global
            // keys, i.e. exactly the pre-profiles behaviour, which `init`
            // reads back and which the first `activate` then adopts.
            persistLegacyFallback()
            return
        }
        profiles[activeProfileId] = MenuProfile(
            mode: mode,
            customKind: customKind,
            contentTypeEntries: contentTypeEntries,
            libraryEntries: libraryEntries,
            availableViews: availableViews,
            libraryHub: libraryHub,
            libraryHubRubrique: libraryHubRubrique,
            liveTvInBar: liveTvInBar
        )
        persistProfiles()
    }

    private func persistProfiles() {
        Self.persist(profiles, forKey: SettingsKey.menuProfiles, to: defaults)
    }

    /// Writes the working copy to the legacy global keys — the store's only
    /// destination while no profile is active. Deliberately the SAME keys
    /// `legacyProfileSeed(from:)` reads, so the value round-trips through `init`
    /// and is adopted by the first server that activates. The hub fields are
    /// not carried: the legacy keys predate them (unreachable on the healthy
    /// path).
    private func persistLegacyFallback() {
        defaults.set(mode.rawValue, forKey: SettingsKey.menuMode)
        defaults.set(customKind.rawValue, forKey: SettingsKey.menuCustomKind)
        Self.persist(contentTypeEntries, forKey: SettingsKey.menuContentTypeEntries, to: defaults)
        Self.persist(libraryEntries, forKey: SettingsKey.menuLibraryEntries, to: defaults)
        Self.persist(availableViews, forKey: SettingsKey.menuCachedViews, to: defaults)
    }

    /// Restore factory defaults for the ACTIVE server only (mode + both entry
    /// lists + the hub switched off + « TV » no longer asked for, but keep the `availableViews` cache — it's
    /// tied to the server, not the menu — and the hub's remembered rubrique).
    /// Other servers' profiles are untouched.
    func reset() {
        mode = .default
        customKind = .contentType
        libraryHub = false
        liveTvInBar = false
        contentTypeEntries = MenuTabPolicy.ensureLibraryHubEntry(
            MenuTabPolicy.ensureLiveTvEntry(Self.defaultContentTypeEntries), hubOn: false)
        libraryEntries = makeLibraryDefaultEntries(from: availableViews)
        persistActiveProfile()
        recomputeResolvedTabs()
    }

    // MARK: - Views fetching

    /// Loads the user's libraries from the server, filters to video kinds,
    /// reconciles the persisted library-mode list. Safe to call from any
    /// MainActor context — sets `lastFetchError` on failure rather than
    /// throwing (callers show a toast).
    ///
    /// Overlap rule: the NEWEST call wins. Every caller runs its own fetch,
    /// but only the latest generation writes back / clears the spinner — so a
    /// double-tap can't interleave two `mergeLibraryEntries` passes, a retry
    /// during an in-flight fetch isn't silently dropped, and an account
    /// switch mid-flight can't persist the previous user's libraries (the
    /// stale fetch fails both the generation and the `userId` re-check).
    func refreshAvailableViews() async {
        guard let api = apiClient, let userId else { return }
        refreshGeneration += 1
        let gen = refreshGeneration
        isLoadingViews = true
        lastFetchError = nil
        defer { if gen == refreshGeneration { isLoadingViews = false } }
        // At launch the views are asked right after the session is restored:
        // on the route the launch probe decides (LAN first), not on the
        // identity ahead of it. Returns at once when nothing is pending.
        await ServerRouteController.shared.awaitPendingProbe()

        do {
            let dtos = try await api.getUserViews(userId: userId)
            guard gen == refreshGeneration, userId == self.userId else { return }
            let views: [LibraryView] = dtos.compactMap { dto -> LibraryView? in
                guard let id = dto.id, let name = dto.name else { return nil }
                return LibraryView(id: id, name: name, collectionType: dto.collectionType?.rawValue)
            }.filter { $0.isVideoLibrary }

            // Idempotent: only fire an `@Observable` write when the data
            // actually changed. Prevents a spurious second re-render right
            // after the user opened the menu (which was racing with their
            // first toggle and surfaced as "redirected to Home").
            var changed = false
            if views != availableViews {
                availableViews = views
                changed = true
            }
            let merged = mergeLibraryEntries(existing: libraryEntries, views: views)
            if merged != libraryEntries {
                libraryEntries = merged
                changed = true
            }
            // One write for both slices — they live in the same profile blob.
            if changed { persistActiveProfile() }
            // Refresh the memoized tab list; the equality guard inside makes a
            // same-views refresh a no-op (no spurious re-render), preserving the
            // idempotence the two guards above establish.
            recomputeResolvedTabs()
        } catch {
            guard gen == refreshGeneration else { return }
            // `localizedDescription`, never `String(describing:)`: a bridged
            // NSError's description renders its whole userInfo — including
            // `NSErrorFailingURLKey`, i.e. the server hostname and the user
            // GUID from the failing /Users/{id}/Views request — into the
            // PUBLIC unified log. Matches the house convention everywhere else.
            menuLog.error("MenuConfigStore ▸ getUserViews failed: \(error.localizedDescription, privacy: .public)")
            lastFetchError = error
        }
    }

    // No `invalidateViews()`: library view ids are server-scoped, but so is the
    // whole profile now — `activate(serverId:knownServerIds:)` swaps in the
    // target server's own `availableViews` / `libraryEntries`. Wiping them on a
    // switch is exactly what used to destroy the user's arrangement, and left a
    // menu that rebuilt itself in the wrong order and over the 5-tab cap.

    /// Callers persist afterwards — the only caller is `setCustomKind`, which
    /// ends with a single `persistActiveProfile()`.
    private func ensureLibraryEntriesPopulated() {
        if libraryEntries.isEmpty {
            libraryEntries = makeLibraryDefaultEntries(from: availableViews)
        }
    }

    /// Default library-mode layout. Home + Search + Settings are enabled by
    /// default (3 of the 5 `MenuTabPolicy.otherEntriesCap`), and the first
    /// libraries are enabled to fill the remaining 2 — on every device: the
    /// 6th slot of the Apple TV bar is « TV »'s alone. Extra
    /// libraries land in the list **but disabled**, leaving the user to pick
    /// which ones to surface. « TV » is ensured, disabled, before Search.
    ///
    /// Note: only Settings is *mandatory* (`isMandatory == true`) — Home and
    /// Search are toggleable but default-on for a sensible out-of-box
    /// experience.
    private func makeLibraryDefaultEntries(from views: [LibraryView]) -> [MenuEntry] {
        // Reserve 3 slots for the built-in entries we enable by default
        // (home, search, settings). Whatever's left = libraries enabled.
        let reservedSlots = 3
        let librarySlots = max(0, MenuTabPolicy.otherEntriesCap(capacity: capacity) - reservedSlots)
        var base: [MenuEntry] = [
            .init(id: MenuEntry.homeID, enabled: true)
        ]
        for (offset, view) in views.enumerated() {
            base.append(.init(
                id: MenuEntry.libraryID(viewId: view.id),
                enabled: offset < librarySlots
            ))
        }
        base.append(.init(id: MenuEntry.searchID, enabled: true))
        base.append(.init(id: MenuEntry.settingsID, enabled: true))
        return MenuTabPolicy.ensureLiveTvEntry(base)
    }

    /// Reconcile persisted entries with the fresh view list: keep existing
    /// order, drop entries whose libraries vanished, append new libraries
    /// before settings, ensure built-in ids (home/search/settings) are
    /// present.
    private func mergeLibraryEntries(existing: [MenuEntry], views: [LibraryView]) -> [MenuEntry] {
        let viewIDs = Set(views.map { $0.id })
        var result: [MenuEntry] = []
        var seenLibraryIDs: Set<String> = []

        for entry in existing {
            if let vid = entry.libraryViewID {
                // Library entry: keep only if the library still exists on
                // the server.
                if viewIDs.contains(vid) {
                    result.append(entry)
                    seenLibraryIDs.insert(vid)
                }
            } else {
                // Built-in entry (home / search / settings). Always
                // preserved — `mandatoryIDs` only governs the lock icon
                // and toggle-refusal, not list membership.
                result.append(entry)
            }
        }

        let newViews = views.filter { !seenLibraryIDs.contains($0.id) }
        if !newViews.isEmpty {
            let insertIdx = result.firstIndex(where: { $0.id == MenuEntry.settingsID }) ?? result.endIndex
            // Default new libraries to disabled if enabling them would push
            // past the cap — gives the user a chance to pick instead of
            // silently truncating what already worked.
            // A library is never the 6th (`MenuTabPolicy.enableLimit`).
            let limit = MenuTabPolicy.enableLimit(
                for: MenuEntry.libraryID(viewId: newViews[0].id), in: result,
                liveTvCapped: liveTvCapped, capacity: capacity
            )
            var availableSlots = limit - MenuTabPolicy.enabledCount(result, hidden: hiddenIDs(in: result, kind: .library))
            for view in newViews.reversed() {
                let enable = availableSlots > 0
                if enable { availableSlots -= 1 }
                result.insert(.init(id: MenuEntry.libraryID(viewId: view.id), enabled: enable), at: insertIdx)
            }
        }

        for id in [MenuEntry.homeID, MenuEntry.searchID, MenuEntry.settingsID] where !result.contains(where: { $0.id == id }) {
            result.append(.init(id: id, enabled: true))
        }

        // « TV » never joins enabled like the three above (R2): ensured
        // DISABLED, before Search.
        return MenuTabPolicy.ensureLiveTvEntry(result)
    }

    // MARK: - Resolution

    /// Recomputes `resolvedTabs` and publishes it only when the value actually
    /// changed. The equality guard mirrors the `availableViews`/`libraryEntries`
    /// guards in `refreshAvailableViews` — an idempotent mutation (e.g. a repeat
    /// refresh with the same views) must NOT fire a spurious `@Observable`
    /// notification (which previously surfaced as a "redirected to Home"
    /// flicker on iOS). Because inputs never carry `didSet` (see the RULE on
    /// `@Observable` + property observers), every mutator that changes an
    /// input to the resolution calls this at its end: `setMode`,
    /// `setCustomKind`, `toggleInternal`, `move`, `moveBy`, `reset`,
    /// `refreshAvailableViews`, `activate`, `setLiveTvAvailable`,
    /// `setLiveTvCapped`, `setLiveTvInBar`, `removeLiveTvFromMenu`,
    /// `setLibraryHub`, plus `init`. (`setLibraryHubRubrique` does not: the
    /// open rubrique is no input of the bar.)
    private func recomputeResolvedTabs() {
        let updated = computeResolvedTabs()
        if updated != resolvedTabs { resolvedTabs = updated }
    }

    /// Pure derivation of the tab list from the current mode / customKind /
    /// entry arrays / `availableViews`. Never observed directly — consumers
    /// read the memoized `resolvedTabs` instead.
    ///
    /// Never returns an empty list: `MainTabView` renders exactly this array,
    /// and zero tabs is a `TabView` with no content — a fully black screen
    /// with no recovery affordance. A custom/library resolution can
    /// legitimately come up empty (library cache invalidated by a server
    /// switch, then a fresh login that hasn't re-fetched views yet), so an
    /// empty resolution falls back to the canonical default 5 — WITHOUT
    /// « TV » (neither available nor requested): the profile is customised,
    /// and « TV » never switches itself on in a customised menu (R2). The hub
    /// shapes the fallback only where it applies (never in library mode).
    private func computeResolvedTabs() -> [ResolvedTab] {
        let resolved: [ResolvedTab]
        switch mode {
        case .default: resolved = defaultResolved
        case .custom:
            switch customKind {
            case .contentType: resolved = resolveContentType()
            case .library: resolved = resolveLibrary()
            }
        }
        return resolved.isEmpty ? defaultTabs(withLiveTv: false, requested: false) : resolved
    }

    /// The canonical five (Accueil, Bibliothèque, Recherche, Réglages with the
    /// hub), plus « TV » on the Apple TV's 6-slot bar while Live TV is
    /// available, or on a 5-slot bar with the hub when asked for and not
    /// capped (`MenuTabPolicy.defaultIDs`).
    private var defaultResolved: [ResolvedTab] {
        defaultTabs(withLiveTv: liveTvAvailable, requested: liveTvInBar)
    }

    private func defaultTabs(withLiveTv: Bool, requested: Bool) -> [ResolvedTab] {
        MenuTabPolicy.defaultIDs(liveTvAvailable: withLiveTv, capacity: capacity,
                                 libraryHub: libraryHub && libraryHubApplies,
                                 liveTvRequested: requested, liveTvCapped: liveTvCapped)
            .compactMap { builtinTab(for: $0) }
    }

    /// The enabled entries the bar shows. An enabled « TV » is a request: it
    /// shows whatever the availability (spec § 9 — its page then holds the
    /// empty state), but never for a capped profile (R4), and never as the tab
    /// past `capacity` — reachable when the user filled the bar while « TV »
    /// was capped (a hidden entry counts for nothing), or from a load
    /// (`applyCap` never counts it): its return must not push a live bar over
    /// its capacity (the 5 ↔ 6 `UIMoreNavigationController` hazard). No stored
    /// entry changes. The only « TV » filter of a library list.
    private func shownEntries(_ entries: [MenuEntry]) -> [MenuEntry] {
        let enabled = entries.filter(\.enabled)
        guard enabled.contains(where: { $0.id == MenuEntry.liveTvID }) else { return enabled }
        let others = enabled.filter { $0.id != MenuEntry.liveTvID }
        return !liveTvCapped && others.count < capacity ? enabled : others
    }

    /// Hidden entries (Films and Séries under the hub, `library` without it)
    /// are dropped BEFORE `shownEntries`, so its capacity check counts only
    /// what the bar can show.
    private func resolveContentType() -> [ResolvedTab] {
        let hidden = hiddenIDs(in: contentTypeEntries, kind: .contentType)
        return shownEntries(contentTypeEntries.filter { !hidden.contains($0.id) })
            .compactMap { builtinTab(for: $0.id) }
    }

    private func resolveLibrary() -> [ResolvedTab] {
        var tabs: [ResolvedTab] = []
        for entry in shownEntries(libraryEntries) {
            if let tab = builtinTab(for: entry.id) {
                tabs.append(tab)
            } else if let vid = entry.libraryViewID,
                      let view = availableViews.first(where: { $0.id == vid }) {
                tabs.append(libraryTab(for: view))
            }
        }
        return tabs
    }

    private func builtinTab(for id: String) -> ResolvedTab? {
        switch id {
        case MenuEntry.homeID:
            return .init(id: "home", icon: "house.fill", titleKey: "tab.home", title: nil, destination: .home)
        case MenuEntry.searchID:
            return .init(id: "search", icon: "magnifyingglass", titleKey: "tab.search", title: nil, destination: .search)
        case MenuEntry.settingsID:
            return .init(id: "settings", icon: "gearshape", titleKey: "tab.settings", title: nil, destination: .settings)
        case MenuEntry.moviesID:
            return .init(id: "movies", icon: "film", titleKey: "tab.movies", title: nil, destination: .mediaLibrary(.movie))
        case MenuEntry.seriesID:
            return .init(id: "tvShows", icon: "tv.fill", titleKey: "tab.tvShows", title: nil, destination: .mediaLibrary(.series))
        case MenuEntry.liveTvID:
            return .init(id: MenuEntry.liveTvID, icon: "antenna.radiowaves.left.and.right",
                         titleKey: "tab.liveTV", title: nil, destination: .liveTv)
        case MenuEntry.libraryHubID:
            return .init(id: MenuEntry.libraryHubID, icon: "books.vertical.fill",
                         titleKey: "tab.library", title: nil, destination: .libraryHub)
        default:
            return nil
        }
    }

    private func libraryTab(for view: LibraryView) -> ResolvedTab {
        // Collections / Playlists are folders-of-folders — route them to the
        // folder-browse screen instead of the flat-grid library screen.
        if view.collectionType == "boxsets" || view.collectionType == "playlists" {
            let isPlaylist = view.collectionType == "playlists"
            return .init(
                id: MenuEntry.libraryID(viewId: view.id),
                icon: isPlaylist ? "music.note.list" : "rectangle.stack.fill",
                titleKey: nil,
                title: view.name,
                destination: .libraryFolders(id: view.id, name: view.name, isPlaylist: isPlaylist)
            )
        }

        let kind: BaseItemKind?
        let icon: String
        // `kind == nil` tells `MediaLibraryScreen` to skip the
        // `includeItemTypes` filter, so mixed/Other libraries still surface
        // every item they contain instead of returning empty because nothing
        // is typed as a movie.
        switch view.collectionType {
        case "movies":     kind = .movie;  icon = "film"
        case "tvshows":    kind = .series; icon = "tv.fill"
        case "homevideos": kind = nil;     icon = "video"
        default:           kind = nil;     icon = "rectangle.stack"
        }
        return .init(
            id: MenuEntry.libraryID(viewId: view.id),
            icon: icon,
            titleKey: nil,
            title: view.name,
            destination: .libraryView(id: view.id, name: view.name, kind: kind)
        )
    }

    // MARK: - Persistence helpers

    private static func load<T: Decodable>(_ type: T.Type, forKey key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func persist<T: Encodable>(_ value: T, forKey key: String, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}
