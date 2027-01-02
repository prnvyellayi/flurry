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
            Text("When a dictation app such as Wispr Flow or Willow types for you, Flurry counts it. It never hears the audio and keeps none of the words.")
                .foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)

            if v.isEmpty {
                EmptyNote(text: "No dictations \(periodWords). Dictate into any app and it shows up here within a second.")
            } else {
                // Words are counted when the person has turned that on, and reckoned from speaking time otherwise.
                let about = v.wordsMeasured ? "" : "≈ "
                let basis = v.wordsMeasured ? "Measured" : "Estimate"
                HStack(alignment: .top, spacing: 14) {
                    StatTile(label: "Time saved", value: v.secondsSaved.map { about + Format.duration($0) } ?? "–",
                             note: v.typingWPM.map { "\(basis), against your \(Format.wpm($0)) wpm typing this month, fixes taken off" } ?? "Needs some typing in the last 30 days",
                             prominent: true)
                    StatTile(label: "Faster by voice", value: v.speedUp.map { about + String(format: "%.1f×", $0) } ?? "–",
                             note: "Voice speed after fixes, over your typing speed", prominent: true)
                    StatTile(label: "Time speaking", value: Format.duration(v.totals.seconds),
                             note: "\(v.totals.dictations) dictation\(v.totals.dictations == 1 ? "" : "s")\(v.days > 1 ? " on \(v.days) days" : "")", prominent: true)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 14) {
                    StatTile(label: "Voice speed", value: v.voiceWPM.map { Format.wpm($0) } ?? "–", unit: v.voiceWPM == nil ? "" : "wpm",
                             note: v.voiceWPM == nil ? "Turn on word counting below" : "Words a minute while speaking")
                    StatTile(label: "Fix rate", value: v.fixesPer100Words.map { about + String(format: "%.1f", $0) } ?? "–",
                             note: "\(v.totals.fixes) delete\(v.totals.fixes == 1 ? "" : "s") within 30 s, per 100 words")
                    StatTile(label: "Voice share", value: v.share.map { Format.percent($0, digits: 0) } ?? "–",
                             note: "Of your time speaking or typing")
                    StatTile(label: "Streak", value: "\(v.streak)", unit: v.streak == 1 ? "day" : "days",
                             note: "In a row with a dictation")
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 14) {
                    StatTile(label: "Words spoken", value: about + String(v.words),
                             note: v.wordsMeasured ? "Counted from what was typed for you" : "Estimate, at \(Int(v.voiceWPM ?? VoiceInsights.spokenWordsPerMinute)) words a minute")
                    StatTile(label: "Dictations", value: String(v.totals.dictations), note: "Times a dictation app typed for you")
                    StatTile(label: "Average dictation", value: v.averageSeconds.map { Format.duration($0) } ?? "–",
                             note: "Speaking time each")
                    StatTile(label: "Longest", value: v.totals.longest >= 1 ? Format.duration(v.totals.longest) : "–",
                             note: "One dictation")
                }
                .fixedSize(horizontal: false, vertical: true)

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
            Card(title: "Word counting") {
                Toggle("Count the words I dictate", isOn: Binding(
                    get: { model.settings.countDictatedWords },
                    set: { value in model.update { WordCountOffer.answer(value, &$0) } }
                ))
                Text("Off, Flurry knows how long you spoke and reckons the words at \(Int(VoiceInsights.spokenWordsPerMinute)) a minute, so time saved, words and the speed-up are estimates and voice speed is not shown. On, it looks at the clipboard for a moment after a dictation, in memory, for one thing: how many words it holds. Nobody sees that text, and it is never saved or sent. macOS may ask once whether Flurry may read what other apps paste.")
                    .font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            Card(title: "Claude Duet") {
                Toggle("Count what I say in Claude Duet", isOn: Binding(
                    get: { model.settings.countDuetVoice },
                    set: { value in model.update { DuetOffer.answer(value, &$0) } }
                ))
                Text("A voice chat in Claude Duet puts your words into its own chat, so no dictation app types them. On, Flurry reads your own spoken messages there, in memory, to count their words. It does not read Claude's replies or what you type, and no text is stored or sent. macOS asks once for the Accessibility permission, which this needs; say no and everything else works as before. Speaking time is reckoned from the words.")
                    .font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            boardCard
            Text("Your typing speed is the last 30 days', whichever period is shown. A fix is a delete key pressed within 30 seconds of a dictation, reckoned as one key to delete and one to retype.")
                .font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// This week's voice ranking, from what was last fetched for the Boards page.
    @ViewBuilder private var boardCard: some View {
        if let cache {
            ForEach(cache.boards.filter { $0.view(week: cache.week, mode: "all", metric: Boards.voiceMetric) != nil }) { board in
                if let view = board.view(week: cache.week, mode: "all", metric: Boards.voiceMetric) {
                    Card(title: "\(board.name.isEmpty ? board.code : board.name) · voice board this week, by time saved") {
                        if view.rows.isEmpty {
                            EmptyNote(text: "Nobody has dictated this week yet. The first dictation takes the top spot.")
                        }
                        ForEach(Array(view.rows.prefix(8).enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 10) {
                                Text(String(row.rank)).monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
                                Text(row.handle).fontWeight(row.handle == cache.handle ? .semibold : .regular).lineLimit(1)
                                if row.handle == cache.handle {
                                    Text("You").font(Brand.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Brand.emberWash, in: Capsule())
                                }
                                Spacer()
                                Text("\(row.dictations ?? 0) dictation\(row.dictations == 1 ? "" : "s")").font(Brand.caption).monospacedDigit().foregroundStyle(.secondary)
                                Text(row.timeSaved).monospacedDigit().frame(width: 140, alignment: .trailing)
                            }
                            .padding(.vertical, 4)
                        }
                        if !view.you.ranked {
                            Text("You are not on it yet this week: \(view.you.reason ?? "no dictations sent").").font(Brand.caption).foregroundStyle(.secondary)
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
