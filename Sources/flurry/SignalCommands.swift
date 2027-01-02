import Foundation
import FlurryCore
import FlurryStore

/// `--days N`, or `fallback` when it is not given.
func daysOption(default fallback: Int) throws -> Int {
    try option("--days").map { text -> Int in
        guard let value = Int(text), value > 0 else { throw CLIError(message: "--days needs a positive number.", code: 2) }
        return value
    } ?? fallback
}

/// Speed and accuracy per keyboard and keyboard layout.
func keyboardsCommand() throws {
    let days = try daysOption(default: 30)
    let store = try openStore(mustExist: true)
    let range = DayRange.last(days)
    let rows = try store.keyboardStats(in: range)
    if json {
        try emit([
            "from": range.from, "to": range.to,
            "keyboards": rows.map { row -> [String: Any] in
                ["keyboard": row.keyboard, "layout": row.layout, "layout_name": row.layoutName,
                 "active_seconds": round(row.totals.activeSeconds), "sentence_wpm": round(row.totals.netWPM),
                 "accuracy": round(row.totals.accuracy, 4), "chars": row.totals.chars, "deleted": row.totals.deleted,
                 "words": row.totals.words, "clean_words": row.totals.cleanWords, "clean_chars": row.totals.cleanChars,
                 "lines": row.totals.lines]
            },
        ] as [String: Any])
        return
    }
    if Term.styled {
        print(Term.title("By keyboard and layout", "\(range.from) to \(range.to)"))
        print("")
        guard !rows.isEmpty else {
            print("  Nothing recorded per keyboard in this period. Typing from before keyboards were detected is not split.")
            return
        }
        let total = rows.reduce(0) { $0 + $1.totals.activeSeconds }
        Term.printLines(Term.table(["Keyboard", "Layout", "Active", "Speed", "Accuracy", Term.roomForBars ? "Share of active time" : "Share"], rows.map { row in
            let share = total > 0 ? row.totals.activeSeconds / total : 0
            return [Term.bold(row.keyboard), row.layoutName, Format.duration(row.totals.activeSeconds), Format.wpm(row.totals.netWPM) + " wpm",
                    Format.percent(row.totals.accuracy), "\(Term.bar(share, width: 12)) \(Term.dim(Format.percent(share, digits: 0)))"]
        }, align: [.left, .left, .right, .right, .right, .left]))
        print("")
        printNote("Speed is correct words per active minute, over everything typed, code included. With two keyboards attached, keys are told apart by keyboard type; see the README for the limits.")
        return
    }
    print("By keyboard and layout · \(range.from) to \(range.to)")
    guard !rows.isEmpty else {
        print("  Nothing recorded per keyboard in this period. Typing from before keyboards were detected is not split.")
        return
    }
    let keyboardWidth = max(10, (rows.map(\.keyboard.count).max() ?? 0) + 2)
    let layoutWidth = max(8, (rows.map(\.layoutName.count).max() ?? 0) + 2)
    print("  \(pad("Keyboard", keyboardWidth)) \(pad("Layout", layoutWidth)) \(pad("Active", 9)) \(pad("Speed", 9)) Accuracy")
    for row in rows {
        print("  \(pad(row.keyboard, keyboardWidth)) \(pad(row.layoutName, layoutWidth)) \(pad(Format.duration(row.totals.activeSeconds), 9)) \(pad(Format.wpm(row.totals.netWPM) + " wpm", 9)) \(Format.percent(row.totals.accuracy))")
    }
    print("\n  Speed is correct words per active minute, over everything typed, code included.")
    print("  With two keyboards attached, keys are told apart by keyboard type; see the README for the limits.")
}

/// What the shortcut coach has to say about the period.
func coachCommand() throws {
    let days = try daysOption(default: 7)
    let store = try openStore(mustExist: true)
    let range = DayRange.last(days)
    let totals = try store.totals(in: range)
    let lines = ShortcutCoach.lines(totals)
    if json {
        try emit([
            "from": range.from, "to": range.to,
            "arrow_runs": totals.arrowRuns, "arrow_run_keys": totals.arrowRunKeys,
            "delete_runs": totals.deleteRuns, "delete_run_keys": totals.deleteRunKeys,
            "tips": lines,
        ] as [String: Any])
        return
    }
    if Term.styled {
        print(Term.title("Shortcut coach", "\(range.from) to \(range.to)"))
        print("")
        if lines.isEmpty {
            print("  Nothing to suggest: no run of \(KeyRunCounter.minimumLength) or more arrow keys or deletes in coding and terminal apps in this period.")
            return
        }
        for line in lines {
            var wrapped = Term.wrap(line, indent: 4, hanging: 4)
            wrapped[0] = "  " + Term.step(String(wrapped[0].dropFirst(4)))
            Term.printLines(wrapped)
        }
        print("")
        printNote("A long run is \(KeyRunCounter.minimumLength) or more presses in a row, each under a second after the one before, in coding and terminal apps. A held key counts once for each repeat.")
        return
    }
    print("Shortcut coach · \(range.from) to \(range.to)")
    if lines.isEmpty {
        print("  Nothing to suggest: no run of \(KeyRunCounter.minimumLength) or more arrow keys or deletes in coding and terminal apps in this period.")
        return
    }
    for line in lines { print("  \(line)") }
    print("\n  A long run is \(KeyRunCounter.minimumLength) or more presses in a row, each under a second after the one before,")
    print("  in coding and terminal apps. A held key counts once for each repeat.")
}

