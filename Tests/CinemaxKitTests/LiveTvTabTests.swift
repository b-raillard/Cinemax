import Testing
import Foundation
import JellyfinAPI
@testable import CinemaxKit
@testable import Cinemax

// MARK: - Fixtures

private func liveChannel(_ id: String) -> LiveChannel {
    var dto = BaseItemDto()
    dto.id = id
    dto.name = id
    return LiveChannel(dto: dto)
}

private func liveProgramme(_ id: String, channel: String = "c1") -> LiveProgramme {
    var dto = BaseItemDto()
    dto.id = id
    dto.channelID = channel
    dto.name = id
    return LiveProgramme(dto: dto)
}

private func livePolicy(allows: Bool? = true, maxRating: Int? = nil) -> UserPolicy {
    var policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
    policy.enableLiveTvAccess = allows
    policy.maxParentalRating = maxRating
    return policy
}

/// A signed-in `AppState` on a mock, its defaults isolated (never `.standard`).
@MainActor
private func signedInApp(policy: UserPolicy? = livePolicy(), userId: String = "u1") -> (AppState, MockAPIClient) {
    let api = MockAPIClient()
    let app = AppState(apiClient: api, keychain: MockKeychain())
    app.settingsDefaults = .isolatedForTesting()
    app.isAuthenticated = true
    app.currentUserId = userId
    if let policy {
        var user = UserDto()
        user.id = userId
        user.policy = policy
        app.currentUser = user
    }
    return (app, api)
}

/// Counts `onAvailabilityChanged` calls.
@MainActor
private final class FlipRecorder {
    var flips: [Bool] = []
}

@MainActor
private func observedStore() -> (LiveTvStore, FlipRecorder) {
    let store = LiveTvStore()
    let recorder = FlipRecorder()
    store.onAvailabilityChanged = { recorder.flips.append($0) }
    return (store, recorder)
}

// MARK: - Policy

