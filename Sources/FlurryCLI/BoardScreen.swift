import FlurryCore
import Foundation

/// `flurry board` on a terminal: each board's ranking for the week, from what `flurry-sync ranks` saved.
public enum BoardScreen {
    public static let rowLimit = 10

    static func value(_ number: Double, metric: String) -> String {
        switch metric {
        case "accuracy": return String(format: "%.1f%%", number * 100)
        case "consistency": return "\(Int(number)) day\(Int(number) == 1 ? "" : "s")"
        case "voice": return String(format: "%.1f min", number)
        case "voice_saved": return String(format: "≈ %.1f min saved", number)
        default: return String(format: "%.1f wpm", number)
        }
    }

    private struct Entry {
        var rank: String
        var handle: String
        var figure: String
        var time: String
        var isYou: Bool
        var rankNumber: Int
    }

    /// Every board in the cache, all modes, by `metric`. `period` names the period the cache's views are for. `serverLink` is the address of the full board, shown last.
    public static func lines(_ style: Style, cache: BoardsCache, metric: String = "speed", period: String = "this week", serverLink: String?) -> [String] {
        if cache.boards.isEmpty {
            return ErrorScreen.lines(style, message: "You are not on a board.", fix: "flurry board join global")
        }
        var lines: [String] = []
        for board in cache.boards {
            if board.role == "pending" {
                lines.append("")
                lines.append(Style.margin + style.bold(board.name) + "  " + style.caution("waiting for an admin to let you in"))
                continue
            }
            guard let view = board.view(week: cache.week, mode: "all", metric: metric) else { continue }
            lines.append("")
            lines.append(Style.margin + style.bold(board.name) + "  " + style.dim("\(period) · \(metric == Boards.voiceMetric ? "voice, by time saved" : metric)"))
            lines.append("")
            // Beside the figure: active typing time, or on the voice board how many dictations.
            func beside(_ row: BoardsCache.Row) -> String {
                guard metric == Boards.voiceMetric else { return Format.duration(row.activeMinutes * 60) }
                let count = row.dictations ?? 0
                return "\(count) dictation\(count == 1 ? "" : "s")"
            }
            var entries = view.rows.prefix(rowLimit).map { row in
                Entry(rank: String(row.rank), handle: row.handle, figure: metric == Boards.voiceMetric ? row.timeSaved : value(row.value, metric: metric),
                      time: beside(row), isYou: row.handle == cache.handle, rankNumber: row.rank)
            }
            // Your own row, when it is further down than the list shows.
            if let mine = view.rows.first(where: { $0.handle == cache.handle }), !entries.contains(where: \.isYou) {
                entries.append(Entry(rank: String(mine.rank), handle: mine.handle, figure: metric == Boards.voiceMetric ? mine.timeSaved : value(mine.value, metric: metric),
                                     time: beside(mine), isYou: true, rankNumber: mine.rank))
            }
            let handleWidth = entries.map { $0.handle.count + ($0.isYou ? 7 : 0) }.max() ?? 0
            let figureWidth = entries.map { $0.figure.count }.max() ?? 0
            let timeWidth = entries.map { $0.time.count }.max() ?? 0
            if entries.isEmpty { lines.append(Style.margin + style.dim(metric == Boards.voiceMetric ? "Nobody has dictated this week yet." : "Nobody is ranked yet.")) }
            for entry in entries {
                let name = Style.pad(entry.handle + (entry.isYou ? "  ‹ you" : ""), handleWidth)
                let figure = Style.pad(entry.figure, figureWidth, right: true)
                let time = Style.pad(entry.time, timeWidth, right: true)
                let rank = Style.pad(entry.rank, 2, right: true)
                if entry.isYou {
                    lines.append(Style.margin + style.ember(rank + "  " + name + "  " + figure + "  " + time))
                } else if entry.rankNumber == 1 {
                    lines.append(Style.margin + style.ember(style.bold(rank + "  " + name + "  " + figure + "  " + time)))
                } else if entry.rankNumber <= 3 {
                    lines.append(Style.margin + style.bold(rank) + "  " + style.bold(name) + "  " + figure + "  " + time)
                } else {
                    lines.append(Style.margin + style.dim(rank) + "  " + name + "  " + figure + "  " + time)
                }
            }

            // Those not ranked yet, most typing first, with how far they have to go.
            var waiting = (view.waiting ?? []).map { (handle: $0.handle, minutes: $0.activeMinutes) }
            if metric == Boards.voiceMetric {
                // The voice board lists those who dictated and nobody else.
                waiting = []
                if !view.you.ranked, !view.you.hidden {
                    lines.append("")
                    lines.append(Style.margin + style.dim("You are not on it yet this week: " + (view.you.reason ?? "no dictations sent") + "."))
                }
            } else if !view.you.ranked, !view.you.hidden, !waiting.contains(where: { $0.handle == cache.handle }) {
                waiting.append((cache.handle, view.you.activeMinutes))
            }
            if !waiting.isEmpty {
                lines.append("")
                lines.append(Style.margin + style.dim("Not ranked yet"))
                let width = waiting.prefix(rowLimit).map { $0.handle.count + ($0.handle == cache.handle ? 7 : 0) }.max() ?? 0
                for entry in waiting.prefix(rowLimit) {
                    let isYou = entry.handle == cache.handle
                    let text = Style.pad(" –", 2, right: true) + "  " + Style.pad(entry.handle + (isYou ? "  ‹ you" : ""), width)
                        + "  \(String(format: "%.1f", entry.minutes)) of \(Boards.minimumActiveMinutes) min"
                    lines.append(Style.margin + (isYou ? style.ember(text) : text))
                }
            }
            if view.you.hidden {
                lines.append("")
                lines.append(Style.margin + style.dim("Your rank is hidden.  ") + "flurry board hide off")
            }
            if board.role == "admin", let waiting = board.waiting, waiting > 0 {
                lines.append("")
                lines.append(Style.margin + style.ember("\(waiting) waiting to join \(board.name)") + style.dim("  let them in: ") + "flurry board org allow --all")
            }
        }
        if let serverLink {
            lines.append("")
            lines.append(Style.margin + style.dim("Full board  ") + serverLink)
        }
        lines.append("")
        return lines
    }
}
