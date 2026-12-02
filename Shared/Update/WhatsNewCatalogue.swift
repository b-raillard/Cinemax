import Foundation
import CinemaxKit

/// One page of the reel: an illustration, a title and a line of prose.
///
/// **`id` is both the page's identity and its localization key**
/// (`whatsNew.<id>.title` / `whatsNew.<id>.body`), so adding a page is one
/// entry here plus two strings — never a new type, never a new view. A feature
/// is announced once in the app's life, so the id stays unique across releases.
struct WhatsNewPage: Identifiable, Equatable, Sendable {
    let id: String
    let illustration: WhatsNewIllustration
    /// Something the page lets the user switch on in one tap (« Activer »).
    var offer: WhatsNewOffer?
    /// Where the page is shown. Most features exist on both apps; an iPhone
    /// Duo page has nothing to say on an Apple TV, and the Apple TV says it
    /// differently (`duoOnTV`).
    var platforms: Set<WhatsNewPlatform> = WhatsNewPlatform.all
    /// The page reads `whatsNew.<id>.other.*` on a device that is not an
    /// iPhone Duo: the same feature, announced to somebody about to switch.
    var hasDuoVariant = false
    /// A line under the page, above the dots: the title carries « * » and this
    /// key says what it refers to (« * Nécessite un serveur Seerr »).
    var footnoteKey: String?

    /// The localization key's middle part: `whatsNew.<textKey>.title`.
    func textKey(onDuo: Bool) -> String {
        hasDuoVariant && !onDuo ? "\(id).other" : id
    }
}

/// The two apps the catalogue speaks for.
enum WhatsNewPlatform: Hashable, Sendable {
    case iOS, tvOS

    static let all: Set<Self> = [.iOS, .tvOS]

    static var current: Self {
        #if os(tvOS)
        .tvOS
        #else
        .iOS
        #endif
    }
}

/// A one-tap opt-in carried by a page. Data like the rest of the page, so the
/// next season's announcement is one more entry.
enum WhatsNewOffer: Equatable, Sendable {
    /// Turns the seasonal themes on (`SeasonalSetting.automatic`); `id` names
    /// the catalogue season the page shows off — its dates and title face.
    case seasonalTheme(id: String)
    /// Switches the app to its device's language. The CATALOGUE carries this
    /// placeholder; `resolvingOffers` turns it into `.appLanguage(code:)` for
    /// an install whose device speaks a shipped language the app does not
    /// already use, and drops the page for everybody else.
    case deviceLanguage
    /// The resolved form — what the pager acts on.
    case appLanguage(code: String)
    /// Switches the « Bibliothèque » hub tab on (`MenuConfigStore.setLibraryHub`).
    /// A MENU offer: its state is read live from the menu
    /// (`WhatsNewMenuOffers.state`), never decided once.
    case libraryHub
    /// Puts « TV » in the menu (`MenuConfigStore.acceptLiveTvOffer`). A MENU
    /// offer, like `.libraryHub`.
    case liveTvTab
}

/// What the two menu offers need to know about the menu, read live from
/// `MenuConfigStore.whatsNewSnapshot` — so accepting the hub on one page makes
/// the « TV » page after it acceptable at once.
struct WhatsNewMenuSnapshot: Equatable, Sendable {
    /// The bar has a slot for « TV » alone (Apple TV, `MenuTabPolicy.hasLiveTvSlot`).
    let isSixSlot: Bool
    let mode: MenuConfigStore.Mode
    let customKind: MenuConfigStore.CustomKind
    let libraryHub: Bool
    let liveTvAvailable: Bool
    let liveTvCapped: Bool
    /// `MenuConfigStore.liveTvRequested`: the default bar's flag, or the
    /// active custom list's `livetv` entry on.
    let liveTvRequested: Bool
    /// Accepting would put « TV » in the bar: the default bar offers the row
    /// (`MenuTabPolicy.offersLiveTvInBar` — the hub frees the slot), or the
    /// active custom list has room for it (`enableLimit`).
    let liveTvSlotFree: Bool
    /// The hub off, accepting would put « TV » in the bar ONCE the hub is on
    /// — it frees the slot: the default bar (`offersLiveTvInBar` with the
    /// hub), or a « type de contenu » list with Films AND Séries in the bar
    /// (owner, 02/12: « l'activer et fusionner en même temps »).
    let liveTvSlotFreeWithHub: Bool
    /// The account can set Live TV up (`LiveTvSettingsVisibility.canManage`):
    /// without Live TV on the server, the « TV » page is for it alone.
    let liveTvCanManage: Bool
    /// « TV » is in the bar right now (`resolvedTabs`) — what « ✓ Activé »
    /// says. Not the same as requested: a default bar's request without the
    /// hub is not shown.
    let liveTvShown: Bool
}

