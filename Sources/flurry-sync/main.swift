import Foundation
import FlurryCore
import FlurryStore

// `flurry-sync`: the only program in Flurry that opens a network connection. It reads daily
// aggregates from the store and talks to the leaderboard service. The agent, the dashboard and
// the `flurry` CLI start it as a child process and never connect to anything themselves.
//
// Nothing is sent before a handle is registered, and `preview` prints exactly what `push` sends.

let usage = """
flurry-sync: opt-in leaderboards. Sends daily aggregates only; never what you type.

  flurry-sync server <url>       Use another leaderboard server (https, or http://localhost)
                                  instead of \(PublicService.address)
  flurry-sync register <handle>  Register a handle name (3 to 24 of A-Z a-z 0-9 _ -)
  flurry-sync create <name>      Create a board and join it; prints its code
  flurry-sync join <code>        Join a board (`global` is the board of everyone who opted in)
  flurry-sync leave <code>       Leave a board; leaving your last one deletes what you sent
  flurry-sync preview            Print exactly what `push` would send, and send nothing
  flurry-sync signin github|google   Sign in in the browser and join the global board
  flurry-sync handle <name>      Pick your public handle name, the first time you sign in
  flurry-sync push               Send the last \(Boards.pushDays) days
  flurry-sync ranks              Fetch rankings, print them, and save them for the dashboard
  flurry-sync today              Print today's rankings, global and your organisation's, one JSON line each; saves nothing
  flurry-sync orgs               Print the organisations anyone can join, and yours (up to 5), as one line of JSON
  flurry-sync org-create <name>  Create an organisation as its first admin
  flurry-sync org-members [--org <name or code>]   Print who is in your organisation and who is waiting, as JSON (admins)
  flurry-sync org-change allow|remove|admin|unadmin [--org <name or code>] <handle>...   Let people in (`all` for everyone waiting), take them out, or change who is an admin
  flurry-sync org-change add [--org <name or code>] <handle>...|all   For those who run the server: add people who have not asked
                                 `--org` says which organisation, for an admin of more than one
  flurry-sync hide on|off        Hide your rank on every board, or show it again
  flurry-sync picture on|off     Show your GitHub or Google profile picture on the board, or not
  flurry-sync delete-me          Delete everything you sent, and your handle name
  flurry-sync update check       Ask the website's latest.json whether a newer Flurry exists
  flurry-sync update fetch       Download and unpack the checked update, verified against its SHA-256
"""

