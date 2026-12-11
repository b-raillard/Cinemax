import Foundation
import Testing
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

@Suite("Playback negotiation policy")
struct PlaybackNegotiationPolicyTests {

    @Test("a channel always transcodes, never pins a source nor falls back to static")
    func channelPlan() {
        let plan = PlaybackNegotiationPolicy.plan(itemKind: .tvChannel, seekHeavyContainer: false, forceTranscode: false)
        #expect(plan == .init(
            forcesTranscode: true, sendsMediaSourceId: false, allowsStaticFallback: false,
            usesLiveSegments: true
        ))
    }

    /// Measured on the bench (10.11, ten inbound zaps): with the default 4 s
    /// segments libVLC waited ~4 s for the playlist's next reload; 1 s
    /// segments alone rebuffered every minute; 1 s + a 3-segment start played
    /// clean, but froze at late segment boundaries on a jittery channel; a
    /// 4-segment start (with the player's first-open start time) buys one
    /// more segment of lead (30/11). The values are the policy's, so the
    /// profile and the doc agree.
    @Test("a channel asks for 1 s HLS segments and a 4-segment start; nothing else does")
    func channelAsksForLiveSegments() {
        #expect(PlaybackNegotiationPolicy.liveSegmentLengthSeconds == 1)
        #expect(PlaybackNegotiationPolicy.liveMinSegments == 4)
        #expect(PlaybackNegotiationPolicy.plan(itemKind: .tvChannel, seekHeavyContainer: false, forceTranscode: false).usesLiveSegments)
        for kind: BaseItemKind? in [.movie, .episode, nil] {
            for (seekHeavy, force) in [(false, false), (true, false), (false, true)] {
                #expect(!PlaybackNegotiationPolicy.plan(itemKind: kind, seekHeavyContainer: seekHeavy, forceTranscode: force).usesLiveSegments)
            }
        }
    }

    /// VLC is the only engine (the native AVPlayer one was removed, 2026-12):
    /// the plan takes no engine, so no stored setting can shape it.
    @Test("every other item keeps the existing rules")
    func moviePlanUnchanged() {
        let plan = PlaybackNegotiationPolicy.plan(itemKind: .movie, seekHeavyContainer: false, forceTranscode: false)
        #expect(plan == .init(forcesTranscode: false, sendsMediaSourceId: true, allowsStaticFallback: true))
        #expect(PlaybackNegotiationPolicy.plan(itemKind: .movie, seekHeavyContainer: true, forceTranscode: false).forcesTranscode)
        #expect(PlaybackNegotiationPolicy.plan(itemKind: .movie, seekHeavyContainer: false, forceTranscode: true).forcesTranscode)
    }

    @Test("an active age cap refuses a channel only")
    func channelUnderCap() {
        #expect(PlaybackNegotiationPolicy.channelRefusedByAgeCap(itemKind: .tvChannel, hasAgeCap: true))
        #expect(!PlaybackNegotiationPolicy.channelRefusedByAgeCap(itemKind: .tvChannel, hasAgeCap: false))
        #expect(!PlaybackNegotiationPolicy.channelRefusedByAgeCap(itemKind: .movie, hasAgeCap: true))
    }

    @Test("PlaybackInfo is not live unless told so")
    func liveFlagDefaultsOff() {
        let info = PlaybackInfo(
            url: URL(string: "https://h/x")!, playSessionId: nil, mediaSourceId: nil,
            playMethod: .transcode, audioTracks: [], subtitleTracks: [],
            selectedAudioIndex: nil, selectedSubtitleIndex: nil, authToken: nil
        )
        #expect(info.isLive == false)
    }

    /// The kind → flag wiring itself (`item.type == .tvChannel` at the two
    /// `PlaybackInfo(…)` returns of `_getPlaybackInfo`) needs a live server and
    /// is not unit-testable here; this locks the default every other builder
    /// (the direct-stream fallback, the test stubs) relies on.
    @Test("PlaybackInfo is not a channel unless told so")
    func channelFlagDefaultsOff() {
        let info = PlaybackInfo(
            url: URL(string: "https://h/x")!, playSessionId: nil, mediaSourceId: nil,
            playMethod: .transcode, audioTracks: [], subtitleTracks: [],
            selectedAudioIndex: nil, selectedSubtitleIndex: nil, authToken: nil
        )
        #expect(info.isChannel == false)
    }
}

/// The « Lecteur natif » switch is gone with the native AVPlayer engine
/// (2026-12). An install that had it ON keeps the stored value until the
/// first launch of a build without it: nothing may read it, and the launch
/// cleanup removes it once — quietly, whatever it holds.
@Suite("Retired native-player setting")
struct RetiredNativePlayerSettingTests {
    /// The raw key an old build wrote. Spelled out here on purpose: the app
    /// keeps it only in the cleanup's private constant.
    private let oldKey = "forceNativeAVPlayer"

    @Test("an install that had the native player ON loses the stored value at launch, nothing else")
    func clearsTheStoredSwitch() {
        let defaults = UserDefaults.isolatedForTesting()
        defaults.set(true, forKey: oldKey)
        defaults.set(false, forKey: SettingsKey.render4K)
        RetiredSettings.clear(in: defaults)
        #expect(defaults.object(forKey: oldKey) == nil)
        // A neighbouring setting is untouched.
        #expect(defaults.object(forKey: SettingsKey.render4K) as? Bool == false)
    }

    /// The Debug « aller à la fin » switch (Xcode / TestFlight builds) was
    /// read only by the native player; it goes with it.
    @Test("the native-only Debug skip-to-end switch is cleared too")
    func clearsTheDebugSkipToEndSwitch() {
        let defaults = UserDefaults.isolatedForTesting()
        defaults.set(true, forKey: "debug.showSkipToEnd")
        defaults.set(true, forKey: SettingsKey.debugFastSleepTimer)
        RetiredSettings.clear(in: defaults)
        RetiredSettings.clear(in: defaults)
        #expect(defaults.object(forKey: "debug.showSkipToEnd") == nil)
        // The other Debug switch is untouched.
        #expect(defaults.object(forKey: SettingsKey.debugFastSleepTimer) as? Bool == true)
    }

    @Test("the cleanup is idempotent and harmless on a fresh install or a value of any type")
    func idempotentAndTolerant() {
        let fresh = UserDefaults.isolatedForTesting()
        RetiredSettings.clear(in: fresh)
        RetiredSettings.clear(in: fresh)
        #expect(fresh.object(forKey: oldKey) == nil)

        // A value an older build might have left in another shape.
        let odd = UserDefaults.isolatedForTesting()
        odd.set("1", forKey: oldKey)
        RetiredSettings.clear(in: odd)
        RetiredSettings.clear(in: odd)
        #expect(odd.object(forKey: oldKey) == nil)
    }
}
