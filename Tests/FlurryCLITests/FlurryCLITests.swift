import CryptoKit
import FlurryCore
import XCTest
@testable import FlurryCLI

/// Escape codes out, so a test reads what a person reads.
private func plain(_ lines: [String]) -> [String] {
    lines.map { line in
        var out = ""
        var inCode = false
        for scalar in line.unicodeScalars {
            if inCode { if scalar == "m" { inCode = false } } else if scalar == "\u{1B}" { inCode = true } else { out.unicodeScalars.append(scalar) }
        }
        return out
    }
}

private let color = Style(styled: true, trueColor: true, columns: 100)
private let narrow = Style(styled: true, trueColor: true, columns: 70)

final class PickerTests: XCTestCase {
    private let options = ["GitHub", "Google"]

    func testArrowKeysMoveTheSelection() {
        XCTAssertEqual(PickerKey.parse([0x1B, 0x5B, 0x41], options: options), .up)
        XCTAssertEqual(PickerKey.parse([0x1B, 0x5B, 0x42], options: options), .down)
        // Application cursor mode sends ESC O instead of ESC [.
        XCTAssertEqual(PickerKey.parse([0x1B, 0x4F, 0x41], options: options), .up)
        XCTAssertEqual(PickerKey.parse([0x1B, 0x4F, 0x42], options: options), .down)
        // Left and right arrows, and a lone Escape, do nothing.
        XCTAssertEqual(PickerKey.parse([0x1B, 0x5B, 0x43], options: options), .other)
        XCTAssertEqual(PickerKey.parse([0x1B], options: options), .other)
    }

    func testReturnPicksAndQuitKeysQuit() {
        XCTAssertEqual(PickerKey.parse([0x0D], options: options), .enter)
        XCTAssertEqual(PickerKey.parse([0x0A], options: options), .enter)
        XCTAssertEqual(PickerKey.parse(Array("q".utf8), options: options), .quit)
        XCTAssertEqual(PickerKey.parse([0x04], options: options), .quit)
        XCTAssertEqual(PickerKey.parse([0x03], options: options), .interrupt)
    }

    func testNumbersAndInitialsChoose() {
        XCTAssertEqual(PickerKey.parse(Array("1".utf8), options: options), .choose(0))
        XCTAssertEqual(PickerKey.parse(Array("2".utf8), options: options), .choose(1))
        XCTAssertEqual(PickerKey.parse(Array("g".utf8), options: options), .choose(0))
        XCTAssertEqual(PickerKey.parse(Array("G".utf8), options: options), .choose(0))
        XCTAssertEqual(PickerKey.parse(Array("3".utf8), options: options), .other)
        XCTAssertEqual(PickerKey.parse(Array("x".utf8), options: options), .other)
        XCTAssertEqual(PickerKey.parse([], options: options), .other)
        XCTAssertEqual(PickerKey.parse(Array("jk".utf8), options: options), .other)
        XCTAssertEqual(PickerKey.parse(Array("j".utf8), options: options), .down)
        XCTAssertEqual(PickerKey.parse(Array("k".utf8), options: options), .up)
    }

    func testTypedAnswersOnALinePrompt() {
        XCTAssertEqual(PickerKey.parseAnswer("1", options: options), .choose(0))
        XCTAssertEqual(PickerKey.parseAnswer(" github ", options: options), .choose(0))
        XCTAssertEqual(PickerKey.parseAnswer("Google", options: options), .choose(1))
        XCTAssertEqual(PickerKey.parseAnswer("g", options: options), .choose(0))
        XCTAssertEqual(PickerKey.parseAnswer("quit", options: options), .quit)
        XCTAssertEqual(PickerKey.parseAnswer("Q", options: options), .quit)
        XCTAssertEqual(PickerKey.parseAnswer("", options: options), .other)
        XCTAssertEqual(PickerKey.parseAnswer("9", options: options), .other)
    }