func warn(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

let files = BoardsFiles()

enum PublicService {
    /// The public Flurry board service, used until `flurry board server` names another. A
    /// static, not a top-level `let`: the usage text above is built before any top-level value
    /// declared after it exists.
    static let address = Boards.publicAddress
}

/// The server to use when none has been saved. `FLURRY_BOARDS_SERVER` replaces the public one;
/// set to nothing it means "no default", which is how the tests keep away from the real service.
func defaultServer() throws -> String {
    guard let override = ProcessInfo.processInfo.environment["FLURRY_BOARDS_SERVER"] else { return PublicService.address }
    if override.isEmpty {
        throw SyncError(message: "No leaderboard server is set. Run `flurry board server <url>` first.")
    }
    do { return try Boards.serverAddress(override) } catch let error as BoardsError { throw SyncError(message: error.description) }
}

func credentials() throws -> BoardsCredentials {
    if let saved = try files.loadCredentials() { return saved }
    return BoardsCredentials(server: try defaultServer())
}

func registeredClient() throws -> Client {
    let saved = try credentials()
    guard saved.isRegistered else {
        throw SyncError(message: "Not signed in yet. Run `flurry board signin`.")
    }
    return try Client(credentials: saved)
}

func jsonBody(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

func boardCode(_ text: String) throws -> String {
    let code = text.lowercased()
    guard Boards.isValidCode(code) else { throw SyncError(message: "Not a board code: \(text).") }
    return code
}

/// The days `push` sends, built from the store. Reads only; a missing database is an error
/// rather than a reason to create one.
func daysToSend() throws -> [BoardDay] {
    guard FileManager.default.fileExists(atPath: Store.defaultURL.path) else {
        throw SyncError(message: "No data yet: Flurry has not run on this Mac.")
    }
    let store = try Store()
    let settings = try store.loadSettings()
    let range = DayRange.last(Boards.pushDays)
    return Boards.days(
        totals: try store.totalsByDayAndMode(in: range), bursts: try store.bursts(in: range),
        goal: settings.dailyGoal, rules: settings.rules, voice: try store.voiceByDay(in: range)
    )
}

// MARK: - Commands

func setServer(_ text: String) throws {
    let address: String
    do { address = try Boards.serverAddress(text) } catch let error as BoardsError { throw SyncError(message: error.description) }
    if let saved = try files.loadCredentials(), saved.isRegistered, saved.server != address {
        throw SyncError(message: "You are registered as \(saved.handle ?? "?") on \(saved.server). Run `flurry board delete-me` there before changing server.")
    }
    var saved = try files.loadCredentials() ?? BoardsCredentials(server: address)
    saved.server = address
    try files.save(saved)
    print("Leaderboard server set to \(address). Nothing has been sent.")
    print("Next: flurry board register <handle>")
}

// MARK: - Signing in
//
// `signin-start` asks the service for a sign-in and opens its page in the browser; `signin-wait`
// asks how it is going until the person has finished there; `handle` gives a new account its
// public name. They are separate so the dashboard can show the code while it waits.

func signInStart(_ provider: String) throws {
    let saved = try credentials()
    if saved.isRegistered {
        throw SyncError(message: "Already signed in as \(saved.handle ?? "?") on \(saved.server).")
    }
    guard BoardsSignIn.providers.contains(provider) else {
        throw SyncError(message: "Sign in with github or google.")
    }
    let client = try Client(credentials: saved)
    let server = try Boards.serverAddress(saved.server)
    let answer = try client.send("POST", "/v1/auth/sessions", body: try jsonBody(["provider": provider]), signed: false)
    // Everything in the answer is checked before it is shown, stored or opened.
    let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
    func plain(_ key: String, _ lengths: ClosedRange<Int>) -> String? {
        guard let value = answer[key] as? String, lengths.contains(value.count),
              value.unicodeScalars.allSatisfy(safe.contains) else { return nil }
        return value
    }
    guard let session = plain("session", 16...128), let token = plain("token", 32...128), let code = plain("code", 4...8),
          let address = answer["url"] as? String, address == "\(server)/v1/auth/sessions/\(session)/go",
          let url = URL(string: address) else {
        throw SyncError(message: "The server's answer was not a sign-in.")
    }
    try files.save(BoardsSignIn(server: server, session: session, token: token, code: code, provider: provider, startedAt: Date()))
    print("Signing in with \(BoardsSignIn.title(provider)). Your browser should show the code \(code); continue there only if it does.")
    // For a Mac reached over ssh, and for tests: say the address instead of opening it.
    if ProcessInfo.processInfo.environment["FLURRY_NO_BROWSER"] != nil {
        print("Open this address in a browser: \(address)")
        return
    }
    let opener = Process()
    opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    opener.arguments = [url.absoluteString]
    opener.standardOutput = FileHandle.nullDevice
    opener.standardError = FileHandle.nullDevice
    if (try? opener.run()) == nil {
        print("Open this address in a browser on this Mac: \(address)")
    } else {
        opener.waitUntilExit()
        if opener.terminationStatus != 0 { print("Open this address in a browser on this Mac: \(address)") }
    }
}

/// Saves what the service handed over at the end of a sign-in and sends the first days.
func finishSignIn(_ answer: [String: Any], _ pending: BoardsSignIn) throws {
    guard let installID = answer["install_id"] as? String, let secret = answer["secret"] as? String,
          let handle = answer["handle"] as? String, !installID.isEmpty, !secret.isEmpty, Boards.isValidHandle(handle) else {
        throw SyncError(message: "The server's answer had no handle name, install id or secret.")
    }
    try files.save(BoardsCredentials(server: pending.server, handle: handle, installID: installID, secret: secret))
    files.removeSignIn()
    print("Signed in as \(handle). You are on the global board; your daily totals are sent every 15 minutes while Flurry runs.")
    // The handle is the news; a first send or fetch that fails is tried again within the hour.
    do {
        _ = try push()
        try ranks()
    } catch let error as SyncError {
        warn("Signed in, but the first send did not finish: \(error.message)")
    }
}

/// Exit status 0 when signed in, 3 when signed in and a handle is still to be picked.
func signInWait() throws -> Int32 {
    guard var pending = files.loadSignIn() else {
        throw SyncError(message: "No sign-in is in progress. Start one with `flurry board signin`.")
    }
    if pending.needsHandle {
        print("You are signed in. Pick your public handle name: flurry board handle <name>")
        return 3
    }
    let client = try Client(credentials: BoardsCredentials(server: pending.server))
    while !pending.isExpired() {
        let answer = try client.send("GET", "/v1/auth/sessions/\(pending.session)", signed: false, headers: ["X-Flurry-Session-Token": pending.token])
        switch answer["status"] as? String {
        case "signed_in":
            try finishSignIn(answer, pending)
            return 0
        case "needs_handle":
            pending.needsHandle = true
            try files.save(pending)
            print("You are signed in. Pick your public handle name: flurry board handle <name>")
            return 3
        default:
            Thread.sleep(forTimeInterval: 2)
        }
    }
    files.removeSignIn()
    throw SyncError(message: "The sign-in was not finished in the browser within 10 minutes. Start again with `flurry board signin`.")
}

func chooseHandle(_ handle: String) throws {
    guard let pending = files.loadSignIn(), pending.needsHandle else {
        throw SyncError(message: "There is no sign-in waiting for a handle name. Start with `flurry board signin`.")
    }
    guard Boards.isValidHandle(handle) else {
        throw SyncError(message: "A handle name is 3 to 24 of A-Z a-z 0-9 _ -. It is public: use your name or email only if you mean to.")
    }
    let client = try Client(credentials: BoardsCredentials(server: pending.server))
    let answer = try client.send(
        "POST", "/v1/auth/sessions/\(pending.session)/register", body: try jsonBody(["handle": handle]),
        signed: false, headers: ["X-Flurry-Session-Token": pending.token]
    )
    try finishSignIn(answer, pending)
}

func register(_ handle: String) throws {
    var saved = try credentials()
    if saved.isRegistered {
        throw SyncError(message: "Already registered as \(saved.handle ?? "?") on \(saved.server).")
    }
    guard Boards.isValidHandle(handle) else {
        throw SyncError(message: "A handle name is 3 to 24 of A-Z a-z 0-9 _ -. It is public: use your name or email only if you mean to.")
    }
    let answer = try Client(credentials: saved).send("POST", "/v1/installs", body: try jsonBody(["handle": handle]), signed: false)
    guard let installID = answer["install_id"] as? String, let secret = answer["secret"] as? String, !installID.isEmpty, !secret.isEmpty else {
        throw SyncError(message: "The server's answer had no install id or secret.")
    }
    saved.handle = handle
    saved.installID = installID
    saved.secret = secret
    try files.save(saved)
    print("Registered as \(handle). Only the handle name has been sent so far.")
    print("Join a board to start sharing: flurry board join global, or flurry board create <name>.")
    print("Once you are on a board, this is what is sent:")
    for line in Boards.shared { print("  - \(line)") }
    print(Boards.neverShared)
    print("See it first with: flurry board preview")
}

func create(_ name: String) throws {
    // Leaving a last board deletes this person's days on the server, and joining one after that
    // needs them all again: forget what was sent, so the next push sends every day.
    files.removeSent()
    let answer = try registeredClient().send("POST", "/v1/boards", body: try jsonBody(["name": name]))
    guard let code = answer["code"] as? String, Boards.isValidCode(code) else {
        throw SyncError(message: "The server's answer had no board code.")
    }
    print("Created the board and joined it. Its code is \(code)")
    print("Anyone with the code can join: flurry board join \(code). You have no extra powers on it.")
}

func join(_ text: String) throws {
    // Leaving a last board deletes this person's days on the server, and joining one after that
    // needs them all again: forget what was sent, so the next push sends every day.
    files.removeSent()
    let code = try boardCode(text)
    let answer = try registeredClient().send("POST", "/v1/boards/\(code)/join")
    let name = (answer["name"] as? String).map { BoardsCache.printable($0, limit: 40) } ?? code
    if answer["role"] as? String == "pending" {
        print("Asked to join \(name). An admin there has to let you in; until then you rank on the global board only.")
        return
    }
    print("Joined \(name) (\(code)). Your days are sent by `flurry board push`, and every 15 minutes while Flurry runs.")
}

func leave(_ text: String) throws {
    // Leaving a last board deletes this person's days on the server, and joining one after that
    // needs them all again: forget what was sent, so the next push sends every day.
    files.removeSent()
    let code = try boardCode(text)
    let answer = try registeredClient().send("DELETE", "/v1/boards/\(code)/membership")
    print("Left \(code).")
    if answer["days_deleted"] as? Bool == true {
        print("That was your last board, so the server deleted every day you sent.")
    }
}

func preview() throws {
    let days = try daysToSend()
    if days.isEmpty { warn("Nothing to send: no typing in the last \(Boards.pushDays) days.") }
    for day in days {
        print("PUT \(day.path)")
        print(String(decoding: try day.body(), as: UTF8.self))
    }
}

func push() throws -> Int32 {
    let client = try registeredClient()
    let days = try daysToSend()
    guard !days.isEmpty else {
        print("Nothing to send: no typing in the last \(Boards.pushDays) days.")
        return 0
    }
    // Only the days that changed since they were last accepted go, in one request; everything goes
    // again once a day. A sync is usually today alone, and often nothing at all.
    var bodies: [String: Data] = [:]
    for day in days { bodies[day.day] = try day.body() }
    let identity = (server: client.credentials.server, install: client.credentials.installID ?? "")
    var sent = files.loadSent()
    let due = BoardsSent.due(bodies, sent: sent, server: identity.server, installID: identity.install)
    guard !due.days.isEmpty else {
        print("Nothing new to send: the board has every day as it stands.")
        return 0
    }
    if sent == nil || sent?.server != identity.server || sent?.installID != identity.install {
        sent = BoardsSent(server: identity.server, installID: identity.install)
    }
    let wanted = days.filter { due.days.contains($0.day) }
    var refused = 0
    func accepted(_ day: BoardDay, ranked: Bool, reason: String?) {
        if ranked {
            print("\(day.day) sent")
        } else {
            print("\(day.day) sent, but not ranked: \(BoardsCache.printable(reason ?? "no reason given", limit: 200))")
        }
        sent?.days[day.day] = bodies[day.day].map(BoardsSent.fingerprint)
    }
    do {
        var object: [String: Any] = [:]
        for day in wanted { object[day.day] = day.object }
        let answer = try client.send("POST", "/v1/days", body: try jsonBody(["days": object]))
        let results = answer["results"] as? [String: [String: Any]] ?? [:]
        for day in wanted {
            guard let result = results[day.day] else {
                refused += 1
                warn("\(day.day) NOT sent: the server did not answer for it.")
                continue
            }
            if let problem = result["error"] as? String {
                refused += 1
                warn("\(day.day) REFUSED. \(BoardsCache.printable(problem, limit: 200))")
            } else {
                accepted(day, ranked: result["ranked"] as? Bool != false, reason: result["reason"] as? String)
            }
        }
    } catch let error as SyncError where error.status == 404 || error.status == 405 {
        // A server from before days went together: one request a day, as it always was.
        for day in wanted {
            do {
                let answer = try client.send("PUT", day.path, body: try day.body())
                accepted(day, ranked: answer["ranked"] as? Bool != false, reason: answer["reason"] as? String)
            } catch let error as SyncError where error.status == 400 {
                // One day the server will not take does not hold back the others.
                refused += 1
                warn("\(day.day) REFUSED. \(error.message)")
            } catch let error as SyncError where error.status == 409 {
                throw SyncError(message: "Nothing sent: you are not on a board. Run `flurry board join global` or `flurry board create <name>`.")
            }
        }
    } catch let error as SyncError where error.status == 409 {
        throw SyncError(message: "Nothing sent: you are not on a board. Run `flurry board join global` or `flurry board create <name>`.")
    }
    if due.full, refused == 0 { sent?.fullSendAt = Date() }
    // Days that have left the window are forgotten.
    if var record = sent {
        record.days = record.days.filter { bodies[$0.key] != nil }
        do { try files.save(record) } catch { warn("What was sent could not be recorded (\(error)); the next sync sends every day again.") }
    }
    if refused > 0 {
        warn("\(refused) of \(wanted.count) days were refused.")
        return 1
    }
    return 0
}

func formatted(_ value: Double?, metric: String) -> String {
    guard let value else { return "–" }
    switch metric {
    case "accuracy": return String(format: "%.1f%%", value * 100)
    case "consistency": return "\(Int(value)) day\(Int(value) == 1 ? "" : "s")"
    default: return String(format: "%.1f WPM", value)
    }
}

/// Today's global ranking by speed, all modes, as one line of JSON: what setup shows a new person.
/// The day is this Mac's own calendar day, the same name `push` sends its totals under.
func today() throws {
    let client = try registeredClient()
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    let query = "day=\(day)&mode=all&metric=speed"
    // The global board first, then each organisation the person is in.
    let mine = (try client.send("GET", "/v1/me"))["boards"] as? [[String: Any]] ?? []
    var boards: [(code: String, name: String, org: Bool)] = [(Boards.globalBoard, "Global", false)]
    for entry in mine where entry["org"] as? Bool == true && entry["role"] as? String != "pending" {
        guard let code = entry["code"] as? String, Boards.isValidCode(code) else { continue }
        boards.append((code, entry["name"] as? String ?? code, true))
    }
    for board in boards {
        var answer = try client.send("GET", "/v1/boards/\(board.code)?\(query)")
        guard (try? JSONDecoder().decode(BoardsCache.View.self, from: JSONSerialization.data(withJSONObject: answer))) != nil else {
            throw SyncError(message: "The server's answer for today's board \(board.code) was not a ranking.")
        }
        if board.code == Boards.globalBoard {
            // Who is not ranked yet is on the public page only.
            if let page = try? client.send("GET", "/v1/public/\(Boards.globalBoard)?\(query)", signed: false), let waiting = page["waiting"] {
                answer["waiting"] = waiting
            } else {
                warn("The list of people not ranked yet today could not be read.")
            }
        }
        let line: [String: Any] = ["code": board.code, "name": board.name, "org": board.org, "view": answer]
        print(String(decoding: try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]), as: UTF8.self))
    }
}

