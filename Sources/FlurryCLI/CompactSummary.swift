import FlurryCore
import Foundation

/// The short `flurry today` and `flurry week`: the three figures that matter, then a few lines.
/// Pure: the caller reads the store and hands over what it found.
public enum CompactSummary {
    /// The speed figure that leads: sentences in words per minute, or code in lines per minute when
    /// there are no sentences.
    static func speedFigure(_ byMode: [String: Totals], _ rules: ModeRules) -> String? {
        let split = byMode.map { (mode: rules.mode(id: $0.key) ?? Mode(id: $0.key, name: $0.key, wordRule: .dictionary), totals: $0.value) }.splitByRule()
        if !split.sentences.isEmpty, split.sentences.netWPM != nil { return "\(Format.wpm(split.sentences.netWPM)) wpm" }
        if !split.code.isEmpty, split.code.linesPerMinute != nil { return "\(Format.linesPerMinute(split.code.linesPerMinute)) lines/min" }
        return nil
    }

    /// `71 wpm   95.7%   41m` over `speed   accuracy   active`.
    static func headline(_ style: Style, _ totals: Totals, _ byMode: [String: Totals], _ rules: ModeRules) -> [String] {
        let figures = [speedFigure(byMode, rules) ?? "–", Format.percent(totals.accuracy), Format.duration(totals.activeSeconds)]
        let labels = ["speed", "accuracy", "active"]
        let column = max(12, (figures.map(\.count).max() ?? 0) + 3)
        var top = Style.margin, bottom = Style.margin
        for index in 0..<3 {
            let last = index == 2
            let figure = index == 0 ? style.ember(style.bold(figures[index])) : style.bold(figures[index])
            top += last ? figure : Style.pad(figure, column)
            bottom += last ? style.dim(labels[index]) : Style.pad(style.dim(labels[index]), column)
        }
        return [top, bottom]
    }

    static func title(_ style: Style, _ name: String, _ detail: String) -> String {
        Style.margin + style.bold(name) + "  " + style.dim(detail)
    }

    static func more(_ style: Style, _ command: String) -> [String] {
        ["", Style.margin + style.dim("More  ") + style.dim(command)]
    }

    // MARK: Dates

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    /// `Sat 19 Dec`.
    public static func dayTitle(_ date: Date) -> String { formatter("EEE d MMM").string(from: date) }

