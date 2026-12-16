import Foundation
import JellyfinAPI

/// One programme guide on the server — an entry of `ListingProviders` in the
/// server's `livetv` configuration (an XMLTV file or address, or a Schedules
/// Direct account added from the web). A scalars-only `Sendable` value, never
/// the SDK's `ListingsProviderInfo` (which carries a password), so the admin
/// view model (main actor) can hold it without a region transfer.
public struct LiveTvGuide: Sendable, Equatable, Identifiable {
    public let id: String
    /// The server's type name (« xmltv », « SchedulesDirect »…).
    public let type: String
    /// The XMLTV address or server path; empty for an account-based guide.
    public let path: String

    public init(id: String, type: String, path: String) {
        self.id = id
        self.type = type
        self.path = path
    }

    public var isXmltv: Bool { type.lowercased() == "xmltv" }

    /// The guides of a `GET /System/Configuration/livetv` answer: only
    /// `ListingProviders`' id, type and path are decoded — a quirk anywhere
    /// else (a tuner's fields) must not blank the guides, and a provider's
    /// account fields (username, password) are never read. An entry without
    /// an id is dropped (the removal addresses a guide by id).
    public static func list(fromLiveTvConfiguration data: Data) throws -> [Self] {
        let options = try JSONDecoder().decode(ListingProvidersOnly.self, from: data)
        return (options.listingProviders ?? []).compactMap { provider in
            guard let id = provider.id, !id.isEmpty else { return nil }
            return Self(id: id, type: provider.type ?? "", path: provider.path ?? "")
        }
    }

    private struct ListingProvidersOnly: Decodable {
        struct Provider: Decodable {
            let id: String?
            let type: String?
            let path: String?

            enum CodingKeys: String, CodingKey {
                case id = "Id"
                case type = "Type"
                case path = "Path"
            }
        }

        let listingProviders: [Provider]?

        enum CodingKeys: String, CodingKey {
            case listingProviders = "ListingProviders"
        }
    }

    /// `path` as it is shown — same masking as a source's address
    /// (`LiveTvSourceAddress.displayed`: no query, no credentials). Never
    /// print `path` itself.
    public var displayAddress: String { LiveTvSourceAddress.displayed(path) }
}

/// What `GET /LiveTv/ChannelMappingOptions?providerId=` answers, reduced to
/// scalars: the server's channels as the tuner names them (for an M3U list
/// the id is `m3u_<hash>`, the name « number name »), the guide's channels,
/// and the links the server already holds.
public struct LiveTvGuideChannels: Sendable, Equatable {
    public struct TunerChannel: Sendable, Equatable {
        public let id: String
        public let name: String
        /// The guide channel the server already feeds it from — an explicit
        /// mapping OR the server's own match (tvg-id, name); nil = none.
        public let linkedGuideChannelId: String?

        public init(id: String, name: String, linkedGuideChannelId: String?) {
            self.id = id
            self.name = name
            self.linkedGuideChannelId = linkedGuideChannelId
        }
    }

    public struct GuideChannel: Sendable, Equatable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public let tunerChannels: [TunerChannel]
    public let guideChannels: [GuideChannel]
    /// Tuner channel ids the guide holds an explicit mapping for (`Mappings`,
    /// `Name` = the tuner channel id).
    public let mappedTunerChannelIds: Set<String>

    public init(tunerChannels: [TunerChannel], guideChannels: [GuideChannel], mappedTunerChannelIds: Set<String>) {
        self.tunerChannels = tunerChannels
        self.guideChannels = guideChannels
        self.mappedTunerChannelIds = mappedTunerChannelIds
    }

    /// The SDK's answer reduced to scalars: an entry without an id is
    /// dropped; a tuner channel's `ProviderChannelId` is the link the server
    /// holds (explicit or its own match); a `Mappings` entry names the tuner
    /// channel in `Name` and the guide channel in `Value` (measured, 10.11).
    public init(options: ChannelMappingOptionsDto) {
        self.init(
            tunerChannels: options.tunerChannels.compactMap { channel in
                guard let id = channel.id, !id.isEmpty else { return nil }
                return TunerChannel(id: id, name: channel.name ?? "", linkedGuideChannelId: channel.providerChannelID)
            },
            guideChannels: options.providerChannels.compactMap { channel in
                guard let id = channel.id, !id.isEmpty else { return nil }
                return GuideChannel(id: id, name: channel.name ?? "")
            },
            mappedTunerChannelIds: Set((options.mappings ?? []).compactMap { mapping in
                guard let name = mapping.name, !name.isEmpty, mapping.value?.isEmpty == false else { return nil }
                return name
            })
        )
    }
}

