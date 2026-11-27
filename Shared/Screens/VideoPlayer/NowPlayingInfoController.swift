import UIKit
import MediaPlayer
import CinemaxKit

/// Publishes the current playback metadata to `MPNowPlayingInfoCenter` so the
/// iOS Apple TV Remote widget (Lock Screen / Control Center) — which polls the
/// tvOS device's Now Playing info center — shows the title, season/episode,
/// duration, elapsed time, playback rate, and poster artwork. Sibling of
/// `RemoteCommandController`: that one wires the buttons, this one supplies
/// the metadata the buttons sit on top of.
///
/// Same sub-controller pattern as `PlaybackReporter` / `SleepTimerController`:
/// presenter retains one instance per session, calls `attach` on play /
/// episode-nav, `update` from the existing 1 s tick + on play/pause
/// transitions, `detach` on cleanup.
///
/// Only `authToken` is optional: the native player learns it after init (it
/// lives on `PlaybackInfo`, fetched later) and injects it via `setAuthToken`
/// before `attach` — a nil token just sends the artwork request unauthenticated.
@MainActor
final class NowPlayingInfoController {
    private let apiClient: any LibraryAPI
    private let userId: String
    private let imageBuilder: ImageURLBuilder
    private var authToken: String?

    /// Race guard. Bumped in `attach` and `detach` *before* spawning enrichment /
    /// artwork tasks; each task re-reads `generation` at the moment of writeback
    /// so a slow artwork that arrives after an episode-swap is ignored.
    private var generation: Int = 0
    private var enrichTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    /// The attached media is a live channel (`attach(isLive:)`).
    private var isLive = false

    init(apiClient: any LibraryAPI, userId: String, imageBuilder: ImageURLBuilder, authToken: String?) {
        self.apiClient = apiClient
        self.userId = userId
        self.imageBuilder = imageBuilder
        self.authToken = authToken
    }

    /// Native player path: token isn't known at presenter `init` time (lives on
    /// `PlaybackInfo`, fetched later). Set immediately before `attach`.
    func setAuthToken(_ token: String?) {
        self.authToken = token
    }

    /// Publish the placeholder metadata (title + duration if known + elapsed=0 +
    /// rate=1.0) so the widget gets something to display within ~1 s, then kick
    /// off the item-detail fetch (series name + S×E×) and the artwork fetch.
    ///
    /// `isLive` (a TV channel): a live stream — `MPNowPlayingInfoPropertyIsLiveStream`,
    /// no elapsed time and no duration ever (here or in `update`), `title` the
    /// channel and `subtitle` (the artist line) the programme on air. The
    /// enrichment then only fetches the channel's logo: the item's own name
    /// would drop the channel number, and it has no series nor S×E×.
    func attach(itemId: String, title: String, subtitle: String? = nil, durationSeconds: Double?, isLive: Bool = false) {
        detach()
        generation += 1
        let gen = generation
        self.isLive = isLive

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0
        ]
        if isLive {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        } else {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0.0
            if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = durationSeconds
            }
        }
        if let subtitle, !subtitle.isEmpty {
            info[MPMediaItemPropertyArtist] = subtitle
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        startEnrichment(itemId: itemId, fallbackTitle: title, generation: gen)
    }

    /// The artist line of a live channel: the programme on air changes
    /// without a new `attach` (which would drop and re-fetch the artwork).
    /// `nil` removes it. No-op when nothing is attached or nothing changed.
    func updateSubtitle(_ subtitle: String?) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        let value = subtitle.flatMap { $0.isEmpty ? nil : $0 }
        guard info[MPMediaItemPropertyArtist] as? String != value else { return }
        info[MPMediaItemPropertyArtist] = value
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Cheap per-tick update: mutates elapsed, duration (if it has just become
    /// known), and rate on the existing dict. Called every second by the
    /// presenter's existing time observer + on every play/pause state change.
    /// No-ops when no session is attached, so a leftover tick firing between
    /// `detach` and the next `attach` can't publish a zombie dict with no
    /// title / artwork.
    func update(elapsed: Double, duration: Double?, rate: Double) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        // A live stream has no timeline: a growing clock or a « duration »
        // (the open buffer) would draw a scrubber the channel cannot honour.
        guard !isLive else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            return
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, elapsed)
        if let duration, duration.isFinite, duration > 0,
           info[MPMediaItemPropertyPlaybackDuration] as? Double != duration {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Clears the now-playing dict and cancels any in-flight enrichment /
    /// artwork tasks. Idempotent.
    func detach() {
        generation += 1
        enrichTask?.cancel()
        enrichTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Private

    /// Fetches the full item once and drives BOTH the metadata write-back and
    /// the artwork fetch off it — `fullItem.primaryImageTagValue` is only known
    /// after this call resolves, so artwork is deliberately sequenced behind
    /// enrichment (this `getItem` is single-flighted + 10s-cached, so the extra
    /// hop is normally a cache hit, not a second round trip). The placeholder
    /// dict published in `attach` already covers the gap.
    private func startEnrichment(itemId: String, fallbackTitle: String, generation gen: Int) {
        let apiClient = self.apiClient
        let userId = self.userId
        enrichTask = Task { @MainActor [weak self] in
            let fullItem = try? await apiClient.getItem(userId: userId, itemId: itemId)
            guard let self, self.generation == gen, !Task.isCancelled else { return }
            guard let fullItem else {
                // Enrichment failed — still fetch artwork (untagged, matching
                // the prior behavior) rather than dropping it entirely.
                self.startArtworkFetch(itemId: itemId, tag: nil, generation: gen)
                return
            }
            // A channel: the title / artist lines are the presenter's (channel
            // number · name, programme); only its logo is taken from the item.
            guard !self.isLive else {
                self.startArtworkFetch(itemId: itemId, tag: fullItem.primaryImageTagValue, generation: gen)
                return
            }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            if let name = fullItem.name, !name.isEmpty {
                info[MPMediaItemPropertyTitle] = name
            } else {
                info[MPMediaItemPropertyTitle] = fallbackTitle
            }
            if let seriesName = fullItem.seriesName, !seriesName.isEmpty {
                info[MPMediaItemPropertyAlbumTitle] = seriesName
            }
            if let season = fullItem.parentIndexNumber, let episode = fullItem.indexNumber {
                info[MPMediaItemPropertyArtist] = "S\(season)E\(episode)"
            }
            if let ticks = fullItem.runTimeTicks {
                let dur = Double(ticks) / 10_000_000
                if dur > 0 {
                    info[MPMediaItemPropertyPlaybackDuration] = dur
                }
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            self.startArtworkFetch(itemId: itemId, tag: fullItem.primaryImageTagValue, generation: gen)
        }
    }

    private func startArtworkFetch(itemId: String, tag: String?, generation gen: Int) {
        let url = imageBuilder.imageURL(itemId: itemId, imageType: .primary, maxWidth: 600, tag: tag)
        let token = authToken
        artworkTask = Task { @MainActor [weak self] in
            guard let data = await AuthenticatedImageFetch.data(from: url, token: token),
                  let image = UIImage(data: data) else { return }
            guard let self, self.generation == gen, !Task.isCancelled else { return }
            // **Sendable closure**: MediaPlayer invokes the request handler on a
            // background queue. Without explicit `@Sendable` the trailing closure
            // inherits the enclosing `@MainActor` Task's isolation and traps on
            // tvOS 26 with `dispatch_assert_queue` ("Block was expected to
            // execute on queue …"). Capture the image by value to keep the
            // closure self-contained.
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { @Sendable [image] _ in image }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = artwork
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }
}
