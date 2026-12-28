#if os(tvOS)
import CinemaxKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Cinemax

/// The shelf page with its title written on it: what goes on it, what its file
/// is called, and when the server's own picture is kept instead.
@Suite("Top Shelf composed pages")
struct ShelfPictureTests {
    private typealias Shelf = TopShelfCarousel

    private static let film = """
    {"Id":"f","Name":"Alien","BackdropImageTags":["b1","b2"],"ImageTags":{"Logo":"l1","Primary":"p"},
     "RunTimeTicks":72000000000,"UserData":{"PlaybackPositionTicks":36000000000}}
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
        #expect(page.context == "Reprendre · 1 h 0 min restantes")
        #expect(page.progress == 0.5)
        #expect(try picture(Self.film, .recentlyAdded)?.progress == nil)
    }

    @Test("An episode goes by its series, picture, logo and name")
    func episode() throws {
        let page = try #require(try picture(Self.episode, .nextUp, .german))
        #expect(page.backdrop == .init(itemId: "s", type: "Backdrop", tag: "sb"))
        #expect(page.logo == .init(itemId: "s", type: "Logo", tag: "sl"))
        #expect(page.title == "Dexter")
        #expect(page.context == "Als Nächstes · S1:E2")
        #expect(page.progress == nil)
    }

    @Test("No logo: the name. No wide picture, or no name: the server's page")
    func fallbacks() throws {
        #expect(try picture(#"{"Id":"f","Name":"Alien","BackdropImageTags":["b"]}"#)?.logo == nil)
        #expect(try picture(#"{"Id":"f","Name":"Alien","ImageTags":{"Thumb":"t"}}"#)?.backdrop == .init(itemId: "f", type: "Thumb", tag: "t"))
        #expect(try picture(#"{"Id":"f","Name":"Alien","ParentThumbItemId":"s","ParentThumbImageTag":"t"}"#)?.backdrop
            == .init(itemId: "s", type: "Thumb", tag: "t"))
        #expect(try picture(#"{"Id":"f","Name":"Alien","ImageTags":{"Primary":"p","Logo":"l"}}"#) == nil)
        #expect(try picture(#"{"Id":"f","Name":"Alien"}"#) == nil)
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
            try name(Self.film.replacingOccurrences(of: "36000000000", with: "50000000000")),
            try name(Self.film, .recentlyAdded),
            try name(Self.film, .inProgress, .german),
            try name(Self.film, server: try #require(URL(string: "https://other"))),
            try name(Self.film, user: "v")
        ]
        #expect(Set(others + [reference]).count == others.count + 1)
    }

    // MARK: Memory and interruptions

    @Test("Composes only with memory to spare; no limit is not no memory")
    func memory() {
        #expect(ShelfPicture.allowsComposing(available: 0, isLimited: false))
        #expect(!ShelfPicture.allowsComposing(available: 0, isLimited: true))
        #expect(!ShelfPicture.allowsComposing(available: ShelfPicture.neededMemory - 1, isLimited: true))
        #expect(ShelfPicture.allowsComposing(available: ShelfPicture.neededMemory, isLimited: true))
    }

    private func withFolder(_ body: (ShelfPictureFolder) throws -> Void) throws {
        let folder = ShelfPictureFolder(directory: .temporaryDirectory.appending(path: "shelf-\(UUID().uuidString)"))
        #expect(folder.prepare())
        defer { try? FileManager.default.removeItem(at: folder.directory) }
        try body(folder)
    }

    @Test("Two interrupted runs stop a build; one finished run clears the count")
    func interruptions() throws {
        try withFolder { folder in
            folder.willCompose(build: "1")
            #expect(folder.mayCompose(build: "1"))
            folder.willCompose(build: "1")
            #expect(!folder.mayCompose(build: "1"))
            #expect(folder.mayCompose(build: "2"))
            folder.removeAll()
            #expect(!folder.mayCompose(build: "1"))
            folder.didCompose(build: "1")
            #expect(folder.mayCompose(build: "1"))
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

    @Test("Only the pages now shown are kept")
    func cleaning() throws {
        try withFolder { folder in
            for name in ["a.jpg", "b.jpg", "c.jpg.partial"] { try Data([1]).write(to: folder.url(name)) }
            folder.keepOnly(["b.jpg"])
            #expect(["a.jpg", "b.jpg", "c.jpg.partial"].map(folder.contains) == [false, true, false])
            folder.removeAll()
            #expect(!folder.contains("b.jpg"))
        }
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

    /// The arrows start at y 499; the app row, the buttons and the summary are
    /// lower still. 90 and 60 points are the television's safe margins.
    @Test("Name or logo, the block stays in the margins and above the arrows", arguments: [false, true])
    func placement(hasLogo: Bool) throws {
        try withFolder { folder in
            let backdrop = folder.url("backdrop.png"), logo = folder.url("logo.png"), page = folder.url("page.jpg")
            try write(CGSize(width: 1280, height: 720), CGColor(red: 0, green: 0, blue: 0, alpha: 1), to: backdrop)
            try write(CGSize(width: 400, height: 400), CGColor(red: 1, green: 1, blue: 1, alpha: 1), to: logo)
            let content = ShelfPictureRenderer.Content(
                title: String(repeating: "Un titre vraiment très long ", count: 8),
                context: "Reprendre · 12 h 44 min restantes · S12:E104", progress: 0.95
            )
            #expect(ShelfPictureRenderer.render(
                content, backdrop: backdrop, logo: hasLogo ? logo : nil, scratch: folder.url("scratch"), output: page
            ))
            let lit = try litArea(page)
            #expect(CGRect(x: 88, y: 60, width: 960, height: 420).contains(lit), "\(lit)")
            #expect(!folder.contains("scratch"))
        }
    }

    /// The page over a plain backdrop, read back at one pixel per four points.
    private func luminances(backdrop shade: CGFloat, logo: CGFloat? = nil, _ folder: ShelfPictureFolder) throws -> (Int, Int) -> Double {
        let backdrop = folder.url("backdrop.png"), mark = folder.url("logo.png"), page = folder.url("page.jpg")
        try write(CGSize(width: 1280, height: 720), CGColor(red: shade, green: shade, blue: shade, alpha: 1), to: backdrop)
        if let logo { try write(CGSize(width: 640, height: 190), CGColor(red: logo, green: logo, blue: logo, alpha: 1), to: mark) }
        #expect(ShelfPictureRenderer.render(
            .init(title: " ", context: " ", progress: nil), backdrop: backdrop, logo: logo == nil ? nil : mark,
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
            return ShelfPictureRenderer.luminance(red: value, green: value, blue: value)
        }
    }

    @Test("White text reads over a white picture, which is left alone further out")
    func shade() throws {
        try withFolder { folder in
            let luminance = try luminances(backdrop: 1, folder)
            // The name's lines, then the narrower one under them.
            for y in stride(from: 90, to: 350, by: 20) {
                for x in stride(from: 90, to: y < 280 ? 870 : 740, by: 20) {
                    let contrast = ShelfPictureRenderer.contrast(1, over: luminance(x, y))
                    #expect(contrast >= 4.5, "\(contrast) at \(x), \(y)")
                }
            }
            #expect(luminance(1_800, 200) > 0.95)
            #expect(luminance(960, 900) > 0.95)
        }
    }

    @Test("A logo that would vanish in its background gives way to the name")
    func logoLegibility() throws {
        try withFolder { folder in
            func isDrawn(_ logo: CGFloat, over backdrop: CGFloat) throws -> Bool {
                let with = try luminances(backdrop: backdrop, logo: logo, folder)(400, 180)
                return abs(with - (try luminances(backdrop: backdrop, folder))(400, 180)) > 0.02
            }
            let drawn = try [(1, 1), (0.5, 0.2), (0.5, 1), (0, 0.5)].map { try isDrawn($0.0, over: $0.1) }
            #expect(drawn == [true, true, false, false])
        }
    }

    @Test("An unreadable backdrop leaves no file")
    func unreadable() throws {
        try withFolder { folder in
            try Data("not a picture".utf8).write(to: folder.url("backdrop"))
            #expect(!ShelfPictureRenderer.render(
                .init(title: "Alien", context: "", progress: nil), backdrop: folder.url("backdrop"), logo: nil,
                scratch: folder.url("scratch"), output: folder.url("page.jpg")
            ))
            #expect(!folder.contains("page.jpg") && !folder.contains("scratch"))
        }
    }

    @Test("The app empties the folder the shelf writes to")
    func sharedFolder() {
        #expect(ExtensionSessionBridge.shelfPicturesFolder == ShelfPictureFolder.path)
    }
}
#endif
