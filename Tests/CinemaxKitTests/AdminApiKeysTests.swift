#if os(iOS)
import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

/// Locks the API-key list against the shape Jellyfin actually sends: every key
/// carries `Id = 0` and `IsActive = false` (`AuthenticationManager.GetApiKeys`
/// fills in only AppName / AccessToken / DateCreated). The screen used to
/// filter on `isActive` and key its rows on `id`, so it always read « Aucune
/// clé API ».
@Suite("Admin API keys")
@MainActor
struct AdminApiKeysTests {

    private func serverKey(_ app: String, token: String, created: TimeInterval) -> AuthenticationInfo {
        AuthenticationInfo(
            accessToken: token,
            appName: app,
            dateCreated: Date(timeIntervalSince1970: created),
            id: 0,
            isActive: false
        )
    }

    @Test("keys sent with IsActive = false and Id = 0 are all listed, newest first, each with its own id")
    func listsServerShapedKeys() {
        let listed = AdminApiKeysViewModel.listable([
            serverKey("Seerr", token: "aaaa1111bbbb2222cccc", created: 100),
            serverKey("Home Assistant", token: "dddd3333eeee4444ffff", created: 300),
            serverKey("Script", token: "gggg5555hhhh6666iiii", created: 200),
        ])

        #expect(listed.map(\.appName) == ["Home Assistant", "Script", "Seerr"])
        #expect(Set(listed.compactMap(\.id)).count == 3)
    }

    @Test("a revoked or tokenless entry is still dropped")
    func dropsRevokedAndTokenless() {
        var revoked = serverKey("Old", token: "jjjj7777kkkk8888llll", created: 50)
        revoked.dateRevoked = Date(timeIntervalSince1970: 60)
        let listed = AdminApiKeysViewModel.listable([
            revoked,
            serverKey("Empty", token: "", created: 70),
            serverKey("Kept", token: "mmmm9999nnnn0000oooo", created: 80),
        ])

        #expect(listed.map(\.appName) == ["Kept"])
    }

    @Test("revealing one key reveals that key only")
    func revealIsPerKey() async {
        let api = MockAPIClient()
        api.stubbedApiKeys = [
            serverKey("A", token: "aaaa1111bbbb2222cccc", created: 100),
            serverKey("B", token: "dddd3333eeee4444ffff", created: 200),
        ]
        let vm = AdminApiKeysViewModel()
        await vm.load(using: api, loc: LocalizationManager())

        vm.toggleReveal(vm.keys[0])

        #expect(vm.isRevealed(vm.keys[0]))
        #expect(!vm.isRevealed(vm.keys[1]))
    }

    @Test("a created key is found and surfaced although the server gives it Id = 0")
    func createdKeyIsSurfaced() async {
        let api = MockAPIClient()
        api.stubbedApiKeys = [serverKey("A", token: "aaaa1111bbbb2222cccc", created: 100)]
        let vm = AdminApiKeysViewModel()
        await vm.load(using: api, loc: LocalizationManager())

        vm.newAppName = "Nouvelle"
        let ok = await vm.createKey(using: api, loc: LocalizationManager())

        #expect(ok)
        #expect(vm.keys.count == 2)
        #expect(vm.freshlyCreatedKey?.appName == "Nouvelle")
    }

    @Test("revoking removes that key and leaves the other one")
    func revokeRemovesOnlyThatKey() async {
        let api = MockAPIClient()
        api.stubbedApiKeys = [
            serverKey("A", token: "aaaa1111bbbb2222cccc", created: 100),
            serverKey("B", token: "dddd3333eeee4444ffff", created: 200),
        ]
        let vm = AdminApiKeysViewModel()
        await vm.load(using: api, loc: LocalizationManager())

        let ok = await vm.revoke(vm.keys[0], using: api, loc: LocalizationManager())

        #expect(ok)
        #expect(vm.keys.map(\.appName) == ["A"])
    }
}

@Suite("Admin activity row")
@MainActor
struct AdminActivityRowTests {
    @Test("a summary whose value is missing is not shown; a real one is")
    func dropsDanglingLabel() {
        #expect(AdminActivityScreen.displayedShortOverview("Adresse IP : ") == nil)
        #expect(AdminActivityScreen.displayedShortOverview("IP address:") == nil)
        #expect(AdminActivityScreen.displayedShortOverview("   ") == nil)
        #expect(AdminActivityScreen.displayedShortOverview(nil) == nil)
        #expect(AdminActivityScreen.displayedShortOverview("Adresse IP : 172.17.0.1") == "Adresse IP : 172.17.0.1")
    }
}

/// Audit 2026-09-22 (S11) : le journal serveur reste sélectionnable (copier
/// une ligne d'erreur est l'usage de l'écran), mais sans les jetons qu'il porte.
@MainActor
@Suite("Journal serveur — jetons masqués")
struct AdminLogViewerScrubTests {
    @Test("Les jetons d'un journal sont masqués avant affichage, ligne par ligne")
    func logContentsAreScrubbed() async {
        let api = MockAPIClient()
        api.stubbedLogFileContents = "GET /Items?api_key=abc123&x=1 200\nAuthorization: MediaBrowser Token=\"tok456\"\n\nfin"
        let vm = AdminLogViewerViewModel(fileName: "log_1.log")
        await vm.load(using: api, loc: LocalizationManager())
        #expect(!vm.contents.contains("abc123"))
        #expect(!vm.contents.contains("tok456"))
        #expect(vm.contents.hasSuffix("\n\nfin"), "les lignes (vides comprises) sont conservées")
    }
}

