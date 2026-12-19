import FlurryCore
import Foundation

/// How the command-line tool dresses its output: colour on or off, 24-bit colour or the nearest of
/// 256, and how wide the terminal is. A plain value, so the screens that use it are pure functions
/// that tests can run with any style.
public struct Style: Sendable, Equatable {
    public var styled: Bool
    public var trueColor: Bool
    public var columns: Int

    public init(styled: Bool, trueColor: Bool = true, columns: Int = 80) {
        self.styled = styled
        self.trueColor = trueColor
        self.columns = columns
    }

    /// No colour, no marks: what a pipe or a script gets.
    public static let plain = Style(styled: false)

    // MARK: Colour

    public func wrap(_ code: String, _ text: String) -> String {
        styled && !text.isEmpty ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }

    /// 24-bit colour where the terminal has it, the nearest of the 256-colour cube elsewhere.
    public func rgb(_ hex: UInt32, _ text: String) -> String {
        let r = Int((hex >> 16) & 0xFF), g = Int((hex >> 8) & 0xFF), b = Int(hex & 0xFF)
        if trueColor { return wrap("38;2;\(r);\(g);\(b)", text) }
        func level(_ value: Int) -> Int { Int((Double(value) / 255 * 5).rounded()) }
        return wrap("38;5;\(16 + 36 * level(r) + 6 * level(g) + level(b))", text)
    }

    public func bold(_ text: String) -> String { wrap("1", text) }
    public func dim(_ text: String) -> String { wrap("2", text) }
    public func underline(_ text: String) -> String { wrap("4", text) }
    /// The brand's orange, the one accent.
    public func ember(_ text: String) -> String { rgb(Self.emberHex, text) }
    /// The darker orange of the ember key's base.
    public func emberDark(_ text: String) -> String { rgb(Self.emberDarkHex, text) }
    public func good(_ text: String) -> String { wrap("32", text) }
    public func bad(_ text: String) -> String { wrap("31", text) }
    public func caution(_ text: String) -> String { wrap("33", text) }
    /// Fainter than dim: a rule between two blocks.
    public func faint(_ text: String) -> String { wrap("38;5;238", text) }

    public static let emberHex: UInt32 = 0xFF6A3D
    public static let emberDarkHex: UInt32 = 0xB93A15

    /// The colour of a mode in the dashboard, and so in the terminal. Custom modes are ember.
    public static func modeHex(_ id: String) -> UInt32 {
        switch id {
        case "coding": return 0xB44BD8
        case "prose": return 0x3B82F6
        case "chat": return 0xE8863A
        case "prompting": return 0x6D5BE8
        case "browser": return 0x1FA6B8
        case "terminal": return 0x3FA75B
        default: return emberHex
        }
    }

    // MARK: Layout

    public static let margin = "  "

    /// The number of characters a person sees: colour codes take no room.
    public static func visibleWidth(_ text: String) -> Int {
        var count = 0
        var inCode = false
        for scalar in text.unicodeScalars {
            if inCode {
                if scalar == "m" { inCode = false }
            } else if scalar == "\u{1B}" {
                inCode = true
            } else {
                count += 1
            }
        }
        return count
    }

    /// Pads to a width counted in visible characters, so coloured cells line up.
    public static func pad(_ text: String, _ width: Int, right: Bool = false) -> String {
        let spaces = String(repeating: " ", count: max(0, width - visibleWidth(text)))
        return right ? spaces + text : text + spaces
    }

    /// A share as a bar of block characters, `width` cells wide: the filled part in `hex`, the rest a faint track.
    /// Empty when output is plain.
    public func bar(_ fraction: Double, width: Int, hex: UInt32 = Style.emberHex) -> String {
        guard styled, width > 0 else { return "" }
        let clamped = min(1, max(0, fraction.isNaN ? 0 : fraction))
        let eighths = Int((clamped * Double(width * 8)).rounded())
        let full = eighths / 8
        let part = eighths % 8
        let partial = ["", "\u{258F}", "\u{258E}", "\u{258D}", "\u{258C}", "\u{258B}", "\u{258A}", "\u{2589}"][part]
        let filled = String(repeating: "\u{2588}", count: full) + partial
        let rest = width - full - (part > 0 ? 1 : 0)
        return rgb(hex, filled) + dim(String(repeating: "\u{2591}", count: max(0, rest)))
    }

    // MARK: Links

    /// A page of the site: its address without the scheme, in ember and underlined, on a terminal; the
    /// full address when plain.
    public func link(_ path: String, base: String = Boards.publicAddress) -> String {
        let full = base + path
        guard styled else { return full }
        let bare = full.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        return wrap(trueColor ? "38;2;255;106;61;4" : "38;5;209;4", bare)
    }

    /// The one-line mark: a snow square and an ember one. A small accent, not a faithful logo.
    public var textMark: String { styled ? "■" + ember("■") : "" }
}
