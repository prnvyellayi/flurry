import CryptoKit
import Foundation

/// A sign-in that has been started and not finished: the browser has been opened, or the person
/// has signed in and still has a handle to pick. Kept in `boards-signin.json` beside
/// `boards.json`, readable by the owner only, for the ten minutes the service allows.
public struct BoardsSignIn: Codable, Equatable, Sendable {
    public static let lifetime: TimeInterval = 600
    public static let providers = ["github", "google"]

    public var server: String
    /// Names the sign-in to the service; it is in the address the browser opens.
    public var session: String
    /// Proves this Mac started the sign-in. Never leaves it except to ask the service how the
    /// sign-in is going.
    public var token: String
    /// Shown here and on the page in the browser, for the person to compare.
    public var code: String
    public var provider: String
    public var startedAt: Date
    /// True once the person is signed in and the service is waiting for a handle.
    public var needsHandle: Bool

    public init(server: String, session: String, token: String, code: String, provider: String, startedAt: Date, needsHandle: Bool = false) {
        self.server = server
        self.session = session
        self.token = token
        self.code = code
        self.provider = provider
        self.startedAt = startedAt
        self.needsHandle = needsHandle
    }

    public func isExpired(now: Date = Date()) -> Bool {
        now.timeIntervalSince(startedAt) >= Self.lifetime || now < startedAt.addingTimeInterval(-60)
    }

    public static func title(_ provider: String) -> String {
        provider == "github" ? "GitHub" : provider == "google" ? "Google" : provider
    }

    enum CodingKeys: String, CodingKey {
        case server, session, token, code, provider
        case startedAt = "started_at"
        case needsHandle = "needs_handle"
    }
}

/// Where the leaderboard service is and who this install is there. Kept in `boards.json` beside
/// the database, readable by the owner only, and never in the database itself.
public struct BoardsCredentials: Codable, Equatable, Sendable {
    /// `https://host[:port]`, with no path. See `Boards.serverAddress`.
    public var server: String
    public var handle: String?
    public var installID: String?
    public var secret: String?

    public init(server: String, handle: String? = nil, installID: String? = nil, secret: String? = nil) {
        self.server = server
        self.handle = handle
        self.installID = installID
        self.secret = secret
    }

    /// Until this is true nothing is sent anywhere.
    public var isRegistered: Bool { installID?.isEmpty == false && secret?.isEmpty == false }

    enum CodingKeys: String, CodingKey {
        case server, handle, secret
        case installID = "install_id"
    }
}

public struct BoardsError: Error, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// Rules shared by everything that deals with leaderboards. Nothing here opens a connection: this
/// is the shape of what may be sent and how a request is signed.
public enum Boards {
    public static let notice = "Boards are for fun, not prizes."
    public static let globalBoard = "global"
    /// The public Flurry board service. Its front page is the global board, for anyone to read.
    public static let publicAddress = "https://flurry-boards.vercel.app"
    /// The same site under its own name: what a person is shown and sent to. The app keeps talking
    /// to `publicAddress`, the host's own name for it, so installed copies still sync and update
    /// should the nicer name ever lapse.
    public static let siteAddress = "https://flurry.prnvyellayi.dev"

    /// Where to send a person for the pages of the server this Mac uses: the site's own name for the
    /// public server, and the server itself for one somebody runs for themselves.
    public static func site(for server: String) -> String {
        let trimmed = server.hasSuffix("/") ? String(server.dropLast()) : server
        return trimmed.isEmpty || trimmed == publicAddress ? siteAddress : trimmed
    }
    /// The modes the service keeps. Typing in a custom mode is sent as `other`, so a mode's name,
    /// which a person chose, never leaves the Mac.
    /// The modes the board ranks. Personal chat is not one, and is never sent.
    public static let modes = Mode.builtIn.filter(\.countsForSpeed).map(\.id)
    public static let metrics = ["speed", "accuracy", "consistency"]
    /// The voice board's main ranking, apart from the three above: the minutes dictation saved
    /// against the person's own typing, as the server reckons them. It has no modes.
    public static let voiceMetric = "voice_saved"
    /// Active minutes needed in a week to be ranked.
    public static let minimumActiveMinutes = 1
    /// The same, in words: "1 active minute", "5 active minutes".
    public static var minimumActiveText: String { "\(minimumActiveMinutes) active minute" + (minimumActiveMinutes == 1 ? "" : "s") }
    /// How many days back `push` sends.
    public static let pushDays = 14

