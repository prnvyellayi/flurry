import FlurryCore
import Foundation

/// The welcome screen: the key cluster in characters, with the words beside it.
public enum Welcome {
    /// 18 rows by 37 columns. In the first nine rows everything from column 22 on is the ember key.
    public static let art: [String] = [
        "                      .:----------:.",
        "     ............    =##############=",
        "   -%############%-  ################",
        "   ################  ################",
        "   ################  ################",
        "   ################  ################",
        "   ################  -%############%-",
        "   =##############=  ==------------==",
        "   ----------------  -==============-",
        "    .:----------:.    .:----------:.",
        "   =##############=  =##############=",
        "   ################  ################",
        "   ################  ################",
        "   ################  ################",
        "   ################  ################",
        "   -%############%-  -%############%-",
        "   :=------------=:  :=------------=:",
        "    ..::::::::::..    ..::::::::::..",
    ]

    public static let artWidth = 37
    /// The terminal width from which the art goes beside the words.
    public static let wideColumns = 90

    /// The art as coloured lines: `#` and `%` at full brightness, every other character dim, the
    /// ember key in ember and its darker orange.
    public static func artLines(_ style: Style) -> [String] {
        art.enumerated().map { rowIndex, row in
            var out = ""
            var run = ""
            var runKind = ""
            func flush() {
                guard !run.isEmpty else { return }
                switch runKind {
                case "emberBright": out += style.ember(run)
                case "emberDim": out += style.emberDark(run)
                case "bright": out += run
                case "dim": out += style.dim(run)
                default: out += run
                }
                run = ""
            }
            let characters = Array(row) + Array(repeating: Character(" "), count: max(0, artWidth - row.count))
            for (index, character) in characters.enumerated() {
                let kind: String
                if character == " " {
                    kind = "space"
                } else {
                    let bright = character == "#" || character == "%"
                    let isEmber = rowIndex < 9 && index + 1 >= 22
                    kind = isEmber ? (bright ? "emberBright" : "emberDim") : (bright ? "bright" : "dim")
                }
                if kind != runKind { flush(); runKind = kind }
                run.append(character)
            }
            flush()
            // Trailing spaces are not worth sending.
            while out.hasSuffix(" ") { out.removeLast() }
            return out
        }
    }

    /// What the welcome screen lists under "Get started".
    public struct Block: Sendable {
        public var version: String?
        /// Whether Flurry is already set up: `flurry today` leads, and setup is last.
        public var setUp: Bool
        public init(version: String?, setUp: Bool) {
            self.version = version
            self.setUp = setUp
        }
    }

    /// The words: the name and tagline, and with a `block` also the version and the commands to start with.
    public static func text(_ style: Style, block: Block?) -> [String] {
        var lines = [style.bold(style.ember("Flurry")), "Typing stats from real work"]
        guard let block else { return lines }
        lines.append("")
        if let version = block.version { lines.append(style.dim("v\(version)")) }
        lines.append("")
        lines.append(style.faint(String(repeating: "─", count: 32)))
        lines.append("")
        lines.append("Get started")
        lines.append("")
        let commands: [(String, String)] = block.setUp
            ? [("flurry today", "today at a glance"), ("flurry board", "your rank"), ("flurry open", "the dashboard"),
               ("flurry setup", "set up, or repair")]
            : [("flurry setup", "set up this Mac"), ("flurry today", "today at a glance"), ("flurry board", "your rank"),
               ("flurry open", "the dashboard")]
        // The line to run next is the one with the arrow: setup until it is done, then today.
        for (index, entry) in commands.enumerated() {
            let line = Style.pad(entry.0, 17) + entry.1
            lines.append(index == 0 ? style.ember("› " + line) : "  " + line)
        }
        lines.append("")
        lines.append("  " + style.dim("view all commands  ") + "flurry help")
        lines.append("  " + style.dim("guide  ") + style.link("/guide"))
        return lines
    }

    /// The whole screen. Wide: the art on the left and the words beside it, centred against it.
    /// Narrow: the one-line mark, then the words.
    public static func screen(_ style: Style, block: Block?) -> [String] {
        let words = text(style, block: block)
        guard style.columns >= wideColumns else {
            return ["", Style.margin + style.textMark, ""] + words.map { $0.isEmpty ? "" : Style.margin + $0 } + [""]
        }
        let art = artLines(style)
        let rows = max(art.count, words.count)
        let artTop = (rows - art.count) / 2
        let wordsTop = (rows - words.count) / 2
        var lines = [""]
        for row in 0..<rows {
            let left = row >= artTop && row - artTop < art.count ? art[row - artTop] : ""
            let right = row >= wordsTop && row - wordsTop < words.count ? words[row - wordsTop] : ""
            // The art's own columns are padded, so the words line up whatever the row's last character is.
            let gap = max(0, artWidth - Style.visibleWidth(left)) + 4
            lines.append(Style.margin + left + (right.isEmpty ? "" : String(repeating: " ", count: gap) + right))
        }
        lines.append("")
        return lines
    }
}
