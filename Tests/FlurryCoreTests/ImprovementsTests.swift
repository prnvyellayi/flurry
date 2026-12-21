import XCTest
@testable import FlurryCore

final class ImprovementsTests: XCTestCase {
    // MARK: Builders

    private func totals(active: Double, chars: Int, deleted: Int, words: Int, correction: Double = 0) -> Totals {
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.words = words
        t.cleanWords = words
        t.correctionSeconds = correction
        return t
    }

    /// 90% accurate and 20 wpm over 30 minutes.
    private var worse: Totals { totals(active: 1800, chars: 3000, deleted: 300, words: 600, correction: 120) }
    /// 97% accurate and 30 wpm over 30 minutes.
    private var better: Totals { totals(active: 1800, chars: 3000, deleted: 90, words: 900, correction: 40) }

    private func input(
        pairs: [(bigram: String, stat: BigramStat)] = [], modes: [ImprovementInputs.ModeFigures] = [],
        recent: Totals = .zero, previous: Totals = .zero
    ) -> ImprovementInputs {
        ImprovementInputs(daysWithData: 10, pairs: pairs, modes: modes, recent: recent, previous: previous)
    }

    private func pair(_ name: String, count: Int = 240, errors: Int = 14, cost: Double = 38) -> (bigram: String, stat: BigramStat) {
        (bigram: name, stat: BigramStat(count: count, errors: errors, costSeconds: cost, intervalSeconds: 0))
    }

    private func mode(_ name: String, code: Bool = false, recent: Totals, previous: Totals) -> ImprovementInputs.ModeFigures {
        ImprovementInputs.ModeFigures(id: name.lowercased(), name: name, isCode: code, recent: recent, previous: previous)
    }

    // MARK: Gate

    func testTooFewDaysOfDataSaysNothing() {
        var i = input(pairs: [pair("th")], recent: worse, previous: better)
        i.daysWithData = Improvements.minimumDaysWithData - 1
        XCTAssertEqual(Improvements.findings(i), [])
        i.daysWithData = Improvements.minimumDaysWithData
        XCTAssertFalse(Improvements.findings(i).isEmpty)
    }

    // MARK: Letter pairs

    func testPairAppearsWithItsFigures() throws {
        let found = try XCTUnwrap(Improvements.letterPairs(input(pairs: [pair("th"), pair("er", count: 100, errors: 5, cost: 20)])))
        XCTAssertEqual(found.kind, .letterPairs)
        XCTAssertEqual(found.title, "th costs you the most time")
        XCTAssertTrue(found.evidence.contains("th: 5.8% of 240 uses, 38s lost in the last 7 days"), found.evidence)
        XCTAssertTrue(found.evidence.contains("er: 5.0% of 100 uses, 20s lost"), found.evidence)
        XCTAssertEqual(found.action, .practice(pair: "th"))
        XCTAssertEqual(found.action?.label, "Practise th")
        XCTAssertEqual(found.estimatedSecondsLost, 38)
    }

    func testPairBelowEachMinimumIsAbsent() {
        XCTAssertNil(Improvements.letterPairs(input(pairs: [pair("th", count: Improvements.minimumPairUses - 1)])))
        XCTAssertNil(Improvements.letterPairs(input(pairs: [pair("th", errors: Improvements.minimumPairErrors - 1)])))
        XCTAssertNil(Improvements.letterPairs(input(pairs: [pair("th", cost: Improvements.minimumPairSecondsLost - 0.5)])))
        XCTAssertNotNil(Improvements.letterPairs(input(pairs: [pair("th", count: Improvements.minimumPairUses, errors: Improvements.minimumPairErrors, cost: Improvements.minimumPairSecondsLost)])))
        XCTAssertNil(Improvements.letterPairs(input(pairs: [pair("t,")])), "only plain letter pairs can be drilled")
    }

    func testPairSkipsAnUnusablePairForTheNextOne() throws {
        let found = try XCTUnwrap(Improvements.letterPairs(input(pairs: [pair(" t", cost: 90), pair("er")])))
        XCTAssertEqual(found.action, .practice(pair: "er"))
    }

