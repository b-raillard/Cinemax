import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws one shelf page: the backdrop, a shade, then in one centred column the
/// title's logo (or its name), the line under it, the progress bar and the
/// synopsis, as a JPEG file. The system draws the two buttons right below.
///
/// Core Graphics, Core Text and ImageIO only, one page at a time: Apple keeps
/// the memory limit of a Top Shelf extension low, and warns against image work
/// there. The bitmap therefore lives in a mapped scratch file, which the system
/// can write out, and not in the extension's own memory.
enum ShelfPictureRenderer {
    struct Content {
        let title: String
        /// The same line, the fullest first: the first one that fits is drawn.
        let contexts: [String]
        /// 0...1, `nil` = no bar.
        let progress: Double?
        let synopsis: String?

        init(title: String, contexts: [String], progress: Double?, synopsis: String?) {
            (self.title, self.contexts, self.progress, self.synopsis) = (title, contexts, progress, synopsis)
        }

        init(_ picture: ShelfPicture) {
            self.init(
                title: picture.title, contexts: picture.contexts, progress: picture.progress, synopsis: picture.synopsis
            )
        }
    }

    struct Backdrop {
        let url: URL
        /// What was asked of the server, in pixels across: no more is read.
        let width: Int
    }

    /// Everything below is laid out on this canvas, then drawn at `scale`:
    /// 3840 pixels wide, or the text is soft on a 4K television. The mapped
    /// bitmap makes that cost no more memory than 1920 (measured).
    static let canvas = CGSize(width: 1920, height: 1080)
    static let scale: CGFloat = 2
    /// What to ask the server for: the logo's box in pixels.
    static let logoPixels = CGSize(width: Layout.logo.width * scale, height: Layout.logo.height * scale)

    /// Measured on tvOS 27.2, `.actions` carousel. The column ends above the
    /// chevron (y 744–760) and the dock (y 785) seen while the app's icon is
    /// selected, and above « Jouer » (y 798) once on the shelf; its sides stay
    /// clear of the arrows (x 90–170 and 1750–1830, y 500–580).
    enum Layout {
        static let bottom: CGFloat = 724
        static let width: CGFloat = 1100
        static let logo = CGSize(width: 640, height: 170)
        /// The largest size the whole name fits at, in that many lines.
        static let titleSizes: [(size: CGFloat, lines: Int)] = [(84, 1), (68, 2), (56, 3)]
        static let contextSize: CGFloat = 34
        static let synopsisSize: CGFloat = 29
        static let synopsisLines = 3
        static let gap: CGFloat = 26
        /// On top of `gap`: a logo has none of the blank a line of text has below.
        static let underLogo: CGFloat = 14
        static let bar = CGSize(width: 400, height: 8)
        /// The highest the column can start: the shade is tested from there.
        static let top: CGFloat = 290
    }

    /// `backdrop: nil` = the same page on a plain ground, for a title whose
    /// picture could not be had: it costs next to no memory. `false` = no file
    /// at `output`.
    static func render(
        _ content: Content, backdrop: Backdrop?, logo: URL?, scratch: URL, output: URL
    ) -> Bool {
        autoreleasepool {
            let width = Int(canvas.width * scale), height = Int(canvas.height * scale)
            guard let bitmap = MappedBitmap(width: width, height: height, file: scratch) else { return false }
            let context = bitmap.context
            context.interpolationQuality = .high
            // Top-left origin, in canvas points.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)

            drawGround(context)
            if let backdrop {
                guard drawBackdrop(backdrop, context) else { return false }
            }
            drawColumn(content, logo: logo, on: bitmap)
            return bitmap.writeJPEG(to: output, aside: scratch.appendingPathExtension("jpg"))
        }
    }

    // MARK: - The column

