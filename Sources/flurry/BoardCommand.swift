import Foundation
import FlurryCLI
import FlurryCore
import FlurryStore

/// `flurry board …`: leaderboards. This tool opens no connection itself; it starts
/// `flurry-sync`, found beside it, and lets that program's output through.
func boardCommand() throws -> Int32 {
    let subcommand = arguments.isEmpty ? "ranks" : arguments.removeFirst()
    if subcommand == "notify" { return try boardNotifyCommand() }
    if subcommand == "nudge" { return try boardNudgeCommand() }
    if subcommand == "org" { return boardOrgCommand() }
    // The voice board: who dictated most this week, on every board you are on.
    if subcommand == "voice", !json { return try boardRanksStyled(metric: Boards.voiceMetric) }
    let known = ["notify", "nudge", "org", "voice", "ranks", "signin", "handle", "server", "register", "create", "join", "leave", "preview", "push", "hide", "picture", "delete-me"]
    guard known.contains(subcommand) else {
        throw CLIError(message: "Unknown board command \"\(subcommand)\". Use one of: \(known.joined(separator: ", ")).", code: 2)
    }
    guard SyncTool.url != nil else {
        throw CLIError(message: "\(SyncTool.name) is missing: it should sit beside the flurry command. Leaderboards cannot work without it.")
    }
    if subcommand == "delete-me",
       !confirm("This deletes your handle name, your board memberships and every day you sent from the server, and removes boards.json from this Mac.") {
        print(Term.dim("Nothing was deleted."))
        return 0
    }
    if subcommand == "signin" {
        return signIn(provider: arguments.first)
    }
    if Term.styled, !json {
        if subcommand == "ranks" { return try boardRanksStyled() }
        // The rest say what they did in a line or two: held back, then printed in the margin, or as the failure they are.
        if subcommand != "preview" {
            let result = SyncTool.run([subcommand] + arguments, databaseURL: Store.defaultURL, capture: true)
            guard result.status == 0 else { throw CLIError(message: syncMessages(result.output).joined(separator: "\n"), code: result.status) }
            print("")
            for line in syncMessages(result.output) { print("  " + line) }
            print("")
            return 0
        }
    }
    return SyncTool.run([subcommand] + arguments, databaseURL: Store.defaultURL, capture: false).status
}

/// `flurry board notify [on|off]`: the daily notification that says where you stand on the board.
private func boardNotifyCommand() throws -> Int32 {
    let store = try openStore(mustExist: false)
    try applyOnOff(usage: "Usage: flurry board notify [on|off]", { $0.boardNotification = $1 }, store: store)
    let settings = try store.loadSettings()
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let on = settings.boardNotification
    let signedIn = (try? BoardsFiles().loadCredentials())?.isRegistered == true
    let status = alive ? state?.breakReminderStatus : nil
    if json {
        try emit([
            "board_notification": on, "signed_in": signedIn, "status": status ?? NSNull(),
            "last_notified_day": try store.boardNoticeDay() ?? NSNull(), "agent_running": alive,
        ] as [String: Any])
        return 0
    }
    var line = on ? "on" : "off"
    if on, !signedIn { line += ", but you are NOT signed in to the board: flurry board signin" }
    else if on, let status, status != "on" { line += ", but notifications are NOT arriving: \(status)" }
    if Term.styled {
        print(Term.title("Board notification"))
        print("")
        Term.printLines(Term.wrappedRow("Setting", line, width: 10))
        if on {
            print("")
            printNote("Once a day, the first time Flurry is running on or after 09:00: your place on the global board this week. macOS asks once whether Flurry may notify you.")
            if let day = try store.boardNoticeDay() { print(Term.dim("  Last posted on \(day).")) }
        }
        print(Term.hint("`flurry board notify on` or `flurry board notify off` changes it."))
    } else {
        print("Board notification: \(line)")
        if on { print("Once a day, the first time Flurry is running on or after 09:00: your place on the global board this week.") }
        if on, let day = try store.boardNoticeDay() { print("Last posted on \(day).") }
    }
    return 0
}

// MARK: - Organisations

/// An organisation as the server lists it. Its name was typed by someone else, so it is cleaned
/// before it is kept, and its code is checked.
struct OrgEntry: Equatable {
    var code: String
    var name: String
    var members: Int
}

