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
        #expect(store.guidePresence == .absent)
    }

    /// « Ce serveur n'a pas de guide » rests on what the store already holds:
    /// a channel with a current programme or anything on air is a guide; no
    /// airing answer yet is an unknown, never « no guide ».
    @Test func guidePresenceFromWhatTheStoreHolds() {
        let bare = liveChannel("c1")
        var withProgramme = BaseItemDto()
        withProgramme.id = "c2"
        withProgramme.name = "c2"
        var current = BaseItemDto()
        current.name = "Le journal"
        withProgramme.currentProgram = current
        let guided = LiveChannel(dto: withProgramme)

        #expect(LiveTvGuidePresence.read(channels: [bare], airingLoaded: false, airing: []) == .unknown)
        #expect(LiveTvGuidePresence.read(channels: [], airingLoaded: true, airing: []) == .unknown)
        #expect(LiveTvGuidePresence.read(channels: [bare], airingLoaded: true, airing: []) == .absent)
        #expect(LiveTvGuidePresence.read(channels: [bare], airingLoaded: true, airing: [liveProgramme("p1")]) == .present)
        // The channel list's own current programme answers before any airing read.
        #expect(LiveTvGuidePresence.read(channels: [bare, guided], airingLoaded: false, airing: []) == .present)
    }

    /// The admin screens' status line under the guides: « N chaînes sur M ont
    /// un programme en ce moment », from the store's channels and airing list
    /// only, as the server answered at the read — no clock of its own, so the
    /// count does not drift down between two reads as programmes end.
    @Test func guideCoverageFromWhatTheStoreHolds() {
        func channel(_ id: String, title: String? = nil, end: TimeInterval? = nil) -> LiveChannel {
            var dto = BaseItemDto()
            dto.id = id
            dto.name = id
            if title != nil || end != nil {
                var current = BaseItemDto()
                current.name = title
                current.endDate = end.map(pageNow.addingTimeInterval)
                dto.currentProgram = current
            }
            return LiveChannel(dto: dto)
        }
        let channels = [
            channel("own", title: "Le journal", end: 600),   // its own current programme
            channel("ended", title: "Fini", end: -60),       // current when read: still counted
            channel("listed"),                               // on air through the airing list
            channel("bare")                                  // nothing at all
        ]
        let airing = [pageProgramme("p1", channel: "listed"),
                      pageProgramme("p3", channel: "elsewhere")]   // not a listed channel
        #expect(LiveTvGuideCoverage.read(channels: channels, airing: airing) == LiveTvGuideCoverage(airing: 3, total: 4))
        #expect(LiveTvGuideCoverage.read(channels: [], airing: airing) == LiveTvGuideCoverage(airing: 0, total: 0))
    }
}

// MARK: - Page model

private func pageChannel(_ id: String, favourite: Bool = false) -> LiveChannel {
    var dto = BaseItemDto()
    dto.id = id
    dto.name = id
    var data = UserItemDataDto(key: "")
    data.isFavorite = favourite
    dto.userData = data
    return LiveChannel(dto: dto)
}

private let pageNow = Date(timeIntervalSince1970: 1_800_000_000)

private func pageProgramme(
    _ id: String, channel: String, start: TimeInterval = -600, end: TimeInterval = 600,
    movie: Bool = false, sports: Bool = false, kids: Bool = false, news: Bool = false, image: Bool = false
) -> LiveProgramme {
    var dto = BaseItemDto()
    dto.id = id
    dto.channelID = channel
    dto.name = id
    if image { dto.imageTags = [JellyfinAPI.ImageType.primary.rawValue: "img-\(id)"] }
    dto.startDate = pageNow.addingTimeInterval(start)
    dto.endDate = pageNow.addingTimeInterval(end)
    dto.isMovie = movie
    dto.isSports = sports
    dto.isKids = kids
    dto.isNews = news
    return LiveProgramme(dto: dto)
}

@Suite("Live TV page")
struct LiveTvPageTests {
    @Test func heroIsTheFirstOfTheOrder() {
        let favFirst = LiveTvPage.build(channels: [pageChannel("c3", favourite: true), pageChannel("c1"), pageChannel("c2")],
                                        airing: [], now: pageNow)
        #expect(favFirst.hero?.channel.id == "c3")
        let plain = LiveTvPage.build(channels: [pageChannel("c1"), pageChannel("c2")], airing: [], now: pageNow)
        #expect(plain.hero?.channel.id == "c1")
    }

    /// Owner, 11/12: a programme WITH an image wins over earlier channels of
    /// the order whose programme has none — a favourite included — and the
    /// first of two imaged channels wins.
    @Test func heroPrefersAProgrammeWithAnImage() {
        let channels = [pageChannel("c1", favourite: true), pageChannel("c2"), pageChannel("c3"), pageChannel("c4")]
        let page = LiveTvPage.build(channels: channels, airing: [
            pageProgramme("p1", channel: "c1"),
            pageProgramme("p3", channel: "c3", image: true),
            pageProgramme("p4", channel: "c4", image: true)
        ], now: pageNow)
        #expect(page.hero?.channel.id == "c3")
        #expect(page.hero?.programme?.id == "p3")
        #expect(page.hero.map(LiveTvHeroBackdrop.resolve) == .programmeImage)
        #expect(page.onNow.map(\.id) == ["c1", "c3", "c4"])
    }

    /// No programme with an image: the first channel airing one wins over
    /// earlier channels airing nothing.
    @Test func heroPrefersAnAiringProgramme() {
        let channels = [pageChannel("c1", favourite: true), pageChannel("c2"), pageChannel("c3")]
        let page = LiveTvPage.build(channels: channels, airing: [
            pageProgramme("p2", channel: "c2"), pageProgramme("p3", channel: "c3")
        ], now: pageNow)
        #expect(page.hero?.channel.id == "c2")
        #expect(page.hero?.programme?.id == "p2")
    }

    /// Nothing airs on a listed channel — no guide, or a guide naming only
    /// channels the list does not carry: the first channel of the order.
    @Test func heroFallsBackToTheFirstChannel() {
        let channels = [pageChannel("c2", favourite: true), pageChannel("c1")]
        let noGuide = LiveTvPage.build(channels: channels, airing: [], now: pageNow)
        #expect(noGuide.hero?.channel.id == "c2")
        #expect(noGuide.hero?.programme == nil)
        let unmatched = LiveTvPage.build(channels: channels, airing: [
            pageProgramme("px", channel: "elsewhere", image: true)
        ], now: pageNow)
        #expect(unmatched.hasGuide)
        #expect(unmatched.hero?.channel.id == "c2")
        #expect(unmatched.hero?.programme == nil)
    }

    @Test func heroEmpty() {
        let page = LiveTvPage.build(channels: [], airing: [], now: pageNow)
        #expect(page.hero == nil)
        #expect(page.onNow.isEmpty)
    }

    @Test func rowsFromFlags() {
        let channels = [pageChannel("c1"), pageChannel("c2"), pageChannel("c3")]
        let page = LiveTvPage.build(channels: channels, airing: [
            pageProgramme("p1", channel: "c1", movie: true, news: true),
            pageProgramme("p2", channel: "c2", sports: true)
        ], now: pageNow)
        #expect(page.hasGuide)
        #expect(page.onNow.map(\.id) == ["c1", "c2"])
        #expect(page.categories.map(\.0) == [.movies, .sports, .news])
        #expect(page.categories.map { $0.1.map(\.id) } == [["c1"], ["c2"], ["c1"]])
        #expect(page.onNow.first?.progress == 0.5)
    }

    @Test func endedDropped() {
        let channels = [pageChannel("c1"), pageChannel("c2")]
        let page = LiveTvPage.build(channels: channels, airing: [
            pageProgramme("old", channel: "c1", start: -3600, end: -1, movie: true),
            pageProgramme("p2", channel: "c2", movie: true)
        ], now: pageNow)
        #expect(page.onNow.map(\.id) == ["c2"])
        #expect(page.categories.map { $0.1.map(\.id) } == [["c2"]])
        // c1's programme ended: the hero is c2, the first channel airing one.
        #expect(page.hero?.channel.id == "c2")
        #expect(page.hero?.programme?.id == "p2")
        let future = LiveTvPage.build(channels: channels, airing: [pageProgramme("soon", channel: "c1", start: 1, end: 600)],
                                      now: pageNow)
        #expect(!future.hasGuide)
    }

    @Test func noGuide() {
        let page = LiveTvPage.build(channels: [pageChannel("c1"), pageChannel("c2"), pageChannel("c3")],
                                    airing: [], now: pageNow)
        #expect(!page.hasGuide)
        #expect(page.onNow.count == 3)
        #expect(page.onNow.allSatisfy { $0.progress == nil && $0.programme == nil })
        #expect(page.categories.isEmpty)
    }

    @Test func skewedGuide() {
        let channels = [pageChannel("c1"), pageChannel("c2"), pageChannel("c3")]
        let skewed = LiveTvPage.build(channels: channels, airing: [
            pageProgramme("p1", channel: "c1", start: -3600, end: -300, movie: true),
            pageProgramme("p2", channel: "c2", start: -3600, end: -300)
        ], now: pageNow)
        #expect(skewed == LiveTvPage.build(channels: channels, airing: [], now: pageNow))
        #expect(!skewed.hasGuide)
        #expect(skewed.onNow.count == 3)
    }

    @Test func favouritesRow() {
        let page = LiveTvPage.build(channels: [pageChannel("c2", favourite: true), pageChannel("c1"),
                                               pageChannel("c3", favourite: true)], airing: [], now: pageNow)
        #expect(page.favourites.map(\.id) == ["c2", "c3"])
        let none = LiveTvPage.build(channels: [pageChannel("c1")], airing: [], now: pageNow)
        #expect(none.favourites.isEmpty)
    }

    @Test func orderIsTheChannelOrder() {
        let page = LiveTvPage.build(channels: [pageChannel("c1"), pageChannel("c2")], airing: [
            pageProgramme("p2", channel: "c2", movie: true), pageProgramme("p1", channel: "c1", movie: true)
        ], now: pageNow)
        #expect(page.onNow.map(\.id) == ["c1", "c2"])
        #expect(page.categories.first?.1.map(\.id) == ["c1", "c2"])
    }

    @Test func nextDelay() {
        let soon = pageProgramme("p1", channel: "c1", end: 90)
        let later = pageProgramme("p2", channel: "c2", end: 900)
        #expect(LiveTvRefresh.nextDelay(airing: [later, soon], now: pageNow) == 91)
        #expect(LiveTvRefresh.nextDelay(airing: [], now: pageNow) == 60)
        let ended = pageProgramme("p3", channel: "c3", start: -900, end: -300)
        #expect(LiveTvRefresh.nextDelay(airing: [ended], now: pageNow) == 60)
    }

    @Test func buildAllMatchesBuild() {
        let channels = (1...5).map { pageChannel("c\($0)") }
        let all = LiveChannelNavigation.buildAll(channels)
        #expect(all.count == 5)
        for channel in channels {
            let single = LiveChannelNavigation.build(for: channel.id, in: channels)
            #expect(all[channel.id]?.previous?.id == single.previous?.id)
            #expect(all[channel.id]?.next?.id == single.next?.id)
        }
        #expect(all["c1"]?.previous?.id == "c5")
        #expect(all["c5"]?.next?.id == "c1")
        let solo = LiveChannelNavigation.buildAll([pageChannel("only")])
        #expect(solo["only"]?.previous == nil && solo["only"]?.next == nil)
        #expect(solo["only"]?.navigator != nil)
        #expect(LiveChannelNavigation.buildAll([]).isEmpty)
    }