    private static func drawColumn(_ content: Content, logo: URL?, on bitmap: MappedBitmap) {
        let context = bitmap.context
        let line = content.contexts.lazy
            .compactMap { wrapped($0, size: Layout.contextSize, bold: true, lines: 1) }
            .first(where: \.isWhole)
            ?? content.contexts.last.flatMap { wrapped($0, size: Layout.contextSize, bold: true, lines: 1) }
        let synopsis = content.synopsis.flatMap {
            wrapped($0, size: Layout.synopsisSize, bold: false, lines: Layout.synopsisLines)
        }
        // From the bottom up: the column always ends right above the buttons.
        let synopsisTop = Layout.bottom - (synopsis?.height ?? 0)
        let barTop = synopsisTop - (synopsis == nil ? 0 : Layout.gap) - (content.progress == nil ? 0 : Layout.bar.height)
        let lineTop = barTop - (content.progress == nil ? 0 : Layout.gap * 0.7) - (line?.height ?? 0)
        let nameBottom = lineTop - Layout.gap

        let name = Layout.titleSizes.lazy
            .compactMap { wrapped(content.title, size: $0.size, bold: true, lines: $0.lines) }
            .first(where: \.isWhole)
            ?? Layout.titleSizes.last.flatMap { wrapped(content.title, size: $0.size, bold: true, lines: $0.lines) }
        let mark = logo.flatMap { placedLogo($0, bottom: nameBottom - Layout.underLogo, on: bitmap) }
        let top = nameBottom - (mark?.rect.height ?? name?.height ?? 0)
        let column = CGRect(x: (canvas.width - Layout.width) / 2, y: top, width: Layout.width, height: Layout.bottom - top)
        let forText = shade(from: bitmap.luminances(in: column, scale: scale).max() ?? 1, to: readableGround)
        drawShade(max(forText, mark?.shade ?? 0), from: top, context)

        if let mark {
            draw(mark.image, in: mark.rect, context)
        } else if let name {
            draw(name, top: nameBottom - name.height, context)
        }
        if let line { draw(line, top: lineTop, context) }
        if let progress = content.progress { drawBar(progress, at: barTop, context) }
        if let synopsis { draw(synopsis, top: synopsisTop, context) }
    }

    private struct Mark {
        let image: CGImage
        let rect: CGRect
        let shade: CGFloat
    }

    /// The logo, where it goes and the shade it asks for. A coloured one gets a
    /// darker ground, up to a point; past it the logo would vanish in what is
    /// behind it: `nil`, the name is written instead. By its mean, and for a mark
    /// LIGHTER than its ground, which the shade only ever darkens.
    private static func placedLogo(_ url: URL, bottom: CGFloat, on bitmap: MappedBitmap) -> Mark? {
        guard let image = image(url, maxPixels: Int(logoPixels.width)), let mark = LogoLegibility.measure(image) else { return nil }
        let size = fitting(CGSize(width: image.width, height: image.height), in: Layout.logo)
        let rect = CGRect(x: (canvas.width - size.width) / 2, y: bottom - size.height, width: size.width, height: size.height)
        let behind = bitmap.luminances(in: rect, scale: scale)
        guard !behind.isEmpty else { return nil }
        let needed = shade(
            from: behind.reduce(0, +) / Double(behind.count), to: (mark.mean + 0.05) / LogoLegibility.minimumContrast - 0.05
        )
        return needed <= heaviestShade ? Mark(image: image, rect: rect, shade: needed) : nil
    }

    // MARK: - Pictures

