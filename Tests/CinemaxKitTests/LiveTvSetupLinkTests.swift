import CoreImage
import Foundation
import Testing
import CinemaxKit
import JellyfinAPI
@testable import Cinemax

private typealias Arrival = LiveTvSetupLinkArrival

private let linkedId = "0123456789abcdef0123456789abcdef"
private let linkedDashed = "01234567-89AB-CDEF-0123-456789ABCDEF"
private let otherId = "ffffffffffffffffffffffffffffffff"

private func server(_ id: String, _ serverID: String?, session: Bool = true, used: TimeInterval = 0) -> Arrival.Server {
    .init(id: id, serverID: serverID, hasSession: session, lastUsedAt: Date(timeIntervalSince1970: used))
}

/// The Apple TV's setup code scanned on an iPhone / iPad: what it comes to.
@Suite("Live TV setup link — decision")
struct LiveTvSetupLinkDecisionTests {
    private func decide(
        signedIn: Bool = true, active: String? = linkedId, canManage: Bool? = true,
        others: [Arrival.Server] = [], assistantOpen: Bool = false
    ) -> Arrival.Decision {
        Arrival.decision(.init(linked: linkedId, isSignedIn: signedIn, active: active, canManage: canManage,
                               others: others, isAssistantOpen: assistantOpen))
    }

    @Test func theActiveServersManagerGoesToTheSetup() {
        #expect(decide() == .open)
        #expect(decide(active: linkedDashed) == .open)
    }

    @Test func anOpenAssistantIsLeftAlone() {
        #expect(decide(assistantOpen: true) == .stay)
        // …only by its own server's code.
        #expect(decide(active: otherId, others: [server("b", linkedId)], assistantOpen: true) == .askToSwitch(to: "b"))
    }

    @Test func unknownRightsAreReadNeverGuessed() {
        #expect(decide(canManage: nil) == .refreshAccount)
        #expect(decide(canManage: false) == .notManager)
        // An account without the right, whatever else is registered: no switch.
        #expect(decide(canManage: false, others: [server("b", linkedId)]) == .notManager)
    }

    @Test func anUnknownActiveServerIsReadNeverGuessed() {
        #expect(decide(active: nil) == .learnActiveServer)
        #expect(decide(active: "") == .learnActiveServer)
        #expect(decide(active: nil, others: [server("b", linkedId)]) == .learnActiveServer)
    }

    @Test func anotherKnownServerIsAskedFor() {
        #expect(decide(active: otherId, others: [server("b", linkedDashed)]) == .askToSwitch(to: "b"))
        // Its rights are read after the switch, not before.
        #expect(decide(active: otherId, canManage: false, others: [server("b", linkedId)]) == .askToSwitch(to: "b"))
    }

    /// Review focus 2: the LAN and the public address of ONE server.
    @Test func twoEntriesOfTheSameServer() {
        // The active one wins: nothing to ask.
        #expect(decide(others: [server("lan", linkedId, used: 99)]) == .open)
        // Neither active: the last one used with a session.
        let entries = [server("old", linkedId, used: 1), server("new", linkedDashed, used: 5),
                       server("out", linkedId, session: false, used: 9)]
        #expect(decide(active: otherId, others: entries) == .askToSwitch(to: "new"))
        #expect(decide(active: otherId, others: entries.reversed()) == .askToSwitch(to: "new"))
    }

    /// Review focus 3: a forged code, or one of a server signed out of.
    @Test func anythingElseOnlyGetsAMessage() {
        #expect(decide(active: otherId) == .signInFirst)
        #expect(decide(active: otherId, others: [server("b", linkedId, session: false)]) == .signInFirst)
        #expect(decide(active: otherId, others: [server("b", nil), server("c", otherId)]) == .signInFirst)
        #expect(decide(signedIn: false) == .signInFirst)
        #expect(decide(signedIn: false, active: nil, canManage: nil, others: [server("b", linkedId)]) == .signInFirst)
    }
}

