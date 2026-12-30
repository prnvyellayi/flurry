import FlurryCore
import FlurryStore

// How the summaries look on a terminal. Everything here is only called when `Term.styled` is true:
// the plain text for pipes and scripts stays where each command prints it, untouched.

/// How wide the dim label column is in the summaries.
let summaryLabelWidth = 10

/// The speed, accuracy and active-time lines at the top of today and week. The speed that
/// matters most (sentences, or code when there are no sentences) is bold and orange.
func headlineRows(_ totals: Totals, _ byMode: [String: Totals], _ rules: ModeRules) -> [String] {
    let split = splitByRule(byMode, rules)
    var speeds: [String] = []
    func figure(_ text: String) -> String { speeds.isEmpty ? Term.ember(Term.bold(text)) : Term.bold(text) }
    if !split.sentences.isEmpty {
        speeds.append(figure("\(Format.wpm(split.sentences.netWPM)) wpm") + Term.dim(" net, in sentences"))
    }
    if !split.code.isEmpty {
        speeds.append(figure("\(Format.linesPerMinute(split.code.linesPerMinute)) lines/min") + Term.dim(" in code"))
    }
    var rows: [String] = []
    if !speeds.isEmpty { rows += Term.wrappedRow("Speed", speeds.joined(separator: Term.dim("   ·   ")), width: summaryLabelWidth) }
    rows.append(Term.row("Accuracy", Term.bold(Format.percent(totals.accuracy)), width: summaryLabelWidth))
    rows.append(Term.row("Active", Term.bold(Format.duration(totals.activeSeconds)), width: summaryLabelWidth))
    return rows
}

/// Dictations in words: how many, and how long was spent speaking when that is known.
func voiceLine(_ voice: VoiceTotals, styled: Bool) -> String {
    let count = "\(voice.dictations) dictation\(voice.dictations == 1 ? "" : "s")"
    let spoken = voice.seconds >= 1 ? "\(Format.duration(voice.seconds)) speaking" : "speaking time not known"
    return styled ? "\(Term.bold(count))  \(Term.dim(spoken + "; a dictation app typed for you"))" : "\(count), \(spoken)"
}

/// Time at the keyboard, time in calls and time capture was blind.
func sessionRows(_ totals: Totals, _ blind: [(holder: String, seconds: Double)], voice: VoiceTotals = VoiceTotals()) -> [String] {
    var rows: [String] = []
    if voice.dictations > 0 { rows.append(Term.row("Voice", voiceLine(voice, styled: true), width: summaryLabelWidth)) }
    if totals.sessionSeconds > 0 {
        rows.append(Term.row("Session", "\(Format.duration(totals.sessionSeconds))  " + Term.dim("keyboard use with no gap over 5 minutes"), width: summaryLabelWidth))
    }
    if let calls = CallNote.line(totals) { rows.append(Term.row("Calls", calls, width: summaryLabelWidth)) }
    let blindSeconds = blind.reduce(0) { $0 + $1.seconds }
    if blindSeconds > 0, let top = blind.first {
        let share = blind.count > 1 ? ", \(Format.duration(top.seconds)) of it" : ""
        rows += Term.wrappedRow("Blind", "\(Term.caution(Format.duration(blindSeconds))): secure input hid your keys, held longest by \(holderName(top.holder))\(share)", width: summaryLabelWidth)
    }
    return rows
}

/// The goal as a row with a bar, for today.
func goalRows(_ goal: GoalStatus, width: Int = summaryLabelWidth) -> [String] {
    let met = goal.isMet ? "  " + Term.good("met") : ""
    return [Term.row("Goal", "\(Term.bold(goal.progressText))  \(Term.bar(goal.fraction, width: 12))  \(Term.dim(goal.streakText))\(met)", width: width)]
}

/// The by-mode table: speed, accuracy, time and a bar for each mode's share of the active time.
func modeTableLines(_ allModes: [String: Totals], _ rules: ModeRules) -> [String] {
    let byMode = allModes.filter { $0.value.hasTyping }
    guard !byMode.isEmpty else { return [] }
    let ordered = byMode.sorted { $0.value.activeSeconds > $1.value.activeSeconds }
    let total = ordered.reduce(0) { $0 + $1.value.activeSeconds }
    let rows = ordered.map { id, t -> [String] in
        let rule = rules.mode(id: id)?.wordRule ?? .dictionary
        let share = total > 0 ? t.activeSeconds / total : 0
        return [Term.bold(modeName(id, rules)), Format.speed(t, rule: rule), Format.percent(t.accuracy), Format.duration(t.activeSeconds),
                "\(Term.bar(share, width: 12)) \(Term.dim(Format.percent(share, digits: 0)))"]
    }
    let table = [Term.section("By mode")] + Term.table(["Mode", "Speed", "Accuracy", "Active", Term.roomForBars ? "Share of active time" : "Share"], rows, align: [.left, .left, .right, .right, .left])
    return byMode[Mode.chat.id] == nil ? table : table + [Term.hint(chatNote)]
}

/// Said under the modes whenever Chat is one of them.
let chatNote = "Chat is kept out of your typing speed and off the board."

/// Today, on a terminal.
func printTodayStyled(_ store: Store, _ range: DayRange, _ totals: Totals, _ byMode: [String: Totals], _ rules: ModeRules,
                      _ blind: [(holder: String, seconds: Double)], _ goal: GoalStatus?) throws {
    print(Term.title("Today", range.to))
    print("")
    if totals.isEmpty {
        print("  No typing recorded yet today.")
        Term.printLines(sessionRows(totals, blind, voice: try store.voiceTotals(in: range)))
        if let goal { Term.printLines(goalRows(goal)) }
        try printAllMacs(store, range, own: byMode, rules)
        print(Term.hint("Capture is running only if `flurry status` says so."))
        return
    }
    Term.printLines(headlineRows(totals, byMode, rules))
    Term.printLines(sessionRows(totals, blind, voice: try store.voiceTotals(in: range)))
    if let goal { Term.printLines(goalRows(goal)) }
    Term.printLines(modeTableLines(byMode, rules))
    try printAllMacs(store, range, own: byMode, rules)
    print(Term.hint("`flurry week` for seven days, `flurry open` for the dashboard."))
}

/// A setting's value in a status line: faint when off, amber when something is stopping it working.
func settingValue(_ text: String, problem: Bool = false) -> String {
    if text == "off" { return Term.dim(text) }
    return problem ? Term.caution(text) : text
}

/// A summary's body text, wrapped to the terminal and indented under its heading.
func printNote(_ text: String, dimmed: Bool = true) {
    for line in Term.wrap(text, indent: 2) { print(dimmed ? Term.dim(line) : line) }
}
