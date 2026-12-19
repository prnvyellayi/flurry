import Darwin
import FlurryCLI
import FlurryCore
import Foundation

/// How the command-line tool dresses what it prints: colour, a few marks, and the logo. All of it
/// switches itself off when the output is not a terminal, so pipes and scripts get plain text.
enum Term {
    private static let environment = ProcessInfo.processInfo.environment
    static let isTerminal = isatty(1) != 0
    /// Colour and marks are on for a terminal, unless NO_COLOR is set or the terminal is a dumb one.
    static let styled = isTerminal && environment["NO_COLOR"] == nil && environment["TERM"] != "dumb"
    static let trueColor = ["truecolor", "24bit"].contains(environment["COLORTERM"] ?? "")

    /// The same facts as a value the screens in FlurryCLI take.
    static let style = Style(styled: styled, trueColor: trueColor, columns: 0)
    /// The style with the terminal's real width, which is only known after `columns` is read.
    static var screenStyle: Style { Style(styled: styled, trueColor: trueColor, columns: columns) }

    static func bold(_ text: String) -> String { style.bold(text) }
    static func dim(_ text: String) -> String { style.dim(text) }
    static func underline(_ text: String) -> String { style.underline(text) }
    /// The brand's orange: exact where the terminal has 24-bit colour, the nearest of 256 elsewhere.
    static func ember(_ text: String) -> String { style.ember(text) }
    static func good(_ text: String) -> String { style.good(text) }
    static func bad(_ text: String) -> String { style.bad(text) }
    static func caution(_ text: String) -> String { style.caution(text) }
    /// A page of the site: bare and underlined in ember on a terminal, the full address when plain.
    static func link(_ path: String, base: String = Boards.publicAddress) -> String { style.link(path, base: base) }

    /// A line that says a step worked.
    static func ok(_ text: String) -> String { styled ? fit("  \(good("✓")) \(text)", hanging: 2) : text }
    /// A line that says something did not happen. The words carry it; the mark only helps the eye.
    static func failed(_ text: String) -> String { styled ? fit("  \(bad("✗")) \(text)", hanging: 2) : text }
    /// A line that says what is happening or what to do next.
    static func step(_ text: String) -> String { styled ? fit("  \(ember("›")) \(text)", hanging: 2) : text }
    /// A title over a block of output.
    static func heading(_ text: String) -> String { styled ? bold(text) : text }
    /// A label and its value, the labels in one column.
    static func row(_ label: String, _ value: String, width: Int = 14) -> String {
        let padded = label.padding(toLength: max(width, label.count + 1), withPad: " ", startingAt: 0)
        return "  " + dim(padded) + value
    }

    // MARK: Layout

    /// Colour for what goes to standard error, which can be a terminal when standard output is not.
    static let stderrStyled = isatty(2) != 0 && environment["NO_COLOR"] == nil && environment["TERM"] != "dumb"

    /// How many columns a line may use: what the terminal reports, or 80 when it does not say.
    static let columns: Int = {
        for descriptor: Int32 in [1, 2, 0] {
            var size = winsize()
            if ioctl(descriptor, TIOCGWINSZ, &size) == 0, size.ws_col > 0 { return max(40, Int(size.ws_col)) }
        }
        return 80
    }()

    /// Whether there is room for bars beside a table. On a narrow terminal the figures come first.
    static var roomForBars: Bool { columns >= 76 }

    /// Wider than this and a line stops being easy to read, so rules and bars stop growing here.
    static var contentWidth: Int { min(columns, 100) }

    /// The number of characters a person sees: colour codes take no room.
    static func visibleWidth(_ text: String) -> Int {
        var count = 0
        var inCode = false
        for character in text.unicodeScalars {
            if inCode {
                if character == "m" { inCode = false }
            } else if character == "\u{1B}" {
                inCode = true
            } else {
                count += 1
            }
        }
        return count
    }

