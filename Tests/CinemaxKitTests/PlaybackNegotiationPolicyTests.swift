import Foundation
import Testing
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

@Suite("Playback negotiation policy")
struct PlaybackNegotiationPolicyTests {

    @Test("a channel always transcodes, never pins a source nor falls back to static")
    func channelPlan() {
        let plan = PlaybackNegotiationPolicy.plan(itemKind: .tvChannel, engine: .native, seekHeavyContainer: false, forceTranscode: false)
        #expect(plan == .init(
            forcesTranscode: true, sendsMediaSourceId: false, allowsStaticFallback: false, usesVLCProfile: true,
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
        for engine in [VideoPlaybackEngine.vlc, .native] {
            #expect(PlaybackNegotiationPolicy.plan(itemKind: .tvChannel, engine: engine, seekHeavyContainer: false, forceTranscode: false).usesLiveSegments)
        }
        for kind: BaseItemKind? in [.movie, .episode, nil] {
            for (seekHeavy, force) in [(false, false), (true, false), (false, true)] {
                #expect(!PlaybackNegotiationPolicy.plan(itemKind: kind, engine: .vlc, seekHeavyContainer: seekHeavy, forceTranscode: force).usesLiveSegments)
            }
        }
    }

    @Test("every other item keeps the existing rules")
    func moviePlanUnchanged() {
        let vlc = PlaybackNegotiationPolicy.plan(itemKind: .movie, engine: .vlc, seekHeavyContainer: false, forceTranscode: false)
        #expect(vlc == .init(forcesTranscode: false, sendsMediaSourceId: true, allowsStaticFallback: true, usesVLCProfile: true))
        let native = PlaybackNegotiationPolicy.plan(itemKind: .movie, engine: .native, seekHeavyContainer: false, forceTranscode: false)
        #expect(native.usesVLCProfile == false)
        #expect(PlaybackNegotiationPolicy.plan(itemKind: .movie, engine: .vlc, seekHeavyContainer: true, forceTranscode: false).forcesTranscode)
        #expect(!PlaybackNegotiationPolicy.plan(itemKind: .movie, engine: .native, seekHeavyContainer: true, forceTranscode: false).forcesTranscode)
        #expect(PlaybackNegotiationPolicy.plan(itemKind: .movie, engine: .native, seekHeavyContainer: false, forceTranscode: true).forcesTranscode)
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
