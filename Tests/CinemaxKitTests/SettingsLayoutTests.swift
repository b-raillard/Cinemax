import CoreGraphics
import Foundation
import Testing
@testable import Cinemax

@Suite("Settings layout")
@MainActor
struct SettingsLayoutTests {

    @Test("two columns need a regular width AND room for both, whatever the device")
    func twoColumns() {
        #expect(!SettingsLayoutPolicy.usesTwoColumns(width: 402, isRegular: false))
        #expect(!SettingsLayoutPolicy.usesTwoColumns(width: 590, isRegular: true))
        #expect(SettingsLayoutPolicy.usesTwoColumns(width: 680, isRegular: true))
        #expect(SettingsLayoutPolicy.usesTwoColumns(width: 1366, isRegular: true))
        // A landscape iPhone: wide, but very short.
        #expect(!SettingsLayoutPolicy.usesTwoColumns(width: 874, isRegular: false))
        // A landscape Pro Max is just as short, but the system calls it regular.
        #expect(SettingsLayoutPolicy.usesTwoColumns(width: 956, isRegular: true))
    }

    @Test("the list keeps 270 to 320 pt")
    func sidebar() {
        #expect(SettingsLayoutPolicy.sidebarWidth(for: 680) == 270)
        #expect(SettingsLayoutPolicy.sidebarWidth(for: 1000) == 300)
        #expect(SettingsLayoutPolicy.sidebarWidth(for: 1366) == 320)
    }

    @Test("every listed category is in exactly one set, « Compte » being the card above them",
          arguments: [true, false], [true, false])
    func groupsCoverEveryCategory(isAdmin: Bool, extras: Bool) {
        let visible = SettingsCategory.visibleCases(isAdmin: isAdmin, isTVOS: false, showsDebug: extras,
                                                    showsRequests: extras, showsLiveTV: extras)
        let grouped = SettingsListGroups.groups(of: visible).flatMap { $0 }
        #expect(grouped.count == Set(grouped).count)
        #expect(Set(grouped).union([.account]) == Set(visible))
        #expect(!SettingsListGroups.groups(of: visible).contains { $0.isEmpty })
    }

    #if os(iOS)
    @Test("side by side nothing is pushed, and taking the pushed page away keeps the selection")
    func columnsPushNothing() {
        let nav = SettingsNavCoordinator()
        nav.pageDidAppear()
        nav.open(.interface)
        nav.pushedInterfaceSub = .homePage
        #expect(nav.pushedCategory == .interface)
        #expect(nav.selectedInterfaceSub == .homePage)

        nav.setTwoColumns(true)
        #expect(nav.pushedCategory == nil)
        #expect(nav.pushedInterfaceSub == nil)
        // What SwiftUI writes as it pops the page the wide window replaced.
        nav.pushedInterfaceSub = nil
        nav.pushedCategory = nil
        #expect(nav.selectedCategory == .interface)
        #expect(nav.selectedInterfaceSub == .homePage)

        nav.setTwoColumns(false)
        #expect(nav.pushedCategory == .interface)
        #expect(nav.pushedInterfaceSub == .homePage)
    }

    @Test("a link that opens Réglages for the first time pushes nothing before the page has appeared")
    func nothingPushedBeforeThePageAppears() {
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = .liveTV
        #expect(nav.pushedCategory == nil)
        nav.pushedCategory = nil
        #expect(nav.selectedCategory == .liveTV)

        nav.pageDidAppear()
        #expect(nav.pushedCategory == .liveTV)
    }

    @Test("back from an Interface sub-page is the Interface page, not the list")
    func backFromASubPage() {
        let nav = SettingsNavCoordinator()
        nav.pageDidAppear()
        nav.open(.interface)
        nav.pushedInterfaceSub = .homePage
        nav.pushedInterfaceSub = nil
        #expect(nav.pushedCategory == .interface)
    }
    #endif

    @Test("a category picked again opens on its first page")
    func openResetsTheSubPage() {
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = .interface
        nav.selectedInterfaceSub = .library
        #if os(iOS)
        nav.open(.interface)
        #expect(nav.selectedInterfaceSub == nil)
        #endif
        #expect(nav.selectedCategory == .interface)
    }

    @Test("a sub-page of Interface never outlives Interface")
    func subPageLeavesWithItsCategory() {
        let nav = SettingsNavCoordinator()
        nav.selectedInterfaceSub = .library
        nav.categoryDidChange(to: .interface)
        #expect(nav.selectedInterfaceSub == .library)
        nav.categoryDidChange(to: .playback)
        #expect(nav.selectedInterfaceSub == nil)
    }
}