    /// The hero's backdrop: the programme's image, else the channel's logo,
    /// else its name — and the small logo tile only over a programme image.
    @Test func heroBackdropFollowsTheImagesThereAre() {
        func tile(programmeImage: Bool?, logo: Bool) -> LiveTvTile {
            var channelDto = BaseItemDto()
            channelDto.id = "c1"
            channelDto.name = "Ciné Premier"
            if logo { channelDto.imageTags = [JellyfinAPI.ImageType.primary.rawValue: "logo"] }
            let programme = programmeImage.map { hasImage -> LiveProgramme in
                var dto = BaseItemDto()
                dto.id = "p1"
                dto.channelID = "c1"
                dto.name = "p1"
                if hasImage { dto.imageTags = [JellyfinAPI.ImageType.primary.rawValue: "img"] }
                return LiveProgramme(dto: dto)
            }
            return LiveTvTile(channel: LiveChannel(dto: channelDto), programme: programme, progress: nil)
        }
        #expect(LiveTvHeroBackdrop.resolve(tile(programmeImage: true, logo: true)) == .programmeImage)
        #expect(LiveTvHeroBackdrop.resolve(tile(programmeImage: true, logo: false)) == .programmeImage)
        #expect(LiveTvHeroBackdrop.resolve(tile(programmeImage: false, logo: true)) == .channelLogo)
        #expect(LiveTvHeroBackdrop.resolve(tile(programmeImage: nil, logo: true)) == .channelLogo)
        #expect(LiveTvHeroBackdrop.resolve(tile(programmeImage: false, logo: false)) == .channelName)
        #expect(LiveTvHeroBackdrop.resolve(tile(programmeImage: nil, logo: false)) == .channelName)
        #expect(LiveTvHeroBackdrop.programmeImage.showsLogoTile)
        #expect(!LiveTvHeroBackdrop.channelLogo.showsLogoTile)
        #expect(!LiveTvHeroBackdrop.channelName.showsLogoTile)
    }
}

// MARK: - Page view boundary (Task 5)

@Suite("Live TV page channels")
struct LiveTvPageChannelsTests {
    /// A channel id listed twice by the server is kept once, at its first
    /// place: every row's `ForEach` is then keyed on unique ids, and the
    /// order is the one `buildAll` zaps through.
    @Test func duplicateIdsKeptOnceAtFirstPlace() {
        var renamed = BaseItemDto()
        renamed.id = "c1"
        renamed.name = "c1 again"
        let channels = [pageChannel("c1", favourite: true), pageChannel("c2"), LiveChannel(dto: renamed), pageChannel("c3")]
        let unique = LiveTvChannels.unique(channels)
        #expect(unique.map(\.id) == ["c1", "c2", "c3"])
        #expect(unique.first?.name == "c1")
        #expect(unique.first?.isFavorite == true)

        let page = LiveTvPage.build(
            channels: unique,
            airing: [pageProgramme("p1", channel: "c1", movie: true), pageProgramme("p2", channel: "c3", movie: true)],
            now: pageNow)
        #expect(page.onNow.map(\.id) == ["c1", "c3"])
        #expect(Set(page.onNow.map(\.id)).count == page.onNow.count)
        #expect(page.favourites.map(\.id) == ["c1"])
        #expect(LiveChannelNavigation.buildAll(unique).count == unique.count)
    }

    @Test func emptyAndUniqueListsUnchanged() {
        #expect(LiveTvChannels.unique([]).isEmpty)
        let channels = [pageChannel("a"), pageChannel("b")]
        #expect(LiveTvChannels.unique(channels) == channels)
    }

    /// The film on c2 ends while its « Films en direct » card holds the
    /// focus: the rebuilt page keeps that card's PLACE (and so the row), but
    /// its content is c2's CURRENT tile — the news programme now airing, with
    /// its progress — never the ended film. Without a held card the new page
    /// is untouched.
    @Test func heldCategoryCardKeepsItsPlaceWithCurrentContent() {
        let channels = [pageChannel("c1"), pageChannel("c2"), pageChannel("c3")]
        let before = LiveTvPage.build(
            channels: channels,
            airing: [pageProgramme("p1", channel: "c1", movie: true), pageProgramme("p2", channel: "c2", movie: true),
                     pageProgramme("n3", channel: "c3", news: true)],
            now: pageNow)
        // p2 ended; c2 now airs a news programme, p1 left the guide too.
        let after = LiveTvPage.build(
            channels: channels,
            airing: [pageProgramme("n2", channel: "c2", news: true), pageProgramme("n3", channel: "c3", news: true)],
            now: pageNow)
        #expect(after.categories.contains { $0.0 == .movies } == false)

        let held = LiveTvCardFocus(row: .category(.movies), channelId: "c2")
        let shown = LiveTvPageHold.keeping(held, in: after, previous: before, channels: channels)
        #expect(shown.categories.map(\.0) == [.movies, .news])
        #expect(shown.categories.first?.1.map(\.id) == ["c2"])
        let tile = shown.categories.first?.1.first
        #expect(tile?.programme?.id == "n2")
        #expect(tile == after.onNow.first { $0.id == "c2" })
        #expect(shown.onNow == after.onNow)
        #expect(LiveTvPageHold.keeping(nil, in: after, previous: before, channels: channels) == after)
    }

    /// Nothing airs on c2 any more: its held « En direct » card stays at
    /// its place as the channel alone (no programme, no progress).
    @Test func heldOnNowCardKeepsItsPlaceAsTheChannelAlone() {
        let channels = [pageChannel("c1"), pageChannel("c2"), pageChannel("c3")]
        let before = LiveTvPage.build(
            channels: channels,
            airing: ["c1", "c2", "c3"].map { pageProgramme("p\($0)", channel: $0) }, now: pageNow)
        let after = LiveTvPage.build(
            channels: channels,
            airing: ["c1", "c3"].map { pageProgramme("p\($0)", channel: $0) }, now: pageNow)
        let held = LiveTvCardFocus(row: .onNow, channelId: "c2")
        let shown = LiveTvPageHold.keeping(held, in: after, previous: before, channels: channels)
        #expect(shown.onNow.map(\.id) == ["c1", "c2", "c3"])
        #expect(shown.onNow[1].programme == nil && shown.onNow[1].progress == nil)
        // A held card still in the new page is not duplicated.
        let stays = LiveTvCardFocus(row: .onNow, channelId: "c1")
        #expect(LiveTvPageHold.keeping(stays, in: after, previous: before, channels: channels) == after)
        // No previous page: nothing to keep.
        #expect(LiveTvPageHold.keeping(held, in: after, previous: nil, channels: channels) == after)
        // A channel gone from the list is not held.
        let without = [pageChannel("c1"), pageChannel("c3")]
        let gone = LiveTvPage.build(channels: without, airing: [], now: pageNow)
        #expect(LiveTvPageHold.keeping(held, in: gone, previous: before, channels: without) == gone)
    }

    /// Un-starring removes the favourite: « Vos chaînes favorites » is never held.
    @Test func unstarredFavouriteIsNotHeld() {
        let before = LiveTvPage.build(channels: [pageChannel("c1", favourite: true), pageChannel("c2")],
                                      airing: [], now: pageNow)
        let channels = [pageChannel("c1"), pageChannel("c2")]
        let after = LiveTvPage.build(channels: channels, airing: [], now: pageNow)
        let held = LiveTvCardFocus(row: .favourites, channelId: "c1")
        #expect(LiveTvPageHold.keeping(held, in: after, previous: before, channels: channels).favourites.isEmpty)
    }
}

// MARK: - « Toutes les chaînes » (Task 6)

private func liveChannel(_ id: String, favourite: Bool) -> LiveChannel {
    var dto = BaseItemDto()
    dto.id = id
    dto.name = id
    var data = UserItemDataDto(key: id)
    data.isFavorite = favourite
    dto.userData = data
    return LiveChannel(dto: dto)
}

@Suite("Live TV channel list")
struct LiveChannelListTests {
    @Test func filterFavourites() {
        let list = [liveChannel("a", favourite: false), liveChannel("b", favourite: true),
                    liveChannel("c", favourite: false), liveChannel("d", favourite: true)]
        #expect(LiveChannelListFilter.favourites.apply(list).map(\.id) == ["b", "d"])   // list order kept
        #expect(LiveChannelListFilter.favourites.apply([liveChannel("a", favourite: false)]).isEmpty)
    }

    @Test func filterAll() {
        let list = [liveChannel("b", favourite: true), liveChannel("a", favourite: false)]
        #expect(LiveChannelListFilter.all.apply(list) == list)
        #expect(LiveChannelListFilter.all.apply([]).isEmpty)
    }

    /// A store that has read `channels` once (the list call counted once).
    @MainActor
    private func loadedStore(_ channels: [LiveChannel]) async -> (AppState, MockAPIClient, LiveTvStore) {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = channels
        let store = LiveTvStore()
        await store.refresh(using: app)
        return (app, api, store)
    }

    @MainActor @Test func aFailedWriteFlipsAtOnceThenComesBack() async {
        let (app, api, store) = await loadedStore([liveChannel("c1", favourite: false)])
        let latch = TestLatch()
        api.setFavoriteError = MockError.genericFailure
        api.onSetFavorite = { await latch.wait() }
        let toggle = store.favourites
        let toasts = ToastCenter()
        let loc = LocalizationManager()
        let channel = store.channels[0]

        let task = Task { await toggle.toggle(channel, using: app, toasts: toasts, loc: loc) }
        #expect(await eventually { api.setFavoriteCalls.count == 1 })
        #expect(toggle.isFavorite(channel))                     // flipped before the server answered
        #expect(toasts.current == nil)

        // A second tap while the write is out is queued behind it: the flag
        // follows the tap at once, no second write goes out yet.
        await toggle.toggle(channel, using: app, toasts: toasts, loc: loc)
        #expect(!toggle.isFavorite(channel))
        #expect(api.setFavoriteCalls.count == 1)

        latch.open()
        await task.value
        #expect(!toggle.isFavorite(channel))                    // rolled back
        #expect(toasts.current?.level == .error)
        #expect(toasts.current?.title == loc.localized("liveTv.favourite.failed"))
        #expect(api.setFavoriteCalls.first?.itemId == "c1")
        #expect(api.setFavoriteCalls.first?.favorite == true)
        #expect(api.liveChannelsCallCount == 1)                 // no re-read after a failure
    }

    @MainActor @Test func aSucceededWriteKeepsTheFlagAndRereadsOnce() async {
        let (app, api, store) = await loadedStore([liveChannel("c1", favourite: false)])
        api.stubbedLiveChannels = [liveChannel("c1", favourite: true)]   // what the server will answer
        let toggle = store.favourites
        let toasts = ToastCenter()
        let channel = store.channels[0]

        await toggle.toggle(channel, using: app, toasts: toasts, loc: LocalizationManager())
        #expect(toggle.isFavorite(store.channels[0]))           // the star stays set
        #expect(api.liveChannelsCallCount == 2)                 // store.refresh, once
        #expect(api.setFavoriteCalls.count == 1)
        #expect(toasts.current == nil)
    }

    @MainActor @Test func aRereadThatAgreesDropsTheOverride() async {
        let (app, api, store) = await loadedStore([liveChannel("c1", favourite: false)])
        api.stubbedLiveChannels = [liveChannel("c1", favourite: true)]   // what the server will answer
        let toggle = store.favourites
        let stale = store.channels[0]

        await toggle.toggle(stale, using: app, toasts: ToastCenter(), loc: LocalizationManager())
        #expect(store.channels.first?.isFavorite == true)
        #expect(toggle.isFavorite(store.channels[0]))
        #expect(!toggle.isFavorite(stale))                      // no override left: the list speaks
    }

