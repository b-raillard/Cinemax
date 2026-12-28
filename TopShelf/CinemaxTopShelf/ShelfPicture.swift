import CryptoKit
import Foundation

/// The shelf page with the title written into it: tvOS draws no title over the
/// `.details` carousel (27.2). What goes on each page, what its file is called
/// and what may be composed at all is decided here, `ShelfPictureRenderer`
/// draws, `ContentProvider` downloads.
struct ShelfPicture: Equatable, Sendable {
    /// Off = every page is the server's own picture, the summary alone naming
    /// the title.
    static let isEnabled = true
    /// Bumped whenever the drawing changes: older files are not reused, and
    /// tvOS, which keeps a picture by its URL (seen), does not show the old one.
    static let layoutVersion = 2

    struct Source: Equatable, Sendable {
        let itemId: String
        let type: String
        let tag: String
    }

    let backdrop: Source
    /// The film's own, or the series' for an episode. `nil` = the name.
    let logo: Source?
    let title: String
    let context: String
    /// In twentieths, so a file outlives a few minutes' difference.
    let progressStep: Int?

    static let progressSteps = 20

    /// `nil` = keep the server's picture: no wide artwork to draw on, or no
    /// name to write.
    init?(_ entry: TopShelfCarousel.Entry, _ language: TopShelfCarousel.Language) {
        let item = entry.item
        guard let artwork = TopShelfCarousel.artwork(for: item), artwork.type != "Primary" else { return nil }
        title = TopShelfCarousel.title(item)
        guard !title.isEmpty else { return nil }
        backdrop = Source(itemId: artwork.itemId, type: artwork.type, tag: Self.tag(of: artwork, item))
        logo = Self.logo(item)
        context = [TopShelfCarousel.contextTitle(entry, language), TopShelfCarousel.episodeCode(item)]
            .compactMap { $0 }.joined(separator: " · ")
        progressStep = entry.source == .inProgress ? Self.progressStep(item) : nil
    }

    var progress: Double? { progressStep.map { Double($0) / Double(Self.progressSteps) } }

    /// Never empty and never full: the title IS in progress.
    private static func progressStep(_ item: TopShelfCarousel.Item) -> Int? {
        guard let runtime = item.runTimeTicks, let position = item.userData?.playbackPositionTicks,
              position > 0, position < runtime else { return nil }
        let step = (Double(position) / Double(runtime) * Double(progressSteps)).rounded()
        return min(max(Int(step), 1), progressSteps - 1)
    }

    private static func logo(_ item: TopShelfCarousel.Item) -> Source? {
        // An episode's own « logo » does not exist: it is named by its series.
        if let parent = item.parentLogoItemId, let tag = item.parentLogoImageTag {
            return Source(itemId: parent, type: "Logo", tag: tag)
        }
        return item.imageTags?["Logo"].map { Source(itemId: item.id, type: "Logo", tag: $0) }
    }

    private static func tag(of artwork: TopShelfCarousel.Artwork, _ item: TopShelfCarousel.Item) -> String {
        let own = artwork.itemId == item.id
        return switch artwork.type {
        case "Backdrop": (own ? item.backdropImageTags : item.parentBackdropImageTags)?.first ?? ""
        default: (own ? item.imageTags?["Thumb"] : item.parentThumbImageTag) ?? ""
        }
    }

    /// One name per drawing: anything that changes the page changes it, the
    /// account included. A digest, so the folder says neither what is watched
    /// nor by whom.
    func fileName(serverURL: URL, userId: String) -> String {
        let parts = [
            String(Self.layoutVersion), serverURL.absoluteString, userId,
            backdrop.itemId, backdrop.type, backdrop.tag,
            logo?.itemId ?? "", logo?.tag ?? "",
            title, context, progressStep.map(String.init) ?? ""
        ]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    // MARK: - Memory

    /// What one page may add to the extension (24 MB measured in the tvOS
    /// simulator, most of it the backdrop's decoding), with as much to spare.
    static let neededMemory = 48 * 1_048_576

    /// `available` is `os_proc_available_memory()`: 0 where the system sets no
    /// limit (the simulator) AND past the limit, hence `isLimited`.
    static func allowsComposing(available: Int, isLimited: Bool) -> Bool {
        !isLimited || available >= neededMemory
    }
}

/// The folder the composed pages live in, shared with the app (which empties it
/// with the session, `ExtensionSessionBridge`): they show what someone watches.
struct ShelfPictureFolder: Sendable {
    /// Keep in sync with `ExtensionSessionBridge.shelfPicturesFolder`.
    static let path = "Library/Caches/TopShelfPictures"
    /// Interrupted runs after which a build stops composing.
    static let allowedInterruptions = 2

    let directory: URL

    init(directory: URL) { self.directory = directory }

    init?(appGroup: String) {
        // tvOS lets an app group write under `Library/Caches` only.
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        directory = container.appending(path: Self.path, directoryHint: .isDirectory)
    }

    func prepare() -> Bool {
        (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
    }

    func url(_ name: String) -> URL { directory.appending(path: name, directoryHint: .notDirectory) }

    func contains(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    /// Everything the shelf now shown does not name, half-written files
    /// included; only the interruption counter stays.
    func keepOnly(_ names: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where !names.contains(name) && !name.hasPrefix(Self.counterPrefix) {
            try? FileManager.default.removeItem(at: url(name))
        }
    }

    func removeAll() { keepOnly([]) }

    // MARK: Interruptions

    /// An extension killed for its memory answers NOTHING: the whole shelf goes,
    /// not one page. Each run counts itself before drawing and clears the count
    /// after; a build found interrupted twice in a row keeps to the server's
    /// pictures.
    private static let counterPrefix = "interrupted-"

    func mayCompose(build: String) -> Bool { interruptions(build) < Self.allowedInterruptions }

    func willCompose(build: String) {
        try? Data(String(interruptions(build) + 1).utf8).write(to: url(Self.counterPrefix + build))
    }

    func didCompose(build: String) {
        try? FileManager.default.removeItem(at: url(Self.counterPrefix + build))
    }

    private func interruptions(_ build: String) -> Int {
        (try? String(contentsOf: url(Self.counterPrefix + build), encoding: .utf8)).flatMap(Int.init) ?? 0
    }
}

/// One load at a time: a session change and the app leaving the screen each ask
/// for one, and two together would draw two pages at once and clean up each
/// other's files. The second finds the first one's pages.
actor ShelfPictureQueue {
    static let shared = ShelfPictureQueue()
    private var last: Task<Void, Never>?

    func run<Value: Sendable>(_ operation: @escaping @Sendable () async -> Value) async -> Value {
        let previous = last
        let task = Task {
            await previous?.value
            return await operation()
        }
        last = Task { _ = await task.value }
        return await task.value
    }
}
