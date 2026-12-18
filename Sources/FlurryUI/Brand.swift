import AppKit
import CoreText
import SwiftUI

/// Flurry's look: the colours, the display typeface and the mark. Every screen draws from here,
/// so light and dark stay in step. The design these come from is in docs/design.
public enum Brand {
    // MARK: Colours

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }

    /// The window behind everything.
    public static let ground = adaptive(0xF4F7FB, 0x0B1220)
    /// Cards and panels standing on the ground.
    public static let surface = adaptive(0xFFFFFF, 0x131C30)
    public static let sidebar = adaptive(0xE9EEF6, 0x0E1627)
    /// The menu-bar panel: it floats over other windows, so in the dark it is a step lighter than the ground.
    public static let panel = adaptive(0xF4F7FB, 0x131C30)
    /// Hairlines and card edges.
    public static let line = adaptive(0xD5DDEA, 0x24304A)
    /// Chips, selected rows, quiet fills inside a card.
    public static let chip = adaptive(0xE6ECF5, 0x1B2742)
    /// The empty part of a bar.
    public static let track = adaptive(0xE1E8F2, 0x0B1220)
    public static let text = adaptive(0x0B1220, 0xF4F7FB)
    /// Secondary text. Passes 4.5:1 on ground, surface and chip in both appearances.
    public static let muted = adaptive(0x51607A, 0x9FB0CC)
    /// The one accent, as a fill: the fast bar of the mark, the peak of a chart.
    public static let ember = Color(nsColor: NSColor(hex: 0xFF6A3D))
    /// The accent as text, darkened on light grounds so it stays readable.
    public static let emberText = adaptive(0xB93A15, 0xFF8A63)
    public static let emberWash = adaptive(0xFDE7DF, 0x2A1A12)
    /// Bars that are not the peak.
    public static let bar = adaptive(0x0B1220, 0x6F86B3)
    /// Goal met, capturing.
    public static let good = adaptive(0x17794A, 0x3FCB7E)
    /// The filled button: ink on light, snow on dark.
    public static let inverse = adaptive(0x0B1220, 0xF4F7FB)
    public static let onInverse = adaptive(0xF4F7FB, 0x0B1220)

    // MARK: Type

    /// Bricolage Grotesque ExtraBold, shipped in the app's Resources. Registered once, for this
    /// process only. Nil when the file is missing, and the system's heavy face stands in.
    private static let displayName: String? = {
        let file = "BricolageGrotesque-ExtraBold.ttf"
        var places: [URL] = []
        if let resources = Bundle.main.resourceURL { places.append(resources.appendingPathComponent(file)) }
        if let folder = ProcessInfo.processInfo.environment["FLURRY_FONTS"] {
            places.append(URL(fileURLWithPath: folder).appendingPathComponent(file))
        }
        // Running from the repository (`make demo`), the font is where the bundle script takes it from.
        places.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Fonts/\(file)"))
        for url in places where FileManager.default.fileExists(atPath: url.path) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
            if let first = descriptors?.first,
               let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String {
                return name
            }
        }
        return nil
    }()

    /// The face for headlines and big numbers.
    public static func display(_ size: CGFloat) -> Font {
        if let displayName { return .custom(displayName, fixedSize: size) }
        return .system(size: size, weight: .heavy)
    }

    /// The same face for AppKit drawing.
    public static func displayNSFont(_ size: CGFloat) -> NSFont {
        displayName.flatMap { NSFont(name: $0, size: size) } ?? .systemFont(ofSize: size, weight: .heavy)
    }

    /// Four leaning bars, the menu-bar form of the logo. Nil draws a template image, which macOS
    /// colours like the rest of the menu bar.
    public static func menuBarGlyph(_ color: NSColor?) -> NSImage {
        let bars: [(x: CGFloat, height: CGFloat)] = [(1, 6), (4.9, 9), (8.8, 13), (12.7, 8)]
        let image = NSImage(size: NSSize(width: 18, height: 14), flipped: false) { _ in
            (color ?? .black).setFill()
            for bar in bars {
                let path = NSBezierPath(roundedRect: NSRect(x: bar.x, y: 0.5, width: 2.4, height: bar.height), xRadius: 1.2, yRadius: 1.2)
                // Lean forward 16 degrees about the baseline.
                path.transform(using: AffineTransform(m11: 1, m12: 0, m21: tan(16 * .pi / 180), m22: 1, tX: 0, tY: 0))
                path.fill()
            }
            return true
        }
        image.isTemplate = color == nil
        image.accessibilityDescription = "Flurry"
        return image
    }

    /// Figures in rows and tables.
    public static func figures(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// The bars of the mark: keystrokes in a burst, leaning forward. Drawn in a 64-unit square, the
/// same numbers as the logo in docs/design.
public struct FlurryBars: Shape {
    /// x, top and height of each bar before the lean, in the 64-unit square.
    static let bars: [(x: CGFloat, y: CGFloat, height: CGFloat)] = [(21, 30, 16), (31, 22, 24), (41, 12, 34), (51, 26, 20), (61, 18, 28)]
    /// Which bars to draw: all of them, or only the tall one, or all but it.
    public enum Part: Sendable { case all, fast, rest }
    let part: Part

    public init(_ part: Part = .all) { self.part = part }

    public func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 64
        var path = Path()
        for (index, bar) in Self.bars.enumerated() {
            if part == .fast, index != 2 { continue }
            if part == .rest, index == 2 { continue }
            path.addRoundedRect(in: CGRect(x: bar.x, y: bar.y, width: 6, height: bar.height), cornerSize: CGSize(width: 3, height: 3))
        }
        // The lean: 16 degrees, as `skewX(-16)` in the design.
        let lean = CGAffineTransform(a: 1, b: 0, c: -tan(16 * .pi / 180), d: 1, tx: 0, ty: 0)
        let placed = lean.concatenating(CGAffineTransform(scaleX: unit, y: unit))
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        return path.applying(placed)
    }
}