/// The organisations anyone signed in can join and this person's own. Nil with the reason printed
/// when the list could not be fetched.
private func loadOrgs() -> OrgListing? {
    let result = SyncTool.run(["orgs"], databaseURL: Store.defaultURL, capture: true)
    guard result.status == 0, let listing = OrgListing.parse(result.output) else {
        warnLoud("The list of organisations could NOT be fetched.")
        for message in syncMessages(result.output) where !message.hasPrefix("{") { warnLoud(message) }
        return nil
    }
    return listing
}

private func people(_ count: Int) -> String { "\(count) \(count == 1 ? "person" : "people")" }

/// Runs one `flurry-sync` command about organisations and says what happened. True when it worked.
private func runOrg(_ command: [String]) -> Bool {
    let result = SyncTool.run(command, databaseURL: Store.defaultURL, capture: true)
    let lines = syncMessages(result.output)
    if result.status == 0 {
        for line in lines { print("  " + Term.ok(line).trimmingCharacters(in: .whitespaces)) }
        return true
    }
    for line in lines { warnLoud(line) }
    return false
}

/// Asks for a name until one is accepted. False when the person gave none.
private func createOrganisation() -> Bool {
    while true {
        print("  " + Term.bold("Organisation name") + Term.dim(" (public; 2 to 32 letters, digits or spaces; Return to skip)") + ": ", terminator: "")
        guard let typed = readLine() else { return false }
        let name = typed.split(separator: " ").joined(separator: " ")
        guard !name.isEmpty else { return false }
        if runOrg(["org-create", name]) { return true }
    }
}

/// The question setup asks after signing in, and `flurry board org` asks again: which organisation
/// to rank in beside the global board. Skipping is allowed; nothing changes then. A person can be in
/// up to five: theirs are shown first, and outside setup the question offers one more. In setup,
/// someone already in an organisation is told which and not asked.
func chooseOrganisation(inSetup: Bool) {
    guard isatty(0) != 0, let loaded = loadOrgs() else { return }
    for (index, own) in loaded.yours.enumerated() {
        var detail = loaded.orgs.first { $0.code == own.code }.map { Term.dim(people($0.members)) } ?? ""
        if own.role == "pending" { detail = Term.caution("waiting for an admin to let you in") }
        if own.role == "admin" {
            detail += Term.dim(" · you are an admin")
            if own.waiting > 0 {
                let which = loaded.yours.filter { $0.role == "admin" }.count > 1 ? " --org \(own.code)" : ""
                detail += "  " + Term.ember("\(own.waiting) waiting to join") + Term.dim(": flurry board org allow --all\(which)")
            }
        }
        print(Term.row(index == 0 ? (loaded.yours.count == 1 ? "Organisation" : "Organisations") : "", "\(own.name)  \(detail)", width: 14))
    }
    if !loaded.yours.isEmpty {
        if inSetup {
            print("")
            return
        }
        if loaded.isFull {
            print("  " + Term.dim("That is \(OrgListing.ownLimit), the most one person can be in. `flurry board org leave <name>` makes room."))
            print("")
            return
        }
        print("")
    }
    let skip = "flurry board org"
    let none = loaded.yours.isEmpty
    let unchosen = "  " + Term.dim(none ? "No organisation chosen. `\(skip)` asks again." : "Nothing changed. `\(skip)` asks again.")
    if loaded.orgs.isEmpty {
        print("  " + Term.bold("No organisation exists yet.") + " Start yours: your team ranks among itself, beside the global board.")
        if !createOrganisation() { print(unchosen) }
        print("")
        return
    }
    let listed = Array(loaded.choices.prefix(OrgListing.choiceLimit))
    let options = listed.map { "\($0.name) · \(people($0.members))" } + ["Create a new organisation", "Skip for now"]
    print("  " + (none
        ? Term.bold("Which organisation do you type for?") + Term.dim("  You rank in it and on the global board.")
        : Term.bold("Join another?") + Term.dim("  You can be in up to \(OrgListing.ownLimit) and rank in each.")))
    var choice: Int?
    if Term.styled {
        choice = pickOption(options)
    } else {
        for (index, option) in options.enumerated() { print("  \(index + 1)) \(option)") }
        print(Term.step("Number: "), terminator: "")
        if let typed = readLine(), let number = Int(typed.trimmingCharacters(in: .whitespaces)), options.indices.contains(number - 1) { choice = number - 1 }
    }
    var chosen = false
    if let choice, choice < listed.count {
        chosen = runOrg(["join", listed[choice].code])
    } else if choice == listed.count {
        chosen = createOrganisation()
    }
    if !chosen { print(unchosen) }
    if loaded.hasMore {
        print("  " + Term.dim("More exist: `flurry board org list` shows them all with their codes."))
    }
    print("")
}

