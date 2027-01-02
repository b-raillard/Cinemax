#if os(tvOS)
import CinemaxKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Cinemax

/// The shelf page with all its text written on it: what goes on it, what its
/// file is called, what it may cost, and what becomes of it when that is too much.
@Suite("Top Shelf composed pages")
struct ShelfPictureTests {
    private typealias Shelf = TopShelfCarousel

    private static let film = """
    {"Id":"f","Name":"Alien","BackdropImageTags":["b1","b2"],"ImageTags":{"Logo":"l1","Primary":"p"},
     "Overview":"Un  cargo.\\nUn passager.","RunTimeTicks":72000000000,"UserData":{"PlaybackPositionTicks":36000000000}}
    """
    private static let episode = """
    {"Id":"e","Name":"Pilote","SeriesName":"Dexter","SeriesId":"s","ParentIndexNumber":1,"IndexNumber":2,
     "ParentBackdropItemId":"s","ParentBackdropImageTags":["sb"],"ParentLogoItemId":"s","ParentLogoImageTag":"sl"}
    """

    private func picture(
        _ json: String, _ source: Shelf.Source = .inProgress, _ language: Shelf.Language = .french
    ) throws -> ShelfPicture? {
        ShelfPicture(Shelf.Entry(item: try JSONDecoder().decode(Shelf.Item.self, from: Data(json.utf8)), source: source), language)
    }

    // MARK: What goes on the page

    @Test("A film started: its logo, what is left, and the bar")
    func film() throws {
        let page = try #require(try picture(Self.film))
        #expect(page.backdrop == .init(itemId: "f", type: "Backdrop", tag: "b1"))
        #expect(page.logo == .init(itemId: "f", type: "Logo", tag: "l1"))
        #expect(page.title == "Alien")
        #expect(page.contexts == ["Reprendre · 1 h 0 min restantes"])
        #expect(page.synopsis == "Un cargo. Un passager.")
        #expect(page.progress == 0.5)
        #expect(try picture(Self.film, .recentlyAdded)?.progress == nil)
    }

    @Test("An episode goes by its series, picture, logo and name")
    func episode() throws {
        let page = try #require(try picture(Self.episode, .nextUp, .german))
        #expect(page.backdrop == .init(itemId: "s", type: "Backdrop", tag: "sb"))
        #expect(page.logo == .init(itemId: "s", type: "Logo", tag: "sl"))
        #expect(page.title == "Dexter")
        #expect(page.contexts == ["Als Nächstes · S1:E2 · Pilote", "Als Nächstes · S1:E2", "Als Nächstes"])
        #expect(page.synopsis == nil)
        #expect(page.progress == nil)
    }

