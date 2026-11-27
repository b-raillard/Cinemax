import Foundation
import JellyfinAPI

/// How a PlaybackInfo negotiation is shaped for a given item. Pure, so the
/// Live TV channel exception sits in one place instead of in scattered
/// `engine == .vlc` tests.
///
/// A channel is only playable through the server's transcode answer: it has no
/// file, so a `static=true` address (the hand-built direct-stream fallback) is
/// a 500, and the media source id of a channel is not one the negotiation may
/// pin. Every other item keeps today's rules exactly.
public enum PlaybackNegotiationPolicy {
    /// HLS segment length a CHANNEL's transcode asks for, in seconds (the
    /// server's default is 4 s for a live stream). Measured on the bench
    /// (Jellyfin 10.11, ten inbound zaps, 27/11/2026): the playlist first
    /// lists ONE segment and libVLC's adaptive demux never starts on the live
    /// edge segment, so it waited for the next playlist reload — ~4.1 s of a
    /// 6.9 s zap. With 1 s segments that wait is ~1 s.
    public static let liveSegmentLengthSeconds = 1
    /// Segments the server must have encoded before it answers a CHANNEL's
    /// playlist. With 1 s segments and the regular 1, the player sits one
    /// segment from the live edge and rebuffered ~2 s every minute; with 3 it
    /// no longer rebuffers. The occasional short dips of a long bench soak are
    /// the bench's: the 4 s-segment build shows as many (A/B, 4 × 240 s).
    /// Cost: a channel's FIRST open waits for three segments (~3.0 s on the bench, against ~1.1 s with a
    /// 1-segment start — and ~5.9 s with the default 4 s segments).
    public static let liveMinSegments = 3

    public struct Plan: Equatable, Sendable {
        public let forcesTranscode: Bool
        public let sendsMediaSourceId: Bool
        public let allowsStaticFallback: Bool
        public let usesVLCProfile: Bool
        /// The transcode asks for `liveSegmentLengthSeconds` segments and a
        /// `liveMinSegments` start (a channel only).
        public let usesLiveSegments: Bool

        public init(
            forcesTranscode: Bool, sendsMediaSourceId: Bool, allowsStaticFallback: Bool, usesVLCProfile: Bool,
            usesLiveSegments: Bool = false
        ) {
            self.forcesTranscode = forcesTranscode
            self.sendsMediaSourceId = sendsMediaSourceId
            self.allowsStaticFallback = allowsStaticFallback
            self.usesVLCProfile = usesVLCProfile
            self.usesLiveSegments = usesLiveSegments
        }
    }

    public static func plan(
        itemKind: BaseItemKind?,
        engine: VideoPlaybackEngine,
        seekHeavyContainer: Bool,
        forceTranscode: Bool
    ) -> Plan {
        if itemKind == .tvChannel {
            return Plan(
                forcesTranscode: true, sendsMediaSourceId: false, allowsStaticFallback: false, usesVLCProfile: true,
                usesLiveSegments: true
            )
        }
        return Plan(
            forcesTranscode: forceTranscode || (engine == .vlc && seekHeavyContainer),
            sendsMediaSourceId: true,
            allowsStaticFallback: true,
            usesVLCProfile: engine == .vlc
        )
    }

    /// A channel carries no rating: any active cap refuses it.
    public static func channelRefusedByAgeCap(itemKind: BaseItemKind?, hasAgeCap: Bool) -> Bool {
        itemKind == .tvChannel && hasAgeCap
    }
}