// MARK: - Notifications that are simply on or off

/// An on-or-off notification setting and whether notifications can arrive, in one line.
func notificationLine(on: Bool, _ state: AgentState?, alive: Bool) -> String {
    guard on else { return "off" }
    let reported = alive ? (state?.breakReminderStatus ?? "unknown: this agent does not report it") : "unknown: the agent is not running"
    return "on (notifications: \(reported))"
}

/// Why a notification that is switched on is not arriving, or nil when nothing is wrong.
func notificationWarning(_ name: String, on: Bool, _ state: AgentState?, alive: Bool) -> String? {
    guard on else { return nil }
    guard alive else { return "\(name) are on, but the agent is not running, so none will arrive." }
    guard let reported = state?.breakReminderStatus else {
        return "\(name) are on, but the running agent does not report whether it can post them. Restart Flurry."
    }
    return reported == "on" ? nil : "\(name) are NOT arriving: \(reported)."
}

/// Reads `on` or `off` as the only argument and applies it; with no argument changes nothing.
/// Waits a moment after switching on, while the agent asks macOS for permission to notify.
func applyOnOff(usage: String, _ change: @escaping (inout UserSettings, Bool) -> Void, store: Store) throws {
    guard let choice = arguments.first else { return }
    guard arguments.count == 1, choice == "on" || choice == "off" else { throw CLIError(message: usage, code: 2) }
    try store.updateSettings { change(&$0, choice == "on") }
    Store.notifySettingsChanged()
    if choice == "on", agentIsAlive(try store.loadAgentState()) { Thread.sleep(forTimeInterval: 1.5) }
}

func fatigueCommand() throws {
    let store = try openStore(mustExist: false)
    try applyOnOff(usage: "Usage: flurry fatigue [on|off]", { $0.fatigueNudges = $1 }, store: store)
    let settings = try store.loadSettings()
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let warning = notificationWarning("Fatigue nudges", on: settings.fatigueNudges, state, alive: alive)
    if json {
        try emit([
            "fatigue_nudges": settings.fatigueNudges,
            "status": (alive ? state?.breakReminderStatus : nil) ?? NSNull(),
            "agent_running": alive, "warning": warning ?? NSNull(),
        ] as [String: Any])
    } else if Term.styled {
        print(Term.title("Fatigue nudges"))
        print("")
        Term.printLines(Term.wrappedRow("Setting", settingValue(notificationLine(on: settings.fatigueNudges, state, alive: alive), problem: warning != nil), width: 10))
        if settings.fatigueNudges {
            print("")
            printNote("One notification per working session, when the last two of at least four ten-minute windows are 15% slower than the first two and have 1.5 points more backspaces. Windows need 200 characters.")
        }
        print(Term.hint("`flurry fatigue on` or `flurry fatigue off` changes it."))
    } else {
        print("Fatigue nudges: \(notificationLine(on: settings.fatigueNudges, state, alive: alive))")
        if settings.fatigueNudges {
            print("One notification per working session, when the last two of at least four ten-minute windows are")
            print("15% slower than the first two and have 1.5 points more backspaces. Windows need 200 characters.")
        }
    }
    if let warning, !json { warnLoud(warning) }
}