    func testTheSelectionWrapsAtBothEnds() {
        XCTAssertEqual(PickerScreen.move(0, by: .up, count: 2), 1)
        XCTAssertEqual(PickerScreen.move(1, by: .down, count: 2), 0)
        XCTAssertEqual(PickerScreen.move(0, by: .down, count: 2), 1)
        XCTAssertEqual(PickerScreen.move(1, by: .other, count: 2), 1)
    }

    func testThePickerMarksTheChosenOption() {
        let lines = plain(PickerScreen.lines(color, options: options, selected: 1))
        XCTAssertEqual(lines, ["    GitHub", "  › Google", "  ↑↓ to move, Return to pick"])
    }
}

final class ChecklistTests: XCTestCase {
    func testEachStateReadsAsItShould() {
        let steps = [
            ChecklistStep("Signed in", state: .done, detail: "mira · GitHub"),
            ChecklistStep("App running", state: .done),
            ChecklistStep("Input Monitoring", state: .active, detail: "waiting · 0:42"),
            ChecklistStep("Capture check"),
            ChecklistStep("Start at login", state: .failed, detail: "NOT confirmed (notFound)"),
            ChecklistStep("flurry command", state: .skipped),
        ]
        XCTAssertEqual(plain(Checklist.lines(steps, style: color, frame: 0)), [
            "  ✓ Signed in             mira · GitHub",
            "  ✓ App running",
            "  ◐ Input Monitoring      waiting · 0:42",
            "  · Capture check",
            "  ✗ Start at login        NOT confirmed (notFound)",
            "  · flurry command        skipped",
        ])
    }

    func testTheSpinnerTurnsThroughFourShapes() {
        let active = ChecklistStep("Capture check", state: .active)
        let marks = (0..<5).map { plain([Checklist.line(active, style: color, frame: $0)])[0].dropFirst(2).first! }
        XCTAssertEqual(marks.map(String.init), ["◐", "◓", "◑", "◒", "◐"])
    }

    func testColoursFollowTheState() {
        let done = Checklist.line(ChecklistStep("A", state: .done, detail: "x"), style: color)
        let failed = Checklist.line(ChecklistStep("A", state: .failed, detail: "NOT x"), style: color)
        let active = Checklist.line(ChecklistStep("A", state: .active), style: color)
        XCTAssertTrue(done.contains("\u{1B}[32m✓"), "a green tick")
        XCTAssertTrue(failed.contains("\u{1B}[31m✗"), "a red cross")
        XCTAssertTrue(failed.contains("\u{1B}[31mNOT x"), "the detail in red")
        XCTAssertTrue(active.contains("38;2;255;106;61m◐"), "an ember spinner")
        XCTAssertTrue(active.contains("\u{1B}[1mA"), "a bold label")
    }

    func testPlainStyleCarriesNoEscapes() {
        let line = Checklist.line(ChecklistStep("A", state: .failed, detail: "NOT x"), style: .plain)
        XCTAssertFalse(line.contains("\u{1B}"))
        XCTAssertEqual(line, "  ✗ A                     NOT x")
    }

    func testElapsedTime() {
        XCTAssertEqual(Checklist.elapsed(0), "0:00")
        XCTAssertEqual(Checklist.elapsed(42), "0:42")
        XCTAssertEqual(Checklist.elapsed(300), "5:00")
        XCTAssertEqual(Checklist.elapsed(-3), "0:00")
    }
}

final class CompactSummaryTests: XCTestCase {
    private let rules = ModeRules()

    private func coding() -> Totals {
        var t = Totals()
        t.activeSeconds = 900; t.chars = 4000; t.deleted = 240; t.lines = 120
        return t
    }
    private func prose() -> Totals {
        var t = Totals()
        t.activeSeconds = 720; t.chars = 3000; t.deleted = 90; t.words = 880; t.cleanWords = 860
        return t
    }
    private func chat() -> Totals {
        var t = Totals()
        t.activeSeconds = 480; t.chars = 2000; t.deleted = 60; t.words = 560
        return t
    }