/// Audit 2026-09-22 (T5) : l'éditeur d'utilisateur réécrit la politique
/// ENTIÈRE qu'il a lue (lecture-modification-écriture) — une case cochée ne
/// doit remettre à zéro aucun autre droit.
@MainActor
@Suite("Admin — politique d'un utilisateur")
struct AdminUserPolicyWriteTests {
    private func user() -> UserDto {
        var policy = UserPolicy(authenticationProviderID: "p", enableCollectionManagement: true,
                                enableLyricManagement: false, enableSubtitleManagement: true, passwordResetProviderID: "r")
        policy.isAdministrator = false
        policy.enableAllFolders = false
        policy.enabledFolders = ["films"]
        policy.syncPlayAccess = .createAndJoinGroups
        policy.enableRemoteControlOfOtherUsers = true
        policy.maxParentalRating = 12
        var user = UserDto()
        user.id = "u1"
        user.name = "Alice"
        user.policy = policy
        return user
    }

    @Test("Granting one library keeps every other right exactly as read")
    func folderToggleKeepsTheRest() async {
        let api = MockAPIClient()
        let vm = AdminUserDetailViewModel(user: user())
        vm.toggleFolder("series")
        let saved = await vm.save(using: api, loc: LocalizationManager())

        #expect(saved)
        let written = api.updatedUserPolicies.last
        #expect(Set(written?.enabledFolders ?? []) == ["films", "series"])
        #expect(written?.syncPlayAccess == .createAndJoinGroups)
        #expect(written?.enableRemoteControlOfOtherUsers == true)
        #expect(written?.maxParentalRating == 12)
        #expect(written?.enableCollectionManagement == true)
        #expect(written?.authenticationProviderID == "p")
        #expect(vm.isDirty == false, "saved state becomes the new baseline")
    }

    @Test("A failed save keeps the edit and says why")
    func failedSaveKeepsEdit() async {
        let api = MockAPIClient()
        api.shouldThrow = true
        let vm = AdminUserDetailViewModel(user: user())
        vm.toggleFolder("series")
        let saved = await vm.save(using: api, loc: LocalizationManager())
        #expect(!saved)
        #expect(vm.isDirty)
        #expect(vm.errorMessage != nil)
    }
}
/// Administration → TV en direct: who sees it, and the add / remove flows.
@Suite("Admin Live TV sources")
@MainActor
struct AdminLiveTvTests {
    private func policy(admin: Bool?, liveTvManagement: Bool?) -> UserPolicy {
        var policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
        policy.isAdministrator = admin
        policy.enableLiveTvManagement = liveTvManagement
        return policy
    }

    @Test("only an administrator who may also manage Live TV sees the screen")
    func gate() {
        #expect(AdminLiveTvViewModel.canManage(policy(admin: true, liveTvManagement: true)))
        #expect(!AdminLiveTvViewModel.canManage(policy(admin: true, liveTvManagement: false)))
        #expect(!AdminLiveTvViewModel.canManage(policy(admin: true, liveTvManagement: nil)))
        #expect(!AdminLiveTvViewModel.canManage(policy(admin: false, liveTvManagement: true)))
        #expect(!AdminLiveTvViewModel.canManage(policy(admin: nil, liveTvManagement: true)))
        #expect(!AdminLiveTvViewModel.canManage(nil))
    }

    @Test("an invalid address is refused before any request; a valid one is added and the list reloads")
    func addFlow() async {
        let api = MockAPIClient()
        let vm = AdminLiveTvViewModel()
        let loc = LocalizationManager()
        await vm.load(using: api, loc: loc)
        #expect(vm.isEmpty)

        vm.beginAdd()
        vm.draftAddress = "iptv.example.com/list.m3u"
        #expect(await vm.add(using: api, loc: loc) == false)
        #expect(vm.addressProblem == .unsupported)
        #expect(api.addedLiveTvSources.isEmpty)
        #expect(vm.showAddSheet)

        vm.draftAddress = "  /config/livetv/test.m3u "
        vm.draftName = "Deuxième"
        vm.draftTunerCount = 2
        #expect(await vm.add(using: api, loc: loc))
        #expect(api.addedLiveTvSources.count == 1)
        #expect(api.addedLiveTvSources.first?.url == "/config/livetv/test.m3u")
        #expect(api.addedLiveTvSources.first?.tunerCount == 2)
        #expect(vm.sources.count == 1)
        #expect(vm.didAddSource)
        #expect(!vm.showAddSheet)
    }

    @Test("a list the server cannot read keeps the form open with its own message")
    func addUnreadable() async {
        let api = MockAPIClient()
        api.addLiveTvSourceError = JellyfinError.liveTvSourceUnreadable
        let vm = AdminLiveTvViewModel()
        let loc = LocalizationManager()
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/nope.m3u"
        #expect(await vm.add(using: api, loc: loc) == false)
        #expect(vm.addErrorMessage == loc.localized("admin.liveTv.add.unreadable"))
        #expect(vm.showAddSheet)
        #expect(!vm.didAddSource)
    }

    @Test("a removal starts the guide refresh the server does not run on its own, then reloads")
    func removeStartsGuideRefresh() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [
            LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0),
            LiveTvSource(id: "b", kind: .hdHomeRun, url: "192.168.1.20", friendlyName: "Tuner", tunerCount: 2)
        ]
        api.stubbedTasks = [TaskInfo(id: "scan", key: "RefreshLibrary"), TaskInfo(id: "guide", key: "RefreshGuide")]
        let vm = AdminLiveTvViewModel()
        let loc = LocalizationManager()
        await vm.load(using: api, loc: loc)
        vm.didAddSource = true
        #expect(await vm.remove(vm.sources[1], using: api, loc: loc))
        #expect(!vm.didAddSource)
        #expect(api.removedLiveTvSourceIds == ["b"])
        #expect(api.startedTaskIds == ["guide"])
        #expect(vm.sources.map(\.id) == ["a"])
    }
}
#endif
