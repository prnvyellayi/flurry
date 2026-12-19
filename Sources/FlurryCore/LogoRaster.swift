import CoreGraphics
import Foundation
import ImageIO

/// The Flurry mark as pixels: four keycaps in a 2×2 grid, the top-right one in ember and lifted
/// mid-press. The same numbers as `FlurryKeys` in the UI and the logo on the website, drawn
/// without AppKit so the command-line tool can use it.
public enum LogoRaster {
    public enum Style {
        /// The mark at about 62% of a navy rounded-square tile: the app icon.
        case night
        /// The mark larger on the same navy tile, so it reads on light and dark terminals alike:
        /// the picture the terminal banner draws.
        case ember

        /// How much of the tile the mark fills.
        var markShare: CGFloat { self == .night ? 0.62 : 0.8 }
    }

    public static let night: (r: UInt8, g: UInt8, b: UInt8) = (0x0B, 0x12, 0x20)
    public static let snow: (r: UInt8, g: UInt8, b: UInt8) = (0xF4, 0xF7, 0xFB)
    public static let emberColor: (r: UInt8, g: UInt8, b: UInt8) = (0xFF, 0x6A, 0x3D)
    public static let emberBase: (r: UInt8, g: UInt8, b: UInt8) = (0xB9, 0x3A, 0x15)
    /// Snow at 32% over the night tile: what the base of an ordinary key looks like.
    public static let snowBase: (r: UInt8, g: UInt8, b: UInt8) = (
        UInt8((Int(snow.r) * 32 + Int(night.r) * 68) / 100), UInt8((Int(snow.g) * 32 + Int(night.g) * 68) / 100),
        UInt8((Int(snow.b) * 32 + Int(night.b) * 68) / 100))
    /// Every colour a rendering of the mark on its tile uses, for a palette-based format such as Sixel.
    public static let palette = [night, snow, snowBase, emberColor, emberBase]

    /// One keycap in the 120-unit square: the base rectangle, the top rectangle, and whether it is the lifted ember key.
    public struct Key: Sendable {
        public let base: CGRect
        public let top: CGRect
        public let isEmber: Bool
    }

    /// Corner radius of every key, and the size of the square the mark is drawn in.
    public static let keyRadius: CGFloat = 11
    public static let markSide: CGFloat = 120

    /// Top-left, bottom-left, bottom-right, and the ember key last: bases are drawn first, then tops.
    public static let keys: [Key] = [
        Key(base: CGRect(x: 9, y: 20, width: 48, height: 44), top: CGRect(x: 9, y: 12, width: 48, height: 44), isEmber: false),
        Key(base: CGRect(x: 9, y: 72, width: 48, height: 44), top: CGRect(x: 9, y: 64, width: 48, height: 44), isEmber: false),
        Key(base: CGRect(x: 63, y: 72, width: 48, height: 44), top: CGRect(x: 63, y: 64, width: 48, height: 44), isEmber: false),
        Key(base: CGRect(x: 63, y: 20, width: 48, height: 44), top: CGRect(x: 63, y: 4, width: 48, height: 44), isEmber: true),
    ]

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

    private static func color(_ c: (r: UInt8, g: UInt8, b: UInt8), alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: alpha)
    }

    private static func draw(size: Int, style: Style, inset: CGFloat) -> CGContext? {
        guard size > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // The tile, with the same corner as before: 15 in 64.
        let side = CGFloat(size) * (1 - 2 * inset)
        let origin = CGFloat(size) * inset
        let tile = CGRect(x: origin, y: origin, width: side, height: side)
        context.addPath(CGPath(roundedRect: tile, cornerWidth: side * 15 / 64, cornerHeight: side * 15 / 64, transform: nil))
        context.setFillColor(color(night))
        context.fillPath()

        // Top-left origin, the mark centred on the tile.
        let unit = side * style.markShare / markSide
        context.translateBy(x: origin + (side - markSide * unit) / 2, y: CGFloat(size) - origin - (side - markSide * unit) / 2)
        context.scaleBy(x: unit, y: -unit)
        func fill(_ rect: CGRect, _ c: CGColor) {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: keyRadius, cornerHeight: keyRadius, transform: nil))
            context.setFillColor(c)
            context.fillPath()
        }
        for key in keys { fill(key.base, key.isEmber ? color(emberBase) : color(snow, alpha: 0.32)) }
        for key in keys { fill(key.top, key.isEmber ? color(emberColor) : color(snow)) }
        return context
    }
}