    private var date: Date { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 12))! }

    func testTodayShowsTheThreeFiguresThenTheModesThenTheGoal() {
        let byMode = ["coding": coding(), "prose": prose(), "chat": chat()]
        let total = byMode.values.reduce(Totals.zero, +)
        let goal = GoalStatus(goal: DailyGoal(kind: .activeMinutes, target: 60), progress: 41, streak: 24)
        let lines = plain(CompactSummary.today(style: color, date: date, totals: total, byMode: byMode, rules: rules, goal: goal))
        XCTAssertEqual(lines[0], "  Today  Sat 19 Dec")
        XCTAssertEqual(lines[1], "")
        XCTAssertTrue(lines[2].hasPrefix("  "))
        XCTAssertTrue(lines[2].contains("wpm"))
        XCTAssertTrue(lines[2].contains("%"))
        XCTAssertTrue(lines[2].contains("35m"))
        XCTAssertEqual(lines[3].split(separator: " ").map(String.init), ["speed", "accuracy", "active"])
        // Modes by active time, longest first, each with a bar and its speed and time.
        let modeLines = lines.filter { $0.hasPrefix("  Coding") || $0.hasPrefix("  Prose") || $0.hasPrefix("  Chat") }
        XCTAssertEqual(modeLines.count, 3)
        XCTAssertTrue(modeLines[0].hasPrefix("  Coding"))
        XCTAssertTrue(modeLines[0].contains("lines/min"))
        XCTAssertTrue(modeLines[0].hasSuffix("15m"))
        XCTAssertTrue(modeLines[1].hasPrefix("  Prose"))
        XCTAssertTrue(modeLines[1].hasSuffix("12m"))
        XCTAssertTrue(modeLines[2].hasSuffix("8m"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("  Goal") && $0.hasSuffix("41 of 60 min") })
        XCTAssertTrue(lines.contains("  Streak     24 days"))
        XCTAssertEqual(lines.last, "  More  flurry today --full")
        XCTAssertLessThanOrEqual(lines.map { $0.count }.max() ?? 0, 60)
    }

    func testBarsAreInTheModesColours() {
        let byMode = ["coding": coding(), "prose": prose()]
        let total = byMode.values.reduce(Totals.zero, +)
        let raw = CompactSummary.today(style: color, date: date, totals: total, byMode: byMode, rules: rules, goal: nil)
        let codingLine = raw.first { $0.contains("Coding") }!
        let proseLine = raw.first { $0.contains("Prose") }!
        XCTAssertTrue(codingLine.contains("38;2;180;75;216"), "coding is #B44BD8")
        XCTAssertTrue(proseLine.contains("38;2;59;130;246"), "prose is #3B82F6")
        XCTAssertEqual(Style.modeHex("chat"), 0xE8863A)
        XCTAssertEqual(Style.modeHex("prompting"), 0x6D5BE8)
        XCTAssertEqual(Style.modeHex("browser"), 0x1FA6B8)
        XCTAssertEqual(Style.modeHex("terminal"), 0x3FA75B)
        XCTAssertEqual(Style.modeHex("my-custom-mode"), Style.emberHex)
        // The speed is the one ember figure.
        XCTAssertTrue(raw[2].contains("38;2;255;106;61"))
    }

    func testTodayWithNoTypingSaysSoAndKeepsTheGoal() {
        let goal = GoalStatus(goal: DailyGoal(kind: .words, target: 1500), progress: 0, streak: 0)
        let lines = plain(CompactSummary.today(style: color, date: date, totals: Totals(), byMode: [:], rules: rules, goal: goal))
        XCTAssertEqual(lines[0], "  Today  Sat 19 Dec")
        XCTAssertTrue(lines.contains("  No typing yet today."))
        XCTAssertTrue(lines.contains { $0.hasPrefix("  Goal") && $0.hasSuffix("0 of 1500 words") })
        XCTAssertTrue(lines.contains("  Streak     none yet"))
    }

    func testTheWeekListsDaysWithBarsRelativeToTheBestDay() {
        let days = (13...19).map { day -> CompactSummary.Day in
            var t = prose()
            t.activeSeconds = Double(day) * 120
            return CompactSummary.Day(day: "2026-12-\(day)", totals: t, speed: day == 17 ? 84 : 42)
        }
        let total = days.reduce(Totals.zero) { $0 + $1.totals }
        let peak = Insights.PeakWindow(startHour: 11, endHour: 13, netWPM: 84, overallNetWPM: 71)
        let pairs = [CompactSummary.Pair(bigram: "th", errorRate: 0.061), CompactSummary.Pair(bigram: "he", errorRate: 0.058)]
        let raw = CompactSummary.week(style: color, from: "2026-12-13", to: "2026-12-19", totals: total, byMode: ["prose": total],
                                      days: days, peak: peak, pairs: pairs, rules: rules)
        let lines = plain(raw)
        XCTAssertEqual(lines[0], "  Last 7 days  13 to 19 Dec")
        XCTAssertEqual(lines.filter { $0.contains(" wpm  ") && $0.contains("█") }.count, 7, "one line per day")
        XCTAssertTrue(lines.contains { $0.hasPrefix("  Sun") }, "13 December 2026 is a Sunday")
        // The best day's bar is full; the others are half.
        let full = lines.first { $0.hasPrefix("  Thu") }!
        let half = lines.first { $0.hasPrefix("  Sun") }!
        XCTAssertTrue(full.contains("████████"))
        XCTAssertTrue(half.contains("████░░░░"))
        XCTAssertTrue(lines.contains("  Fastest       11:00 to 13:00, 84 wpm"))
        XCTAssertTrue(lines.contains("  Costly pairs  th 6.1%   he 5.8%"))
        XCTAssertEqual(lines.last, "  More  flurry week --full")
        XCTAssertLessThanOrEqual(lines.map { $0.count }.max() ?? 0, 60)
    }

    func testTheWeekLeavesOutFindingsItDoesNotHave() {
        var t = prose()
        t.activeSeconds = 600
        let lines = plain(CompactSummary.week(style: color, from: "2026-11-28", to: "2026-12-04", totals: t, byMode: ["prose": t],
                                              days: [CompactSummary.Day(day: "2026-12-04", totals: t, speed: 60)], peak: nil, pairs: [], rules: rules))
        XCTAssertEqual(lines[0], "  Last 7 days  28 Nov to 4 Dec")
        XCTAssertFalse(lines.contains { $0.contains("Fastest") || $0.contains("Costly") })
    }

    func testTheWeekWithoutTypingSaysSo() {
        let lines = plain(CompactSummary.week(style: color, from: "2026-12-13", to: "2026-12-19", totals: Totals(), byMode: [:], days: [], peak: nil, pairs: [], rules: rules))
        XCTAssertTrue(lines.contains("  No typing in the last 7 days."))
    }

    func testNoColourFallsBackToTheNearest256Colour() {
        let low = Style(styled: true, trueColor: false, columns: 100)
        XCTAssertEqual(low.ember("x"), "\u{1B}[38;5;209mx\u{1B}[0m")
    }
}

