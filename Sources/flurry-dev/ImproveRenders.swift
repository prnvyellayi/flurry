import AppKit
import FlurryCore
import FlurryStore
import FlurryUI
import SwiftUI

/// The Improve section and the Overview's button, drawn from three throwaway databases beside the
/// demo one: typing that slipped in several ways, typing that is steady, and one day of typing.
/// Made-up numbers throughout; no real data is read.
func renderImprove(besideDatabase databasePath: String, output: URL) throws {
    let folder = URL(fileURLWithPath: databasePath).deletingLastPathComponent()
    let calendar = Calendar.current
    let now = Date()
    let clock = DayClock(calendar: calendar)
    func day(_ offset: Int) -> String { clock.day(calendar.date(byAdding: .day, value: -offset, to: now)!) }

    func totals(active: Double, chars: Int, deleted: Int, words: Int = 0, lines: Int = 0) -> Totals {
        var t = Totals()
        t.activeSeconds = active
        t.chars = chars
        t.deleted = deleted
        t.words = words
        t.cleanWords = words
        t.lines = lines
        t.correctionSeconds = Double(deleted) * 0.45
        return t
    }

    func freshStore(_ name: String) throws -> Store {
        let url = folder.appendingPathComponent(name)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        return try Store(url: url)
    }

    // Typing that slipped: code slower this week, a weak afternoon, a pair that costs time, runs of
    // arrow keys, and long sessions that tire. No goal is set.
    let slipped = try freshStore("improve-slipped.sqlite")
    var deltas = PendingDeltas()
    for offset in 0..<14 {
        let recent = offset < 7
        for hour in [9, 10, 11] {
            deltas.hourly[HourKey(day: day(offset), hour: hour, modeID: Mode.prose.id)] = totals(active: 600, chars: 1200, deleted: 40, words: 230)
        }
        for hour in [15, 16] {
            deltas.hourly[HourKey(day: day(offset), hour: hour, modeID: Mode.prose.id)] = totals(active: 600, chars: 1200, deleted: 150, words: 150)
        }
        var code = totals(active: 900, chars: 700, deleted: 35, lines: recent ? 45 : 70)
        if recent {
            code.arrowRuns = 6
            code.arrowRunKeys = 45
            code.deleteRuns = 3
            code.deleteRunKeys = 20
        }
        deltas.hourly[HourKey(day: day(offset), hour: 14, modeID: Mode.coding.id)] = code
        if recent {
            deltas.bigrams[BigramKey(day: day(offset), bigram: "th")] = BigramStat(count: 40, errors: 5, costSeconds: 6, intervalSeconds: 9)
            deltas.bigrams[BigramKey(day: day(offset), bigram: "er")] = BigramStat(count: 36, errors: 3, costSeconds: 3, intervalSeconds: 8)
        }
    }
    // Four hour-long sessions, the last twenty minutes of each slower and with more deletes.
    for offset in 1...4 {
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -offset, to: now)!).addingTimeInterval(9 * 3600)
        for window in 0..<6 {
            let late = window >= 4
            for part in 0..<2 {
                deltas.bursts.append(BurstRecord(
                    start: start.addingTimeInterval(Double(window) * 600 + Double(part) * 300), day: day(offset), duration: 120,
                    modeID: Mode.prose.id, chars: late ? 100 : 150, deleted: late ? 15 : 5, words: 20, cleanWords: 20, cleanChars: 100
                ))
            }
        }
    }
    try slipped.save(deltas)
    try slipped.updateSettings { $0.fatigueNudges = false }

    // Steady typing with a goal that is met: nothing stands out.
    let steady = try freshStore("improve-steady.sqlite")
    var steadyDeltas = PendingDeltas()
    for offset in 0..<14 {
        steadyDeltas.hourly[HourKey(day: day(offset), hour: 10, modeID: Mode.prose.id)] = totals(active: 1800, chars: 2400, deleted: 100, words: 480)
    }
    try steady.save(steadyDeltas)
    try steady.updateSettings { $0.dailyGoal = DailyGoal(kind: .activeMinutes, target: 20) }

    // One day of typing: too little to compare.
    let fresh = try freshStore("improve-new.sqlite")
    var freshDeltas = PendingDeltas()
    freshDeltas.hourly[HourKey(day: day(0), hour: 10, modeID: Mode.prose.id)] = totals(active: 900, chars: 1200, deleted: 60, words: 240)
    try fresh.save(freshDeltas)

    func model(_ store: Store, period: DashboardModel.Period = .week) -> DashboardModel {
        let m = DashboardModel(store: store, now: { now })
        m.period = period
        return m
    }
    for dark in [false, true] {
        let suffix = dark ? "-dark" : ""
        try render(DashboardView(model: model(slipped), section: .overview), size: NSSize(width: 980, height: 2100), dark: dark,
                   to: output.appendingPathComponent("improve-overview\(suffix).png"))
        try render(DashboardView(model: model(slipped), section: .improve), size: NSSize(width: 980, height: 1180), dark: dark,
                   to: output.appendingPathComponent("improve-findings\(suffix).png"))
        try render(DashboardView(model: model(steady), section: .improve), size: NSSize(width: 980, height: 600), dark: dark,
                   to: output.appendingPathComponent("improve-empty\(suffix).png"))
    }
    try render(DashboardView(model: model(fresh), section: .improve), size: NSSize(width: 980, height: 600),
               to: output.appendingPathComponent("improve-not-enough.png"))
}
