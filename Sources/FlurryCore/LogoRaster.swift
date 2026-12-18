import CoreGraphics
import Foundation
import ImageIO

/// The Flurry mark as pixels: five leaning bars on a keycap. The same numbers as `FlurryBars` in
/// the UI and the logo in docs/design, drawn without AppKit so the command-line tool can use it.
public enum LogoRaster {
    public enum Style {
        /// Night keycap, snow bars, the fast bar in ember: the app icon.
        case night
        /// Ember keycap, night bars: reads on light and on dark terminals alike.
        case ember
    }

    public static let night: (r: UInt8, g: UInt8, b: UInt8) = (0x0B, 0x12, 0x20)
    public static let snow: (r: UInt8, g: UInt8, b: UInt8) = (0xF4, 0xF7, 0xFB)
    public static let emberColor: (r: UInt8, g: UInt8, b: UInt8) = (0xFF, 0x6A, 0x3D)

    /// x, top and height of each bar before the lean, in a 64-unit square. The third is the fast one.
    public static let bars: [(x: CGFloat, y: CGFloat, height: CGFloat)] = [(21, 30, 16), (31, 22, 24), (41, 12, 34), (51, 26, 20), (61, 18, 28)]

    /// `size` by `size` pixels of RGBA, rows top to bottom, alpha not premultiplied.
    /// `inset` leaves that share of the square empty on every side, as macOS app icons do.
    public static func rgba(size: Int, style: Style, inset: CGFloat = 0) -> [UInt8] {
        guard let context = draw(size: size, style: style, inset: inset), let data = context.data else { return [] }
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let source = data.bindMemory(to: UInt8.self, capacity: pixels.count)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = source[index + 3]
            pixels[index + 3] = alpha
            guard alpha > 0 else { continue }
            // The context holds premultiplied colour; callers get straight colour.
            for channel in 0..<3 {
                pixels[index + channel] = UInt8(min(255, Int(source[index + channel]) * 255 / Int(alpha)))
            }
        }
        return pixels
    }

    /// The mark as a PNG file's bytes.
    public static func png(size: Int, style: Style, inset: CGFloat = 0) -> Data? {
        guard let image = draw(size: size, style: style, inset: inset)?.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func color(_ c: (r: UInt8, g: UInt8, b: UInt8)) -> CGColor {
        CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    private static func draw(size: Int, style: Style, inset: CGFloat) -> CGContext? {
        guard size > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Top-left origin, 64 units across the keycap.
        let side = CGFloat(size) * (1 - 2 * inset)
        context.translateBy(x: CGFloat(size) * inset, y: CGFloat(size) * (1 - inset))
        context.scaleBy(x: side / 64, y: -side / 64)

        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 64, height: 64), cornerWidth: 15, cornerHeight: 15, transform: nil))
        context.setFillColor(color(style == .night ? night : emberColor))
        context.fillPath()

        // The lean: 16 degrees, as `skewX(-16)` in the design.
        context.concatenate(CGAffineTransform(a: 1, b: 0, c: -tan(16 * CGFloat.pi / 180), d: 1, tx: 0, ty: 0))
        for (index, bar) in bars.enumerated() {
            let fast = index == 2
            switch style {
            case .night: context.setFillColor(color(fast ? emberColor : snow))
            case .ember: context.setFillColor(color(night))
            }
            context.addPath(CGPath(roundedRect: CGRect(x: bar.x, y: bar.y, width: 6, height: bar.height), cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.fillPath()
        }
        return context
    }
}