/// Where a menu offer stands for this menu.
enum WhatsNewMenuOfferState: Equatable, Sendable {
    /// « Activer » / « Non merci ».
    case pending
    /// « Activer et regrouper » / « Non merci »: no room for « TV » as the
    /// bar is, but the hub frees it — one answer turns both on.
    case pendingWithHub
    /// Already on: a plain page with the « ✓ Activé » chip.
    case enabled
    /// Nothing to switch on (Apple TV's default bar takes « TV » by itself):
    /// a plain page.
    case announcement
    /// No room: no button, a line saying where to make some.
    case blocked(noteKey: String)
}

/// The two menu offers' rules. Pure: every input is in the snapshot.
enum WhatsNewMenuOffers {
    /// « Le menu est plein : faites de la place dans … » — no merge can free
    /// a slot.
    static let fullNoteKey = "whatsNew.offer.liveTvTab.full"
    /// The line under `.pendingWithHub`'s body: Films and Séries will be
    /// merged to make room.
    static let mergeNoteKey = "whatsNew.offer.liveTvTab.merge"
    /// `.pendingWithHub`'s button (« Activer et regrouper »).
    static let acceptAndMergeKey = "whatsNew.offer.acceptAndMerge"

    /// `nil` for a page that is not shown to this menu at all — and for an
    /// offer that is not a menu offer (the caller leaves those alone).
    ///
    /// - `.libraryHub`: not shown in the custom menu « par bibliothèque »
    ///   (every library is already its own tab, spec § 8); on → `.enabled`;
    ///   else `.pending`.
    /// - `.liveTvTab`: never to a capped profile (R4); without Live TV on the
    ///   server and not asked for, to a manager alone (owner, 01/12) — and
    ///   never on Apple TV's default bar, whose « TV » comes with Live TV only
    ///   (`MenuTabPolicy.defaultIDs`: a request changes nothing there), so the
    ///   page would announce a tab that does not come (owner, 02/12, final
    ///   review M1); Apple TV's default bar takes « TV » by itself → `.announcement`; in
    ///   the bar → `.enabled`; room for it → `.pending`; room once the hub is
    ///   on → `.pendingWithHub` (« Activer et regrouper », owner 02/12 — also
    ///   after « Non merci » on the hub page, or in a reel without it); else
    ///   `.blocked`, the line naming the editor (only a custom menu gets
    ///   there: the default bar always has the hub to free its slot).
    static func state(for offer: WhatsNewOffer, menu: WhatsNewMenuSnapshot) -> WhatsNewMenuOfferState? {
        switch offer {
        case .libraryHub:
            if menu.mode == .custom && menu.customKind == .library { return nil }
            return menu.libraryHub ? .enabled : .pending
        case .liveTvTab:
            if menu.liveTvCapped { return nil }
            if !menu.liveTvAvailable && !menu.liveTvRequested && !menu.liveTvCanManage { return nil }
            if menu.isSixSlot && menu.mode == .default { return menu.liveTvAvailable ? .announcement : nil }
            if menu.liveTvShown { return .enabled }
            if menu.liveTvSlotFree { return .pending }
            if !menu.libraryHub && menu.liveTvSlotFreeWithHub { return .pendingWithHub }
            return .blocked(noteKey: fullNoteKey)
        case .seasonalTheme, .deviceLanguage, .appLanguage:
            return nil
        }
    }

    /// `pages` without the menu pages this menu is not shown. Every other page
    /// stays, in order. Applied by the pager on every render (the menu is read
    /// live, so a « TV » page appears when Live TV's first answer lands) and
    /// at launch to decide whether there is a reel at all.
    static func resolving(_ pages: [WhatsNewPage], menu: WhatsNewMenuSnapshot) -> [WhatsNewPage] {
        pages.filter { page in
            guard let offer = page.offer, isMenuOffer(offer) else { return true }
            return state(for: offer, menu: menu) != nil
        }
    }

