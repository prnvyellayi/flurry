import AppKit
import Charts
import FlurryCore
import FlurryStore
import SwiftUI

public enum DashboardSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case improve = "Improve"
    case voice = "Voice"
    case keyboard = "Keyboard"
    case bigrams = "Letter pairs"
    case practice = "Practice"
    case apps = "Apps & modes"
    case boards = "Boards"
    case store = "What we store"

    public var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.50percent"
        case .improve: return "lightbulb"
        case .voice: return "waveform"
        case .keyboard: return "keyboard"
        case .bigrams: return "character.textbox"
        case .practice: return "figure.strengthtraining.traditional"
        case .apps: return "square.stack.3d.up"
        case .boards: return "trophy"
        case .store: return "lock.shield"
        }
    }
}

public struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    @State private var section: DashboardSection
    @StateObject private var practice: PracticeSession
    @StateObject private var boards: BoardsModel
    @State private var signInDismissed = false

    /// `practice` lets a caller hand in a practice sitting of its own; by default one is made.
    public init(model: DashboardModel, section: DashboardSection = .overview, practice: PracticeSession? = nil) {
        self.model = model
        _section = State(initialValue: section)
        _practice = StateObject(wrappedValue: practice ?? PracticeSession(store: model.store))
        _boards = StateObject(wrappedValue: BoardsModel(databaseURL: model.store.url))
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Brand.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.white)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red)
                }
                // The Boards section carries the same sign-in itself.
                if boards.handle == nil, !signInDismissed, section != .boards {
                    SignInBanner(model: boards, dismissed: $signInDismissed)
                }
                ScrollView {
                    content
                        .padding(.horizontal, 28)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Brand.ground)
            .font(Brand.body)
        }
        .foregroundStyle(Brand.text)
        .frame(minWidth: 980, minHeight: 600)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            FlurryLockup(height: 26).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 16)
            ForEach(DashboardSection.allCases) { item in
                let selected = section == item
                Button {
                    section = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol).frame(width: 18)
                            .foregroundStyle(selected ? Brand.emberText : Brand.muted)
                        Text(item.rawValue).fontWeight(selected ? .semibold : .regular)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                    .background(selected ? Brand.chip : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
            CaptureStatusBadge(agent: model.agent)
            MadeBy().padding(.top, 6)
        }
        .padding(12)
        .frame(width: 200)
        .background(Brand.sidebar)
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .overview: OverviewView(model: model, open: { section = $0 })
        case .improve: ImproveView(model: model, open: { section = $0 })
        case .voice: VoiceView(model: model, cache: boards.handle == nil ? nil : boards.cache)
        case .keyboard: KeyboardView(model: model)
        case .bigrams: BigramsView(model: model)
        case .practice: PracticeView(model: model, session: practice)
        case .apps: AppsView(model: model)
        case .boards: BoardsView(model: boards)
        case .store: StoreView(model: model)
        }
    }
}

/// Says in one line whether capture is running, and why not if it isn't.
struct CaptureStatusBadge: View {
    let agent: AgentState?

    private var status: (text: String, color: Color) {
        guard let agent else { return ("Agent has not run yet", .gray) }
        if kill(agent.pid, 0) != 0 { return ("Agent is not running", .gray) }
        if !agent.permissionGranted { return ("Waiting for permission", .orange) }
        if agent.paused { return ("Paused", .orange) }
        if agent.lastError != nil { return ("Error: see flurry status", .red) }
        return ("Capturing", Brand.good)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(status.color).frame(width: 8, height: 8)
                Text(status.text).font(Brand.callout.weight(.semibold))
            }
            Text("Counts and timings only. No text is kept.").font(Brand.caption).foregroundStyle(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Brand.line))
    }
}

// MARK: - Shared pieces