/// The organisations anyone signed in can join, biggest first, and those this person is in.
func orgs() throws {
    let client = try registeredClient()
    let list = try client.send("GET", "/v1/orgs")
    let mine = (try client.send("GET", "/v1/me"))["boards"] as? [[String: Any]] ?? []
    let yours: [[String: Any]] = mine.filter { $0["org"] as? Bool == true }.map { own in
        ["code": own["code"] as? String ?? "", "name": own["name"] as? String ?? "",
         "role": own["role"] as? String ?? "member", "pending": own["pending"] as? Int ?? 0]
    }
    let answer: [String: Any] = ["orgs": list["orgs"] as? [[String: Any]] ?? [], "yours": yours]
    print(String(decoding: try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys]), as: UTF8.self))
}

func createOrg(_ name: String) throws {
    // Leaving a last board deletes this person's days on the server, and joining one after that
    // needs them all again: forget what was sent, so the next push sends every day.
    files.removeSent()
    let answer = try registeredClient().send("POST", "/v1/orgs", body: try jsonBody(["name": name]))
    guard let code = answer["code"] as? String, Boards.isValidCode(code) else {
        throw SyncError(message: "The server's answer had no organisation code.")
    }
    let made = (answer["name"] as? String).map { BoardsCache.printable($0, limit: 40) } ?? name
    print("Created \(made). You are its admin: people who ask to join wait for you to let them in.")
}

