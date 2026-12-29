import Testing
import Foundation
@testable import CinemaxKit

/// Locks the shared-session contract that three intentionally un-deduplicated
/// copies of the shape must agree on:
///   • the app — CinemaxKit `ExtensionSessionBridge.Session` (the publisher);
///   • the iOS widget — `Widgets/CinemaxWidget/JellyfinLite.Session`;
///   • the tvOS Top Shelf — `TopShelf/CinemaxTopShelf/ShelfLoader.Session`.
///
/// The two extensions deliberately don't link CinemaxKit (widget memory budget),
/// so they re-declare the Keychain item identifiers and the JSON shape by hand.
/// A rename or recoding on the CinemaxKit side would silently break them at
/// runtime — the extension would read `nil` and fall back to its signed-out
/// state — with no compiler error to catch it. These assertions fail the moment
/// the publisher drifts, pointing the author at the two copies to update.
@Suite("Extension session contract")
struct ExtensionSessionContractTests {

    @Test("Legacy App Group constants still name the scrub target")
    func legacyScrubConstantsMatch() {
        // These two are NO LONGER part of the extension contract — the
        // extensions read the Keychain only (see the suite/test below). They
        // survive because `ExtensionSessionBridge.publish` uses them to delete
        // the legacy (1.0.3–1.0.6) plaintext copy of the token from the App Group
        // container on upgraded installs. Change either literal and the scrub
        // silently stops finding that blob, leaving the token in cleartext
        // forever — so they stay locked here.
        #expect(ExtensionSessionBridge.appGroupId == "group.com.cinemax.shared")
        #expect(ExtensionSessionBridge.sessionKey == "extension.session")
    }

    @Test("Keychain item identifiers match the extension copies")
    func keychainContractMatches() {
        // The shared-Keychain read in JellyfinLite.swift / ContentProvider.swift
        // hardcodes these three literals (the extensions can't link CinemaxKit).
        // Locking the CinemaxKit side fails the build if the contract drifts —
        // the only guard, since the round-trip test is skipped on unsigned CI.
        // Mirror of `kSecAttrService` / `kSecAttrAccount` / access-group suffix.
        #expect(KeychainService.serviceName == "com.cinemax.jellyfin")
        #expect(KeychainService.sharedSessionAccount == "extension_session")
        #expect(KeychainService.sharedAccessGroupSuffix == "com.cinemax.shared")
    }

    @Test("Session encodes to exactly the keys the extensions decode")
    func jsonKeysMatch() throws {
        let session = ExtensionSessionBridge.Session(
            serverURL: URL(string: "https://jelly.example.com")!,
            accessToken: "tok-123",
            userId: "user-abc"
        )
        let data = try JSONEncoder().encode(session)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        // The widget / Top Shelf `Session` structs declare exactly these three
        // stored properties with default (property-name) coding keys.
        #expect(Set(object.keys) == ["serverURL", "accessToken", "userId"])
    }