final class ScreenTests: XCTestCase {
    func testHelpListsTheTwoGroupsAndWhereTheRestIs() {
        let lines = plain(HelpScreen.short(color, version: "0.1.9"))
        XCTAssertTrue(lines.contains("  ■■  flurry 0.1.9"))
        XCTAssertTrue(lines.contains("  Look"))
        XCTAssertTrue(lines.contains("  Control"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("    pause 1h   stop measuring") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("  Every command   flurry help all") })
        XCTAssertTrue(lines.contains { $0.hasSuffix("flurry-boards.vercel.app/guide") })
        XCTAssertLessThanOrEqual(lines.map { $0.count }.max() ?? 0, 60)
    }

    func testHelpAllHasEveryCommandWithinTheWidth() {
        for style in [color, narrow] {
            let lines = plain(HelpScreen.all(style, version: nil))
            for group in HelpScreen.groups {
                for entry in group.entries {
                    XCTAssertTrue(lines.joined(separator: "\n").contains(String(entry.command.prefix(12))), entry.command)
                }
            }
            XCTAssertLessThanOrEqual(lines.map { $0.count }.max() ?? 0, min(style.columns, 100))
        }
        // The same commands the plain help lists.
        let help = PlainHelp.text
        for group in HelpScreen.groups { for entry in group.entries { XCTAssertTrue(help.contains(entry.command), entry.command) } }
    }