    // MARK: Accuracy

    func testAccuracyDropAppearsWithBothFigures() throws {
        let found = try XCTUnwrap(Improvements.accuracy(input(recent: worse, previous: better)))
        XCTAssertEqual(found.kind, .accuracy)
        XCTAssertEqual(found.title, "Accuracy is down")
        XCTAssertTrue(found.evidence.contains("90.0% in the last 7 days, 97.0% in the 7 days before"), found.evidence)
        XCTAssertTrue(found.evidence.contains("7.0 points"), found.evidence)
        XCTAssertTrue(found.evidence.contains("3000 and 3000 characters"), found.evidence)
        XCTAssertNotNil(found.estimatedSecondsLost)
        XCTAssertGreaterThan(found.estimatedSecondsLost ?? 0, 0)
    }

    func testAccuracyAbsentBelowItsMinimums() {
        // 1.0 point lower, under the 1.5 point minimum.
        let small = totals(active: 1800, chars: 3000, deleted: 120, words: 600)
        let base = totals(active: 1800, chars: 3000, deleted: 90, words: 600)
        XCTAssertNil(Improvements.accuracy(input(recent: small, previous: base)))
        // The same drop with too few characters.
        let few = totals(active: 1800, chars: Improvements.minimumAccuracyChars - 1, deleted: 300, words: 600)
        XCTAssertNil(Improvements.accuracy(input(recent: few, previous: better)))
        XCTAssertNil(Improvements.accuracy(input(recent: worse, previous: totals(active: 1800, chars: 1999, deleted: 10, words: 600))))
    }

    func testAccuracyDropInOneKindOfTypingNamesIt() throws {
        let coding = mode("Coding", code: true, recent: worse, previous: better)
        let prose = mode("Prose", recent: better, previous: better)
        // Overall is down 3.5 points; coding alone is down 7.
        let found = try XCTUnwrap(Improvements.accuracy(input(
            modes: [coding, prose], recent: totals(active: 3600, chars: 6000, deleted: 390, words: 1500),
            previous: totals(active: 3600, chars: 6000, deleted: 180, words: 1800)
        )))
        XCTAssertEqual(found.title, "Accuracy is down in Coding")
        XCTAssertEqual(found.id, "accuracy-coding")
    }

    // MARK: Speed

    func testSpeedDropInAModeAppears() throws {
        let found = try XCTUnwrap(Improvements.speed(input(modes: [mode("Prose", recent: worse, previous: better)])))
        XCTAssertEqual(found.title, "You are typing slower in Prose")
        XCTAssertTrue(found.evidence.contains("20 wpm in the last 7 days, 30 wpm in the 7 days before (33% slower"), found.evidence)
        XCTAssertTrue(found.evidence.contains("30m and 30m of active typing"), found.evidence)
        // 30 minutes at 20 wpm for what would have taken 20 minutes at 30 wpm: 10 minutes.
        XCTAssertEqual(found.estimatedSecondsLost ?? 0, 600, accuracy: 1e-6)
    }

    func testSpeedInCodeIsInLinesPerMinute() throws {
        var recent = worse, previous = better
        recent.lines = 60   // 2 lines/min
        previous.lines = 90 // 3 lines/min
        let found = try XCTUnwrap(Improvements.speed(input(modes: [mode("Coding", code: true, recent: recent, previous: previous)])))
        XCTAssertTrue(found.evidence.contains("2.0 lines/min in the last 7 days, 3.0 lines/min"), found.evidence)
    }

    func testSpeedAbsentBelowItsMinimums() {
        // 5% slower only.
        let slight = totals(active: 1800, chars: 3000, deleted: 90, words: 855)
        XCTAssertNil(Improvements.speed(input(modes: [mode("Prose", recent: slight, previous: better)])))
        // Under 20 minutes of typing in a week.
        var short = worse
        short.activeSeconds = Improvements.minimumSpeedSeconds - 1
        XCTAssertNil(Improvements.speed(input(modes: [mode("Prose", recent: short, previous: better)])))
        XCTAssertNil(Improvements.speed(input(modes: [mode("Prose", recent: worse, previous: short)])))
    }

