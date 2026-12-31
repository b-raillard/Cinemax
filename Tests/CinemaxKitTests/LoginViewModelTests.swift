import CoreImage
import Testing
import Foundation
import CinemaxKit
@testable import Cinemax

@MainActor
@Suite("LoginViewModel")
struct LoginViewModelTests {

    private func makeAppState(api: MockAPIClient = MockAPIClient(), keychain: MockKeychain = MockKeychain()) -> AppState {
        AppState(apiClient: api, keychain: keychain)
    }

    // MARK: - Input validation

    @Test("Empty username shows error and skips network call")
    func emptyUsernameShowsError() async {
        let api = MockAPIClient()
        let vm = LoginViewModel()
        vm.username = "   "
        vm.password = "secret"

        await vm.authenticate(using: makeAppState(api: api), loc: LocalizationManager())

        #expect(vm.errorMessage != nil)
        #expect(!api.authenticateCalled)
        #expect(!vm.isAuthenticating)
    }

    // MARK: - Success path

    @Test("Successful auth saves token to keychain and triggers showSuccess")
    func successfulAuthSavesToken() async {
        let api = MockAPIClient()
        api.stubbedSession = UserSession(userID: "u1", username: "Alice", accessToken: "tok42", serverID: "s1")
        let keychain = MockKeychain()
        let appState = makeAppState(api: api, keychain: keychain)
        let vm = LoginViewModel()
        vm.username = "Alice"
        vm.password = "password"

        // Run without awaiting the success dwell to keep tests fast
        let task = Task { await vm.authenticate(using: appState, loc: LocalizationManager()) }
        // Returns as soon as showSuccess is set (before the dwell finishes)
        await eventually { vm.showSuccess }
        task.cancel()

        #expect(api.authenticateCalled)
        #expect(vm.showSuccess)
        #expect(keychain.savedAccessToken == "tok42")
        #expect(appState.currentUserId == "u1")
        #expect(vm.errorMessage == nil)
    }

    // MARK: - Failure path

    @Test("Network error sets errorMessage and clears isAuthenticating")
    func networkErrorSetsMessage() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        let vm = LoginViewModel()
        vm.username = "Alice"
        vm.password = "wrong"

        await vm.authenticate(using: makeAppState(api: api), loc: LocalizationManager())