    static func isMenuOffer(_ offer: WhatsNewOffer) -> Bool {
        offer == .libraryHub || offer == .liveTvTab
    }
}

/// The pager's position. The shown pages can change under the user (a menu
/// page appearing or leaving, `WhatsNewMenuOffers.resolving`), so the page on
/// screen is held by its id: its index wherever it now is; if it has left,
/// the last known index, kept within the list.
enum WhatsNewPager {
    static func position(of id: String?, in pages: [WhatsNewPage], fallback: Int) -> Int {
        if let id, let index = pages.firstIndex(where: { $0.id == id }) { return index }
        return max(0, min(fallback, pages.count - 1))
    }
}

/// The pages one released version introduced.
struct WhatsNewRelease: Equatable, Sendable {
    let version: ServerVersion
    let pages: [WhatsNewPage]
}

/// What each version of the app announced about itself.
///
/// **Deliberately DATA, not code.** Publishing a version means writing its
/// pages here and their two strings in both catalogues — nothing else. That is
/// what stops the reel from rotting: there is no per-version view to write, and
/// therefore none to forget to update.
enum WhatsNewCatalogue {
    /// A wall of pages is not a welcome. Somebody who skipped three versions
    /// gets the newest ones and not a history lesson.
    static let maxPages = 6

    static let releases: [WhatsNewRelease] = [
        // The « Bibliothèque » hub and the « TV » tab, each with a menu offer
        // (`WhatsNewMenuOffers`). One page id per platform: the rubriques are
        // chosen from the page title on iPhone / iPad, from the pills on
        // Apple TV. Art: the owner's variants B of « Illustrations Quoi de
        // neuf 2.9 ».
        WhatsNewRelease(version: ServerVersion(2, 9, 0), pages: [
            WhatsNewPage(id: "libraryHub", illustration: .libraryHub, offer: .libraryHub, platforms: [.iOS]),
            WhatsNewPage(id: "libraryHubTV", illustration: .libraryHub, offer: .libraryHub, platforms: [.tvOS]),
            WhatsNewPage(id: "liveTvTab", illustration: .liveTvTab, offer: .liveTvTab, platforms: [.iOS]),
            WhatsNewPage(id: "liveTvTabTV", illustration: .liveTvTab, offer: .liveTvTab, platforms: [.tvOS])
        ]),
        // Givre is offered on both apps, but only the iPhone page names the
        // Seerr row (owner, mockup « Nouveautés 2.8.0 », 2026-11-24): one page
        // id per platform, never platform branches inside one text.
        WhatsNewRelease(version: ServerVersion(2, 8, 0), pages: [
            WhatsNewPage(id: "christmasFrost", illustration: .christmasFrost, offer: .seasonalTheme(id: "christmas"),
                         platforms: [.iOS], footnoteKey: "whatsNew.footnote.seerr"),
            WhatsNewPage(id: "christmasFrostTV", illustration: .christmasFrost, offer: .seasonalTheme(id: "christmas"),
                         platforms: [.tvOS]),
            WhatsNewPage(id: "rememberedTracks", illustration: .rememberedTracks),
            WhatsNewPage(id: "requestFiche", illustration: .requestFiche, footnoteKey: "whatsNew.footnote.seerr")
        ]),
        WhatsNewRelease(version: ServerVersion(2, 6, 0), pages: [
            WhatsNewPage(id: "localAddress", illustration: .localAddress),
            WhatsNewPage(id: "episodeQuality", illustration: .episodeQuality),
            WhatsNewPage(id: "seerrRequests", illustration: .seerrRequests, footnoteKey: "whatsNew.footnote.seerr"),
            WhatsNewPage(id: "missingEpisodes", illustration: .missingEpisodes, footnoteKey: "whatsNew.footnote.seerr")
        ]),
        WhatsNewRelease(version: ServerVersion(2, 5, 0), pages: [
            WhatsNewPage(id: "accounts", illustration: .accounts),
            WhatsNewPage(id: "resumeHere", illustration: .resumeHere),
            WhatsNewPage(id: "appIcon", illustration: .appIcon)
        ]),
        WhatsNewRelease(version: ServerVersion(2, 4, 7), pages: [
            WhatsNewPage(id: "channelLogos", illustration: .underTheHood)
        ]),
        WhatsNewRelease(version: ServerVersion(2, 4, 0), pages: [
            WhatsNewPage(id: "tableMode", illustration: .duoTable, platforms: [.iOS], hasDuoVariant: true),
            WhatsNewPage(id: "everyScreen", illustration: .everyScreen, platforms: [.iOS]),
            WhatsNewPage(id: "duoOnTV", illustration: .duoTable, platforms: [.tvOS]),
            WhatsNewPage(id: "smoothSpeed", illustration: .smoothSpeed)
        ]),
        WhatsNewRelease(version: ServerVersion(2, 3, 1), pages: [
            WhatsNewPage(id: "language", illustration: .language, offer: .deviceLanguage)
        ]),
        WhatsNewRelease(version: ServerVersion(2, 3, 0), pages: [
            WhatsNewPage(id: "halloweenNight", illustration: .halloweenNight, offer: .seasonalTheme(id: "halloween"))
        ]),
        WhatsNewRelease(version: ServerVersion(2, 2, 0), pages: [
            WhatsNewPage(id: "newName", illustration: .newName),
            WhatsNewPage(id: "parentalLock", illustration: .parentalLock),
            WhatsNewPage(id: "accessibility", illustration: .accessibility)
        ]),
        WhatsNewRelease(version: ServerVersion(2, 1, 1), pages: [
            WhatsNewPage(id: "underTheHood", illustration: .underTheHood)
        ]),
        WhatsNewRelease(version: ServerVersion(2, 1, 0), pages: [
            WhatsNewPage(id: "watchTogether", illustration: .watchTogether),
            WhatsNewPage(id: "playOn", illustration: .playOn),
            WhatsNewPage(id: "playlists", illustration: .playlists)
        ])
    ]

