import Foundation

/// Notices when a dictation app has typed for the person, from two facts and no text: an app was
/// recording from the microphone, and then that same app put text in for them (it sent a paste, or
/// sent the characters as keys). A call sends no paste, and a text expander records nothing, so
/// neither counts. What comes out is that a dictation happened and how long the speaking lasted.
public struct DictationDetector {
    /// A paste counts when the app's recording ended at most this long before it.
    public static let window: TimeInterval = 10
    /// Text the same app puts in less than this long after its last is the same dictation: an app
    /// that sends characters sends many, and one that pastes may paste twice.
    public static let burstGap: TimeInterval = 2
    /// A recording longer than this is not one sentence being dictated; an app that keeps the
    /// microphone open all day gets no speaking time, only the count.
    public static let longestSession: TimeInterval = 600

    public struct Dictation: Equatable, Sendable {
        /// How long the app was recording for this dictation; 0 when that cannot be told.
        public var seconds: Double

        public init(seconds: Double) {
            self.seconds = seconds
        }
    }

    /// Recordings in progress, by app family: when the first began, and how many of its processes record.
    private var recording: [String: (since: TimeInterval, count: Int)] = [:]
    /// The last finished recording of each family, until a paste uses it.
    private var finished: [String: (start: TimeInterval, end: TimeInterval)] = [:]
    private var lastInsert: [String: TimeInterval] = [:]
    /// App families seen to record and then put text in: dictation apps, as far as this run has
    /// learned. A one-second recording can fall between two looks at the microphone; a paste from
    /// one of these still counts, without a speaking time, rather than being lost.
    private var known: Set<String> = []

    public init() {}

    /// An app and its helpers share the start of their bundle identifier: the recording comes from
    /// `com.electron.wispr-flow.helper` and the paste from `com.electron.wispr-flow.accessibility-mac-app`.
    public static func family(_ bundleID: String) -> String {
        bundleID.lowercased().split(separator: ".").prefix(3).joined(separator: ".")
    }

    public mutating func microphoneOn(app bundleID: String, at time: TimeInterval) {
        let family = Self.family(bundleID)
        guard !family.isEmpty else { return }
        if let now = recording[family] {
            recording[family] = (now.since, now.count + 1)
        } else {
            recording[family] = (time, 1)
        }
    }

    public mutating func microphoneOff(app bundleID: String, at time: TimeInterval) {
        let family = Self.family(bundleID)
        guard let now = recording[family] else { return }
        if now.count > 1 {
            recording[family] = (now.since, now.count - 1)
        } else {
            recording[family] = nil
            finished[family] = (now.since, time)
        }
    }

    /// A program put text in for the person: a paste it sent, or characters it sent as keys.
    /// Returns the dictation this completes, or nil when it is more of one already counted, or
    /// comes from an app that was not recording (a text expander, a password manager).
    public mutating func textInserted(by bundleID: String, at time: TimeInterval) -> Dictation? {
        let family = Self.family(bundleID)
        guard !family.isEmpty else { return nil }
        defer { lastInsert[family] = time }
        if let last = lastInsert[family], time >= last, time - last < Self.burstGap { return nil }
        if let done = finished[family], time >= done.end, time - done.end <= Self.window {
            finished[family] = nil
            known.insert(family)
            let seconds = done.end - done.start
            return Dictation(seconds: seconds <= Self.longestSession ? max(0, seconds) : 0)
        }
        if let now = recording[family] {
            // Still recording: an app that pastes as you speak, or one that never lets the microphone go.
            let seconds = time - now.since
            recording[family] = (time, now.count)
            known.insert(family)
            return Dictation(seconds: seconds <= Self.longestSession ? max(0, seconds) : 0)
        }
        if known.contains(family) { return Dictation(seconds: 0) }
        return nil
    }

    /// Forgets recordings too old to matter, so nothing piles up over a long day.
    public mutating func prune(before time: TimeInterval) {
        finished = finished.filter { $0.value.end >= time }
        lastInsert = lastInsert.filter { $0.value >= time }
    }
}

/// Dictations over some stretch of time, as stored. Counts and seconds only.
public struct VoiceTotals: Equatable, Sendable {
    public var dictations: Int
    /// Seconds spent speaking.
    public var seconds: Double
    /// The longest single dictation, in seconds.
    public var longest: Double
    /// Words dictated, over the dictations whose words were counted (`counted` of them, lasting
    /// `countedSeconds`). Counting is a setting, off unless the person turns it on.
    public var words: Int
    public var counted: Int
    public var countedSeconds: Double
    /// Delete-key presses in the half minute after a dictation: corrections to what it typed.
    public var fixes: Int