        #expect(vm.errorMessage != nil)
        #expect(!vm.isAuthenticating)
        #expect(!vm.showSuccess)
    }

    @Test("isAuthenticating is false after completion")
    func isAuthenticatingResetAfterCompletion() async {
        let vm = LoginViewModel()
        vm.username = "Alice"
        vm.password = "secret"

        await vm.authenticate(using: makeAppState(), loc: LocalizationManager())

        #expect(!vm.isAuthenticating)
    }

    // MARK: - Quick Connect poll resilience

    @Test("Transient poll failures keep polling and approval still completes")
    func quickConnectSurvivesTransientPollFailures() async {
        let api = MockAPIClient()
        api.stubbedSession = UserSession(userID: "u1", username: "Alice", accessToken: "tok", serverID: "s1")
        // One under the budget, then approval — the flow must not have exited.
        api.quickConnectAuthorizedHandler = { index in
            if index < LoginViewModel.quickConnectFailureBudget { throw MockError.genericFailure }
            return true
        }
        let vm = LoginViewModel()
        vm.quickConnectPollInterval = .milliseconds(1)

        vm.startQuickConnect(using: makeAppState(api: api), loc: LocalizationManager())
        await eventually { vm.showSuccess }
        vm.cancelQuickConnect()

        #expect(vm.showSuccess)
        #expect(vm.quickConnectError == nil)
        #expect(api.quickConnectPollCount == LoginViewModel.quickConnectFailureBudget)
    }

    @Test("A successful poll resets the consecutive-failure budget")
    func quickConnectResetsBudgetOnSuccessfulPoll() async {
        let api = MockAPIClient()
        api.stubbedSession = UserSession(userID: "u1", username: "Alice", accessToken: "tok", serverID: "s1")
        // 4 failures, one successful (not-yet-approved) poll, then 4 more
        // failures: 8 total failures but never 5 in a row, so the flow survives
        // and completes on the 10th poll.
        api.quickConnectAuthorizedHandler = { index in
            if index == 5 { return false }
            if index < 10 { throw MockError.genericFailure }
            return true
        }
        let vm = LoginViewModel()
        vm.quickConnectPollInterval = .milliseconds(1)

        vm.startQuickConnect(using: makeAppState(api: api), loc: LocalizationManager())
        await eventually { vm.showSuccess }
        vm.cancelQuickConnect()

        #expect(vm.showSuccess)
        #expect(vm.quickConnectError == nil)
    }

    @Test("Poll gives up after the consecutive-failure budget")
    func quickConnectGivesUpAfterBudget() async {
        let api = MockAPIClient()
        api.quickConnectAuthorizedHandler = { _ in throw MockError.genericFailure }
        let vm = LoginViewModel()
        vm.quickConnectPollInterval = .milliseconds(1)

        vm.startQuickConnect(using: makeAppState(api: api), loc: LocalizationManager())
        await eventually { vm.quickConnectError != nil }

        #expect(vm.quickConnectError != nil)
        #expect(!vm.showSuccess)
        #expect(api.quickConnectPollCount == LoginViewModel.quickConnectFailureBudget)
    }

    @Test("Cancelling the sheet exits the poll loop without surfacing an error", .timeLimit(.minutes(1)))
    func quickConnectCancelExitsSilently() async {
        let api = MockAPIClient()
        api.quickConnectAuthorizedHandler = { _ in false }   // never approved
        let vm = LoginViewModel()
        vm.quickConnectPollInterval = .milliseconds(1)

        vm.startQuickConnect(using: makeAppState(api: api), loc: LocalizationManager())
        await eventually { api.quickConnectPollCount > 2 }
        let pollLoop = vm.quickConnectTask
        vm.cancelQuickConnect()
        let pollsAtCancel = api.quickConnectPollCount
        // Wait for the loop to actually exit rather than sleeping and hoping:
        // once it has, no later poll can ever be issued.
        await pollLoop?.value

        #expect(vm.quickConnectError == nil)
        #expect(vm.quickConnectCode == nil)
        // Loop actually stopped — not just "no error surfaced".
        #expect(api.quickConnectPollCount <= pollsAtCancel + 1)
    }

    // MARK: - Quick Connect web page (the Apple TV's QR code)

    private func quickConnectApp(_ api: MockAPIClient, version: ServerVersion? = ServerVersion(12, 4)) -> AppState {
        api.learnedVersion = version
        let app = makeAppState(api: api)
        app.serverURL = URL(string: "https://media.example.com/jellyfin")!
        app.accessToken = "tok"
        return app
    }

    @Test("The page follows the code on screen and goes with it", .timeLimit(.minutes(1)))
    func quickConnectPageFollowsTheCode() async {
        let api = MockAPIClient()
        api.quickConnectAuthorizedHandler = { _ in false }
        let vm = LoginViewModel()
        vm.quickConnectPollInterval = .milliseconds(1)
        #expect(vm.quickConnectPageURL == nil)

        vm.startQuickConnect(using: quickConnectApp(api), loc: LocalizationManager())
        await eventually { vm.quickConnectCode != nil }
        #expect(vm.quickConnectPageURL?.absoluteString
            == "https://media.example.com/jellyfin/web/#/quickconnect?code=123456")
        // A new code on screen is a new page.
        vm.quickConnectCode = "654321"
        #expect(vm.quickConnectPageURL?.absoluteString.hasSuffix("?code=654321") == true)

        vm.cancelQuickConnect()
        #expect(vm.quickConnectPageURL == nil)
    }

    /// An expired code answers an error to every poll: same end.
    @Test("A failed flow keeps its digits but offers no page")
    func quickConnectPageGoesWithAFailure() async {
        let api = MockAPIClient()
        api.quickConnectAuthorizedHandler = { _ in throw MockError.genericFailure }
        let vm = LoginViewModel()
        vm.quickConnectPollInterval = .milliseconds(1)
        vm.startQuickConnect(using: quickConnectApp(api), loc: LocalizationManager())
        await eventually { vm.quickConnectError != nil }
        #expect(vm.quickConnectCode == "123456")
        #expect(vm.quickConnectPageURL == nil)
    }

    @Test("An unknown version is asked: the digits do not wait, the page follows", .timeLimit(.minutes(1)))
    func quickConnectPageFollowsTheVersion() async {
        let api = MockAPIClient()
        api.quickConnectAuthorizedHandler = { _ in false }
        api.versionTaughtByServerInfo = ServerVersion(12, 4)
        let latch = TestLatch()
        api.serverInfoLatch = latch
        let vm = LoginViewModel()
        vm.startQuickConnect(using: quickConnectApp(api, version: nil), loc: LocalizationManager())
        await eventually { vm.quickConnectCode != nil }
        #expect(vm.quickConnectCode == "123456")
        #expect(vm.quickConnectPageURL == nil)

        latch.open()
        await eventually { vm.quickConnectPageURL != nil }
        #expect(vm.quickConnectPageURL?.absoluteString
            == "https://media.example.com/jellyfin/web/#/quickconnect?code=123456")
        vm.cancelQuickConnect()
    }

    @Test("A server too old, or of unknown version, offers no page")
    func quickConnectPageNeedsAKnownVersion() async {
        for version in [nil, ServerVersion(10, 8, 13)] {
            let api = MockAPIClient()
            api.quickConnectAuthorizedHandler = { _ in false }
            let vm = LoginViewModel()
            vm.startQuickConnect(using: quickConnectApp(api, version: version), loc: LocalizationManager())
            await eventually { vm.quickConnectCode != nil }
            #expect(vm.quickConnectCode != nil)
            #expect(vm.quickConnectPageURL == nil)
            vm.cancelQuickConnect()
        }
    }
}