struct SectionHeader: View {
    let title: String
    @ObservedObject var model: DashboardModel
    var showsModeFilter = true

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).pageTitle()
            Spacer()
            if showsModeFilter {
                Picker("Mode", selection: $model.modeFilter) {
                    Text("All modes").tag(String?.none)
                    ForEach(model.settings.rules.allModes) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden()
                .frame(width: 130)
            }
            Picker("Period", selection: $model.period) {
                ForEach(DashboardModel.Period.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
        }
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var unit: String = ""
    var note: String = ""
    var prominent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // The label is the website's small mono line; the figure its light, tight numeral.
            Text("// " + label.lowercased()).font(Brand.label).foregroundStyle(Brand.muted)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(Brand.display(prominent ? 44 : 30)).kerning(prominent ? -1.6 : -1)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(unit).font(Brand.callout).foregroundStyle(Brand.muted).lineLimit(1)
            }
            if !note.isEmpty {
                Text(note).font(Brand.caption2).foregroundStyle(Brand.muted).lineLimit(2)
            }
        }
        .padding(15)
        // Fills the row's height, so tiles whose notes wrap do not stand taller than their neighbours.
        .frame(maxWidth: .infinity, minHeight: prominent ? 104 : 88, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }
}

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Brand.sans(17, weight: .medium)).kerning(-0.2)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

extension View {
    /// What every card stands on: the surface colour, a hairline edge, a soft corner.
    func cardSurface(radius: CGFloat = 14) -> some View {
        background(Brand.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Brand.line))
    }
}

extension Text {
    /// The name of a section, at the top of its page.
    func pageTitle() -> some View {
        font(Brand.display(44)).kerning(-1.8).foregroundStyle(Brand.text)
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View {
        Text(text).font(Brand.callout).foregroundStyle(Brand.muted).padding(.vertical, 8)
    }
}

// MARK: - Overview

struct OverviewView: View {
    @ObservedObject var model: DashboardModel
    /// Takes the person to another section of the dashboard.
    var open: (DashboardSection) -> Void = { _ in }

    private var rhythmLabel: String {
        guard let cv = model.totals.rhythmCV else { return "–" }
        return String(format: "%.2f", cv)
    }

    /// The line shown when capture was blind in the period, or nil when it never was.
    private var blindNote: String? {
        guard model.blindSeconds > 0, let top = model.blindByHolder.first else { return nil }
        let name: String
        if top.holder == "unknown" {
            name = "An app Flurry could not identify"
        } else {
            name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: top.holder)?
                .deletingPathExtension().lastPathComponent ?? top.holder
        }
        let share = model.blindByHolder.count > 1 ? " (\(Format.duration(top.seconds)))" : ""
        return "Capture was blind for \(Format.duration(model.blindSeconds)) in this period: another app's secure input hid your keys. \(name) held it longest\(share)."
    }