/// `flurry report notify [on|off]`: the weekly report as a notification.
func reportNotifyCommand() throws {
    arguments.removeFirst()   // "notify"
    let store = try openStore(mustExist: false)
    try applyOnOff(usage: "Usage: flurry report notify [on|off]", { $0.weeklyReportNotification = $1 }, store: store)
    let settings = try store.loadSettings()
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let on = settings.weeklyReportNotification
    let warning = notificationWarning("Weekly report notifications", on: on, state, alive: alive)
    if json {
        try emit([
            "weekly_report_notification": on,
            "status": (alive ? state?.breakReminderStatus : nil) ?? NSNull(),
            "last_notified_week": try store.weeklyReportNotifiedWeek() ?? NSNull(),
            "agent_running": alive, "warning": warning ?? NSNull(),
        ] as [String: Any])
    } else if Term.styled {
        print(Term.title("Weekly report notification"))
        print("")
        Term.printLines(Term.wrappedRow("Setting", settingValue(notificationLine(on: on, state, alive: alive), problem: warning != nil), width: 10))
        if on {
            print("")
            printNote("Posted once a week, the first time Flurry is running on or after Monday 09:00. Clicking it opens the dashboard.")
            if let week = try store.weeklyReportNotifiedWeek() { print(Term.dim("  Last posted in the week of \(week).")) }
        }
        print(Term.hint("`flurry report notify on` or `flurry report notify off` changes it."))
    } else {
        print("Weekly report notification: \(notificationLine(on: on, state, alive: alive))")
        if on {
            print("Posted once a week, the first time Flurry is running on or after Monday 09:00. Clicking it opens the dashboard.")
            if let week = try store.weeklyReportNotifiedWeek() { print("Last posted in the week of \(week).") }
        }
    }
    if let warning, !json { warnLoud(warning) }
}

// MARK: - Voice

/// `flurry voice duet [on|off]`: the switch for counting what the person says in Claude Duet, with
/// what it reads and the permission it needs said before anything is asked of macOS.
private func voiceDuetCommand(store: Store) throws {
    let usage = "Usage: flurry voice duet [on|off]"
    if let choice = arguments.first {
        guard arguments.count == 1, choice == "on" || choice == "off" else { throw CLIError(message: usage, code: 2) }
        // Turning it on is the person's say-so: the agent asks macOS for Accessibility once, now.
        // Either way they have decided, and Flurry will not raise the question itself.
        try store.updateSettings { DuetOffer.answer(choice == "on", &$0) }
        Store.notifySettingsChanged()
        if agentIsAlive(try store.loadAgentState()) { Thread.sleep(forTimeInterval: 1.5) }
    }
    let on = try store.loadSettings().countDuetVoice
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let status = !on ? "off" : !alive ? "on, but Flurry is not running" : (state?.duetVoice ?? "on, but this Flurry is too old to do it: flurry update")
    if json {
        try emit(["count_duet_voice": on, "status": status] as [String: Any])
        return
    }
    let pad = Term.styled ? "  " : ""
    print(Term.styled ? Term.title("Voice in Claude Duet") + "\n" : "", terminator: "")
    print(pad + (Term.styled ? "" : "Voice in Claude Duet: ") + status)
    if on {
        print(pad + "While you talk in Claude Duet, Flurry reads your own spoken messages in its chat, in memory, to count their words. It does not read Claude's replies or what you type there. No text is stored or sent, only counts.")
        print(pad + "Speaking time is reckoned from the words, at your measured speaking pace or \(Int(VoiceInsights.spokenWordsPerMinute)) words a minute.")
        if status == "needs Accessibility" {
            print(pad + "macOS must allow it: System Settings > Privacy & Security > Accessibility, switch Flurry on. Flurry asked once; it will not ask again. Everything else works without it.")
        }
    } else {
        print(pad + "Off, nothing said in Claude Duet is counted and Flurry never looks at its window. `flurry voice duet on` counts the words you speak there; it needs the Accessibility permission.")
    }
}