/// Links the server's channels to a guide's channels BY NAME — the app's job:
/// Jellyfin matched nothing by itself on the owner's server (12.4, 228
/// channels of an iptv-org M3U against an XMLTV guide), its `tvg-id`s
/// (`TF1.fr@SD`) differing from the guide's ids (`TF1.fr`) and the names from
/// each other (`TF1 (1080p)` / `TF1`). A normalized-name match found 93 of the
/// 96 channels the guide had data for. Pure.
public enum GuideChannelMatcher {
    public struct Link: Sendable, Equatable {
        public let tunerChannelId: String
        public let guideChannelId: String

        public init(tunerChannelId: String, guideChannelId: String) {
            self.tunerChannelId = tunerChannelId
            self.guideChannelId = guideChannelId
        }
    }

    /// The links to post: every tuner channel the server does NOT already
    /// feed (no explicit mapping, no match of its own — those are never
    /// overwritten) whose normalized name equals a guide channel's — the
    /// exact name first, then, only when that finds nothing, the name without
    /// ONE leading run of digits and its whitespace (Jellyfin names an M3U
    /// channel « 1 Banc Direct »; « 20 Minutes TV » still matches itself
    /// first). Several guide channels with one normalized name: the first
    /// wins. Several tuner channels may share one guide channel (« M6 HD »
    /// and « M6 SD » → « M6 »). An empty normalized name never matches.
    public static func links(for channels: LiveTvGuideChannels) -> [Link] {
        var byName: [String: String] = [:]
        for guide in channels.guideChannels where !guide.id.isEmpty {
            let key = normalized(guide.name)
            if !key.isEmpty, byName[key] == nil { byName[key] = guide.id }
        }
        func match(_ name: String) -> String? {
            let key = normalized(name)
            return key.isEmpty ? nil : byName[key]
        }
        return channels.tunerChannels.compactMap { tuner in
            guard !tuner.id.isEmpty, !isLinked(tuner, in: channels) else { return nil }
            guard let guideId = match(tuner.name) ?? withoutLeadingNumber(tuner.name).flatMap(match) else {
                return nil
            }
            return Link(tunerChannelId: tuner.id, guideChannelId: guideId)
        }
    }

    /// `name` without its leading run of ASCII digits and the whitespace
    /// after it; nil when it has no such prefix (or nothing after it).
    static func withoutLeadingNumber(_ name: String) -> String? {
        let digits = name.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let rest = name.dropFirst(digits.count)
        guard let first = rest.first, first.isWhitespace else { return nil }
        let trimmed = rest.drop { $0.isWhitespace }
        return trimmed.isEmpty ? nil : String(trimmed)
    }

    /// How many tuner channels the server already feeds from this guide.
    public static func alreadyLinkedCount(_ channels: LiveTvGuideChannels) -> Int {
        channels.tunerChannels.filter { isLinked($0, in: channels) }.count
    }

    static func isLinked(_ tuner: LiveTvGuideChannels.TunerChannel, in channels: LiveTvGuideChannels) -> Bool {
        let linked = tuner.linkedGuideChannelId.map { !$0.isEmpty } ?? false
        return linked || channels.mappedTunerChannelIds.contains(tuner.id)
    }

    /// A leading run of 6+ digits and the space after it dropped (the number
    /// Jellyfin puts before an M3U channel's name), anything in `( )` or
    /// `[ ]` dropped, diacritics stripped, lowercased, the standalone words
    /// `hd` and `sd` dropped, then only `[a-z0-9+]` kept.
    /// `1295685361 13eme Rue (1080p)` → `13emerue`; `Ciné+ Classic` → `cine+classic`.
    public static func normalized(_ name: String) -> String {
        var text = Substring(name)
        let digits = text.prefix { $0.isASCII && $0.isNumber }
        if digits.count >= 6, text.dropFirst(digits.count).first == " " {
            text = text.dropFirst(digits.count + 1)
        }
        var kept = ""
        var depth = 0
        for character in text {
            switch character {
            case "(", "[": depth += 1
            case ")", "]": depth = max(0, depth - 1)
            default: if depth == 0 { kept.append(character) }
            }
        }
        let folded = kept.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        let words = folded.split { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+")) }
            .filter { $0 != "hd" && $0 != "sd" }
        return words.joined()
    }
}

/// How a run of the server's `RefreshGuide` task reads, poll after poll. Pure.
///
/// A start is not an instant run: the task may still be queued (Idle) on the
/// first read, and every channel-mapping POST cancels a run in progress and
/// queues a new one — so one Idle read is never « finished » on its own. The
/// run is over once the task is idle after having been SEEN running, or once
/// it reports a newer end than when the watch began; an end that was a
/// CANCELLATION is a requeue in the making, read as still waiting (the
/// caller bounds how long it waits).
public enum LiveTvGuideRefreshReading {
    public enum Phase: Equatable, Sendable {
        /// Asked for, not seen running yet.
        case waiting
        /// Running; `percent` nil when the server gives none (it often does not).
        case running(percent: Double?)
        case finished(succeeded: Bool)
    }

