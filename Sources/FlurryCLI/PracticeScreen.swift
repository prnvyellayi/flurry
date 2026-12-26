import FlurryCore
import Foundation

/// What one read from the keyboard means while a drill is open.
public enum DrillKey: Equatable, Sendable {
    case character(Character)
    case backspace
    /// Tab: leave this line unfiled and go to the next pair.
    case skip
    /// Esc or Ctrl-D: end the sitting.
    case done

    /// The keys in the bytes of one read. An escape sequence (an arrow key, a function key) means
    /// nothing here; Esc by itself ends the sitting. Return and other control keys are ignored.
    public static func parse(_ bytes: [UInt8]) -> [DrillKey] {
        guard let first = bytes.first else { return [] }
        if first == 0x1B { return bytes.count == 1 ? [.done] : [] }
        var keys: [DrillKey] = []
        for character in String(decoding: bytes, as: UTF8.self) {
            switch character {
            case "\u{7F}", "\u{08}": keys.append(.backspace)
            case "\t": keys.append(.skip)
            case "\u{04}": keys.append(.done)
            default:
                if let scalar = character.unicodeScalars.first, scalar.value < 0x20 { continue }
                keys.append(.character(character))
            }
        }
        return keys
    }
}

/// The drill as it is drawn in a terminal: the line to type with what has been typed marked on it,
/// a bar for how far along it is, and the speed and accuracy so far. Pure: the command reads the keys.
public struct PracticeScreen: Equatable, Sendable {
    public static let barWidth = 24
    /// The line is never set wider than this, however wide the terminal.
    public static let widestLine = 76

    public var pair: String
    /// What the pair cost in real work, such as `12 errors in 240 uses this week · 38s lost`.
    public var pairDetail: String
    /// `pair 2 of 5`.
    public var position: String
    public var target: [Character]
    public var typed: [Character]
    public var wpm: Double?
    public var accuracy: Double?
    /// The line before this one, such as `he   66 wpm   97%`. Empty before the first.
    public var last: String
    /// The sitting so far, such as `3 lines   62 wpm   96%`. Empty before the first line.
    public var sitting: String
    /// Something the person must know, in red: capture could not be held off, a line could not be saved.
    public var notice: String

    public init(pair: String, pairDetail: String = "", position: String = "", target: [Character], typed: [Character] = [],
                wpm: Double? = nil, accuracy: Double? = nil, last: String = "", sitting: String = "", notice: String = "") {
        self.pair = pair
        self.pairDetail = pairDetail
        self.position = position
        self.target = target
        self.typed = typed
        self.wpm = wpm
        self.accuracy = accuracy
        self.last = last
        self.sitting = sitting
        self.notice = notice
    }

    /// The target split into rows no wider than `width`, breaking after a space. Each row is a range of
    /// positions in the target; a word longer than the width gets a row to itself.
    public static func rows(_ target: [Character], width: Int) -> [Range<Int>] {
        let width = max(8, width)
        var rows: [Range<Int>] = []
        var start = 0
        var lastSpace: Int?
        var index = 0
        while index < target.count {
            if target[index] == " " { lastSpace = index }
            if index - start + 1 > width, let space = lastSpace, space >= start, space < index {
                rows.append(start..<(space + 1))
                start = space + 1
                lastSpace = nil
            }
            index += 1
        }
        if start < target.count { rows.append(start..<target.count) }
        return rows
    }

    /// Positions in the target that belong to an occurrence of the pair.
    static func pairPositions(_ target: [Character], pair: String) -> Set<Int> {
        let letters = Array(pair)
        guard letters.count == 2, target.count >= 2 else { return [] }
        var positions: Set<Int> = []
        for index in 0..<(target.count - 1) where target[index] == letters[0] && target[index + 1] == letters[1] {
            positions.insert(index)
            positions.insert(index + 1)
        }
        return positions
    }

    /// One character of the line as drawn. Typed and right is plain, typed and wrong is red (a wrong
    /// space shows as a red mark, or it could not be seen), the next one to type is underlined in ember,
    /// and the rest is dim but for the pair being practised, which stays ember.
    func cell(_ index: Int, style: Style, inPair: Bool) -> String {
        let character = target[index]
        if index < typed.count {
            if typed[index] == character { return String(character) }
            return style.bad(character == " " ? "_" : String(character))
        }
        if index == typed.count {
            return style.wrap(style.trueColor ? "4;38;2;255;106;61" : "4;38;5;209", String(character))
        }
        return inPair ? style.ember(String(character)) : style.dim(String(character))
    }