    @MainActor @Test func noUserNoWrite() async {
        let (app, api, store) = await loadedStore([liveChannel("c1", favourite: false)])
        app.currentUserId = nil
        let toggle = store.favourites
        let channel = store.channels[0]
        await toggle.toggle(channel, using: app, toasts: ToastCenter(), loc: LocalizationManager())
        #expect(api.setFavoriteCalls.isEmpty)
        #expect(!toggle.isFavorite(channel))
    }
}

// MARK: - Fix round 1: one owner for pending favourite state

/// Hands each successive call its own latch, in call order (call 1 → the
/// first latch…); calls past the list run through.
private final class CallGate: @unchecked Sendable {
    private let lock = NSLock()
    private var latches: [TestLatch]
    init(_ latches: [TestLatch]) { self.latches = latches }
    func pass() async {
        let latch: TestLatch? = lock.withLock { latches.isEmpty ? nil : latches.removeFirst() }
        await latch?.wait()
    }
}

@Suite("Live TV favourite state")
struct LiveFavouriteStateTests {
    /// The toggle's own re-read is superseded by a later one: the override
    /// must still give way to the list, so a change made elsewhere afterwards
    /// shows (before the fix the star kept the written value for good).
    @MainActor @Test func aSupersededRereadStillHandsTheStarBackToTheList() async {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = [liveChannel("c1", favourite: false)]
        let store = LiveTvStore()
        await store.refresh(using: app)
        let toggle = store.favourites
        let channel = store.channels[0]

        api.stubbedLiveChannels = [liveChannel("c1", favourite: true)]   // the server after the write
        let first = TestLatch(), second = TestLatch()
        let gate = CallGate([first, second])
        api.onGetLiveTvChannels = { await gate.pass() }

        let write = Task { await toggle.toggle(channel, using: app, toasts: ToastCenter(), loc: LocalizationManager()) }
        #expect(await eventually { api.liveChannelsCallCount == 2 })    // the toggle's re-read, held
        let other = Task { await store.refresh(using: app) }            // a later pass (keepFresh, pull-to-refresh)
        #expect(await eventually { api.liveChannelsCallCount == 3 })
        first.open()
        await write.value                                               // its pass was superseded
        second.open()
        await other.value
        api.onGetLiveTvChannels = nil

        api.stubbedLiveChannels = [liveChannel("c1", favourite: false)] // un-starred on another device
        await store.refresh(using: app)
        #expect(store.channels.first?.isFavorite == false)
        #expect(!toggle.isFavorite(store.channels[0]))
    }

    /// Two quick taps on one row end on the state of the LAST tap, written
    /// to the server in order.
    @MainActor @Test func twoQuickTapsEndOnTheLastOne() async {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = [liveChannel("c1", favourite: false)]
        let store = LiveTvStore()
        await store.refresh(using: app)
        let toggle = store.favourites
        let channel = store.channels[0]
        let latch = TestLatch()
        let gate = CallGate([latch])
        api.onSetFavorite = { await gate.pass() }

        let firstTap = Task { await toggle.toggle(channel, using: app, toasts: ToastCenter(), loc: LocalizationManager()) }
        #expect(await eventually { api.setFavoriteCalls.count == 1 })
        #expect(toggle.isFavorite(channel))
        await toggle.toggle(channel, using: app, toasts: ToastCenter(), loc: LocalizationManager())
        #expect(!toggle.isFavorite(channel))                            // the second tap shows at once
        latch.open()
        await firstTap.value

        #expect(api.setFavoriteCalls.map(\.favorite) == [true, false])
        #expect(!toggle.isFavorite(store.channels[0]))
    }
}

@Suite("Live TV channel list refresh")
struct LiveChannelListRefreshTests {
    private func channel(_ id: String, end: Date?) -> LiveChannel {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = id
        if let end {
            var programme = BaseItemDto()
            programme.name = "p"
            programme.startDate = end.addingTimeInterval(-600)
            programme.endDate = end
            dto.currentProgram = programme
        }
        return LiveChannel(dto: dto)
    }

    /// The soonest re-read any channel asks for, through the player's own
    /// policy (an ended programme is retried shortly), the no-guide delay
    /// otherwise.
    @Test func nextDelayIsTheSoonestChannelDelay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let list = [channel("a", end: now.addingTimeInterval(300)),
                    channel("b", end: now.addingTimeInterval(40)),
                    channel("c", end: nil)]
        #expect(LiveTvRefresh.nextDelay(channels: list, now: now) == 41)
        let ended = [channel("a", end: now.addingTimeInterval(-10)), channel("b", end: now.addingTimeInterval(300))]
        #expect(LiveTvRefresh.nextDelay(channels: ended, now: now) == LivePlaybackPolicy.endedProgrammeRetryDelay)
        #expect(LiveTvRefresh.nextDelay(channels: [], now: now) == LivePlaybackPolicy.noGuideRefreshDelay)
        #expect(LiveTvRefresh.nextDelay(channels: [channel("c", end: nil)], now: now)
                == LivePlaybackPolicy.noGuideRefreshDelay)
    }
}

// MARK: - Fix round 2: « Toutes les chaînes » keeps its order while on screen

@Suite("Live TV channel list frozen order")
struct LiveChannelListFrozenOrderTests {
    @Test func aStarKeepsItsRowsPlace() {
        // Shown a, b, c; b starred → the server now answers b first.
        let fresh = [liveChannel("b", favourite: true), liveChannel("a", favourite: false),
                     liveChannel("c", favourite: false)]
        let shown = LiveChannelListOrder.displayed(frozen: ["a", "b", "c"], fresh: fresh)
        #expect(shown.map(\.id) == ["a", "b", "c"])
        #expect(shown[1].isFavorite)                                     // the fresh data, in the old place
    }

    @Test func aNewChannelIsAppended() {
        let fresh = [liveChannel("n", favourite: true), liveChannel("a", favourite: false),
                     liveChannel("b", favourite: false)]
        #expect(LiveChannelListOrder.displayed(frozen: ["a", "b"], fresh: fresh).map(\.id) == ["a", "b", "n"])
    }

    @Test func aRemovedChannelLeaves() {
        let fresh = [liveChannel("c", favourite: false), liveChannel("a", favourite: false)]
        #expect(LiveChannelListOrder.displayed(frozen: ["a", "b", "c"], fresh: fresh).map(\.id) == ["a", "c"])
    }

    /// A new appearance (or a pull-to-refresh) starts from no frozen order:
    /// the server's own order, favourites first.
    @Test func noFrozenOrderAdoptsTheServers() {
        let fresh = [liveChannel("b", favourite: true), liveChannel("a", favourite: false)]
        #expect(LiveChannelListOrder.displayed(frozen: [], fresh: fresh).map(\.id) == ["b", "a"])
    }

    /// Under « Favoris » a row un-starred on screen leaves at once (the
    /// shown flag, not the list's).
    @Test func theFavouritesFilterDropsARowUnstarredOnScreen() {
        let list = [liveChannel("a", favourite: true), liveChannel("b", favourite: true)]
        let shown = LiveChannelListFilter.favourites.apply(list, isFavorite: { $0.id != "b" })
        #expect(shown.map(\.id) == ["a"])
        #expect(LiveChannelListFilter.all.apply(list, isFavorite: { _ in false }).map(\.id) == ["a", "b"])
    }
}

@Suite("Live TV favourite state across accounts")
struct LiveFavouriteAccountTests {
    /// Account A's write still out, account B taps the same channel: B's tap
    /// is B's own write, never queued behind A's and dropped.
    @MainActor @Test func anotherAccountsTapIsNotSwallowedByAWriteStillOut() async {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = [liveChannel("c1", favourite: false)]
        let store = LiveTvStore()
        await store.refresh(using: app)
        let toggle = store.favourites
        let channel = store.channels[0]
        let latch = TestLatch()
        let gate = CallGate([latch])
        api.onSetFavorite = { await gate.pass() }

        let tapA = Task { await toggle.toggle(channel, using: app, toasts: ToastCenter(), loc: LocalizationManager()) }
        #expect(await eventually { api.setFavoriteCalls.count == 1 })
        store.reset()                                                    // account change
        app.currentUserId = "u2"
        var user = UserDto()
        user.id = "u2"
        user.policy = livePolicy()
        app.currentUser = user
        api.stubbedLiveChannels = [liveChannel("c1", favourite: true)]   // the server after B's write
        await toggle.toggle(channel, using: app, toasts: ToastCenter(), loc: LocalizationManager())
        #expect(api.setFavoriteCalls.count == 2)                         // B's own write went out
        latch.open()
        await tapA.value                                                 // A's write lands disowned
        #expect(api.setFavoriteCalls.count == 2)
        #expect(store.channels.first?.isFavorite == true)
        #expect(toggle.isFavorite(store.channels[0]))                    // B's star stands
    }
}

// MARK: - Channel schedule (plan Task 7)

/// A fixed calendar: the day boundaries must not follow the machine's zone.
private let scheduleCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .gmt
    return calendar
}()

/// 2026-11-`day` (or 12-01 with `month: 12`) at `hour`:`minute`, Paris.
private func scheduleDate(month: Int = 11, day: Int = 29, _ hour: Int, _ minute: Int = 0) -> Date {
    scheduleCalendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))
        ?? .distantPast
}

private func scheduleProgramme(_ id: String, from start: Date?, to end: Date?) -> LiveProgramme {
    var dto = BaseItemDto()
    dto.id = id
    dto.channelID = "c1"
    dto.name = id
    dto.startDate = start
    dto.endDate = end
    return LiveProgramme(dto: dto)
}

@Suite("Live TV channel schedule")
struct LiveScheduleTests {
    /// 20:45 on the 29th.
    private let now = scheduleDate(20, 45)
    private let ended = scheduleProgramme("p1", from: scheduleDate(20, 0), to: scheduleDate(20, 30))
    private let onAir = scheduleProgramme("p2", from: scheduleDate(20, 30), to: scheduleDate(21, 0))
    private let lateTonight = scheduleProgramme("p3", from: scheduleDate(23, 30), to: scheduleDate(day: 30, 0, 30))
    private let tomorrowMorning = scheduleProgramme("p4", from: scheduleDate(day: 30, 8, 0), to: scheduleDate(day: 30, 9, 0))

    @Test func stateOfEachProgramme() {
        #expect(LiveSchedule.state(of: ended, now: now) == nil)
        #expect(LiveSchedule.state(of: onAir, now: now) == .onAir(progress: 0.5))
        #expect(LiveSchedule.state(of: lateTonight, now: now) == .later)
        #expect(LiveSchedule.state(of: tomorrowMorning, now: now) == .later)
    }

    /// Ended dropped; a programme belongs to the day it STARTS (23:30 → 00:30 is today's).
    @Test func sectionsByStartDay() {
        let sections = LiveSchedule.sections([ended, onAir, lateTonight, tomorrowMorning], now: now,
                                             calendar: scheduleCalendar)
        #expect(sections.map { $0.0 } == [.today, .tomorrow])
        #expect(sections.first?.1.map(\.id) == ["p2", "p3"])
        #expect(sections.last?.1.map(\.id) == ["p4"])
    }

    /// Just after midnight, the programme that started yesterday is on air — today's.
    @Test func onAirSinceYesterdayIsToday() {
        let afterMidnight = scheduleDate(day: 30, 0, 10)
        let sections = LiveSchedule.sections([lateTonight, tomorrowMorning], now: afterMidnight,
                                             calendar: scheduleCalendar)
        #expect(sections.map { $0.0 } == [.today])
        #expect(sections.first?.1.map(\.id) == ["p3", "p4"])
        #expect(LiveSchedule.state(of: lateTonight, now: afterMidnight) == .onAir(progress: 40.0 / 60.0))
    }

