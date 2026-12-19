import AppKit
import CoreText
import FlurryCore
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

    /// The key cluster, the menu-bar form of the logo: four keys, the top-right one lifted. Nil draws a
    /// template image, which macOS colours like the rest of the menu bar. One colour: the tops solid,
    /// the bases at 40% alpha.
    public static func menuBarGlyph(_ color: NSColor?) -> NSImage {
        let height: CGFloat = 16
        let unit = height / 112
        let image = NSImage(size: NSSize(width: 102 * unit, height: height), flipped: true) { _ in
            let ink = color ?? .black
            func fill(_ rect: CGRect, _ colour: NSColor) {
                // The mark's own 120-unit square, trimmed to the keys: x from 9, y from 4.
                let placed = NSRect(x: (rect.minX - 9) * unit, y: (rect.minY - 4) * unit, width: rect.width * unit, height: rect.height * unit)
                colour.setFill()
                NSBezierPath(roundedRect: placed, xRadius: LogoRaster.keyRadius * unit, yRadius: LogoRaster.keyRadius * unit).fill()
            }
            for key in LogoRaster.keys { fill(key.base, ink.withAlphaComponent(0.4)) }
            for key in LogoRaster.keys { fill(key.top, ink) }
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

/// The key cluster: four keycaps in a grid, the top-right one lifted. Drawn in the 120-unit square of
/// the logo (`LogoRaster.keys`), scaled to fit the rect.
public struct FlurryKeys: Shape {
    /// Which keys to draw: the ember one's top or base, or the other three's.
    public enum Part: Sendable { case tops, bases, emberTop, emberBase }
    let part: Part

    public init(_ part: Part) { self.part = part }

    public func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / LogoRaster.markSide
        let left = rect.midX - LogoRaster.markSide * unit / 2
        let top = rect.midY - LogoRaster.markSide * unit / 2
        var path = Path()
        for key in LogoRaster.keys {
            let wanted: CGRect?
            switch part {
            case .tops: wanted = key.isEmber ? nil : key.top
            case .bases: wanted = key.isEmber ? nil : key.base
            case .emberTop: wanted = key.isEmber ? key.top : nil
            case .emberBase: wanted = key.isEmber ? key.base : nil
            }
            guard let wanted else { continue }
            let placed = CGRect(x: left + wanted.minX * unit, y: top + wanted.minY * unit, width: wanted.width * unit, height: wanted.height * unit)
            path.addRoundedRect(in: placed, cornerSize: CGSize(width: LogoRaster.keyRadius * unit, height: LogoRaster.keyRadius * unit))
        }
        return path
    }
}

/// The mark: the key cluster, drawn straight on the ground. `light` is for a light ground (navy keys),
/// `dark` for a dark one (snow keys); the default follows the window.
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
        let onDark = style == .dark || (style == .followsAppearance && scheme == .dark)
        let ink = Color(nsColor: NSColor(hex: onDark ? 0xF4F7FB : 0x0B1220))
        ZStack {
            FlurryKeys(.bases).fill(ink.opacity(0.32))
            FlurryKeys(.tops).fill(ink)
            FlurryKeys(.emberBase).fill(Color(nsColor: NSColor(hex: 0xB93A15)))
            FlurryKeys(.emberTop).fill(Brand.ember)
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