/// `--org <name or code>` taken out of the words, wherever it stands; nil when it is not there.
/// Throws nothing: a `--org` with nothing after it is left in, and the caller's check refuses it.
private func takeOrg(_ words: inout [String]) -> [String] {
    guard let at = words.firstIndex(of: "--org"), at + 1 < words.count else { return [] }
    let chosen = ["--org", words[at + 1]]
    words.removeSubrange(at...(at + 1))
    return chosen
}

/// `flurry board org [list|join <code>|create <name>|leave [<name or code>]]`: with no argument, the question again.
private func boardOrgCommand() -> Int32 {
    let usage = "Usage: flurry board org [list | join <code> | create <name> | leave [<name or code>]]\n"
        + "Admins:  flurry board org members | allow <handle name>... | allow --all | remove <handle name>... | admin <handle name>... | unadmin <handle name>...\n"
        + "         You can be in up to \(OrgListing.ownLimit). An admin of more than one adds --org <name or code>."
    guard (try? BoardsFiles().loadCredentials())?.isRegistered == true else {
        warnLoud("You are NOT signed in to the board: flurry board signin")
        return 1
    }
    let action = arguments.first
    if action == "list" || (action == nil && (json || isatty(0) == 0)) {
        guard let loaded = loadOrgs() else { return 1 }
        if json {
            let rows = loaded.orgs.map { ["code": $0.code, "name": $0.name, "members": $0.members, "yours": loaded.isYours($0.code)] as [String: Any] }
            do { try emit(["orgs": rows] as [String: Any]) } catch { return 1 }
            return 0
        }
        if loaded.orgs.isEmpty { print("No organisation exists yet. `flurry board org create <name>` starts one.") }
        for org in loaded.orgs {
            let own = loaded.yours.first { $0.code == org.code }
            let mark = own.map { $0.role == "pending" ? "  <- asked to join" : ($0.role == "admin" ? "  <- yours, admin" : "  <- yours") } ?? ""
            print("\(org.code)  \(org.name)  \(people(org.members))\(mark)")
        }
        return 0
    }
    switch action {
    case nil:
        print("")
        chooseOrganisation(inSetup: false)
        return 0
    case "join"?:
        guard arguments.count == 2, Boards.isValidCode(arguments[1].lowercased()) else {
            warnLoud(usage + "\nThe code is the first column of `flurry board org list`.")
            return 2
        }
        return runOrg(["join", arguments[1].lowercased()]) ? 0 : 1
    case "create"?:
        guard arguments.count >= 2 else {
            warnLoud(usage)
            return 2
        }
        return runOrg(["org-create"] + arguments.dropFirst()) ? 0 : 1
    case "members"?:
        var rest = Array(arguments.dropFirst())
        let which = takeOrg(&rest)
        guard rest.isEmpty else {
            warnLoud(usage)
            return 2
        }
        return orgMembersCommand(which)
    case "allow"?, "remove"?, "admin"?, "unadmin"?:
        var handles = Array(arguments.dropFirst())
        let which = takeOrg(&handles)
        if action == "allow", handles == ["--all"] { handles = ["all"] }
        guard !handles.isEmpty, !handles.contains(where: { $0.hasPrefix("-") }) else {
            warnLoud(usage)
            return 2
        }
        if action == "remove", !confirm("Remove \(handles.joined(separator: ", ")) from \(which.last ?? "your organisation")?") {
            print(Term.dim("Nobody was removed."))
            return 0
        }
        return runOrg(["org-change", action ?? ""] + which + handles) ? 0 : 1
    case "leave"?:
        guard let loaded = loadOrgs() else { return 1 }
        guard !loaded.yours.isEmpty else {
            print("You are in no organisation.")
            return 0
        }
        let named = arguments.dropFirst().joined(separator: " ").lowercased()
        let yours = loaded.yours.map { "\($0.name) (\($0.code))" }.joined(separator: ", ")
        if named.isEmpty {
            guard loaded.yours.count == 1 else {
                warnLoud("You are in \(loaded.yours.count) organisations. Say which to leave: flurry board org leave <name or code>\nYours: \(yours)")
                return 2
            }
            return runOrg(["leave", loaded.yours[0].code]) ? 0 : 1
        }
        guard let own = loaded.yours.first(where: { $0.code == named || $0.name.lowercased() == named }) else {
            warnLoud("You are in no organisation called \(BoardsCache.printable(named, limit: 40)). Yours: \(yours)")
            return 1
        }
        return runOrg(["leave", own.code]) ? 0 : 1
    default:
        warnLoud(usage)
        return 2
    }
}

