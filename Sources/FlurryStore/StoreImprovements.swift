import Foundation
import FlurryCore

extension Store {
    /// Where typing is slipping, from what the store already holds: letter pairs, per-mode totals,
    /// per-hour totals, bursts and the goal. The last 7 days stand against the 7 before. Nothing new
    /// is stored, and nothing here is text.
    public func improvements(settings: UserSettings, now: Date = Date(), calendar: Calendar = .current) throws -> [Improvement] {
        try Improvements.findings(improvementInputs(settings: settings, now: now, calendar: calendar))
    }

    /// Days with typing in the last 14, which the Improve section uses to tell "nothing stands out"
    /// from "not enough typing yet".
    public func improvementDaysWithData(now: Date = Date(), calendar: Calendar = .current) throws -> Int {
        try daysWithData(in: .last(14, now: now, calendar: calendar))
    }

    func improvementInputs(settings: UserSettings, now: Date, calendar: Calendar) throws -> ImprovementInputs {
        let clock = DayClock(calendar: calendar)
        let recentRange = DayRange.last(7, now: now, calendar: calendar)
        let weekBefore = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        let previousRange = DayRange.last(7, now: weekBefore, calendar: calendar)
        let fortnight = DayRange.last(14, now: now, calendar: calendar)
        let month = DayRange.last(30, now: now, calendar: calendar)
        let sentenceModes = settings.rules.modeIDs(rule: .dictionary)

        let recentByMode = try totalsByMode(in: recentRange)
        let previousByMode = try totalsByMode(in: previousRange)
        let modes = Set(recentByMode.keys).union(previousByMode.keys).map { id -> ImprovementInputs.ModeFigures in
            let mode = settings.rules.mode(id: id) ?? Mode(id: id, name: id.capitalized, wordRule: .dictionary)
            return ImprovementInputs.ModeFigures(
                id: id, name: mode.name, isCode: mode.wordRule == .token,
                recent: recentByMode[id] ?? .zero, previous: previousByMode[id] ?? .zero
            )
        }.sorted { $0.id < $1.id }

        // The six days before today, oldest first. A day with no typing has progress 0.
        var goalDays: [(day: String, progress: Int)] = []
        if let goal = settings.dailyGoal,
           let from = calendar.date(byAdding: .day, value: -6, to: now),
           let to = calendar.date(byAdding: .day, value: -1, to: now) {
            let range = DayRange(from: clock.day(from), to: clock.day(to))
            var byDay: [String: [(mode: Mode, totals: Totals)]] = [:]
            for entry in try days(in: range, rules: settings.rules) {
                byDay[entry.day, default: []].append((mode: entry.mode, totals: entry.totals))
            }
            for offset in -6...(-1) {
                guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
                let day = clock.day(date)
                goalDays.append((day: day, progress: goal.progress(byDay[day] ?? [])))
            }
        }

        return ImprovementInputs(
            daysWithData: try daysWithData(in: fortnight),
            pairs: try bigrams(in: recentRange).map { (bigram: $0.bigram, stat: $0.stat) },
            modes: modes,
            recent: recentByMode.values.reduce(.zero, +),
            previous: previousByMode.values.reduce(.zero, +),
            hourly: try totalsByHour(in: month, modes: sentenceModes),
            hourlyDays: try daysWithData(in: month, modes: sentenceModes),
            goal: settings.dailyGoal,
            goalDays: goalDays,
            bursts: try bursts(in: fortnight),
            fatigueNudgesOn: settings.fatigueNudges
        )
    }
}