    /// A start past the end of tomorrow is never listed; an empty day has no section.
    @Test func pastTomorrowDroppedAndEmptyDayOmitted() {
        let dayAfter = scheduleProgramme("p5", from: scheduleDate(month: 12, day: 1, 0, 0),
                                         to: scheduleDate(month: 12, day: 1, 1, 0))
        let sections = LiveSchedule.sections([tomorrowMorning, dayAfter], now: now, calendar: scheduleCalendar)
        #expect(sections.map { $0.0 } == [.tomorrow])
        #expect(sections.first?.1.map(\.id) == ["p4"])
        #expect(LiveSchedule.sections([ended], now: now, calendar: scheduleCalendar).isEmpty)
        #expect(LiveSchedule.sections([], now: now, calendar: scheduleCalendar).isEmpty)
    }

    /// An unknown bound is never a reason to drop (`LiveTvPage.isAiring`'s
    /// rule); on air with an unknown bound has no measurable progress (0).
    @Test func unknownBounds() {
        let noStart = scheduleProgramme("a", from: nil, to: scheduleDate(21, 0))
        let noEnd = scheduleProgramme("b", from: scheduleDate(20, 0), to: nil)
        let laterNoEnd = scheduleProgramme("c", from: scheduleDate(22, 0), to: nil)
        #expect(LiveSchedule.state(of: noStart, now: now) == .onAir(progress: 0))
        #expect(LiveSchedule.state(of: noEnd, now: now) == .onAir(progress: 0))
        #expect(LiveSchedule.state(of: laterNoEnd, now: now) == .later)
        let sections = LiveSchedule.sections([noStart, noEnd, laterNoEnd], now: now, calendar: scheduleCalendar)
        #expect(sections.map { $0.0 } == [.today])
        #expect(sections.first?.1.map(\.id) == ["a", "b", "c"])
    }

    /// The screen's read asks up to the end of tomorrow, never further.
    @Test func readAsksUntilEndOfTomorrow() async throws {
        let api = MockAPIClient()
        api.stubbedChannelPrograms = [onAir, lateTonight]
        let programmes = try await LiveSchedule.load(channelId: "c1", userId: "u1", api: api, now: now,
                                                     calendar: scheduleCalendar)
        #expect(programmes.map(\.id) == ["p2", "p3"])
        #expect(api.channelProgramsRequests.count == 1)
        let request = try #require(api.channelProgramsRequests.first)
        #expect(request.channelId == "c1")
        #expect(request.until == LiveTvCachePolicy.endOfTomorrow(now: now, calendar: scheduleCalendar))
        #expect(request.until < scheduleDate(month: 12, day: 1, 0, 0))
        #expect(request.until > scheduleDate(day: 30, 23, 59))
    }

    /// A failed read surfaces as an error (the screen keeps what it showed).
    @Test func readFailureThrows() async {
        let api = MockAPIClient()
        api.channelProgramsError = MockError.genericFailure
        await #expect(throws: (any Error).self) {
            _ = try await LiveSchedule.load(channelId: "c1", userId: "u1", api: api, now: now,
                                            calendar: scheduleCalendar)
        }
    }

    /// The list re-reads just after the programme on air ends.
    @Test func reReadJustAfterTheOnAirProgrammeEnds() {
        #expect(LiveTvRefresh.nextDelay(airing: [ended, onAir, lateTonight], now: now) == 15 * 60 + 1)
    }

    /// Fix round 1 (I1): the next read is at local midnight when the
    /// programme on air runs past it — 23:50, on air until 01:30 → 00:00.
    @Test func nextReadIsCappedAtMidnight() {
        let lateNow = scheduleDate(23, 50)
        let overnight = scheduleProgramme("night", from: scheduleDate(23, 0), to: scheduleDate(day: 30, 1, 30))
        #expect(LiveSchedule.nextReadDelay([overnight], now: lateNow, calendar: scheduleCalendar) == 10 * 60)
        // Ending before midnight: just after its end, as before.
        #expect(LiveSchedule.nextReadDelay([ended, onAir, lateTonight], now: now, calendar: scheduleCalendar)
                == 15 * 60 + 1)
        // Nothing on air: the no-guide delay, still capped by midnight.
        #expect(LiveSchedule.nextReadDelay([], now: scheduleDate(23, 59).addingTimeInterval(30), calendar: scheduleCalendar) == 30)
    }

    /// The read made at midnight asks up to the end of the NEW tomorrow.
    @Test func midnightReadMovesTheHorizon() async throws {
        let api = MockAPIClient()
        let midnight = scheduleDate(day: 30, 0, 0)
        _ = try await LiveSchedule.load(channelId: "c1", userId: "u1", api: api, now: midnight,
                                        calendar: scheduleCalendar)
        let request = try #require(api.channelProgramsRequests.first)
        #expect(request.until > scheduleDate(month: 12, day: 1, 23, 59))
        #expect(request.until < scheduleDate(month: 12, day: 2, 0, 0))
    }

    /// A programme id listed twice is kept once, at its first place.
    @Test func duplicateIdsKeptOnce() {
        let twin = scheduleProgramme("p3", from: scheduleDate(23, 30), to: scheduleDate(day: 30, 0, 30))
        let sections = LiveSchedule.sections([onAir, lateTonight, twin, tomorrowMorning], now: now,
                                             calendar: scheduleCalendar)
        #expect(sections.first?.1.map(\.id) == ["p2", "p3"])
        #expect(sections.last?.1.map(\.id) == ["p4"])
    }

    @Test func onAirIdAndCancellation() {
        #expect(LiveSchedule.onAirId([ended, onAir, lateTonight], now: now) == "p2")
        #expect(LiveSchedule.onAirId([lateTonight], now: now) == nil)
        #expect(LiveSchedule.isCancellation(CancellationError()))
        #expect(LiveSchedule.isCancellation(URLError(.cancelled)))
        #expect(!LiveSchedule.isCancellation(URLError(.timedOut)))
    }
}

// MARK: - Favourites everywhere (Task 8)

@Suite("Live TV favourite star in the player")
struct LivePlayerFavouriteTests {
    /// After a star the player zaps in the NEW order (ONE-order RULE): c
    /// starred moves first, so from a the previous is c and the next is b.
    @Test func starRebuildsTheOrder() throws {
        let before = [liveChannel("a", favourite: false), liveChannel("b", favourite: false),
                      liveChannel("c", favourite: false)]
        let old = LiveChannelNavigation.build(for: "a", in: before)
        #expect(old.previous?.id == "c" && old.next?.id == "b")      // wrap-around before
        let fresh = [liveChannel("c", favourite: true), liveChannel("a", favourite: false),
                     liveChannel("b", favourite: false)]             // the server's order after the star
        let rebuilt = try #require(LiveChannelNavigation.rebuiltAfterStar(heading: "a", fresh: fresh))
        #expect(rebuilt.previous?.id == "c")
        #expect(rebuilt.next?.id == "b")
        let navigator = try #require(rebuilt.navigator)
        #expect(navigator("c")?.1?.id == "a")                        // c → a → b → c
        #expect(navigator("b")?.1?.id == "c")
        // From b the order really changed: next was c → a… now c, previous a.
        let fromB = try #require(LiveChannelNavigation.rebuiltAfterStar(heading: "b", fresh: fresh))
        #expect(fromB.previous?.id == "a" && fromB.next?.id == "c")
    }

    /// A re-read that does not list the channel headed to (or lists nothing)
    /// never takes zapping away: the player keeps the navigator it has.
    @Test func aReadWithoutTheHeadingChannelKeepsTheOldNavigation() {
        let fresh = [liveChannel("b", favourite: true), liveChannel("c", favourite: false)]
        #expect(LiveChannelNavigation.rebuiltAfterStar(heading: "a", fresh: fresh) == nil)
        #expect(LiveChannelNavigation.rebuiltAfterStar(heading: "a", fresh: []) == nil)
    }

    /// The store path end to end: the star written through the ONE owner,
    /// its re-read lands, and the provider's next read rebuilds the order.
    @MainActor @Test func theOwnersWriteThenTheProvidersReadGiveTheNewOrder() async throws {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = [liveChannel("a", favourite: false), liveChannel("b", favourite: false),
                                   liveChannel("c", favourite: false)]
        let store = LiveTvStore()
        await store.refresh(using: app)
        let favourites = LivePlayerFavourites(store: store, appState: app, toasts: ToastCenter(),
                                              loc: LocalizationManager())
        let channel = try #require(store.channels.first { $0.id == "c" })
        #expect(!favourites.isFavorite(channel))
        api.stubbedLiveChannels = [liveChannel("c", favourite: true), liveChannel("a", favourite: false),
                                   liveChannel("b", favourite: false)]   // the server after the write
        await favourites.toggle(channel)
        #expect(api.setFavoriteCalls.map(\.favorite) == [true])
        #expect(store.channels.map(\.id) == ["c", "a", "b"])            // the page / list see it too
        // The owner's pending flag gave way to the list read after the write:
        // the star is read on the FRESH channel (the player re-reads before
        // it lets go of its own pending glyph).
        #expect(favourites.isFavorite(try #require(store.channels.first { $0.id == "c" })))
        let fresh = try await api.getLiveTvChannels(userId: "u1")
        let rebuilt = try #require(LiveChannelNavigation.rebuiltAfterStar(heading: "a", fresh: fresh))
        #expect(rebuilt.previous?.id == "c" && rebuilt.next?.id == "b")
    }
}

@Suite("Live TV player favourite labels")
struct LivePlayerFavouriteLabelTests {
    /// The star's VoiceOver labels are the player's own, distinct, and read
    /// in the app's language.
    @Test func labelsComeFromTheTables() {
        let hud = PlayerHUDAccessibility { key in [
            "player.live.favourite.add": "Ajouter la chaîne aux favoris",
            "player.live.favourite.remove": "Retirer la chaîne des favoris"
        ][key] ?? key }
        #expect(hud.addFavourite == "Ajouter la chaîne aux favoris")
        #expect(hud.removeFavourite == "Retirer la chaîne des favoris")
        #expect(hud.controlLabels.contains(hud.addFavourite))
        #expect(hud.controlLabels.contains(hud.removeFavourite))
    }
}

// MARK: - Réglages → « TV en direct » (plan Task 9)

@Suite("Live TV settings visibility")
struct LiveTvSettingsVisibilityTests {
    /// The category: wherever Live TV is available, and also for a manager
    /// whose server has no channel yet (Conflict C3) — on both platforms since
    /// lot 6 brought the sources to Apple TV; there it holds only the door to
    /// the sources. Never a non-manager without Live TV.
    @Test func categoryShowsWhenAvailableOrForAManager() {
        #expect(LiveTvSettingsVisibility.showsCategory(available: true, canManage: false))
        #expect(LiveTvSettingsVisibility.showsCategory(available: true, canManage: true))
        #expect(LiveTvSettingsVisibility.showsCategory(available: false, canManage: true))
        #expect(!LiveTvSettingsVisibility.showsCategory(available: false, canManage: false))
    }

    /// The door to the sources: a manager, on iPhone / iPad
    /// (`AdminLiveTvScreen`) and on Apple TV (`LiveTvSourcesTVPage`) alike.
    @Test func sourcesDoorForAManager() {
        #expect(LiveTvSettingsVisibility.showsSourcesDoor(canManage: true))
        #expect(!LiveTvSettingsVisibility.showsSourcesDoor(canManage: false))
    }