/// The organisation an admin's command is about, from the server: the one named, by its name or
/// code, or the only one this person is an admin of. With several and none named, the error lists them.
func ownOrg(_ client: Client, named: String?) throws -> (code: String, name: String) {
    let mine = (try client.send("GET", "/v1/me"))["boards"] as? [[String: Any]] ?? []
    let all: [(code: String, name: String, admin: Bool)] = mine.compactMap { own in
        guard own["org"] as? Bool == true, let code = own["code"] as? String, Boards.isValidCode(code) else { return nil }
        return (code, BoardsCache.printable(own["name"] as? String ?? code, limit: 40), own["role"] as? String == "admin")
    }
    guard !all.isEmpty else { throw SyncError(message: "You are in no organisation. `flurry board org` picks one.") }
    if let named {
        let wanted = named.lowercased()
        guard let found = all.first(where: { $0.code == wanted || $0.name.lowercased() == wanted }) else {
            throw SyncError(message: "You are in no organisation called \(BoardsCache.printable(named, limit: 40)). Yours: \(all.map { "\($0.name) (\($0.code))" }.joined(separator: ", ")).")
        }
        return (found.code, found.name)
    }
    if all.count == 1 { return (all[0].code, all[0].name) }
    let admin = all.filter(\.admin)
    if admin.count == 1 { return (admin[0].code, admin[0].name) }
    let choices = (admin.isEmpty ? all : admin).map { "\($0.name) (\($0.code))" }.joined(separator: ", ")
    throw SyncError(message: admin.isEmpty
        ? "You are an admin of none of your organisations: \(choices)."
        : "You are an admin of \(admin.count) organisations. Say which with `--org <name or code>`: \(choices).")
}

