import Foundation
import FlurryCore
import FlurryStore
import SwiftUI

/// Everything the dashboard shows, read from the store. The dashboard never talks to the event tap.
/// Main thread only.
public final class DashboardModel: ObservableObject {
    public enum Period: String, CaseIterable, Identifiable {
        case today = "Today"
        case week = "7 days"
        case month = "30 days"

        public var id: String { rawValue }
        var days: Int {
            switch self {
            case .today: return 1
            case .week: return 7
            case .month: return 30
            }
        }
    }

    @Published public var period: Period = .today { didSet { if period != oldValue { reload() } } }
    /// Nil shows all modes together.
    @Published public var modeFilter: String? { didSet { if modeFilter != oldValue { reload() } } }

    @Published public private(set) var totals = Totals.zero
    @Published public private(set) var byMode: [(mode: Mode, totals: Totals)] = []
    /// Per day, for the speed chart. With no mode filter this holds sentence modes only, so that
    /// net words per minute is not diluted by code.
    @Published public private(set) var speedByDay: [(day: String, totals: Totals)] = []
    @Published public private(set) var byHour: [Int: Totals] = [:]
    @Published public private(set) var keys: [KeyStatRow] = []
    @Published public private(set) var bigrams: [BigramRow] = []
    /// Median net speed of bursts of sentences. Nil when the filter picks a mode scored as code.
    @Published public private(set) var medianBurstWPM: Double?
    /// The best two-hour window for sentences, over the last 30 days and whatever the filter.
    @Published public private(set) var peak: Insights.PeakWindow?
    /// Days in the last 30 with sentences typed, which is what peak hours need.
    @Published public private(set) var daysWithData = 0
    /// Bursts typed in Chat in the period: how many, and their median length.
    @Published public private(set) var chatBursts: (count: Int, medianSeconds: Double?) = (0, nil)
    /// The daily goal with today's progress and the streak, whatever the period and filter. Nil when no goal is set.
    @Published public private(set) var goal: GoalStatus?
    /// The last complete Monday-to-Sunday week against the one before, whatever the period and filter.
    @Published public private(set) var weeklyReport: WeeklyReport?
    /// The shareable card for that same week.
    @Published public private(set) var shareCard: ShareCard?
    /// Where typing is slipping, over the last 7 days against the 7 before, whatever the period and filter.
    @Published public private(set) var improvements: [Improvement] = []
    /// Days with typing in the last 14: below `Improvements.minimumDaysWithData` there is too little to compare.
    @Published public private(set) var improvementDays = 0
    /// Time in the period when another app's secure input hid the keys, per holding app, longest first.
    @Published public private(set) var blindByHolder: [(holder: String, seconds: Double)] = []
    /// Dictations in the period: how many, and the seconds spent speaking.
    @Published public private(set) var voice = VoiceTotals()
    @Published public private(set) var voiceByHour: [Int: VoiceTotals] = [:]
    @Published public private(set) var voiceByDay: [String: VoiceTotals] = [:]
    /// The figures of the Voice page for the period, with the person's own typing to compare against.
    @Published public private(set) var voiceInsights = VoiceInsights(totals: VoiceTotals(), typingSeconds: 0, typingWPM: nil)
    /// Typing per keyboard and layout in the period, whatever the mode filter.
    @Published public private(set) var keyboardStats: [KeyboardStatRow] = []
    @Published public private(set) var inventory: [TableInventory] = []
    @Published public private(set) var samples: [String: TableSample] = [:]
    @Published public private(set) var sizeOnDisk = 0
    @Published public private(set) var settings = UserSettings()
    @Published public private(set) var agent: AgentState?
    @Published public var errorMessage: String?

    public let store: Store
    private let now: () -> Date

    /// `now` is injectable so simulated data can be rendered as of a fixed date.
    public init(store: Store, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
        reload()
    }

    public var range: DayRange { .last(period.days, now: now()) }

    public var blindSeconds: Double { blindByHolder.reduce(0) { $0 + $1.seconds } }

    public func mode(id: String) -> Mode {
        settings.rules.mode(id: id) ?? Mode(id: id, name: id.capitalized, wordRule: .dictionary)
    }

    /// The word rule of the mode the filter picks, or nil when all modes are shown.
    public var filteredRule: WordRule? { modeFilter.map { mode(id: $0).wordRule } }

