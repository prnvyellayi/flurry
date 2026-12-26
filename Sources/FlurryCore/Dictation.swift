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

/// A day's dictations, as stored: how many, and the seconds spent speaking.
public struct VoiceTotals: Equatable, Sendable {
    public var dictations: Int
    public var seconds: Double

    public init(dictations: Int = 0, seconds: Double = 0) {
        self.dictations = dictations
        self.seconds = seconds
    }
}