    /// Everything that is ever sent, in the words shown to the person.
    public static let shared: [String] = [
        "Your handle name",
        "Per day and mode: net WPM, accuracy, active typing minutes and clean-word count",
        "Per day and mode: median burst WPM and how many bursts it is the median of",
        "Per day: whether you met your daily goal",
        "Per day and mode: one rhythm figure (how even your key timing was), used only to spot macros",
    ]
    public static let neverShared =
        "Never sent: what you type, your typing in personal chat apps, per-key or letter-pair data, app names, hours of activity, the names of your custom modes."

    /// The keys of one day's body and of each mode inside it. `BoardDay.body` writes exactly these.
    public static let dayKeys: Set<String> = ["modes", "goal_met"]
    public static let modeKeys: Set<String> = [
        "net_wpm", "accuracy", "active_minutes", "clean_words", "median_burst_wpm", "burst_count", "rhythm",
    ]

    // MARK: - Handles, codes and addresses

    private static let handleCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")

    /// 3 to 24 of `A-Z a-z 0-9 _ -`.
    public static func isValidHandle(_ handle: String) -> Bool {
        (3...24).contains(handle.count) && handle.allSatisfy(handleCharacters.contains)
    }

    /// A board code as it goes into a request path: `global`, or lowercase letters and digits.
    public static func isValidCode(_ code: String) -> Bool {
        (1...16).contains(code.count) && code.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) }
    }

    /// Checks a server address and returns it as `scheme://host[:port]`. Only `https` is allowed,
    /// except plain `http` to this Mac itself (`localhost`, `127.0.0.1`), which is how the service
    /// is developed. No path, query, user name or password.
    public static func serverAddress(_ text: String) throws -> String {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty
        else { throw BoardsError("Not a server address: \(text). Give it as https://host.") }
        guard parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/"
        else { throw BoardsError("A server address is just https://host, with no path, query or user name.") }
        let local = host == "localhost" || host == "127.0.0.1"
        guard scheme == "https" || (scheme == "http" && local) else {
            throw BoardsError("The server must be https. Plain http is allowed only for http://localhost and http://127.0.0.1.")
        }
        if let port = parts.port {
            guard (1...65535).contains(port) else { throw BoardsError("Not a port: \(port).") }
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    // MARK: - Weeks

    /// The Monday-to-Sunday week a moment falls in, as `yyyy-Www`.
    public static func week(of date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", parts.yearForWeekOfYear ?? 0, parts.weekOfYear ?? 0)
    }

    // MARK: - Signing

    /// Hex HMAC-SHA256 of `method\npath\ntimestamp\nbody` under the install's secret. `path` is
    /// the request path with its query string, exactly as sent.
    public static func signature(secret: String, method: String, path: String, timestamp: Int, body: Data) -> String {
        var message = Data("\(method)\n\(path)\n\(timestamp)\n".utf8)
        message.append(body)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: Data(secret.utf8)))
        return code.map { String(format: "%02x", $0) }.joined()
    }

    /// The three headers that sign a request.
    public static func signedHeaders(
        installID: String, secret: String, method: String, path: String, body: Data, now: Date = Date()
    ) -> [String: String] {
        let timestamp = Int(now.timeIntervalSince1970)
        return [
            "X-Flurry-Install": installID,
            "X-Flurry-Timestamp": String(timestamp),
            "X-Flurry-Signature": signature(secret: secret, method: method, path: path, timestamp: timestamp, body: body),
        ]
    }

    // MARK: - Payload

    /// One day per day with typing in `totals`, oldest first, holding only what the service is
    /// allowed to keep. `bursts` are the bursts of the same days. A custom mode counts as `other`; personal chat is left out.
    public static func days(
        totals: [(day: String, modeID: String, totals: Totals)], bursts: [BurstRecord], goal: DailyGoal?, rules: ModeRules,
        voice: [String: VoiceTotals] = [:]
    ) -> [BoardDay] {
        func sharedMode(_ id: String) -> String { modes.contains(id) ? id : Mode.other.id }

        var totalsByDay: [String: [String: Totals]] = [:]
        var goalInput: [String: [(mode: Mode, totals: Totals)]] = [:]
        for entry in totals {
            // The daily goal counts all of a day's typing; the board gets none of the chat.
            if entry.modeID == Mode.chat.id {
                let mode = rules.mode(id: entry.modeID) ?? .chat
                goalInput[entry.day, default: []].append((mode: mode, totals: entry.totals))
                continue
            }
            totalsByDay[entry.day, default: [:]][sharedMode(entry.modeID), default: .zero] += entry.totals
            let mode = rules.mode(id: entry.modeID) ?? Mode(id: entry.modeID, name: entry.modeID, wordRule: .dictionary)
            goalInput[entry.day, default: []].append((mode: mode, totals: entry.totals))
        }
        var burstsByDay: [String: [String: [BurstRecord]]] = [:]
        for burst in bursts where burst.modeID != Mode.chat.id {
            burstsByDay[burst.day, default: [:]][sharedMode(burst.modeID), default: []].append(burst)
        }

        let spoken = voice.filter { $0.value.dictations > 0 }
        // A day with dictations and no typing is still a day to send.
        return Set(totalsByDay.keys).union(spoken.keys).sorted().compactMap { day in
            var figures: [String: BoardDay.ModeFigures] = [:]
            for (mode, t) in totalsByDay[day] ?? [:] where t.chars > 0 {
                // The same bursts the median is taken over, so the count is its weight.
                let counted = (burstsByDay[day]?[mode] ?? []).filter {
                    $0.duration >= Insights.minimumBurstSeconds && $0.netWPM != nil
                }
                figures[mode] = BoardDay.ModeFigures(
                    netWPM: t.netWPM, accuracy: t.accuracy, activeMinutes: t.activeSeconds / 60, cleanWords: t.cleanWords,
                    medianBurstWPM: Insights.medianBurstNetWPM(counted), burstCount: counted.count, rhythm: t.rhythmCV
                )
            }
            guard !figures.isEmpty || spoken[day] != nil else { return nil }
            let goalMet = goal.map { $0.progress(goalInput[day] ?? []) >= $0.target } ?? false
            return BoardDay(day: day, modes: figures, goalMet: goalMet, voice: spoken[day])
        }
    }
}

