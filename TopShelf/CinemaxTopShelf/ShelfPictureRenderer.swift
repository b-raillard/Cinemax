import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws one shelf page: the backdrop, a shade, the title's logo (or its name),
/// the line under it and the progress bar, as a JPEG file.
///
/// Core Graphics, Core Text and ImageIO only, one page at a time: Apple keeps
/// the memory limit of a Top Shelf extension low, and warns against image work
/// there. The bitmap therefore lives in a mapped scratch file, which the system
/// can write out, and not in the extension's own memory.
enum ShelfPictureRenderer {
    struct Content {
        let title: String
        let context: String
        /// 0...1, `nil` = no bar.
        let progress: Double?
    }

    /// Everything below is laid out on this canvas, then drawn at `scale`:
    /// 3840 pixels wide, or the text is soft on a 4K television. The mapped
    /// bitmap makes that cost no more memory than 1920 (measured).
    static let canvas = CGSize(width: 1920, height: 1080)
    static let scale: CGFloat = 2
    /// What to ask the server for, in pixels. The backdrop's decoding is the
    /// peak of the extension's memory: a 3840 one costs three times as much.
    static let backdropWidth = 1920
    static let logoWidth = 1280

    /// The block stays above the carousel's arrows (y 499–579, x 90–170) and
    /// clear of the app row, the buttons and the summary, all lower down.
    enum Layout {
        static let left: CGFloat = 90
        static let top: CGFloat = 90
        static let logo = CGSize(width: 640, height: 190)
        static let titleWidth: CGFloat = 780
        /// The largest size the whole name fits at, in that many lines.
        static let titleSizes: [(size: CGFloat, lines: Int)] = [(84, 2), (68, 2), (56, 3)]
        static let contextSize: CGFloat = 36
        static let gap: CGFloat = 30
        static let bar = CGSize(width: 400, height: 8)
    }

    /// `false` = no file at `output`; the caller keeps the server's picture.
    static func render(
        _ content: Content, backdrop: URL, logo: URL?, scratch: URL, output: URL
    ) -> Bool {
        autoreleasepool {
            let width = Int(canvas.width * scale), height = Int(canvas.height * scale)
            guard let bitmap = MappedBitmap(width: width, height: height, file: scratch) else { return false }
            let context = bitmap.context
            context.interpolationQuality = .high
            // Top-left origin, in canvas points.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)

            let drawn = autoreleasepool { () -> Bool in
                guard let image = decoded(backdrop, maxPixels: backdropWidth) else { return false }
                draw(image, in: filling(CGSize(width: image.width, height: image.height)), context)
                return true
            }
            guard drawn else { return false }
            drawShade(context)

            var y = Layout.top
            let mark = logo.flatMap { decoded($0, maxPixels: logoWidth) }.map { image in
                (image, CGRect(
                    origin: CGPoint(x: Layout.left, y: y),
                    size: fitting(CGSize(width: image.width, height: image.height), in: Layout.logo)
                ))
            }
            if let (image, rect) = mark, isLegible(image, over: bitmap.luminance(in: rect, scale: scale)) {
                draw(image, in: rect, context)
                y += rect.height
            } else {
                y += drawTitle(content.title, at: y, context)
            }
            y += Layout.gap
            y += drawLine(content.context, size: Layout.contextSize, at: y, context)
            if let progress = content.progress {
                drawBar(progress, at: y + Layout.gap * 0.7, context)
            }
            return bitmap.writeJPEG(to: output)
        }
    }

    // MARK: - Pictures

    /// Undecoded until drawn, straight into the mapped bitmap: a third less
    /// memory than a thumbnail (measured). Only a picture larger than asked —
    /// a server that ignored `maxWidth` — goes through one, to stay bounded.
    private static func decoded(_ url: URL, maxPixels: Int) -> CGImage? {
        let uncached = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, uncached),
              let image = CGImageSourceCreateImageAtIndex(source, 0, uncached) else { return nil }
        guard max(image.width, image.height) > maxPixels else { return image }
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