/// `flurry board org members`: for an admin, who is waiting, who the admins are, and everyone else.
private func orgMembersCommand(_ which: [String]) -> Int32 {
    let result = SyncTool.run(["org-members"] + which, databaseURL: Store.defaultURL, capture: true)
    let line = result.output.split(separator: "\n").last { $0.hasPrefix("{") }
    guard result.status == 0, let line, let answer = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
        for message in syncMessages(result.output) where !message.hasPrefix("{") { warnLoud(message) }
        return 1
    }
    let name = BoardsCache.printable(answer["name"] as? String ?? "", limit: 40)
    let members: [(handle: String, role: String)] = (answer["members"] as? [[String: Any]] ?? []).compactMap { entry in
        guard let handle = entry["handle"] as? String, Boards.isValidHandle(handle),
              let role = entry["role"] as? String, ["pending", "admin", "member"].contains(role) else { return nil }
        return (handle, role)
    }
    if json {
        do { try emit(["name": name, "members": members.map { ["handle": $0.handle, "role": $0.role] }] as [String: Any]) } catch { return 1 }
        return 0
    }
    let waiting = members.filter { $0.role == "pending" }
    if Term.styled {
        print(Term.title(name, people(members.count - waiting.count)))
        print("")
        for (role, label) in [("pending", "Waiting"), ("admin", "Admins"), ("member", "Members")] {
            let names = members.filter { $0.role == role }.map(\.handle)
            guard !names.isEmpty else { continue }
            Term.printLines(Term.wrappedRow(label, role == "pending" ? Term.ember(names.joined(separator: ", ")) : names.joined(separator: ", "), width: 10))
        }
        print(Term.hint(waiting.isEmpty ? "`flurry board org admin <handle name>` makes someone an admin."
                                        : "`flurry board org allow --all` lets in everyone waiting; `allow <handle name>` just one."))
    } else {
        print("\(name): \(people(members.count - waiting.count))")
        for member in members { print("\(member.role)  \(member.handle)") }
    }
    return 0
}

/// `flurry board nudge [on|off]`: the notification after an hour without typing.
private func boardNudgeCommand() throws -> Int32 {
    let store = try openStore(mustExist: false)
    try applyOnOff(usage: "Usage: flurry board nudge [on|off]", { $0.awayNudge = $1 }, store: store)
    let settings = try store.loadSettings()
    let state = try store.loadAgentState()
    let alive = agentIsAlive(state)
    let on = settings.awayNudge
    let signedIn = (try? BoardsFiles().loadCredentials())?.isRegistered == true
    let status = alive ? state?.breakReminderStatus : nil
    if json {
        try emit(["away_nudge": on, "signed_in": signedIn, "status": status ?? NSNull(), "agent_running": alive] as [String: Any])
        return 0
    }
    var line = on ? "on" : "off"
    if on, !signedIn { line += ", but you are NOT signed in to the board: flurry board signin" }
    else if on, let status, status != "on" { line += ", but notifications are NOT arriving: \(status)" }
    let what = "After an hour with no typing, between 09:00 and 21:00: one notification to call you back to the board. Clicking it opens the board."
    if Term.styled {
        print(Term.title("Away nudge"))
        print("")
        Term.printLines(Term.wrappedRow("Setting", line, width: 10))
        if on {
            print("")
            printNote(what)
        }
        print(Term.hint("`flurry board nudge on` or `flurry board nudge off` changes it."))
    } else {
        print("Away nudge: \(line)")
        if on { print(what) }
    }
    return 0
}