@Suite("Quick Connect web page")
struct QuickConnectWebPageTests {
    private func page(_ server: String, code: String = "123456", version: ServerVersion? = ServerVersion(10, 11)) throws -> String? {
        QuickConnectWebPage.url(code: code, serverURL: try #require(URL(string: server)), version: version)?.absoluteString
    }

    @Test(arguments: [
        ("https://media.example.com", "https://media.example.com/web/"),
        ("https://media.example.com/", "https://media.example.com/web/"),
        ("https://media.example.com/jellyfin", "https://media.example.com/jellyfin/web/"),
        ("https://media.example.com/a/jellyfin/", "https://media.example.com/a/jellyfin/web/"),
        ("https://media.example.com/mes%20films", "https://media.example.com/mes%20films/web/"),
        ("http://192.168.1.10:8096", "http://192.168.1.10:8096/web/"),
        ("http://nas.local:8096/jellyfin", "http://nas.local:8096/jellyfin/web/"),
        ("http://[fd00::1]:8096", "http://[fd00::1]:8096/web/"),
        ("https://[2001:db8::1]/jellyfin", "https://[2001:db8::1]/jellyfin/web/")
    ])
    func theServersOwnAddressIsKept(server: String, expected: String) throws {
        #expect(try page(server) == expected + "#/quickconnect?code=123456")
    }

    @Test func theCodeIsEscaped() throws {
        #expect(try page("https://h.example", code: "1 2&a=b#c+é")
            == "https://h.example/web/#/quickconnect?code=1%202%26a%3Db%23c%2B%C3%A9")
        #expect(try page("https://h.example", code: "") == nil)
    }

    @Test func nothingElseOfTheAddressGoesIn() throws {
        #expect(try page("https://alice:pw@h.example/jf?ApiKey=tok#x") == "https://h.example/jf/web/#/quickconnect?code=123456")
    }

    /// An address only the TV itself can dial.
    @Test(arguments: ["http://localhost:8096", "http://LOCALHOST", "http://tv.localhost", "http://127.0.0.1:8096",
                      "http://127.1.2.3", "http://[::1]:8096", "http://0.0.0.0:8096", "http://[fe80::1]:8096",
                      "http://[fe80::1%25en0]:8096", "ftp://h.example"])
    func noPhoneCouldOpenIt(server: String) throws {
        #expect(try page(server) == nil)
    }

    @Test func onlyServersWhosePageReadsTheCode() throws {
        #expect(try page("https://h.example", version: nil) == nil)
        #expect(try page("https://h.example", version: ServerVersion(10, 8, 13)) == nil)
        for version in [ServerVersion(10, 9), ServerVersion(10, 10, 7), ServerVersion(10, 11, 11), ServerVersion(12, 4)] {
            #expect(try page("https://h.example", version: version) != nil)
        }
    }

    // MARK: The code itself, read back

    private func decoded(_ image: CGImage, scale: CGFloat = 1) -> [String] {
        let ciImage = CIImage(cgImage: image).transformed(by: .init(scaleX: scale, y: scale))
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: ciImage) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    @Test func itReadsBackAsThePageAlone() throws {
        let payload = try #require(try page("https://media.example.com/jellyfin"))
        let image = try #require(QRCodeImage.make(payload, pixelsPerModule: 24))
        #expect(decoded(image) == ["https://media.example.com/jellyfin/web/#/quickconnect?code=123456"])
        #expect(decoded(image, scale: 1.0 / 3) == [payload])
    }

    #if os(tvOS)
    /// A long address has more modules: they shrink by whole points, the code
    /// stays within its side and still reads.
    @MainActor @Test func aLongAddressStaysOnScreen() throws {
        let long = "https://" + String(repeating: "tres-long-", count: 12) + "nom.example.com:8920/media/jellyfin"
        for server in ["http://192.168.1.10:8096", long] {
            let payload = try #require(try page(server))
            let image = try #require(QRCodeView.draw(payload))
            #expect(image.width <= QRCodeView.maxSide * 2)
            let modules = try #require(QRCodeImage.modules(payload)).count + 2 * QRCodeImage.quietZone
            #expect(image.width % (modules * 2) == 0)
            #expect(decoded(image) == [payload])
        }
    }
    #endif
}
