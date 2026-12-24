import Testing
import Foundation
@testable import Cinemax

/// Verrouille la lecture des liens entrants (#185) : le schéma `cinemax://`
/// et les Universal Links `https://<hôte>/…` mènent aux DEUX mêmes
/// destinations, et rien d'autre.
@Suite("Liens entrants — lecture")
struct DeepLinkRouteTests {

    private let undashed = "0123456789abcdef0123456789abcdef"
    private let dashed = "01234567-89ab-cdef-0123-456789abcdef"
    private let host = DeepLinkRoute.universalLinkHost

    private func route(_ s: String) -> DeepLinkRoute? {
        DeepLinkRoute.parse(URL(string: s)!, isValidItemId: AppState.isValidItemId)
    }

    @Test("Schéma custom : item et home")
    func customScheme() {
        #expect(route("cinemax://item/\(undashed)") == .item(id: undashed))
        #expect(route("cinemax://item/\(dashed)") == .item(id: dashed))
        #expect(route("cinemax://home") == .home)
    }

    @Test("Universal Link : mêmes destinations sur l'hôte déclaré")
    func universalLink() {
        #expect(route("https://\(host)/item/\(undashed)") == .item(id: undashed))
        #expect(route("https://\(host)/item/\(dashed)") == .item(id: dashed))
        #expect(route("https://\(host)/home") == .home)
    }

    /// Audit 2026-09-22 (S11) : `isHexDigit` accepte aussi les chiffres et
    /// lettres pleine chasse, qu'aucun identifiant Jellyfin ne contient.
    @Test("Un identifiant en chiffres pleine chasse est refusé")
    func fullWidthHexRefused() {
        let fullWidth = String(repeating: "０１２３４５６７８９ａｂｃｄｅｆ", count: 2)
        #expect(fullWidth.count == 32)
        #expect(AppState.isValidItemId(fullWidth) == false)
        #expect(AppState.isValidItemId(undashed))
    }

    /// Recette 2026-10-08 (M5-14) : le serveur résout le GUID nul en dossier
    /// racine « Media Folders », ouvert avec ses boutons de mutation.
    @Test("Le GUID nul est refusé, avec ou sans tirets")
    func nilGuidRefused() {
        #expect(AppState.isValidItemId(String(repeating: "0", count: 32)) == false)
        #expect(AppState.isValidItemId("00000000-0000-0000-0000-000000000000") == false)
        #expect(route("cinemax://item/" + String(repeating: "0", count: 32)) == nil)
    }

    @Test("Hôte et schéma insensibles à la casse, verbe non")
    func caseFolding() {
        #expect(route("HTTPS://\(host.uppercased())/item/\(undashed)") == .item(id: undashed))
        #expect(route("CINEMAX://home") == .home)
        #expect(route("https://\(host)/Item/\(undashed)") == nil)
    }

    @Test("Un autre hôte n'est pas un lien de l'app")
    func wrongHost() {
        #expect(route("https://example.com/item/\(undashed)") == nil)
        #expect(route("https://\(host).evil.com/item/\(undashed)") == nil)
        #expect(route("http://\(host)/item/\(undashed)") == nil)
    }

    @Test("Identifiant mal formé : rejeté sur les deux formes")
    func malformedId() {
        #expect(route("cinemax://item/../secret") == nil)
        #expect(route("cinemax://item/12345") == nil)
        #expect(route("https://\(host)/item/not-an-id") == nil)
    }

    @Test("Segments en trop, verbe inconnu, item nu : rejetés")
    func shapeMismatch() {
        #expect(route("https://\(host)/item/\(undashed)/play") == nil)
        #expect(route("https://\(host)/item") == nil)
        #expect(route("https://\(host)/play/\(undashed)") == nil)
        #expect(route("https://\(host)/") == nil)
        #expect(route("cinemax://play/\(undashed)") == nil)
    }

    @Test("Requête et fragment ignorés")
    func queryAndFragment() {
        #expect(route("https://\(host)/item/\(undashed)?utm=x#frag") == .item(id: undashed))
        #expect(route("https://\(host)/home?x=1") == .home)
    }

    // MARK: - `jellyglass://` et la mise en place de la TV (QR, lot 2)

    @Test("Les deux schémas se lisent pareil")
    func bothCustomSchemesAlike() {
        for scheme in ["cinemax", "jellyglass", "JellyGlass"] {
            #expect(route("\(scheme)://item/\(undashed)") == .item(id: undashed))
            #expect(route("\(scheme)://home") == .home)
            #expect(route("\(scheme)://live-tv-setup/\(undashed)") == .liveTvSetup(serverId: undashed))
            #expect(route("\(scheme)://live-tv-setup/\(dashed.uppercased())") == .liveTvSetup(serverId: undashed))
        }
    }

    @Test("Mise en place : identifiant seul, rien de plus")
    func liveTvSetupShape() {
        #expect(route("jellyglass://live-tv-setup") == nil)
        #expect(route("jellyglass://live-tv-setup/") == nil)
        #expect(route("jellyglass://live-tv-setup/not-an-id") == nil)
        #expect(route("jellyglass://live-tv-setup/" + String(repeating: "0", count: 32)) == nil)
        #expect(route("jellyglass://live-tv-setup/\(undashed)/add") == nil)
        // Requête et fragment ne sont jamais lus : ni adresse, ni jeton.
        #expect(route("jellyglass://live-tv-setup/\(undashed)?url=http://evil/list.m3u#x")
                == .liveTvSetup(serverId: undashed))
    }

    @Test("Le Universal Link n'a pas ce verbe")
    func noUniversalLinkForTheSetup() {
        #expect(route("https://\(host)/live-tv-setup/\(undashed)") == nil)
    }

    @Test("Le lien construit se relit, et ne porte que l'identifiant")
    func liveTvSetupRoundTrip() throws {
        for id in [undashed, dashed, dashed.uppercased()] {
            let url = try #require(DeepLinkRoute.liveTvSetupURL(serverId: id))
            #expect(url.absoluteString == "jellyglass://live-tv-setup/\(undashed)")
            #expect(route(url.absoluteString) == .liveTvSetup(serverId: undashed))
        }
        #expect(DeepLinkRoute.liveTvSetupURL(serverId: nil) == nil)
        #expect(DeepLinkRoute.liveTvSetupURL(serverId: "") == nil)
        #expect(DeepLinkRoute.liveTvSetupURL(serverId: "192.168.1.27") == nil)
    }
}