/// Takes `--org <name or code>` out of the arguments, wherever it stands.
func takeOrg(_ words: inout [String]) throws -> String? {
    guard let at = words.firstIndex(of: "--org") else { return nil }
    guard at + 1 < words.count, !words[at + 1].isEmpty else { throw SyncError(message: "`--org` needs a name or a code.") }
    let name = words[at + 1]
    words.removeSubrange(at...(at + 1))
    return name
}

func orgMembers(org named: String?) throws {
    let client = try registeredClient()
    let answer = try client.send("GET", "/v1/orgs/\(try ownOrg(client, named: named).code)/members")
    print(String(decoding: try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys]), as: UTF8.self))
}

func orgChange(_ action: String, _ handles: [String], org named: String?) throws {
    let words = ["allow": "Let in", "remove": "Removed", "admin": "Now an admin", "unadmin": "No longer an admin", "add": "Added"]
    guard let done = words[action], !handles.isEmpty else {
        throw SyncError(message: "Use `org-change allow|remove|admin|unadmin <handle>...`; `allow all` lets in everyone waiting.")
    }
    let everyone = (action == "allow" || action == "add") && handles == ["all"]
    for handle in handles where !everyone {
        guard Boards.isValidHandle(handle) else { throw SyncError(message: "Not a handle name: \(handle).") }
    }
    let client = try registeredClient()
    let org = try ownOrg(client, named: named)
    let body: [String: Any] = ["action": action, "handles": everyone ? "all" : handles]
    let answer = try client.send("POST", "/v1/orgs/\(org.code)/members", body: try jsonBody(body))
    let changed = (answer["changed"] as? [String] ?? []).filter(Boards.isValidHandle)
    if changed.isEmpty {
        print(everyone && action == "allow" ? "Nobody is waiting to join \(org.name)." : "Nothing changed in \(org.name).")
    } else {
        print("\(done), \(org.name): \(changed.joined(separator: ", "))")
    }
    var skipped = 0
    for entry in answer["skipped"] as? [[String: Any]] ?? [] {
        guard let handle = entry["handle"] as? String, Boards.isValidHandle(handle) else { continue }
        skipped += 1
        warn("NOT changed: \(handle) \(BoardsCache.printable(entry["why"] as? String ?? "was refused", limit: 120)).")
    }
    if skipped > 0, changed.isEmpty { exit(1) }
}