    /// Pads to a width counted in visible characters, so coloured cells line up.
    static func pad(_ text: String, _ width: Int, right: Bool = false) -> String {
        let gap = max(0, width - visibleWidth(text))
        let spaces = String(repeating: " ", count: gap)
        return right ? spaces + text : text + spaces
    }

    /// A share of something as a bar of block characters: the filled part in orange, the rest as a
    /// faint track. Eighths give it a smooth end. Empty when output is plain.
    static func bar(_ fraction: Double, width: Int = 10) -> String {
        guard styled, width > 0, roomForBars else { return "" }
        let eighths = Int((min(1, max(0, fraction.isNaN ? 0 : fraction)) * Double(width * 8)).rounded())
        let full = eighths / 8
        let part = eighths % 8
        let partial = ["", "\u{258F}", "\u{258E}", "\u{258D}", "\u{258C}", "\u{258B}", "\u{258A}", "\u{2589}"][part]
        let filled = String(repeating: "\u{2588}", count: full) + partial
        let rest = width - full - (part > 0 ? 1 : 0)
        return ember(filled) + dim(String(repeating: "\u{2591}", count: max(0, rest)))
    }

    /// A title with its detail beside it, such as `Today  2026-12-18`.
    static func title(_ text: String, _ detail: String = "") -> String {
        guard styled else { return detail.isEmpty ? text : "\(text) · \(detail)" }
        return "  " + (detail.isEmpty ? bold(text) : "\(bold(text))  \(dim(detail))")
    }

    /// A smaller title inside a block, set off by a blank line above it.
    static func section(_ text: String, _ detail: String = "") -> String {
        guard styled else { return text }
        if detail.isEmpty { return "\n  " + bold(text) }
        // A detail that does not fit beside the title goes under it.
        if text.count + 2 + detail.count > contentWidth - 2 {
            return "\n  " + bold(text) + "\n" + wrap(detail, indent: 2).map { dim($0) }.joined(separator: "\n")
        }
        return "\n  " + bold(text) + "  " + dim(detail)
    }

    /// A faint line saying what to run next.
    static func hint(_ text: String) -> String {
        styled ? "\n" + wrap(text, indent: 2).map { dim($0) }.joined(separator: "\n") : text
    }

    /// Prints a sentence, wrapped under itself when it is wider than the terminal. A mark such as
    /// ✓ or › at its start keeps the second line clear of it.
    static func say(_ text: String, hanging: Int = 0) {
        print(styled ? fit(text, hanging: hanging) : text)
    }