    public enum LastResult: Equatable, Sendable {
        case completed, failed, cancelled
    }

    /// The task's last finished run, as the server reports it.
    public struct LastRun: Equatable, Sendable {
        public let end: Date?
        public let result: LastResult?

        public init(end: Date?, result: LastResult?) {
            self.end = end
            self.result = result
        }
    }

    public static func phase(
        isRunning: Bool, percent: Double?, last: LastRun, baselineEnd: Date?, sawRunning: Bool
    ) -> Phase {
        if isRunning { return .running(percent: percent) }
        let newEnd = last.end != nil && last.end != baselineEnd
        guard sawRunning || newEnd, last.result != .cancelled else { return .waiting }
        return .finished(succeeded: last.result != .failed)
    }
}

/// A guide's links written in ONE save of the guide itself (`POST
/// /LiveTv/ListingProviders` with its `ChannelMappings` filled), never one
/// `POST /LiveTv/ChannelMappings` per channel: the server reads the WHOLE
/// channel list of every tuner again on each of those (Jellyfin 10.11 and 12.x
/// `ListingsManager.SetChannelMapping` → `GetChannelsForListingsProvider`) —
/// 200 links were 200 downloads of the provider's M3U on the bench. The save
/// replaces the guide's entry with what is sent, so the entry is taken from
/// a configuration read RIGHT BEFORE the write and sent back whole, as JSON,
/// every field kept (the way jellyfin-web's own guide form saves it). Pure.
public enum LiveTvGuideLinkWrite {
    public struct Outcome: Sendable, Equatable {
        /// Links added to the guide's mappings by this write.
        public let written: Int
        /// Links the fresh configuration already held for those channels
        /// (added elsewhere since the mapping options were read) — kept, never
        /// overwritten, and fed all the same.
        public let alreadyHeld: Int

        public init(written: Int, alreadyHeld: Int) {
            self.written = written
            self.alreadyHeld = alreadyHeld
        }
    }

    /// The guide entry of a `livetv` configuration with `links` added to its
    /// `ChannelMappings` (`Name` = the server channel id, `Value` = the guide
    /// channel id, ids compared case-insensitively like the server). A
    /// channel that already has a mapping keeps it; a link to the channel's
    /// own id is not written (the server matches it by id itself). nil when
    /// the configuration does not list the guide (removed meanwhile).
    public static func merged(
        configuration: AnyJSON, guideId: String, links: [GuideChannelMatcher.Link]
    ) -> (provider: AnyJSON, outcome: Outcome)? {
        guard case .object(let root) = configuration,
              case .array(let providers)? = root["ListingProviders"] else { return nil }
        let wanted = guideId.lowercased()
        for case .object(var provider) in providers {
            guard case .string(let id)? = provider["Id"], id.lowercased() == wanted else { continue }
            var mappings: [AnyJSON] = []
            if case .array(let existing)? = provider["ChannelMappings"] { mappings = existing }
            var held = Set(mappings.compactMap { mapping -> String? in
                guard case .object(let pair) = mapping, case .string(let name)? = pair["Name"] else { return nil }
                return name.lowercased()
            })
            var written = 0
            var alreadyHeld = 0
            for link in links {
                let tuner = link.tunerChannelId.lowercased()
                if held.contains(tuner) || tuner == link.guideChannelId.lowercased() {
                    alreadyHeld += 1
                    continue
                }
                mappings.append(.object(["Name": .string(link.tunerChannelId), "Value": .string(link.guideChannelId)]))
                held.insert(tuner)
                written += 1
            }
            provider["ChannelMappings"] = .array(mappings)
            return (.object(provider), Outcome(written: written, alreadyHeld: alreadyHeld))
        }
        return nil
    }
}