    func testTheUpdatesRowAppearsInStyledStatusOnly() {
        var screen = StatusScreen(kind: .measuring, detail: "Coding", permission: "granted", board: "not signed in", reminders: "off",
                                  version: "0.1.9", updates: "0.2.0 available: flurry update")
        let withRow = plain(screen.lines(color)).joined(separator: "\n")
        XCTAssertTrue(withRow.contains("Updates       0.2.0 available: flurry update"), withRow)
        screen.updates = nil
        XCTAssertFalse(plain(screen.lines(color)).joined(separator: "\n").contains("Updates"))
    }

    func testThePlainHelpNoLongerSaysUpdateIsNotBuilt() {
        XCTAssertFalse(PlainHelp.text.contains("Not built yet"))
        XCTAssertTrue(PlainHelp.text.contains("flurry update [check|status|on|off]"))
    }

    func testThePlainHelpTextHasNotMoved() {
        let digest = SHA256.hash(data: Data(PlainHelp.text.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, "443cf120159c4a47fe1696152d048c4dfe72ad62522379e062a0b1a21ed6748e")
    }

    func testPlainStyleDrawsNoMarksOrColour() {
        let lines = HelpScreen.short(.plain, version: "0.1.9").joined(separator: "\n")
        XCTAssertFalse(lines.contains("\u{1B}"))
        XCTAssertFalse(lines.contains("■"))
        XCTAssertTrue(lines.contains("https://flurry-boards.vercel.app/guide"))
    }

    func testTheArtIs18RowsBy37Columns() {
        XCTAssertEqual(Welcome.art.count, 18)
        XCTAssertLessThanOrEqual(Welcome.art.map(\.count).max() ?? 0, 37)
        XCTAssertEqual(Welcome.art.map(\.count).max(), 37)
    }

    func testTheTopNineRowsAreEmberFromColumn22() {
        let art = Welcome.artLines(color)
        let ember = "38;2;255;106;61", darker = "38;2;185;58;21"
        // Row 3: the snow key's `-%###…###%-` has no ember in it, then the ember key's full-brightness row.
        XCTAssertTrue(art[2].contains(ember))
        XCTAssertTrue(art[0].contains(darker), "the lifted key's top edge is dim, so the darker orange")
        for row in 9..<18 {
            XCTAssertFalse(art[row].contains(ember) || art[row].contains(darker), "row \(row + 1) is all snow")
        }
        // Snow keys' `#` are plain full-brightness characters, the others dim.
        XCTAssertTrue(art[3].hasPrefix("   ################"))
        XCTAssertTrue(art[1].contains("\u{1B}[2m............\u{1B}[0m"))
    }

    func testWideScreenPutsTheArtBesideTheWordsAndNarrowOnlyTheWords() {
        let block = Welcome.Block(version: "0.1.9", setUp: false)
        let wide = plain(Welcome.screen(color, block: block))
        XCTAssertEqual(wide.count, 20, "a blank line, the 18 rows, a blank line")
        XCTAssertTrue(wide.contains { $0.hasSuffix("    Flurry") })
        XCTAssertTrue(wide.contains { $0.hasSuffix("    Typing stats from real work") })
        XCTAssertTrue(wide.contains { $0.hasSuffix("› flurry setup     set up this Mac") })
        let narrowScreen = plain(Welcome.screen(narrow, block: block))
        XCTAssertEqual(narrowScreen[1], "  ■■")
        XCTAssertFalse(narrowScreen.joined().contains("####"))
        XCTAssertLessThanOrEqual(narrowScreen.map { $0.count }.max() ?? 0, 60)
    }

    func testTheArrowLeadsToTodayOnceSetUp() {
        let before = plain(Welcome.text(color, block: Welcome.Block(version: nil, setUp: false)))
        let after = plain(Welcome.text(color, block: Welcome.Block(version: nil, setUp: true)))
        XCTAssertTrue(before.contains("› flurry setup     set up this Mac"))
        XCTAssertTrue(after.contains("› flurry today     today at a glance"))
        XCTAssertTrue(after.contains("  flurry setup     set up, or repair"))
        XCTAssertEqual(after.firstIndex { $0.contains("flurry setup") }, after.lastIndex { $0.contains("flurry setup") })
        // No version, no version line.
        XCTAssertFalse(before.contains { $0.hasPrefix("v") })
    }

    func testSetupTopHasOnlyTheNameAndTagline() {
        let lines = Welcome.text(color, block: nil)
        XCTAssertEqual(plain(lines), ["Flurry", "Typing stats from real work"])
    }

    func testStatusWhileMeasuring() {
        let screen = StatusScreen(kind: .measuring, detail: "Coding", permission: "granted", board: "mira · synced 4m ago",
                                  reminders: "breaks 50m · fatigue · weekly", version: "0.1.9")
        XCTAssertEqual(plain(screen.lines(color)), [
            "", "  ● Measuring   Coding", "",
            "  Permission    granted", "  Board         mira · synced 4m ago",
            "  Reminders     breaks 50m · fatigue · weekly", "  Version       0.1.9", "",
        ])
        XCTAssertTrue(screen.lines(color)[1].contains("\u{1B}[32m"), "green")
    }

    func testStatusWhenItIsNotMeasuringSaysNOTAndWhatToRun() {
        let screen = StatusScreen(kind: .stopped, detail: "the app is not running", fix: "flurry open", also: "3 reminders can't arrive until it runs",
                                  permission: "granted when it last ran", board: "not signed in", reminders: "off")
        let lines = plain(screen.lines(color))
        XCTAssertEqual(lines[1], "  ○ NOT measuring   the app is not running")
        XCTAssertTrue(lines.contains("  Fix           flurry open"))
        XCTAssertTrue(lines.contains("  Also          3 reminders can't arrive until it runs"))
        XCTAssertTrue(screen.lines(color)[1].contains("\u{1B}[1;31m") || screen.lines(color)[1].contains("\u{1B}[31m"), "red")
    }

    func testPausedIsYellowNotRed() {
        let screen = StatusScreen(kind: .waiting, detail: "until 14:30", fix: "flurry resume", permission: "granted", board: "not signed in",
                                  reminders: "off", waitingTitle: "Paused")
        let raw = screen.lines(color)
        XCTAssertEqual(plain(raw)[1], "  ○ Paused   until 14:30")
        XCTAssertTrue(raw[1].contains("\u{1B}[33m"))
        XCTAssertFalse(raw[1].contains("\u{1B}[31m"))
    }

    func testAnErrorIsOneBoldRedLineAndAFix() {
        let raw = ErrorScreen.lines(color, message: "Not signed in yet.", fix: "flurry board signin")
        XCTAssertEqual(plain(raw), ["  ✗ Not signed in yet.", "  Fix   flurry board signin"])
        XCTAssertTrue(raw[0].contains("\u{1B}[1m") && raw[0].contains("\u{1B}[31m"))
        XCTAssertEqual(plain(ErrorScreen.lines(color, message: "Bad duration", example: "flurry pause 1h")), ["  ✗ Bad duration", "  Try   flurry pause 1h"])
        XCTAssertEqual(plain(ErrorScreen.lines(color, message: "Something broke")), ["  ✗ Something broke"])
    }

    func testTheVoiceBoardShowsMinutesAndDictationsAndNoWaitingList() {
        let you = BoardsCache.You(handle: "mira", value: nil, activeMinutes: 12, hidden: false, ranked: false, rank: nil, reason: "no dictations in the period")
        let view = BoardsCache.View(week: "2026-W52", mode: "all", metric: "voice_saved", rows: [
            .init(rank: 1, handle: "okafor", value: 8.7, activeMinutes: 0, dictations: 22),
            .init(rank: 2, handle: "jun", value: 0.2, activeMinutes: 40, dictations: 1, measured: true),
        ], you: you, waiting: [.init(handle: "renko", activeMinutes: 0.4)])
        let cache = BoardsCache(fetchedAt: Date(), handle: "mira", hidden: false, week: "2026-W52",
                                boards: [.init(code: "global", name: "Global", views: [view])])
        let lines = plain(BoardScreen.lines(color, cache: cache, metric: "voice_saved", serverLink: nil))
        XCTAssertTrue(lines.contains("  Global  this week · voice, by time saved"), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains { $0.contains("okafor") && $0.contains("≈ 8.7 min saved") && $0.contains("22 dictations") }, lines.joined(separator: "\n"))
        // Jun's words were counted, so the figure carries no "≈".
        XCTAssertTrue(lines.contains { $0.contains("jun") && $0.contains("1 dictation") && !$0.contains("1 dictations") && $0.contains("0.2 min saved") && !$0.contains("≈") })
        XCTAssertFalse(lines.contains { $0.contains("renko") || $0.contains("Not ranked yet") })
        XCTAssertTrue(lines.contains { $0.contains("You are not on it yet this week: no dictations in the period.") })
    }

    func testBoardRowsAreStyledByRankAndMarkYou() {
        let you = BoardsCache.You(handle: "mira", value: 71.3, activeMinutes: 62, hidden: false, ranked: true, rank: 3, reason: nil)
        let view = BoardsCache.View(week: "2026-W51", mode: "all", metric: "speed", rows: [
            .init(rank: 1, handle: "okafor", value: 82.4, activeMinutes: 192),
            .init(rank: 2, handle: "jun", value: 77.0, activeMinutes: 340),
            .init(rank: 3, handle: "mira", value: 71.3, activeMinutes: 62),
        ], you: you, waiting: [.init(handle: "renko", activeMinutes: 0.4)])
        let cache = BoardsCache(fetchedAt: Date(), handle: "mira", hidden: false, week: "2026-W51",
                                boards: [.init(code: "global", name: "Global board", views: [view])])
        let raw = BoardScreen.lines(color, cache: cache, serverLink: "flurry-boards.vercel.app")
        let lines = plain(raw)
        XCTAssertTrue(lines.contains("  Global board  this week · speed"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("   1  okafor") && $0.contains("82.4 wpm") && $0.hasSuffix("3h 12m") })
        XCTAssertTrue(lines.contains { $0.contains("mira  ‹ you") && $0.contains("71.3 wpm") })
        XCTAssertTrue(lines.contains("  Not ranked yet"))
        XCTAssertTrue(lines.contains { $0.contains("renko") && $0.hasSuffix("0.4 of 1 min") })
        XCTAssertTrue(lines.contains("  Full board  flurry-boards.vercel.app"))
        XCTAssertTrue(raw.first { $0.contains("okafor") }!.contains("38;2;255;106;61"), "rank 1 in ember")
        XCTAssertTrue(raw.first { $0.contains("mira") }!.contains("38;2;255;106;61"), "your row in ember")
        XCTAssertTrue(raw.first { $0.contains("jun") }!.contains("\u{1B}[1m"), "rank 2 bold")
    }

    func testLinksLoseTheirSchemeOnATerminalOnly() {
        XCTAssertEqual(plain([color.link("/privacy")]), ["flurry-boards.vercel.app/privacy"])
        XCTAssertTrue(color.link("/privacy").contains("4m"), "underlined")
        XCTAssertEqual(Style.plain.link("/privacy"), "https://flurry-boards.vercel.app/privacy")
    }
}
