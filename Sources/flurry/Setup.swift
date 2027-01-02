import AppKit
import FlurryCLI
import FlurryCore
import FlurryStore
import FlurrySystem

// `flurry setup`: the questions first, then one checklist that fills in. A terminal with colour gets
// the checklist, drawn once and updated in place; anything else gets the plain lines it always got
// (`setupPlain`), so what scripts read does not move.

/// The checklist on screen. Drawn once; each change moves the cursor back up and draws it again.
private final class SetupChecklist {
    var steps: [ChecklistStep]
    /// Up to two lines under the list, about the step that is waiting for the person.
    var hint: [String] = []
    private var drawnLines = 0
    private var frame = 0
    private let style = Term.screenStyle

    init(_ labels: [String]) { steps = labels.map { ChecklistStep($0) } }

    private var block: [String] {
        var lines = Checklist.lines(steps, style: style, frame: frame)
        lines.append("")
        for index in 0..<2 { lines.append(index < hint.count ? Style.margin + style.dim(hint[index]) : "") }
        return lines
    }

    func draw() {
        let lines = block
        var out = drawnLines > 0 ? "\u{1B}[\(drawnLines)A" : ""
        for line in lines { out += "\r\u{1B}[2K" + line + "\n" }
        drawnLines = lines.count
        FileHandle.standardOutput.write(Data(out.utf8))
    }

    func start() {
        TerminalControl.hideCursor()
        draw()
    }

    func tick() {
        frame += 1
        draw()
    }

    func set(_ index: Int, _ state: ChecklistStep.State, _ detail: String = "") {
        steps[index].state = state
        steps[index].detail = detail
        draw()
    }

    /// Leaves the list as it stands, drops the hint lines under it and shows the cursor again.
    func finish() {
        hint = []
        var out = drawnLines > 0 ? "\u{1B}[\(drawnLines)A" : ""
        for line in Checklist.lines(steps, style: style, frame: frame) { out += "\r\u{1B}[2K" + line + "\n" }
        out += "\u{1B}[J"
        FileHandle.standardOutput.write(Data(out.utf8))
        drawnLines = 0
        TerminalControl.restore()
    }
}

/// `~/.local/bin/flurry` for a path under the home folder.
private func tilde(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

/// Cursor, VS Code and Windsurf, as a sentence.
private func names(_ list: [String]) -> String {
    list.count > 1 ? list.dropLast().joined(separator: ", ") + " and " + list.last! : list.first ?? ""
}

/// y or n, asked again until it is one of them. The end of input is no.
func confirmYesNo(_ question: String) -> Bool {
    if assumeYes { return true }
    while true {
        print("  " + Term.bold(question) + " " + Term.dim("(y/n)") + " ", terminator: "")
        guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        if answer == "y" || answer == "yes" { return true }
        if answer == "n" || answer == "no" { return false }
    }
}

/// What the person is asked before anything is switched on, in plain words.
private let consentSentence = "Counts and timings only. Never what you type."

/// Forgets what macOS recorded about Input Monitoring for this app's bundle id, so the app can ask afresh.
///
/// macOS ties the permission to the app's code signature. After a copy signed differently replaces an older
/// one, System Settings still shows Flurry switched on, but that entry belongs to the old copy and macOS
/// refuses the new one; nothing the person does to that switch is certain to help. Only called when the
/// running app reports that it has no permission, so there is no working permission to lose.
private func resetInputMonitoringEntry(app: URL) -> Bool {
    guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
    tool.arguments = ["reset", "ListenEvent", id]
    tool.standardOutput = FileHandle.nullDevice
    tool.standardError = FileHandle.nullDevice
    do { try tool.run() } catch { return false }
    tool.waitUntilExit()
    return tool.terminationStatus == 0
}

/// Asks the agent to quit and waits up to five seconds for it to go. It saves its counts on the way out.
private func quitAgent(_ state: AgentState?) {
    guard let state, agentIsAlive(state) else { return }
    NSRunningApplication(processIdentifier: state.pid)?.terminate()
    for _ in 0..<20 where agentIsAlive(state) { Thread.sleep(forTimeInterval: 0.25) }
}

/// How often setup restarts the agent while it waits for Input Monitoring. macOS tells a running app
/// that it has the permission only after the app is quit and reopened (its own "Quit & Reopen" box says
/// so, and "Later" leaves the app blind), so a switch turned on in System Settings is seen by a fresh
/// agent and never by the one that was running.
private let permissionRecheck = 6

/// Starts the app without bringing it to the front. `tick` runs every quarter second until macOS answers.
/// `askPermission: false` is for a restart during setup: the first start already asked macOS, and asking
/// again on every restart could put the system's question up again.
private func launchAgent(_ app: URL, askPermission: Bool = true, tick: () -> Void = {}) -> Error? {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    if !askPermission {
        configuration.environment = ["FLURRY_NO_PERMISSION_REQUEST": "1"]
        configuration.createsNewApplicationInstance = false
    }
    let launched = DispatchSemaphore(value: 0)
    var launchError: Error?
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
        launchError = error
        launched.signal()
    }
    while launched.wait(timeout: .now() + 0.25) == .timedOut { tick() }
    return launchError
}