    /// What a title without its picture is written on.
    private static func drawGround(_ context: CGContext) {
        let colors = [CGColor(srgbRed: 0.10, green: 0.14, blue: 0.24, alpha: 1), CGColor(srgbRed: 0.03, green: 0.04, blue: 0.08, alpha: 1)]
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) else { return }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: canvas.height), options: [])
    }

    /// In four bands: a whole 1920 picture decoded at once costs 15 MB, in
    /// bands 10 (measured). A portrait one, stretched over the screen, only
    /// tints the ground.
    private static func drawBackdrop(_ backdrop: Backdrop, _ context: CGContext) -> Bool {
        guard let source = image(backdrop.url, maxPixels: backdrop.width) else { return false }
        let size = CGSize(width: source.width, height: source.height)
        let bands = 4, height = canvas.height / CGFloat(bands)
        for band in 0..<bands {
            let drawn = autoreleasepool { () -> Bool in
                guard let image = image(backdrop.url, maxPixels: backdrop.width) else { return false }
                context.saveGState()
                context.clip(to: CGRect(x: 0, y: CGFloat(band) * height, width: canvas.width, height: height))
                if size.width < size.height * 1.2 { context.setAlpha(0.35) }
                draw(image, in: filling(size), context)
                context.restoreGState()
                context.flush()
                return true
            }
            guard drawn else { return false }
        }
        return true
    }

    /// Undecoded until drawn, straight into the mapped bitmap: a third less
    /// memory than a thumbnail (measured). Only a picture larger than asked —
    /// a server that ignored `maxWidth` — goes through one, to stay bounded.
    private static func image(_ url: URL, maxPixels: Int) -> CGImage? {
        let uncached = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, uncached),
              let image = CGImageSourceCreateImageAtIndex(source, 0, uncached) else { return nil }
        guard image.width > maxPixels else { return image }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCache: false
        ] as CFDictionary)
    }

    static func filling(_ size: CGSize) -> CGRect {
        let factor = max(canvas.width / size.width, canvas.height / size.height)
        let filled = CGSize(width: size.width * factor, height: size.height * factor)
        return CGRect(
            x: (canvas.width - filled.width) / 2, y: (canvas.height - filled.height) / 2,
            width: filled.width, height: filled.height
        )
    }

    static func fitting(_ size: CGSize, in box: CGSize) -> CGSize {
        let factor = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * factor, height: size.height * factor)
    }

    private static func draw(_ image: CGImage, in rect: CGRect, _ context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    /// WCAG's contrast, for a light mark on a darker one.
    static func contrast(_ light: Double, over dark: Double) -> Double {
        (light + 0.05) / (dark + 0.05)
    }

    // MARK: - Shade, text, bar

    /// The lightest ground white text keeps 4.5:1 over, a little darker for
    /// what JPEG adds.
    static let readableGround = 0.166
    private static let lightestShade: CGFloat = 0.34
    private static let heaviestShade: CGFloat = 0.62

    /// How much black turns one luminance into the other. Never under a third:
    /// the column must detach itself from a dark picture too.
    static func shade(from luminance: Double, to ground: Double) -> CGFloat {
        func channel(_ value: Double) -> Double {
            value <= 0.0031308 ? max(value, 0) * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
        }
        guard luminance > ground, ground > 0 else { return luminance > ground ? 1 : lightestShade }
        return max(lightestShade, 1 - channel(ground) / channel(luminance))
    }

    /// Across the whole width, from the column down: an even darkening reads as
    /// the picture's own light, a patch behind the text as a stain. As light as
    /// this picture allows (`readableGround` behind the text), eased out above
    /// it, a little darker under the buttons and the dots.
    private static func drawShade(_ alpha: CGFloat, from top: CGFloat, _ context: CGContext) {
        let fade: CGFloat = 280, length = canvas.height - top + fade
        var stops = stride(from: CGFloat(0), through: 1, by: 0.1).map { ($0 * fade, alpha * $0 * $0 * (3 - 2 * $0)) }
        stops += [(Layout.bottom - top + fade, alpha), (length, max(alpha, 0.6))]
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: stops.map { CGColor(srgbRed: 0, green: 0, blue: 0, alpha: $0.1) } as CFArray,
            locations: stops.map { $0.0 / length }
        ) else { return }
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: top - fade), end: CGPoint(x: 0, y: canvas.height), options: []
        )
    }

    /// Text cut into centred lines.
    private struct Paragraph {
        let lines: [CTLine]
        let size: CGFloat
        /// `false` = it did not fit, and ends with an ellipsis.
        let isWhole: Bool
        var lineHeight: CGFloat { size * 1.2 }
        var height: CGFloat { CGFloat(lines.count) * lineHeight }
    }

    private static func attributed(_ text: String, size: CGFloat, bold: Bool) -> CFAttributedString? {
        guard let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil) else { return nil }
        return CFAttributedStringCreate(nil, text as CFString, [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        ] as CFDictionary)
    }

    private static func wrapped(_ text: String, size: CGFloat, bold: Bool, lines limit: Int) -> Paragraph? {
        guard !text.isEmpty, let string = attributed(text, size: size, bold: bold) else { return nil }
        let setter = CTTypesetterCreateWithAttributedString(string)
        let length = CFAttributedStringGetLength(string)
        var lines: [CTLine] = [], start = 0, last = CFRange()
        while start < length, lines.count < limit {
            last = CFRange(location: start, length: CTTypesetterSuggestLineBreak(setter, start, Layout.width))
            lines.append(CTTypesetterCreateLine(setter, last))
            start += last.length
        }
        let isWhole = start >= length
        // Cut after a whole word.
        if !isWhole, let dots = attributed("…", size: size, bold: bold) {
            let room = Layout.width - CTLineGetTypographicBounds(CTLineCreateWithAttributedString(dots), nil, nil, nil)
            let count = CTTypesetterSuggestLineBreak(setter, last.location, room)
            let words = (text as NSString).substring(with: NSRange(location: last.location, length: count))
                .trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            if let cut = attributed(words + "…", size: size, bold: bold) {
                lines[lines.count - 1] = CTLineCreateWithAttributedString(cut)
            }
        }
        return Paragraph(lines: lines, size: size, isWhole: isWhole)
    }

    private static func draw(_ paragraph: Paragraph, top: CGFloat, _ context: CGContext) {
        context.saveGState()
        context.setShadow(offset: .zero, blur: 12, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55))
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in paragraph.lines.enumerated() {
            let width = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
            context.textPosition = CGPoint(
                x: (canvas.width - width) / 2, y: top + CGFloat(index) * paragraph.lineHeight + paragraph.size * 0.95
            )
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }

    private static func drawBar(_ progress: Double, at y: CGFloat, _ context: CGContext) {
        let track = CGRect(
            x: (canvas.width - Layout.bar.width) / 2, y: y, width: Layout.bar.width, height: Layout.bar.height
        )
        var filled = track
        filled.size.width = max(track.height, track.width * min(max(progress, 0), 1))
        for (rect, alpha) in [(track, 0.35), (filled, 1)] {
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil))
            context.fillPath()
        }
    }
}

