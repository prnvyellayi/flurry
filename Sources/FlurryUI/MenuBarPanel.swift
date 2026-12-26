import Charts
import FlurryCore
import SwiftUI

/// What the menu-bar panel shows. The agent fills it in; the view only draws it.
public struct PanelSnapshot {
    public enum Status: Equatable {
        case notSetUp
        case needsPermission
        case paused(until: Date?)
        case blind(holder: String)
        case excluded(app: String)
        case capturing(mode: Mode, app: String?)
        case off
    }

    public var status: Status = .off
    public var today = Totals.zero
    public var byMode: [(mode: Mode, totals: Totals)] = []
    public var byHour: [Int: Totals] = [:]
    /// The burst being typed, once it has run long enough for its speed to mean something.
    public var live: LiveBurst?
    public var blindSeconds: Double = 0
    /// Today's dictations: how many times a dictation app typed for the person, and the seconds spent speaking.
    public var voice = VoiceTotals()
    /// The daily goal with today's progress and the streak. Nil when no goal is set.
    public var goal: GoalStatus?
    /// Warnings worth a line: a composing input method, the last error.
    public var notes: [String] = []
    /// A quiet line: a newer version that will not install by itself, with the command that does.
    public var updateAvailable: String?
    /// A newer version this copy can install by itself: the panel offers it with a button.
    public var updateButton: String?
    /// The button was pressed: the install is under way and Flurry is about to restart.
    public var updating = false
    /// "Flurry updated to X", shown for the rest of the day after an update.
    public var updatedNote: String?
    /// The permission was granted before an update and is not now.
    public var permissionDroppedByUpdate = false

    public init() {}
}

public final class PanelModel: ObservableObject {
    @Published public var snapshot = PanelSnapshot()
    public init() {}
}

public struct PanelActions {
    public var pause: () -> Void = {}
    public var pauseForAnHour: () -> Void = {}
    public var resume: () -> Void = {}
    public var setUp: () -> Void = {}
    public var openDashboard: () -> Void = {}
    public var openStore: () -> Void = {}
    public var quit: () -> Void = {}
    public var installUpdate: () -> Void = {}

    public init() {}
}

/// The widget that drops down from the menu-bar item: today at a glance, with no window to manage.
public struct MenuBarPanelView: View {
    @ObservedObject var model: PanelModel
    let actions: PanelActions

    public static let width: CGFloat = 340