func setup() throws {
    let store = try openStore(mustExist: false)
    let state = try store.loadAgentState()
    guard let app = locateApp(state) else {
        throw CLIError(message: "Can't find Flurry.app. Build it with `make app`, or install it, then run setup again.")
    }
    if Term.styled {
        try setupStyled(store: store, app: app, state: state)
    } else {
        try setupPlain(store: store, app: app, state: state)
    }
}

// MARK: - On a terminal with colour

private func setupStyled(store: Store, app: URL, state initial: AgentState?) throws {
    var state = initial
    TerminalControl.installHandlers()
    let style = Term.screenStyle

    Term.printLines(Welcome.screen(style, block: nil))
    print("  " + consentSentence)
    print("  " + Term.dim("The rules in full  ") + Term.link("/privacy"))
    print("")
    guard confirmYesNo("Agree and continue?") else {
        throw CLIError(message: "Setup stopped. Nothing was changed.")
    }
    print("")

    // Signing in comes before anything is switched on: a setup that stops here has changed nothing.
    let signedIn = try requireSignIn()
    if signedIn.asked { print("") }
    // Then the organisation to rank in beside the global board. It can be skipped.
    chooseOrganisation(inSetup: true)
    chooseGoal(store: store)
    // Set up before on this Mac: an older copy may have left its permission entry behind.
    let setUpBefore = ((try? store.loadSettings()) ?? UserSettings()).consentedAt != nil
    try store.updateSettings { if $0.consentedAt == nil { $0.consentedAt = Date() } }
    Store.notifySettingsChanged()

    let editors = installedEditors()
    let canInstallExtension = !editors.isEmpty && bundledExtension(app) != nil
    var installExtension = false
    if canInstallExtension {
        installExtension = confirmYesNo("Install the editor extension in \(names(editors.map(\.name)))?")
        print("")
    }

    let list = SetupChecklist(["Signed in", "App running", "Input Monitoring", "Start at login", "flurry command", "Editor extension"])
    let signedInStep = 0, appStep = 1, permissionStep = 2, loginStep = 3, commandStep = 4, extensionStep = 5
    /// Lines for after the summary, one list per step that went wrong without stopping setup.
    var fixes: [[String]] = []
    list.start()

    let handle = (try? BoardsFiles().loadCredentials()).flatMap { $0?.isRegistered == true ? $0?.handle : nil }
    if let handle {
        list.set(signedInStep, .done, [handle, signedIn.provider].compactMap { $0 }.joined(separator: " · "))
    } else {
        list.set(signedInStep, .failed, "NOT signed in")
    }

    /// Stops setup: marks the step, skips what depended on it, and says what to do.
    func abort(_ step: Int, _ detail: String, why: String? = nil, fix: [String], help: Bool = true) -> Never {
        list.set(step, .failed, detail)
        for later in (step + 1)..<list.steps.count { list.set(later, .skipped, "skipped") }
        list.finish()
        print("")
        print("  " + Term.bold(Term.bad("Setup did not finish.")) + " Flurry is not measuring.")
        print("")
        if let why { print(Term.row("Why", why, width: 8)) }
        for (index, line) in fix.enumerated() { print(Term.row(index == 0 ? "Fix" : "", line, width: 8)) }
        if help { print(Term.row("Help", Term.link("/help/permission"), width: 8)) }
        print(Term.row("Report", "flurry feedback", width: 8))
        print("")
        exit(1)
    }

    /// `since` is where the clock beside the step counts from, when one wait is made of several.
    func waitFor(_ seconds: Int, step: Int, label: String = "waiting", since: Date? = nil, _ condition: (AgentState) -> Bool) throws -> Bool {
        let begun = Date()
        let started = since ?? begun
        var round = 0
        while Date().timeIntervalSince(begun) < Double(seconds) {
            // The database is read every half second, the spinner turns every quarter.
            if round % 2 == 0 {
                state = try store.loadAgentState()
                if let state, agentIsAlive(state), condition(state) { return true }
            }
            list.steps[step].detail = "\(label) · \(Checklist.elapsed(Int(Date().timeIntervalSince(started))))"
            list.tick()
            Thread.sleep(forTimeInterval: 0.25)
            round += 1
        }
        return false
    }

    // The app.
    list.set(appStep, .active, "starting")
    // The system answers when the app is up; the spinner keeps turning meanwhile.
    let launchError = launchAgent(app) {
        list.steps[appStep].detail = "starting"
        list.tick()
    }
    if let launchError {
        abort(appStep, "NOT started", why: launchError.localizedDescription,
              fix: ["open Flurry from Applications,", "then run flurry setup again"], help: false)
    }
    guard try waitFor(15, step: appStep, label: "starting", { _ in true }) else {
        abort(appStep, "NOT running after \(Checklist.elapsed(15))", fix: ["open Flurry from Applications,", "then run flurry setup again"], help: false)
    }
    list.set(appStep, .done)

    // The permission. An agent that has only just started may not have asked macOS yet, so it gets a
    // few seconds to report before System Settings is opened for nothing.
    list.set(permissionStep, .active, "checking")
    if state?.permissionGranted != true { _ = try waitFor(4, step: permissionStep, label: "checking", { $0.permissionGranted }) }
    if state?.permissionGranted == true {
        list.set(permissionStep, .done, "granted")
    } else {
        var cleared = false
        if setUpBefore, resetInputMonitoringEntry(app: app) {
            // The entry of an older copy is gone; a fresh agent asks macOS again and is listed anew.
            cleared = true
            let old = state?.pid
            quitAgent(state)
            if let error = launchAgent(app, tick: { list.tick() }) {
                abort(appStep, "NOT restarted", why: error.localizedDescription,
                      fix: ["open Flurry from Applications,", "then run flurry setup again"], help: false)
            }
            guard try waitFor(15, step: permissionStep, label: "asking again", { $0.pid != old }) else {
                abort(appStep, "NOT running after \(Checklist.elapsed(15))", fix: ["open Flurry from Applications,", "then run flurry setup again"], help: false)
            }
        }
        list.set(permissionStep, .active, "waiting · 0:00")
        list.hint = ["System Settings is open. Turn on Flurry in the list."]
            + (cleared ? ["The switch an older copy left on was cleared: macOS asks once more."] : [])
            + ["Can't find it?  " + Term.link("/help/permission")]
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        // The running agent cannot see the switch being turned on: look, restart it, look again.
        let waitingSince = Date()
        var granted = false
        while !granted, Date().timeIntervalSince(waitingSince) < 300 {
            granted = try waitFor(permissionRecheck, step: permissionStep, since: waitingSince, { $0.permissionGranted })
            if granted { break }
            let old = state?.pid
            quitAgent(state)
            if launchAgent(app, askPermission: false, tick: { list.tick() }) == nil {
                _ = try waitFor(10, step: permissionStep, since: waitingSince, { $0.pid != old })
            }
        }
        guard granted else {
            abort(permissionStep, "NOT granted after \(Checklist.elapsed(300))",
                  fix: ["turn on Flurry in Input Monitoring,", "then run flurry setup again"])
        }
        list.hint = []
        list.set(permissionStep, .done, "granted")
    }

    list.hint = []

    // Start at login.
    list.set(loginStep, .active, "waiting · 0:00")
    try store.updateSettings { $0.launchAtLogin = true }
    Store.notifySettingsChanged()
    if try waitFor(10, step: loginStep, { $0.loginItemStatus == "enabled" }) {
        list.set(loginStep, .done)
    } else {
        list.set(loginStep, .failed, "NOT confirmed (\(state?.loginItemStatus ?? "unknown"))")
        fixes.append(["flurry login on", "macOS reports: \(state?.loginItemStatus ?? "unknown")"])
    }

    // The command on the PATH.
    list.set(commandStep, .active)
    do {
        let link = try linkCommand(app: app)
        list.set(commandStep, .done, tilde(link.link))
        if !link.onPath { fixes.append(["add \(tilde((link.link as NSString).deletingLastPathComponent)) to your PATH", "it is not on it yet"]) }
    } catch let error as CLIError {
        list.set(commandStep, .failed, "NOT linked")
        fixes.append(["flurry link", error.message])
    }

    // The editor extension.
    if editors.isEmpty {
        list.set(extensionStep, .skipped, "no editor found")
    } else if bundledExtension(app) == nil {
        list.set(extensionStep, .failed, "NOT installed: this build has none")
    } else if installExtension {
        list.set(extensionStep, .active)
        let results = try installEditorExtension(app: app)
        let failed = results.filter { !$0.installed }
        if failed.isEmpty {
            list.set(extensionStep, .done, results.map(\.editor).joined(separator: ", "))
        } else {
            list.set(extensionStep, .failed, "NOT installed in \(failed.map(\.editor).joined(separator: ", "))")
            fixes.append(["flurry extension"] + failed.map { "\($0.editor): \($0.detail)" })
        }
    } else {
        list.set(extensionStep, .skipped, "skipped")
    }
    list.finish()

    // Flurry tells a signed-in person their place each morning; macOS has to be asked for that once.
    if handle != nil { askForNotifications(store: store) }

    // Counting dictated words: asked here, so nobody is left on estimates without being asked.
    offerWordCount(store: store)

    // Claude Duet is on this Mac: ask here, so nobody has to find the switch.
    offerDuetVoice(store: store)

    // The last step: a minute of typing, sent at once, so the person is on the board when setup ends.
    if handle != nil, state?.permissionGranted == true {
        firstRank(store: store)
    }

    setupSummary()
    if !fixes.isEmpty {
        print("")
        for entry in fixes {
            print(Term.row("Fix", Term.bold(entry[0]), width: 8))
            for extra in entry.dropFirst() { print(Term.row("", Term.dim(extra), width: 8)) }
        }
        print("")
    }
}