    /// The date a `yyyy-MM-dd` day names, at noon so no zone moves it across midnight.
    static func date(of day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    /// `13 to 19 Dec`, or `28 Nov to 4 Dec` across a month.
    public static func rangeTitle(from: String, to: String) -> String {
        guard let start = date(of: from), let end = date(of: to) else { return "\(from) to \(to)" }
        let calendar = Calendar.current
        let sameMonth = calendar.component(.month, from: start) == calendar.component(.month, from: end)
            && calendar.component(.year, from: start) == calendar.component(.year, from: end)
        let first = formatter(sameMonth ? "d" : "d MMM").string(from: start)
        return "\(first) to \(formatter("d MMM").string(from: end))"
    }

    // MARK: Today

    /// The modes with typing, longest active time first, each with its share of the active time.
    static func modeRows(_ style: Style, _ byMode: [String: Totals], _ rules: ModeRules) -> [String] {
        let typed = byMode.filter { $0.value.hasTyping }.sorted {
            $0.value.activeSeconds != $1.value.activeSeconds ? $0.value.activeSeconds > $1.value.activeSeconds : $0.key < $1.key
        }
        guard !typed.isEmpty else { return [] }
        let total = typed.reduce(0) { $0 + $1.value.activeSeconds }
        let names = typed.map { rules.mode(id: $0.key)?.name ?? $0.key }
        let speeds = typed.map { Format.speed($0.value, rule: rules.mode(id: $0.key)?.wordRule ?? .dictionary) }
        let times = typed.map { Format.duration($0.value.activeSeconds) }
        let nameWidth = max(9, names.map(\.count).max() ?? 0) + 2
        let speedWidth = speeds.map(\.count).max() ?? 0
        let timeWidth = times.map(\.count).max() ?? 0
        return typed.indices.map { index in
            let share = total > 0 ? typed[index].value.activeSeconds / total : 0
            return Style.margin + Style.pad(style.bold(names[index]), nameWidth) + style.bar(share, width: 10, hex: Style.modeHex(typed[index].key))
                + "  " + Style.pad(speeds[index], speedWidth) + "  " + Style.pad(times[index], timeWidth, right: true)
        }
    }

    /// Goal and streak rows, when a goal is set.
    static func goalRows(_ style: Style, _ goal: GoalStatus?) -> [String] {
        guard let goal else { return [] }
        let streak = goal.streak == 0 ? style.dim("none yet") : "\(goal.streak) \(goal.streak == 1 ? "day" : "days")"
        return [
            Style.margin + style.dim(Style.pad("Goal", 11)) + style.bar(goal.fraction, width: 20) + "  " + goal.progressText
                + (goal.isMet ? "  " + style.good("met") : ""),
            Style.margin + style.dim(Style.pad("Streak", 11)) + streak,
        ]
    }

    public static func today(style: Style, date: Date, totals: Totals, byMode: [String: Totals], rules: ModeRules, goal: GoalStatus?) -> [String] {
        var lines = [title(style, "Today", dayTitle(date)), ""]
        if totals.isEmpty {
            lines.append(Style.margin + "No typing yet today.")
            if goal != nil { lines.append("") }
            lines += goalRows(style, goal)
        } else {
            lines += headline(style, totals, byMode, rules)
            let modes = modeRows(style, byMode, rules)
            if !modes.isEmpty { lines.append(""); lines += modes }
            let goals = goalRows(style, goal)
            if !goals.isEmpty { lines.append(""); lines += goals }
        }
        lines += more(style, "flurry today --full")
        return lines
    }

    // MARK: Week

    public struct Day: Sendable {
        public var day: String
        public var totals: Totals
        /// The day's sentence speed in words per minute, when it has sentences.
        public var speed: Double?
        public init(day: String, totals: Totals, speed: Double?) {
            self.day = day
            self.totals = totals
            self.speed = speed
        }
    }

    public struct Pair: Sendable {
        public var bigram: String
        public var errorRate: Double
        public init(bigram: String, errorRate: Double) {
            self.bigram = bigram
            self.errorRate = errorRate
        }
    }

    public static func week(style: Style, from: String, to: String, totals: Totals, byMode: [String: Totals], days: [Day],
                            peak: Insights.PeakWindow?, pairs: [Pair], rules: ModeRules) -> [String] {
        var lines = [title(style, "Last 7 days", rangeTitle(from: from, to: to)), ""]
        guard !totals.isEmpty else {
            lines.append(Style.margin + "No typing in the last 7 days.")
            lines += more(style, "flurry week --full")
            return lines
        }
        lines += headline(style, totals, byMode, rules)
        let best = days.compactMap(\.speed).max() ?? 0
        let speeds = days.map { $0.speed.map { "\(Format.wpm($0)) wpm" } ?? "–" }
        let speedWidth = speeds.map(\.count).max() ?? 0
        let times = days.map { Format.duration($0.totals.activeSeconds) }
        let timeWidth = times.map(\.count).max() ?? 0
        if !days.isEmpty { lines.append("") }
        for (index, day) in days.enumerated() {
            let name = date(of: day.day).map { formatter("EEE").string(from: $0) } ?? day.day
            let fraction = best > 0 ? (day.speed ?? 0) / best : 0
            lines.append(Style.margin + Style.pad(style.bold(name), 5) + style.bar(fraction, width: 8) + "  "
                + Style.pad(speeds[index], speedWidth, right: true) + "  " + Style.pad(times[index], timeWidth, right: true))
        }
        var findings: [String] = []
        if let peak {
            findings.append(Style.margin + style.dim(Style.pad("Fastest", 14)) + "\(Format.hour(peak.startHour)) to \(Format.hour(peak.endHour)), \(Format.wpm(peak.netWPM)) wpm")
        }
        if !pairs.isEmpty {
            findings.append(Style.margin + style.dim(Style.pad("Costly pairs", 14))
                + pairs.map { style.bold($0.bigram) + " " + Format.percent($0.errorRate) }.joined(separator: "   "))
        }
        if !findings.isEmpty { lines.append(""); lines += findings }
        lines += more(style, "flurry week --full")
        return lines
    }
}
