import AppKit
import Darwin
import Foundation
import FlurryCLI
import FlurryCore
import FlurryStore

// MARK: - The drill, typed in the terminal

/// Reads keys in pieces of half a second, so the drill can renew its hold and redraw between keys.
private func readKeys() -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: 64)
    let count = read(0, &buffer, buffer.count)
    return count > 0 ? Array(buffer[0..<count]) : []
}

/// `flurry practice` on a terminal: lines to type for the letter pairs that cost the most.
///
/// The characters typed are compared with the line in memory and dropped; counts and seconds are
/// saved, as in the dashboard. While the drill is open it asks the agent to leave the keyboard alone
/// (`PracticeHold`), so practice does not count as terminal work.
private func practiceDrill(store: Store, only: String?) throws {
    var pairs = try store.pairsToPractise()
    if let only {
        guard DrillBuilder.isDrillable(only) else {
            throw CLIError(message: "`\(only)` is not a pair of two letters from a to z. Try `flurry practice th`.")
        }
        let known = try store.bigrams(in: .last(7)).first { $0.bigram == only }
        pairs = [(bigram: only, stat: known?.stat ?? BigramStat())]
    }
    guard !pairs.isEmpty else {
        print("")
        print(Term.title("Practice"))
        print("")
        print("  Nothing to practise yet: no letter pair has at least \(DrillBuilder.minimumPairCount) uses and one error in the last 7 days.")
        print(Term.hint("Pick a pair yourself: flurry practice th"))
        print("")
        return
    }
    let wanted = pairs.map(\.bigram)
    let vocabulary = DrillBuilder.systemVocabulary().filter { word in wanted.contains { word.contains($0) } }
    // Lines continue from the ones already typed for a pair, so a sitting does not replay the last one.
    var rounds = Dictionary(uniqueKeysWithValues: try store.practisedPairs().map { ($0.pair, $0.stat.drills) })
    let clock = DayClock()
    let dayNumber = UInt64(clock.day(Date()).filter(\.isNumber)) ?? 0

    guard TerminalControl.enterRaw() else {
        throw CLIError(message: "The drill needs a terminal to read keys from. `flurry practice stats` prints the pairs instead.")
    }
    // Half-second reads instead of waiting for a key for ever.
    var mode = termios()
    if tcgetattr(0, &mode) == 0 {
        withUnsafeMutableBytes(of: &mode.c_cc) { bytes in
            bytes[Int(VMIN)] = 0
            bytes[Int(VTIME)] = 5
        }
        tcsetattr(0, TCSANOW, &mode)
    }
    TerminalControl.hideCursor()

    // The hold: renewed every few seconds while keys arrive, dropped a minute after the last one.
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    var lastRenewal = Date.distantPast
    var lastKey = Date()
    func renewHold(force: Bool = false) {
        let now = Date()
        guard force || (now.timeIntervalSince(lastRenewal) >= 3 && now.timeIntervalSince(lastKey) < 60) else { return }
        lastRenewal = now
        _ = try? store.updateSettings { $0.practiceHold = PracticeHold(until: now.addingTimeInterval(PracticeHold.lifetime), bundleID: front) }
        Store.notifySettingsChanged()
    }
    func dropHold() {
        _ = try? store.updateSettings { $0.practiceHold = nil }
        Store.notifySettingsChanged()
    }

    var notice = ""
    renewHold(force: true)
    // A running agent answers by switching its key tap off. If it has not within two seconds, say so.
    if let agent = try? store.loadAgentState(), agentIsAlive(agent), agent.tapRunning {
        var held = false
        for _ in 0..<14 where !held {
            Thread.sleep(forTimeInterval: 0.15)
            held = (try? store.loadAgentState())?.tapRunning == false
        }
        if !held { notice = "Flurry is STILL counting keys: these lines will also count as terminal typing." }
    }

    let style = Term.screenStyle
    var drawn = 0
    func draw(_ lines: [String]) {
        var out = drawn > 0 ? "\u{1B}[\(drawn)A" : ""
        out += "\r\u{1B}[J" + lines.joined(separator: "\n") + "\n"
        FileHandle.standardOutput.write(Data(out.utf8))
        drawn = lines.count
    }

    var total = PracticeStat()
    var byPair: [String: PracticeStat] = [:]
    var order: [String] = []
    var last = ""
    var index = 0
    var finished = false

    func add(_ stat: PracticeStat, to sum: inout PracticeStat) {
        sum.drills += stat.drills
        sum.chars += stat.chars
        sum.errors += stat.errors
        sum.seconds += stat.seconds
    }

    while !finished {
        let entry = pairs[index]
        let pair = entry.bigram
        let drill = DrillBuilder.drill(pair: pair, vocabulary: vocabulary, common: CommonWords.all, seed: dayNumber &* 1000 &+ UInt64(rounds[pair] ?? 0))
        var attempt = DrillAttempt(target: drill.text)
        var detail = ""
        if entry.stat.count > 0 {
            detail = "\(entry.stat.errors) \(entry.stat.errors == 1 ? "error" : "errors") in \(entry.stat.count) uses this week · \(Format.duration(entry.stat.costSeconds)) lost"
        }
        var skipped = false

        func frame() -> [String] {
            let score = attempt.score(at: Date())
            return PracticeScreen(
                pair: pair, pairDetail: detail, position: pairs.count > 1 ? "pair \(index + 1) of \(pairs.count)" : "",
                target: attempt.target, typed: attempt.typed, wpm: attempt.typed.isEmpty ? nil : score.wpm,
                accuracy: attempt.keystrokes > 0 ? max(0, 1 - Double(attempt.errors) / Double(attempt.keystrokes)) : nil,
                last: last, sitting: total.drills > 0 ? PracticeSummary.figures(total) : "", notice: notice
            ).lines(style)
        }

        draw(frame())
        while !attempt.isComplete, !skipped, !finished {
            let keys = DrillKey.parse(readKeys())
            if !keys.isEmpty {
                lastKey = Date()
                // After a minute away the hold has run out: ask again before this key's line goes on.
                if lastKey.timeIntervalSince(lastRenewal) >= PracticeHold.lifetime { renewHold(force: true) }
            }
            renewHold()
            for key in keys {
                switch key {
                case .character(let character): attempt.type(character, at: Date())
                case .backspace: attempt.backspace()
                case .skip: skipped = true
                case .done: finished = true
                }
                if attempt.isComplete || skipped || finished { break }
            }
            draw(frame())
        }

        if attempt.isComplete {
            let stat = attempt.stat(at: Date())
            do {
                try store.addPractice(day: clock.day(Date()), pair: pair, stat)
                add(stat, to: &total)
                if byPair[pair] == nil { order.append(pair) }
                add(stat, to: &byPair[pair, default: PracticeStat()])
                last = Style.pad(pair, 5) + [stat.wpm.map { Format.wpm($0) + " wpm" } ?? "– wpm", stat.accuracy.map { Format.percent($0, digits: 0) } ?? "–"].joined(separator: "   ")
                if notice.hasPrefix("The last line") { notice = "" }
            } catch {
                notice = "The last line was NOT saved: \(error)"
            }
            rounds[pair, default: 0] += 1
        }
        if !finished { index = (index + 1) % pairs.count }
    }

    dropHold()
    TerminalControl.restore()
    draw(PracticeSummary.lines(style, total: total, byPair: order.map { (pair: $0, stat: byPair[$0] ?? PracticeStat()) }))
    if !notice.isEmpty { print("  " + Term.bad(notice) + "\n") }
}