// MARK: - Everything else

/// The setup as it has always printed on a pipe or with NO_COLOR, but for the consent text.
private func setupPlain(store: Store, app: URL, state initial: AgentState?) throws {
    var state = initial
    print(consentSentence)
    print("The rules in full  \(Boards.siteAddress)/privacy")
    print("")
    guard confirm("Agree and continue?") else {
        throw CLIError(message: "Setup stopped. Nothing was changed.")
    }

    // Signing in comes before anything is switched on: a setup that stops here has changed nothing.
    _ = try requireSignIn()
    chooseOrganisation(inSetup: true)
    chooseGoal(store: store)

    // Set up before on this Mac: an older copy may have left its permission entry behind.
    let setUpBefore = ((try? store.loadSettings()) ?? UserSettings()).consentedAt != nil
    try store.updateSettings { if $0.consentedAt == nil { $0.consentedAt = Date() } }
    Store.notifySettingsChanged()

    print("\n" + Term.step("Starting \(app.path) …"))
    let launchError = launchAgent(app)
    if let launchError { throw CLIError(message: "Could not start Flurry: \(launchError.localizedDescription)") }

    func waitFor(_ seconds: Int, _ condition: (AgentState) -> Bool) throws -> Bool {
        for _ in 0..<seconds * 2 {
            state = try store.loadAgentState()
            if let state, agentIsAlive(state), condition(state) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    guard try waitFor(15, { _ in true }) else {
        throw CLIError(message: "Flurry was launched but its agent did not report in within 15 seconds.")
    }
    // An agent that has only just started may not have asked macOS yet: give it a few seconds to report.
    if state?.permissionGranted != true { _ = try waitFor(4, { $0.permissionGranted }) }
    if state?.permissionGranted != true {
        if setUpBefore, resetInputMonitoringEntry(app: app) {
            print(Term.step("Flurry was set up before on this Mac but has no permission now. Cleared the switch an older copy left in System Settings; macOS asks once more."))
            let old = state?.pid
            quitAgent(state)
            if let error = launchAgent(app) { throw CLIError(message: "Could not restart Flurry: \(error.localizedDescription)") }
            guard try waitFor(15, { $0.pid != old }) else {
                throw CLIError(message: "Flurry was restarted but its agent did not report in within 15 seconds.")
            }
        }
        print("\n" + PrivacyRules.inputMonitoringReason)
        print(Term.step("Opening System Settings → Privacy & Security → Input Monitoring. Turn on Flurry there."))
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        print(inputMonitoringSteps)
        print(Term.step("Waiting for the permission (up to 5 minutes; Ctrl-C to stop) …"))
        // The running agent cannot see the switch being turned on: look, restart it, look again.
        let waitingSince = Date()
        var granted = false
        while !granted, Date().timeIntervalSince(waitingSince) < 300 {
            granted = try waitFor(permissionRecheck, { $0.permissionGranted })
            if granted { break }
            let old = state?.pid
            quitAgent(state)
            if launchAgent(app, askPermission: false) == nil { _ = try waitFor(10, { $0.pid != old }) }
        }
        guard granted else {
            throw CLIError(message: "Input Monitoring was not granted. Flurry stays in its waiting state; run `flurry setup` again when ready.\n\(inputMonitoringSteps)\nIf you did turn it on, macOS may need Flurry to be quit and reopened.")
        }
    }
    print(Term.ok("Input Monitoring is granted."))

    try store.updateSettings { $0.launchAtLogin = true }
    Store.notifySettingsChanged()
    if try waitFor(10, { $0.loginItemStatus == "enabled" }) {
        print(Term.ok("Flurry will start at login."))
    } else {
        warnLoud("Start at login is NOT confirmed. Login item status: \(state?.loginItemStatus ?? "unknown").")
    }

    do {
        let link = try linkCommand(app: app)
        Term.say(Term.ok("The `flurry` command is linked at \(link.link).") + (link.onPath ? "" : Term.caution(" That folder is not on your PATH yet.")), hanging: 2)
    } catch let error as CLIError {
        warnLoud("The `flurry` command was NOT linked: \(error.message)")
    }

    let editors = installedEditors()
    if editors.isEmpty {
        print(Term.dim("No VS Code-based editor found, so the editor extension was not installed."))
    } else if bundledExtension(app) == nil {
        warnLoud("This build does not include the editor extension, so it was NOT installed.")
    } else if confirm("\nInstall the Flurry extension in \(editors.map(\.name).joined(separator: " and "))? It reports the language you type in and error counts, never code.") {
        for result in try installEditorExtension(app: app) {
            if result.installed {
                print(Term.ok("Installed the extension in \(result.editor). Reload its window for it to start."))
            } else {
                warnLoud("The extension did NOT install in \(result.editor): \(result.detail)")
            }
        }
    } else {
        print(Term.dim("Skipped the editor extension. `flurry extension` installs it later."))
    }

    setupSummary()
}

// MARK: - The first rank

/// Setup's last step for someone signed in: a minute of words typed for real, sent to the board, and
/// the board shown with where they start. Skipping it loses nothing: a rank comes from their own
/// typing as soon as there is a minute of it.
private func firstRank(store: Store) {
    print("")
    guard setupWarmUp(store: store) else {
        print("  " + Term.dim("Warm-up skipped. Your rank shows once you have \(Boards.minimumActiveText) of typing."))
        return
    }
    // The agent saves a burst when it ends, three seconds after the last key; then it can be sent.
    let wait = SetupChecklist(["Sending first minute"])
    wait.start()
    wait.set(0, .active, "saving")
    for _ in 0..<18 { wait.tick(); Thread.sleep(forTimeInterval: 0.25) }
    wait.steps[0].detail = "sending"
    wait.tick()
    let pushed = SyncTool.run(["push"], databaseURL: Store.defaultURL, capture: true)
    let fetched = pushed.status == 0 ? SyncTool.run(["ranks"], databaseURL: Store.defaultURL, capture: true) : pushed
    // Today's board is what a new person can place on; `ranks` above saved the week for the dashboard.
    let today = fetched.status == 0 ? SyncTool.run(["today"], databaseURL: Store.defaultURL, capture: true) : fetched
    /// One line of `flurry-sync today`: a board and its ranking for the day.
    struct TodayLine: Decodable {
        var code: String
        var name: String
        var org: Bool
        var view: BoardsCache.View
    }
    let lines = today.output.split(separator: "\n").filter { $0.hasPrefix("{") }
        .compactMap { try? JSONDecoder().decode(TodayLine.self, from: Data($0.utf8)) }
    guard today.status == 0, let first = lines.first(where: { $0.code == Boards.globalBoard }), let credentials = try? BoardsFiles().loadCredentials() else {
        wait.set(0, .failed, pushed.status != 0 ? "NOT sent" : "sent, but today's board could NOT be read")
        wait.finish()
        let failed = pushed.status != 0 ? pushed : (fetched.status != 0 ? fetched : today)
        let why = failed.output.split(separator: "\n").first { !$0.hasPrefix("{") }.map(String.init) ?? "no reason given"
        print(Term.row("Why", why, width: 8))
        print(Term.row("Fix", Term.bold("flurry board push") + Term.dim("  then  ") + Term.bold("flurry board"), width: 8))
        return
    }
    wait.set(0, .done, "sent")
    wait.finish()
    // The text came from a server: it goes through the cache's own cleaning before it is printed.
    let cache = BoardsCache(
        fetchedAt: Date(), handle: credentials.handle ?? "", hidden: first.view.you.hidden, week: "today",
        boards: lines.map { line in
            var view = line.view
            view.week = "today"
            return BoardsCache.Board(code: line.code, name: line.name, views: [view], org: line.org)
        }
    ).sanitized()
    Term.printLines(BoardScreen.lines(Term.screenStyle, cache: cache, period: "today", serverLink: Term.style.link("/board?period=day&you=" + (credentials.handle ?? ""), base: Boards.site(for: credentials.server))))
    let shown = cache.boards.first { $0.code == Boards.globalBoard }?.views.first
    if let you = shown?.you, you.ranked, let rank = you.rank, let value = you.value {
        let ranked = shown?.rows.count ?? 0
        var inside = ""
        if let org = cache.boards.first(where: { $0.org == true }), let view = org.views.first, view.you.ranked, let place = view.you.rank {
            inside = ", and #\(place)" + (view.rows.count > 1 ? " of \(view.rows.count)" : "") + " at \(org.name)"
        }
        print("  " + Term.bold(Term.ember("You start at #\(rank)" + (ranked > 1 ? " of \(ranked)" : ""))) + " on today's global board\(inside), at \(Format.wpm(value)) wpm.")
        print("  " + Term.dim("It moves with your real typing from here."))
    } else {
        print("  " + Term.caution("You are NOT ranked yet today: " + (shown?.you.reason ?? "the board did not say why") + "."))
        print("  " + Term.dim("The rank follows your own typing; `flurry board` shows it."))
    }
}

/// Setup's question about a daily goal. The easiest one is first, so Return takes it; any number of
/// minutes can be given instead, or none. Someone who already has a goal keeps it and is not asked.
/// With nobody at the terminal to ask, the easiest is set.
func chooseGoal(store: Store) {
    let existing = ((try? store.loadSettings()) ?? UserSettings()).dailyGoal
    func line(_ goal: DailyGoal) -> String {
        goal.kind == .activeMinutes ? "\(goal.target) minutes of typing a day" : "\(goal.target) words a day"
    }
    if let existing {
        print(Term.row("Daily goal", line(existing), width: 14))
        print("")
        return
    }
    let minutes = DailyGoal.setupMinutes
    func set(_ target: Int?) {
        do {
            try store.updateSettings { $0.dailyGoal = target.map { DailyGoal(kind: .activeMinutes, target: $0) } }
            Store.notifySettingsChanged()
        } catch {
            warnLoud("The daily goal could NOT be saved: \(error). Set it later with `flurry goal minutes \(target ?? minutes[0])`.")
            return
        }
        if let target {
            print("  " + Term.ok("Daily goal: \(target) minutes a day.").trimmingCharacters(in: .whitespaces))
        } else {
            print("  " + Term.dim("No daily goal. `flurry goal minutes \(minutes[0])` sets one."))
        }
        print("")
    }
    guard isatty(0) != 0 else {
        set(minutes[0])
        return
    }
    let options = ["\(minutes[0]) minutes a day · easy"] + minutes.dropFirst().map { "\($0) minutes a day" }
        + ["My own number", "No goal"]
    print("  " + Term.bold("Pick a daily goal") + Term.dim("  Hit it to build a streak."))
    var choice: Int?
    if Term.styled {
        choice = pickOption(options)
    } else {
        for (index, option) in options.enumerated() { print("  \(index + 1)) \(option)") }
        print(Term.step("Number (Return for 1): "), terminator: "")
        let typed = readLine()?.trimmingCharacters(in: .whitespaces) ?? ""
        choice = typed.isEmpty ? 0 : Int(typed).flatMap { options.indices.contains($0 - 1) ? $0 - 1 : nil }
    }
    switch choice {
    case let index? where index < minutes.count:
        set(minutes[index])
    case minutes.count?:
        let allowed = DailyGoal.targetRange(.activeMinutes)
        while true {
            print("  " + Term.bold("Minutes a day") + Term.dim(" (\(allowed.lowerBound) to \(allowed.upperBound); Return for \(minutes[0]))") + ": ", terminator: "")
            guard let typed = readLine()?.trimmingCharacters(in: .whitespaces) else { return set(minutes[0]) }
            if typed.isEmpty { return set(minutes[0]) }
            if let number = Int(typed), allowed.contains(number) { return set(number) }
            print("  " + Term.caution("A whole number from \(allowed.lowerBound) to \(allowed.upperBound)."))
        }
    case (minutes.count + 1)?:
        set(nil)
    default:
        // Quit out of the list, or an answer that was not one of them: the easy one, said plainly.
        set(minutes[0])
    }
}

/// Asks whether to count dictated words, with what that looks at said first. Asked once; `--yes`
/// does not answer a question about the clipboard, so then it is left for the app to ask.
private func offerWordCount(store: Store) {
    guard !assumeYes, !json, let settings = try? store.loadSettings(), settings.consentedAt != nil,
          WordCountOffer.isOpen(settings) else { return }
    print("")
    print(Term.styled ? Term.title("Dictation") : "Dictation")
    print("  " + WordCountOffer.explanation)
    print("  " + WordCountOffer.why)
    let yes = confirmYesNo(WordCountOffer.question)
    do {
        try store.updateSettings { WordCountOffer.answer(yes, &$0) }
    } catch {
        print("  " + Term.caution("NOT saved: \(error). `flurry voice words on` does the same later."))
        return
    }
    Store.notifySettingsChanged()
    print("  " + (yes ? Term.good("Counting your dictated words.") : Term.dim("Not counted. `flurry voice words on` turns it on later.")))
}

/// With Claude Duet on the Mac, asks whether to count what is said in it, with what that reads and
/// the permission it needs said first. Asked once; `--yes` does not answer a question about
/// reading another app's window, so then it is left for the app to ask.
private func offerDuetVoice(store: Store) {
    guard !assumeYes, !json, let settings = try? store.loadSettings(), settings.consentedAt != nil,
          DuetOffer.isOpen(settings, duetInstalled: DuetChatReader.installed) else { return }
    print("")
    print(Term.styled ? Term.title("Claude Duet") : "Claude Duet")
    print("  " + DuetOffer.explanation)
    print("  " + DuetOffer.permission)
    let yes = confirmYesNo(DuetOffer.question)
    do {
        try store.updateSettings { DuetOffer.answer(yes, &$0) }
    } catch {
        print("  " + Term.caution("NOT saved: \(error). `flurry voice duet on` does the same later."))
        return
    }
    Store.notifySettingsChanged()
    print("  " + (yes
        ? "On. macOS asks now: in System Settings > Privacy & Security > Accessibility, switch Flurry on. `flurry voice duet` shows whether it took."
        : "Left off. `flurry voice duet on` turns it on whenever you like."))
}

/// Has the app ask macOS whether Flurry may notify, and waits for the answer. Setup goes on whatever
/// the answer is; a refusal is said plainly, with where to change it.
private func askForNotifications(store: Store) {
    print("")
    let list = SetupChecklist(["Notifications"])
    list.start()
    list.set(0, .active, "choose Allow on the macOS prompt, top right")
    do {
        try store.updateSettings { $0.notificationAsk = Date() }
    } catch {
        list.set(0, .failed, "NOT asked: \(error)")
        list.finish()
        return
    }
    Store.notifySettingsChanged()
    let asked = Date()
    var answer: String?
    while Date().timeIntervalSince(asked) < 60 {
        list.tick()
        Thread.sleep(forTimeInterval: 0.25)
        // The agent's first report after the request; before it, the status is whatever it was.
        guard Date().timeIntervalSince(asked) >= 1, let state = try? store.loadAgentState(), agentIsAlive(state),
              let status = state.breakReminderStatus else { continue }
        if status == "on" || status.hasPrefix("denied") || status.hasPrefix("unavailable") || status.hasPrefix("error") {
            answer = status
            break
        }
    }
    switch answer {
    case "on"?:
        list.set(0, .done, "allowed")
        list.finish()
    case let status?:
        list.set(0, .failed, "NOT allowed")
        list.finish()
        print(Term.row("Why", status, width: 8))
        print(Term.row("Fix", "System Settings → Notifications → Flurry → Allow notifications", width: 8))
    case nil:
        list.set(0, .failed, "NOT answered in a minute")
        list.finish()
        print(Term.row("Fix", "System Settings → Notifications → Flurry → Allow notifications", width: 8))
    }
}

// MARK: - The end of setup

/// How setup ends: where the board is, whether this person is on it, and the commands worth
/// knowing. `flurry setup summary` prints it again.
func setupSummary() {
    // The board this Mac sends to: the public one, unless `flurry board server` named another.
    let credentials = try? BoardsFiles().loadCredentials()
    let board = Boards.site(for: credentials?.server ?? "")
    let signedInAs = credentials?.isRegistered == true ? credentials?.handle : nil
    if Term.styled {
        print("")
        print("  " + Term.bold("You're set.") + " Flurry is in your menu bar.")
        print("")
        print(Term.row("Board", Term.style.link("/board", base: board), width: 8))
        print(Term.row("Guide", Term.link("/guide"), width: 8))
        if signedInAs == nil {
            print("")
            print("  " + Term.caution("Not signed in, so not on the board: flurry board signin"))
        }
        print("")
        for (command, what) in [("flurry today", "today at a glance"), ("flurry board", "your rank"), ("flurry help", "everything else")] {
            print("  " + Term.bold(command.padding(toLength: 15, withPad: " ", startingAt: 0)) + Term.dim(what))
        }
        return
    }
    let commands: [(String, String)] = [
        ("flurry today", "today's speed, accuracy and time, by mode"),
        ("flurry week", "the last seven days, peak hours, costliest letter pairs"),
        ("flurry status", "is capture running, and why not if it isn't"),
        ("flurry open", "the dashboard"),
        ("flurry board", "your rank on the global board"),
        ("flurry board hide on", "stay signed in, off the ranked lists"),
        ("flurry pause 1h", "stop measuring for a while; `flurry resume` starts again"),
        ("flurry help", "everything else"),
    ]
    print("\nDone. Click the Flurry item in the menu bar, or run `flurry today`.")
    print("The global board: \(board)/board")
    print(signedInAs.map { "You are on it as \($0). A rank shows once you have \(Boards.minimumActiveText) in the week." }
          ?? "You are not signed in, so you are not on it yet: flurry board signin")
    print("\nCommands:")
    for (command, what) in commands { print("  \(command.padding(toLength: 22, withPad: " ", startingAt: 0))\(what)") }
}

/// What `requireSignIn` found out: whether the person is signed in, and with which provider this time.
struct SignInOutcome {
    var signedIn: Bool
    var provider: String?
    /// Whether it printed anything: a person already signed in is not asked.
    var asked = false
}

/// The second step of setup: the global board. Everyone who installs from the terminal signs in
/// with GitHub or Google and picks a handle, so they are on the board from the first day. This
/// says what that sends before the browser opens, and keeps asking until it is done; typing
/// `quit` stops setup with nothing switched on.
///
/// Where nobody can answer (no terminal, or `--yes`), a browser sign-in cannot be completed, so
/// setup goes on and says how to sign in afterwards.
func requireSignIn() throws -> SignInOutcome {
    if (try? BoardsFiles().loadCredentials())?.isRegistered == true {
        if !Term.styled { print("\n" + Term.ok("You are already signed in to the leaderboard.")) }
        return SignInOutcome(signedIn: true, provider: nil)
    }
    guard SyncTool.url != nil else {
        throw CLIError(message: "\(SyncTool.name) is missing: it should sit beside the flurry command. Setup cannot sign you in without it. Reinstall Flurry, then run setup again.")
    }
    guard isatty(0) != 0, !assumeYes else {
        warnLoud("You are NOT signed in to the leaderboard: there is no terminal to ask on. Sign in with: flurry board signin")
        return SignInOutcome(signedIn: false, provider: nil, asked: true)
    }
    if Term.styled {
        print("  " + Term.bold("Sign in to join the board"))
        print("  " + Term.dim("Sends daily totals, never text. Details  ") + Term.link("/privacy"))
    } else {
        print("\nSends daily totals, never text. Details  \(Boards.siteAddress)/privacy")
    }
    while true {
        let status = signIn(provider: nil, required: true)
        if let credentials = try? BoardsFiles().loadCredentials(), credentials.isRegistered {
            return SignInOutcome(signedIn: true, provider: lastProviderTitle, asked: true)
        }
        if status == signInQuit { break }
        warnLoud("Sign-in did NOT finish (status \(status)).")
        print(Term.step("Press Return to try again, or type quit to stop setup: "), terminator: "")
        guard let answer = readLine() else { break }
        if answer.trimmingCharacters(in: .whitespaces).lowercased() == "quit" { break }
    }
    throw CLIError(message: "Setup stopped: you are not signed in, and nothing was switched on. Run `flurry setup` again when ready.")
}