/// `flurry board` on a terminal: `flurry-sync ranks` fetches and saves the rankings, and they are
/// drawn from what it saved.
private func boardRanksStyled(metric: String = "speed") throws -> Int32 {
    let files = BoardsFiles()
    guard let credentials = try? files.loadCredentials(), credentials.isRegistered else {
        throw CLIError(message: "Not signed in yet.", fix: "flurry board signin")
    }
    let result = SyncTool.run(["ranks"], databaseURL: Store.defaultURL, capture: true)
    guard result.status == 0 else {
        throw CLIError(message: syncMessages(result.output).joined(separator: "\n"), code: result.status)
    }
    guard let cache = files.loadCache() else {
        throw CLIError(message: "The rankings were fetched but could not be read back from boards.json.")
    }
    let onGlobal = cache.boards.contains { $0.code == Boards.globalBoard }
    Term.printLines(BoardScreen.lines(Term.screenStyle, cache: cache, metric: metric, serverLink: onGlobal ? Term.style.link("/board?you=" + (credentials.handle ?? ""), base: Boards.site(for: credentials.server)) : nil))
    if metric == "speed" { print(Term.hint("`flurry board voice` ranks dictation: time saved this week.")) }
    return 0
}

/// The provider the last `signIn` on a terminal used, as its name: shown beside the handle when setup is done.
var lastProviderTitle: String?

/// What `signIn` returns when a person who was required to sign in chose to stop instead.
let signInQuit: Int32 = 130

/// A short list to choose from with the arrow keys, on a terminal. Returns the index chosen, or nil
/// when the person quit (q, Ctrl-D or the end of input). The terminal is put back on every way out,
/// Ctrl-C included.
func pickOption(_ options: [String]) -> Int? {
    guard TerminalControl.enterRaw() else { return nil }
    TerminalControl.hideCursor()
    defer { TerminalControl.restore() }
    let style = Term.screenStyle
    var selected = 0
    var drawn = 0
    func draw() {
        let lines = PickerScreen.lines(style, options: options, selected: selected)
        var out = drawn > 0 ? "\u{1B}[\(drawn)A" : ""
        for line in lines { out += "\r\u{1B}[2K" + line + "\n" }
        drawn = lines.count
        FileHandle.standardOutput.write(Data(out.utf8))
    }
    draw()
    var result: Int?
    reading: while true {
        var buffer = [UInt8](repeating: 0, count: 8)
        let count = read(0, &buffer, buffer.count)
        guard count > 0 else { break }
        let key = PickerKey.parse(Array(buffer.prefix(count)), options: options)
        switch key {
        case .up, .down:
            selected = PickerScreen.move(selected, by: key, count: options.count)
            draw()
        case .enter:
            result = selected
            break reading
        case .choose(let index):
            result = index
            break reading
        case .quit, .interrupt:
            break reading
        case .other:
            break
        }
    }
    // The list gives way to one line saying what was picked.
    FileHandle.standardOutput.write(Data("\u{1B}[\(drawn)A\u{1B}[J".utf8))
    return result
}

/// The words of a failed `flurry-sync` run, without its name in front, one per line.
private func syncMessages(_ output: String) -> [String] {
    output.split(separator: "\n").map { line in
        let text = String(line)
        return text.hasPrefix("flurry-sync: ") ? String(text.dropFirst("flurry-sync: ".count)) : text
    }.filter { !$0.isEmpty }
}

/// Sign-in on a terminal, in the compact style: the code to compare in the browser, one line while
/// waiting, and the handle question. `flurry-sync` runs with its output held back, because what it
/// prints after the sign-in (the days it sent, the rankings it fetched) is not what a person is waiting for.
private func signInCompact(provider: String, required: Bool) -> Int32 {
    let title = BoardsSignIn.title(provider)
    let started = SyncTool.run(["signin-start", provider], databaseURL: Store.defaultURL, capture: true)
    guard started.status == 0 else {
        for line in syncMessages(started.output) { warnLoud(line) }
        return started.status
    }
    // The browser shows a code; the person compares it with this one before continuing there.
    var code: String?
    var extra: [String] = []
    for line in syncMessages(started.output) {
        if let range = line.range(of: "show the code "), let end = line[range.upperBound...].firstIndex(of: ";") {
            code = String(line[range.upperBound..<end])
        } else if !line.hasPrefix("Signing in with") {
            extra.append(line)
        }
    }
    if let code {
        print(Term.row("Code", "\(Term.bold(Term.ember(code)))  \(Term.dim("Continue in the browser only if it shows this."))", width: 7))
    } else {
        for line in syncMessages(started.output) { print("  " + line) }
    }
    for line in extra { print("  " + line) }
    print("  " + Term.dim("Waiting for \(title) in the browser …"))
    let waited = SyncTool.run(["signin-wait"], databaseURL: Store.defaultURL, capture: true)
    if waited.status == 0 { return 0 }
    guard waited.status == 3 else {
        for line in syncMessages(waited.output) { warnLoud(line) }
        return waited.status
    }
    // Signed in for the first time: the account has no handle yet.
    guard isatty(0) != 0 else { return 0 }
    while BoardsFiles().loadSignIn()?.needsHandle == true {
        print("  " + Term.bold(required ? "Handle name" : "Handle name, or Return to stop") + Term.dim(" (public; 3 to 24 letters, digits, _ or -)") + ": ", terminator: "")
        guard let typed = readLine() else { return 1 }
        let handle = typed.trimmingCharacters(in: .whitespaces)
        if required, handle.isEmpty { continue }
        guard !handle.isEmpty else {
            print(Term.caution("  No handle name taken. `flurry board handle <name>` finishes within 10 minutes of signing in."))
            return 0
        }
        let chosen = SyncTool.run(["handle", handle], databaseURL: Store.defaultURL, capture: true)
        if chosen.status == 0 { return 0 }
        for line in syncMessages(chosen.output) { warnLoud(line) }
    }
    warnLoud("The sign-in ran out of time. Start again with `flurry board signin`.")
    return 1
}