    /// The manager test, shared by both platforms (the admin view model's
    /// `canManage` forwards to it): administrator AND Live TV management.
    @Test func managerNeedsBothFlags() {
        func policy(admin: Bool?, manage: Bool?) -> UserPolicy {
            var policy = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
            policy.isAdministrator = admin
            policy.enableLiveTvManagement = manage
            return policy
        }
        #expect(LiveTvSettingsVisibility.canManage(policy(admin: true, manage: true)))
        #expect(!LiveTvSettingsVisibility.canManage(policy(admin: true, manage: false)))
        #expect(!LiveTvSettingsVisibility.canManage(policy(admin: false, manage: true)))
        #expect(!LiveTvSettingsVisibility.canManage(policy(admin: nil, manage: nil)))
        #expect(!LiveTvSettingsVisibility.canManage(nil))
    }

    /// « Configurer » in the « TV » tab's empty state: a manager, on every
    /// platform (Réglages → « TV en direct » holds the sources door on both);
    /// never a non-manager.
    @Test func configureForAManager() {
        #expect(LiveTvSettingsVisibility.showsConfigure(canManage: true))
        #expect(!LiveTvSettingsVisibility.showsConfigure(canManage: false))
    }
}

/// Counts the channel re-reads an admin change asks for.
@MainActor
private final class RefreshCounter {
    var count = 0
}

@Suite("Live TV admin changes refresh the channels")
@MainActor
struct LiveTvAdminRefreshTests {
    private func vm(delay: Duration, counter: RefreshCounter) -> AdminLiveTvViewModel {
        let vm = AdminLiveTvViewModel(channelRefreshDelay: delay)
        vm.refreshChannels = { counter.count += 1 }
        return vm
    }

    /// An add re-reads the channels now and once more after the delay — ONE task.
    @Test func addRefreshesNowAndOnceLater() async {
        let api = MockAPIClient()
        let counter = RefreshCounter()
        let vm = vm(delay: .zero, counter: counter)
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/test.m3u"
        #expect(await vm.add(using: api, loc: LocalizationManager()))
        let task = vm.channelRefreshTask
        #expect(task != nil)
        await task?.value
        #expect(counter.count == 2)
    }

    @Test func removeRefreshesNowAndOnceLater() async {
        let api = MockAPIClient()
        api.stubbedLiveTvSources = [LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)]
        let counter = RefreshCounter()
        let vm = vm(delay: .zero, counter: counter)
        let loc = LocalizationManager()
        await vm.load(using: api, loc: loc)
        #expect(await vm.remove(vm.sources[0], using: api, loc: loc))
        await vm.channelRefreshTask?.value
        #expect(counter.count == 2)
    }

    /// A newer change supersedes the waiting re-read: its delayed read never runs.
    @Test func newerChangeCancelsTheWaitingReRead() async {
        let api = MockAPIClient()
        let counter = RefreshCounter()
        let vm = vm(delay: .seconds(3600), counter: counter)
        let loc = LocalizationManager()
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/one.m3u"
        #expect(await vm.add(using: api, loc: loc))
        let first = vm.channelRefreshTask
        #expect(await eventually { counter.count == 1 })

        vm.beginAdd()
        vm.draftAddress = "/config/livetv/two.m3u"
        #expect(await vm.add(using: api, loc: loc))
        let second = vm.channelRefreshTask
        await first?.value                       // cancelled in its wait: returns at once
        #expect(await eventually { counter.count == 2 })
        second?.cancel()
        await second?.value
        #expect(counter.count == 2)              // neither delayed read ran
    }

    /// A refused add and a screen that wired no refresher schedule nothing.
    @Test func nothingScheduledWithoutASuccessOrARefresher() async {
        let api = MockAPIClient()
        api.addLiveTvSourceError = JellyfinError.liveTvSourceUnreadable
        let counter = RefreshCounter()
        let refused = vm(delay: .zero, counter: counter)
        refused.beginAdd()
        refused.draftAddress = "/config/livetv/nope.m3u"
        #expect(await refused.add(using: api, loc: LocalizationManager()) == false)
        #expect(refused.channelRefreshTask == nil)

        let unwired = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        unwired.beginAdd()
        unwired.draftAddress = "/config/livetv/test.m3u"
        #expect(await unwired.add(using: MockAPIClient(), loc: LocalizationManager()))
        #expect(unwired.channelRefreshTask == nil)
        #expect(counter.count == 0)
    }

    /// The post-add note names the « TV » tab when the bar holds it, else the
    /// custom menu (iPhone and iPad, or a customised Apple TV menu, R2) — with
    /// the labels the app actually shows.
    @Test func addedNoteNamesTheTabOrTheMenu() {
        let loc = LocalizationManager()
        let tab = AdminLiveTvViewModel.addedNotePlace(tabIDs: ["home", MenuEntry.liveTvID, "settings"], loc: loc)
        #expect(tab == loc.localized("admin.liveTv.add.where.tab", loc.localized("tab.liveTV")))
        let menu = AdminLiveTvViewModel.addedNotePlace(tabIDs: ["home", "search", "settings"], loc: loc)
        #expect(menu == loc.localized("admin.liveTv.add.where.menu", loc.localized("tab.settings"),
                                      loc.localized("settings.interface"), loc.localized("settings.interface.menu")))
        #expect(tab != menu)
        // The note carries the place and nothing else.
        #expect(loc.localized("admin.liveTv.add.note", tab).hasSuffix(tab + "."))
    }

    /// The French wording is the plan's, exactly.
    @Test func frenchWordingIsExact() throws {
        let table = try #require(Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil,
                                                  forLocalization: "fr"))
        let strings = try #require(NSDictionary(contentsOfFile: table) as? [String: String])
        let tab = String(format: try #require(strings["admin.liveTv.add.where.tab"]), "TV")
        #expect(tab == "l'onglet « TV »")
        let menu = String(format: try #require(strings["admin.liveTv.add.where.menu"]),
                          "Réglages", "Interface", "Menu principal")
        #expect(menu == "le menu personnalisé (Réglages → Interface → Menu principal)")
        #expect(String(format: try #require(strings["admin.liveTv.add.note"]), tab)
                == "Les chaînes apparaîtront dès que le serveur aura lu la liste (cela peut prendre un moment), dans l'onglet « TV ».")
    }

    /// The Apple TV form's − / + buttons: the iOS `Stepper`'s range, 0…99
    /// (0 = « Illimité »), clamped at both ends.
    @Test func tunerCountSteps() {
        #expect(AdminLiveTvViewModel.steppedTunerCount(0, by: -1) == 0)
        #expect(AdminLiveTvViewModel.steppedTunerCount(0, by: 1) == 1)
        #expect(AdminLiveTvViewModel.steppedTunerCount(99, by: 1) == 99)
        #expect(AdminLiveTvViewModel.steppedTunerCount(5, by: -1) == 4)
    }

    /// A new form never resets the drafts of an add still in flight (Apple
    /// TV: Menu leaves the form while the server reads the list, then
    /// « Ajouter une source » is pressed again).
    @Test func beginAddIgnoredWhileAdding() {
        let vm = AdminLiveTvViewModel()
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/a.m3u"
        vm.draftTunerCount = 3
        vm.isAdding = true
        vm.beginAdd()
        #expect(vm.draftAddress == "/config/livetv/a.m3u")
        #expect(vm.draftTunerCount == 3)
        vm.isAdding = false
        vm.beginAdd()
        #expect(vm.draftAddress.isEmpty)
        #expect(vm.draftTunerCount == 0)
    }

    /// Both screens read a source through the view model's helpers: one
    /// wording for the type, the streams, and the removal message.
    @Test func sourceWordingIsShared() {
        let loc = LocalizationManager()
        #expect(AdminLiveTvViewModel.streamsLabel(0, loc: loc) == loc.localized("admin.liveTv.streams.unlimited"))
        #expect(AdminLiveTvViewModel.streamsLabel(4, loc: loc) == loc.counted("admin.liveTv.streams", 4))
        #expect(AdminLiveTvViewModel.typeLabel(for: .hdHomeRun, loc: loc) == "HDHomeRun")
        #expect(AdminLiveTvViewModel.typeLabel(for: .other(""), loc: loc) == loc.localized("admin.liveTv.type.unknown"))
        let m3u = LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)
        #expect(AdminLiveTvViewModel.removalMessage(for: m3u, loc: loc)
                == loc.localized("admin.liveTv.remove.message", "/a.m3u"))
        let tuner = LiveTvSource(id: "b", kind: .hdHomeRun, url: "http://hd", friendlyName: "Salon", tunerCount: 2)
        #expect(AdminLiveTvViewModel.removalMessage(for: tuner, loc: loc)
                .hasSuffix(loc.localized("admin.liveTv.remove.notReAddable")))
        // An unnamed source is named by its address, shown without its query.
        let secret = LiveTvSource(id: "c", kind: .m3u, url: "http://h/l.m3u?password=x", friendlyName: nil, tunerCount: 0)
        #expect(AdminLiveTvViewModel.removalMessage(for: secret, loc: loc)
                == loc.localized("admin.liveTv.remove.message", "http://h/l.m3u"))
        #expect(AdminLiveTvViewModel.icon(for: .m3u) != AdminLiveTvViewModel.icon(for: .hdHomeRun))
    }
}

#if os(tvOS)
@Suite("Live TV sources page per account")
@MainActor
struct LiveTvSourcesPageAccountTests {
    /// Another account closes the Apple TV sources page: its list (and the
    /// id a removal would send) belonged to the previous account.
    @Test func accountChangeClosesTheSourcesPage() {
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = .liveTV
        nav.showsAboutPage = true
        nav.liveTvSourcesPage = .add
        nav.closeAccountScopedPages()
        #expect(nav.liveTvSourcesPage == nil)
        #expect(nav.selectedCategory == nil)
        #expect(!nav.showsAboutPage)
    }
}
#endif

/// Case 2 (24/12, seen): a non-admin found the previous account's
/// Administration (iPhone) and its provider's address (« TV en direct »).
@Suite("Settings pages per account")
@MainActor
struct SettingsPagesPerAccountTests {
    @Test(arguments: [SettingsCategory.administration, .requests, .liveTV])
    func anAccountChangeClosesTheAccountsOwnCategories(_ category: SettingsCategory) {
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = category
        nav.requestsPage = .pending
        nav.requestsUserId = "u1"
        nav.closeAccountScopedPages()
        #expect(nav.selectedCategory == nil)
        #expect(nav.requestsPage == nil)
        #expect(nav.requestsUserId == nil)
    }

    /// The others follow the new account by themselves: they stay open (a
    /// switch is also made FROM Compte and Serveur), their sub-pages close.
    @Test(arguments: [SettingsCategory.appearance, .interface, .playback, .account, .server])
    func anAccountChangeKeepsTheOthers(_ category: SettingsCategory) {
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = category
        nav.selectedInterfaceSub = .menu
        nav.showsAppIconPage = true
        nav.closeAccountScopedPages()
        #expect(nav.selectedCategory == category)
        #expect(nav.selectedInterfaceSub == nil)
        #expect(!nav.showsAppIconPage)
    }
}

// MARK: - Task 9, fix round 1

@Suite("Live TV channel list title")
struct LiveChannelListTitleTests {
    /// The title follows the filter (the « Favoris » chip flips both), so
    /// Réglages' « Chaînes favorites » is not titled « Toutes les chaînes ».
    @Test func titleFollowsTheFilter() {
        #expect(LiveChannelListFilter.all.titleKey == "liveTv.allChannels")
        #expect(LiveChannelListFilter.favourites.titleKey == "settings.liveTv.favourites")
    }
}

@Suite("Live TV channel cache drop")
struct LiveTvChannelCacheDropTests {
    /// The real client drops the channel list by name, and only it.
    @Test func clientDropsOnlyTheChannelList() {
        let api = JellyfinAPIClient()
        api.cache.set("livetv-channels-u1", value: [liveChannel("c1")], ttl: 60)
        api.cache.set("item-x-u1", value: "kept", ttl: 60)
        api.invalidateLiveTvChannels()
        let channels: [LiveChannel]? = api.cache.get("livetv-channels-u1")
        let other: String? = api.cache.get("item-x-u1")
        #expect(channels == nil)
        #expect(other == "kept")
    }
}