    @Test("A payload in the extensions' wire shape decodes back into Session")
    func decodesExtensionWireShape() throws {
        // The exact byte shape an extension reads from the Keychain group.
        let json = Data("""
        {"serverURL":"https://jelly.example.com","accessToken":"tok-123","userId":"user-abc"}
        """.utf8)
        let session = try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: json)
        #expect(session.serverURL == URL(string: "https://jelly.example.com"))
        #expect(session.accessToken == "tok-123")
        #expect(session.userId == "user-abc")
        // A blob written before the parental cap existed must decode, with the
        // cap absent rather than the whole decode failing — that is what keeps an
        // upgraded install's widget working until the app next publishes (#230).
        #expect(session.maxContentAge == nil)
    }

    @Test("Le plafond parental fait l'aller-retour et n'ajoute qu'une clé")
    func parentalCapRoundTrips() throws {
        let capped = ExtensionSessionBridge.Session(
            serverURL: URL(string: "https://jelly.example.com")!,
            accessToken: "tok-123",
            userId: "user-abc",
            maxContentAge: 12
        )
        let data = try JSONEncoder().encode(capped)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        // Les trois clés historiques restent présentes : les extensions les
        // décodent en non-optionnel, donc en perdre une les casserait toutes.
        #expect(Set(["serverURL", "accessToken", "userId"]).isSubset(of: Set(object.keys)))
        #expect(object.keys.contains("maxContentAge"))
        let back = try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: data)
        #expect(back.maxContentAge == 12)
    }

    /// Lot 6 (2026-09-25) : l'empreinte approuvée d'un serveur auto-signé
    /// voyage avec la session, les épingles vivant dans le groupe privé de l'app.
    @Test("L'empreinte approuvée fait l'aller-retour, absente par défaut")
    func pinnedCertificateRoundTrips() throws {
        let pinned = ExtensionSessionBridge.Session(
            serverURL: URL(string: "https://nas.local")!, accessToken: "t", userId: "u",
            pinnedCertificateSHA256: "ab12")
        let data = try JSONEncoder().encode(pinned)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["pinnedCertificateSHA256"] as? String == "ab12")
        #expect(try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: data).pinnedCertificateSHA256 == "ab12")
        // Un blob d'avant ce champ se décode, sans épingle.
        let legacy = Data(#"{"serverURL":"https://nas.local","accessToken":"t","userId":"u","maxContentAge":12}"#.utf8)
        #expect(try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: legacy).pinnedCertificateSHA256 == nil)
    }

    /// Adresse locale (2026-11-09) : l'adresse LAN, l'`Id` Jellyfin et
    /// l'empreinte du certificat LAN voyagent avec la session. Les trois copies
    /// décodent par NOM de propriété : ces trois chaînes exactes sont le contrat.
    @Test("L'adresse locale, l'Id serveur et l'épingle LAN font l'aller-retour")
    func blobCarriesLocalAddress() throws {
        let session = ExtensionSessionBridge.Session(
            serverURL: URL(string: "https://jelly.example.com")!, accessToken: "t", userId: "u",
            localServerURL: URL(string: "https://192.168.1.10:8920")!,
            serverID: "S",
            localPinnedCertificateSHA256: "cd34")
        let data = try JSONEncoder().encode(session)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["localServerURL"] as? String == "https://192.168.1.10:8920")
        #expect(object["serverID"] as? String == "S")
        #expect(object["localPinnedCertificateSHA256"] as? String == "cd34")
        // The exact wire shape an extension reads back.
        let wire = Data("""
        {"serverURL":"https://jelly.example.com","accessToken":"t","userId":"u",\
        "localServerURL":"https://192.168.1.10:8920","serverID":"S","localPinnedCertificateSHA256":"cd34"}
        """.utf8)
        let back = try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: wire)
        #expect(back == session)
    }

    @Test("Un blob d'avant l'adresse locale se décode, les trois champs absents")
    func oldBlobDecodes() throws {
        let legacy = Data("""
        {"serverURL":"https://jelly.example.com","accessToken":"t","userId":"u","maxContentAge":12,"pinnedCertificateSHA256":"ab12"}
        """.utf8)
        let session = try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: legacy)
        #expect(session.localServerURL == nil)
        #expect(session.serverID == nil)
        #expect(session.localPinnedCertificateSHA256 == nil)
        #expect(session.pinnedCertificateSHA256 == "ab12")
    }

    /// « Masquer les spoilers » (2026-12-30) : le réglage est privé à l'app, les
    /// extensions ne le connaissent que par la session.
    @Test("« Masquer les spoilers » voyage avec la session, absent d'un ancien blob")
    func hiddenSpoilersRoundTrip() throws {
        func session(_ hides: Bool?) throws -> ExtensionSessionBridge.Session {
            .init(serverURL: try #require(URL(string: "https://jelly.example.com")), accessToken: "t", userId: "u", hidesSpoilers: hides)
        }
        let data = try JSONEncoder().encode(session(true))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["hidesSpoilers"] as? Bool == true)
        #expect(try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: data) == session(true))
        let legacy = Data(#"{"serverURL":"https://jelly.example.com","accessToken":"t","userId":"u","maxContentAge":12}"#.utf8)
        #expect(try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: legacy).hidesSpoilers == nil)
        // The setting alone is a new session to publish: the shelf and the widgets redraw.
        #expect(!ExtensionSessionBridge.isCurrent(session: try session(false), keychainData: data))
    }

    @Test("La forme de fil AVEC plafond se décode telle que les extensions la lisent")
    func decodesWireShapeWithCap() throws {
        let json = Data("""
        {"serverURL":"https://jelly.example.com","accessToken":"tok-123","userId":"user-abc","maxContentAge":16}
        """.utf8)
        let session = try JSONDecoder().decode(ExtensionSessionBridge.Session.self, from: json)
        #expect(session.maxContentAge == 16)
    }

    /// Verrouille la table classification → âge. Depuis le lot 7 (Q9), c'est
    /// UN seul fichier source, `ContentRatingClassifier.swift`, compilé dans le
    /// paquet ET dans le widget et le Top Shelf (listé dans leurs `sources`) : ces
    /// verdicts sont ceux des trois binaires. Il y avait trois copies à la main,
    /// que ce test ne pouvait verrouiller que côté app.
    @Test("Verdicts du plafond parental, communs aux trois binaires", arguments: [
        // (classification, plafond, doit passer)
        ("TV-MA", 12, false),
        ("PG-13", 12, false),
        ("PG", 12, true),
        ("-18", 16, false),
        ("-12", 16, true),
        ("FSK-16", 16, true),
        ("TOUS PUBLICS", 10, true),
        // Formes réelles hors table (audit 2026-09-22) : préfixe pays du
        // fournisseur TMDb, âge nu, suffixe « + ».
        ("FR-16", 12, false),
        ("FR-12", 12, true),
        ("16", 12, false),
        ("12+", 12, true),
        ("18+", 16, false),
        ("Germany: FSK-18", 16, false),
        ("Rated R", 16, false),
        ("G", 10, true),
        // Absente ou inconnue ⇒ passe : un épisode hérite sa classification de
        // sa série et arrive `nil`, donc filtrer sur une donnée manquante
        // viderait la plupart des catalogues.
        ("", 10, true),
        ("CLASSIFICATION-INCONNUE", 10, true)
    ])
    func parentalCapVerdicts(_ rating: String, _ maxAge: Int, _ shouldPass: Bool) {
        #expect(ContentRatingClassifier.passes(rating: rating.isEmpty ? nil : rating, maxAge: maxAge) == shouldPass)
    }

    @Test("Un plafond nul ou absent laisse tout passer")
    func zeroCapPassesEverything() {
        #expect(ContentRatingClassifier.passes(rating: "NC-17", maxAge: 0))
        #expect(ContentRatingClassifier.passes(rating: "TV-MA", maxAge: 0))
    }

    // Only runs where the shared access group resolves — i.e. a signed context
    // with a team prefix. Unsigned CI runners expand `$(AppIdentifierPrefix)` to
    // empty, so `sharedAccessGroup` is nil and the test is SKIPPED (not failed):
    // the Keychain mechanism is build-verified there, and the real proof is the
    // local + on-device round-trip.
    @Test(
        "Shared session round-trips through the Keychain access group",
        .enabled(if: KeychainService.sharedAccessGroup != nil)
    )
    func sharedSessionRoundTrips() {
        #expect(KeychainService.sharedAccessGroup?.hasSuffix("com.cinemax.shared") == true)

        let keychain = KeychainService()
        let payload = Data("shared-session-payload".utf8)
        // The test host IS the app: on a signed device this item is the
        // widget's and the Top Shelf's live session. Put it back afterwards,
        // or every local test run signs both extensions out (audit
        // 2026-09-22, T4).
        let original = keychain.readSharedSession()
        defer {
            if let original { keychain.saveSharedSession(original) } else { keychain.deleteSharedSession() }
        }

        keychain.deleteSharedSession()       // clean slate
        keychain.saveSharedSession(payload)
        #expect(keychain.readSharedSession() == payload)

        keychain.deleteSharedSession()
        #expect(keychain.readSharedSession() == nil)
    }
}

