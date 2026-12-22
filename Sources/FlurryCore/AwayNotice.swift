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

    /// The notification's text. `standing` is the person's place on this week's board when it is
    /// known and fresh; `variety` picks among a few wordings.
    public static func body(_ standing: BoardNotice.Standing?, variety: Int) -> String {
        func pick(_ lines: [String]) -> String { lines[((variety % lines.count) + lines.count) % lines.count] }
        guard let standing, let rank = standing.rank, let wpm = standing.wpm else {
            return pick([
                "An hour without a keystroke. The leaderboard won't climb itself.",
                "Your keyboard is getting cold. Come back and put a number on the board.",
                "One hour of silence. Somewhere, someone is typing their way past you.",
            ])
        }
        if rank == 1 {
            return pick([
                "An hour without a keystroke. You're still #1, but the board never sleeps.",
                "Still #1 after an hour away. The others have noticed the quiet.",
                "Your keyboard is getting cold, and #2 is warming up.",
            ])
        }
        if let next = standing.nextWPM, next > wpm {
            let gap = String(format: "%.1f", next - wpm)
            return pick([
                "An hour away, and #\(rank - 1) is only \(gap) wpm ahead. Go take that spot.",
                "Your keyboard misses you. \(gap) wpm stands between you and #\(rank - 1).",
                "You're #\(rank), and #1 won't catch itself. An hour is a long coffee.",
            ])
        }
        return pick([
            "An hour without a keystroke. #\(rank) isn't going to turn into #1 by itself.",
            "Your keyboard misses you. You're #\(rank); the top is still up there.",
            "One hour of silence. The board is moving, and you're not.",
        ])
    }
}
