import Foundation

/// A short-lived request from `flurry practice` to leave the keyboard alone while a drill is typed in a
/// terminal. It names the app the drill runs in and applies only while that app is in front. The drill
/// renews it every few seconds, so one left behind by a crash runs out by itself.
public struct PracticeHold: Codable, Equatable, Sendable {
    /// How long one request lasts.
    public static let lifetime: TimeInterval = 10

    public var until: Date
    /// Nil for a drill: nothing typed in it is counted. A mode id for the warm-up at the end of setup:
    /// what is typed in it is real typing and is measured as that mode (a terminal would otherwise
    /// count it in lines), so a first minute of words puts a new person on the board.
    public var countAs: String?
    /// The app in front when the drill began. Nil when it could not be told: the hold then applies everywhere.
    public var bundleID: String?

    public init(until: Date, bundleID: String?, countAs: String? = nil) {
        self.until = until
        self.bundleID = bundleID
        self.countAs = countAs
    }

    public func applies(frontmost: String?, at now: Date = Date()) -> Bool {
        guard now < until else { return false }
        guard let bundleID else { return true }
        return frontmost?.lowercased() == bundleID.lowercased()
    }
}

/// User settings, shared by the agent, the dashboard and the CLI.
public struct UserSettings: Codable, Equatable, Sendable {
    public static let gapRange: ClosedRange<Double> = 2...10

