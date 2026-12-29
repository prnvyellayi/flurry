import Foundation

/// The screens of the setup window, in order.
public enum SetupStep: Int, CaseIterable, Sendable {
    case welcome, signIn, organisation, inputMonitoring, notifications, extras, firstMinute, done

    /// A short name, for file names and the step dots' accessibility labels.
    public var name: String {
        switch self {
        case .welcome: return "welcome"
        case .signIn: return "sign-in"
        case .organisation: return "organisation"
        case .inputMonitoring: return "input-monitoring"
        case .notifications: return "notifications"
        case .extras: return "extras"
        case .firstMinute: return "first-minute"
        case .done: return "done"
        }
    }
}

/// What decides which screens setup shows.
public struct SetupFacts: Equatable, Sendable {
    /// The privacy rules were agreed to.
    public var consented: Bool
    /// Signed in to the leaderboard with a handle name.
    public var signedIn: Bool
    /// macOS lets this copy of Flurry see the keyboard.
    public var permissionGranted: Bool

    public init(consented: Bool = false, signedIn: Bool = false, permissionGranted: Bool = false) {
        self.consented = consented
        self.signedIn = signedIn
        self.permissionGranted = permissionGranted
    }
}

/// Which screen comes next in the app's guided setup. Pure: no window, no agent.
public enum SetupFlow {
    /// Seconds of typing the first minute asks for: a little over the minute the board needs.
    public static let firstMinuteSeconds = 64.0

    /// The organisation is asked only of someone signed in; the first minute of typing only when it
    /// can be sent and counted.
    public static func isShown(_ step: SetupStep, _ facts: SetupFacts) -> Bool {
        switch step {
        case .organisation: return facts.signedIn
        case .firstMinute: return facts.signedIn && facts.permissionGranted
        default: return true
        }
    }

    public static func visibleSteps(_ facts: SetupFacts) -> [SetupStep] {
        SetupStep.allCases.filter { isShown($0, facts) }
    }

    public static func next(after step: SetupStep, _ facts: SetupFacts) -> SetupStep? {
        SetupStep.allCases.filter { $0.rawValue > step.rawValue }.first { isShown($0, facts) }
    }

    /// The screen "Back" goes to. None from the first, and none from the last: what was sent cannot be unsent.
    public static func previous(before step: SetupStep, _ facts: SetupFacts) -> SetupStep? {
        guard step != .done else { return nil }
        return SetupStep.allCases.filter { $0.rawValue < step.rawValue }.last { isShown($0, facts) }
    }

    /// What is kept in the store so that a relaunch opens on the same screen. Nothing for the first
    /// screen (nothing was agreed yet) or the last (setup is over).
    public static func savedValue(for step: SetupStep) -> Int? {
        step == .welcome || step == .done ? nil : step.rawValue
    }

    /// Where the window opens. Without agreement, on the first screen. With a saved screen, on that
    /// one, or the next one that applies. Agreed but nothing saved (set up from the terminal, or the
    /// window was closed after Input Monitoring) it is the permission that is missing, so that screen.
    public static func start(saved: Int?, _ facts: SetupFacts) -> SetupStep {
        guard facts.consented else { return .welcome }
        guard let saved, let step = SetupStep(rawValue: saved), step != .welcome, step != .done else { return .inputMonitoring }
        if isShown(step, facts) { return step }
        return next(after: step, facts) ?? .inputMonitoring
    }

    /// Closing the window after the permission screen was passed ends setup for good; before that,
    /// the saved screen stays so the next launch carries on.
    public static func closingEndsSetup(at step: SetupStep) -> Bool {
        step.rawValue > SetupStep.inputMonitoring.rawValue
    }

    /// The board's page for this person's row on today's list.
    public static func boardURL(server: String, handle: String?) -> URL? {
        // A server address that is not one is no reason to open a different site: the caller says so.
        guard let address = try? Boards.serverAddress(server.isEmpty ? Boards.publicAddress : server),
              var parts = URLComponents(string: Boards.site(for: address) + "/board") else { return nil }
        var items = [URLQueryItem(name: "period", value: "day")]
        if let handle, Boards.isValidHandle(handle) { items.append(URLQueryItem(name: "you", value: handle)) }
        parts.queryItems = items
        return parts.url
    }
}