/// Every board this person is on with its rankings, in one request. Nil from a server that has
/// no such request, when each ranking is asked for by itself, as it used to be.
func ranksTogether(_ client: Client, week: String) throws -> (boards: [BoardsCache.Board], hidden: Bool)? {
    let answer: [String: Any]
    do {
        answer = try client.send("GET", "/v1/ranks?week=\(week)")
    } catch let error as SyncError where error.status == 404 {
        return nil
    }
    let decoder = JSONDecoder()
    var boards: [BoardsCache.Board] = []
    for entry in answer["boards"] as? [[String: Any]] ?? [] {
        guard let code = entry["code"] as? String, Boards.isValidCode(code) else { continue }
        let views = try (entry["views"] as? [[String: Any]] ?? []).map { view -> BoardsCache.View in
            guard let decoded = try? decoder.decode(BoardsCache.View.self, from: JSONSerialization.data(withJSONObject: view)) else {
                throw SyncError(message: "The server's answer for board \(code) was not a ranking.")
            }
            return decoded
        }
        boards.append(BoardsCache.Board(code: code, name: entry["name"] as? String ?? code, views: views, org: entry["org"] as? Bool,
                                        role: entry["role"] as? String, waiting: entry["pending"] as? Int))
    }
    return (boards, answer["hidden"] as? Bool ?? false)
}