    // MARK: Time of day

    private func hours(badWordsPerHour: Int = 200, badDeleted: Int = 225) -> [Int: Totals] {
        var byHour: [Int: Totals] = [:]
        for h in [9, 10, 11] { byHour[h] = totals(active: 1200, chars: 1500, deleted: 75, words: 300, correction: 30) }
        for h in [15, 16] { byHour[h] = totals(active: 1200, chars: 1500, deleted: badDeleted, words: badWordsPerHour, correction: 90) }
        return byHour
    }

    func testWeakHourBandAppears() throws {
        let i = ImprovementInputs(hourly: hours(), hourlyDays: 12)
        let found = try XCTUnwrap(Improvements.timeOfDay(i))
        XCTAssertEqual(found.title, "Your typing is weakest between 15:00 and 17:00")
        XCTAssertTrue(found.evidence.contains("10 wpm against your usual 13"), found.evidence)
        XCTAssertTrue(found.evidence.contains("85.0% accurate against your usual 91.0%"), found.evidence)
        XCTAssertTrue(found.evidence.contains("on 12 days"), found.evidence)
        XCTAssertGreaterThan(found.estimatedSecondsLost ?? 0, 0)
    }

    func testTimeOfDayAbsentBelowItsMinimums() {
        XCTAssertNil(Improvements.timeOfDay(ImprovementInputs(hourly: hours(), hourlyDays: Improvements.minimumHourDays - 1)))
        // The bad band is as good as the rest.
        XCTAssertNil(Improvements.timeOfDay(ImprovementInputs(hourly: hours(badWordsPerHour: 300, badDeleted: 75), hourlyDays: 12)))
        // Too little typing in the band: 20 minutes across both hours.
        var thin = hours()
        for h in [15, 16] { thin[h]!.activeSeconds = 500 }
        XCTAssertNil(Improvements.timeOfDay(ImprovementInputs(hourly: thin, hourlyDays: 12)))
    }

    func testTimeOfDayWithOnlyAnAccuracyGapSaysSoAlone() throws {
        let found = try XCTUnwrap(Improvements.timeOfDay(ImprovementInputs(hourly: hours(badWordsPerHour: 300, badDeleted: 225), hourlyDays: 12)))
        XCTAssertTrue(found.evidence.contains("accurate against"))
        XCTAssertFalse(found.evidence.contains("wpm against"))
    }

    // MARK: Shortcuts

    func testShortcutsAppearFromTenRuns() throws {
        var t = Totals()
        t.chars = 1000
        t.arrowRuns = 7
        t.arrowRunKeys = 61
        t.deleteRuns = 3
        t.deleteRunKeys = 22
        let found = try XCTUnwrap(Improvements.shortcuts(input(recent: t)))
        XCTAssertTrue(found.evidence.contains("7 long arrow runs (61 presses) and 3 long delete runs (22 presses) in the last 7 days"), found.evidence)
        XCTAssertEqual(found.action, .shortcuts)
        XCTAssertNil(found.estimatedSecondsLost)
        t.deleteRuns = 2
        XCTAssertNil(Improvements.shortcuts(input(recent: t)), "nine runs is under the minimum")
    }

    // MARK: Consistency

    private func goalDays(_ progress: [Int]) -> [(day: String, progress: Int)] {
        progress.enumerated().map { (day: "2026-12-\(String(format: "%02d", 15 + $0.offset))", progress: $0.element) }
    }

    func testMissedGoalDaysAppear() throws {
        var i = input()
        i.goal = DailyGoal(kind: .activeMinutes, target: 60)
        i.goalDays = goalDays([10, 0, 70, 20, 65, 5])
        let found = try XCTUnwrap(Improvements.consistency(i))
        XCTAssertEqual(found.kind, .missedGoal)
        XCTAssertEqual(found.title, "The daily goal was missed on 4 of 6 days")
        XCTAssertTrue(found.evidence.contains("Goal: 60 active minutes"), found.evidence)
        XCTAssertTrue(found.evidence.contains("10, 0, 70, 20, 65, 5"), found.evidence)
        XCTAssertEqual(found.action, .changeGoal)

        i.goalDays = goalDays([10, 0, 70, 80, 65, 5])
        XCTAssertEqual(try XCTUnwrap(Improvements.consistency(i)).title, "The daily goal was missed on 3 of 6 days")
        i.goalDays = goalDays([10, 61, 70, 80, 65, 5])
        XCTAssertNil(Improvements.consistency(i), "two misses is under the minimum")
    }