/// What is sent for one day: per mode a handful of aggregates, and whether the goal was met.
public struct BoardDay: Equatable, Sendable {
    public struct ModeFigures: Equatable, Sendable {
        public var netWPM: Double?
        public var accuracy: Double?
        public var activeMinutes: Double
        public var cleanWords: Int
        public var medianBurstWPM: Double?
        public var burstCount: Int
        /// Coefficient of variation of the gaps between keys. A macro's is close to zero.
        public var rhythm: Double?

        public init(
            netWPM: Double?, accuracy: Double?, activeMinutes: Double, cleanWords: Int,
            medianBurstWPM: Double?, burstCount: Int, rhythm: Double?
        ) {
            self.netWPM = netWPM
            self.accuracy = accuracy
            self.activeMinutes = activeMinutes
            self.cleanWords = cleanWords
            self.medianBurstWPM = medianBurstWPM
            self.burstCount = burstCount
            self.rhythm = rhythm
        }
    }

    /// Local calendar day, `yyyy-MM-dd`.
    public var day: String
    /// Keyed by one of `Boards.modes`.
    public var modes: [String: ModeFigures]
    public var goalMet: Bool
    /// The day's dictations: how many, the seconds spent speaking, the corrections after them and,
    /// when words were counted, how many words. Nil on a day with none.
    public var voice: VoiceTotals?

    public init(day: String, modes: [String: ModeFigures], goalMet: Bool, voice: VoiceTotals? = nil) {
        self.day = day
        self.modes = modes
        self.goalMet = goalMet
        self.voice = voice
    }

    public var path: String { "/v1/days/\(day)" }

    private static func rounded(_ value: Double?, _ places: Int) -> Any {
        guard let value, value.isFinite else { return NSNull() }
        // A decimal number, so the body reads 61.2 and not the nearest binary fraction's 17 digits.
        return NSDecimalNumber(string: String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value))
    }

    /// The request body as a dictionary. A figure there is no measurement for is null.
    public var object: [String: Any] {
        var modesObject: [String: Any] = [:]
        for (mode, m) in modes {
            modesObject[mode] = [
                "net_wpm": Self.rounded(m.netWPM, 1),
                "accuracy": Self.rounded(m.accuracy, 4),
                "active_minutes": Self.rounded(m.activeMinutes, 1),
                "clean_words": m.cleanWords,
                "median_burst_wpm": Self.rounded(m.medianBurstWPM, 1),
                "burst_count": m.burstCount,
                "rhythm": Self.rounded(m.rhythm, 3),
            ] as [String: Any]
        }
        var object: [String: Any] = ["modes": modesObject, "goal_met": goalMet]
        if let voice, voice.dictations > 0 {
            let seconds = min(max(voice.seconds, 0), 16 * 3600)
            var spoken: [String: Any] = ["dictations": min(voice.dictations, 5000), "seconds": Self.rounded(seconds, 1)]
            // Words go only when they were counted, with the speaking time they cover; never more
            // than the server would believe for that time.
            if voice.counted > 0, voice.words > 0 {
                let covered = min(max(voice.countedSeconds, 0), seconds)
                spoken["words"] = min(voice.words, Int(covered / 60 * 400) + 20)
                spoken["counted_seconds"] = Self.rounded(covered, 1)
            }
            if voice.fixes > 0 { spoken["fixes"] = min(voice.fixes, 100_000) }
            object["voice"] = spoken
        }
        return object
    }

    /// The exact bytes sent as the request body. Keys are sorted, so the same day always gives
    /// the same bytes.
    public func body() throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