#if os(iOS)
/// One and two columns draw the same page as two different views: folding the
/// phone sent it back to its top.
@MainActor
@Suite("Settings page scroll across a fold")
struct SettingsPageScrollTests {
    @Test("the open page takes its place over once, in both directions")
    func carriedOnce() {
        let nav = SettingsNavCoordinator()
        nav.setTwoColumns(true)
        nav.selectedCategory = .playback
        nav.pageScrolled(SettingsCategory.playback.rawValue, to: 240)
        nav.setTwoColumns(true)
        #expect(nav.takeCarriedScroll(for: SettingsCategory.playback.rawValue) == nil, "no change, nothing carried")
        nav.setTwoColumns(false)
        #expect(nav.takeCarriedScroll(for: SettingsCategory.playback.rawValue) == 240)
        #expect(nav.takeCarriedScroll(for: SettingsCategory.playback.rawValue) == nil, "opened again, it starts at its top")
        nav.pageScrolled(SettingsCategory.playback.rawValue, to: 90)
        nav.setTwoColumns(true)
        #expect(nav.takeCarriedScroll(for: SettingsCategory.playback.rawValue) == 90)
    }

    @Test("the page shown by default, another page and a page left behind carry nothing")
    func onlyTheOpenPage() {
        let nav = SettingsNavCoordinator()
        nav.setTwoColumns(true)
        nav.pageScrolled(SettingsCategory.appearance.rawValue, to: 120)
        nav.setTwoColumns(false)
        #expect(nav.takeCarriedScroll(for: SettingsCategory.appearance.rawValue) == nil)

        // « Page d'accueil » scrolled, then « Menu principal », which does not report.
        nav.selectedCategory = .interface
        nav.selectedInterfaceSub = .homePage
        nav.pageScrolled(InterfaceSubcategory.homePage.rawValue, to: 120)
        nav.selectedInterfaceSub = .menu
        nav.setTwoColumns(true)
        #expect(nav.takeCarriedScroll(for: InterfaceSubcategory.homePage.rawValue) == nil)

        nav.selectedInterfaceSub = .homePage
        nav.pageScrolled(InterfaceSubcategory.homePage.rawValue, to: 60)
        nav.setTwoColumns(false)
        nav.categoryDidChange(to: .playback)
        #expect(nav.takeCarriedScroll(for: InterfaceSubcategory.homePage.rawValue) == nil)
    }
}
#endif

/// The left half of Réglages on Apple TV: a row with no text shows its raw key.
@Suite("Settings explanations")
struct SettingsHelpTests {
    /// Every row's id (`SettingsToggleRow.id`, `SettingsHelp.text(_:_:)`).
    static let rows = [
        "theme", "accentColor", "appIcon", "language", "motion", "seasonalTheme", "seasonalAmbiance", "seasonalRow",
        "fontSize", "sleepTimer", "libraryLayout", "dimUnfocusedPosters", "genres",
        "4k", "autoPlayNext", "autoSkipIntro", "autoSkipCredits", "autoSkipRecap", "remoteControl",
        "audioLanguage", "subtitleLanguage", "subtitleMode",
        "homeContinueWatching", "homeNextUp", "homeRecentlyAdded", "homeFavorites", "homePlaylists", "homeCollections",
        "homeUpcoming", "homeUpcoming.followed", "homeUpcoming.needsSeerr", "homeUpcoming.server", "homeUpcomingScope",
        "homeBecauseYouWatched", "homeGenreRows", "homeWatchingNow",
        "detailQualityBadges", "detailTrailerButton", "detailHideSpoilers",
        "liveTvFavourites", "liveTvSources",
        "profiles", "switchAccount", "profile", "favorites", "watchedHistory", "privacySecurity", "quickConnect", "logout",
        "refreshConnection", "servers", "discover", "whatsNew",
        "menuHub", "menuMode", "menuKind", "menuRefresh", "menuEntry", "menuUp", "menuDown", "menuReset",
        "about", "licenses", "debugTool"
    ]

    @Test("every category, page and row says what it does", arguments: ["fr", "en", "de"])
    func everyRowIsExplained(lang: String) throws {
        let path = try #require(Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil,
                                                 forLocalization: lang))
        let table = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
        let keys = Self.rows.map { SettingsHelp.key($0) } + SettingsCategory.allCases.map { SettingsHelp.key($0) }
            + InterfaceSubcategory.allCases.map { SettingsHelp.key($0) }
        for key in keys {
            #expect(table[key]?.isEmpty == false, "\(key) (\(lang))")
        }
        #expect(SettingsHelp.key(toggle: "debugSeason.halloween") == SettingsHelp.key("debugTool"))
    }
}
