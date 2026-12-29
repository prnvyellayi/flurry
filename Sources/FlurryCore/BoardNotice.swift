import Foundation

/// The daily notification that says where the person stands on the global board and in their
/// organisation: when it is due and what it says. The words are made here from numbers and the
/// organisation's name; no handle of anyone else's, and nothing from the typing, goes into a notification.
public enum BoardNotice {
    public static let title = "Flurry board"
    /// Due from this hour, local time, once a day.
    public static let hour = 9
    /// Rankings older than this are not worth announcing; the agent fetches them every quarter of an hour.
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

    /// The person's organisation and where they stand in it.
    public struct Organisation: Equatable, Sendable {
        public var name: String
        public var standing: Standing

        public init(name: String, standing: Standing) {
            self.name = name
            self.standing = standing
        }
    }

    /// Nil when there is nothing to say: no cache, rankings for another week or too old, the person
    /// hid their rank (they asked not to be on the lists), or they are on no global board.
    public static func standing(cache: BoardsCache?, now: Date, timeZone: TimeZone = .current) -> Standing? {
        guard let cache, let board = cache.boards.first(where: { $0.code == Boards.globalBoard }) else { return nil }
        return standing(on: board, cache: cache, now: now, timeZone: timeZone)
    }

    /// The same for an organisation the person is in, with its name; nil when they are in none.
    /// Someone in several hears about the one with the most people ranked: the hardest to place in.
    public static func organisation(cache: BoardsCache?, now: Date, timeZone: TimeZone = .current) -> Organisation? {
        guard let cache else { return nil }
        var best: Organisation?
        for board in cache.boards where board.org == true && board.role != "pending" && board.code != Boards.globalBoard {
            let name = BoardsCache.printable(board.name, limit: 24).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, let standing = standing(on: board, cache: cache, now: now, timeZone: timeZone) else { continue }
            if best == nil || standing.ranked > best!.standing.ranked { best = Organisation(name: name, standing: standing) }
        }
        return best
    }

    /// For an admin with people waiting to be let in: a sentence to add to the morning's notification.
    public static func waitingNote(cache: BoardsCache?) -> String? {
        guard let board = cache?.boards.first(where: { $0.org == true && $0.role == "admin" && ($0.waiting ?? 0) > 0 }), let waiting = board.waiting else { return nil }
        let name = BoardsCache.printable(board.name, limit: 24).trimmingCharacters(in: .whitespaces)
        return waiting == 1 ? "1 person is waiting to join \(name)." : "\(waiting) people are waiting to join \(name)."
    }

    private static func standing(on board: BoardsCache.Board, cache: BoardsCache, now: Date, timeZone: TimeZone) -> Standing? {
        guard !cache.hidden, cache.week == Boards.week(of: now, timeZone: timeZone),
              now.timeIntervalSince(cache.fetchedAt) <= freshFor,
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

    static func pick(_ lines: [String], _ variety: Int) -> String { lines[((variety % lines.count) + lines.count) % lines.count] }

    /// Who is just ahead, in the organisation when there is someone to chase there, otherwise in the
    /// world: "#2 at Flam is 1.8 wpm ahead". Nil when nobody is ahead or the rows do not show them.
    static func chase(_ standing: Standing, org: Organisation?) -> String? {
        func gap(_ s: Standing, _ place: String) -> String? {
            guard let rank = s.rank, rank > 1, let wpm = s.wpm, let next = s.nextWPM, next > wpm else { return nil }
            return "#\(rank - 1)\(place) is \(String(format: "%.1f", next - wpm)) wpm ahead"
        }
        if let org, let line = gap(org.standing, " at \(org.name)") { return line }
        return gap(standing, org == nil ? "" : " worldwide")
    }

    /// Where the person stands, in one short sentence: "#2 at Flam, #6 of 14 worldwide, 54 wpm."
    static func place(_ standing: Standing, org: Organisation?) -> String? {
        guard let rank = standing.rank, let wpm = standing.wpm else { return nil }
        let speed = Format.wpm(wpm) + " wpm"
        let world = "#\(rank)" + (standing.ranked > 1 ? " of \(standing.ranked)" : "")
        if let org, let inside = org.standing.rank {
            return "#\(inside) at \(org.name), \(world) worldwide, \(speed)."
        }
        return "\(world) on the board this week, \(speed)."
    }

    /// The notification's text. `variety` picks among a few wordings, so the same place does not read
    /// the same every morning; pass the day of the year.
    public static func body(_ standing: Standing, org: Organisation? = nil, variety: Int) -> String {
        guard let place = place(standing, org: org), let rank = standing.rank else {
            let needed = Boards.minimumActiveText
            let whose = org.map { "\($0.name)'s board" } ?? "the board"
            return pick([
                "You're not on the board yet this week, and it keeps asking about you. \(needed) of typing fixes that.",
                "No rank yet this week. \(needed) of typing and you're in the fight.",
                "Your spot on \(whose) is empty and getting lonely. \(needed) of typing fills it.",
            ], variety)
        }
        if let org, org.standing.rank == 1 {
            return place + " " + pick([
                "Fastest fingers at \(org.name). Try to act surprised.",
                "\(org.name) has a keyboard boss, and it's you. Again.",
                "Top of \(org.name). Your keyboard is asking for a raise.",
            ], variety)
        }
        if org == nil, rank == 1 {
            return place + " " + pick([
                "Everyone else is typing in your dust.",
                "Your keyboard is asking for a raise.",
                "Don't look down. It's crowded down there.",
            ], variety)
        }
        if let chase = chase(standing, org: org) {
            return place + " " + pick([
                "\(chase). That's one fewer typo.",
                "\(chase). They skipped lunch for that. You don't have to.",
                "\(chase). Stretch those fingers and go ruin their morning.",
            ], variety)
        }
        return place + " " + pick([
            "The only way is up. Technically also down. Aim up.",
            "The top is right there, and it isn't getting any slower.",
            "Warm up those fingers. Today is a climbing day.",
        ], variety)
    }
}