/// `flurry voice [--days N] [words on|off]`: everything Flurry knows about dictation, and the switch
/// that lets it count the words.
func voiceCommand() throws {
    let store = try openStore(mustExist: false)
    if arguments.first == "duet" {
        arguments.removeFirst()
        try voiceDuetCommand(store: store)
        return
    }
    if arguments.first == "words" {
        arguments.removeFirst()
        try applyOnOff(usage: "Usage: flurry voice words [on|off]", { WordCountOffer.answer($1, &$0) }, store: store)
        let on = try store.loadSettings().countDictatedWords
        if json {
            try emit(["count_dictated_words": on] as [String: Any])
            return
        }
        print(Term.styled ? Term.title("Word counting") + "\n" : "", terminator: "")
        print((Term.styled ? "  " : "Word counting: ") + (on ? "on" : "off"))
        print((Term.styled ? "  " : "") + (on
            ? "Flurry looks at the clipboard for a moment after a dictation, in memory, to count its words. Nobody sees the text, and it is never saved or sent. macOS may ask once whether Flurry may read what other apps paste."
            : "Words, time saved and the speed-up are estimates from speaking time, at \(Int(VoiceInsights.spokenWordsPerMinute)) words a minute. `flurry voice words on` measures them."))
        return
    }
    var days = 1
    if let index = arguments.firstIndex(of: "--days") {
        guard arguments.count > index + 1, let n = Int(arguments[index + 1]), (1...365).contains(n) else {
            throw CLIError(message: "Usage: flurry voice [--days N] | flurry voice words [on|off] | flurry voice duet [on|off]", code: 2, example: "flurry voice --days 7")
        }
        days = n
    } else if !arguments.isEmpty {
        throw CLIError(message: "Usage: flurry voice [--days N] | flurry voice words [on|off] | flurry voice duet [on|off]", code: 2)
    }
    let settings = try store.loadSettings()
    let range = DayRange.last(days)
    let totals = try store.voiceTotals(in: range)
    func modes(_ range: DayRange) throws -> [(mode: Mode, totals: Totals)] {
        try store.totalsByMode(in: range).map {
            (mode: settings.rules.mode(id: $0.key) ?? Mode(id: $0.key, name: $0.key.capitalized, wordRule: .dictionary), totals: $0.value)
        }
    }
    let v = VoiceInsights(
        totals: totals, typingSeconds: try modes(range).reduce(0) { $0 + $1.totals.activeSeconds },
        typingWPM: try modes(.last(VoiceInsights.typingSpeedDays)).splitByRule().sentences.netWPM,
        days: try store.voiceByDay(in: range).count, streak: VoiceInsights.streak(days: try store.voiceDays(), today: Date())
    )
    if json {
        func tenth(_ value: Double?) -> Any { value.map { ($0 * 10).rounded() / 10 } ?? NSNull() }
        var object: [String: Any] = ["days": days, "dictations": totals.dictations, "fixes": totals.fixes, "words": v.words]
        object["speaking_seconds"] = round(totals.seconds)
        object["longest_seconds"] = round(totals.longest)
        object["words_measured"] = v.wordsMeasured
        object["voice_wpm"] = tenth(v.voiceWPM)
        object["fixes_per_100_words"] = tenth(v.fixesPer100Words)
        object["voice_share"] = v.share.map { ($0 * 1000).rounded() / 1000 } ?? NSNull()
        object["seconds_saved"] = v.secondsSaved.map { $0.rounded() } ?? NSNull()
        object["times_faster"] = tenth(v.speedUp)
        object["typing_wpm_30_days"] = tenth(v.typingWPM)
        object["streak_days"] = v.streak
        object["count_dictated_words"] = settings.countDictatedWords
        object["count_duet_voice"] = settings.countDuetVoice
        try emit(object)
        return
    }
    let period = days == 1 ? "today" : "last \(days) days"
    let about = v.wordsMeasured ? "" : "≈ "
    var rows: [(String, String)] = []
    if v.isEmpty {
        rows.append(("Dictations", "none \(period). When a dictation app types for you, it counts."))
    } else {
        rows.append(("Time saved", v.secondsSaved.map { about + Format.duration($0) + (v.typingWPM.map { " against your \(Format.wpm($0)) wpm typing over 30 days" } ?? "") } ?? "– (needs typing in the last 30 days)"))
        rows.append(("Faster", v.speedUp.map { about + String(format: "%.1f× by voice, fixes included", $0) } ?? "–"))
        rows.append(("Speaking", "\(Format.duration(totals.seconds)) in \(totals.dictations) dictation\(totals.dictations == 1 ? "" : "s")"))
        rows.append(("Voice speed", v.voiceWPM.map { "\(Format.wpm($0)) wpm while speaking" } ?? "– (turn on counting: flurry voice words on)"))
        rows.append(("Words", about + "\(v.words)" + (v.wordsMeasured ? "" : " (estimate)")))
        rows.append(("Fix rate", v.fixesPer100Words.map { about + String(format: "%.1f per 100 words", $0) + " (\(totals.fixes) deletes within 30 s)" } ?? "–"))
        rows.append(("Voice share", v.share.map { Format.percent($0, digits: 0) + " of your time speaking or typing" } ?? "–"))
        rows.append(("Average", v.averageSeconds.map { Format.duration($0) + " each" } ?? "–"))
        rows.append(("Longest", totals.longest >= 1 ? Format.duration(totals.longest) : "–"))
        rows.append(("Streak", "\(v.streak) day\(v.streak == 1 ? "" : "s") in a row"))
    }
    if Term.styled {
        print(Term.title("Voice", period))
        print("")
        for (label, value) in rows { Term.printLines(Term.wrappedRow(label, value, width: 13)) }
        print(Term.hint(settings.countDictatedWords ? "Words are counted. `flurry voice --days 7` for a week; `flurry board voice` for the ranking."
                                                    : "`flurry voice words on` counts real words instead of estimating them. `flurry board voice` is the ranking."))
    } else {
        print("Voice · \(period)")
        for (label, value) in rows { print("  \(label): \(value)") }
    }
}