// MARK: - The warm-up at the end of setup

/// A minute of everyday words, typed for real, at the end of `flurry setup`. The agent measures it
/// as prose (a terminal would otherwise count it in lines), so a new person has enough typing to be
/// ranked on the board at once. Unlike a drill, this is counted: it is typing.
///
/// Returns true when the minute was typed, false when the person skipped it. The characters are
/// compared with the line in memory and dropped; the agent, as always, keeps counts and timings.
func setupWarmUp(store: Store) -> Bool {
    guard isatty(0) != 0, Term.styled, TerminalControl.enterRaw() else { return false }
    var mode = termios()
    if tcgetattr(0, &mode) == 0 {
        withUnsafeMutableBytes(of: &mode.c_cc) { bytes in
            bytes[Int(VMIN)] = 0
            bytes[Int(VTIME)] = 5
        }
        tcsetattr(0, TCSANOW, &mode)
    }
    TerminalControl.hideCursor()

    // While the warm-up is open, typing in this terminal is measured as prose.
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    var lastRenewal = Date.distantPast
    func renewHold(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastRenewal) >= 3 else { return }
        lastRenewal = now
        _ = try? store.updateSettings { $0.practiceHold = PracticeHold(until: now.addingTimeInterval(PracticeHold.lifetime), bundleID: front, countAs: "prose") }
        Store.notifySettingsChanged()
    }
    renewHold(force: true)
    Thread.sleep(forTimeInterval: 0.4)   // the agent takes the setting in before the first key

    let style = Term.screenStyle
    var drawn = 0
    func draw(_ lines: [String]) {
        var out = drawn > 0 ? "\u{1B}[\(drawn)A" : ""
        out += "\r\u{1B}[J" + lines.joined(separator: "\n") + "\n"
        FileHandle.standardOutput.write(Data(out.utf8))
        drawn = lines.count
    }

    var random = SystemRandomNumberGenerator()
    func line() -> String {
        var words: [String] = []
        while words.count < DrillBuilder.wordsPerLine {
            let word = CommonWords.all[Int.random(in: 0..<CommonWords.all.count, using: &random)]
            if !words.contains(word) { words.append(word) }
        }
        return words.joined(separator: " ")
    }

    // Typing time is the gaps between keys of two seconds or less: stricter than the agent's own
    // three, so what it counts is never less than what is shown here.
    var typedSeconds = 0.0, keystrokes = 0, errors = 0, characters = 0
    var lastKey: Date?
    var skipped = false
    var attempt = DrillAttempt(target: line())
    func frame() -> [String] {
        WarmUpScreen(
            target: attempt.target, typed: attempt.typed, seconds: typedSeconds,
            wpm: typedSeconds >= 2 ? Double(characters) / 5 / (typedSeconds / 60) : nil,
            accuracy: keystrokes > 0 ? max(0, 1 - Double(errors) / Double(keystrokes)) : nil
        ).lines(style)
    }
    draw(frame())
    while typedSeconds < WarmUpScreen.goalSeconds, !skipped {
        let keys = DrillKey.parse(readKeys())
        renewHold()
        for key in keys {
            let now = Date()
            switch key {
            case .character(let character):
                if let lastKey, now.timeIntervalSince(lastKey) <= 2 { typedSeconds += now.timeIntervalSince(lastKey) }
                lastKey = now
                let before = attempt.errors
                attempt.type(character, at: now)
                keystrokes += 1
                characters += 1
                errors += attempt.errors - before
            case .backspace: attempt.backspace()
            case .done: skipped = true
            case .skip: break
            }
            if attempt.isComplete { attempt = DrillAttempt(target: line()) }
            if skipped { break }
        }
        draw(frame())
    }
    _ = try? store.updateSettings { $0.practiceHold = nil }
    Store.notifySettingsChanged()
    TerminalControl.restore()
    // The warm-up's screen is cleared; what follows says how it went.
    FileHandle.standardOutput.write(Data(((drawn > 0 ? "\u{1B}[\(drawn)A" : "") + "\r\u{1B}[J").utf8))
    return !skipped
}

