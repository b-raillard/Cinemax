import Foundation
import CinemaxKit
import Nuke

/// Warms Nuke's cache for card images the user is about to scroll to, so
/// posters render instantly instead of popping in (most visible on tvOS,
/// where remote-driven scrolling outruns lazy loading).
///
/// IMPORTANT: prefetched URLs must be byte-identical to what the consuming
/// card requests (same `maxWidth`, same `tag`) — Nuke keys its caches on the
/// URL, so a near-miss warms nothing. Build them with the same
/// `ImageURLBuilder` call the card uses (`posterURL` for a poster).
///
/// `prefetched` dedupes across calls so re-renders / pagination don't requeue
/// work Nuke has already been asked for; `ImagePrefetcher` itself runs at low
/// priority and yields to on-screen requests.
@MainActor
final class PosterPrefetcher {
    private let prefetcher = ImagePrefetcher(pipeline: ImagePipeline.shared)
    /// Downloads without decoding: the bytes wait in the disk cache.
    private let diskPrefetcher = ImagePrefetcher(pipeline: ImagePipeline.shared, destination: .diskCache)
    private var prefetched: Set<URL> = []

    /// How many images of ONE call are decoded ahead into memory; the rest go
    /// to disk. Only at the 4K poster width: a poster is then 1.7 MB decoded
    /// (0.5 at 300 px), and Home hands over more than a hundred in one call —
    /// decoded in list order, the last rows pushed out the first ones, the
    /// ones on screen, from the 256 MB cache. 40 is a library page.
    nonisolated static func decodedAhead(posterWidth: Int) -> Int {
        posterWidth > 300 ? 40 : .max
    }

    /// Queues any not-yet-seen URLs for background prefetch. Nil entries are
    /// dropped so call sites can pass optional-URL maps straight through.
    func prefetch(_ urls: [URL?]) {
        let fresh = urls.compactMap { $0 }.filter { !prefetched.contains($0) }
        guard !fresh.isEmpty else { return }
        prefetched.formUnion(fresh)
        let decoded = Self.decodedAhead(posterWidth: ImageURLBuilder.posterPixelWidth)
        prefetcher.startPrefetching(with: Array(fresh.prefix(decoded)))
        if fresh.count > decoded { diskPrefetcher.startPrefetching(with: Array(fresh.dropFirst(decoded))) }
    }

    /// Drops the in-flight queue and the dedupe set — call when the data set
    /// is replaced wholesale (catalogue refresh), so stale URLs don't keep
    /// downloading and refreshed tags re-prefetch.
    func reset() {
        prefetcher.stopPrefetching()
        diskPrefetcher.stopPrefetching()
        prefetched.removeAll()
    }
}