@Suite("Live TV availability")
struct LiveTvAvailabilityTests {
    @Test(arguments: [
        // (policyAllows, ageCapped, channelCount, confirmedThisSession) → shown
        (Bool?(true), false, Int?(3), false, true),
        (Bool?(true), false, Int?(0), true, false),    // an empty list is a definite no
        (Bool?(false), false, Int?(3), true, false),   // the policy refuses
        (Bool?.none, false, Int?(3), false, false),    // account not loaded
        (Bool?(true), false, Int?.none, false, false), // first answer failed: nothing seeds it (R1)
        (Bool?(true), false, Int?.none, true, true),   // a failed RE-check keeps the confirmed yes
        (Bool?(true), true, Int?(3), true, false),     // capped (R4)
        (Bool?.none, false, Int?.none, true, true),    // account re-loading: an unknown, keeps the yes
        (Bool?.none, false, Int?.none, false, false),
    ])
    func decide(policyAllows: Bool?, ageCapped: Bool, channelCount: Int?, confirmed: Bool, expected: Bool) {
        #expect(LiveTvAvailability.decide(
            policyAllows: policyAllows, ageCapped: ageCapped,
            channelCount: channelCount, confirmedThisSession: confirmed) == expected)
    }

    @Test func capInputHidesTheTab() {
        let deviceCapped = SeerrAccess.isAgeCapped(deviceMaxAge: 12, policy: nil)
        let serverCapped = SeerrAccess.isAgeCapped(deviceMaxAge: 0, policy: livePolicy(maxRating: 10))
        #expect(deviceCapped)
        #expect(serverCapped)
        for capped in [deviceCapped, serverCapped] {
            #expect(!LiveTvAvailability.decide(
                policyAllows: true, ageCapped: capped, channelCount: 3, confirmedThisSession: true))
        }
    }

    @Test func shouldProbe() {
        #expect(!LiveTvAvailability.shouldProbe(policyAllows: false, ageCapped: false))
        #expect(!LiveTvAvailability.shouldProbe(policyAllows: true, ageCapped: true))
        #expect(!LiveTvAvailability.shouldProbe(policyAllows: nil, ageCapped: false))
        #expect(LiveTvAvailability.shouldProbe(policyAllows: true, ageCapped: false))
    }

    // MARK: Store

    @MainActor @Test func storeFollowsTheServer() async {
        let (app, api) = signedInApp()
        let (store, recorder) = observedStore()
        #expect(!store.isAvailable)                       // nothing before any answer

        api.stubbedLiveChannels = [liveChannel("c1"), liveChannel("c2")]
        await store.refresh(using: app)
        #expect(store.isAvailable)
        #expect(store.channels.map(\.id) == ["c1", "c2"])
        #expect(recorder.flips == [true])

        api.liveChannelsError = MockError.genericFailure  // a flaky re-check
        await store.refresh(using: app)
        #expect(store.isAvailable)
        #expect(store.channels.map(\.id) == ["c1", "c2"])
        #expect(recorder.flips == [true])                 // not called

        api.liveChannelsError = nil
        api.stubbedLiveChannels = []                      // a definite no
        await store.refresh(using: app)
        #expect(!store.isAvailable)
        #expect(store.channels.isEmpty)
        #expect(recorder.flips == [true, false])          // called once

        api.liveChannelsError = MockError.genericFailure  // the no forgot the confirmation
        await store.refresh(using: app)
        #expect(!store.isAvailable)
        #expect(recorder.flips == [true, false])
    }

    @MainActor @Test func serverCapAsksNothing() async {
        let (app, api) = signedInApp()
        let (store, recorder) = observedStore()
        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        #expect(store.isAvailable)
        #expect(api.liveChannelsCallCount == 1)

        var user = UserDto()
        user.id = "u1"
        user.policy = livePolicy(maxRating: 10)
        app.currentUser = user
        await store.refresh(using: app)
        #expect(!store.isAvailable)
        #expect(store.channels.isEmpty)
        #expect(api.liveChannelsCallCount == 1)           // no channel request
        #expect(recorder.flips == [true, false])
    }

    @MainActor @Test func deviceCapAsksNothing() async {
        let (app, api) = signedInApp()
        app.settingsDefaults.set(12, forKey: SettingsKey.privacyMaxContentAge)
        api.stubbedLiveChannels = [liveChannel("c1")]
        let store = LiveTvStore()
        await store.refresh(using: app)
        #expect(!store.isAvailable)
        #expect(api.liveChannelsCallCount == 0)
    }

    @MainActor @Test func policyOffAsksNothing() async {
        let (app, api) = signedInApp(policy: livePolicy(allows: false))
        api.stubbedLiveChannels = [liveChannel("c1")]
        let store = LiveTvStore()
        await store.refresh(using: app)
        #expect(!store.isAvailable)
        #expect(api.liveChannelsCallCount == 0)
    }

    @MainActor @Test func someoneElsesPolicyIsNotRead() async {
        let (app, api) = signedInApp()
        app.currentUserId = "u2"                          // the cached user is u1's
        api.stubbedLiveChannels = [liveChannel("c1")]
        let store = LiveTvStore()
        await store.refresh(using: app)
        #expect(!store.isAvailable)
        #expect(api.liveChannelsCallCount == 0)
    }

    @MainActor @Test func resetForgetsTheConfirmation() async {
        let (app, api) = signedInApp()
        let (store, recorder) = observedStore()
        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        #expect(store.isAvailable)

        store.reset()
        #expect(!store.isAvailable)
        #expect(store.channels.isEmpty)
        #expect(recorder.flips == [true, false])

        api.liveChannelsError = MockError.genericFailure
        await store.refresh(using: app)
        #expect(!store.isAvailable)                       // a throw after it stays hidden
        #expect(recorder.flips == [true, false])
    }

    /// The root's user-change path (`currentUserDidChange`: reset, then
    /// refresh) when the new user's record could not be read yet: the cached
    /// user is the previous one's, so the policy is unknown — and the reset
    /// has forgotten the previous user's confirmation, so nothing is kept.
    @MainActor @Test func aUserChangeWithAnUnreadPolicyStaysHidden() async {
        let (app, api) = signedInApp()
        let (store, recorder) = observedStore()
        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        #expect(store.isAvailable)

        app.currentUserId = "u2"                          // `currentUser` still u1's
        store.reset()
        await store.refresh(using: app)
        #expect(!store.isAvailable)
        #expect(store.channels.isEmpty)
        #expect(api.liveChannelsCallCount == 1)           // no request on an unknown policy
        #expect(recorder.flips == [true, false])
    }

    @MainActor @Test func anAnswerForTheAccountLeftIsDropped() async {
        let (app, api) = signedInApp()
        let (store, recorder) = observedStore()
        api.stubbedLiveChannels = [liveChannel("c1")]
        let gate = TestLatch()
        api.onGetLiveTvChannels = { await gate.wait() }

        let pending = Task { await store.refresh(using: app) }
        #expect(await eventually { api.liveChannelsCallCount == 1 })
        store.reset()                                     // the account moved while the read was out
        gate.open()
        await pending.value
        #expect(!store.isAvailable)
        #expect(store.channels.isEmpty)
        #expect(recorder.flips.isEmpty)
    }

    @MainActor @Test func onlyTheLatestRefreshWrites() async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        api.stubbedLiveChannels = [liveChannel("c1")]
        let gate = TestLatch()
        api.onGetLiveTvChannels = { await gate.wait() }
        let older = Task { await store.refresh(using: app) }
        #expect(await eventually { api.liveChannelsCallCount == 1 })

        // A newer pass (policy now off) answers first; the older one lands after.
        var user = UserDto()
        user.id = "u1"
        user.policy = livePolicy(allows: false)
        app.currentUser = user
        await store.refresh(using: app)
        gate.open()
        await older.value
        #expect(!store.isAvailable)
    }

    @MainActor @Test func airingIsAskedOnlyWhileAvailable() async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        api.stubbedAiringPrograms = [liveProgramme("p1")]

        await store.refreshAiring(using: app)             // not available yet
        #expect(api.airingProgramsCallCount == 0)
        #expect(!store.airingLoaded)

        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        await store.refreshAiring(using: app)
        #expect(store.airingLoaded)
        #expect(store.airing.map(\.id) == ["p1"])

        api.airingProgramsError = MockError.genericFailure
        await store.refreshAiring(using: app)             // a failure keeps what was shown
        #expect(store.airingLoaded)
        #expect(store.airing.map(\.id) == ["p1"])

        store.reset()
        #expect(!store.airingLoaded)
        #expect(store.airing.isEmpty)
    }

    @MainActor @Test func anEmptyGuideIsAnAnswer() async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        await store.refreshAiring(using: app)
        #expect(store.airingLoaded)
        #expect(store.airing.isEmpty)
    }
}
