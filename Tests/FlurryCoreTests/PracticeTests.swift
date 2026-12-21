import XCTest
@testable import FlurryCore

final class PracticeTests: XCTestCase {
    private let vocabulary = DrillBuilder.vocabulary(fromWordList: """
    the
    then
    other
    there
    think
    though
    bath
    path
    month
    width
    Thomas
    a
    it
    cat
    dog
    extraordinarily
    don't
    """)

    /// Practice happens in Flurry's own window. Capture leaves that window out by default, so
    /// practice typing can never land in the real-work numbers.
    func testFlurrysOwnWindowsAreExcludedFromCapture() {
        XCTAssertTrue(ModeRules.defaultExcluded.contains(ModeRules.ownBundleID))
        XCTAssertEqual(ModeRules().resolve(bundleID: ModeRules.ownBundleID), .excluded)
        // The bundle's identifier is written with a capital K in Info.plist.
        XCTAssertEqual(ModeRules().resolve(bundleID: "app.flurry.Flurry"), .excluded)
    }

    func testVocabularyKeepsLowercaseWordsOfThreeToEightLetters() {
        XCTAssertEqual(vocabulary, ["the", "then", "other", "there", "think", "though", "bath", "path", "month", "width", "cat", "dog"])
    }

    func testDrillHasEightWordsWithThePairAndIsRepeatable() {
        let drill = DrillBuilder.drill(pair: "th", vocabulary: vocabulary, seed: 7)
        XCTAssertEqual(drill.words.count, 8)
        XCTAssertTrue(drill.words.allSatisfy { $0.contains("th") })
        XCTAssertEqual(Set(drill.words).count, 8, "no word twice")
        XCTAssertFalse(drill.usesPatterns)
        XCTAssertEqual(drill, DrillBuilder.drill(pair: "th", vocabulary: vocabulary, seed: 7))
        XCTAssertNotEqual(drill.words, DrillBuilder.drill(pair: "th", vocabulary: vocabulary, seed: 8).words)
        XCTAssertEqual(drill.text.split(separator: " ").count, 8)
    }

    func testDrillFallsBackToPatternsWithoutAWordList() {
        let drill = DrillBuilder.drill(pair: "qz", vocabulary: [], seed: 1)
        XCTAssertEqual(drill.words.count, 8)
        XCTAssertTrue(drill.usesPatterns)
        XCTAssertTrue(drill.words.allSatisfy { $0.contains("qz") })
        XCTAssertEqual(drill, DrillBuilder.drill(pair: "qz", vocabulary: [], seed: 1))
        // A missing file gives an empty vocabulary, not an error.
        XCTAssertEqual(DrillBuilder.systemVocabulary(path: "/nonexistent/words"), [])
    }

    func testDrillFillsWithPatternsWhenTheListHasTooFewWords() {
        let drill = DrillBuilder.drill(pair: "at", vocabulary: vocabulary, seed: 3)   // bath, path, cat
        XCTAssertEqual(drill.words.count, 8)
        XCTAssertTrue(drill.usesPatterns)
        XCTAssertEqual(Set(drill.words.prefix(3)), ["bath", "path", "cat"])
        XCTAssertTrue(drill.words.allSatisfy { $0.contains("at") })
    }

    func testPairsToPractiseFollowTheCostliestPairsFilter() {
        let rows: [(bigram: String, stat: BigramStat)] = [
            ("th", BigramStat(count: 40, errors: 4, costSeconds: 9)),
            ("é ", BigramStat(count: 40, errors: 4, costSeconds: 8)),      // not two plain letters
            ("he", BigramStat(count: 4, errors: 2, costSeconds: 7)),       // too few uses
            ("in", BigramStat(count: 40, errors: 0, costSeconds: 0)),      // no errors
            ("er", BigramStat(count: 9, errors: 1, costSeconds: 6)), ("on", BigramStat(count: 9, errors: 1, costSeconds: 5)),
            ("an", BigramStat(count: 9, errors: 1, costSeconds: 4)), ("re", BigramStat(count: 9, errors: 1, costSeconds: 3)),
            ("nd", BigramStat(count: 9, errors: 1, costSeconds: 2)),
        ]
        XCTAssertEqual(DrillBuilder.pairs(from: rows).map(\.bigram), ["th", "er", "on", "an", "re"])
    }

