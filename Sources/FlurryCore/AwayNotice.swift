import Foundation

/// The nudge posted after an hour with no typing: when it is due and what it says. Only the time of
/// the last key decides it. The words are made from ranks and speeds alone; they name nobody.
public enum AwayNotice {
    public static let title = "Flurry misses you"
    /// This long without a key.
    public static let after: TimeInterval = 3600
    /// It is due only while the quiet spell is this close past the hour. A Mac that slept through the
    /// night wakes up far beyond it, and says nothing.
    public static let window: TimeInterval = 300
    /// Local hours in which it may be posted: from 09:00 up to 21:00.
    public static let hours = 9..<21

    /// Whether to post now. `lastKey` is when the last key was seen since Flurry started, and
    /// `notifiedFor` the last key the previous nudge was about: one nudge for each quiet spell.
    public static func isDue(now: Date, lastKey: Date?, notifiedFor: Date?, calendar: Calendar = .current) -> Bool {
        guard let lastKey, lastKey != notifiedFor else { return false }
        let quiet = now.timeIntervalSince(lastKey)
        guard quiet >= after, quiet < after + window else { return false }
        return hours.contains(calendar.component(.hour, from: now))
    }

    /// The notification's text. `standing` is the person's place on this week's global board and
    /// `org` their place in their organisation, when known and fresh; `variety` picks among a few wordings.
    public static func body(_ standing: BoardNotice.Standing?, org: BoardNotice.Organisation? = nil, variety: Int) -> String {
        func pick(_ lines: [String]) -> String { BoardNotice.pick(lines, variety) }
        if let org, org.standing.rank == 1 {
            return pick([
                "An hour of silence from \(org.name)'s #1. The others can smell it.",
                "Your keyboard is getting cold, and \(org.name)'s #2 is warming up.",
                "Still #1 at \(org.name) after an hour away. Don't make it two.",
            ])
        }
        if let standing, let chase = BoardNotice.chase(standing, org: org) {
            return pick([
                "An hour without a keystroke, and \(chase). They did not take a break.",
                "Your keyboard has filed a missing person report. Also, \(chase).",
                "One hour, zero keys. Meanwhile \(chase). Go fix that.",
            ])
        }
        if let standing, standing.rank == 1 {
            return pick([
                "An hour without a keystroke. You're still #1, but the board never sleeps.",
                "Still #1 after an hour away. The others have noticed the quiet.",
                "Your keyboard is getting cold, and #2 is warming up.",
            ])
        }
        let whose = org.map { "\($0.name)'s leaderboard" } ?? "The leaderboard"
        return pick([
            "An hour without a keystroke. Did the keyboard say something to upset you?",
            "Your keyboard has filed a missing person report. \(whose) won't climb itself.",
            "One hour, zero keys. Even your space bar is bored.",
        ])
    }
}