/// The order of the channel re-read's steps.
@MainActor
private final class ChannelReadLog {
    var events: [String] = []
}

/// Records the mock's reads and cache drops, from any isolation.
private final class ServerReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ event: String) { lock.withLock { storage.append(event) } }
    var events: [String] { lock.withLock { storage } }
}

@Suite("Live TV admin re-read reaches the server")
@MainActor
struct LiveTvAdminReReadTests {
    /// The cache is dropped before EACH read: the immediate read caches the
    /// server's answer from before it finished the change, and the delayed
    /// read must not be served from it.
    @Test func cacheIsDroppedBeforeEachRead() async {
        let log = ChannelReadLog()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        vm.refreshChannels = { log.events.append("read") }
        vm.invalidateChannels = { log.events.append("drop") }
        vm.beginAdd()
        vm.draftAddress = "/config/livetv/test.m3u"
        #expect(await vm.add(using: MockAPIClient(), loc: LocalizationManager()))
        await vm.channelRefreshTask?.value
        #expect(log.events == ["drop", "read", "drop", "read"])
    }

    /// Wired as the screen wires it, against the store: the delayed read asks
    /// the server (the mock counts its reads), after the cache was dropped.
    @Test func delayedReadAsksTheServer() async {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = [liveChannel("c1")]
        let reads = ServerReadLog()
        api.onGetLiveTvChannels = { reads.append("read") }
        api.onInvalidateLiveTvChannels = { reads.append("drop") }
        let store = LiveTvStore()
        let vm = AdminLiveTvViewModel(channelRefreshDelay: .zero)
        vm.refreshChannels = { await store.refresh(using: app) }
        vm.invalidateChannels = { app.apiClient.invalidateLiveTvChannels() }
        api.stubbedLiveTvSources = [LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)]
        let loc = LocalizationManager()
        await vm.load(using: api, loc: loc)
        #expect(await vm.remove(vm.sources[0], using: api, loc: loc))
        await vm.channelRefreshTask?.value
        #expect(reads.events == ["drop", "read", "drop", "read"])
        #expect(api.liveChannelsCallCount == 2)
        #expect(store.isAvailable)
    }
}

// MARK: - Status (library hub, lot 5)

/// Records `onStatusChanged` calls.
@MainActor
private final class StatusRecorder {
    var statuses: [LiveTvStatus] = []
}

