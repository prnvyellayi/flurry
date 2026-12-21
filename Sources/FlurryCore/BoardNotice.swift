import Foundation

/// The daily notification that says where the person stands on the global board: when it is due and
/// what it says. The words are made here from numbers alone; no handle of anyone else's, and nothing
/// from the typing, goes into a notification.
public enum BoardNotice {
    public static let title = "Flurry board"
    /// Due from this hour, local time, once a day.
    public static let hour = 9
    /// Rankings older than this are not worth announcing; the agent fetches them hourly.
    public static let freshFor: TimeInterval = 3 * 3600

    /// The day (`yyyy-MM-dd`) to notify for now, or nil when none is due: from 09:00 local time until
    /// the day ends, once. A day named later than today (the clock was set back) counts as notified.
    public static func dayDue(now: Date, lastNotifiedDay: String?, calendar: Calendar = .current) -> String? {
        let start = calendar.startOfDay(for: now)
        let due = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start) ?? start.addingTimeInterval(Double(hour) * 3600)
        guard now >= due else { return nil }
        let day = DayClock(calendar: calendar).day(now)
        if let lastNotifiedDay, lastNotifiedDay >= day { return nil }
        return day
    }

    /// Where the person stands this week on the global board, by speed over all typing.
    public struct Standing: Equatable, Sendable {
        public var rank: Int?
        /// How many are ranked.
        public var ranked: Int
        public var wpm: Double?
        /// The speed of whoever is one place above, when the rows show it.
        public var nextWPM: Double?
        public var activeMinutes: Double
    }

    /// Nil when there is nothing to say: no cache, rankings for another week or too old, the person
    /// hid their rank (they asked not to be on the lists), or they are on no global board.
    public static func standing(cache: BoardsCache?, now: Date, timeZone: TimeZone = .current) -> Standing? {
        guard let cache, !cache.hidden, cache.week == Boards.week(of: now, timeZone: timeZone),
              now.timeIntervalSince(cache.fetchedAt) <= freshFor,
              let board = cache.boards.first(where: { $0.code == Boards.globalBoard }),
              let view = board.views.first(where: { $0.week == cache.week && $0.mode == "all" && $0.metric == "speed" }) else { return nil }
        let you = view.you
        guard !you.hidden else { return nil }
        var next: Double?
        if you.ranked, let rank = you.rank, rank > 1 {
            next = view.rows.filter { $0.rank < rank }.map(\.value).min()
        }
        return Standing(rank: you.ranked ? you.rank : nil, ranked: view.rows.count, wpm: you.ranked ? you.value : nil,
                        nextWPM: next, activeMinutes: you.activeMinutes)
    }

    /// The notification's text. `variety` picks among a few wordings, so the same place does not read
    /// the same every morning; pass the day of the year.
    public static func body(_ standing: Standing, variety: Int) -> String {
        func pick(_ lines: [String]) -> String { lines[((variety % lines.count) + lines.count) % lines.count] }
        guard let rank = standing.rank, let wpm = standing.wpm else {
            let needed = Boards.minimumActiveText
            return pick([
                "You're not on the board yet this week. \(needed) of typing and you're in.",
                "The board is waiting for you. \(needed) of real typing puts you on it.",
                "No rank yet this week. Type for a minute and claim one.",
            ])
        }
        let speed = Format.wpm(wpm) + " wpm"
        let of = standing.ranked > 1 ? " of \(standing.ranked)" : ""
        if rank == 1 {
            return pick([
                "You're #1 on the board this week at \(speed). Everyone else is chasing you.",
                "Top of the board at \(speed). Don't look down.",
                "#1\(of) this week, \(speed). Keep those fingers warm.",
            ])
        }
        var gap = ""
        if let next = standing.nextWPM, next > wpm {
            gap = " #\(rank - 1) is \(String(format: "%.1f", next - wpm)) wpm ahead."
        }
        if rank <= 3 {
            return pick([
                "You're #\(rank)\(of) on the board this week at \(speed).\(gap) The top is within reach.",
                "#\(rank) on the board, \(speed).\(gap) One good day could do it.",
                "Podium place: #\(rank)\(of) this week at \(speed).\(gap)",
            ])
        }
        return pick([
            "You're #\(rank)\(of) on the board this week at \(speed).\(gap)",
            "#\(rank)\(of) this week, \(speed).\(gap) Time to climb.",
            "Board check: #\(rank)\(of) at \(speed).\(gap) Go get them.",
        ])
    }
}