/// A bitmap whose pixels are a mapped file: dirty pages of a file do not count
/// in a process's memory footprint, which is what the system limits.
private final class MappedBitmap {
    let context: CGContext
    private let address: UnsafeMutableRawPointer
    private let length: Int

    init?(width: Int, height: Int, file: URL) {
        let bytesPerRow = width * 4, length = bytesPerRow * height
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        // The mapping outlives both the name and the descriptor: nothing is
        // left on disk, even if the extension is stopped here.
        defer { close(descriptor); unlink(file.path) }
        guard ftruncate(descriptor, off_t(length)) == 0,
              let address = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0),
              address != MAP_FAILED else { return nil }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: address, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            munmap(address, length)
            return nil
        }
        self.context = context
        self.address = address
        self.length = length
    }

    deinit { munmap(address, length) }

    /// The luminance of an area given in canvas points, one point in eight.
    func luminances(in area: CGRect, scale: CGFloat) -> [Double] {
        context.flush()
        let pixels = address.assumingMemoryBound(to: UInt8.self)
        return stride(from: area.minY, to: area.maxY, by: 8).flatMap { y in
            stride(from: area.minX, to: area.maxX, by: 8).map { x in
                let pixel = pixels + Int(y * scale) * context.bytesPerRow + Int(x * scale) * 4
                return LogoLegibility.luminance(
                    red: Double(pixel[2]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[0]) / 255
                )
            }
        }
    }

    /// Reads the mapped pixels in place (`makeImage()` would copy them). The
    /// caller keeps the bitmap alive for the whole call.
    func writeJPEG(to output: URL, aside partial: URL) -> Bool {
        context.flush()
        guard let space = context.colorSpace,
              let data = CFDataCreateWithBytesNoCopy(nil, address.assumingMemoryBound(to: UInt8.self), length, kCFAllocatorNull),
              let provider = CGDataProvider(data: data),
              let image = CGImage(
                width: context.width, height: context.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: context.bytesPerRow, space: space, bitmapInfo: context.bitmapInfo, provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return false }
        // Written aside, then moved: a file with the final name is complete.
        guard let destination = CGImageDestinationCreateWithURL(partial as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        // 0.95 looks the same, magnified: the blocks seen came from the source.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            unlink(partial.path)
            return false
        }
        return rename(partial.path, output.path) == 0
    }
}