    public init(dictations: Int = 0, seconds: Double = 0, longest: Double = 0, words: Int = 0, counted: Int = 0,
                countedSeconds: Double = 0, fixes: Int = 0) {
        self.dictations = dictations
        self.seconds = seconds
        self.longest = longest
        self.words = words
        self.counted = counted
        self.countedSeconds = countedSeconds
        self.fixes = fixes
    }
}

/// What the Voice pages show, worked out from the dictation counts and the person's own typing.
///
/// Words are measured when the person has turned word counting on, and reckoned otherwise from the
/// time spent speaking at an ordinary speaking pace. `wordsMeasured` says which, and every figure
/// built on words is shown as an estimate when it is false.
public struct VoiceInsights: Equatable, Sendable {
    /// The pace the estimates assume. Conversational English runs at about 150 words a minute.
    public static let spokenWordsPerMinute = 150.0
    /// Corrections count for this long after a dictation.
    public static let fixWindow: TimeInterval = 30
    /// The days the typing speed is taken over.
    public static let typingSpeedDays = 30

    public var totals: VoiceTotals
    /// Active typing time in the same period, for the share.
    public var typingSeconds: Double
    /// The person's own typing speed in sentences, when there is one. Always taken over the last
    /// 30 days, whatever period the dictations are for: one day's typing is too little to compare with.
    public var typingWPM: Double?
    /// Days in the period with at least one dictation.
    public var days: Int
    /// Days in a row with a dictation, ending today or yesterday.
    public var streak: Int

    public init(totals: VoiceTotals, typingSeconds: Double, typingWPM: Double?, days: Int = 0, streak: Int = 0) {
        self.totals = totals
        self.typingSeconds = typingSeconds
        self.typingWPM = typingWPM
        self.days = days
        self.streak = streak
    }

    public var isEmpty: Bool { totals.dictations == 0 }

    /// True when every dictation with a speaking time had its words counted.
    public var wordsMeasured: Bool { totals.counted > 0 && totals.countedSeconds >= totals.seconds - 0.5 }

    /// Seconds a dictation lasted on average; nil with none, or when no speaking time is known.
    public var averageSeconds: Double? {
        totals.dictations > 0 && totals.seconds > 0 ? totals.seconds / Double(totals.dictations) : nil
    }

    /// The share of the time spent producing text that was spoken, not typed: 0 to 1.
    public var share: Double? {
        let all = totals.seconds + typingSeconds
        return all > 0 ? totals.seconds / all : nil
    }

    /// Words a minute while speaking, measured: only from dictations whose words were counted.
    public var voiceWPM: Double? {
        totals.counted > 0 && totals.countedSeconds >= 1 ? Double(totals.words) / (totals.countedSeconds / 60) : nil
    }

    /// The words dictated: those counted, plus the rest reckoned from their speaking time at the
    /// person's measured speaking pace when there is one, and at the assumed pace otherwise.
    public var words: Int {
        let pace = voiceWPM ?? Self.spokenWordsPerMinute
        let uncounted = max(0, totals.seconds - totals.countedSeconds)
        return totals.words + Int((uncounted / 60 * pace).rounded())
    }

    /// Kept under its old name for the places that show an estimate.
    public var estimatedWords: Int { words }

    /// Corrections for each 100 words dictated; nil with no words.
    public var fixesPer100Words: Double? {
        words > 0 ? Double(totals.fixes) / Double(words) * 100 : nil
    }

    /// The time those corrections took, reckoned as one key to delete and one to retype, each at
    /// the person's own typing pace. Zero without a typing speed.
    public var fixSeconds: Double {
        guard let typingWPM, typingWPM > 0 else { return 0 }
        return Double(totals.fixes) * 2 * 60 / (typingWPM * 5)
    }

    /// How much longer typing those words would have taken at the person's own typing speed, after
    /// taking off the time spent speaking and correcting. Nil without a typing speed; never below zero.
    public var secondsSaved: Double? {
        guard let typingWPM, typingWPM > 0, totals.seconds > 0 else { return nil }
        return max(0, Double(words) / typingWPM * 60 - totals.seconds - fixSeconds)
    }

    public var estimatedSecondsSaved: Double? { secondsSaved }

    /// How many times faster voice is than this person's typing, corrections included:
    /// "2.4×" is words a minute by voice, after fixes, over words a minute typing.
    public var speedUp: Double? {
        guard let typingWPM, typingWPM > 0, totals.seconds > 0 else { return nil }
        return Double(words) / ((totals.seconds + fixSeconds) / 60) / typingWPM
    }