// MARK: - The pairs and the carry-over table

private func printPracticeStyled(_ pairs: [(bigram: String, stat: BigramStat)], _ transfer: [PracticeTransfer], _ today: PracticeStat) {
    print(Term.title("Pairs to practise", "costliest of the last 7 days"))
    print("")
    if pairs.isEmpty {
        print("  None: no letter pair has at least \(DrillBuilder.minimumPairCount) uses and one error in the last 7 days.")
    } else {
        let costliest = pairs.map(\.stat.costSeconds).max() ?? 0
        Term.printLines(Term.table(["Pair", "Errors", "Uses", "Error rate", "Time lost", "Cost"], pairs.map { row in
            [Term.bold(row.bigram), String(row.stat.errors), String(row.stat.count), Format.percent(row.stat.errorRate), Format.duration(row.stat.costSeconds),
             Term.bar(costliest > 0 ? row.stat.costSeconds / costliest : 0, width: 10)]
        }, align: [.left, .right, .right, .right, .right, .left]))
    }
    if today.drills > 0 {
        print("")
        print("  Today: \(Term.bold("\(today.drills) \(today.drills == 1 ? "line" : "lines")")), \(Format.wpm(today.wpm)) wpm, \(Format.percent(today.accuracy, digits: 0)) accurate.")
    }
    print(Term.hint("Type them here with `flurry practice`, or in the dashboard (`flurry open`, Practice). Practice is never counted as real work."))

    print(Term.section("Is it carrying over?", "error rate in real work"))
    if transfer.isEmpty {
        print("  Nothing practised yet.")
    } else {
        func rate(_ s: BigramStat) -> String { s.count > 0 ? "\(Format.percent(s.errorRate)) of \(s.count)" : "no uses" }
        let lines = Term.table(["Pair", "First practised", "Lines", "\(PracticeTransfer.daysBefore) days before", "Days since"], transfer.map { row in
            [Term.bold(row.pair), row.firstPracticeDay, String(row.practice.drills), rate(row.before), rate(row.since)]
        })
        print(lines[0])
        for (index, row) in transfer.enumerated() {
            print(lines[index + 1])
            print(Term.dim("    " + row.readingText))
        }
    }
    print("")
    printNote(PracticeTransfer.caveat)
}