/// The rankings `flurry-sync ranks` last fetched, kept in `boards-cache.json` for the dashboard.
/// Its text came from a server and, through it, from other people, so `sanitized()` is applied
/// both before it is written and after it is read.
public struct BoardsCache: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public var rank: Int
        public var handle: String
        public var value: Double
        public var activeMinutes: Double
        /// On the voice board, how many dictations the minutes come from.
        public var dictations: Int?
        /// On the voice board, true when every word behind the figure was counted on that person's
        /// Mac; false or absent when some were reckoned from speaking time, and the figure is an estimate.
        public var measured: Bool?

        public init(rank: Int, handle: String, value: Double, activeMinutes: Double, dictations: Int? = nil, measured: Bool? = nil) {
            self.rank = rank
            self.handle = handle
            self.value = value
            self.activeMinutes = activeMinutes
            self.dictations = dictations
            self.measured = measured
        }

        /// The row's figure on the voice board, "≈" in front unless it was measured.
        public var timeSaved: String {
            (measured == true ? "" : "≈ ") + String(format: "%.1f min saved", value)
        }

        enum CodingKeys: String, CodingKey {
            case rank, handle, value, dictations, measured
            case activeMinutes = "active_minutes"
        }
    }

    /// The caller's own figure, shown whether or not they are in `rows`.
    public struct You: Codable, Equatable, Sendable {
        public var handle: String
        public var value: Double?
        public var activeMinutes: Double
        public var hidden: Bool
        public var ranked: Bool
        public var rank: Int?
        /// Why the caller is not in the rows, when they are not.
        public var reason: String?

        public init(handle: String, value: Double?, activeMinutes: Double, hidden: Bool, ranked: Bool, rank: Int?, reason: String?) {
            self.handle = handle
            self.value = value
            self.activeMinutes = activeMinutes
            self.hidden = hidden
            self.ranked = ranked
            self.rank = rank
            self.reason = reason
        }

        enum CodingKeys: String, CodingKey {
            case handle, value, hidden, ranked, rank, reason
            case activeMinutes = "active_minutes"
        }
    }

    /// Someone on the board with too little typing to be ranked yet, as the public page lists them.
    public struct Waiting: Codable, Equatable, Sendable {
        public var handle: String
        public var activeMinutes: Double

        public init(handle: String, activeMinutes: Double) {
            self.handle = handle
            self.activeMinutes = activeMinutes
        }

        enum CodingKeys: String, CodingKey {
            case handle
            case activeMinutes = "active_minutes"
        }
    }

    /// One board read for one week, mode and metric. Decodes straight from the service's answer.
    public struct View: Codable, Equatable, Sendable {
        /// `yyyy-Www`, or `all`.
        public var week: String
        /// A mode id, or `all`.
        public var mode: String
        public var metric: String
        public var rows: [Row]
        public var you: You
        /// Those on the board and not ranked yet. Only the public page of the global board says; nil elsewhere.
        public var waiting: [Waiting]?

        public init(week: String, mode: String, metric: String, rows: [Row], you: You, waiting: [Waiting]? = nil) {
            self.week = week
            self.mode = mode
            self.metric = metric
            self.rows = rows
            self.you = you
            self.waiting = waiting
        }
    }

    public struct Board: Codable, Equatable, Sendable, Identifiable {
        public var code: String
        public var name: String
        public var views: [View]
        /// True for the organisation the person chose; nil in a cache written before organisations.
        public var org: Bool?
        /// The person's role in an organisation: `member`, `admin`, or `pending` while an admin has
        /// not let them in, when the board has no views.
        public var role: String?
        /// For an admin, how many people are waiting to be let in.
        public var waiting: Int?
        public var id: String { code }

        public init(code: String, name: String, views: [View], org: Bool? = nil, role: String? = nil, waiting: Int? = nil) {
            self.code = code
            self.name = name
            self.views = views
            self.org = org
            self.role = role
            self.waiting = waiting
        }

        public func view(week: String, mode: String, metric: String) -> View? {
            views.first { $0.week == week && $0.mode == mode && $0.metric == metric }
        }
    }

    public var fetchedAt: Date
    public var handle: String
    public var hidden: Bool
    /// The week the weekly views are for, `yyyy-Www`.
    public var week: String
    public var boards: [Board]

    public init(fetchedAt: Date, handle: String, hidden: Bool, week: String, boards: [Board]) {
        self.fetchedAt = fetchedAt
        self.handle = handle
        self.hidden = hidden
        self.week = week
        self.boards = boards
    }

    enum CodingKeys: String, CodingKey {
        case handle, hidden, week, boards
        case fetchedAt = "fetched_at"
    }

    static let maximumRows = 100

    /// Printable text of a bounded length: no control characters, no line breaks.
    public static func printable(_ text: String, limit: Int) -> String {
        String(text.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .control
            && $0.properties.generalCategory != .format && $0.properties.generalCategory != .lineSeparator
            && $0.properties.generalCategory != .paragraphSeparator
        }.map(Character.init).prefix(limit))
    }

    /// The same rankings with everything that is not what it should be dropped: rows whose handle
    /// is not a handle, boards whose code is not a code, views for an unknown mode or metric, and
    /// control characters in board names and reasons.
    public func sanitized() -> BoardsCache {
        var copy = self
        copy.handle = Boards.isValidHandle(handle) ? handle : ""
        copy.week = Self.printable(week, limit: 8)
        copy.boards = boards.filter { Boards.isValidCode($0.code) }.map { board in
            var board = board
            board.name = Self.printable(board.name, limit: 40)
            board.role = board.role.flatMap { ["member", "admin", "pending"].contains($0) ? $0 : nil }
            board.waiting = board.waiting.map { min(max($0, 0), 100_000) }
            board.views = board.views.filter {
                ($0.mode == "all" || Boards.modes.contains($0.mode)) && (Boards.metrics.contains($0.metric) || ($0.metric == Boards.voiceMetric && $0.mode == "all"))
            }.map { view in
                var view = view
                view.week = Self.printable(view.week, limit: 8)
                view.rows = Array(view.rows.filter { Boards.isValidHandle($0.handle) && $0.value.isFinite && $0.activeMinutes.isFinite }
                    .prefix(Self.maximumRows))
                view.waiting = view.waiting.map { Array($0.filter { Boards.isValidHandle($0.handle) && $0.activeMinutes.isFinite }.prefix(Self.maximumRows)) }
                view.you.handle = copy.handle
                view.you.reason = view.you.reason.map { Self.printable($0, limit: 200) }
                if let value = view.you.value, !value.isFinite { view.you.value = nil }
                return view
            }
            return board
        }
        return copy
    }
}

