import CoreImage
import SwiftUI

/// A QR code drawn module by module: black on white, a whole number of pixels
/// per module, the standard's 4-module quiet zone included. Core Image gives
/// the modules only — its own margin and scaling are not to be relied on.
enum QRCodeImage {
    static let quietZone = 4

    /// The code's modules, row by row (`true` = dark). Correction level M: it
    /// costs nothing here — the setup link takes 33 modules a side at L too.
    static func modules(_ payload: String) -> [[Bool]]? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let width = Int(output.extent.width), height = Int(output.extent.height)
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        CIContext(options: [.useSoftwareRenderer: true]).render(
            output, toBitmap: &pixels, rowBytes: width * 4, bounds: output.extent,
            format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let dark = (0..<height).map { y in (0..<width).map { x in pixels[(y * width + x) * 4] < 128 } }
        // Cut to the code: its three corner patterns touch all four edges.
        guard let top = dark.firstIndex(where: { $0.contains(true) }),
              let bottom = dark.lastIndex(where: { $0.contains(true) }),
              let left = dark.compactMap({ $0.firstIndex(of: true) }).min(),
              let right = dark.compactMap({ $0.lastIndex(of: true) }).max(),
              bottom - top == right - left else { return nil }
        return dark[top...bottom].map { Array($0[left...right]) }
    }

    /// One gray pixel square per module, quiet zone included.
    static func make(_ payload: String, pixelsPerModule scale: Int) -> CGImage? {
        guard scale > 0, let modules = modules(payload) else { return nil }
        let side = (modules.count + 2 * quietZone) * scale
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(gray: 0, alpha: 1)
        for (row, line) in modules.enumerated() {
            for (column, isDark) in line.enumerated() where isDark {
                // Core Graphics counts rows from the bottom.
                context.fill(CGRect(x: (column + quietZone) * scale,
                                    y: side - (row + quietZone + 1) * scale, width: scale, height: scale))
            }
        }
        return context.makeImage()
    }
}

#if os(tvOS)
/// « Configurer depuis l'iPhone », beside step 1 of the setup assistant: the
/// code (`DeepLinkRoute.liveTvSetupURL`: the server's public id, nothing else)
/// and one line. An option, never a step: nothing here takes the focus, and
/// the address field keeps it. Black on white in both themes — a phone reads
/// that, not the app's colours.
struct LiveTvSetupQRPanel: View {
    @Environment(LocalizationManager.self) private var loc

    /// 12 pt a module: about 7.5 mm on a 55-inch screen.
    static let modulePoints = 12

    private let image: CGImage?
    private var side: CGFloat { CGFloat(image?.width ?? 0) / CGFloat(Self.pixelsPerPoint) }
    private static let pixelsPerPoint = 2

    /// The last code drawn: the form's body — hence this init — runs at every
    /// key typed.
    private static var drawn: (url: URL, image: CGImage)?

    init(url: URL) {
        if Self.drawn?.url != url {
            Self.drawn = QRCodeImage.make(url.absoluteString, pixelsPerModule: Self.modulePoints * Self.pixelsPerPoint)
                .map { (url, $0) }
        }
        image = Self.drawn?.image
    }

    var body: some View {
        if let image {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                Image(decorative: image, scale: CGFloat(Self.pixelsPerPoint))
                    .interpolation(.none)
                    .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
                Text(loc.localized("admin.liveTv.setup.qr.title"))
                    .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                LiveTvTVText.hint(loc.localized("admin.liveTv.setup.qr.body"))
            }
            .frame(width: side, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loc.localized("admin.liveTv.setup.qr.label"))
            .accessibilityValue(loc.localized("admin.liveTv.setup.qr.body"))
        }
    }
}
#endif