/// « Not known yet » is told from « the server has none » and from « capped »
/// (`LiveTvAvailability.status`, `LiveTvStore.status`): the « TV » tab a user
/// asked for stays on an absent server, never on a capped profile.
@Suite("Live TV status")
struct LiveTvStatusTests {
    @Test func statusTellsUnknownFromAbsent() {
        typealias A = LiveTvAvailability
        // Nothing read yet: the account not loaded, or a failed first read.
        #expect(A.status(policyAllows: nil, ageCapped: false, channelCount: nil, confirmedThisSession: false) == .unknown)
        #expect(A.status(policyAllows: true, ageCapped: false, channelCount: nil, confirmedThisSession: false) == .unknown)
        #expect(A.status(policyAllows: nil, ageCapped: false, channelCount: 3, confirmedThisSession: false) == .unknown)
        // Definite noes.
        #expect(A.status(policyAllows: false, ageCapped: false, channelCount: nil, confirmedThisSession: true) == .absent)
        #expect(A.status(policyAllows: true, ageCapped: false, channelCount: 0, confirmedThisSession: true) == .absent)
        // The cap wins over everything, channels included.
        #expect(A.status(policyAllows: true, ageCapped: true, channelCount: 3, confirmedThisSession: true) == .capped)
        #expect(A.status(policyAllows: false, ageCapped: true, channelCount: 0, confirmedThisSession: false) == .capped)
        // A yes, and a failed re-read after a confirmed yes.
        #expect(A.status(policyAllows: true, ageCapped: false, channelCount: 3, confirmedThisSession: false) == .available)
        #expect(A.status(policyAllows: true, ageCapped: false, channelCount: nil, confirmedThisSession: true) == .available)
        #expect(A.status(policyAllows: nil, ageCapped: false, channelCount: nil, confirmedThisSession: true) == .available)

        // `decide` is exactly « the status is available ».
        for policy in [Bool?.none, true, false] {
            for capped in [false, true] {
                for count in [Int?.none, 0, 3] {
                    for confirmed in [false, true] {
                        #expect(A.decide(policyAllows: policy, ageCapped: capped, channelCount: count,
                                         confirmedThisSession: confirmed)
                            == (A.status(policyAllows: policy, ageCapped: capped, channelCount: count,
                                         confirmedThisSession: confirmed) == .available))
                    }
                }
            }
        }
    }

    @MainActor @Test func storeStatusFollowsTheServer() async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        let recorder = StatusRecorder()
        store.onStatusChanged = { recorder.statuses.append($0) }
        #expect(store.status == .unknown)                    // nothing before any answer

        api.liveChannelsError = MockError.genericFailure     // a failed first read
        await store.refresh(using: app)
        #expect(store.status == .unknown)
        #expect(recorder.statuses.isEmpty)                   // no real change

        api.liveChannelsError = nil
        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        #expect(store.status == .available)
        #expect(store.isAvailable)
        await store.refresh(using: app)                      // the same answer again
        #expect(recorder.statuses == [.available])

        api.stubbedLiveChannels = []
        await store.refresh(using: app)
        #expect(store.status == .absent)
        #expect(!store.isAvailable)

        app.settingsDefaults.set(12, forKey: SettingsKey.privacyMaxContentAge)
        await store.refresh(using: app)
        #expect(store.status == .capped)
        #expect(recorder.statuses == [.available, .absent, .capped])
    }

    @MainActor @Test func resetLeavesStatusUnknown() async {
        let (app, api) = signedInApp()
        let (store, flips) = observedStore()
        let recorder = StatusRecorder()
        store.onStatusChanged = { recorder.statuses.append($0) }
        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        #expect(store.status == .available)

        store.reset()
        #expect(store.status == .unknown)
        #expect(!store.isAvailable)
        #expect(store.channels.isEmpty)
        #expect(recorder.statuses == [.available, .unknown])
        #expect(flips.flips == [true, false])                // `onAvailabilityChanged` keeps its meaning

        // Signed out: unknown too, never « absent ».
        app.currentUserId = nil
        await store.refresh(using: app)
        #expect(store.status == .unknown)
        #expect(recorder.statuses == [.available, .unknown])
    }

    // MARK: Task 8 — the root wiring (`LiveTvMenuLink`), the cap known at once

    private static let hubTabs = ["home", "library", "search", "settings"]
    private static let hubTabsWithTv = ["home", "library", "livetv", "search", "settings"]

    /// An iPhone menu, default mode, hub on, « TV » asked for — the bar that
    /// shows a requested « TV » without Live TV.
    @MainActor
    private func requestingMenu() -> MenuConfigStore {
        let menu = MenuConfigStore(capacity: 5, defaults: .isolatedForTesting())
        menu.activate(serverId: "s", knownServerIds: ["s"])
        menu.setLibraryHub(true)
        menu.setLiveTvInBar(true)
        return menu
    }

    /// Every status the store emits, with the bar right after it (the menu's
    /// link runs first): what any render could have seen.
    @MainActor
    private final class BarRecorder {
        var steps: [(status: LiveTvStatus, tabs: [String])] = []
    }

    @MainActor
    private func recordBar(_ store: LiveTvStore, _ menu: MenuConfigStore) -> BarRecorder {
        let recorder = BarRecorder()
        let link = store.onStatusChanged
        store.onStatusChanged = { status in
            link(status)
            recorder.steps.append((status, menu.resolvedTabs.map(\.id)))
        }
        return recorder
    }

    @MainActor @Test func aCappedStatusHidesARequestedTvAndUncappingBringsItBack() async {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = []                         // the server has no channel: requested « TV » stays
        // Default bar with the hub.
        let menu = requestingMenu()
        // Custom content-type menu with « TV » ticked.
        let custom = MenuConfigStore(capacity: 5, defaults: .isolatedForTesting())
        custom.activate(serverId: "s", knownServerIds: ["s"])
        custom.setMode(.custom)
        custom.setLiveTvAvailable(true)
        #expect(custom.toggle(MenuEntry.seriesID) == .disabled)
        #expect(custom.toggle(MenuEntry.liveTvID) == .enabled)

        let store = LiveTvStore()
        LiveTvMenuLink.connect(store, to: menu)
        await store.refresh(using: app)
        #expect(store.status == .absent)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabsWithTv)
        let other = LiveTvStore()
        LiveTvMenuLink.connect(other, to: custom)
        await other.refresh(using: app)
        #expect(custom.resolvedTabs.map(\.id) == ["home", "movies", "livetv", "search", "settings"])

        app.settingsDefaults.set(12, forKey: SettingsKey.privacyMaxContentAge)
        await store.refresh(using: app)
        await other.refresh(using: app)
        #expect(store.status == .capped)
        #expect(menu.liveTvCapped && custom.liveTvCapped)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabs, "default bar: a capped profile never sees « TV »")
        #expect(custom.resolvedTabs.map(\.id) == ["home", "movies", "search", "settings"], "custom menu too")
        #expect(menu.liveTvInBar, "the request survives the cap")

        app.settingsDefaults.set(0, forKey: SettingsKey.privacyMaxContentAge)
        await store.refresh(using: app)
        await other.refresh(using: app)
        #expect(!menu.liveTvCapped && !custom.liveTvCapped)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabsWithTv, "uncapped: the request is back")
        #expect(custom.resolvedTabs.map(\.id) == ["home", "movies", "livetv", "search", "settings"])
    }

    /// The root's switch path: `reset(using:)` then a refresh in its own task.
    /// A capped account's « TV » is never in the bar between the two — the
    /// status goes straight to `.capped`, never through `.unknown` — WHEN the
    /// cap is known locally. At a real switch only the device cap is: the new
    /// user's record (the server cap) is read after the reset, so the legs
    /// below that pre-load it model the state once `refreshCurrentUser` has
    /// answered, not the switch itself (`switchToALastSeenCappedAccount`,
    /// `anUnreadPolicyIsNoServerCapForANeverSeenAccount`).
    @MainActor @Test func afterAResetACappedProfilesTabNeverAppears() async {
        // Device cap, then a server cap whose policy is known: both local.
        for serverCapped in [false, true] {
            let (app, api) = signedInApp(policy: livePolicy(maxRating: serverCapped ? 12 : nil))
            if !serverCapped { app.settingsDefaults.set(12, forKey: SettingsKey.privacyMaxContentAge) }
            api.stubbedLiveChannels = [liveChannel("c1")]
            let menu = requestingMenu()
            let store = LiveTvStore()
            LiveTvMenuLink.connect(store, to: menu)
            let recorder = recordBar(store, menu)

            // Launch: the seed right after `restoreSession`, before any answer.
            store.applyKnownCap(using: app)
            #expect(store.status == .capped)
            #expect(menu.resolvedTabs.map(\.id) == Self.hubTabs)

            store.reset(using: app)                          // account / user observer
            #expect(store.status == .capped)
            #expect(menu.resolvedTabs.map(\.id) == Self.hubTabs)
            await store.refresh(using: app)                  // the next answer
            #expect(store.status == .capped)
            #expect(api.liveChannelsCallCount == 0, "a capped profile asks nothing")
            #expect(recorder.steps.map(\.status) == [.capped], "never through .unknown")
            #expect(recorder.steps.allSatisfy { !$0.tabs.contains(MenuEntry.liveTvID) })
        }

        // From an uncapped account with Live TV to a capped one: the bar never
        // shows « TV » once the switch has started.
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = [liveChannel("c1")]
        let menu = requestingMenu()
        let store = LiveTvStore()
        LiveTvMenuLink.connect(store, to: menu)
        await store.refresh(using: app)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabsWithTv)
        let recorder = recordBar(store, menu)
        var capped = UserDto()
        capped.id = "u2"
        capped.policy = livePolicy(maxRating: 12)
        app.currentUserId = "u2"
        app.currentUser = capped
        store.reset(using: app)
        await store.refresh(using: app)
        #expect(recorder.steps.map(\.status) == [.capped])
        #expect(recorder.steps.allSatisfy { !$0.tabs.contains(MenuEntry.liveTvID) })
        #expect(api.liveChannelsCallCount == 1, "only the first account's read")
    }

    /// An app state on server « S1 » (so the account key `S1|<user>` exists,
    /// as in a real session), signed in as `userId`, the user record NOT read
    /// — the state at a cold start or right after a switch.
    @MainActor
    private func accountApp(userId: String = "u1", defaults: UserDefaults = .isolatedForTesting())
        -> (AppState, MockAPIClient) {
        let api = MockAPIClient()
        let keychain = MockKeychain()
        keychain.savedActiveServerId = "S1"
        let app = AppState(apiClient: api, keychain: keychain)
        app.settingsDefaults = defaults
        app.loadServersFromKeychain()
        app.isAuthenticated = true
        app.currentUserId = userId
        return (app, api)
    }

    @MainActor
    private func record(_ userId: String, policy: UserPolicy) -> UserDto {
        var user = UserDto()
        user.id = userId
        user.policy = policy
        return user
    }

    /// A custom content-type menu with « TV » ticked.
    @MainActor
    private func customRequestingMenu() -> MenuConfigStore {
        let menu = MenuConfigStore(capacity: 5, defaults: .isolatedForTesting())
        menu.activate(serverId: "s", knownServerIds: ["s"])
        menu.setMode(.custom)
        menu.setLiveTvAvailable(true)
        _ = menu.toggle(MenuEntry.seriesID)
        _ = menu.toggle(MenuEntry.liveTvID)
        menu.setLiveTvAvailable(false)
        return menu
    }

    /// A NEVER-SEEN account (no last known cap) with an unread policy counts
    /// as uncapped — the requested « TV » shows (no launch flash for every
    /// uncapped user); the device cap still applies at once.
    @MainActor @Test func anUnreadPolicyIsNoServerCapForANeverSeenAccount() async {
        let (app, _) = accountApp()
        #expect(app.activeAccountKey == "S1|u1")
        let menu = requestingMenu()
        let store = LiveTvStore()
        LiveTvMenuLink.connect(store, to: menu)
        store.reset(using: app)
        store.applyKnownCap(using: app)
        #expect(store.status == .unknown)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabsWithTv)

        app.settingsDefaults.set(12, forKey: SettingsKey.privacyMaxContentAge)
        store.reset(using: app)
        #expect(store.status == .capped)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabs)

        // Signed out: never capped, whatever the device says.
        app.currentUserId = nil
        store.reset(using: app)
        #expect(store.status == .unknown)
    }

    /// Cold start of an account last SEEN capped by its server, « TV »
    /// requested (default hub bar and custom menu): the record is not read,
    /// yet the tab never appears — launch seed, reset, refresh.
    @MainActor @Test func lastSeenCappedStaysHiddenFromColdStart() async {
        let defaults = UserDefaults.isolatedForTesting()
        LiveTvCapMemory.record(true, for: "S1|u1", defaults: defaults)
        let (app, api) = accountApp(defaults: defaults)
        api.stubbedLiveChannels = [liveChannel("c1")]
        for menu in [requestingMenu(), customRequestingMenu()] {
            let requested = menu.resolvedTabs.map(\.id)
            #expect(requested.contains(MenuEntry.liveTvID))
            let store = LiveTvStore()
            LiveTvMenuLink.connect(store, to: menu)
            let recorder = recordBar(store, menu)
            store.applyKnownCap(using: app)              // right after restoreSession
            #expect(!menu.resolvedTabs.contains { $0.id == MenuEntry.liveTvID })
            store.reset(using: app)                      // the account / user observers
            await store.refresh(using: app)              // the follow-up refresh
            #expect(store.status == .capped)
            #expect(recorder.steps.map(\.status) == [.capped])
            #expect(recorder.steps.allSatisfy { !$0.tabs.contains(MenuEntry.liveTvID) })
        }
        #expect(api.liveChannelsCallCount == 0, "nothing read without the policy")
    }

    /// The same account answered uncapped: the tab comes back and the
    /// remembered cap is cleared.
    @MainActor @Test func answeredUncappedBringsTheTabBack() async {
        let defaults = UserDefaults.isolatedForTesting()
        LiveTvCapMemory.record(true, for: "S1|u1", defaults: defaults)
        let (app, api) = accountApp(defaults: defaults)
        api.stubbedLiveChannels = []
        let menu = requestingMenu()
        let store = LiveTvStore()
        LiveTvMenuLink.connect(store, to: menu)
        store.applyKnownCap(using: app)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabs)

        app.currentUser = record("u1", policy: livePolicy())   // refreshCurrentUser answered
        store.applyKnownCap(using: app)                         // onCurrentUserRefreshed, synchronously
        #expect(!LiveTvCapMemory.isServerCapped("S1|u1", defaults: defaults), "the bit is cleared")
        await store.refresh(using: app)
        #expect(store.status == .absent)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabsWithTv, "asked for: it is back")
    }

    /// A switch from an uncapped account to one last seen capped: the record
    /// still in memory is the previous account's (as at a real switch), and
    /// the requested « TV » never appears for the new one.
    @MainActor @Test func switchToALastSeenCappedAccount() async {
        let defaults = UserDefaults.isolatedForTesting()
        LiveTvCapMemory.record(true, for: "S1|u2", defaults: defaults)
        let (app, api) = accountApp(defaults: defaults)
        app.currentUser = record("u1", policy: livePolicy())
        api.stubbedLiveChannels = [liveChannel("c1")]
        let menu = requestingMenu()
        let store = LiveTvStore()
        LiveTvMenuLink.connect(store, to: menu)
        await store.refresh(using: app)
        #expect(store.status == .available)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabsWithTv)
        #expect(!LiveTvCapMemory.isServerCapped("S1|u1", defaults: defaults))

        let recorder = recordBar(store, menu)
        app.currentUserId = "u2"                                // `currentUser` still u1's
        store.reset(using: app)
        await store.refresh(using: app)
        #expect(recorder.steps.map(\.status) == [.capped])
        #expect(recorder.steps.allSatisfy { !$0.tabs.contains(MenuEntry.liveTvID) })
        #expect(api.liveChannelsCallCount == 1, "only the first account's read")
    }

    /// Offline (the record cannot be read, the channel read fails): an account
    /// last seen capped stays hidden.
    @MainActor @Test func offlineStaysHidden() async {
        let defaults = UserDefaults.isolatedForTesting()
        LiveTvCapMemory.record(true, for: "S1|u1", defaults: defaults)
        let (app, api) = accountApp(defaults: defaults)
        api.liveChannelsError = MockError.genericFailure
        let menu = requestingMenu()
        let store = LiveTvStore()
        LiveTvMenuLink.connect(store, to: menu)
        store.reset(using: app)
        await store.refresh(using: app)
        await store.refresh(using: app)
        #expect(store.status == .capped)
        #expect(menu.resolvedTabs.map(\.id) == Self.hubTabs)
    }

    /// The remembered cap is per account, the cap only, and goes with the
    /// account (or its server).
    @MainActor @Test func capMemoryIsForgottenWithTheAccount() {
        let defaults = UserDefaults.isolatedForTesting()
        LiveTvCapMemory.record(true, for: "S1|u1", defaults: defaults)
        LiveTvCapMemory.record(true, for: "S1|u2", defaults: defaults)
        LiveTvCapMemory.record(true, for: "S2|u1", defaults: defaults)
        #expect(LiveTvCapMemory.isServerCapped("S1|u1", defaults: defaults))
        #expect(!LiveTvCapMemory.isServerCapped("S1|u3", defaults: defaults))
        LiveTvCapMemory.forget("S1|u1", defaults: defaults)
        #expect(!LiveTvCapMemory.isServerCapped("S1|u1", defaults: defaults))
        LiveTvCapMemory.forgetServer("S1", defaults: defaults)
        #expect(!LiveTvCapMemory.isServerCapped("S1|u2", defaults: defaults))
        #expect(LiveTvCapMemory.isServerCapped("S2|u1", defaults: defaults))
        LiveTvCapMemory.record(false, for: "S2|u1", defaults: defaults)
        #expect(defaults.object(forKey: SettingsKey.liveTvServerCapped) == nil, "nothing left, nothing stored")
    }

    /// A cap set while a read that started uncapped is out: the cap wins,
    /// the late answer is dropped.
    @MainActor @Test func aKnownCapSupersedesARefreshInFlight() async {
        let (app, api) = signedInApp()
        api.stubbedLiveChannels = [liveChannel("c1")]
        let store = LiveTvStore()
        let gate = TestLatch()
        api.onGetLiveTvChannels = { await gate.wait() }
        let pending = Task { await store.refresh(using: app) }
        #expect(await eventually { api.liveChannelsCallCount == 1 })
        app.settingsDefaults.set(12, forKey: SettingsKey.privacyMaxContentAge)
        store.applyKnownCap(using: app)
        gate.open()
        await pending.value
        #expect(store.status == .capped)
        #expect(store.channels.isEmpty)
    }

    /// The empty state never flips to the generic error on a flaky read: a
    /// failed read after a definite no keeps it; a reset forgets it; an
    /// unknown alone never shows it.
    @MainActor @Test func theAbsentStateSurvivesAFailedRead() async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        api.liveChannelsError = MockError.genericFailure
        await store.refresh(using: app)
        #expect(store.status == .unknown)
        #expect(!store.showsAbsentState, "an unknown is never « absent »")

        api.liveChannelsError = nil
        api.stubbedLiveChannels = []
        await store.refresh(using: app)
        #expect(store.status == .absent)
        #expect(store.showsAbsentState)

        api.liveChannelsError = MockError.genericFailure
        await store.refresh(using: app)
        #expect(store.status == .unknown, "the formula: only a confirmed yes survives a failed read")
        #expect(store.lastKnownStatus == .absent)
        #expect(store.showsAbsentState, "the page keeps its empty state")

        api.liveChannelsError = nil
        api.stubbedLiveChannels = [liveChannel("c1")]
        await store.refresh(using: app)
        #expect(!store.showsAbsentState)

        api.stubbedLiveChannels = []
        await store.refresh(using: app)
        store.reset(using: app)
        #expect(store.lastKnownStatus == .unknown)
        #expect(!store.showsAbsentState, "another account knows nothing yet")
    }

    /// The manager input follows the signed-in user's record only.
    @MainActor @Test func canManageFollowsTheSignedInUser() {
        var policy = livePolicy()
        policy.isAdministrator = true
        policy.enableLiveTvManagement = true
        let (app, _) = signedInApp(policy: policy)
        let menu = MenuConfigStore(capacity: 5, defaults: .isolatedForTesting())
        LiveTvMenuLink.syncCanManage(menu, appState: app)
        #expect(menu.liveTvCanManage)
        app.currentUserId = "u2"                              // the record is still u1's
        LiveTvMenuLink.syncCanManage(menu, appState: app)
        #expect(!menu.liveTvCanManage)
    }
}

