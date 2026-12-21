import Foundation

/// One place where a person's typing is slipping, with the figures behind it and one thing to try.
///
/// Everything here is worked out from counts and timings the store already holds. A letter pair may
/// be named; no word or sentence ever is.
public struct Improvement: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case letterPairs, accuracy, speed, timeOfDay, shortcuts, missedGoal, noGoal, fatigue
    }

    /// Where the dashboard can take the person from a finding.
    public enum Action: Equatable, Sendable {
        /// Open Practice, which drills the costliest pairs. The pair is the one the finding names.
        case practice(pair: String)
        /// Open the Overview, where the shortcut coach card is.
        case shortcuts
        /// Open the Overview, where the daily goal card is.
        case setGoal
        case changeGoal
        /// Switch on the fatigue nudge.
        case turnOnFatigueNudge

        /// The button's words.
        public var label: String {
            switch self {
            case .practice(let pair): return "Practise \(pair)"
            case .shortcuts: return "See the shortcuts"
            case .setGoal: return "Set a goal"
            case .changeGoal: return "Change the goal"
            case .turnOnFatigueNudge: return "Turn on the fatigue nudge"
            }
        }
    }

    public var kind: Kind
    /// What is slipping, in plain words.
    public var title: String
    /// The numbers it rests on, from this person's own data, with the period.
    public var evidence: String
    /// One concrete thing to try. Never a promise that it will work.
    public var advice: String
    public var action: Action?
    /// Seconds lost in the last 7 days, where that can be estimated. Findings with an estimate come first.
    public var estimatedSecondsLost: Double?
    /// How big the drop is, as a fraction, for ordering findings that have no time estimate.
    public var size: Double

    public var id: String { kind.rawValue + (qualifier.map { "-" + $0 } ?? "") }
    /// Tells two findings of one kind apart (the kind of typing, the pair).
    var qualifier: String?

    init(kind: Kind, title: String, evidence: String, advice: String, action: Action? = nil,
         estimatedSecondsLost: Double? = nil, size: Double, qualifier: String? = nil) {
        self.kind = kind
        self.title = title
        self.evidence = evidence
        self.advice = advice
        self.action = action
        self.estimatedSecondsLost = estimatedSecondsLost
        self.size = size
        self.qualifier = qualifier
    }
}

/// The figures the findings are worked out from. The store gathers them; nothing here is text.
public struct ImprovementInputs: Sendable {
    /// One kind of typing (a mode), the last 7 days against the 7 before.
    public struct ModeFigures: Sendable {
        public var id: String
        public var name: String
        /// Scored in lines, not words.
        public var isCode: Bool
        public var recent: Totals
        public var previous: Totals

        public init(id: String, name: String, isCode: Bool, recent: Totals, previous: Totals) {
            self.id = id
            self.name = name
            self.isCode = isCode
            self.recent = recent
            self.previous = previous
        }
    }

    /// Days with typing in the last 14.
    public var daysWithData: Int
    /// Letter pairs of the last 7 days, costliest first.
    public var pairs: [(bigram: String, stat: BigramStat)]
    public var modes: [ModeFigures]
    /// All modes, last 7 days and the 7 before.
    public var recent: Totals
    public var previous: Totals
    /// Per hour of day over the last 30 days, sentence modes only, and the days with such typing.
    public var hourly: [Int: Totals]
    public var hourlyDays: Int
    public var goal: DailyGoal?
    /// Progress towards the goal on each of the 6 days before today, oldest first.
    public var goalDays: [(day: String, progress: Int)]
    /// Finished bursts of the last 14 days.
    public var bursts: [BurstRecord]
    public var fatigueNudgesOn: Bool