    var body: some View {
        let t = model.totals
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Overview", model: model)
            ImproveButton(count: model.improvements.count) { open(.improve) }

            if let blindNote, t.isEmpty {
                Label(blindNote, systemImage: "eye.slash").font(Brand.callout).foregroundStyle(Brand.muted)
            }
            if t.isEmpty {
                GoalCard(model: model)
                EmptyNote(text: "No typing recorded for this period.")
            } else {
                // Sentences are scored in words and code in lines; a mode filter picks one of them.
                let filtered = model.filteredRule
                let split = model.byMode.splitByRule()
                // The number the page leads with: sentences, unless only code was typed or asked for.
                let leadInLines = filtered == .token || (filtered == nil && split.sentences.isEmpty && !split.code.isEmpty)
                HStack(alignment: .top, spacing: 14) {
                    SpeedHero(
                        label: leadInLines ? "Speed in code" : "Speed in sentences",
                        value: leadInLines ? Format.linesPerMinute((filtered == nil ? split.code : t).linesPerMinute)
                                           : Format.wpm((filtered == nil ? split.sentences : t).netWPM),
                        unit: leadInLines ? "lines/min" : "wpm",
                        note: leadInLines ? "Return presses per active minute." : "Correct words per active minute. A word you fixed counts.",
                        // The days are scored in lines only under a code filter.
                        days: (filtered == .token) == leadInLines ? model.speedByDay.map { entry in
                            (day: entry.day, speed: (leadInLines ? entry.totals.linesPerMinute : entry.totals.netWPM) ?? 0)
                        } : []
                    )
                    .layoutPriority(1)
                    GoalCard(model: model).frame(width: 256)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    if !leadInLines, filtered == nil, !split.code.isEmpty {
                        StatTile(label: "Speed in code", value: Format.linesPerMinute(split.code.linesPerMinute), unit: "lines/min",
                                 note: "Return presses per active minute", prominent: true)
                    }
                    StatTile(label: "Accuracy", value: Format.percent(t.accuracy),
                             note: "\(t.deleted) of \(t.chars) characters deleted", prominent: true)
                    StatTile(label: "Active typing", value: Format.duration(t.activeSeconds),
                             note: "Pauses over \(String(format: "%g", model.settings.gapThreshold)) s are left out", prominent: true)
                    StatTile(label: "Correction cost", value: t.correctionSecondsPerHour.map { Format.duration($0) } ?? "–",
                             unit: "per hour", note: "Backspacing and retyping", prominent: true)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    StatTile(label: "Gross speed", value: Format.wpm(t.grossWPM), unit: "wpm",
                             note: "All keystrokes ÷ 5, code included")
                    // Bursts of code have no meaningful words per minute.
                    if filtered != .token {
                        StatTile(label: "Median burst in sentences", value: Format.wpm(model.medianBurstWPM), unit: "wpm",
                                 note: "Net speed of a typical burst of sentences")
                    }
                    StatTile(label: "Rhythm spread", value: rhythmLabel,
                             note: "Lower is steadier")
                    StatTile(label: "Working session", value: t.sessionSeconds > 0 ? Format.duration(t.sessionSeconds) : "–",
                             note: "Keyboard use with no gap over 5 minutes")
                }
                .fixedSize(horizontal: false, vertical: true)
                if let blindNote {
                    Label(blindNote, systemImage: "eye.slash").font(Brand.callout).foregroundStyle(Brand.muted)
                }
                CallNoteLine(totals: t)

                CoachCard(totals: t)

                Card(title: "Peak hours for sentences") {
                    if let peak = model.peak {
                        Text("You type sentences \(Int((peak.uplift * 100).rounded()))% faster between \(Format.hour(peak.startHour)) and \(Format.hour(peak.endHour)) (\(Format.wpm(peak.netWPM)) wpm against your usual \(Format.wpm(peak.overallNetWPM))).")
                    } else if model.daysWithData < Insights.peakMinimumDays {
                        EmptyNote(text: "Needs \(Insights.peakMinimumDays) days of typing sentences to say anything. \(model.daysWithData) so far.")
                    } else {
                        EmptyNote(text: "No two-hour window stands out yet.")
                    }
                }

                Card(title: "Active minutes by hour of day") {
                    let peakHour = model.byHour.max { $0.value.activeSeconds < $1.value.activeSeconds }?.key
                    Chart(0..<24, id: \.self) { hour in
                        BarMark(
                            x: .value("Hour", hour),
                            y: .value("Minutes", (model.byHour[hour]?.activeSeconds ?? 0) / 60),
                            width: .fixed(16)
                        )
                        .foregroundStyle(hour == peakHour ? Brand.ember : Brand.bar)
                        .cornerRadius(3)
                    }
                    .chartXScale(domain: -0.5...23.5)
                    .chartXAxis { AxisMarks(values: Array(stride(from: 0, through: 21, by: 3))) { value in
                        AxisValueLabel { Text(Format.hour(value.as(Int.self) ?? 0)).foregroundStyle(Brand.muted) }
                    } }
                    .chartYAxis { AxisMarks { _ in
                        AxisGridLine().foregroundStyle(Brand.line)
                        AxisValueLabel().foregroundStyle(Brand.muted)
                    } }
                    .frame(height: 150)
                }

                if model.modeFilter == nil {
                    // A mode with time at the keyboard but nothing typed is left out.
                    Card(title: "By mode") { ModeSplit(rows: model.byMode.filter { $0.totals.hasTyping }, chatBursts: model.chatBursts) }
                }
            }

            if let report = model.weeklyReport {
                LastWeekCard(report: report, model: model, shareCard: model.shareCard)
            }
        }
    }
}

/// The daily goal: today's progress, the streak, and the controls to set or clear it.
struct GoalCard: View {
    @ObservedObject var model: DashboardModel

    private static let offTag = "off"
    @State private var editing = false

    /// The target a kind starts at when the person picks it, and the size of one stepper click.
    private static func defaults(_ kind: DailyGoal.Kind) -> (target: Int, step: Int) {
        kind == .activeMinutes ? (60, 5) : (1500, 100)
    }

    private var kindBinding: Binding<String> {
        Binding(
            get: { model.settings.dailyGoal?.kind.rawValue ?? Self.offTag },
            set: { tag in
                let kind = DailyGoal.Kind(rawValue: tag)
                model.update { $0.dailyGoal = kind.map { DailyGoal(kind: $0, target: Self.defaults($0).target) } }
            }
        )
    }