    /// Pause threshold in seconds. The PRD allows 2 to 10.
    public var gapThreshold: Double = 3
    public var rules = ModeRules()
    public var paused = false
    /// When a timed pause ends. Nil with `paused` set means paused until resumed.
    public var pauseEnds: Date?
    /// When the person accepted the privacy rules. Capture never starts before this is set.
    public var consentedAt: Date?
    public var launchAtLogin = false
    /// What the person wants to reach each day. Nil means no goal.
    public var dailyGoal: DailyGoal?
    /// Minutes of unbroken keyboard use after which a break reminder is posted. Nil means off.
    public var breakAfterMinutes: Int?
    /// Post a notification when typing slows and corrections rise over a working session.
    public var fatigueNudges = false
    /// Post the weekly report as a notification, once a week from Monday 09:00.
    public var weeklyReportNotification = false
    /// Post where the person stands on the global board as a notification, once a day from 09:00.
    /// On unless turned off; it only ever fires for someone signed in to the board.
    public var boardNotification = true
    /// Post a nudge after an hour with no typing, between 09:00 and 21:00. On unless turned off; like
    /// the one above it only ever fires for someone signed in to the board.
    public var awayNudge = true
    /// Count the words a dictation app types for the person. It means looking at what that app put
    /// on the clipboard, in memory, for how many words it holds; the text is never kept. Never
    /// switched on silently: Flurry asks (`WordCountOffer`), in setup with a switch that is
    /// already on, and once from the running app for anyone who has it off.
    public var countDictatedWords = false
    /// When the person was asked whether to count their dictated words, or decided it themselves
    /// with the switch. Once set, Flurry never raises the question again.
    public var wordCountOffered: Date?
    /// Count what the person says in Claude Duet's voice chat. Off unless turned on: it means
    /// reading their own spoken messages in Duet's window, in memory, for how many words each
    /// holds, which needs the Accessibility permission. The text is never kept.
    public var countDuetVoice = false
    /// Set when the person turns that on, to the moment it wants macOS asked for Accessibility.
    /// The agent asks when it sees a new, recent value; an old one does nothing.
    public var accessibilityAsk: Date?
    /// When the person was asked whether to count what they say in Claude Duet, or decided it
    /// themselves with the switch. Once set, Flurry never raises the question again.
    public var duetVoiceOffered: Date?
    /// Set by `flurry setup` to the moment it wants macOS asked whether Flurry may notify. The agent
    /// asks when it sees a new, recent value; an old one does nothing.
    public var notificationAsk: Date?
    /// Look every few hours for a newer Flurry and install it, with the stats backed up first. On unless turned off.
    public var autoUpdate = true
    /// Set by `flurry practice` while a drill is open in a terminal, so its keys are not counted as real work.
    public var practiceHold: PracticeHold?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let gap = try c.decodeIfPresent(Double.self, forKey: .gapThreshold) ?? 3
        gapThreshold = min(max(gap, Self.gapRange.lowerBound), Self.gapRange.upperBound)
        rules = try c.decodeIfPresent(ModeRules.self, forKey: .rules) ?? ModeRules()
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        pauseEnds = try c.decodeIfPresent(Date.self, forKey: .pauseEnds)
        consentedAt = try c.decodeIfPresent(Date.self, forKey: .consentedAt)
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        // A goal this build cannot read (an unknown kind, a target out of range) is dropped, not fatal.
        dailyGoal = ((try? c.decodeIfPresent(DailyGoal.self, forKey: .dailyGoal)) ?? nil).flatMap { $0.isValid ? $0 : nil }
        breakAfterMinutes = try c.decodeIfPresent(Int.self, forKey: .breakAfterMinutes).map(BreakTracker.clamp)
        fatigueNudges = try c.decodeIfPresent(Bool.self, forKey: .fatigueNudges) ?? false
        weeklyReportNotification = try c.decodeIfPresent(Bool.self, forKey: .weeklyReportNotification) ?? false
        boardNotification = try c.decodeIfPresent(Bool.self, forKey: .boardNotification) ?? true
        awayNudge = try c.decodeIfPresent(Bool.self, forKey: .awayNudge) ?? true
        countDictatedWords = try c.decodeIfPresent(Bool.self, forKey: .countDictatedWords) ?? false
        wordCountOffered = (try? c.decodeIfPresent(Date.self, forKey: .wordCountOffered)) ?? nil
        notificationAsk = (try? c.decodeIfPresent(Date.self, forKey: .notificationAsk)) ?? nil
        countDuetVoice = try c.decodeIfPresent(Bool.self, forKey: .countDuetVoice) ?? false
        accessibilityAsk = (try? c.decodeIfPresent(Date.self, forKey: .accessibilityAsk)) ?? nil
        duetVoiceOffered = (try? c.decodeIfPresent(Date.self, forKey: .duetVoiceOffered)) ?? nil
        autoUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? true
        practiceHold = (try? c.decodeIfPresent(PracticeHold.self, forKey: .practiceHold)) ?? nil
    }

    /// True while a terminal drill is open and its app is in front: capture stands aside.
    public func holdsPractice(frontmost bundleID: String?, at now: Date = Date()) -> Bool {
        guard let hold = practiceHold, hold.countAs == nil else { return false }
        return hold.applies(frontmost: bundleID, at: now)
    }

    /// The mode that typing in the app in front is measured as while setup's warm-up runs there. Nil otherwise.
    public func warmUpMode(frontmost bundleID: String?, at now: Date = Date()) -> String? {
        guard let hold = practiceHold, let mode = hold.countAs, hold.applies(frontmost: bundleID, at: now) else { return nil }
        return mode
    }

    /// True while the setup window's first minute is open and Flurry's own window is in front. Flurry's
    /// own windows are excluded from capture (the dashboard's drills are typed there), and this is the one
    /// exception: a hold that names a mode and the app itself. Nothing else in Flurry's windows is counted.
    public func countsOwnWindow(frontmost bundleID: String?, at now: Date = Date()) -> Bool {
        guard bundleID?.lowercased() == ModeRules.ownBundleID, let hold = practiceHold,
              hold.countAs != nil, hold.bundleID?.lowercased() == ModeRules.ownBundleID else { return false }
        return warmUpMode(frontmost: bundleID, at: now) != nil
    }

    public func isPaused(at now: Date = Date()) -> Bool {
        guard paused else { return false }
        if let pauseEnds { return now < pauseEnds }
        return true
    }

    public mutating func pause(for duration: TimeInterval?, now: Date = Date()) {
        paused = true
        pauseEnds = duration.map { now.addingTimeInterval($0) }
    }

    public mutating func resume() {
        paused = false
        pauseEnds = nil
    }
}