    public init(
        daysWithData: Int = 0, pairs: [(bigram: String, stat: BigramStat)] = [], modes: [ModeFigures] = [],
        recent: Totals = .zero, previous: Totals = .zero, hourly: [Int: Totals] = [:], hourlyDays: Int = 0,
        goal: DailyGoal? = nil, goalDays: [(day: String, progress: Int)] = [], bursts: [BurstRecord] = [],
        fatigueNudgesOn: Bool = false
    ) {
        self.daysWithData = daysWithData
        self.pairs = pairs
        self.modes = modes
        self.recent = recent
        self.previous = previous
        self.hourly = hourly
        self.hourlyDays = hourlyDays
        self.goal = goal
        self.goalDays = goalDays
        self.bursts = bursts
        self.fatigueNudgesOn = fatigueNudgesOn
    }
}

/// Where a person's typing is slipping, from counts and timings alone.
///
/// Every finding has a minimum sample and a minimum size of difference. Below either, it is not
/// shown: the list is never padded. The differences are between the last 7 days and the 7 before,
/// or between an hour band and the person's own norm; nothing is compared with other people.
public enum Improvements {
    public static let maximumFindings = 5

    // MARK: Minimums

    /// Days with typing in the last 14 before anything is said: with fewer, "last week" is a day or two.
    public static let minimumDaysWithData = 3

    /// A pair needs this many uses in 7 days: the Practice page's own floor is 5, which says little about a rate.
    public static let minimumPairUses = 30
    /// ... and this many slips, so one stumble on a rare pair is not named.
    public static let minimumPairErrors = 3
    /// ... and this much correction time lost: below it, drilling the pair would not be worth the sitting.
    public static let minimumPairSecondsLost = 10.0
    /// Pairs named in the evidence, the first one being the one to practise.
    public static let pairsNamed = 3

    /// Characters typed in each of the two weeks. At about 5% deleted, 2,000 characters put the
    /// noise in a week's accuracy near half a point, so a 1.5 point drop is about three times that.
    public static let minimumAccuracyChars = 2000
    public static let minimumAccuracyDrop = 0.015

    /// Active typing in each of the two weeks: under 20 minutes a speed moves by chance.
    public static let minimumSpeedSeconds = 20.0 * 60
    /// A tenth slower. Weekly speed in one kind of typing swings by a few percent with no cause.
    public static let minimumSpeedDrop = 0.10

    /// Time of day: as many days as peak hours need, 30 minutes of typing and 1,000 characters in
    /// the two-hour band, and a gap from the person's own norm too big for one bad afternoon to cause.
    public static let minimumHourDays = Insights.peakMinimumDays
    public static let minimumBandSeconds = 30.0 * 60
    public static let minimumBandChars = 1000
    public static let minimumBandSpeedDrop = 0.15
    public static let minimumBandAccuracyDrop = 0.02

    /// Long runs of arrows or single deletes in 7 days. One run is an accident; ten is a habit.
    public static let minimumShortcutRuns = 10

    /// Missed goal days among the 6 before today (today is still open).
    public static let minimumMissedGoalDays = 3
    /// No goal is suggested only to someone who types most days: 5 of the last 14.
    public static let minimumDaysForGoalSuggestion = 5

    /// Fatigue: sessions of at least this many kept ten-minute windows, as the live detector needs.
    public static let minimumFatigueSessions = 4
    /// Of those, at least this many must show the slowdown and a rising backspace share, and at least half.
    public static let minimumFatiguedSessions = 3

    private static let windowDays = 7.0

    // MARK: Entry point