    /// Every page introduced after `lastSeen` and no later than `installed`,
    /// shown on `platform`, **newest release first**, capped at `maxPages`.
    ///
    /// Three properties worth stating:
    ///
    /// - `lastSeen == nil` takes everything up to `installed`. That is an
    ///   install upgrading from a build that predates the reel, and showing it
    ///   what changed is the point; a genuine first run never reaches here
    ///   (`WhatsNewPolicy` answers `.stampOnly` for it).
    /// - Releases **newer than this build are excluded**, so a catalogue entry
    ///   written while preparing the next version — the ordinary way a version
    ///   is prepared — cannot leak into the current one's reel.
    /// - Newest first, so the cap drops the OLDEST pages. Somebody who skipped
    ///   several versions is most interested in the latest.
    static func pages(
        since lastSeen: ServerVersion?,
        upTo installed: ServerVersion,
        in catalogue: [WhatsNewRelease] = releases,
        platform: WhatsNewPlatform = .current
    ) -> [WhatsNewPage] {
        let relevant = catalogue
            .filter { release in
                guard release.version <= installed else { return false }
                guard let lastSeen else { return true }
                return release.version > lastSeen
            }
            .sorted { $0.version > $1.version }
        return Array(relevant.flatMap(\.pages).filter { $0.platforms.contains(platform) }.prefix(maxPages))
    }

    /// Resolves the pages whose content depends on this install: a
    /// `.deviceLanguage` page becomes an offer of the device's language when
    /// that language is shipped and not the one in use (`AppLanguage.offer`),
    /// and disappears otherwise — a page offering the language the app
    /// already speaks would be a button that does nothing. Applied BEFORE
    /// `WhatsNewPolicy` decides, so a version whose only page drops out is a
    /// silent stamp, not an empty reel.
    static func resolvingOffers(
        _ pages: [WhatsNewPage], appLanguage: String, preferredLanguages: [String]
    ) -> [WhatsNewPage] {
        pages.compactMap { page in
            guard page.offer == .deviceLanguage else { return page }
            guard let code = AppLanguage.offer(current: appLanguage, preferredLanguages: preferredLanguages) else {
                return nil
            }
            var resolved = page
            resolved.offer = .appLanguage(code: code)
            return resolved
        }
    }

    /// Every page the app can show, newest first — what Réglages → Nouveautés
    /// replays, independently of what this user has already seen.
    static func allPages(
        in catalogue: [WhatsNewRelease] = releases, platform: WhatsNewPlatform = .current
    ) -> [WhatsNewPage] {
        Array(catalogue.sorted { $0.version > $1.version }.flatMap(\.pages)
            .filter { $0.platforms.contains(platform) }.prefix(maxPages))
    }
}
