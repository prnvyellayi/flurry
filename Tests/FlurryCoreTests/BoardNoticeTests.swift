import XCTest
@testable import FlurryCore

final class BoardNoticeTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testItIsDueOnceADayFromNine() {
        XCTAssertNil(BoardNotice.dayDue(now: at("2026-12-22T08:59:00Z"), lastNotifiedDay: nil, calendar: calendar))
        XCTAssertEqual(BoardNotice.dayDue(now: at("2026-12-22T09:00:00Z"), lastNotifiedDay: nil, calendar: calendar), "2026-12-22")
        XCTAssertEqual(BoardNotice.dayDue(now: at("2026-12-22T23:30:00Z"), lastNotifiedDay: "2026-12-21", calendar: calendar), "2026-12-22")
        XCTAssertNil(BoardNotice.dayDue(now: at("2026-12-22T15:00:00Z"), lastNotifiedDay: "2026-12-22", calendar: calendar))
        // A clock set back does not post a second time.
        XCTAssertNil(BoardNotice.dayDue(now: at("2026-12-22T15:00:00Z"), lastNotifiedDay: "2026-12-25", calendar: calendar))
    }

    private func cache(now: Date, rank: Int?, ranked: Bool, hidden: Bool = false, week: String? = nil, age: TimeInterval = 600) -> BoardsCache {
        let utc = TimeZone(identifier: "UTC")!
        let rows = [BoardsCache.Row(rank: 1, handle: "ada", value: 80, activeMinutes: 30), BoardsCache.Row(rank: 2, handle: "bob", value: 71.5, activeMinutes: 20),
                    BoardsCache.Row(rank: 3, handle: "me", value: 60, activeMinutes: 12)]
        let you = BoardsCache.You(handle: "me", value: ranked ? 60 : nil, activeMinutes: ranked ? 12 : 0.4, hidden: hidden, ranked: ranked, rank: rank, reason: ranked ? nil : "0.4 of the 1 active minute needed")
        let name = week ?? Boards.week(of: now, timeZone: utc)
        let view = BoardsCache.View(week: name, mode: "all", metric: "speed", rows: ranked ? rows : Array(rows.prefix(2)), you: you)
        return BoardsCache(fetchedAt: now.addingTimeInterval(-age), handle: "me", hidden: hidden, week: name,
                           boards: [BoardsCache.Board(code: Boards.globalBoard, name: "Global", views: [view])])
    }

    func testTheStandingComesFromThisWeeksFreshRankings() {
        let now = at("2026-12-22T09:05:00Z"), utc = TimeZone(identifier: "UTC")!
        let standing = BoardNotice.standing(cache: cache(now: now, rank: 3, ranked: true), now: now, timeZone: utc)
        XCTAssertEqual(standing, BoardNotice.Standing(rank: 3, ranked: 3, wpm: 60, nextWPM: 71.5, activeMinutes: 12))
        XCTAssertNil(BoardNotice.standing(cache: nil, now: now, timeZone: utc))
        // Hidden, stale, or another week's rankings: nothing is said.
        XCTAssertNil(BoardNotice.standing(cache: cache(now: now, rank: 3, ranked: true, hidden: true), now: now, timeZone: utc))
        XCTAssertNil(BoardNotice.standing(cache: cache(now: now, rank: 3, ranked: true, age: 4 * 3600), now: now, timeZone: utc))
        XCTAssertNil(BoardNotice.standing(cache: cache(now: now, rank: 3, ranked: true, week: "2026-W51"), now: now, timeZone: utc))
        let waiting = BoardNotice.standing(cache: cache(now: now, rank: nil, ranked: false), now: now, timeZone: utc)
        XCTAssertEqual(waiting?.rank, nil)
        XCTAssertEqual(waiting?.ranked, 2)
    }

    func testTheWordsCarryTheNumbersAndNameNobody() {
        let third = BoardNotice.Standing(rank: 3, ranked: 12, wpm: 60, nextWPM: 71.5, activeMinutes: 12)
        for variety in 0..<6 {
            let text = BoardNotice.body(third, variety: variety)
            XCTAssertTrue(text.contains("#3") && text.contains("60 wpm") && text.contains("#2 is 11.5 wpm ahead"), text)
            XCTAssertFalse(text.contains("ada") || text.contains("bob"), text)
        }
        let first = BoardNotice.body(BoardNotice.Standing(rank: 1, ranked: 12, wpm: 90, nextWPM: nil, activeMinutes: 40), variety: 0)
        XCTAssertTrue(first.contains("#1") && first.contains("90 wpm"), first)
        let seventh = BoardNotice.body(BoardNotice.Standing(rank: 7, ranked: 12, wpm: 48.2, nextWPM: 50, activeMinutes: 40), variety: 1)
        XCTAssertTrue(seventh.contains("#7 of 12") && seventh.contains("#6 is 1.8 wpm ahead"), seventh)
        let none = BoardNotice.body(BoardNotice.Standing(rank: nil, ranked: 5, wpm: nil, nextWPM: nil, activeMinutes: 0.2), variety: 0)
        XCTAssertTrue(none.contains("not on the board yet") && none.contains("1 active minute"), none)
        // In an organisation: both places, and the person to chase is the one there.
        let org = BoardNotice.Organisation(name: "Flam", standing: BoardNotice.Standing(rank: 2, ranked: 4, wpm: 60, nextWPM: 61.2, activeMinutes: 12))
        for variety in 0..<6 {
            let text = BoardNotice.body(third, org: org, variety: variety)
            XCTAssertTrue(text.hasPrefix("#2 at Flam, #3 of 12 worldwide, 60 wpm. ") && text.contains("#1 at Flam is 1.2 wpm ahead"), text)
            XCTAssertLessThan(text.count, 140, text)
        }
        let boss = BoardNotice.Organisation(name: "Flam", standing: BoardNotice.Standing(rank: 1, ranked: 4, wpm: 60, nextWPM: nil, activeMinutes: 12))
        XCTAssertEqual(BoardNotice.body(third, org: boss, variety: 0), "#1 at Flam, #3 of 12 worldwide, 60 wpm. Fastest fingers at Flam. Try to act surprised.")
        // A negative variety still picks a line.
        XCTAssertFalse(BoardNotice.body(third, variety: -5).isEmpty)
    }

    func testTheOrganisationIsTheBoardMarkedAsOne() {
        let now = at("2026-12-22T09:05:00Z"), utc = TimeZone(identifier: "UTC")!
        var both = cache(now: now, rank: 3, ranked: true)
        XCTAssertNil(BoardNotice.organisation(cache: both, now: now, timeZone: utc))
        var team = both.boards[0]
        team.code = "abcd2345"
        team.name = "Flam Labs"
        team.org = true
        both.boards.append(team)
        let found = BoardNotice.organisation(cache: both, now: now, timeZone: utc)
        XCTAssertEqual(found?.name, "Flam Labs")
        XCTAssertEqual(found?.standing.rank, 3)
        // In several, the one with the most people ranked is quoted; one still waiting never is.
        var big = team
        big.code = "bcde2345"
        big.name = "Big Co"
        big.views = big.views.map { var view = $0; view.rows += view.rows; return view }
        var asked = big
        asked.code = "cdef2345"
        asked.name = "Not yet"
        asked.role = "pending"
        asked.views = asked.views.map { var view = $0; view.rows += view.rows; return view }
        var several = both
        several.boards += [big, asked]
        XCTAssertEqual(BoardNotice.organisation(cache: several, now: now, timeZone: utc)?.name, "Big Co")
        // A cache from before organisations, and one that has been through cleaning, still read.
        XCTAssertEqual(BoardNotice.organisation(cache: both.sanitized(), now: now, timeZone: utc)?.name, "Flam Labs")
        let old = try? JSONDecoder().decode(BoardsCache.Board.self, from: Data(#"{"code":"abcd2345","name":"x","views":[]}"#.utf8))
        XCTAssertNil(old?.org)
    }

    func testTheWarmUpHoldCountsAsItsModeAndADrillHoldCountsAsNothing() {
        let now = Date(timeIntervalSince1970: 1_000)
        var settings = UserSettings()
        XCTAssertTrue(settings.boardNotification)
        settings.practiceHold = PracticeHold(until: now.addingTimeInterval(10), bundleID: "com.apple.Terminal", countAs: "prose")
        XCTAssertEqual(settings.warmUpMode(frontmost: "com.apple.Terminal", at: now), "prose")
        XCTAssertFalse(settings.holdsPractice(frontmost: "com.apple.Terminal", at: now))
        XCTAssertNil(settings.warmUpMode(frontmost: "com.apple.Safari", at: now))
        XCTAssertNil(settings.warmUpMode(frontmost: "com.apple.Terminal", at: now.addingTimeInterval(11)))
        settings.practiceHold = PracticeHold(until: now.addingTimeInterval(10), bundleID: "com.apple.Terminal")
        XCTAssertTrue(settings.holdsPractice(frontmost: "com.apple.Terminal", at: now))
        XCTAssertNil(settings.warmUpMode(frontmost: "com.apple.Terminal", at: now))
    }
}