    /// Words in a piece of dictated text. The text is looked at for this and nothing else.
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// Days in a row with a dictation, counting back from `today` (or from yesterday, when today has none yet).
    public static func streak(days: Set<String>, today: Date, calendar: Calendar = .current) -> Int {
        var clock = DayClock(calendar: calendar)
        var day = today
        if !days.contains(clock.day(day)) {
            guard let before = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = before
        }
        var count = 0
        while days.contains(clock.day(day)) {
            count += 1
            guard let before = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = before
        }
        return count
    }
}

/// One of the person's own messages in Claude Duet's chat, as its accessibility element describes
/// it, turned into numbers. The element's description is "You: <the message>, 110 of 112" and its
/// value is a label, "10:42 am and spoken aloud" for a message that was spoken. The message is
/// looked at here for how many words it holds and nothing else; no text comes out.
///
/// These labels are Duet's own, in English, and not a published interface: when one does not
/// have this shape the answer is nil, never a guess.
public struct DuetMessage: Equatable, Sendable {
    /// Words in the message itself, without the "You:" in front and the position behind.
    public var words: Int
    /// True when Duet marks the message as spoken, not typed.
    public var spoken: Bool
    /// The message's place in the chat, the 110 of "110 of 112". It is not the message's name:
    /// Duet was seen to renumber a message (212, then 211) when something above it went away.
    public var position: Int
    /// Tells this message from the others for as long as this process runs, so one that scrolls
    /// out of view and back, or is renumbered, is not counted again. Made from the message and its
    /// time label with Swift's hasher, which is seeded anew in every process: the number means
    /// nothing outside this run, cannot be turned back into the text, and must never be stored.
    public var mark: Int
    /// The time on the message's label, as minutes after midnight: 642 for "10:42 am". Nil when
    /// the label does not start with a time of day.
    public var minute: Int?

    public init(words: Int, spoken: Bool, position: Int, mark: Int = 0, minute: Int? = nil) {
        self.words = words
        self.spoken = spoken
        self.position = position
        self.mark = mark
        self.minute = minute
    }

