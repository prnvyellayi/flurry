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

    // The website's tokens, dark and light: warm near-black and paper, one ember accent.
    /// The window behind everything.
    public static let ground = adaptive(0xECE8E1, 0x0E0D0C)
    /// Cards and panels standing on the ground.
    public static let surface = adaptive(0xF7F4EF, 0x141311)
    public static let sidebar = adaptive(0xE6E1D9, 0x121110)
    /// The menu-bar panel: it floats over other windows, so in the dark it is a step lighter than the ground.
    public static let panel = adaptive(0xF7F4EF, 0x141311)
    /// Hairlines and card edges.
    public static let line = adaptive(0xD6D1C8, 0x2A2826)
    /// Chips, selected rows, quiet fills inside a card.
    public static let chip = adaptive(0xE6E1D9, 0x1E1C1A)
    /// The empty part of a bar.
    public static let track = adaptive(0xDDD7CE, 0x23211F)
    public static let text = adaptive(0x141311, 0xECE8E1)
    /// Secondary text. Passes 4.5:1 on ground, surface and chip in both appearances.
    public static let muted = adaptive(0x625D55, 0xA39E94)
    /// The one accent, as a fill: the lifted key of the mark, the peak of a chart, the thing to press.
    public static let ember = Color(nsColor: NSColor(hex: 0xFF6A3D))
    /// The accent as text, darkened on light grounds so it stays readable.
    public static let emberText = adaptive(0xB93A15, 0xFF6A3D)
    public static let emberWash = adaptive(0xF3DDD3, 0x2A1A12)
    /// What stands on the ember fill.
    public static let onEmber = Color(nsColor: NSColor(hex: 0x0E0D0C))
    /// Bars that are not the peak.
    public static let bar = adaptive(0x3D3A35, 0x57534D)
    /// Goal met, capturing.
    public static let good = adaptive(0x2F6B45, 0x7FB98A)
    /// The selected segment and the quiet filled button: ink on paper, paper on ink.
    public static let inverse = adaptive(0x141311, 0xECE8E1)
    public static let onInverse = adaptive(0xF7F4EF, 0x0E0D0C)

    // MARK: Type

    /// The website's three faces, shipped in the app's Resources and registered once, for this
    /// process only: Hanken Grotesk for words and numbers, Fragment Mono for labels and figures in
    /// rows, Bricolage Grotesque ExtraBold for the name "flurry" alone. A face whose file is
    /// missing falls back to the system's.
    private static let faces: Set<String> = {
        var places: [URL] = []
        if let resources = Bundle.main.resourceURL { places.append(resources) }
        if let folder = ProcessInfo.processInfo.environment["FLURRY_FONTS"] { places.append(URL(fileURLWithPath: folder)) }
        // Running from the repository (`make demo`), the fonts are where the bundle script takes them from.
        places.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Fonts"))
        var found: Set<String> = []
        for file in ["HankenGrotesk.ttf", "HankenGrotesk-Italic.ttf", "FragmentMono-Regular.ttf", "BricolageGrotesque-ExtraBold.ttf"] {
            for folder in places {
                let url = folder.appendingPathComponent(file)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
                for descriptor in CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? [] {
                    if let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String { found.insert(name) }
                }
                break
            }
        }
        return found
    }()

    private static func face(_ name: String) -> String? { faces.contains(name) ? name : nil }

    /// Hanken Grotesk at a weight the website uses: light for headlines and big numbers, regular
    /// for reading, medium and semibold for emphasis.
    public static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .ultraLight, .thin, .light: name = "HankenGrotesk-Regular_Light"
        case .medium: name = "HankenGrotesk-Regular_Medium"
        case .semibold, .bold, .heavy, .black: name = "HankenGrotesk-Regular_SemiBold"
        default: name = "HankenGrotesk-Regular"
        }
        if let found = face(name) { return .custom(found, fixedSize: size) }
        return .system(size: size, weight: weight)
    }

    /// The face for headlines and big numbers: light, as on the website.
    public static func display(_ size: CGFloat) -> Font { sans(size, weight: .light) }

    /// The name "flurry" beside the mark, in the logo's own heavy face.
    public static func wordmark(_ size: CGFloat) -> Font {
        if let found = face("BricolageGrotesque-ExtraBold") ?? faces.first(where: { $0.hasPrefix("BricolageGrotesque") }) {
            return .custom(found, fixedSize: size)
        }
        return .system(size: size, weight: .heavy)
    }

    /// The same face for AppKit drawing.
    public static func displayNSFont(_ size: CGFloat) -> NSFont {
        face("HankenGrotesk-Regular_Light").flatMap { NSFont(name: $0, size: size) } ?? .systemFont(ofSize: size, weight: .light)
    }

    // The text styles of the screens, in the website's face. They stand where the system's styles
    // of the same names stood, a point larger: Hanken Grotesk runs small beside San Francisco.
    public static let largeTitle = sans(28, weight: .light)
    public static let title = sans(23, weight: .light)
    public static let title2 = sans(18)
    public static let title3 = sans(16)
    public static let headline = sans(15, weight: .medium)
    public static let subheadline = sans(12)
    public static let body = sans(14)
    public static let callout = sans(13)
    public static let footnote = sans(11)
    public static let caption = sans(11.5)
    public static let caption2 = sans(11)
    /// Small labels over a figure and at the head of a section: mono, as the website's "// …" lines.
    public static let label = figures(11)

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

    /// Figures in rows and tables, and the small labels: Fragment Mono. It has one weight, so a
    /// heavier one asked for is drawn in Hanken Grotesk's, which keeps figures the same width.
    public static func figures(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if weight == .regular || weight == .light, let found = face("FragmentMono-Regular") { return .custom(found, fixedSize: size) }
        if let found = face("FragmentMono-Regular") { return .custom(found, fixedSize: size).weight(weight) }
        return .system(size: size, weight: weight, design: .monospaced)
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
        let ink = Color(nsColor: NSColor(hex: onDark ? 0xECE8E1 : 0x141311))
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
            Text("flurry").font(Brand.wordmark(height * 0.78)).kerning(-height * 0.02).foregroundStyle(Brand.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flurry")
    }
}

/// The maker's line, at the foot of the dashboard's sidebar and of the menu-bar panel, as on the website.
public struct MadeBy: View {
    public init() {}
    public var body: some View {
        // The bolt is a drawn one, in the brand's one accent colour.
        HStack(spacing: 4) {
            Text("Made typing")
            Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundStyle(Brand.ember)
            Text("by prnvyellayi")
        }
        .font(Brand.figures(10)).foregroundStyle(Brand.muted)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel("Made typing by prnvyellayi")
    }
}

/// The filled button of the brand: one per screen, for the thing to do next. An ember pill, as on the website.
public struct InverseButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Brand.sans(13, weight: .medium))
            .foregroundStyle(enabled ? Brand.onEmber : Brand.muted)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(enabled ? Brand.ember.opacity(configuration.isPressed ? 0.8 : 1) : Brand.chip, in: Capsule(style: .circular))
            .contentShape(Rectangle())
    }
}

/// The outlined button beside it.
public struct QuietButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Brand.sans(13))
            .foregroundStyle(Brand.text)
            .padding(.horizontal, 14)
            .frame(height: 34)
            // A pill with circular ends. The continuous corner style, which is the default, cannot
            // turn that tightly and draws a second arc at each end.
            .background(configuration.isPressed ? Brand.chip : Color.clear, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(Brand.line, lineWidth: 1))
            .contentShape(Rectangle())
    }
}