    /// The findings, most costly first, at most `maximumFindings`.
    ///
    /// Ordered by estimated seconds lost in the last 7 days where there is an estimate (letter pairs,
    /// accuracy, speed, time of day), then the rest by size of the drop.
    public static func findings(_ input: ImprovementInputs) -> [Improvement] {
        guard input.daysWithData >= minimumDaysWithData else { return [] }
        var found: [Improvement] = []
        found += letterPairs(input).map { [$0] } ?? []
        found += accuracy(input).map { [$0] } ?? []
        found += speed(input).map { [$0] } ?? []
        found += timeOfDay(input).map { [$0] } ?? []
        found += shortcuts(input).map { [$0] } ?? []
        found += consistency(input).map { [$0] } ?? []
        found += fatigue(input).map { [$0] } ?? []

        let order = Improvement.Kind.allCases
        found.sort { a, b in
            switch (a.estimatedSecondsLost, b.estimatedSecondsLost) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                if a.size != b.size { return a.size > b.size }
                return order.firstIndex(of: a.kind)! < order.firstIndex(of: b.kind)!
            }
        }
        return Array(found.prefix(maximumFindings))
    }

    // MARK: Letter pairs

    static func letterPairs(_ input: ImprovementInputs) -> Improvement? {
        let usable = input.pairs.filter {
            DrillBuilder.isDrillable($0.bigram) && $0.stat.count >= minimumPairUses
                && $0.stat.errors >= minimumPairErrors && $0.stat.costSeconds >= minimumPairSecondsLost
        }
        guard let top = usable.first else { return nil }
        func line(_ p: (bigram: String, stat: BigramStat)) -> String {
            "\(p.bigram): \(Format.percent(p.stat.errorRate)) of \(p.stat.count) uses, \(Format.duration(p.stat.costSeconds)) lost"
        }
        var evidence = line(top) + " in the last 7 days."
        let others = usable.dropFirst().prefix(pairsNamed - 1)
        if !others.isEmpty { evidence += " Next: " + others.map(line).joined(separator: "; ") + "." }
        return Improvement(
            kind: .letterPairs,
            title: "\(top.bigram) costs you the most time",
            evidence: evidence,
            advice: "Try a few short drills on \(top.bigram) in Practice. No study shows drills improve everyday typing; Practice compares your real-work error rate before and after so you can see for yourself.",
            action: .practice(pair: top.bigram),
            estimatedSecondsLost: top.stat.costSeconds, size: top.stat.errorRate ?? 0, qualifier: top.bigram
        )
    }

    // MARK: Accuracy

    private struct Candidate {
        var name: String?
        var recent: Totals
        var previous: Totals
    }

    static func accuracy(_ input: ImprovementInputs) -> Improvement? {
        var candidates = [Candidate(name: nil, recent: input.recent, previous: input.previous)]
        candidates += input.modes.map { Candidate(name: $0.name, recent: $0.recent, previous: $0.previous) }
        var best: (candidate: Candidate, drop: Double)?
        for c in candidates {
            guard c.recent.chars >= minimumAccuracyChars, c.previous.chars >= minimumAccuracyChars,
                  let now = c.recent.accuracy, let before = c.previous.accuracy else { continue }
            let drop = before - now
            // The 1e-9 keeps a drop of exactly the minimum, which floating point may put a hair under.
            guard drop >= minimumAccuracyDrop - 1e-9 else { continue }
            if best == nil || drop > best!.drop + 1e-12 { best = (c, drop) }
        }
        guard let (c, drop) = best, let now = c.recent.accuracy, let before = c.previous.accuracy else { return nil }
        // Extra deleted characters, at what correcting a deleted character cost this week.
        var cost: Double?
        if c.recent.deleted > 0, let extra = c.recent.retypeRate.flatMap({ r in c.previous.retypeRate.map { max(0, r - $0) } }) {
            cost = extra * Double(c.recent.chars) * c.recent.correctionSeconds / Double(c.recent.deleted)
        }
        let where_ = c.name.map { " in \($0)" } ?? ""
        return Improvement(
            kind: .accuracy,
            title: "Accuracy is down\(where_)",
            evidence: "\(Format.percent(now)) in the last 7 days, \(Format.percent(before)) in the 7 days before (\(String(format: "%.1f", drop * 100)) points lower; \(c.recent.chars) and \(c.previous.chars) characters typed).",
            advice: "Try typing a little slower\(c.name.map { " in \($0)" } ?? "") for a few days and watch whether the figure moves. It may also be a different keyboard or a tired stretch; check the keyboard and hour cards.",
            action: nil, estimatedSecondsLost: cost, size: drop, qualifier: c.name?.lowercased()
        )
    }

    // MARK: Speed

    private static func rate(_ t: Totals, isCode: Bool) -> Double? {
        isCode ? t.linesPerMinute : t.netWPM
    }

    static func speed(_ input: ImprovementInputs) -> Improvement? {
        var best: (mode: ImprovementInputs.ModeFigures, drop: Double, now: Double, before: Double)?
        for m in input.modes {
            guard m.recent.activeSeconds >= minimumSpeedSeconds, m.previous.activeSeconds >= minimumSpeedSeconds,
                  let now = rate(m.recent, isCode: m.isCode), let before = rate(m.previous, isCode: m.isCode),
                  before > 0 else { continue }
            let drop = 1 - now / before
            guard drop >= minimumSpeedDrop - 1e-9 else { continue }
            if best == nil || drop > best!.drop { best = (m, drop, now, before) }
        }
        guard let (m, drop, now, before) = best else { return nil }
        // Time the same typing would have taken at last week's speed, against what it took.
        let lost = max(0, m.recent.activeSeconds - m.recent.activeSeconds * now / before)
        let unit = m.isCode ? "lines/min" : "wpm"
        func fmt(_ v: Double) -> String { m.isCode ? Format.linesPerMinute(v) : Format.wpm(v) }
        return Improvement(
            kind: .speed,
            title: "You are typing slower in \(m.name)",
            evidence: "\(fmt(now)) \(unit) in the last 7 days, \(fmt(before)) \(unit) in the 7 days before (\(Int((drop * 100).rounded()))% slower; \(Format.duration(m.recent.activeSeconds)) and \(Format.duration(m.previous.activeSeconds)) of active typing).",
            advice: "Look at what changed in \(m.name): a different keyboard or layout, other hours, a new kind of work. Letter pairs and the hour card on the Overview show where the time goes.",
            action: nil, estimatedSecondsLost: lost, size: drop, qualifier: m.id
        )
    }

    // MARK: Time of day

    static func timeOfDay(_ input: ImprovementInputs) -> Improvement? {
        guard input.hourlyDays >= minimumHourDays else { return nil }
        let overall = input.hourly.values.reduce(Totals.zero, +)
        guard let overallWPM = overall.netWPM, overallWPM > 0, let overallAccuracy = overall.accuracy else { return nil }
        struct Band {
            var start: Int
            var window: Totals
            var speedCost: Double?
            var accuracyCost: Double?
            var total: Double { (speedCost ?? 0) + (accuracyCost ?? 0) }
        }
        var best: Band?
        for start in 0..<23 {
            let window = (input.hourly[start] ?? .zero) + (input.hourly[start + 1] ?? .zero)
            guard window.activeSeconds >= minimumBandSeconds, window.chars >= minimumBandChars else { continue }
            // Seconds over the 30 days, brought to a week's worth to sit beside the other estimates.
            let scale = windowDays / 30
            var band = Band(start: start, window: window)
            if let wpm = window.netWPM, 1 - wpm / overallWPM >= minimumBandSpeedDrop - 1e-9 {
                band.speedCost = max(0, window.activeSeconds - Double(window.correctWords) / overallWPM * 60) * scale
            }
            if let acc = window.accuracy, overallAccuracy - acc >= minimumBandAccuracyDrop - 1e-9 {
                let extra = max(0, (window.retypeRate ?? 0) - (overall.retypeRate ?? 0)) * Double(window.chars)
                let perDeleted = window.deleted > 0 ? window.correctionSeconds / Double(window.deleted) : 0
                band.accuracyCost = extra * perDeleted * scale
            }
            guard band.speedCost != nil || band.accuracyCost != nil else { continue }
            if best == nil || band.total > best!.total { best = band }
        }
        guard let band = best else { return nil }
        let name = "\(Format.hour(band.start)) and \(Format.hour(band.start + 2))"
        var parts: [String] = []
        var size = 0.0
        if band.speedCost != nil, let wpm = band.window.netWPM {
            parts.append("\(Format.wpm(wpm)) wpm against your usual \(Format.wpm(overallWPM))")
            size = max(size, 1 - wpm / overallWPM)
        }
        if band.accuracyCost != nil, let acc = band.window.accuracy {
            parts.append("\(Format.percent(acc)) accurate against your usual \(Format.percent(overallAccuracy))")
            size = max(size, overallAccuracy - acc)
        }
        return Improvement(
            kind: .timeOfDay,
            title: "Your typing is weakest between \(name)",
            evidence: "In sentences over the last 30 days, between \(name): " + parts.joined(separator: "; ") + " (\(Format.duration(band.window.activeSeconds)) typed in those hours on \(input.hourlyDays) days).",
            advice: "Try keeping the work that needs care or speed out of those hours for a week, or take a short break before them, and see whether the figures change.",
            action: nil, estimatedSecondsLost: max(0.0, band.total), size: size, qualifier: String(band.start)
        )
    }

    // MARK: Shortcuts

    static func shortcuts(_ input: ImprovementInputs) -> Improvement? {
        let t = input.recent
        guard t.arrowRuns + t.deleteRuns >= minimumShortcutRuns else { return nil }
        var parts: [String] = []
        if t.arrowRuns > 0 { parts.append("\(t.arrowRuns) long arrow runs (\(t.arrowRunKeys) presses)") }
        if t.deleteRuns > 0 { parts.append("\(t.deleteRuns) long delete runs (\(t.deleteRunKeys) presses)") }
        let presses = t.arrowRunKeys + t.deleteRunKeys
        let keys = t.chars + t.deleted + t.navKeys + t.shortcutKeys
        return Improvement(
            kind: .shortcuts,
            title: "Long runs of arrow and delete keys",
            evidence: parts.joined(separator: " and ") + " in the last 7 days, in coding and terminal apps. A long run is \(KeyRunCounter.minimumLength) or more presses in a row, each under a second apart.",
            advice: "Try \u{2325}\u{2190} and \u{2325}\u{2192} to jump a word, \u{2318}\u{2190} and \u{2318}\u{2192} to jump a line, \u{2325}\u{232B} to delete a word.",
            action: .shortcuts, estimatedSecondsLost: nil, size: keys > 0 ? Double(presses) / Double(keys) : 0
        )
    }

    // MARK: Consistency

    static func consistency(_ input: ImprovementInputs) -> Improvement? {
        if let goal = input.goal {
            guard input.goalDays.count >= minimumMissedGoalDays else { return nil }
            let missed = input.goalDays.filter { $0.progress < goal.target }.count
            guard missed >= minimumMissedGoalDays else { return nil }
            let unit = goal.kind == .activeMinutes ? "active minutes" : "words"
            let progress = input.goalDays.map { String($0.progress) }.joined(separator: ", ")
            return Improvement(
                kind: .missedGoal,
                title: "The daily goal was missed on \(missed) of \(input.goalDays.count) days",
                evidence: "Goal: \(goal.target) \(unit). Progress on the \(input.goalDays.count) days before today, oldest first: \(progress).",
                advice: "Check whether the target fits an ordinary day; the goal card on the Overview lets you change it.",
                action: .changeGoal, size: Double(missed) / Double(input.goalDays.count)
            )
        }
        guard input.daysWithData >= minimumDaysForGoalSuggestion else { return nil }
        return Improvement(
            kind: .noGoal,
            title: "No daily goal is set",
            evidence: "You typed on \(input.daysWithData) of the last 14 days and have no daily goal.",
            advice: "Set a goal in active minutes or words if you want a target and a streak to track. It is optional.",
            action: .setGoal, size: 0
        )
    }

    // MARK: Fatigue

    private struct Window {
        var chars = 0
        var deleted = 0
        var seconds = 0.0
        static func + (a: Window, b: Window) -> Window {
            Window(chars: a.chars + b.chars, deleted: a.deleted + b.deleted, seconds: a.seconds + b.seconds)
        }
        var speed: Double? { seconds > 0 ? Double(chars) / seconds : nil }
        var share: Double? { chars + deleted > 0 ? Double(deleted) / Double(chars + deleted) : nil }
    }

    /// Sessions are runs of bursts with no gap over `FatigueDetector.sessionGap`; they are cut into
    /// ten-minute windows from their first burst, windows with under 200 characters are dropped, and
    /// the first two kept windows are set against the last two, with the live detector's thresholds.
    static func fatigue(_ input: ImprovementInputs) -> Improvement? {
        let bursts = input.bursts.sorted { $0.start < $1.start }
        var sessions: [[BurstRecord]] = []
        var lastEnd: Date?
        for burst in bursts {
            if let lastEnd, burst.start.timeIntervalSince(lastEnd) <= FatigueDetector.sessionGap {
                sessions[sessions.count - 1].append(burst)
            } else {
                sessions.append([burst])
            }
            lastEnd = max(lastEnd ?? .distantPast, burst.start.addingTimeInterval(burst.duration))
        }
        var judged = 0
        var slowdowns: [Double] = []
        var rises: [Double] = []
        for session in sessions {
            guard let start = session.first?.start else { continue }
            var windows: [Int: Window] = [:]
            for b in session {
                let index = Int(b.start.timeIntervalSince(start) / FatigueDetector.windowSeconds)
                windows[index, default: Window()] = windows[index, default: Window()] + Window(chars: b.chars, deleted: b.deleted, seconds: b.duration)
            }
            let kept = windows.sorted { $0.key < $1.key }.map(\.value).filter { $0.chars >= FatigueDetector.minimumWindowCharacters }
            guard kept.count >= FatigueDetector.windowsNeeded else { continue }
            judged += 1
            let early = kept[0] + kept[1], late = kept[kept.count - 2] + kept[kept.count - 1]
            guard let s0 = early.speed, let s1 = late.speed, s0 > 0, let b0 = early.share, let b1 = late.share else { continue }
            let slowdown = 1 - s1 / s0
            let rise = b1 - b0
            if slowdown >= FatigueDetector.slowdown - 1e-9, rise >= FatigueDetector.backspaceRise - 1e-12 {
                slowdowns.append(slowdown)
                rises.append(rise)
            }
        }
        guard judged >= minimumFatigueSessions, slowdowns.count >= minimumFatiguedSessions,
              slowdowns.count * 2 >= judged else { return nil }
        func median(_ v: [Double]) -> Double {
            let s = v.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        let slow = median(slowdowns), rise = median(rises)
        return Improvement(
            kind: .fatigue,
            title: "Your typing slows and corrections rise in long sessions",
            evidence: "In \(slowdowns.count) of \(judged) long sessions in the last 14 days, the last 20 minutes were \(Int((slow * 100).rounded()))% slower than the first 20, with \(String(format: "%.1f", rise * 100)) points more backspaces (median of those sessions). Long means at least \(FatigueDetector.windowsNeeded) ten-minute stretches with \(FatigueDetector.minimumWindowCharacters) or more characters each.",
            advice: input.fatigueNudgesOn
                ? "The fatigue nudge is on. A short break when it arrives is one thing to try."
                : "Turn on the fatigue nudge for one notification when this pattern starts in a session, and try a short break then.",
            action: input.fatigueNudgesOn ? nil : .turnOnFatigueNudge, size: slow
        )
    }
}