    /// "10:42 am and spoken aloud", "9:05 PM", "21:05": the minutes after midnight, or nil.
    public static func minute(ofLabel label: String) -> Int? {
        let parts = label.lowercased().split(whereSeparator: { $0.isWhitespace })
        guard let clock = parts.first else { return nil }
        let pieces = clock.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 2, pieces[1].count == 2, let hour = Int(pieces[0]), let minute = Int(pieces[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        let half = parts.count > 1 ? parts[1].filter { $0 != "." } : ""
        if half == "am" || half == "pm" {
            guard (1...12).contains(hour) else { return nil }
            return (hour % 12 + (half == "pm" ? 12 : 0)) * 60 + minute
        }
        return hour * 60 + minute
    }

    public static let spokenMark = "spoken aloud"

    public static func parse(description: String, value: String) -> DuetMessage? {
        guard let head = description.range(of: ": "),
              let tail = description.range(of: #", \d+ of \d+$"#, options: .regularExpression),
              head.upperBound <= tail.lowerBound else { return nil }
        let place = description[tail].dropFirst(2).prefix { $0.isNumber }
        guard let position = Int(place) else { return nil }
        let text = description[head.upperBound..<tail.lowerBound]
        var hasher = Hasher()
        hasher.combine(text)
        hasher.combine(value)
        return DuetMessage(words: VoiceInsights.wordCount(String(text)), spoken: value.lowercased().hasSuffix(spokenMark),
                           position: position, mark: hasher.finalize(), minute: minute(ofLabel: value))
    }
}

/// Decides which of the messages seen in Claude Duet's chat are newly spoken, and counts each once.
///
/// The chat shows only what is scrolled into view, so the same message comes and goes. A message
/// counts when Duet marks it as spoken, it has not been seen before in this run, and the time on
/// its label is now or a minute or two ago: an old message scrolled back into view is not new.
/// Whatever is in view at the first look was said before Flurry was watching and is never counted.
/// Typed messages never count, and the assistant's replies never reach this type.
public struct DuetVoiceCounter {
    /// A message counts when its label's time is at most this many minutes before now.
    public static let freshMinutes = 2
    /// The paces a speaking time may be reckoned at.
    public static let paces = 80.0...250.0

    private var seen: Set<Int> = []
    private var primed = false

    public init() {}

    /// The words of each message spoken since the last look. `minuteNow` is minutes after midnight.
    public mutating func take(_ messages: [DuetMessage], minuteNow: Int) -> [Int] {
        var fresh: [Int] = []
        for message in messages where message.spoken && seen.insert(message.mark).inserted {
            guard primed, message.words > 0, let minute = message.minute else { continue }
            let ago = ((minuteNow - minute) % 1440 + 1440) % 1440
            if ago <= Self.freshMinutes { fresh.append(message.words) }
        }
        primed = true
        return fresh
    }

    /// Duet's messages arrive whole, so how long the speaking took is not known. It is reckoned
    /// from the words: at the person's own measured speaking pace when they have one from a
    /// dictation app, and otherwise at the ordinary pace the other estimates use.
    public static func seconds(forWords words: Int, pace: Double?) -> Double {
        let perMinute = min(max(pace ?? VoiceInsights.spokenWordsPerMinute, paces.lowerBound), paces.upperBound)
        return Double(max(0, words)) / perMinute * 60
    }
}

/// When Flurry itself raises the question of counting dictated words, so nobody is left on
/// estimated words without having been asked: in setup, with a switch that is already on, and
/// once from the running app for anyone who has counting off. It is never switched on silently,
/// and it is asked once, ever; the answer, or the person using the switch themselves, closes it.
public enum WordCountOffer {
    public static let question = "Count your dictated words?"
    /// True as written: the clipboard is looked at, for that moment, and only after a dictation.
    public static let explanation = "It's only for the word count. After a dictation, Flurry looks at the clipboard for a moment to count the words, then forgets it. Nobody sees the text, and it's never saved or sent."
    public static let why = "Without it, your words are estimated at \(Int(VoiceInsights.spokenWordsPerMinute)) a minute for as long as the mic is on, pauses included, so your time saved can come out too high."
    public static let yes = "Count my words"
    public static let no = "Not now"

    /// True while the question is open: counting is off, and nobody was asked.
    public static func isOpen(_ settings: UserSettings) -> Bool {
        !settings.countDictatedWords && settings.wordCountOffered == nil
    }

    /// True when the running app should ask now. Never before the rules were agreed to, never
    /// while the setup window is open (it has the switch), and never while capture is paused.
    public static func appShouldAsk(_ settings: UserSettings, setupOpen: Bool, now: Date = Date()) -> Bool {
        guard isOpen(settings), !setupOpen, !settings.isPaused(at: now), let agreed = settings.consentedAt else { return false }
        return now.timeIntervalSince(agreed) >= DuetOffer.quietAfterConsent
    }

    /// Records the answer, or the person's own use of the switch.
    public static func answer(_ yes: Bool, _ settings: inout UserSettings, now: Date = Date()) {
        settings.wordCountOffered = now
        settings.countDictatedWords = yes
    }
}

/// When Flurry itself raises the question of counting what is said in Claude Duet, so nobody has
/// to find the switch: in setup when Duet is already on the Mac, and once from the running app
/// when Duet turns up later or an update brings the feature. It is asked once, ever; the answer,
/// or the person using the switch themselves, closes it for good.
public enum DuetOffer {
    /// The running app holds back this long after the rules were agreed to: setup asks in its own time.
    public static let quietAfterConsent: TimeInterval = 600

    public static let question = "Count what you say in Claude Duet?"
    public static let explanation = "A voice chat in Claude Duet puts your words into its own chat, so Flurry cannot see them the way it sees a dictation app. If you say yes, Flurry reads your own spoken messages there, in memory, to count their words. It does not read Claude's replies or what you type, and no text is stored or sent: only counts."
    public static let permission = "macOS will ask you to allow Flurry under Accessibility, which reading another app's window needs. Say no and everything else works as before."

    /// True while the question is open: Duet is on this Mac, counting is off, and nobody was asked.
    public static func isOpen(_ settings: UserSettings, duetInstalled: Bool) -> Bool {
        duetInstalled && !settings.countDuetVoice && settings.duetVoiceOffered == nil
    }

    /// True when the running app should ask now. Never before the rules were agreed to, never
    /// while the setup window is open (it asks itself), and never while capture is paused.
    public static func appShouldAsk(_ settings: UserSettings, duetInstalled: Bool, setupOpen: Bool, now: Date = Date()) -> Bool {
        guard isOpen(settings, duetInstalled: duetInstalled), !setupOpen, !settings.isPaused(at: now),
              let agreed = settings.consentedAt else { return false }
        return now.timeIntervalSince(agreed) >= quietAfterConsent
    }

    /// Records the answer. Yes switches counting on and has the agent ask macOS for Accessibility.
    public static func answer(_ yes: Bool, _ settings: inout UserSettings, now: Date = Date()) {
        settings.duetVoiceOffered = now
        settings.countDuetVoice = yes
        settings.accessibilityAsk = yes ? now : nil
    }
}
