import Testing
@testable import Cinemax

/// The iPad's floating top bar: which tabs are an icon alone, and where the
/// bar exists at all.
@Suite("iPad floating bar")
struct FloatingBarPolicyTests {
    @Test("Recherche and Réglages are icons where they end the menu")
    func defaultBars() {
        let icons: Set<String> = ["search", "settings"]
        #expect(FloatingBarPolicy.pinnedTabIDs(in: ["home", "movies", "series", "search", "settings"]) == icons)
        #expect(FloatingBarPolicy.pinnedTabIDs(in: ["home", "library", "livetv", "search", "settings"]) == icons)
        #expect(FloatingBarPolicy.pinnedTabIDs(in: ["home", "movies", "settings", "search"]) == icons)
    }

    @Test("A tab the user put before another keeps its title and its place")
    func customOrder() {
        #expect(FloatingBarPolicy.pinnedTabIDs(in: ["settings", "home", "search", "movies"]).isEmpty)
        #expect(FloatingBarPolicy.pinnedTabIDs(in: ["search", "home", "movies", "settings"]) == ["settings"])
        #expect(FloatingBarPolicy.pinnedTabIDs(in: ["home", "movies"]).isEmpty)
        #expect(FloatingBarPolicy.pinnedTabIDs(in: []).isEmpty)
    }

    @Test("Only an iPad at regular width has the floating bar")
    func whereItExists() {
        #expect(FloatingBarPolicy.isShown(isPad: true, isRegularWidth: true))
        #expect(!FloatingBarPolicy.isShown(isPad: true, isRegularWidth: false))
        #expect(!FloatingBarPolicy.isShown(isPad: false, isRegularWidth: true))
        #expect(!FloatingBarPolicy.isShown(isPad: false, isRegularWidth: false))
    }
}