/// Locks the pure equivalence decision `ExtensionSessionBridge.publish` uses to
/// skip a redundant Keychain write + WidgetCenter/Top Shelf poke when nothing
/// actually changed since the last publish. Only the decision is tested here —
/// never the WidgetCenter/Top Shelf side effects.
///
/// The decision is Keychain-only: the legacy plaintext App Group copy is no
/// longer an input (it used to force a republish whenever it went missing, to
/// keep the dual-write in step). It's scrubbed unconditionally ahead of this
/// check and never rewritten, so it can neither suppress nor trigger a publish.
@Suite("Extension session republish skip decision")
struct ExtensionSessionSkipDecisionTests {
    let session = ExtensionSessionBridge.Session(
        serverURL: URL(string: "https://jelly.example.com")!,
        accessToken: "tok-123",
        userId: "user-abc"
    )

    /// Audit 2026-09-22 (S8) : le mémo était posé AVANT l'écriture. Une
    /// écriture ratée était alors sautée par toutes les publications suivantes
    /// du même état, et un effacement raté à la déconnexion laissait l'ancien
    /// jeton au widget jusqu'à la fin du processus.
    @Test("A failed write leaves no memo; a successful one memoises what was written")
    func memoOnlyAfterSuccessfulWrite() {
        let session = ExtensionSessionBridge.Session(
            serverURL: URL(string: "https://jf.example")!, accessToken: "tok", userId: "u1", maxContentAge: 12)
        #expect(ExtensionSessionBridge.memoAfterWrite(of: session, succeeded: false) == nil)
        #expect(ExtensionSessionBridge.memoAfterWrite(of: nil, succeeded: false) == nil)
        #expect(ExtensionSessionBridge.memoAfterWrite(of: session, succeeded: true)?.value == session)
        let cleared = ExtensionSessionBridge.memoAfterWrite(of: nil, succeeded: true)
        #expect(cleared != nil && cleared?.value == nil, "a successful clear is remembered as « cleared »")
    }