    public init(model: PanelModel, actions: PanelActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        let s = model.snapshot
        VStack(alignment: .leading, spacing: 14) {
            statusRow(s.status)

            if let prompt = Self.setupPrompt(s.status) {
                // Nothing can be measured yet, so say what to do instead of showing empty numbers.
                Text(prompt).font(.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                Button(action: actions.setUp) {
                    Text("Set up Flurry").frame(maxWidth: .infinity)
                }
                .buttonStyle(InverseButtonStyle())
            }

            if !s.today.isEmpty {
            HStack(alignment: .bottom, spacing: 12) {
                hero(s)
                VStack(alignment: .trailing, spacing: 5) {
                    sideStat(Format.percent(s.today.accuracy), label: "accurate")
                        .help("Share of typed characters you did not delete.")
                    sideStat(Format.duration(s.today.activeSeconds), label: "typing")
                        .help("Time actually spent typing today. Pauses longer than a few seconds are left out.")
                }
            }

            }

            if s.today.isEmpty {
                if Self.setupPrompt(s.status) == nil {
                Text(Self.emptyMessage(s.status))
                    .font(.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    sectionLabel("Typing by hour")
                    hourChart(s.byHour)
                }
                // A mode with time at the keyboard but nothing typed is left out.
                let typedModes = s.byMode.filter { $0.totals.hasTyping }
                if !typedModes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        sectionLabel("Where you typed")
                        modeRows(typedModes)
                    }
                }
            }

            if s.voice.dictations > 0 {
                Label(Self.voiceLine(s.voice), systemImage: "mic")
                    .font(.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }

            if let goal = s.goal, Self.setupPrompt(s.status) == nil {
                goalLine(goal)
            }

            if s.blindSeconds > 0 {
                Label("\(Format.duration(s.blindSeconds)) today could not be measured: a password field or secure input hid your keys.", systemImage: "eye.slash")
                    .font(.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            if s.permissionDroppedByUpdate, s.status == .needsPermission {
                Label("The last update dropped this permission. Turn Flurry on again; later updates keep it.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Brand.emberText).fixedSize(horizontal: false, vertical: true)
            }
            if let updated = s.updatedNote {
                Label(updated, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Brand.muted)
            }
            if let available = s.updateAvailable {
                Label(available, systemImage: "arrow.down.circle").font(.caption).foregroundStyle(Brand.muted)
            }
            if let version = s.updateButton {
                HStack(spacing: 8) {
                    Label(s.updating ? "Updating to \(version). Flurry restarts in a moment." : "Flurry \(version) is available",
                          systemImage: "arrow.down.circle")
                        .font(.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !s.updating {
                        Button("Update now") { actions.installUpdate() }
                            .buttonStyle(.plain).font(.caption.weight(.semibold)).foregroundStyle(Brand.emberText)
                            .help("Backs up your stats, installs the update and restarts Flurry")
                    }
                }
            }
            ForEach(s.notes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Brand.emberText).fixedSize(horizontal: false, vertical: true)
            }

            controls(s.status)
        }
        .padding(18)
        .frame(width: Self.width)
        .foregroundStyle(Brand.text)
        .background(Brand.panel)
    }

    /// What to tell someone who has not finished setting up, or nil once capture can run.
    static func setupPrompt(_ status: PanelSnapshot.Status) -> String? {
        switch status {
        case .notSetUp:
            return "Flurry measures how you type, never what you type. It starts once you have read and accepted its privacy rules."
        case .needsPermission:
            return "macOS needs your permission before Flurry can measure typing. Turn on Flurry under System Settings → Privacy & Security → Input Monitoring."
        default:
            return nil
        }
    }

    /// What to say when there are no numbers for today yet.
    /// Today's dictations in a line: "3 dictations today · 41s speaking".
    static func voiceLine(_ voice: VoiceTotals) -> String {
        let count = "\(voice.dictations) dictation\(voice.dictations == 1 ? "" : "s") today"
        return voice.seconds >= 1 ? "\(count) · \(Format.duration(voice.seconds)) speaking" : count
    }

    static func emptyMessage(_ status: PanelSnapshot.Status) -> String {
        switch status {
        case .paused: return "Nothing typed yet today, and capture is paused. Nothing is measured until you resume."
        case .excluded: return "Nothing typed yet today. This app is excluded; typing in other apps will show up here."
        case .blind: return "Nothing measured yet today. A password field or secure input is hiding your keys right now."
        default: return "Nothing typed yet today. Start typing in any app and your speed appears here."
        }
    }

    /// The one number to read at a glance: speed right now while typing, today's speed otherwise.
    private func hero(_ s: PanelSnapshot) -> some View {
        let split = s.byMode.splitByRule()
        // Sentences are scored in words. A day of nothing but code is scored in lines instead.
        let codeOnly = s.live == nil && split.sentences.isEmpty && !split.code.isEmpty
        let isLive = s.live != nil
        let value = codeOnly ? Format.linesPerMinute(split.code.linesPerMinute) : Format.wpm(s.live?.netWPM ?? split.sentences.netWPM)
        let caption = isLive ? "right now" : (codeOnly ? "today, in code" : "today, in sentences")
        return HStack(alignment: .lastTextBaseline, spacing: 8) {
            Text(value)
                .font(Brand.display(72)).kerning(-2.5)
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 1) {
                Text(codeOnly ? "lines/min" : "wpm")
                HStack(spacing: 5) {
                    if isLive {
                        Circle().fill(Brand.good).frame(width: 6, height: 6)
                    }
                    Text(caption).foregroundStyle(isLive ? Brand.text : Brand.muted)
                }
            }
            .font(.callout).foregroundStyle(Brand.muted)
        }
        .help(codeOnly
            ? "Return presses per minute of typing in code."
            : "Correct words per minute of typing. A word you got wrong and then fixed counts as correct; punctuation and spaces are not counted. Code is scored in lines, below.")
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sideStat(_ value: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(value).font(Brand.figures(13, weight: .semibold))
            Text(label).font(.caption).foregroundStyle(Brand.muted)
        }
        .fixedSize()
    }

    /// One compact line for the daily goal, over a thin bar of today's progress.
    private func goalLine(_ goal: GoalStatus) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: goal.isMet ? "checkmark.circle.fill" : "target")
                    .foregroundStyle(goal.isMet ? Brand.good : Brand.muted)
                Text(goal.line).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .font(.callout)
            GoalBar(fraction: goal.fraction, met: goal.isMet).frame(height: 5)
        }
        .padding(12)
        .background(Brand.chip, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .help(goal.goal.kind == .activeMinutes
            ? "Minutes of active typing today against your daily goal. The streak counts days in a row the goal was met."
            : "Correct words in sentences today against your daily goal; code does not count. The streak counts days in a row the goal was met.")
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Brand.muted)
    }