    @Test("Every title with a name gets a page, whatever its artwork")
    func artwork() throws {
        #expect(try picture(#"{"Id":"f","Name":"Alien","BackdropImageTags":["b"]}"#)?.logo == nil)
        #expect(try picture(#"{"Id":"f","Name":"Alien","ImageTags":{"Thumb":"t"}}"#)?.backdrop == .init(itemId: "f", type: "Thumb", tag: "t"))
        #expect(try picture(#"{"Id":"f","Name":"Alien","ParentThumbItemId":"s","ParentThumbImageTag":"t"}"#)?.backdrop
            == .init(itemId: "s", type: "Thumb", tag: "t"))
        #expect(try picture(#"{"Id":"f","Name":"Alien","ImageTags":{"Primary":"p"}}"#)?.backdrop == .init(itemId: "f", type: "Primary", tag: "p"))
        #expect(try #require(try picture(#"{"Id":"f","Name":"Alien"}"#)).backdrop == nil)
        #expect(try picture(#"{"Id":"f","BackdropImageTags":["b"]}"#) == nil)
    }

    @Test("The bar is never empty nor full, and moves by twentieths")
    func progress() throws {
        func progress(_ position: Int64) throws -> Double? {
            try picture("{\"Id\":\"f\",\"Name\":\"A\",\"BackdropImageTags\":[\"b\"],\"RunTimeTicks\":1000,\"UserData\":{\"PlaybackPositionTicks\":\(position)}}")?.progress
        }
        #expect(try progress(1) == 0.05)
        #expect(try progress(999) == 0.95)
        #expect(try progress(510) == 0.5)
        #expect(try progress(0) == nil)
        #expect(try progress(1000) == nil)
    }

    // MARK: File names

    @Test("Whatever changes the page changes its name; the name says nothing")
    func fileNames() throws {
        let server = try #require(URL(string: "https://host/jellyfin"))
        func name(_ json: String, _ source: Shelf.Source = .inProgress, _ language: Shelf.Language = .french,
                  server: URL = server, user: String = "u") throws -> String {
            try #require(try picture(json, source, language)).fileName(serverURL: server, userId: user)
        }
        let reference = try name(Self.film)
        #expect(try name(Self.film) == reference)
        #expect(reference.wholeMatch(of: /[0-9a-f]{32}\.jpg/) != nil)
        let others = [
            try name(Self.film.replacingOccurrences(of: "b1", with: "b9")),
            try name(Self.film.replacingOccurrences(of: "l1", with: "l9")),
            try name(Self.film.replacingOccurrences(of: "Alien", with: "Aliens")),
            try name(Self.film.replacingOccurrences(of: "cargo", with: "vaisseau")),
            try #require(try picture(Self.film)).fileName(serverURL: server, userId: "u", .plain),
            try #require(try picture(Self.film)).fileName(serverURL: server, userId: "u", .draft),
            try name(Self.film.replacingOccurrences(of: "36000000000", with: "50000000000")),
            try name(Self.film, .recentlyAdded),
            try name(Self.film, .inProgress, .german),
            try name(Self.film, server: try #require(URL(string: "https://other"))),
            try name(Self.film, user: "v")
        ]
        #expect(Set(others + [reference]).count == others.count + 1)
    }

    /// tvOS keeps a picture by its URL: the page with its synopsis must not come
    /// back once spoilers are hidden.
    @Test("Hiding spoilers changes the page, so its name; not a film's nor a watched episode's")
    func spoilersChangeTheName() throws {
        let server = try #require(URL(string: "https://host/jellyfin"))
        func name(_ json: String, hidden: Bool) throws -> String {
            let item = try JSONDecoder().decode(Shelf.Item.self, from: Data(json.utf8)).hidingSpoilers(hidden)
            return try #require(ShelfPicture(Shelf.Entry(item: item, source: .nextUp), .french)).fileName(serverURL: server, userId: "u")
        }
        let synopsis = Self.episode.replacingOccurrences(of: "{\"Id\"", with: "{\"Type\":\"Episode\",\"Overview\":\"Il meurt.\",\"Id\"")
        let photo = Self.episode.replacingOccurrences(
            of: "{\"Id\"", with: "{\"Type\":\"Episode\",\"BackdropImageTags\":[\"b\"],\"Id\"")
        #expect(try name(synopsis, hidden: true) != name(synopsis, hidden: false))
        #expect(try name(photo, hidden: true) != name(photo, hidden: false))
        let watched = synopsis.replacingOccurrences(of: "{\"Type\"", with: "{\"UserData\":{\"Played\":true},\"Type\"")
        #expect(try name(watched, hidden: true) == name(watched, hidden: false))
        #expect(try name(Self.film, hidden: true) == name(Self.film, hidden: false))
    }

    // MARK: Memory and interruptions

    @Test("The widest picture there is memory for, then the text alone, then nothing")
    func memory() {
        func means(
            _ megabytes: Int, as composer: ShelfLoader.Composer = .extension, isLimited: Bool = true, interruptions: Int = 0
        ) -> ShelfPicture.Means {
            ShelfPicture.means(
                widths: composer.backdropWidths, available: megabytes * 1_048_576, isLimited: isLimited, interruptions: interruptions
            )
        }
        #expect(means(0, isLimited: false) == .picture(width: 1920))
        #expect([28, 27, 14, 13, 6, 5, 0].map { means($0) } == [
            .picture(width: 1920), .picture(width: 1280), .picture(width: 1280), .plain, .plain, .none, .none
        ])
        #expect((0...4).map { means(100, interruptions: $0) } == [
            .picture(width: 1920), .picture(width: 1280), .plain, .none, .none
        ])
        // The app, whose page is as wide as the television.
        #expect(means(0, as: .app, isLimited: false) == .picture(width: 3840))
        #expect([2_000, 70, 69, 27, 13].map { means($0, as: .app) } == [
            .picture(width: 3840), .picture(width: 3840), .picture(width: 1920), .picture(width: 1280), .plain
        ])
    }

    private func withFolder(_ body: (ShelfPictureFolder) throws -> Void) throws {
        let folder = ShelfPictureFolder(directory: .temporaryDirectory.appending(path: "shelf-\(UUID().uuidString)"))
        #expect(folder.prepare())
        defer { try? FileManager.default.removeItem(at: folder.directory) }
        try body(folder)
    }

    @Test("An interruption counts for the whole build, whatever succeeds after it")
    func interruptions() throws {
        try withFolder { folder in
            folder.willDraw(build: "1")
            folder.didDraw(build: "1")
            #expect(folder.interruptions(build: "1") == 0)
            folder.willDraw(build: "1") // Stopped here.
            #expect(folder.interruptions(build: "1") == 1)
            folder.willDraw(build: "1")
            folder.didDraw(build: "1")
            #expect(folder.interruptions(build: "1") == 1)
            #expect(folder.interruptions(build: "2") == 0)
            folder.removeAll()
            #expect(folder.interruptions(build: "1") == 1)
        }
    }

    @Test("A second load waits for the first to be done")
    func queue() async {
        let queue = ShelfPictureQueue()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let (events, event) = AsyncStream<String>.makeStream()
        async let first: Void = queue.run {
            start.finish()
            for await _ in released {}
            event.yield("first done")
        }
        for await _ in started {}
        async let second: Void = queue.run { event.yield("second") }
        // Give a queue that does not wait every chance to run the second.
        for _ in 0..<100 { await Task.yield() }
        release.finish()
        _ = await (first, second)
        event.finish()
        #expect(await events.reduce(into: [String]()) { $0.append($1) } == ["first done", "second"])
    }

    @Test("Pages neither shown nor used since go; the trace stays until the session does")
    func cleaning() throws {
        try withFolder { folder in
            let names = ["shown.jpg", "old.jpg", "used.jpg", "scratch-1"]
            for name in names {
                try Data([1]).write(to: folder.url(name))
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: folder.url(name).path)
            }
            var trace = ShelfTrace(composer: "app", version: "1 (1)", start: .now)
            trace.pages = [.reused, .composed(width: 1920, milliseconds: 300)]
            folder.write(trace)
            // The next load finds everything: it does not erase that.
            trace.pages = [.reused, .reused]
            folder.write(trace)
            #expect(folder.contains("trace-app-composing.txt"))
            let start = Date(timeIntervalSinceNow: -30)
            #expect(folder.use("used.jpg"))
            #expect(!folder.use("absent.jpg"))
            folder.keepOnly(["shown.jpg"], usedBefore: start)
            #expect(names.map(folder.contains) == [true, false, true, false])
            #expect(folder.contains("trace-app.txt"))
            folder.removeAll()
            #expect(!folder.contains("shown.jpg") && !folder.contains("trace-app.txt"))
        }
    }

    @Test("The extension's page is a draft: the app makes the full one, which then replaces it")
    func drafts() throws {
        try withFolder { folder in
            func page(_ json: String) throws -> ShelfLoader.Page {
                ShelfLoader.Page(
                    try #require(try picture(json)), serverURL: try #require(URL(string: "https://host")), userId: "u"
                )
            }
            func make(_ name: String, secondsAgo: TimeInterval) throws {
                try Data([1]).write(to: folder.url(name))
                try FileManager.default.setAttributes(
                    [.modificationDate: Date(timeIntervalSinceNow: -secondsAgo)], ofItemAtPath: folder.url(name).path
                )
            }
            let film = try page(Self.film)
            #expect(Set([film.name, film.draftName, film.plainName]).count == 3)
            #expect(film.wholeName(by: .extension) == film.draftName && film.wholeName(by: .app) == film.name)
            #expect(film.found(by: .extension, in: folder) == .waiting)

            try make(film.draftName, secondsAgo: 60)
            #expect(film.found(by: .app, in: folder) == .waiting)
            #expect(film.found(by: .extension, in: folder) == .draft(nil))

            // The app finishes while that load, begun earlier, still hands over
            // the draft: its clean-up keeps both.
            try make(film.name, secondsAgo: 10)
            folder.keepOnly([film.draftName], usedBefore: Date(timeIntervalSinceNow: -20))
            #expect(folder.contains(film.name) && folder.contains(film.draftName))

            // The next one finds the full page, and leaves the draft to go.
            try make(film.draftName, secondsAgo: 30)
            let start = Date(timeIntervalSinceNow: -5)
            #expect(film.found(by: .extension, in: folder) == .reused)
            #expect(film.found(by: .app, in: folder) == .reused)
            folder.keepOnly([film.name], usedBefore: start)
            #expect(folder.contains(film.name) && !folder.contains(film.draftName))

            // With no artwork there is nothing for the app to do better.
            let bare = try page(#"{"Id":"f","Name":"Alien"}"#)
            #expect(bare.draftName == bare.name)
        }
    }

    @Test("The trace: figures, and a reason for each page that is not whole")
    func trace() {
        var trace = ShelfTrace(composer: "extension", version: "2.9.2 (412)", start: Date(timeIntervalSince1970: 0))
        trace.before = .init(available: 30, footprint: 12, peak: 13)
        trace.after = .init(available: 28, footprint: 14, peak: 24)
        (trace.interruptions, trace.milliseconds, trace.isFinished) = (1, 1234, true)
        trace.pages = [.reused, .composed(width: 1280, milliseconds: 300), .plain(.download), .missing(.memory), .drawing(width: 1920), .draft(nil), .draft(.time)]
        #expect(trace.text == """
        version 2.9.2 (412)
        start 1970-01-01T00:00:00Z
        finished 1 after 1234ms
        interruptions 1
        MB before: available 30 footprint 12 peak 13
        MB after: available 28 footprint 14 peak 24
        pages wanted 7 reused 1 draft 2 composed 1 plain 1
        1 reused
        2 composed 1280 300ms
        3 plain download
        4 missing memory
        5 drawing 1920
        6 draft
        7 draft time

        """)
        trace.pages = [.reused, .draft(nil), .missing(.name)]
        #expect(!trace.hadPagesToMake)
        trace.pages = [.reused, .draft(.time)]
        #expect(trace.hadPagesToMake)
        #expect(ShelfTrace.Memory.now.footprint > 0)
    }

    // MARK: Drawing

    private func write(_ size: CGSize, _ color: CGColor, to url: URL) throws {
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color)
        context.fill(CGRect(origin: .zero, size: size))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// What is lit on a page drawn over black, in canvas points.
    private func litArea(_ url: URL) throws -> CGRect {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 3840 && image.height == 2160)
        let width = 960, height = 540
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let lit = pixels.indices.filter { pixels[$0] > 100 }
        let columns = lit.map { $0 % width }, rows = lit.map { $0 / width }
        let left = try #require(columns.min()), right = try #require(columns.max())
        let top = try #require(rows.min()), bottom = try #require(rows.max())
        return CGRect(x: left * 2, y: top * 2, width: (right - left) * 2, height: (bottom - top) * 2)
    }

    /// The chevron over the dock starts at y 744 and « Jouer » at 798; the
    /// arrows end at x 170 and start again at 1750.
    @Test("Name or logo, the column stays centred, above the buttons and between the arrows", arguments: [false, true])
    func placement(hasLogo: Bool) throws {
        try withFolder { folder in
            let backdrop = folder.url("backdrop.png"), logo = folder.url("logo.png"), page = folder.url("page.jpg")
            try write(CGSize(width: 1280, height: 720), CGColor(red: 0, green: 0, blue: 0, alpha: 1), to: backdrop)
            try write(CGSize(width: 400, height: 400), CGColor(red: 1, green: 1, blue: 1, alpha: 1), to: logo)
            let long = String(repeating: "Ein wirklich sehr langer Titel ", count: 20)
            let content = ShelfPictureRenderer.Content(
                title: long, contexts: ["Fortsetzen · \(long)", "Fortsetzen · noch 12 Std. 44 Min. · S12:E104"],
                progress: 0.95, synopsis: long
            )
            #expect(ShelfPictureRenderer.render(
                content, backdrop: .init(url: backdrop, width: 1280), logo: hasLogo ? logo : nil, scratch: folder.url("scratch"), output: page
            ))
            let lit = try litArea(page)
            #expect(CGRect(x: 400, y: ShelfPictureRenderer.Layout.top, width: 1120, height: 730 - ShelfPictureRenderer.Layout.top).contains(lit), "\(lit)")
            #expect(lit.maxY > 700)
            #expect(abs(lit.midX - 960) < 20)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.directory.path).allSatisfy { !$0.hasPrefix("scratch") })
        }
    }

    @Test("With no picture, the same column on a plain ground")
    func plain() throws {
        try withFolder { folder in
            let page = folder.url("page.jpg")
            #expect(ShelfPictureRenderer.render(
                .init(title: "Alien", contexts: ["Reprendre"], progress: nil, synopsis: nil),
                backdrop: nil, logo: nil, scratch: folder.url("scratch"), output: page
            ))
            let lit = try litArea(page)
            #expect(abs(lit.midX - 960) < 20 && lit.maxY < 730 && lit.minY > 500, "\(lit)")
        }
    }

    /// The page over a plain backdrop, read back at one pixel per four points.
    private func luminances(
        backdrop shade: CGFloat, logo: CGFloat? = nil, title: String = " ", synopsis: String? = nil, _ folder: ShelfPictureFolder
    ) throws -> (Int, Int) -> Double {
        let backdrop = folder.url("backdrop.png"), mark = folder.url("logo.png"), page = folder.url("page.jpg")
        try write(CGSize(width: 1280, height: 720), CGColor(red: shade, green: shade, blue: shade, alpha: 1), to: backdrop)
        if let logo { try write(CGSize(width: 640, height: 190), CGColor(red: logo, green: logo, blue: logo, alpha: 1), to: mark) }
        #expect(ShelfPictureRenderer.render(
            .init(title: title, contexts: [" "], progress: nil, synopsis: synopsis), backdrop: .init(url: backdrop, width: 1280), logo: logo == nil ? nil : mark,
            scratch: folder.url("scratch"), output: page
        ))
        let source = try #require(CGImageSourceCreateWithURL(page as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = 480, height = 270
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return { x, y in
            let value = Double(pixels[(y / 4 * width + x / 4) * 4]) / 255
            return LogoLegibility.luminance(red: value, green: value, blue: value)
        }
    }

    @Test("White text reads over a white picture, which is left alone further out")
    func shade() throws {
        try withFolder { folder in
            // Three lines of name and three of synopsis, all of blanks.
            let luminance = try luminances(
                backdrop: 1, title: String(repeating: "\u{A0}", count: 200), synopsis: String(repeating: "\u{A0}", count: 400), folder
            )
            for y in stride(from: 332, to: 724, by: 12) {
                for x in stride(from: 410, to: 1_510, by: 20) {
                    let contrast = ShelfPictureRenderer.contrast(1, over: luminance(x, y))
                    #expect(contrast >= 4.5, "\(contrast) at \(x), \(y)")
                }
            }
            #expect(luminance(960, 20) > 0.95)
        }
    }

    @Test("The shade is what this ground needs, never less than a third")
    func shadeAmount() {
        let ground = ShelfPictureRenderer.readableGround
        #expect(ShelfPictureRenderer.contrast(1, over: ground) > 4.5)
        #expect((0.55...0.6).contains(ShelfPictureRenderer.shade(from: 1, to: ground)))
        #expect(ShelfPictureRenderer.shade(from: 0.02, to: ground) == 0.34)
        #expect(ShelfPictureRenderer.shade(from: 0.5, to: -0.01) == 1)
    }

    @Test("A logo that would vanish in its background gives way to the name")
    func logoLegibility() throws {
        try withFolder { folder in
            func isDrawn(_ logo: CGFloat, over backdrop: CGFloat) throws -> Bool {
                let with = try luminances(backdrop: backdrop, logo: logo, folder)(960, 570)
                return abs(with - (try luminances(backdrop: backdrop, folder))(960, 570)) > 0.02
            }
            let drawn = try [(1, 1), (0.5, 0.2), (0.5, 1), (0, 0.5)].map { try isDrawn($0.0, over: $0.1) }
            #expect(drawn == [true, true, false, false])
        }
    }

    @Test("An unreadable backdrop leaves no file")
    func unreadable() throws {
        try withFolder { folder in
            try Data("not a picture".utf8).write(to: folder.url("backdrop"))
            let isDrawn = ShelfPictureRenderer.render(
                .init(title: "Alien", contexts: [], progress: nil, synopsis: nil), backdrop: .init(url: folder.url("backdrop"), width: 1280),
                logo: nil, scratch: folder.url("scratch"), output: folder.url("page.jpg")
            )
            #expect(!isDrawn)
            #expect(!folder.contains("page.jpg") && !folder.contains("scratch"))
        }
    }

    @Test("The app empties the folder the shelf writes to")
    func sharedFolder() {
        #expect(ExtensionSessionBridge.shelfPicturesFolder == ShelfPictureFolder.path)
    }
}
#endif