    @Test("Keychain blob matches ⇒ current, skip publish")
    func matchingKeychainBlobSkips() throws {
        let data = try JSONEncoder().encode(session)
        #expect(ExtensionSessionBridge.isCurrent(session: session, keychainData: data))
    }

    @Test("Token changed ⇒ not current, must publish")
    func tokenChangedPublishes() throws {
        let data = try JSONEncoder().encode(session)
        let changed = ExtensionSessionBridge.Session(
            serverURL: session.serverURL,
            accessToken: "tok-456",
            userId: session.userId
        )
        #expect(!ExtensionSessionBridge.isCurrent(session: changed, keychainData: data))
    }

    @Test("Keychain copy missing ⇒ must publish")
    func missingKeychainPublishes() {
        #expect(!ExtensionSessionBridge.isCurrent(session: session, keychainData: nil))
    }

    @Test("Corrupt/undecodable Keychain blob ⇒ treated as changed, must publish")
    func corruptKeychainPublishes() {
        let corrupt = Data("not json".utf8)
        #expect(!ExtensionSessionBridge.isCurrent(session: session, keychainData: corrupt))
    }

    @Test("Keychain already empty while clearing ⇒ current, skip publish")
    func emptyKeychainClearSkips() {
        #expect(ExtensionSessionBridge.isCurrent(session: nil, keychainData: nil))
    }

    @Test("A stale Keychain blob while clearing ⇒ must publish")
    func staleKeychainClearPublishes() throws {
        let data = try JSONEncoder().encode(session)
        #expect(!ExtensionSessionBridge.isCurrent(session: nil, keychainData: data))
    }
}

/// Audit 2026-09-22 (S1) : les éléments « privés » atterrissaient dans le groupe
/// partagé avec les extensions. La migration déplace exactement cette liste —
/// elle doit couvrir tout ce que l'app stocke, SAUF la session partagée.
/// Audit S1 : le déplacement vers le groupe privé ne se vérifie que sur un
/// build signé ; la lecture de l'emplacement, elle, est pure.
@Suite("Keychain — emplacement d'un élément privé")
struct KeychainPlacementTests {
    private let priv = "TEAM.com.cinemax.ios"
    private let shared = "TEAM.com.cinemax.shared"

    @Test("Privé, partagé, absent, non signé")
    func placements() {
        #expect(KeychainService.placement(ofGroups: [priv], privateGroup: priv, sharedGroup: shared) == .privateGroup)
        #expect(KeychainService.placement(ofGroups: [shared], privateGroup: priv, sharedGroup: shared) == .sharedGroup)
        #expect(KeychainService.placement(ofGroups: [priv, shared], privateGroup: priv, sharedGroup: shared) == .sharedGroup,
                "une copie restée dans le groupe partagé est LE défaut")
        #expect(KeychainService.placement(ofGroups: [], privateGroup: priv, sharedGroup: shared) == .absent)
        #expect(KeychainService.placement(ofGroups: ["X.other"], privateGroup: priv, sharedGroup: shared) == .other)
        #expect(KeychainService.placement(ofGroups: [priv], privateGroup: nil, sharedGroup: nil) == .unsigned)
    }
}

@Suite("Keychain private accounts")
struct KeychainPrivateAccountsTests {
    @Test("Every app-private account migrates; the shared session never does")
    func privateAccountsCoverEverythingButTheSharedSession() {
        let accounts = Set(KeychainService.privateAccounts)
        #expect(!accounts.contains(KeychainService.sharedSessionAccount))
        for account in [
            "access_token", "server_url", "user_session", "device_id",
            KeychainService.serversAccount, KeychainService.activeServerIdAccount,
            KeychainService.trustedCertificatesAccount, KeychainService.parentalLockAccount,
            KeychainService.earlyAdopterAccount,
        ] {
            #expect(accounts.contains(account), "\(account) must leave the shared group")
        }
    }
}