    public func reload() {
        do {
            let range = self.range
            settings = try store.loadSettings()
            agent = try store.loadAgentState()
            totals = try store.totals(in: range, mode: modeFilter)
            byMode = try store.totalsByMode(in: range)
                .map { (mode: mode(id: $0.key), totals: $0.value) }
                .sorted { $0.totals.activeSeconds > $1.totals.activeSeconds }
            // Sentence figures leave code out: with no filter they read the dictionary-rule modes only.
            let sentenceModes = settings.rules.modeIDs(rule: .dictionary)
            speedByDay = try store.totalsByDay(in: range, mode: modeFilter, modes: sentenceModes)
            byHour = try store.totalsByHour(in: range, mode: modeFilter)
            keys = try store.keyStats(in: range, mode: modeFilter)
            bigrams = try store.bigrams(in: range)
            blindByHolder = try store.blindByHolder(in: range)
            voice = try store.voiceTotals(in: range)
            voiceByHour = try store.voiceByHour(in: range)
            voiceByDay = try store.voiceByDay(in: range)
            // Typing over the whole period and every mode, whatever the mode filter says: dictation has no modes.
            let typed = try store.totalsByMode(in: range).map { (mode: mode(id: $0.key), totals: $0.value) }
            // The speed to compare with is the month's, so a thin day does not swing the estimate.
            let monthOfTyping = try store.totalsByMode(in: .last(VoiceInsights.typingSpeedDays, now: now()))
                .map { (mode: mode(id: $0.key), totals: $0.value) }
            voiceInsights = VoiceInsights(
                totals: voice, typingSeconds: typed.reduce(0) { $0 + $1.totals.activeSeconds },
                typingWPM: monthOfTyping.splitByRule().sentences.netWPM, days: voiceByDay.count,
                streak: VoiceInsights.streak(days: try store.voiceDays(), today: now())
            )
            keyboardStats = try store.keyboardStats(in: range)
            medianBurstWPM = filteredRule == .token
                ? nil
                : Insights.medianBurstNetWPM(try store.bursts(in: range, mode: modeFilter, modes: sentenceModes))
            let chat = try store.bursts(in: range, mode: Mode.chat.id)
            chatBursts = (chat.count, Insights.medianBurstSeconds(chat))

            // Peak hours always look at the last 30 days: they need at least a week to mean anything.
            let month = DayRange.last(30, now: now())
            daysWithData = try store.daysWithData(in: month, modes: sentenceModes)
            peak = Insights.peakWindow(
                byHour: try store.totalsByHour(in: month, modes: sentenceModes), daysWithData: daysWithData
            )

            goal = try store.goalStatus(settings: settings, now: now())
            weeklyReport = try store.weeklyReport(settings: settings, now: now())
            shareCard = try store.shareCard(settings: settings, now: now())
            try reloadImprovements()

            inventory = try store.inventory()
            samples = Dictionary(uniqueKeysWithValues: try inventory.map { ($0.table, try store.sample(table: $0.table, limit: 6)) })
            sizeOnDisk = store.sizeOnDisk
            errorMessage = nil
        } catch {
            errorMessage = "Could not read the database: \(error)"
        }
    }

    /// Changes settings and tells the agent, which applies them at once.
    public func update(_ change: (inout UserSettings) -> Void) {
        do {
            settings = try store.updateSettings(change)
            Store.notifySettingsChanged()
            // The goal card follows the setting at once.
            goal = try store.goalStatus(settings: settings, now: now())
            try reloadImprovements()
        } catch {
            errorMessage = "Could not save settings: \(error)"
        }
    }

    private func reloadImprovements() throws {
        improvements = try store.improvements(settings: settings, now: now())
        improvementDays = try store.improvementDaysWithData(now: now())
    }

    /// Reads the agent's state again, for what it reports after a settings change.
    public func reloadAgent() {
        do {
            agent = try store.loadAgentState()
        } catch {
            errorMessage = "Could not read the database: \(error)"
        }
    }

    public func deleteAllData() {
        do {
            try store.deleteAllData()
        } catch {
            errorMessage = "Could not delete the data: \(error)"
        }
        reload()
    }
}

enum ModeStyle {
    static func color(_ id: String) -> Color {
        switch id {
        // One family, as the website draws its bars: ember and its shades, then the warm greys.
        case "coding": return Brand.ember
        case "prose": return Brand.text
        case "prompting": return Color(nsColor: NSColor(hex: 0xFFA98A))
        case "chat": return Color(nsColor: NSColor(hex: 0xB93A15))
        case "terminal": return Color(nsColor: NSColor(hex: 0x8F8A81))
        case "browser": return Color(nsColor: NSColor(hex: 0x6E6A63))
        case "other": return Color(nsColor: NSColor(hex: 0x57534D))
        default: return Color(nsColor: NSColor(hex: 0x7A3A22))
        }
    }
}