/// What the agent reports about itself, for `flurry status` and the dashboard.
public struct AgentState: Codable, Equatable, Sendable {
    public var pid: Int32
    public var startedAt: Date
    public var updatedAt: Date
    public var appPath: String
    public var permissionGranted = false
    /// The event tap exists and is enabled.
    public var tapRunning = false
    /// Mode of the frontmost app. Nil when it is excluded or capture is off.
    public var modeID: String?
    public var frontmostExcluded = false
    /// Another app has Secure Event Input on (a password field, or Terminal's Secure Keyboard Entry).
    public var secureInputActive = false
    /// Who holds Secure Event Input while it is on: a bundle identifier, or "unknown".
    public var secureInputHolder: String?
    public var composingInputSource = false
    public var paused = false
    /// Key events the tap delivered since launch.
    public var eventsSeen = 0
    /// Events dropped because another program generated them (text expanders, automation).
    public var eventsSynthetic = 0
    public var loginItemStatus: String?
    /// Whether notifications (break reminders, fatigue nudges, the weekly report) can reach the person: "on", "off"
    /// when none is switched on, or why not (notifications denied, not running from the app
    /// bundle). Nil from an agent built before break reminders.
    public var breakReminderStatus: String?
    public var lastError: String?
    /// Whether the default microphone is in use, as last polled: typing then counts as during a
    /// call. Nil when the Mac has no input device, the question failed, or the agent predates it.
    public var microphoneInUse: Bool?
    /// The editor extension, if one is vouching right now: the language of the document in front
    /// of a focused editor window, or "connected" when that window shows no countable document.
    /// Nil when no extension has reported within the last few seconds from a focused window.
    public var editorExtension: String?
    /// The version of the app that wrote this, from its Info.plist. An updated app is known to have
    /// started when this changes. Nil from an agent built before updates, and outside an app bundle.
    public var version: String?
    /// Whether the menu-bar item is drawn. False when macOS has no room for it (a full menu bar, or
    /// one cut short by the notch) or the person removed it. Nil from an agent that does not say.
    public var menuBarItemVisible: Bool?
    /// Counting what is said in Claude Duet: "off", "on", or "needs Accessibility" when it is
    /// switched on and macOS has not been told to allow it. Nil from an agent that does not say.
    public var duetVoice: String?

    public init(pid: Int32, startedAt: Date, appPath: String) {
        self.pid = pid
        self.startedAt = startedAt
        self.updatedAt = startedAt
        self.appPath = appPath
    }
}

/// The privacy rules, shown before the permission prompt in the app and in `flurry setup`.
public enum PrivacyRules {
    public static let rules: [String] = [
        "No typed text is ever written to disk, logged or sent over the network. A word stays in memory only until it is checked, then it is overwritten.",
        "What is stored is counts and timings only: per key, per letter pair, per hour, per mode, per keyboard and keyboard layout (by their names), plus the length of each typing burst.",
        "The part of Flurry that watches the keyboard has no network code. One thing leaves this Mac, once you sign in to the leaderboard: your daily totals (speed, accuracy, active minutes, word counts, and for dictation how many, the seconds speaking, the corrections after, and the words if you count them) under a handle name you pick. `flurry board preview` prints exactly what is sent, and `flurry board delete-me` removes it from the server. Flurry also asks its website every few hours, and when you open its panel, whether a newer version exists; that request carries nothing about you or your typing, and `flurry update off` stops it.",
        "Excluded apps record nothing, not even counts. While a password field or other secure input is active, macOS hides every keystroke; Flurry records only how long that lasted and which app held it.",
        "When a dictation app types for you, Flurry counts that it happened, how long that app's microphone was on, and the delete keys you press just after. It never touches the audio. Flurry asks whether to count your dictated words. If you say yes, it looks at the clipboard for a moment right after the app pastes, in memory, to count the words; that text is never stored or sent.",
        "You can see exactly what is stored, and delete all of it, at any time.",
    ]

    public static let inputMonitoringReason =
        "macOS requires the Input Monitoring permission for any app that measures typing in other apps. Only you can grant it, in System Settings."
}
