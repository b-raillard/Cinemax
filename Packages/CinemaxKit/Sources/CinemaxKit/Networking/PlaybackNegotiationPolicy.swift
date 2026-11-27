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
    public struct Plan: Equatable, Sendable {
        public let forcesTranscode: Bool
        public let sendsMediaSourceId: Bool
        public let allowsStaticFallback: Bool
        public let usesVLCProfile: Bool

        public init(forcesTranscode: Bool, sendsMediaSourceId: Bool, allowsStaticFallback: Bool, usesVLCProfile: Bool) {
            self.forcesTranscode = forcesTranscode
            self.sendsMediaSourceId = sendsMediaSourceId
            self.allowsStaticFallback = allowsStaticFallback
            self.usesVLCProfile = usesVLCProfile
        }
    }

    public static func plan(
        itemKind: BaseItemKind?,
        engine: VideoPlaybackEngine,
        seekHeavyContainer: Bool,
        forceTranscode: Bool
    ) -> Plan {
        if itemKind == .tvChannel {
            return Plan(forcesTranscode: true, sendsMediaSourceId: false, allowsStaticFallback: false, usesVLCProfile: true)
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