/// Signs in through the browser and, for a new account, asks for the public handle. Returns the
/// exit status. With no provider named it asks, when there is a terminal to ask on. `required`
/// (setup) takes away the ways to walk off: the questions repeat until they are answered.
func signIn(provider named: String?, required: Bool = false) -> Int32 {
    var provider = named
    // On a terminal with colour the choice is made with the arrow keys; elsewhere it is a typed answer.
    if provider == nil, Term.styled, isatty(0) != 0 {
        if !required { print("\n  " + Term.bold("Sign in to join the board")) }
        guard let choice = pickOption(["GitHub", "Google"]) else {
            if required { return signInQuit }
            print(Term.dim("  Nothing was sent."))
            return 0
        }
        provider = BoardsSignIn.providers[choice]
    }
    while required, provider == nil, isatty(0) != 0 {
        print(Term.step("Sign in with  1) GitHub   2) Google   (quit stops setup): "), terminator: "")
        // End of input (Ctrl-D) counts as quit.
        guard let answer = readLine() else { return signInQuit }
        switch PickerKey.parseAnswer(answer, options: ["GitHub", "Google"]) {
        case .choose(let index): provider = BoardsSignIn.providers[index]
        case .quit: return signInQuit
        default: print(Term.caution("Type 1 for GitHub or 2 for Google."))
        }
    }
    if provider == nil {
        guard isatty(0) != 0 else {
            warnLoud("Say which: flurry board signin github, or flurry board signin google.")
            return 2
        }
        print(Term.step("Sign in with  1) GitHub   2) Google : "), terminator: "")
        switch readLine().map({ PickerKey.parseAnswer($0, options: ["GitHub", "Google"]) }) {
        case .choose(let index)?: provider = BoardsSignIn.providers[index]
        default:
            print(Term.dim("Nothing was sent."))
            return 0
        }
    }
    lastProviderTitle = provider.map(BoardsSignIn.title)
    if Term.styled, let provider { return signInCompact(provider: provider, required: required) }
    let status = SyncTool.run(["signin", provider ?? ""], databaseURL: Store.defaultURL, capture: false).status
    guard status == 3 else { return status }
    // Signed in for the first time: the account has no handle yet.
    guard isatty(0) != 0 else { return 0 }
    while BoardsFiles().loadSignIn()?.needsHandle == true {
        print(Term.step(required ? "Handle name (public; 3 to 24 letters, digits, _ or -): "
                                 : "Handle name (public; 3 to 24 letters, digits, _ or -), or Return to stop: "), terminator: "")
        guard let typed = readLine() else { return 1 }
        let handle = typed.trimmingCharacters(in: .whitespaces)
        if required, handle.isEmpty { continue }
        guard !handle.isEmpty else {
            print(Term.caution("No handle name taken. `flurry board handle <name>` finishes within 10 minutes of signing in."))
            return 0
        }
        if SyncTool.run(["handle", handle], databaseURL: Store.defaultURL, capture: false).status == 0 { return 0 }
    }
    warnLoud("The sign-in ran out of time. Start again with `flurry board signin`.")
    return 1
}