/// The mark: the bars on a keycap. `onDark` puts a light keycap on a dark ground, as in the sidebar
/// of a dark window; the app icon is the dark keycap.
public struct FlurryMark: View {
    public enum Style { case light, dark, followsAppearance }
    let size: CGFloat
    let style: Style
    @Environment(\.colorScheme) private var scheme

    public init(size: CGFloat, style: Style = .followsAppearance) {
        self.size = size
        self.style = style
    }

    public var body: some View {
        // A keycap that stands out from the window: dark on light, light on dark.
        let darkCap = style == .dark || (style == .followsAppearance && scheme == .light)
        let cap = Color(nsColor: NSColor(hex: darkCap ? 0x0B1220 : 0xF4F7FB))
        let ink = Color(nsColor: NSColor(hex: darkCap ? 0xF4F7FB : 0x0B1220))
        ZStack {
            RoundedRectangle(cornerRadius: size * 15 / 64, style: .continuous).fill(cap)
            FlurryBars(.rest).fill(ink)
            FlurryBars(.fast).fill(Brand.ember)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Flurry")
    }
}

/// The mark with the name beside it.
public struct FlurryLockup: View {
    let height: CGFloat
    public init(height: CGFloat = 26) { self.height = height }

    public var body: some View {
        HStack(spacing: height * 0.32) {
            FlurryMark(size: height)
            Text("flurry").font(Brand.display(height * 0.78)).kerning(-height * 0.02).foregroundStyle(Brand.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flurry")
    }
}

/// The filled button of the brand: one per screen, for the thing to do next.
public struct InverseButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(Brand.onInverse)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Brand.inverse.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// The outlined button beside it.
public struct QuietButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .foregroundStyle(Brand.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Brand.chip.opacity(configuration.isPressed ? 1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.line))
            .contentShape(Rectangle())
    }
}