/// What this Mac last sent to the board, day by day, as a fingerprint of each day's body. With it,
/// a sync sends only the days that changed (usually today alone, often none) instead of
/// the whole fortnight every time. Kept in `boards-sent.json`; it holds no figures, only hashes.
public struct BoardsSent: Codable, Equatable, Sendable {
    /// Whose days these are: the server and install they were sent as. Another identity starts afresh.
    public var server: String
    public var installID: String
    /// When every day in the window was last sent, whatever its fingerprint said.
    public var fullSendAt: Date?
    /// Day (`yyyy-MM-dd`) to the fingerprint of the body last accepted for it.
    public var days: [String: String]

    /// Everything goes again this often, so a server that lost a day gets it back within a day.
    public static let fullSendEvery: TimeInterval = 24 * 3600

    public init(server: String, installID: String, fullSendAt: Date? = nil, days: [String: String] = [:]) {
        self.server = server
        self.installID = installID
        self.fullSendAt = fullSendAt
        self.days = days
    }

    public static func fingerprint(_ body: Data) -> String {
        SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    }

    /// The days to send now, and whether that is all of them: those whose body differs from what
    /// was last accepted, or every day when nothing was recorded for this identity or a day has passed
    /// since everything last went.
    public static func due(_ bodies: [String: Data], sent: BoardsSent?, server: String, installID: String, now: Date = Date()) -> (days: [String], full: Bool) {
        let all = bodies.keys.sorted()
        guard let sent, sent.server == server, sent.installID == installID, let last = sent.fullSendAt,
              now >= last, now.timeIntervalSince(last) < fullSendEvery else { return (all, true) }
        return (all.filter { sent.days[$0] != fingerprint(bodies[$0] ?? Data()) }, false)
    }
}