    func testNoGoalIsSuggestedOnlyToSomeoneWhoTypesMostDays() throws {
        var i = input()
        i.daysWithData = Improvements.minimumDaysForGoalSuggestion
        let found = try XCTUnwrap(Improvements.consistency(i))
        XCTAssertEqual(found.kind, .noGoal)
        XCTAssertTrue(found.evidence.contains("5 of the last 14 days"), found.evidence)
        XCTAssertEqual(found.action, .setGoal)
        XCTAssertEqual(found.action?.label, "Set a goal")
        i.daysWithData = Improvements.minimumDaysForGoalSuggestion - 1
        XCTAssertNil(Improvements.consistency(i))
        // With a goal set, there is nothing to suggest.
        i.daysWithData = 14
        i.goal = DailyGoal(kind: .words, target: 500)
        i.goalDays = goalDays([600, 600, 600, 600, 600, 600])
        XCTAssertNil(Improvements.consistency(i))
    }

    // MARK: Fatigue

    private static let base = Date(timeIntervalSince1970: 1_765_000_000)

    /// One hour of typing in bursts, as ten-minute windows of 300 characters. When `tires`, the last
    /// two windows are a third slower and carry far more deletes.
    private func session(day: Int, tires: Bool) -> [BurstRecord] {
        var bursts: [BurstRecord] = []
        for window in 0..<6 {
            let late = tires && window >= 4
            for part in 0..<2 {
                bursts.append(BurstRecord(
                    start: Self.base.addingTimeInterval(Double(day) * 86_400 + Double(window) * 600 + Double(part) * 300),
                    day: "d\(day)", duration: 120, modeID: "prose", chars: late ? 100 : 150, deleted: late ? 15 : 5,
                    words: 20, cleanWords: 20, cleanChars: 100
                ))
            }
        }
        return bursts
    }

    private func fatigueInput(tired: Int, steady: Int, nudge: Bool = false) -> ImprovementInputs {
        var bursts: [BurstRecord] = []
        for d in 0..<tired { bursts += session(day: d, tires: true) }
        for d in tired..<(tired + steady) { bursts += session(day: d, tires: false) }
        var i = input()
        i.bursts = bursts
        i.fatigueNudgesOn = nudge
        return i
    }

    func testFatigueAppearsWhenMostLongSessionsTire() throws {
        let found = try XCTUnwrap(Improvements.fatigue(fatigueInput(tired: 3, steady: 1)))
        XCTAssertEqual(found.kind, .fatigue)
        XCTAssertTrue(found.evidence.contains("In 3 of 4 long sessions in the last 14 days"), found.evidence)
        XCTAssertTrue(found.evidence.contains("33% slower"), found.evidence)
        XCTAssertEqual(found.action, .turnOnFatigueNudge)
        XCTAssertEqual(found.action?.label, "Turn on the fatigue nudge")
    }

    func testFatigueWithTheNudgeAlreadyOnOffersNoSwitch() throws {
        let found = try XCTUnwrap(Improvements.fatigue(fatigueInput(tired: 3, steady: 1, nudge: true)))
        XCTAssertNil(found.action)
        XCTAssertTrue(found.advice.contains("is on"))
    }

    func testFatigueAbsentBelowItsMinimums() {
        XCTAssertNil(Improvements.fatigue(fatigueInput(tired: 2, steady: 2)), "two tired sessions of four")
        XCTAssertNil(Improvements.fatigue(fatigueInput(tired: 3, steady: 0)), "three long sessions are under four")
        XCTAssertNil(Improvements.fatigue(fatigueInput(tired: 3, steady: 4)), "three of seven is under half")
        XCTAssertNotNil(Improvements.fatigue(fatigueInput(tired: 3, steady: 3)), "three of six is half")
    }