/// The run around the decision: what is missing is read once, and the scan
/// belongs to the session it started in.
@MainActor
@Suite("Live TV setup link — run")
struct LiveTvSetupLinkRunTests {
    private let loc = LocalizationManager()

    @MainActor private final class Log {
        var opened = 0
        var asked: [String] = []
        var refreshed = 0
    }

    private func makeApp(serverID: String? = linkedId, admin: Bool? = true) throws -> AppState {
        let active = ServerEntry(id: "a", name: "A", url: URL(string: "https://a.local")!, serverID: serverID,
                                 accessToken: "tok", userId: "u1")
        let other = ServerEntry(id: "b", name: "B", url: URL(string: "https://b.local")!, serverID: otherId,
                                accessToken: "tok", userId: "u2")
        let keychain = MockKeychain()
        try keychain.saveServers([active, other])
        keychain.saveActiveServerId("a")
        let app = AppState(apiClient: MockAPIClient(), keychain: keychain)
        app.settingsDefaults = .isolatedForTesting()
        app.loadServersFromKeychain()
        app.serverURL = active.url
        app.isAuthenticated = true
        app.currentUserId = "u1"
        if let admin { app.currentUser = user("u1", admin: admin) }
        return app
    }

    private func user(_ id: String, admin: Bool) -> UserDto {
        var policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
        policy.isAdministrator = admin
        policy.enableLiveTvManagement = admin
        var user = UserDto()
        user.id = id
        user.policy = policy
        return user
    }

    private func scan(_ id: String, _ app: AppState, _ log: Log, toasts: ToastCenter,
                      nav: SettingsNavCoordinator = .init(), refresh: @escaping @MainActor () async -> Void = {}) async {
        await LiveTvSetupLinkRun(
            appState: app, settingsNav: nav, toasts: toasts, loc: loc,
            refreshAccount: { log.refreshed += 1; await refresh() },
            ask: { log.asked.append($0.id) }, open: { log.opened += 1 }
        ).run(id)
    }

    @Test func aManagerGoesStraightToTheSetup() async throws {
        let app = try makeApp(), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts)
        #expect(log.opened == 1)
        #expect(log.refreshed == 0)
        #expect(toasts.current == nil)
    }

    /// A cold launch: the account's rights arrive after the scan.
    @Test func rightsNotReadYetAreWaitedFor() async throws {
        let app = try makeApp(admin: nil), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts) { app.currentUser = user("u1", admin: true) }
        #expect(log.refreshed == 1)
        #expect(log.opened == 1)
    }

    /// Offline: said now — never an assistant opening by itself minutes later.
    @Test func rightsThatCannotBeReadEndTheScan() async throws {
        let app = try makeApp(admin: nil), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts)
        #expect(log.refreshed == 1)
        #expect(log.opened == 0)
        #expect(toasts.current?.title == loc.localized("error.network"))
    }

    @Test func anotherAccountMeanwhileEndsTheScanInSilence() async throws {
        let app = try makeApp(admin: nil), log = Log(), toasts = ToastCenter()
        await scan(linkedId, app, log, toasts: toasts) {
            app.currentUserId = "u3"
            app.currentUser = user("u3", admin: true)
        }
        #expect(log.opened == 0)
        #expect(toasts.current == nil)
    }

    @Test func aMissingServerIdIsLearntOnceAndKept() async throws {
        let app = try makeApp(serverID: nil), log = Log(), toasts = ToastCenter()
        app.publicPing = { _ in .online(name: "A", version: "10.11.0", serverID: linkedDashed) }
        await scan(linkedId, app, log, toasts: toasts)
        #expect(log.opened == 1)
        #expect(app.servers.first { $0.id == "a" }?.serverID == linkedDashed)

        let deaf = try makeApp(serverID: nil)
        deaf.publicPing = { _ in .offline }
        await scan(linkedId, deaf, log, toasts: toasts)
        #expect(log.opened == 1)
        #expect(log.asked.isEmpty)
        #expect(toasts.current?.title == loc.localized("error.network"))
    }

    @Test func refusalsAreSentences() async throws {
        let log = Log(), toasts = ToastCenter()
        await scan(linkedId, try makeApp(admin: false), log, toasts: toasts)
        #expect(toasts.current?.title == loc.localized("liveTvLink.notManager"))
        await scan(String(repeating: "a", count: 32), try makeApp(), log, toasts: toasts)
        #expect(toasts.current?.title == loc.localized("liveTvLink.signInFirst"))
        #expect(log.opened == 0)
        #expect(log.asked.isEmpty)
    }

    @Test func anotherServerIsOnlyAskedFor() async throws {
        let app = try makeApp(), log = Log(), toasts = ToastCenter()
        await scan(otherId, app, log, toasts: toasts)
        #expect(log.asked == ["b"])
        #expect(log.opened == 0)
        #expect(app.activeServerId == "a")
    }

    #if os(iOS)
    @Test func theLinkIsKeptForTheRootAndEachScanIsNew() throws {
        let app = try makeApp()
        let url = try #require(DeepLinkRoute.liveTvSetupURL(serverId: linkedDashed))
        app.handleDeepLink(url)
        let first = try #require(app.pendingLiveTvSetupLink)
        #expect(first.serverId == linkedId)
        app.handleDeepLink(url)
        #expect(app.pendingLiveTvSetupLink != first)
        #expect(app.pendingDeepLinkItemId == nil)
        #expect(app.pendingDeepLinkTabId == nil)
    }
    #else
    @Test func theAppleTVDoesNothingWithTheLink() throws {
        let app = try makeApp()
        app.handleDeepLink(try #require(DeepLinkRoute.liveTvSetupURL(serverId: linkedId)))
        #expect(app.pendingLiveTvSetupLink == nil)
        #expect(app.pendingDeepLinkTabId == nil)
    }
    #endif
}