    public func lines(_ style: Style) -> [String] {
        let columns = style.columns > 0 ? style.columns : 80
        let width = min(Self.widestLine, columns - 4)
        let margin = Style.margin
        var lines: [String] = [""]

        let title = margin + [style.textMark, style.bold("Practice"), style.ember(pair)].filter { !$0.isEmpty }.joined(separator: "  ")
        let room = min(columns, Self.widestLine + 2) - Style.visibleWidth(title) - position.count
        lines.append(room >= 2 && !position.isEmpty ? title + String(repeating: " ", count: room) + style.dim(position) : title)
        if !pairDetail.isEmpty { lines.append(margin + style.dim(pairDetail)) }
        lines.append("")

        let marked = Self.pairPositions(target, pair: pair)
        for row in Self.rows(target, width: width) {
            lines.append(margin + row.map { cell($0, style: style, inPair: marked.contains($0)) }.joined())
        }
        lines.append("")

        let progress = target.isEmpty ? 0 : Double(min(typed.count, target.count)) / Double(target.count)
        var figures: [String] = []
        if style.styled { figures.append(style.bar(progress, width: Self.barWidth)) } else { figures.append("\(Int((progress * 100).rounded()))%") }
        figures.append(wpm.map { style.bold(Format.wpm($0)) + style.dim(" wpm") } ?? style.dim("– wpm"))
        figures.append(accuracy.map { style.bold(Format.percent($0, digits: 0)) + style.dim(" accurate") } ?? style.dim("– accurate"))
        lines.append(margin + figures.joined(separator: "   "))
        lines.append("")

        // Both rows are always there, so the screen keeps its height from one line to the next.
        lines.append(margin + style.dim(Style.pad("Last line", 14) + (last.isEmpty ? "–" : last)))
        lines.append(margin + style.dim(Style.pad("This sitting", 14) + (sitting.isEmpty ? "–" : sitting)))
        lines.append("")
        if !notice.isEmpty {
            lines.append(margin + style.bad(notice))
            lines.append("")
        }
        lines.append(margin + style.dim("tab next pair · ⌫ fix · esc done"))
        return lines
    }
}

/// What is printed when the sitting ends.
public enum PracticeSummary {
    /// `th   2 lines   61 wpm   95%`: one pair's lines, or the whole sitting.
    public static func figures(_ stat: PracticeStat) -> String {
        let lines = "\(stat.drills) \(stat.drills == 1 ? "line" : "lines")"
        return [lines, stat.wpm.map { Format.wpm($0) + " wpm" } ?? "– wpm", stat.accuracy.map { Format.percent($0, digits: 0) } ?? "–"].joined(separator: "   ")
    }

    public static func lines(_ style: Style, total: PracticeStat, byPair: [(pair: String, stat: PracticeStat)]) -> [String] {
        let margin = Style.margin
        let mark = style.textMark.isEmpty ? "" : style.textMark + "  "
        guard total.drills > 0 else {
            return ["", margin + mark + style.bold("Practice"), "", margin + "No line was finished, so nothing was saved.", ""]
        }
        var lines = ["", margin + mark + style.bold("Practice done") + "  " + style.dim(Format.duration(total.seconds)), ""]
        for entry in byPair {
            lines.append(margin + style.ember(Style.pad(entry.pair, 5)) + figures(entry.stat))
        }
        if byPair.count > 1 { lines.append(margin + style.dim(Style.pad("all", 5) + figures(total))) }
        lines.append("")
        lines.append(margin + style.dim("Saved as counts and seconds. Whether it carries over into real work: flurry practice stats"))
        lines.append("")
        return lines
    }
}

/// The warm-up at the end of setup: a minute of everyday words, typed for real, so a new person has
/// a place on the board from the first day. Unlike a drill, this typing is counted.
public struct WarmUpScreen: Equatable, Sendable {
    /// Seconds of typing the warm-up asks for: a little over the minute the board needs.
    public static let goalSeconds = SetupFlow.firstMinuteSeconds

    public var target: [Character]
    public var typed: [Character]
    /// Seconds of typing so far, pauses left out.
    public var seconds: Double
    public var wpm: Double?
    public var accuracy: Double?
    public var notice: String

    public init(target: [Character], typed: [Character] = [], seconds: Double = 0, wpm: Double? = nil, accuracy: Double? = nil, notice: String = "") {
        self.target = target
        self.typed = typed
        self.seconds = seconds
        self.wpm = wpm
        self.accuracy = accuracy
        self.notice = notice
    }

    public func lines(_ style: Style) -> [String] {
        let columns = style.columns > 0 ? style.columns : 80
        let width = min(PracticeScreen.widestLine, columns - 4)
        let margin = Style.margin
        let left = max(0, Int((Self.goalSeconds - seconds).rounded(.up)))
        var lines: [String] = [""]
        lines.append(margin + [style.textMark, style.bold("One minute to get on the board")].filter { !$0.isEmpty }.joined(separator: "  "))
        lines.append(margin + style.dim("Type the words. This is real typing: it counts, and it gives you your first rank."))
        lines.append("")
        let drawing = PracticeScreen(pair: "", target: target, typed: typed)
        for row in PracticeScreen.rows(target, width: width) {
            lines.append(margin + row.map { drawing.cell($0, style: style, inPair: false) }.joined())
        }
        lines.append("")
        var figures: [String] = []
        let progress = min(1, seconds / Self.goalSeconds)
        figures.append(style.styled ? style.bar(progress, width: PracticeScreen.barWidth) : "\(Int((progress * 100).rounded()))%")
        figures.append(left > 0 ? style.bold("\(left)s") + style.dim(" to go") : style.good("done"))
        figures.append(wpm.map { style.bold(Format.wpm($0)) + style.dim(" wpm") } ?? style.dim("– wpm"))
        figures.append(accuracy.map { style.bold(Format.percent($0, digits: 0)) + style.dim(" accurate") } ?? style.dim("– accurate"))
        lines.append(margin + figures.joined(separator: "   "))
        lines.append("")
        if !notice.isEmpty {
            lines.append(margin + style.bad(notice))
            lines.append("")
        }
        lines.append(margin + style.dim("⌫ fix · esc skip, and get a rank later from your own typing"))
        return lines
    }
}