    func testShortSessionsAreNotJudged() {
        var i = input()
        // Windows of 100 characters are too small to keep.
        i.bursts = (0..<5).flatMap { d in session(day: d, tires: true).map { b -> BurstRecord in
            var small = b
            small.chars = 50
            return small
        } }
        XCTAssertNil(Improvements.fatigue(i))
    }

    // MARK: Ordering and cap

    private func everything() -> ImprovementInputs {
        var i = fatigueInput(tired: 4, steady: 0)
        i.pairs = [pair("th", cost: 38)]
        i.modes = [mode("Prose", recent: worse, previous: better)]
        i.recent = worse
        i.previous = better
        i.recent.arrowRuns = 12
        i.recent.arrowRunKeys = 90
        i.hourly = hours()
        i.hourlyDays = 12
        i.goal = DailyGoal(kind: .activeMinutes, target: 60)
        i.goalDays = goalDays([0, 0, 0, 0, 0, 0])
        i.daysWithData = 14
        return i
    }

    func testEveryKindCanAppearAndNoMoreThanFiveAreShown() throws {
        let i = everything()
        XCTAssertNotNil(Improvements.letterPairs(i))
        XCTAssertNotNil(Improvements.accuracy(i))
        XCTAssertNotNil(Improvements.speed(i))
        XCTAssertNotNil(Improvements.timeOfDay(i))
        XCTAssertNotNil(Improvements.shortcuts(i))
        XCTAssertNotNil(Improvements.consistency(i))
        XCTAssertNotNil(Improvements.fatigue(i))
        let found = Improvements.findings(i)
        XCTAssertEqual(found.count, Improvements.maximumFindings)
        XCTAssertEqual(Set(found.map(\.id)).count, found.count)
    }

    func testOrderIsEstimatedSecondsLostThenSizeOfTheDrop() {
        let found = Improvements.findings(everything())
        let withEstimate = found.filter { $0.estimatedSecondsLost != nil }
        let without = found.filter { $0.estimatedSecondsLost == nil }
        XCTAssertEqual(found.map(\.id), (withEstimate + without).map(\.id), "findings with a time estimate come first")
        let seconds = withEstimate.compactMap(\.estimatedSecondsLost)
        XCTAssertEqual(seconds, seconds.sorted(by: >))
        XCTAssertEqual(without.map(\.size), without.map(\.size).sorted(by: >))
    }

    func testCapKeepsTheCostliestFive() {
        // Seconds lost: speed 600, time of day about 146, accuracy 84, pair 38. Then, with no estimate,
        // by size of the drop: the missed goal (all 6 days), fatigue (33%), shortcuts (under 3%).
        let found = Improvements.findings(everything())
        XCTAssertEqual(found.map(\.kind), [.speed, .timeOfDay, .accuracy, .letterPairs, .missedGoal])
    }

    func testNothingIsInventedFromNothing() {
        XCTAssertEqual(Improvements.findings(ImprovementInputs(daysWithData: 14)).map(\.kind), [.noGoal])
        var i = ImprovementInputs(daysWithData: 14)
        i.goal = DailyGoal(kind: .words, target: 100)
        XCTAssertEqual(Improvements.findings(i), [])
    }

    // MARK: Honesty

    func testNoFindingPromisesAnything() {
        let all = Improvements.findings(everything()) + [
            Improvements.timeOfDay(everything()), Improvements.fatigue(everything()), Improvements.consistency(everything()),
        ].compactMap { $0 }
        for item in all {
            let advice = item.advice.lowercased()
            for word in ["will improve", "guarantee", "will make you", "proven", "will fix"] {
                XCTAssertFalse(advice.contains(word), "\(item.kind): \(item.advice)")
            }
            XCTAssertFalse(item.evidence.isEmpty)
            XCTAssertTrue(item.evidence.contains { $0.isNumber }, "\(item.kind) states no figure: \(item.evidence)")
        }
    }
}