/// The code the Apple TV shows: read back by the system's own detector, at
/// its size and at a third of it (a phone far from the TV).
@Suite("Live TV setup link — QR code")
struct LiveTvSetupQRCodeTests {
    private let payload = "jellyglass://live-tv-setup/\(linkedId)"

    private func decoded(_ image: CGImage, scale: CGFloat = 1) -> [String] {
        let ciImage = CIImage(cgImage: image).transformed(by: .init(scaleX: scale, y: scale))
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: ciImage) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    @Test func itReadsBackAtItsSizeAndFarAway() throws {
        #expect(DeepLinkRoute.liveTvSetupURL(serverId: linkedId)?.absoluteString == payload)
        let image = try #require(QRCodeImage.make(payload, pixelsPerModule: 24))
        #expect(decoded(image) == [payload])
        #expect(decoded(image, scale: 1.0 / 3) == [payload])
    }

    /// Whole pixels per module, the 4-module quiet zone white all around.
    @Test func itsGeometry() throws {
        let modules = try #require(QRCodeImage.modules(payload))
        #expect(modules.count == 33)
        #expect(modules.allSatisfy { $0.count == 33 })
        // The corner patterns: 7 dark modules along the first row, then light.
        #expect(modules[0][0..<7].allSatisfy { $0 })
        #expect(!modules[0][7])
        // None at the bottom right: the code is neither flipped nor turned.
        #expect(!(modules[32][26..<33].allSatisfy { $0 }))
        let image = try #require(QRCodeImage.make(payload, pixelsPerModule: 24))
        #expect(image.width == (33 + 2 * QRCodeImage.quietZone) * 24)
        #expect(image.height == image.width)
        let data = try #require(image.dataProvider?.data as Data?)
        let quiet = QRCodeImage.quietZone * 24
        #expect(data.prefix(quiet * image.bytesPerRow).allSatisfy { $0 == 255 })
        #expect(data[quiet * image.bytesPerRow + quiet] == 0)
        #expect(Set(data).isSubset(of: [0, 255]))
    }
}
