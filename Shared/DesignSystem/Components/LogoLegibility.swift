import CoreGraphics
import Foundation

/// Whether a title logo reads on what is behind it, or its title must be
/// written instead. Shared by SOURCE with the Top Shelf extension, which links
/// neither the app nor CinemaxKit: Core Graphics only.
enum LogoLegibility {
    /// WCAG contrast a mark needs with its ground.
    static let minimumContrast = 2.5

    /// The luminances of what a logo draws, its transparent canvas left out.
    struct Mark: Equatable, Sendable {
        let mean: Double
        /// A fifth of the mark is at least this dark, a fifth at least this
        /// light: the outline of a two-tone logo, which its mean hides.
        let dark: Double
        let light: Double
    }

    /// Read on a small copy, each pixel counting for what it covers. `nil` when
    /// nothing is drawn.
    static func measure(_ logo: CGImage) -> Mark? {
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
        guard drawn else { return nil }
        var samples: [(luminance: Double, cover: Double)] = []
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3])
            guard alpha > 0 else { continue }
            samples.append((luminance(
                red: Double(pixels[index]) / alpha, green: Double(pixels[index + 1]) / alpha, blue: Double(pixels[index + 2]) / alpha
            ), alpha))
        }
        let cover = samples.reduce(0) { $0 + $1.cover }
        guard cover > 0 else { return nil }
        samples.sort { $0.luminance < $1.luminance }
        func quantile(_ share: Double) -> Double {
            var below = 0.0
            for sample in samples {
                below += sample.cover
                if below >= share * cover { return sample.luminance }
            }
            return samples[samples.count - 1].luminance
        }
        return Mark(
            mean: samples.reduce(0) { $0 + $1.luminance * $1.cover } / cover, dark: quantile(0.2), light: quantile(0.8)
        )
    }

    /// Whether `mark` stays on a ground of luminance `ground`. Two-tone, it
    /// stays by either tone. And it stays when the title, written in `text`,
    /// would read no better: a white logo on a white picture.
    static func keeps(_ mark: Mark, over ground: Double, text: Double) -> Bool {
        let own = [mark.mean, mark.dark, mark.light].map { contrast($0, ground) }.max() ?? 0
        return own >= minimumContrast || own >= contrast(text, ground)
    }

    /// WCAG's relative luminance, from sRGB in 0...1.
    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