func ranks() throws {
    let client = try registeredClient()
    let week = Boards.week(of: Date())
    if let together = try ranksTogether(client, week: week) {
        try showRanks(BoardsCache(fetchedAt: Date(), handle: client.credentials.handle ?? "", hidden: together.hidden,
                                  week: week, boards: together.boards).sanitized(), week: week)
        return
    }
    let me = try client.send("GET", "/v1/me")
    let decoder = JSONDecoder()
    var boards: [BoardsCache.Board] = []
    for entry in me["boards"] as? [[String: Any]] ?? [] {
        guard let code = entry["code"] as? String, Boards.isValidCode(code) else { continue }
        var views: [BoardsCache.View] = []
        // An organisation that has not let this person in yet has no ranking to read.
        let asked = entry["role"] as? String == "pending"
        for period in asked ? [] : [week, "all"] {
            for mode in ["all"] + Boards.modes {
                for metric in Boards.metrics {
                    let answer = try client.send("GET", "/v1/boards/\(code)?week=\(period)&mode=\(mode)&metric=\(metric)")
                    let data = try JSONSerialization.data(withJSONObject: answer)
                    guard var view = try? decoder.decode(BoardsCache.View.self, from: data) else {
                        throw SyncError(message: "The server's answer for board \(code) was not a ranking.")
                    }
                    // Who is on the global board and not ranked yet is on its public page only. One extra
                    // unsigned read of the same week, for `flurry board` to list them.
                    if code == Boards.globalBoard, period == week, mode == "all", metric == "speed" {
                        let page = try? client.send("GET", "/v1/public/\(code)?week=\(period)&mode=\(mode)&metric=\(metric)", signed: false)
                        if let page, let list = page["waiting"], let waiting = try? JSONSerialization.data(withJSONObject: list),
                           let decoded = try? decoder.decode([BoardsCache.Waiting].self, from: waiting) {
                            view.waiting = decoded
                        } else {
                            warn("The list of people not ranked yet could not be read; `flurry board` leaves it out.")
                        }
                    }
                    views.append(view)
                }
            }
            // The voice ranking has no modes: one view a period.
            let answer = try client.send("GET", "/v1/boards/\(code)?week=\(period)&mode=all&metric=\(Boards.voiceMetric)")
            if let view = try? decoder.decode(BoardsCache.View.self, from: JSONSerialization.data(withJSONObject: answer)) {
                views.append(view)
            } else {
                warn("The voice ranking of \(code) could not be read; `flurry board voice` leaves it out.")
            }
        }
        boards.append(BoardsCache.Board(code: code, name: entry["name"] as? String ?? code, views: views, org: entry["org"] as? Bool, role: entry["role"] as? String, waiting: entry["pending"] as? Int))
    }
    try showRanks(BoardsCache(
        fetchedAt: Date(), handle: client.credentials.handle ?? "", hidden: me["hidden"] as? Bool ?? false,
        week: week, boards: boards
    ).sanitized(), week: week)
}

/// Saves the rankings for the app and prints them.
func showRanks(_ cache: BoardsCache, week: String) throws {
    try files.save(cache)

    guard !cache.boards.isEmpty else {
        print("You are not on a board. Run `flurry board join global` or `flurry board create <name>`.")
        return
    }
    print("\(Boards.notice) Week \(week), all modes.\(cache.hidden ? " Your rank is hidden from others." : "")")
    for board in cache.boards {
        print("\n\(board.name) (\(board.code))")
        if board.role == "pending" { print("  Waiting for an admin to let you in.") }
        if board.role == "admin", let waiting = board.waiting, waiting > 0 {
            print("  \(waiting) waiting to join: `flurry board org allow --all` lets them in.")
        }
        for metric in Boards.metrics {
            guard let view = board.view(week: week, mode: "all", metric: metric) else { continue }
            print("  By \(metric)")
            for row in view.rows.prefix(10) {
                let mark = row.handle == cache.handle ? "  <- you" : ""
                let rank = String(row.rank).padding(toLength: 3, withPad: " ", startingAt: 0)
                let handle = row.handle.padding(toLength: 24, withPad: " ", startingAt: 0)
                print("    \(rank) \(handle) \(formatted(row.value, metric: metric))\(mark)")
            }
            if view.rows.isEmpty { print("    Nobody is ranked yet: it takes \(Boards.minimumActiveText) in the week.") }
            if !view.you.ranked {
                print("    You: \(formatted(view.you.value, metric: metric)), not ranked: \(view.you.reason ?? "no reason given")")
            }
        }
    }
}

