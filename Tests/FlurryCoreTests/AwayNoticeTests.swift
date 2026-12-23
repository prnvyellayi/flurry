import XCTest
@testable import FlurryCore

final class AwayNoticeTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testItIsDueOnceAnHourAfterTheLastKey() {
        let key = at("2026-12-22T10:00:00Z")
        XCTAssertFalse(AwayNotice.isDue(now: at("2026-12-22T10:59:30Z"), lastKey: key, notifiedFor: nil, calendar: calendar))
        XCTAssertTrue(AwayNotice.isDue(now: at("2026-12-22T11:00:00Z"), lastKey: key, notifiedFor: nil, calendar: calendar))
        XCTAssertTrue(AwayNotice.isDue(now: at("2026-12-22T11:04:30Z"), lastKey: key, notifiedFor: nil, calendar: calendar))
        // Once for a quiet spell; again only after another key.
        XCTAssertFalse(AwayNotice.isDue(now: at("2026-12-22T11:00:30Z"), lastKey: key, notifiedFor: key, calendar: calendar))
        let later = at("2026-12-22T12:00:00Z")
        XCTAssertTrue(AwayNotice.isDue(now: at("2026-12-22T13:00:10Z"), lastKey: later, notifiedFor: key, calendar: calendar))
    }

    func testNothingIsDueWithoutAKeyOrLongAfterTheHour() {
        XCTAssertFalse(AwayNotice.isDue(now: at("2026-12-22T11:00:00Z"), lastKey: nil, notifiedFor: nil, calendar: calendar))
        // A Mac that slept: it wakes hours past the mark and stays silent.
        XCTAssertFalse(AwayNotice.isDue(now: at("2026-12-22T11:05:00Z"), lastKey: at("2026-12-22T10:00:00Z"), notifiedFor: nil, calendar: calendar))
        XCTAssertFalse(AwayNotice.isDue(now: at("2026-12-23T09:30:00Z"), lastKey: at("2026-12-22T18:00:00Z"), notifiedFor: nil, calendar: calendar))
    }

    func testItKeepsToTheDay() {
        XCTAssertFalse(AwayNotice.isDue(now: at("2026-12-22T08:59:00Z"), lastKey: at("2026-12-22T07:58:00Z"), notifiedFor: nil, calendar: calendar))
        XCTAssertTrue(AwayNotice.isDue(now: at("2026-12-22T09:00:00Z"), lastKey: at("2026-12-22T07:59:00Z"), notifiedFor: nil, calendar: calendar))
        XCTAssertTrue(AwayNotice.isDue(now: at("2026-12-22T20:59:00Z"), lastKey: at("2026-12-22T19:58:00Z"), notifiedFor: nil, calendar: calendar))
        XCTAssertFalse(AwayNotice.isDue(now: at("2026-12-22T21:00:00Z"), lastKey: at("2026-12-22T20:00:00Z"), notifiedFor: nil, calendar: calendar))
    }

    func testTheWordsComeFromRanksAndSpeedsOnly() {
        let chasing = BoardNotice.Standing(rank: 4, ranked: 12, wpm: 52, nextWPM: 53.8, activeMinutes: 20)
        let top = BoardNotice.Standing(rank: 1, ranked: 12, wpm: 80, nextWPM: nil, activeMinutes: 20)
        let unranked = BoardNotice.Standing(rank: nil, ranked: 12, wpm: nil, nextWPM: nil, activeMinutes: 0.2)
        for variety in -1...6 {
            for body in [AwayNotice.body(chasing, variety: variety), AwayNotice.body(top, variety: variety),
                         AwayNotice.body(unranked, variety: variety), AwayNotice.body(nil, variety: variety)] {
                XCTAssertFalse(body.isEmpty)
                XCTAssertLessThan(body.count, 120)
            }
        }
        XCTAssertEqual(AwayNotice.body(chasing, variety: 0), "An hour without a keystroke, and #3 is 1.8 wpm ahead. They did not take a break.")
        XCTAssertEqual(AwayNotice.body(top, variety: 0), "An hour without a keystroke. You're still #1, but the board never sleeps.")
        XCTAssertEqual(AwayNotice.body(nil, variety: 0), "An hour without a keystroke. Did the keyboard say something to upset you?")
        let org = BoardNotice.Organisation(name: "Flam", standing: BoardNotice.Standing(rank: 2, ranked: 4, wpm: 52, nextWPM: 53, activeMinutes: 20))
        XCTAssertEqual(AwayNotice.body(chasing, org: org, variety: 1), "Your keyboard has filed a missing person report. Also, #1 at Flam is 1.0 wpm ahead.")
        let boss = BoardNotice.Organisation(name: "Flam", standing: BoardNotice.Standing(rank: 1, ranked: 4, wpm: 52, nextWPM: nil, activeMinutes: 20))
        XCTAssertEqual(AwayNotice.body(chasing, org: boss, variety: 1), "Your keyboard is getting cold, and Flam's #2 is warming up.")
        for variety in 0..<6 { XCTAssertLessThan(AwayNotice.body(chasing, org: org, variety: variety).count, 120) }
    }

    func testTheSettingIsOnUnlessTurnedOff() throws {
        XCTAssertTrue(UserSettings().awayNudge)
        XCTAssertTrue(try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8)).awayNudge)
        XCTAssertFalse(try JSONDecoder().decode(UserSettings.self, from: Data(#"{"awayNudge":false}"#.utf8)).awayNudge)
    }
}
