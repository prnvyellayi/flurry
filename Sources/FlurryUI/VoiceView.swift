import Charts
import FlurryCore
import SwiftUI

/// The Voice page of the dashboard: everything Flurry knows about dictation, apart from typing.
/// It knows that a dictation app typed for the person, when, and for how long they spoke. The words
/// are never seen, so the two figures built on them are estimates and say so.
struct VoiceView: View {
    @ObservedObject var model: DashboardModel
    /// The person's rankings, for their place on the voice board; nil when they are not signed in.
    var cache: BoardsCache?

    private var insights: VoiceInsights { model.voiceInsights }

    private var periodWords: String {
        switch model.period {
        case .today: return "today"
        case .week: return "in the last 7 days"
        case .month: return "in the last 30 days"
        }
    }

    var body: some View {
        let v = insights
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Voice", model: model, showsModeFilter: false)
            Text("When a dictation app such as Wispr Flow or Willow types for you, Flurry counts it. It never hears the audio or sees the words.")
                .foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)

            if v.isEmpty {
                EmptyNote(text: "No dictations \(periodWords). Dictate into any app and it shows up here within a second.")
            } else {
                HStack(alignment: .top, spacing: 14) {
                    StatTile(label: "Dictations", value: String(v.totals.dictations),
                             note: v.days > 1 ? "On \(v.days) days" : "Times a dictation app typed for you", prominent: true)
                    StatTile(label: "Time speaking", value: Format.duration(v.totals.seconds),
                             note: "The app's microphone was on", prominent: true)
                    StatTile(label: "Time saved", value: v.estimatedSecondsSaved.map { "≈ " + Format.duration($0) } ?? "–",
                             note: v.typingWPM.map { "Estimate, against your \(Format.wpm($0)) wpm typing this month" } ?? "Needs some typing in the last 30 days",
                             prominent: true)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 14) {
                    StatTile(label: "Average dictation", value: v.averageSeconds.map { Format.duration($0) } ?? "–",
                             note: "Speaking time each")
                    StatTile(label: "Longest", value: v.totals.longest >= 1 ? Format.duration(v.totals.longest) : "–",
                             note: "One dictation")
                    StatTile(label: "Voice share", value: v.share.map { Format.percent($0, digits: 0) } ?? "–",
                             note: "Of your time speaking or typing")
                    StatTile(label: "Words spoken", value: "≈ \(v.estimatedWords)",
                             note: "Estimate, at \(Int(VoiceInsights.spokenWordsPerMinute)) words a minute")
                    StatTile(label: "Against typing", value: v.speedUp.map { String(format: "≈ %.1f×", $0) } ?? "–",
                             note: "Estimate of how much faster")
                }
                .fixedSize(horizontal: false, vertical: true)
                if v.streak > 1 {
                    Label("\(v.streak) days in a row with a dictation.", systemImage: "flame")
                        .font(.callout).foregroundStyle(Brand.muted)
                }

                Card(title: "Dictations by hour of day") {
                    VoiceHourChart(byHour: model.voiceByHour, barWidth: 22).frame(height: 190)
                }
                if model.voiceByDay.count > 1 {
                    Card(title: "Minutes speaking by day") {
                        Chart(model.voiceByDay.sorted { $0.key < $1.key }, id: \.key) { day in
                            BarMark(x: .value("Day", String(day.key.suffix(5))), y: .value("Minutes", day.value.seconds / 60))
                                .foregroundStyle(Brand.ember).cornerRadius(3)
                        }
                        .chartYAxis { AxisMarks(position: .trailing) }
                        .frame(height: 170)
                    }
                }
            }
            boardCard
            Text("Time saved, words spoken and the speed against typing are estimates: Flurry knows how long you spoke, not what you said, and reckons the words at \(Int(VoiceInsights.spokenWordsPerMinute)) a minute. Your typing speed is the last 30 days', whichever period is shown.")
                .font(.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// This week's voice ranking, from what was last fetched for the Boards page.
    @ViewBuilder private var boardCard: some View {
        if let cache {
            ForEach(cache.boards.filter { $0.view(week: cache.week, mode: "all", metric: Boards.voiceMetric) != nil }) { board in
                if let view = board.view(week: cache.week, mode: "all", metric: Boards.voiceMetric) {
                    Card(title: "\(board.name.isEmpty ? board.code : board.name) · voice board this week") {
                        if view.rows.isEmpty {
                            EmptyNote(text: "Nobody has dictated this week yet. The first dictation takes the top spot.")
                        }
                        ForEach(Array(view.rows.prefix(8).enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 10) {
                                Text(String(row.rank)).monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
                                Text(row.handle).fontWeight(row.handle == cache.handle ? .semibold : .regular).lineLimit(1)
                                if row.handle == cache.handle {
                                    Text("You").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Brand.emberWash, in: Capsule())
                                }
                                Spacer()
                                Text("\(row.dictations ?? 0) dictation\(row.dictations == 1 ? "" : "s")").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                Text(String(format: "%.1f min", row.value)).monospacedDigit().frame(width: 90, alignment: .trailing)
                            }
                            .padding(.vertical, 4)
                        }
                        if !view.you.ranked {
                            Text("You are not on it yet this week: \(view.you.reason ?? "no dictations sent").").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

/// Dictations for each hour of the day, the busiest hour in the accent colour.
struct VoiceHourChart: View {
    let byHour: [Int: VoiceTotals]
    var barWidth: CGFloat = 14
    var small = false

    var body: some View {
        let hours = byHour.filter { $0.value.dictations > 0 }.keys
        let first = min(hours.min() ?? 9, 9)
        let last = max(hours.max() ?? 18, 18)
        let peak = byHour.max { $0.value.dictations < $1.value.dictations }?.key
        Chart(first...last, id: \.self) { hour in
            BarMark(x: .value("Hour", hour), y: .value("Dictations", byHour[hour]?.dictations ?? 0), width: .fixed(barWidth))
                .foregroundStyle(hour == peak ? Brand.ember : Brand.bar)
                .cornerRadius(3)
        }
        .chartXScale(domain: (Double(first) - 0.6)...(Double(last) + 0.6))
        .chartXAxis {
            AxisMarks(values: Array(stride(from: first, to: last, by: 3))) { value in
                AxisValueLabel { Text(String(format: "%02d", value.as(Int.self) ?? 0)).font(Brand.figures(small ? 10 : 11)).foregroundStyle(Brand.muted) }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: small ? 2 : 4)) { _ in
                AxisGridLine().foregroundStyle(Brand.line)
                AxisValueLabel().font(Brand.figures(small ? 10 : 11)).foregroundStyle(Brand.muted)
            }
        }
    }
}