// MARK: - Organisations

/// What `flurry-sync orgs` prints: the organisations anyone signed in can join, and this person's own.
/// Names came from other people, so they are cleaned and codes are checked.
public struct OrgListing: Equatable, Sendable {
    public struct Org: Equatable, Sendable {
        public var code: String
        public var name: String
        public var members: Int

        public init(code: String, name: String, members: Int) {
            self.code = code
            self.name = name
            self.members = members
        }
    }

    /// An organisation this person is in or has asked to join.
    public struct Own: Equatable, Sendable {
        public var code: String
        public var name: String
        /// `member`, `admin` or `pending`.
        public var role: String
        /// For an admin: people waiting to be let in.
        public var waiting: Int

        public init(code: String, name: String, role: String = "member", waiting: Int = 0) {
            self.code = code
            self.name = name
            self.role = role
            self.waiting = waiting
        }
    }

    public var orgs: [Org]
    public var yours: [Own]

    public init(orgs: [Org], yours: [Own] = []) {
        self.orgs = orgs
        self.yours = yours
    }

    /// How many organisations the choice lists; the rest are in `flurry board org list`.
    public static let choiceLimit = 7
    /// How many organisations one person can be in, those they are waiting to be let into included.
    /// The server holds the rule; this is for saying so before asking.
    public static let ownLimit = 5

    /// The one JSON line of the command's output, or nil when there is none or it is not an answer.
    public static func parse(_ output: String) -> OrgListing? {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let answer = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        let orgs: [Org] = (answer["orgs"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let code = entry["code"] as? String, Boards.isValidCode(code) else { return nil }
            let name = BoardsCache.printable(entry["name"] as? String ?? "", limit: 40).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : Org(code: code, name: name, members: max(0, entry["members"] as? Int ?? 0))
        }
        let yours: [Own] = (answer["yours"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let code = entry["code"] as? String, Boards.isValidCode(code) else { return nil }
            let name = BoardsCache.printable(entry["name"] as? String ?? "", limit: 40).trimmingCharacters(in: .whitespaces)
            let role = (entry["role"] as? String).flatMap { ["member", "admin", "pending"].contains($0) ? $0 : nil } ?? "member"
            return Own(code: code, name: name.isEmpty ? code : name, role: role, waiting: max(0, entry["pending"] as? Int ?? 0))
        }
        return OrgListing(orgs: orgs, yours: yours)
    }

    /// True when this person is in one of the list's organisations, or has asked to be.
    public func isYours(_ code: String) -> Bool { yours.contains { $0.code == code } }

    /// True when they are in as many as a person can be.
    public var isFull: Bool { yours.count >= Self.ownLimit }

    /// What the person can pick: biggest first, without their own, at most `choiceLimit`.
    public var choices: [Org] {
        let others = orgs.filter { !isYours($0.code) }
        let sorted = others.enumerated().sorted { ($0.element.members, $1.offset) > ($1.element.members, $0.offset) }.map(\.element)
        return Array(sorted.prefix(Self.choiceLimit))
    }

    /// True when more organisations exist than the choice lists.
    public var hasMore: Bool { orgs.filter { !isYours($0.code) }.count > Self.choiceLimit }

    /// "Asked to join X. An admin has to let you in." for the first one an admin has not let this person into.
    public var pendingSentence: String? {
        yours.first { $0.role == "pending" }.map(Self.pendingSentence)
    }

    static func pendingSentence(_ own: Own) -> String { "Asked to join \(own.name). An admin has to let you in." }

    /// One line about each organisation this person is in, for the screen that shows them and goes on.
    public var membershipSentences: [(good: Bool, text: String)] {
        yours.map { own in
            if own.role == "pending" { return (false, Self.pendingSentence(own)) }
            var text = "You are in \(own.name)"
            if let members = orgs.first(where: { $0.code == own.code })?.members { text += " · \(members) \(members == 1 ? "person" : "people")" }
            if own.role == "admin" {
                text += " · you are an admin"
                if own.waiting > 0 { text += " · \(own.waiting) waiting to join" }
            }
            return (true, text)
        }
    }

    /// The same as one piece of text; nil when they are in none.
    public var membershipSentence: String? {
        yours.isEmpty ? nil : membershipSentences.map(\.text).joined(separator: "\n")
    }

    /// Whether a name for a new organisation is worth sending: public, 2 to 32 letters, digits or spaces.
    public static func cleanName(_ typed: String) -> String {
        typed.split(separator: " ").joined(separator: " ")
    }

    public static func isPlausibleName(_ name: String) -> Bool {
        (2...32).contains(name.count) && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }
    }
}

// MARK: - The first rank

/// Where a new person starts on today's global board, from `flurry-sync today`.
public struct SetupStanding: Equatable, Sendable {
    public var rank: Int?
    /// How many are ranked on the global board today.
    public var ranked: Int
    public var wpm: Double?
    /// Why this person is not ranked yet, when they are not.
    public var reason: String?
    public var orgName: String?
    public var orgRank: Int?
    public var orgRanked: Int
    /// The top of the global board.
    public var top: [BoardsCache.Row]
    public var handle: String

