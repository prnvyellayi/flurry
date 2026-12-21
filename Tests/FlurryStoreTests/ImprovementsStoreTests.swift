import XCTest
import FlurryCore
@testable import FlurryStore

final class ImprovementsStoreTests: XCTestCase {
    private var directory: URL!
    private let calendar = Calendar.current

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("flurry-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() throws -> Store {
        try Store(url: directory.appendingPathComponent("test.sqlite"))
    }

    /// A fixed moment, noon on a weekday, so "the last 7 days" is the same on every run.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 12))!
    }

    private func day(_ offset: Int) -> String {
        DayClock(calendar: calendar).day(calendar.date(byAdding: .day, value: -offset, to: now)!)
    }

    private func typing(active: Double, chars: Int, deleted: Int, words: Int) -> Totals {
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.words = words
        t.cleanWords = words
        t.correctionSeconds = Double(deleted) * 0.4
        return t
    }

    /// Prose each day for 14 days: slower and sloppier in the last 7 than in the 7 before, with the
    /// pair "th" slipping in the last 7.
    private func simulate(into store: Store) throws {
        var deltas = PendingDeltas()
        for offset in 0..<14 {
            let recent = offset < 7
            deltas.hourly[HourKey(day: day(offset), hour: 10, modeID: Mode.prose.id)] = recent
                ? typing(active: 300, chars: 600, deleted: 60, words: 100)
                : typing(active: 300, chars: 600, deleted: 15, words: 150)
            if recent {
                deltas.bigrams[BigramKey(day: day(offset), bigram: "th")] = BigramStat(count: 40, errors: 4, costSeconds: 5, intervalSeconds: 8)
            }
        }
        try store.save(deltas)
    }

    func testFindingsFromSimulatedData() throws {
        let store = try makeStore()
        try simulate(into: store)
        let found = try store.improvements(settings: UserSettings(), now: now, calendar: calendar)
        let kinds = found.map(\.kind)
        XCTAssertTrue(kinds.contains(.accuracy), "\(kinds)")
        XCTAssertTrue(kinds.contains(.speed), "\(kinds)")
        XCTAssertTrue(kinds.contains(.letterPairs), "\(kinds)")
        XCTAssertTrue(kinds.contains(.noGoal), "14 days of typing and no goal")
        XCTAssertLessThanOrEqual(found.count, Improvements.maximumFindings)

        let accuracy = try XCTUnwrap(found.first { $0.kind == .accuracy })
        XCTAssertTrue(accuracy.evidence.contains("90.0% in the last 7 days, 97.5% in the 7 days before"), accuracy.evidence)
        let speed = try XCTUnwrap(found.first { $0.kind == .speed })
        XCTAssertEqual(speed.title, "You are typing slower in Prose")
        XCTAssertTrue(speed.evidence.contains("20 wpm in the last 7 days, 30 wpm in the 7 days before"), speed.evidence)
        let pairs = try XCTUnwrap(found.first { $0.kind == .letterPairs })
        XCTAssertTrue(pairs.evidence.contains("th: 10.0% of 280 uses, 35s lost"), pairs.evidence)
        XCTAssertEqual(pairs.action, .practice(pair: "th"))
        XCTAssertEqual(try store.improvementDaysWithData(now: now, calendar: calendar), 14)
    }

    func testAnEmptyStoreHasNothingToSay() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.improvements(settings: UserSettings(), now: now, calendar: calendar), [])
        XCTAssertEqual(try store.improvementDaysWithData(now: now, calendar: calendar), 0)
    }

    func testMissedGoalDaysAreCountedBeforeToday() throws {
        let store = try makeStore()
        try simulate(into: store)
        var settings = UserSettings()
        // 5 active minutes a day is what the simulated days hold: met on every day.
        settings.dailyGoal = DailyGoal(kind: .activeMinutes, target: 5)
        var found = try store.improvements(settings: settings, now: now, calendar: calendar)
        XCTAssertFalse(found.contains { $0.kind == .missedGoal || $0.kind == .noGoal })
        // 6 a day is missed on every one of the six days before today.
        settings.dailyGoal = DailyGoal(kind: .activeMinutes, target: 6)
        found = try store.improvements(settings: settings, now: now, calendar: calendar)
        let missed = try XCTUnwrap(found.first { $0.kind == .missedGoal })
        XCTAssertEqual(missed.title, "The daily goal was missed on 6 of 6 days")
        XCTAssertTrue(missed.evidence.contains("5, 5, 5, 5, 5, 5"), missed.evidence)
    }

    func testTooFewDaysSaysNothing() throws {
        let store = try makeStore()
        var deltas = PendingDeltas()
        for offset in 0..<2 {
            deltas.hourly[HourKey(day: day(offset), hour: 10, modeID: Mode.prose.id)] = typing(active: 3000, chars: 6000, deleted: 900, words: 600)
        }
        try store.save(deltas)
        XCTAssertEqual(try store.improvements(settings: UserSettings(), now: now, calendar: calendar), [])
        XCTAssertEqual(try store.improvementDaysWithData(now: now, calendar: calendar), 2)
    }
}