    func testScorerCountsMatchesByPosition() {
        let score = DrillScorer.score(target: "the path", attempt: "thr pa", seconds: 6)
        XCTAssertEqual(score.typed, 6)
        XCTAssertEqual(score.correct, 5)
        XCTAssertEqual(score.wrongPositions, [2])
        XCTAssertEqual(score.accuracy!, 5.0 / 6, accuracy: 1e-9)
        XCTAssertEqual(score.wpm!, 12, accuracy: 1e-9)   // 6 characters ÷ 5 in a tenth of a minute
        XCTAssertFalse(score.isComplete)
    }

    func testScorerEdges() {
        let empty = DrillScorer.score(target: "the", attempt: "", seconds: 0)
        XCTAssertNil(empty.wpm)
        XCTAssertNil(empty.accuracy)
        XCTAssertFalse(empty.isComplete)
        // Under a second in, speed is not shown.
        XCTAssertNil(DrillScorer.score(target: "the", attempt: "t", seconds: 0.4).wpm)
        // Typing past the end is ignored; the line is complete, right or wrong.
        let over = DrillScorer.score(target: "the", attempt: "thxyz", seconds: 2)
        XCTAssertEqual(over.typed, 3)
        XCTAssertEqual(over.wrongPositions, [2])
        XCTAssertTrue(over.isComplete)
        XCTAssertFalse(DrillScorer.score(target: "", attempt: "", seconds: 1).isComplete)
    }

    func testNewErrorsCountsOnlyAddedCharacters() {
        XCTAssertEqual(DrillScorer.newErrors(target: "the path", attempt: "thr", previousLength: 2), 1)
        XCTAssertEqual(DrillScorer.newErrors(target: "the path", attempt: "thr", previousLength: 3), 0)
        XCTAssertEqual(DrillScorer.newErrors(target: "the path", attempt: "th", previousLength: 3), 0, "deleting adds no error")
        XCTAssertEqual(DrillScorer.newErrors(target: "the", attempt: "xxxxx", previousLength: 0), 3, "nothing past the end counts")
    }

    func testPracticeStat() {
        let stat = PracticeStat(drills: 2, chars: 100, errors: 5, seconds: 30)
        XCTAssertEqual(stat.wpm!, 40, accuracy: 1e-9)
        XCTAssertEqual(stat.accuracy!, 0.95, accuracy: 1e-9)
        XCTAssertNil(PracticeStat().wpm)
        XCTAssertNil(PracticeStat().accuracy)
    }

    private func transfer(before: BigramStat, since: BigramStat) -> PracticeTransfer {
        PracticeTransfer(pair: "th", firstPracticeDay: "2026-12-01", practice: PracticeStat(drills: 3), before: before, since: since)
    }

    func testTransferDrawsNoConclusionUnderFiftyUses() {
        XCTAssertEqual(transfer(before: BigramStat(count: 49, errors: 10), since: BigramStat(count: 500, errors: 1)).reading, .notEnoughUses)
        XCTAssertEqual(transfer(before: BigramStat(count: 500, errors: 10), since: BigramStat(count: 49, errors: 0)).reading, .notEnoughUses)
        XCTAssertEqual(transfer(before: BigramStat(), since: BigramStat()).reading, .notEnoughUses)
    }

    func testTransferComparesRatesWithEnoughUses() {
        XCTAssertEqual(transfer(before: BigramStat(count: 50, errors: 5), since: BigramStat(count: 50, errors: 2)).reading, .lower)
        XCTAssertEqual(transfer(before: BigramStat(count: 100, errors: 2), since: BigramStat(count: 100, errors: 5)).reading, .higher)
        XCTAssertEqual(transfer(before: BigramStat(count: 100, errors: 5), since: BigramStat(count: 200, errors: 10)).reading, .same)
    }