// MARK: - Final review fixes

/// « Configurer » (the « TV » page's absent state) → Réglages → « TV en
/// direct »: the route closes every deeper Réglages page — through the one
/// shared `closeSubPages()` — opens the category with the setup request
/// pending (tvOS: on the sources list, the assistant is that page's call),
/// and asks for the Réglages tab.
@Suite("Live TV settings route")
@MainActor
struct LiveTvSettingsRouteTests {
    @Test func configureLandsOnTheLiveTvCategory() {
        let (app, _) = signedInApp()
        let nav = SettingsNavCoordinator()
        nav.selectedCategory = .appearance
        nav.selectedInterfaceSub = .menu
        nav.showsAppIconPage = true
        nav.requestsUserId = "u2"
        #if os(tvOS)
        nav.liveTvSourcesPage = .add
        #endif

        LiveTvSettingsRoute.open(appState: app, settingsNav: nav)

        #expect(nav.selectedCategory == .liveTV)
        #expect(nav.selectedInterfaceSub == nil)
        #expect(!nav.showsAppIconPage)
        #expect(nav.requestsUserId == nil)
        #expect(nav.requestsPage == nil)
        #expect(nav.pendingLiveTvSetup)
        #if os(tvOS)
        // The open form is closed: the route lands on the list, never deeper.
        #expect(nav.liveTvSourcesPage == .list)
        #endif
        #expect(app.pendingDeepLinkTabId == MenuEntry.settingsID)
    }

    /// The removal confirmation says where to put « TV » back: both variants
    /// carry the same placeholders in every language (three places for
    /// anyone, one joined place for a manager).
    @Test func removalMessagesKeepTheirPlaces() {
        let variants: [(key: String, placeholders: [String])] = [
            ("liveTv.remove.message", ["%1$@", "%2$@", "%3$@"]),
            ("liveTv.remove.message.manager", ["%@"])
        ]
        for code in AppLanguage.supported {
            let bundle = Bundle.localizedBundle(for: code)
            for variant in variants {
                let text = bundle.localizedString(forKey: variant.key, value: nil, table: nil)
                #expect(text != variant.key, "\(code) \(variant.key)")
                for placeholder in variant.placeholders {
                    #expect(text.contains(placeholder), "\(code) \(variant.key) \(placeholder)")
                }
                #expect(text.components(separatedBy: "%").count - 1 == variant.placeholders.count, "\(code) \(variant.key)")
            }
        }
    }
}

// MARK: - The admin status line follows the guide refresh's end

@Suite("Live TV status line after the guide refresh")
@MainActor
struct GuideCoverageRefreshEndTests {
    private func guided(_ id: String) -> LiveChannel {
        var dto = BaseItemDto()
        dto.id = id
        dto.name = id
        var current = BaseItemDto()
        current.name = "Le journal"
        dto.currentProgram = current
        return LiveChannel(dto: dto)
    }

    /// The bench's sequence (fix round 2): the screen open on a guide with
    /// nothing airing (« 0 chaîne sur 2 »), a `RefreshGuide` started outside
    /// the app, « Actualiser les programmes » posting nothing and joining it
    /// (`.resume`), the server's programmes landing, then the watch's end:
    /// the coverage the line reads must change with no further action.
    @Test(arguments: [false, true])
    func coverageFollowsTheEnd(appStarts: Bool) async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        api.stubbedLiveChannels = [liveChannel("c1"), liveChannel("c2")]
        await store.refresh(using: app)
        await store.refreshAiring(using: app)
        #expect(LiveTvGuideCoverage.read(channels: store.channels, airing: store.airing) == .init(airing: 0, total: 2))

        let guide = LiveTvGuide(id: "g", type: "xmltv", path: "/config/livetv/guide.xml")
        api.stubbedLiveTvSources = [LiveTvSource(id: "a", kind: .m3u, url: "/a.m3u", friendlyName: nil, tunerCount: 0)]
        api.stubbedLiveTvGuides = [guide]
        api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .idle)]
        // Already linked (nothing posted), or one link to post (the app starts the refresh).
        api.stubbedGuideChannels = LiveTvGuideChannels(
            tunerChannels: [.init(id: "m3u_1", name: "TF1", linkedGuideChannelId: appStarts ? nil : "tf1.fr")],
            guideChannels: [.init(id: "tf1.fr", name: "TF1")], mappedTunerChannelIds: [])
        let vm = AdminLiveTvViewModel(guideRefreshPollInterval: .zero)
        vm.guideLinker = store.guideLinker   // its own watch polls at once (`.zero`)
        let toasts = ToastCenter()
        let loc = LocalizationManager()
        vm.onGuideRefreshEnded = { [store, app, toasts, loc] outcome in
            await AdminLiveTvGuideRefreshEnd.apply(outcome, liveTv: store, appState: app, toasts: toasts, loc: loc)
        }
        await vm.load(using: api, loc: loc)
        #expect(!vm.guideMonitor.isWatching)

        // A run started outside the app (or none: the app starts it).
        if !appStarts { api.stubbedTasks = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)] }
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        await vm.relinkGuide(guide, using: api)
        #expect(api.startedTaskIds == (appStarts ? ["guide"] : []))
        let watch = vm.guideMonitor.task
        #expect(watch != nil)

        // The server's programmes land, then its run ends.
        api.stubbedLiveChannels = [guided("c1"), guided("c2")]
        api.stubbedTaskReads = [TaskInfo(id: "guide", key: "RefreshGuide",
                                         lastExecutionResult: TaskResult(endTimeUtc: Date(), status: .completed), state: .idle)]
        await watch?.value
        #expect(toasts.current?.title == loc.localized("admin.liveTv.guide.refreshed"))
        #expect(LiveTvGuideCoverage.read(channels: store.channels, airing: store.airing) == .init(airing: 2, total: 2))
    }

    private func ended() -> TaskInfo {
        TaskInfo(id: "guide", key: "RefreshGuide",
                 lastExecutionResult: TaskResult(endTimeUtc: Date(), status: .completed), state: .idle)
    }

    /// The bench, fix round 3: the watch's loop cancelled ITS OWN task before
    /// running the end action, so the end's channel and airing reads failed
    /// at once (-999, « unreadable, last known kept ») and the status line
    /// kept the old count under the « guide chargé » toast. The mock's reads
    /// honour cancellation like a real request; both lists must follow the
    /// end, in both directions (programmes arriving, programmes gone).
    @Test(arguments: [true, false])
    func theEndReadsBothListsInATaskThatIsNotCancelled(programmesArrive: Bool) async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        let before = programmesArrive ? [liveChannel("c1"), liveChannel("c2")] : [guided("c1"), guided("c2")]
        let after = programmesArrive ? [guided("c1"), guided("c2")] : [liveChannel("c1"), liveChannel("c2")]
        let onAir = [liveProgramme("p1", channel: "c1"), liveProgramme("p2", channel: "c2")]
        api.stubbedLiveChannels = before
        api.stubbedAiringPrograms = programmesArrive ? [] : onAir
        await store.refresh(using: app)
        await store.refreshAiring(using: app)
        #expect(store.airing.count == (programmesArrive ? 0 : 2))

        let monitor = LiveTvGuideRefreshMonitor(pollInterval: .seconds(3600))
        let toasts = ToastCenter()
        let loc = LocalizationManager()
        let cancelledAtEnd = FlagBox()
        api.stubbedLiveChannels = after
        api.stubbedAiringPrograms = programmesArrive ? onAir : []
        api.stubbedTaskReads = [ended()]
        monitor.watch(.init(taskId: "guide", baselineEnd: nil, sawRunning: true, announces: true, session: "s1|u1"),
                      using: api, onEnded: { [store, app, toasts, loc] outcome in
                          cancelledAtEnd.value = Task.isCancelled
                          await AdminLiveTvGuideRefreshEnd.apply(outcome, liveTv: store, appState: app,
                                                                 toasts: toasts, loc: loc)
                      })
        await monitor.task?.value
        #expect(cancelledAtEnd.value == false)
        #expect(store.channels == after)
        #expect(store.airing == (programmesArrive ? onAir : []))
        #expect(LiveTvGuideCoverage.read(channels: store.channels, airing: store.airing)
                == .init(airing: programmesArrive ? 2 : 0, total: 2))
        #expect(toasts.current?.title == loc.localized("admin.liveTv.guide.refreshed"))
        #expect(!monitor.isWatching)
    }

    /// The end clears the watch BEFORE its action runs: a watch of the same
    /// task and session started from inside that action is a new one (never
    /// a join of the run that just ended) and keeps going after it.
    @Test
    func aWatchStartedFromTheEndActionIsANewOne() async {
        let api = MockAPIClient()
        api.stubbedTaskReads = [ended(), TaskInfo(id: "guide", key: "RefreshGuide", state: .running)]
        let monitor = LiveTvGuideRefreshMonitor(pollInterval: .seconds(3600))
        let start = LiveTvGuideRefreshMonitor.Start(taskId: "guide", baselineEnd: nil, sawRunning: true,
                                                    announces: true, session: "s1|u1")
        let second = OutcomeRecorder()
        monitor.watch(start, using: api, onEnded: { [monitor] _ in
            monitor.watch(start, using: api, onEnded: { outcome in second.value = outcome })
        })
        let first = monitor.task
        await first?.value
        #expect(monitor.isWatching)
        #expect(monitor.task != first)
        #expect(await eventually { api.scheduledTaskReadCount == 2 })
        #expect(await eventually { monitor.phase == .running(percent: nil) })
        #expect(second.value == nil)
        monitor.cancel()
    }

    /// A reset (sign-out, account or server switch) landing while the end
    /// action is under way: the action is no longer the monitor's to cancel
    /// (it was already running before, too), the STORE's session check drops
    /// what the old session's reads bring back, and nothing new is watched.
    @Test
    func aResetDuringTheEndActionKeepsTheOldSessionOut() async {
        let (app, api) = signedInApp()
        let store = LiveTvStore()
        api.stubbedLiveChannels = [liveChannel("c1"), liveChannel("c2")]
        await store.refresh(using: app)
        #expect(store.channels.count == 2)

        let latch = TestLatch()
        api.onGetLiveTvChannels = { await latch.wait() }
        api.stubbedLiveChannels = [guided("c1"), guided("c2")]
        api.stubbedAiringPrograms = [liveProgramme("p1", channel: "c1")]
        api.stubbedTaskReads = [ended()]
        let reads = api.liveChannelsCallCount
        let toasts = ToastCenter()
        let loc = LocalizationManager()
        store.guideRefresh.watch(
            .init(taskId: "guide", baselineEnd: nil, sawRunning: true, announces: true, session: "s1|u1"),
            using: api, onEnded: { [store, app, toasts, loc] outcome in
                await AdminLiveTvGuideRefreshEnd.apply(outcome, liveTv: store, appState: app, toasts: toasts, loc: loc)
            })
        let watch = store.guideRefresh.task
        #expect(await eventually { api.liveChannelsCallCount == reads + 1 })   // the end's read, held open
        store.reset(using: app)
        latch.open()
        await watch?.value
        // The reset emptied the store; the old session's answer stays out.
        #expect(store.channels.isEmpty)
        #expect(store.airing.isEmpty)
        #expect(!store.isAvailable)
        #expect(!store.guideRefresh.isWatching)
        #expect(store.guideRefresh.phase == nil)
    }
}

/// What the end action saw of its own task.
@MainActor
private final class FlagBox {
    var value: Bool?
}

/// The outcome a watch's end action was handed.
@MainActor
private final class OutcomeRecorder {
    var value: AdminLiveTvViewModel.GuideRefreshOutcome?
}