    // MARK: - Pieces

    private func statusRow(_ status: PanelSnapshot.Status) -> some View {
        let (color, text) = Self.describe(status)
        return HStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(text).font(.callout.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Brand.chip, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            Spacer(minLength: 0)
        }
    }

    static func describe(_ status: PanelSnapshot.Status) -> (Color, String) {
        switch status {
        case .notSetUp: return (.gray, "Not set up: nothing is measured")
        case .needsPermission: return (.orange, "Waiting for Input Monitoring permission")
        case .paused(let until):
            return (.gray, until.map { "Paused until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Paused")
        case .blind(let holder): return (.gray, "Blind: \(holder) is holding secure input")
        case .excluded(let app): return (.red, "\(app) is excluded: nothing is recorded")
        case .capturing(let mode, let app): return (ModeStyle.color(mode.id), mode.name + (app.map { " · \($0)" } ?? ""))
        case .off: return (.gray, "Not capturing")
        }
    }

    private func hourChart(_ byHour: [Int: Totals]) -> some View {
        // Show the working day, widened to wherever there is data.
        let hours = byHour.filter { $0.value.activeSeconds >= 1 }.keys
        let first = min(hours.min() ?? 9, 9)
        let last = max(hours.max() ?? 18, 18)
        let peak = byHour.max { $0.value.activeSeconds < $1.value.activeSeconds }?.key
        return Chart(first...last, id: \.self) { hour in
            BarMark(x: .value("Hour", hour), y: .value("Minutes", (byHour[hour]?.activeSeconds ?? 0) / 60), width: .fixed(14))
                .foregroundStyle(hour == peak ? Brand.ember : Brand.bar)
                .cornerRadius(3)
        }
        .chartXScale(domain: (Double(first) - 0.6)...(Double(last) + 0.6))
        .chartXAxis {
            // The last hour is left unlabelled: its label would run off the edge.
            AxisMarks(values: Array(stride(from: first, to: last, by: 3))) { value in
                AxisValueLabel { Text(String(format: "%02d", value.as(Int.self) ?? 0)).font(Brand.figures(10)).foregroundStyle(Brand.muted) }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 2)) { _ in
                AxisGridLine().foregroundStyle(Brand.line)
                AxisValueLabel().font(Brand.figures(10)).foregroundStyle(Brand.muted)
            }
        }
        .frame(height: 74)
    }

    private func modeRows(_ rows: [(mode: Mode, totals: Totals)]) -> some View {
        let longest = max(rows.map(\.totals.activeSeconds).max() ?? 1, 1)
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            ForEach(rows.prefix(4), id: \.mode.id) { row in
                GridRow {
                    Text(row.mode.name).font(.callout)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Brand.track)
                            Capsule()
                                .fill(ModeStyle.color(row.mode.id))
                                .frame(width: max(4, geometry.size.width * row.totals.activeSeconds / longest))
                        }
                    }
                    .frame(height: 6)
                    Text(Format.duration(row.totals.activeSeconds)).font(Brand.figures(11)).foregroundStyle(Brand.muted)
                        .gridColumnAlignment(.trailing)
                    Text(Format.speed(row.totals, rule: row.mode.wordRule)).font(Brand.figures(11, weight: .semibold))
                        .gridColumnAlignment(.trailing)
                }
            }
        }
    }

    @ViewBuilder private func controls(_ status: PanelSnapshot.Status) -> some View {
        HStack(spacing: 8) {
            switch status {
            case .notSetUp, .needsPermission:
                EmptyView()
            case .paused:
                Button("Resume", action: actions.resume).buttonStyle(QuietButtonStyle())
            default:
                Button("Pause", action: actions.pause).buttonStyle(QuietButtonStyle())
                Button("1 hour", action: actions.pauseForAnHour).buttonStyle(QuietButtonStyle())
                    .help("Pause for one hour")
            }
            Spacer(minLength: 0)
            Button("Dashboard", action: actions.openDashboard).buttonStyle(InverseButtonStyle())
            Menu {
                Button("What We Store…", action: actions.openStore)
                Divider()
                Button("Quit Flurry", action: actions.quit)
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(Brand.muted)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

/// A thin progress bar for the daily goal: green once the goal is met.
struct GoalBar: View {
    let fraction: Double
    let met: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.line)
                Capsule().fill(met ? Brand.good : Brand.ember)
                    .frame(width: max(0, geometry.size.width * min(1, max(0, fraction))))
            }
        }
    }
}
