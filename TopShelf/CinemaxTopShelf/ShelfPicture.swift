import CryptoKit
import Foundation

/// The shelf page with all its text written into it: over the `.actions`
/// carousel tvOS draws its two buttons and nothing else (27.2). What goes on
/// each page, what its file is called and what may be composed at all is
/// decided here, `ShelfPictureRenderer` draws, `ShelfLoader` downloads.
struct ShelfPicture: Equatable, Sendable {
    /// Bumped whenever the drawing changes: older files are not reused, and
    /// tvOS, which keeps a picture by its URL (seen), does not show the old one.
    static let layoutVersion = 4

    struct Source: Equatable, Sendable {
        let itemId: String
        let type: String
        let tag: String
    }

    /// `nil` = a title with no artwork at all: a plain ground.
    let backdrop: Source?
    /// The film's own, or the series' for an episode. `nil` = the name.
    let logo: Source?
    let title: String
    /// Why it is here, what is left, which episode: the same line, the fullest
    /// first. The first one that fits is written.
    let contexts: [String]
    let synopsis: String?
    /// In twentieths, so a file outlives a few minutes' difference.
    let progressStep: Int?

    static let progressSteps = 20

    /// `nil` = no name to write.
    init?(_ entry: TopShelfCarousel.Entry, _ language: TopShelfCarousel.Language) {
        let item = entry.item
        title = TopShelfCarousel.title(item)
        guard !title.isEmpty else { return nil }
        backdrop = TopShelfCarousel.artwork(for: item).map {
            Source(itemId: $0.itemId, type: $0.type, tag: Self.tag(of: $0, item))
        }
        logo = Self.logo(item)
        let why = TopShelfCarousel.contextTitle(entry, language)
        contexts = [TopShelfCarousel.episodeLine(item), TopShelfCarousel.episodeCode(item)]
            .compactMap { $0 }.map { "\(why) · \($0)" } + [why]
        synopsis = TopShelfCarousel.synopsis(item)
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
        case "Primary": (own ? item.imageTags?["Primary"] : item.seriesPrimaryImageTag) ?? ""
        default: (own ? item.imageTags?["Thumb"] : item.parentThumbImageTag) ?? ""
        }
    }

    /// The same page, better and better. A name for each: tvOS keeps a picture
    /// by its URL, and would go on showing the first one it was given.
    enum Version: String, Sendable {
        /// Its text, until its picture is had.
        case plain
        /// The extension's, from the small picture its memory allows.
        case draft
        /// The app's.
        case full = ""
    }

    /// One name per drawing: anything that changes the page changes it, the
    /// account included. A digest, so the folder says neither what is watched
    /// nor by whom.
    func fileName(serverURL: URL, userId: String, _ version: Version = .full) -> String {
        let parts = [
            String(Self.layoutVersion), serverURL.absoluteString, userId,
            backdrop?.itemId ?? "", backdrop?.type ?? "", backdrop?.tag ?? "",
            logo?.itemId ?? "", logo?.tag ?? "",
            title, contexts.joined(separator: "\n"), synopsis ?? "", progressStep.map(String.init) ?? "",
            version.rawValue
        ]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    // MARK: - Memory

    /// What composing one page may add to the process, by the picture's width
    /// (`nil` = the plain page): measured on this very code (4, 9, 19 and 47 MB
    /// for the most expensive files, progressive ones with a large logo), then
    /// half as much again.
    static func neededMemory(width: Int?) -> Int {
        let megabytes = switch width {
        case nil: 6
        case .some(...1280): 14
        case .some(...1920): 28
        default: 70
        }
        return megabytes * 1_048_576
    }

    /// What one page is made from: the widest picture there is memory for, no
    /// picture, or nothing at all.
    enum Means: Equatable, Sendable {
        case picture(width: Int)
        case plain
        case none
    }

    /// `available` is `os_proc_available_memory()`: 0 where the system sets no
    /// limit (the simulator) AND past the limit, hence `isLimited`. Each
    /// interruption of this build (`ShelfPictureFolder`) takes one step down.
    /// `widths` = what the composer asks for, the best first.
    static func means(widths: [Int], available: Int, isLimited: Bool, interruptions: Int) -> Means {
        let steps: [Means] = widths.map { .picture(width: $0) } + [.plain]
        return steps.dropFirst(interruptions).first {
            guard isLimited else { return true }
            let width: Int? = if case .picture(let width) = $0 { width } else { nil }
            return available >= neededMemory(width: width)
        } ?? .none
    }
}

/// The folder the composed pages live in, shared with the app (which empties it
/// with the session, `ExtensionSessionBridge`): they show what someone watches.
struct ShelfPictureFolder: Sendable {
    /// Keep in sync with `ExtensionSessionBridge.shelfPicturesFolder`.
    static let path = "Library/Caches/TopShelfPictures"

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

    /// Whether that page is there, dated from now: `keepOnly` spares it.
    func use(_ name: String) -> Bool {
        (try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url(name).path)) != nil
    }

    /// Everything the shelf just handed over does not name, half-written files
    /// included; the interruption counter and the traces stay. Called AFTER the
    /// hand-over — until then the previous pages are the ones on screen — and
    /// never on a page used since `date`: another load, or the app, needs it.
    func keepOnly(_ names: Set<String>, usedBefore date: Date) {
        remove { name in
            guard !names.contains(name), !name.hasPrefix(Self.tracePrefix) else { return false }
            let used = try? FileManager.default.attributesOfItem(atPath: url(name).path)[.modificationDate] as? Date
            return (used ?? .distantPast) < date
        }
    }

    /// With the session: only the interruption counter, which says nothing of
    /// anyone, stays.
    func removeAll() { remove { _ in true } }

    private func remove(where isUnwanted: (String) -> Bool) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where !name.hasPrefix(Self.counterPrefix) && isUnwanted(name) {
            try? FileManager.default.removeItem(at: url(name))
        }
    }

    // MARK: Trace

    private static let tracePrefix = "trace-"

    /// The last run of each composer, rewritten as it goes: the only word of a
    /// real device that can be read from outside (its log cannot). A run that
    /// had pages to make keeps a file of its own: the shelf loads again as soon
    /// as the app is done, finds them all, and would erase what it says.
    func write(_ trace: ShelfTrace) {
        try? Data(trace.text.utf8).write(to: url(Self.tracePrefix + trace.composer + (trace.hadPagesToMake ? "-composing" : "") + ".txt"), options: .atomic)
    }

    // MARK: Interruptions

    /// An extension killed for its memory answers NOTHING: the whole shelf goes,
    /// not one page. Each page counts itself before it is drawn and takes itself
    /// off after; what is left is how often this build was stopped while
    /// drawing. It then composes from less for good (`ShelfPicture.means`): a
    /// count cleared by the next success would have it killed at every load.
    private static let counterPrefix = "interrupted-"

    func willDraw(build: String) { set(interruptions(build: build) + 1, build: build) }

    func didDraw(build: String) { set(interruptions(build: build) - 1, build: build) }

    private func set(_ count: Int, build: String) {
        let counter = url(Self.counterPrefix + build)
        if count > 0 {
            try? Data(String(count).utf8).write(to: counter)
        } else {
            try? FileManager.default.removeItem(at: counter)
        }
    }

    func interruptions(build: String) -> Int {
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