    private func targetBinding(_ goal: DailyGoal) -> Binding<Int> {
        Binding(
            get: { goal.target },
            set: { value in
                let range = DailyGoal.targetRange(goal.kind)
                model.update { $0.dailyGoal = DailyGoal(kind: goal.kind, target: min(max(value, range.lowerBound), range.upperBound)) }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = model.goal {
                HStack(spacing: 16) {
                    GoalRing(status: status).frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Daily goal").font(Brand.caption).foregroundStyle(Brand.muted)
                        Text(status.isMet ? "Met today" : "\(max(status.goal.target - status.progress, 0)) to go")
                            .font(Brand.title3.weight(.semibold))
                            .foregroundStyle(status.isMet ? Brand.good : Brand.text)
                        Text(status.streak > 0 ? status.streakText : "No streak yet")
                            .font(Brand.caption.weight(.semibold))
                            .foregroundStyle(status.streak > 0 ? Brand.emberText : Brand.muted)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(status.streak > 0 ? Brand.emberWash : Brand.chip, in: Capsule())
                    }
                }
            } else {
                Text("Daily goal").font(Brand.headline)
                Text("No daily goal. Set one to track progress and a streak.")
                    .font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(model.settings.dailyGoal == nil ? "Set a goal" : "Change goal") { editing = true }
                .buttonStyle(QuietButtonStyle())
                .popover(isPresented: $editing, arrowEdge: .bottom) { editor.padding(16).frame(width: 340) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }

    /// The controls that set or clear the goal, shown from the card's button.
    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Daily goal").font(Brand.headline)
            VStack(alignment: .leading, spacing: 12) {
                Picker("Goal", selection: kindBinding) {
                    Text("Off").tag(Self.offTag)
                    Text("Active minutes").tag(DailyGoal.Kind.activeMinutes.rawValue)
                    Text("Words").tag(DailyGoal.Kind.words.rawValue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if let goal = model.settings.dailyGoal {
                    Stepper(value: targetBinding(goal), in: DailyGoal.targetRange(goal.kind), step: Self.defaults(goal.kind).step) {
                        Text("\(goal.target) \(goal.kind == .activeMinutes ? "minutes" : "words") a day").monospacedDigit()
                    }
                    .fixedSize()
                }
            }
            if model.settings.dailyGoal != nil {
                Text("The streak counts days in a row on which the goal as it is now was met. While today's goal is not met yet, it runs through yesterday. Words are correct words in sentences; code does not count.")
                    .font(Brand.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Today's progress toward the goal as a ring, with the count in the middle.
struct GoalRing: View {
    let status: GoalStatus

    var body: some View {
        ZStack {
            Circle().stroke(Brand.line, lineWidth: 11)
            Circle().trim(from: 0, to: min(1, max(0, status.fraction)))
                .stroke(status.isMet ? Brand.good : Brand.ember, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(status.progress)").font(Brand.display(28)).kerning(-0.8).lineLimit(1).minimumScaleFactor(0.5)
                Text("of \(status.goal.target) \(status.goal.kind == .activeMinutes ? "min" : "words")")
                    .font(Brand.caption2).foregroundStyle(Brand.muted).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 16)
        }
        .padding(6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily goal: \(status.progress) of \(status.goal.target)")
    }
}

/// The number the Overview leads with, and how it moved day by day.
struct SpeedHero: View {
    let label: String
    let value: String
    let unit: String
    let note: String
    /// Oldest first. Fewer than two days draws no line.
    let days: [(day: String, speed: Double)]

    var body: some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(Brand.callout).foregroundStyle(Brand.muted)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(value).font(Brand.display(88)).kerning(-3.5).lineLimit(1).minimumScaleFactor(0.6)
                    Text(unit).font(Brand.title3).foregroundStyle(Brand.muted)
                }
                Text(note).font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 200, alignment: .leading)
            if days.count > 1 {
                let low = days.map(\.speed).min() ?? 0
                let high = days.map(\.speed).max() ?? 1
                let pad = max((high - low) * 0.6, high * 0.08, 1)
                Chart(days, id: \.day) { entry in
                    let x = String(entry.day.suffix(5))
                    AreaMark(x: .value("Day", x), yStart: .value("Floor", max(low - pad, 0)), yEnd: .value(unit, entry.speed))
                        .foregroundStyle(Brand.ember.opacity(0.14))
                    LineMark(x: .value("Day", x), y: .value(unit, entry.speed))
                        .foregroundStyle(Brand.ember)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    if entry.day == days.last?.day {
                        PointMark(x: .value("Day", x), y: .value(unit, entry.speed))
                            .foregroundStyle(Brand.ember).symbolSize(70)
                            .annotation(position: .top, spacing: 4) {
                                Text(String(format: entry.speed < 20 ? "%.1f" : "%.0f", entry.speed))
                                    .font(Brand.figures(11, weight: .semibold)).foregroundStyle(Brand.text)
                            }
                    }
                }
                .chartYScale(domain: max(low - pad, 0)...(high + pad))
                .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Brand.line)
                    AxisValueLabel().font(Brand.figures(10)).foregroundStyle(Brand.muted)
                } }
                // Only the ends are named: seven dates do not fit under a line this short.
                .chartXAxis { AxisMarks(preset: .aligned, values: [String(days[0].day.suffix(5)), String(days[days.count - 1].day.suffix(5))]) { _ in
                    AxisValueLabel().font(Brand.figures(10)).foregroundStyle(Brand.muted)
                } }
                .frame(minWidth: 150, maxWidth: .infinity, minHeight: 130, maxHeight: 150)
                .accessibilityLabel("\(label) by day")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .cardSurface(radius: 18)
    }
}

/// The weekly report: last complete week against the one before, and one tip.
struct LastWeekCard: View {
    let report: WeeklyReport
    /// Given when the card should carry the switch for the report's notification.
    var model: DashboardModel?
    var shareCard: ShareCard?

    var body: some View {
        Card(title: "Last week") {
            Text("\(report.week.from) to \(report.week.to), Monday to Sunday, against the week before")
                .font(Brand.caption).foregroundStyle(.secondary)
            if report.hasData {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    ForEach(ReportText.lines(report), id: \.label) { line in
                        GridRow {
                            Text(line.label).foregroundStyle(.secondary)
                            Text(line.value).monospacedDigit()
                        }
                    }
                }
                if let tip = report.tip {
                    Label(tip.text, systemImage: "lightbulb")
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Brand.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.top, 4).fixedSize(horizontal: false, vertical: true)
                }
                if let shareCard { ShareCardButton(card: shareCard).padding(.top, 4) }
            } else {
                EmptyNote(text: "No typing recorded in that week.")
            }
            if let model {
                Divider()
                WeeklyReportToggle(model: model)
            }
        }
    }
}

struct ModeSplit: View {
    let rows: [(mode: Mode, totals: Totals)]
    /// Bursts typed in Chat in the period: how many, and their median length.
    var chatBursts: (count: Int, medianSeconds: Double?) = (0, nil)

    var body: some View {
        let longest = rows.map(\.totals.activeSeconds).max() ?? 1
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("Mode"); Text("Active"); Text(""); Text("Speed"); Text("Accuracy"); Text("Extra")
            }
            .font(Brand.caption).foregroundStyle(.secondary)
            ForEach(rows, id: \.mode.id) { row in
                GridRow {
                    HStack(spacing: 6) {
                        Circle().fill(ModeStyle.color(row.mode.id)).frame(width: 8, height: 8)
                        Text(row.mode.name)
                    }
                    Text(Format.duration(row.totals.activeSeconds)).monospacedDigit()
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(ModeStyle.color(row.mode.id).opacity(0.75))
                            .frame(width: max(2, geometry.size.width * row.totals.activeSeconds / max(longest, 1)))
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(minWidth: 120, maxHeight: 10)
                    Text(Format.speed(row.totals, rule: row.mode.wordRule)).monospacedDigit()
                    Text(Format.percent(row.totals.accuracy)).monospacedDigit()
                    Text(extra(row)).font(Brand.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The PRD's per-mode extras that these aggregates support.
    private func extra(_ row: (mode: Mode, totals: Totals)) -> String {
        var parts: [String]
        switch row.mode.wordRule {
        case .token:
            let shortcuts = Format.percent(row.totals.shortcutRatio, digits: 0)
            let typing = Format.percent(row.totals.typingShare, digits: 0)
            parts = ["\(shortcuts) shortcuts", "\(typing) typing vs navigating"]
        case .dictionary:
            parts = ["\(row.totals.cleanWords) clean of \(row.totals.words) words"]
        }
        if row.mode.id == Mode.terminal.id {
            parts.append("\(Format.percent(row.totals.retypeRate)) retype rate")
        }
        if row.mode.id == Mode.chat.id, chatBursts.count > 0 {
            let median = chatBursts.medianSeconds.map { ", median \(Format.duration($0))" } ?? ""
            parts.append("\(chatBursts.count) bursts\(median)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Keyboard

struct KeyboardView: View {
    @ObservedObject var model: DashboardModel

    /// Keys need this many presses before an error rate is shown for them.
    static let minimumPresses = 20

    private struct KeySummary {
        var label: String
        var stat: KeyStat
    }

    /// Per physical key: summed stats, labelled with the character it produced most often.
    private var byKeyCode: [UInt16: KeySummary] {
        var result: [UInt16: KeySummary] = [:]
        // Rows arrive most-pressed first, so the first label seen for a key is its commonest character.
        for row in model.keys {
            if var existing = result[row.keyCode] {
                existing.stat.presses += row.stat.presses
                existing.stat.errors += row.stat.errors
                existing.stat.costSeconds += row.stat.costSeconds
                result[row.keyCode] = existing
            } else {
                // Letters are labelled from what the key produced, so other layouts show correctly.
                // Symbol keys keep their printed label: the commonest character may be a shifted one.
                let isLetter = row.char.first?.isLetter ?? false
                result[row.keyCode] = KeySummary(label: isLetter ? row.char.lowercased() : KeyboardLayout.printedLabel(row.keyCode, else: row.char), stat: row.stat)
            }
        }
        return result
    }

    private var symbolStat: KeyStat {
        model.keys.reduce(into: KeyStat()) { sum, row in
            guard let c = row.char.first, c.isPunctuation || c.isSymbol else { return }
            sum.presses += row.stat.presses
            sum.errors += row.stat.errors
        }
    }

    var body: some View {
        let summary = byKeyCode
        let worst = summary.values
            .filter { $0.stat.presses >= Self.minimumPresses && $0.stat.errors > 0 }
            .sorted { ($0.stat.errorRate ?? 0) > ($1.stat.errorRate ?? 0) }
        let maxRate = max(worst.first?.stat.errorRate ?? 0, 0.02)

        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Keyboard", model: model)
            if summary.isEmpty {
                EmptyNote(text: "No key presses recorded for this period.")
            } else {
                Card(title: "Error rate per key") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(KeyboardLayout.rows.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 5) {
                                ForEach(row, id: \.code) { key in
                                    KeyCap(key: key, summary: summary[key.code].map { ($0.label, $0.stat) }, maxRate: maxRate)
                                }
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        Text("0%").font(Brand.caption2).foregroundStyle(.secondary)
                        LinearGradient(colors: [KeyCap.heat(0), KeyCap.heat(1)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 120, height: 8).clipShape(Capsule())
                        Text(Format.percent(maxRate)).font(Brand.caption2).foregroundStyle(.secondary)
                        Text("of presses came after correcting a slip: you meant this key and first hit another. Keys with under \(Self.minimumPresses) presses are not coloured.")
                            .font(Brand.caption2).foregroundStyle(.secondary)
                    }
                }

                let symbols = symbolStat
                if symbols.presses > 0 {
                    Card(title: "Symbols and brackets") {
                        Text("\(Format.percent(symbols.errorRate.map { 1 - $0 })) of \(symbols.presses) symbol presses needed no correction.")
                    }
                }

                KeyboardComparisonCard(rows: model.keyboardStats)

                Card(title: "Keys that cost the most") {
                    if worst.isEmpty {
                        EmptyNote(text: "No key has enough presses and errors yet.")
                    } else {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            GridRow { Text("Key"); Text("Presses"); Text("Error rate"); Text("Time lost") }
                                .font(Brand.caption).foregroundStyle(.secondary)
                            ForEach(Array(worst.sorted { $0.stat.costSeconds > $1.stat.costSeconds }.prefix(8).enumerated()), id: \.offset) { _, key in
                                GridRow {
                                    Text(key.label).font(Brand.body.monospaced())
                                    Text("\(key.stat.presses)").monospacedDigit()
                                    Text(Format.percent(key.stat.errorRate)).monospacedDigit()
                                    Text(Format.duration(key.stat.costSeconds)).monospacedDigit()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct KeyCap: View {
    let key: KeyboardLayout.Key
    let summary: (label: String, stat: KeyStat)?
    let maxRate: Double

    static func heat(_ fraction: Double) -> Color {
        Color(hue: 0.11 - 0.11 * fraction, saturation: 0.25 + 0.6 * fraction, brightness: 0.98 - 0.1 * fraction)
    }

    var body: some View {
        let stat = summary?.stat
        let coloured = (stat?.presses ?? 0) >= KeyboardView.minimumPresses
        let rate = stat?.errorRate ?? 0
        VStack(spacing: 1) {
            Text(key.fixedLabel ?? summary.flatMap { $0.label.isEmpty ? nil : $0.label } ?? key.fallback)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
            Text(coloured && rate > 0 ? Format.percent(rate, digits: rate < 0.1 ? 1 : 0) : " ")
                .font(.system(size: 8)).monospacedDigit()
        }
        .foregroundStyle(coloured ? Color.black.opacity(0.8) : .secondary)
        .frame(width: 40 * key.width + 5 * (key.width - 1), height: 38)
        .background(coloured ? Self.heat(min(1, rate / maxRate)) : Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Key positions of an ANSI keyboard, by virtual key code. Labels come from what the keys produced.
enum KeyboardLayout {
    struct Key {
        var code: UInt16
        var fallback: String
        var width: CGFloat = 1
        var fixedLabel: String?
    }

    private static func keys(_ pairs: [(UInt16, String)]) -> [Key] {
        pairs.map { Key(code: $0.0, fallback: $0.1) }
    }

    /// The label printed on a US keyboard for a key, or `other` for keys not in the layout below.
    static func printedLabel(_ code: UInt16, else other: String) -> String {
        for row in rows {
            if let key = row.first(where: { $0.code == code }) { return key.fixedLabel ?? key.fallback }
        }
        return Format.keyLabel(other)
    }

    static let rows: [[Key]] = [
        keys([(50, "`"), (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"),
              (25, "9"), (29, "0"), (27, "-"), (24, "=")]),
        [Key(code: 48, fallback: "tab", width: 1.5, fixedLabel: "tab")]
            + keys([(12, "q"), (13, "w"), (14, "e"), (15, "r"), (17, "t"), (16, "y"), (32, "u"), (34, "i"),
                    (31, "o"), (35, "p"), (33, "["), (30, "]"), (42, "\\")]),
        keys([(0, "a"), (1, "s"), (2, "d"), (3, "f"), (5, "g"), (4, "h"), (38, "j"), (40, "k"), (37, "l"),
              (41, ";"), (39, "'")])
            + [Key(code: 36, fallback: "return", width: 1.8, fixedLabel: "return")],
        keys([(6, "z"), (7, "x"), (8, "c"), (9, "v"), (11, "b"), (45, "n"), (46, "m"), (43, ","), (47, "."), (44, "/")]),
        [Key(code: 49, fallback: "space", width: 6, fixedLabel: "space")],
    ]
}

// MARK: - Letter pairs

struct BigramsView: View {
    @ObservedObject var model: DashboardModel

    static let minimumCount = 5

    var body: some View {
        let rows = model.bigrams.filter { $0.stat.count >= Self.minimumCount && $0.stat.errors > 0 }
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title: "Letter pairs", model: model, showsModeFilter: false)
            Text("Pairs of letters you meant to type one after the other, ranked by the time slips on them cost: the backspacing and retyping. A slip is charged to the pair you meant, not the one you hit. Pairs are counted across all modes.")
                .font(Brand.callout).foregroundStyle(.secondary)
            if rows.isEmpty {
                EmptyNote(text: "No letter pair has at least \(Self.minimumCount) uses and one error in this period.")
            } else {
                Card(title: "Costliest pairs") {
                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 7) {
                        GridRow { Text("Pair"); Text("Typed"); Text("Errors"); Text("Error rate"); Text("Time lost"); Text("Avg gap") }
                            .font(Brand.caption).foregroundStyle(.secondary)
                        ForEach(Array(rows.prefix(15).enumerated()), id: \.element.bigram) { index, row in
                            GridRow {
                                Text(row.bigram)
                                    .font(Brand.body.monospaced().weight(index < 5 ? .bold : .regular))
                                Text("\(row.stat.count)").monospacedDigit()
                                Text("\(row.stat.errors)").monospacedDigit()
                                Text(Format.percent(row.stat.errorRate)).monospacedDigit()
                                Text(Format.duration(row.stat.costSeconds)).monospacedDigit()
                                Text(row.stat.meanInterval.map { "\(Int(($0 * 1000).rounded())) ms" } ?? "–").monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
    }
}