    func testTransferWindows() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let windows = try XCTUnwrap(PracticeTransfer.windows(firstDay: "2026-12-03", today: "2026-12-10", calendar: calendar))
        XCTAssertEqual(windows.before, DayRange(from: "2026-11-26", to: "2026-12-02"))
        XCTAssertEqual(windows.since, DayRange(from: "2026-12-04", to: "2026-12-10"))
        // On the day of the first practice there is no "since" yet.
        XCTAssertNil(try XCTUnwrap(PracticeTransfer.windows(firstDay: "2026-12-10", today: "2026-12-10", calendar: calendar)).since)
        XCTAssertNil(PracticeTransfer.windows(firstDay: "garbage", today: "2026-12-10", calendar: calendar))
    }

    // MARK: - A line typed key by key

    func testAnAttemptCountsEverySlipIncludingCorrectedOnes() {
        let start = Date(timeIntervalSince1970: 1_000)
        var attempt = DrillAttempt(target: "the")
        attempt.type("t", at: start)
        attempt.type("x", at: start.addingTimeInterval(1))
        attempt.backspace()
        attempt.type("h", at: start.addingTimeInterval(2))
        XCTAssertFalse(attempt.isComplete)
        attempt.type("e", at: start.addingTimeInterval(3))
        XCTAssertTrue(attempt.isComplete)
        // Past the end nothing counts, and a finished line cannot be edited.
        attempt.type("z", at: start.addingTimeInterval(4))
        attempt.backspace()
        XCTAssertEqual(attempt.typed, Array("the"))
        XCTAssertEqual(attempt.stat(at: start.addingTimeInterval(3)), PracticeStat(drills: 1, chars: 4, errors: 1, seconds: 3))
        XCTAssertEqual(attempt.score(at: start.addingTimeInterval(3)).wrongPositions, [])
    }

    func testAPracticeHoldAppliesOnlyToItsAppAndRunsOut() {
        let now = Date(timeIntervalSince1970: 1_000)
        let hold = PracticeHold(until: now.addingTimeInterval(10), bundleID: "com.apple.Terminal")
        XCTAssertTrue(hold.applies(frontmost: "com.apple.terminal", at: now))
        XCTAssertFalse(hold.applies(frontmost: "com.apple.Safari", at: now))
        XCTAssertFalse(hold.applies(frontmost: nil, at: now))
        XCTAssertFalse(hold.applies(frontmost: "com.apple.Terminal", at: now.addingTimeInterval(10)))
        XCTAssertTrue(PracticeHold(until: now.addingTimeInterval(10), bundleID: nil).applies(frontmost: "com.apple.Safari", at: now))

        var settings = UserSettings()
        XCTAssertFalse(settings.holdsPractice(frontmost: "com.apple.Terminal", at: now))
        settings.practiceHold = hold
        XCTAssertTrue(settings.holdsPractice(frontmost: "com.apple.Terminal", at: now))
        let decoded = try! JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.practiceHold, hold)
        // Settings written before this field existed still load.
        XCTAssertNil(try! JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8)).practiceHold)
    }

    // MARK: - Everyday words first

    func testEverydayWordsAreUsableAndUnique() {
        XCTAssertGreaterThan(CommonWords.all.count, 1500)
        XCTAssertEqual(Set(CommonWords.all).count, CommonWords.all.count)
        XCTAssertEqual(DrillBuilder.vocabulary(fromWordList: CommonWords.all.joined(separator: "\n")), CommonWords.all)
    }

    func testADrillPrefersEverydayWordsAndFillsFromTheWordList() {
        let obscure = ["athymy", "thocht", "thewness", "theroid", "unthrob", "kithless", "sowlth", "gothite", "barth"]
        let full = DrillBuilder.drill(pair: "th", vocabulary: obscure, common: CommonWords.all, seed: 4)
        XCTAssertEqual(full.words.count, DrillBuilder.wordsPerLine)
        XCTAssertTrue(full.words.allSatisfy { CommonWords.all.contains($0) && $0.contains("th") }, "\(full.words)")
        XCTAssertFalse(full.usesPatterns)
        XCTAssertEqual(full, DrillBuilder.drill(pair: "th", vocabulary: obscure, common: CommonWords.all, seed: 4))

        // Three everyday words: they are all used, the word list fills the line, and no word repeats.
        let short = DrillBuilder.drill(pair: "th", vocabulary: obscure + ["the"], common: ["the", "that", "with", "cat"], seed: 4)
        XCTAssertEqual(Set(short.words.prefix(3)), ["the", "that", "with"])
        XCTAssertEqual(Set(short.words).count, DrillBuilder.wordsPerLine)
        XCTAssertFalse(short.usesPatterns)
    }
}