/// `flurry practice`: on a terminal, the drill; `flurry practice <pair>` drills one pair of your choosing.
/// `flurry practice stats`, a pipe, NO_COLOR and `--json` print the pairs to practise and whether
/// practice shows in real work, as this command always did.
func practiceCommand() throws {
    let store = try openStore(mustExist: true)
    // Setup's warm-up by itself, for trying it: a minute of words that is counted as real typing.
    if arguments.first == "warmup" {
        print(setupWarmUp(store: store) ? "  Warm-up typed." : "  Warm-up skipped.")
        return
    }
    let wantsStats = arguments.first == "stats"
    if !wantsStats, !json, Term.styled, isatty(0) != 0 {
        try practiceDrill(store: store, only: arguments.first?.lowercased())
        return
    }
    let pairs = try store.pairsToPractise()
    let transfer = try store.practiceTransfer()
    let today = try store.practiceTotals(in: .today())
    if json {
        func stat(_ s: BigramStat) -> [String: Any] {
            ["uses": s.count, "errors": s.errors, "error_rate": round(s.errorRate, 4)]
        }
        func reading(_ r: PracticeTransfer.Reading) -> String {
            switch r {
            case .notEnoughUses: return "not_enough_uses"
            case .lower: return "lower"
            case .higher: return "higher"
            case .same: return "same"
            }
        }
        try emit([
            "pairs": pairs.map {
                ["pair": $0.bigram, "uses": $0.stat.count, "errors": $0.stat.errors, "cost_seconds": round($0.stat.costSeconds)] as [String: Any]
            },
            "today": ["drills": today.drills, "chars": today.chars, "errors": today.errors, "seconds": round(today.seconds)] as [String: Any],
            "carry_over": transfer.map {
                ["pair": $0.pair, "first_practice_day": $0.firstPracticeDay, "drills": $0.practice.drills,
                 "before": stat($0.before), "since": stat($0.since), "reading": reading($0.reading)] as [String: Any]
            },
            "minimum_uses_to_compare": PracticeTransfer.minimumUses,
            "caveat": PracticeTransfer.caveat,
        ] as [String: Any])
        return
    }
    if Term.styled {
        printPracticeStyled(pairs, transfer, today)
        return
    }
    print("Pairs to practise (costliest of the last 7 days)")
    if pairs.isEmpty {
        print("  None: no letter pair has at least \(DrillBuilder.minimumPairCount) uses and one error in the last 7 days.")
    }
    for row in pairs {
        print("  \(row.bigram)  \(row.stat.errors) errors in \(row.stat.count) (\(Format.percent(row.stat.errorRate))), \(Format.duration(row.stat.costSeconds)) lost")
    }
    print("  Drills are typed in the dashboard (`flurry open`, Practice), where typing is never captured.")
    if today.drills > 0 {
        print("  Today: \(today.drills) \(today.drills == 1 ? "line" : "lines"), \(Format.wpm(today.wpm)) wpm, \(Format.percent(today.accuracy, digits: 0)) accurate.")
    }

    print("\nIs it carrying over? (error rate in real work)")
    if transfer.isEmpty {
        print("  Nothing practised yet.")
    } else {
        func rate(_ s: BigramStat) -> String { s.count > 0 ? "\(Format.percent(s.errorRate)) of \(s.count)" : "no uses" }
        print("  \(pad("Pair", 5)) \(pad("First practised", 16)) \(pad("Lines", 6)) \(pad("\(PracticeTransfer.daysBefore) days before", 16)) \(pad("Days since", 16)) Reading")
        for row in transfer {
            print("  \(pad(row.pair, 5)) \(pad(row.firstPracticeDay, 16)) \(pad(String(row.practice.drills), 6)) \(pad(rate(row.before), 16)) \(pad(rate(row.since), 16)) \(row.readingText)")
        }
    }
    print("  \(PracticeTransfer.caveat)")
}