    public init(
        rank: Int? = nil, ranked: Int = 0, wpm: Double? = nil, reason: String? = nil, orgName: String? = nil, orgRank: Int? = nil,
        orgRanked: Int = 0, top: [BoardsCache.Row] = [], handle: String = ""
    ) {
        self.rank = rank
        self.ranked = ranked
        self.wpm = wpm
        self.reason = reason
        self.orgName = orgName
        self.orgRank = orgRank
        self.orgRanked = orgRanked
        self.top = top
        self.handle = handle
    }

    /// One line of `flurry-sync today`: a board and its ranking for the day.
    private struct TodayLine: Decodable {
        var code: String
        var name: String
        var org: Bool
        var view: BoardsCache.View
    }

    /// Reads the command's output. Nil when there is no line for the global board. The text came from a
    /// server, so it goes through the cache's own cleaning first.
    public static func parse(todayOutput: String, handle: String) -> SetupStanding? {
        let lines = todayOutput.split(separator: "\n").filter { $0.hasPrefix("{") }
            .compactMap { try? JSONDecoder().decode(TodayLine.self, from: Data($0.utf8)) }
        guard let first = lines.first(where: { $0.code == Boards.globalBoard }) else { return nil }
        let cache = BoardsCache(
            fetchedAt: Date(), handle: handle, hidden: first.view.you.hidden, week: "today",
            boards: lines.map { line in
                var view = line.view
                view.week = "today"
                return BoardsCache.Board(code: line.code, name: line.name, views: [view], org: line.org)
            }
        ).sanitized()
        guard let global = cache.boards.first(where: { $0.code == Boards.globalBoard })?.views.first else { return nil }
        var standing = SetupStanding(rank: nil, ranked: global.rows.count, wpm: nil, reason: global.you.reason, top: Array(global.rows.prefix(5)), handle: cache.handle)
        if global.you.ranked, let rank = global.you.rank, let value = global.you.value {
            standing.rank = rank
            standing.wpm = value
            standing.reason = nil
        }
        if let org = cache.boards.first(where: { $0.org == true }), let view = org.views.first, view.you.ranked, let place = view.you.rank {
            standing.orgName = org.name
            standing.orgRank = place
            standing.orgRanked = view.rows.count
        }
        return standing
    }

    /// "You start at #3 of 6 on today's global board, and #1 of 4 at Friday typists, at 62 wpm."
    public var headline: String {
        guard let rank else { return "You are not ranked yet today." }
        var text = "You start at #\(rank)" + (ranked > 1 ? " of \(ranked)" : "") + " on today's global board"
        if let orgName, let orgRank { text += ", and #\(orgRank)" + (orgRanked > 1 ? " of \(orgRanked)" : "") + " at \(orgName)" }
        if let wpm { text += ", at \(Format.wpm(wpm)) wpm" }
        return text + "."
    }

    /// What follows the headline.
    public var detail: String {
        rank == nil
            ? "The rank follows your own typing: " + (reason ?? "the board did not say why") + "."
            : "It moves with your real typing from here."
    }
}