    /// Each line of `text` that is wider than the terminal, wrapped under its own indentation (plus
    /// `hanging` for the first line, to clear a mark). Shorter lines are left alone.
    static func fit(_ text: String, hanging: Int = 0, first: Bool = true) -> String {
        var isFirst = first
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { piece -> String in
            defer { isFirst = false }
            let line = String(piece)
            guard visibleWidth(line) > contentWidth else { return line }
            var lead = 0
            for scalar in line.unicodeScalars { if scalar == " " { lead += 1 } else { break } }
            return wrap(String(line.dropFirst(lead)), indent: lead, hanging: lead + (isFirst ? hanging : 0)).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// Breaks text into lines no wider than the terminal, the first starting at `indent` spaces and
    /// the rest at `hanging`. Words are never split.
    static func wrap(_ text: String, indent: Int = 2, hanging: Int? = nil, width: Int? = nil) -> [String] {
        let limit = width ?? contentWidth
        let hang = hanging ?? indent
        var lines: [String] = []
        var line = String(repeating: " ", count: indent)
        var empty = true
        for word in text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let needed = visibleWidth(line) + (empty ? 0 : 1) + visibleWidth(word)
            if !empty, needed > limit {
                lines.append(line)
                line = String(repeating: " ", count: hang)
                empty = true
            }
            line += (empty ? "" : " ") + word
            empty = false
        }
        lines.append(line)
        return lines
    }

    /// Prints each line.
    static func printLines(_ lines: [String]) { for line in lines { print(line) } }

    /// A label in a dim column and a value that wraps under itself when it is long.
    static func wrappedRow(_ label: String, _ value: String, width: Int = 14) -> [String] {
        let labelWidth = max(width, label.count + 1)
        let pieces = wrap(value, indent: 0, hanging: 0, width: max(20, contentWidth - 2 - labelWidth))
        return pieces.enumerated().map { index, piece in
            "  " + (index == 0 ? dim(pad(label, labelWidth)) : String(repeating: " ", count: labelWidth)) + piece
        }
    }

    enum Align { case left, right }

    /// Rows and columns with the columns lined up. The header is dim. A column too wide for the
    /// terminal is the caller's concern; cells are never cut.
    static func table(_ header: [String], _ rows: [[String]], align: [Align]? = nil, indent: Int = 2, gap: Int = 2) -> [String] {
        let count = header.count
        var widths = header.map(visibleWidth)
        for row in rows { for (index, cell) in row.enumerated() where index < count { widths[index] = max(widths[index], visibleWidth(cell)) } }
        func render(_ cells: [String], dimmed: Bool) -> String {
            var out = String(repeating: " ", count: indent)
            // Trailing empty cells (a header over a bar, say) take no room.
            var used = count
            while used > 1, (used - 1 < cells.count ? cells[used - 1] : "").isEmpty { used -= 1 }
            for index in 0..<used {
                let cell = index < cells.count ? cells[index] : ""
                let rightAligned = (align?[index] ?? .left) == .right
                let last = index == used - 1 && !rightAligned
                let text = last ? cell : pad(cell, widths[index], right: rightAligned)
                out += (dimmed ? dim(text) : text) + (index == used - 1 ? "" : String(repeating: " ", count: gap))
            }
            return out
        }
        return [render(header, dimmed: true)] + rows.map { render($0, dimmed: false) }
    }

    /// A line to stand-alone failure text on standard error: loud when that is a terminal.
    static func loudError(_ text: String) -> String {
        guard stderrStyled else { return text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let marked = lines.enumerated().map { index, line in
            index == 0 ? "  \u{1B}[31m\u{2717}\u{1B}[0m \u{1B}[1;31m\(line)\u{1B}[0m" : (line.isEmpty ? line : "    " + line)
        }.joined(separator: "\n")
        return fit(marked, hanging: 2)
    }

    /// A note on standard error that is not a failure.
    static func quietNote(_ text: String) -> String {
        stderrStyled ? "\u{1B}[2m\(text)\u{1B}[0m" : text
    }

    // MARK: Logo

    enum Picture: String { case kitty, sixel, text, none }

    /// Which way of drawing the logo this terminal takes. `FLURRY_LOGO` (kitty, sixel, text, none)
    /// overrides the guess.
    static let picture: Picture = {
        if let forced = environment["FLURRY_LOGO"].flatMap(Picture.init(rawValue:)) { return forced }
        guard styled else { return .none }
        let term = environment["TERM"] ?? ""
        let program = environment["TERM_PROGRAM"] ?? ""
        // A multiplexer sits between us and the terminal and swallows pictures unless set up to pass them.
        if environment["TMUX"] != nil || term.hasPrefix("screen") { return .text }
        if environment["KITTY_WINDOW_ID"] != nil || term.contains("kitty") || term.contains("ghostty") || program == "ghostty" {
            return .kitty
        }
        if program == "WezTerm" || program == "iTerm.app" || term.contains("sixel") || term.hasPrefix("foot") || term.hasPrefix("mlterm") {
            return .sixel
        }
        return terminalReportsSixel() ? .sixel : .text
    }()

    /// Asks the terminal what it is (Primary Device Attributes) and looks for 4, which means Sixel.
    /// Waits at most a fifth of a second for the answer; a terminal that says nothing has none.
    private static func terminalReportsSixel() -> Bool {
        guard isatty(0) != 0 else { return false }
        var original = termios()
        guard tcgetattr(0, &original) == 0 else { return false }
        var raw = original
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
        // VMIN 0, VTIME 2: a read returns after 0.2 s with nothing, instead of waiting for a key.
        withUnsafeMutableBytes(of: &raw.c_cc) { bytes in
            bytes[Int(VMIN)] = 0
            bytes[Int(VTIME)] = 2
        }
        guard tcsetattr(0, TCSANOW, &raw) == 0 else { return false }
        defer { tcsetattr(0, TCSANOW, &original) }
        FileHandle.standardOutput.write(Data("\u{1B}[c".utf8))
        var reply: [UInt8] = []
        var byte: UInt8 = 0
        while reply.count < 64, read(0, &byte, 1) == 1 {
            reply.append(byte)
            if byte == UInt8(ascii: "c") { break }
        }
        // The answer is ESC [ ? 62 ; 4 ; 6 c or the like.
        guard let start = reply.firstIndex(of: UInt8(ascii: "?")), reply.last == UInt8(ascii: "c") else { return false }
        let attributes = String(decoding: reply[(start + 1)..<(reply.count - 1)], as: UTF8.self).split(separator: ";")
        return attributes.dropFirst().contains("4")
    }

    /// The size of one character cell in pixels, as the terminal reports it, or a common guess.
    private static func cellSize() -> (width: Int, height: Int) {
        var size = winsize()
        if ioctl(1, TIOCGWINSZ, &size) == 0, size.ws_col > 0, size.ws_row > 0, size.ws_xpixel > 0, size.ws_ypixel > 0 {
            return (Int(size.ws_xpixel) / Int(size.ws_col), Int(size.ws_ypixel) / Int(size.ws_row))
        }
        return (9, 18)
    }

    /// The one-line mark: a snow square and an ember one. A small accent, not a faithful logo.
    static var textMark: String { style.textMark }

    /// The logo as a picture where the terminal can draw one (Kitty graphics or Sixel) with the name and
    /// a line beside it; the character art of the welcome screen where it cannot; and nothing but the
    /// words where the output is not a terminal. `flurry logo` prints it, so a terminal's picture
    /// can be tried. The welcome screen and setup use the character art, not the picture.
    static func banner(_ tagline: String) {
        let rows = 3
        let lines = ["", bold("flurry"), dim(tagline)]
        var image: String?
        var columns = 0
        if picture == .kitty || picture == .sixel {
            let cell = cellSize()
            let pixels = min(max(cell.height * rows, 24), 240)
            columns = (pixels + cell.width - 1) / cell.width
            if picture == .kitty, let png = LogoRaster.png(size: 192, style: .ember) {
                image = TerminalImage.kitty(png: png, columns: columns, rows: rows)
            } else if picture == .sixel {
                let sixel = TerminalImage.sixel(rgba: LogoRaster.rgba(size: pixels, style: .ember), width: pixels, height: pixels,
                                                palette: LogoRaster.palette)
                image = sixel.isEmpty ? nil : sixel
            }
        }
        guard let image else {
            if styled {
                Term.printLines(Welcome.screen(screenStyle, block: nil))
            } else {
                print("flurry: \(tagline)")
            }
            return
        }
        // Make room first, so drawing at the bottom of the screen cannot scroll the picture away
        // from where the cursor is remembered. Then: remember the spot, draw, come back, and write
        // the words to the right of the picture.
        var out = "\n" + String(repeating: "\n", count: rows) + "\u{1B}[\(rows)A" + "\u{1B}7  " + image + "\u{1B}8"
        for line in lines {
            out += "\u{1B}[\(columns + 4)C" + line + "\n"
        }
        print(out)
    }

    /// The version of the app this tool belongs to, from its Info.plist: the one beside the running
    /// program (`Flurry.app/Contents/MacOS/flurry`, also through a symlink). Nil from a build that is
    /// not inside the app. `FLURRY_VERSION` overrides it, for tests and screenshots.
    static let version: String? = {
        if let forced = environment["FLURRY_VERSION"], !forced.isEmpty { return forced }
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String : nil
    }()
}