    /// A logo too close to what is behind it would vanish: the name is written
    /// instead. Read on a small copy, each pixel counting for what it covers.
    private static func isLegible(_ logo: CGImage, over background: Double) -> Bool {
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(logo, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return false }
        var light = 0.0, cover = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3])
            guard alpha > 0 else { continue }
            light += alpha * luminance(
                red: Double(pixels[index]) / alpha, green: Double(pixels[index + 1]) / alpha, blue: Double(pixels[index + 2]) / alpha
            )
            cover += alpha
        }
        return cover > 0 && contrast(light / cover, over: background) >= 2.5
    }

    /// WCAG's relative luminance and contrast, for a light mark on a darker one.
    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    static func contrast(_ light: Double, over dark: Double) -> Double {
        (light + 0.05) / (dark + 0.05)
    }

    // MARK: - Shade, text, bar

    private static func drawShade(_ context: CGContext) {
        // As light as white text over a WHITE picture allows (4.5:1 wherever
        // the block may write, `ShelfPictureTests`), then an even way out: a
        // steeper one draws the outline of a stain on a plain picture.
        let stops = stride(from: CGFloat(0), through: 1, by: 0.05).map { distance -> (CGFloat, CGFloat) in
            let out = max(0, (distance - 0.35) / 0.65)
            return (distance, 0.62 * (1 - out * out * (3 - 2 * out)))
        }
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: stops.map { CGColor(srgbRed: 0, green: 0, blue: 0, alpha: $0.1) } as CFArray,
            locations: stops.map(\.0)
        ) else { return }
        context.saveGState()
        context.translateBy(x: 180, y: 140)
        context.scaleBy(x: 2.15, y: 1)
        context.drawRadialGradient(
            gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 700, options: []
        )
        context.restoreGState()
    }

    private static func attributed(_ text: String, size: CGFloat, bold: Bool, lineBreak: CTLineBreakMode) -> CFAttributedString? {
        guard let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil) else { return nil }
        var alignment = CTTextAlignment.left, mode = lineBreak
        let style = withUnsafePointer(to: &alignment) { alignment in
            withUnsafePointer(to: &mode) { mode in
                CTParagraphStyleCreate([
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignment),
                    CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: mode)
                ], 2)
            }
        }
        return CFAttributedStringCreate(nil, text as CFString, [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            kCTParagraphStyleAttributeName: style
        ] as CFDictionary)
    }

    /// The name, at the largest size it fits whole, cut with an ellipsis when
    /// even the smallest is too large. Returns its height.
    private static func drawTitle(_ title: String, at y: CGFloat, _ context: CGContext) -> CGFloat {
        for (size, lines) in Layout.titleSizes {
            guard let text = attributed(title, size: size, bold: true, lineBreak: .byWordWrapping) else { return 0 }
            let setter = CTTypesetterCreateWithAttributedString(text)
            let length = CFAttributedStringGetLength(text)
            var ranges: [CFRange] = [], start = 0
            while start < length, ranges.count < lines {
                let count = CTTypesetterSuggestLineBreak(setter, start, Layout.titleWidth)
                ranges.append(CFRange(location: start, length: count))
                start += count
            }
            let isWhole = start >= length
            guard isWhole || size == Layout.titleSizes.last?.size else { continue }
            let lineHeight = size * 1.12
            for (index, range) in ranges.enumerated() {
                var line = CTTypesetterCreateLine(setter, range)
                if !isWhole, index == ranges.count - 1,
                   let dots = attributed("…", size: size, bold: true, lineBreak: .byWordWrapping) {
                    let rest = CTTypesetterCreateLine(setter, CFRange(location: range.location, length: length - range.location))
                    line = CTLineCreateTruncatedLine(rest, Layout.titleWidth, .end, CTLineCreateWithAttributedString(dots)) ?? line
                }
                drawText(line, size: size, top: y + CGFloat(index) * lineHeight, context)
            }
            return CGFloat(ranges.count) * lineHeight
        }
        return 0
    }

    private static func drawLine(_ text: String, size: CGFloat, at y: CGFloat, _ context: CGContext) -> CGFloat {
        guard let text = attributed(text, size: size, bold: true, lineBreak: .byTruncatingTail) else { return 0 }
        drawText(CTLineCreateWithAttributedString(text), size: size, top: y, context)
        return size * 1.12
    }

    private static func drawText(_ line: CTLine, size: CGFloat, top: CGFloat, _ context: CGContext) {
        context.saveGState()
        context.setShadow(offset: .zero, blur: 12, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55))
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: Layout.left, y: top + size * 0.9)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func drawBar(_ progress: Double, at y: CGFloat, _ context: CGContext) {
        let track = CGRect(x: Layout.left, y: y, width: Layout.bar.width, height: Layout.bar.height)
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

    /// The mean luminance of an area given in canvas points, one point in eight.
    func luminance(in area: CGRect, scale: CGFloat) -> Double {
        context.flush()
        let pixels = address.assumingMemoryBound(to: UInt8.self)
        var total = 0.0, count = 0.0
        for y in stride(from: area.minY, to: area.maxY, by: 8) {
            for x in stride(from: area.minX, to: area.maxX, by: 8) {
                let pixel = pixels + Int(y * scale) * context.bytesPerRow + Int(x * scale) * 4
                total += ShelfPictureRenderer.luminance(
                    red: Double(pixel[2]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[0]) / 255
                )
                count += 1
            }
        }
        return count > 0 ? total / count : 0
    }

    /// Reads the mapped pixels in place (`makeImage()` would copy them). The
    /// caller keeps the bitmap alive for the whole call.
    func writeJPEG(to output: URL) -> Bool {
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
        let partial = output.appendingPathExtension("partial")
        guard let destination = CGImageDestinationCreateWithURL(partial as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            unlink(partial.path)
            return false
        }
        return rename(partial.path, output.path) == 0
    }
}