func hide(_ text: String) throws {
    guard text == "on" || text == "off" else { throw SyncError(message: "Use `hide on` or `hide off`.") }
    let hidden = text == "on"
    try registeredClient().send("PUT", "/v1/me", body: try jsonBody(["hidden": hidden]))
    print(hidden
        ? "Your rank is hidden on every board. You are still a member and still see your own figure."
        : "Your rank is shown again.")
}

func picture(_ text: String) throws {
    guard text == "on" || text == "off" else { throw SyncError(message: "Use `picture on` or `picture off`.") }
    let shown = text == "on"
    try registeredClient().send("PUT", "/v1/me", body: try jsonBody(["picture": shown]))
    print(shown
        ? "Your GitHub or Google profile picture is shown beside your handle name on the board."
        : "Your profile picture is off the board. Your rank stays.")
}

func deleteMe() throws {
    let saved = try credentials()
    if saved.isRegistered {
        try Client(credentials: saved).send("DELETE", "/v1/me")
        print("The server deleted your handle name, your board memberships and every day you sent.")
    }
    try files.removeAll()
    print("Removed boards.json and the saved rankings from this Mac.")
}

// MARK: - Entry

var arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.isEmpty ? "help" : arguments.removeFirst()

func oneArgument(_ what: String) throws -> String {
    guard arguments.count == 1, !arguments[0].isEmpty else {
        throw SyncError(message: "`\(command)` needs \(what).")
    }
    return arguments[0]
}

do {
    switch command {
    case "server": try setServer(try oneArgument("a server address"))
    case "register": try register(try oneArgument("a handle name"))
    case "signin-start": try signInStart(try oneArgument("github or google"))
    case "signin-wait": exit(try signInWait())
    case "signin":
        try signInStart(try oneArgument("github or google"))
        exit(try signInWait())
    case "handle": try chooseHandle(try oneArgument("a handle name"))
    case "create":
        guard !arguments.isEmpty else { throw SyncError(message: "`create` needs a board name.") }
        try create(arguments.joined(separator: " "))
    case "join": try join(try oneArgument("a board code"))
    case "leave": try leave(try oneArgument("a board code"))
    case "preview": try preview()
    case "push": exit(try push())
    case "ranks": try ranks()
    case "today": try today()
    case "orgs": try orgs()
    case "org-members":
        let named = try takeOrg(&arguments)
        guard arguments.isEmpty else { throw SyncError(message: "`org-members` takes only `--org <name or code>`.") }
        try orgMembers(org: named)
    case "org-change":
        let named = try takeOrg(&arguments)
        guard let action = arguments.first else { throw SyncError(message: "`org-change` needs allow, remove, admin or unadmin.") }
        try orgChange(action, Array(arguments.dropFirst()), org: named)
    case "org-create":
        guard !arguments.isEmpty else { throw SyncError(message: "`org-create` needs a name.") }
        try createOrg(arguments.joined(separator: " "))
    case "hide": try hide(try oneArgument("on or off"))
    case "picture": try picture(try oneArgument("on or off"))
    case "delete-me": try deleteMe()
    case "update":
        switch try oneArgument("check or fetch") {
        case "check": try UpdateFetch.check()
        case "fetch": try UpdateFetch.fetch()
        default: throw SyncError(message: "Use `update check` or `update fetch`.")
        }
    case "help", "--help", "-h": print(usage)
    default:
        warn("Unknown command \"\(command)\".\n")
        warn(usage)
        exit(2)
    }
} catch let error as SyncError {
    warn("flurry-sync: \(error.message)")
    exit(1)
} catch {
    warn("flurry-sync: \(error)")
    exit(1)
}
