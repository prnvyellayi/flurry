import AppKit
import Combine
import FlurryCore
import FlurryStore
import SwiftUI

// The app's guided setup: one window, one step per screen, from the privacy rules to "you are #N on the
// board". `flurry setup` does the same things in a terminal. Everything that touches the agent, the
// system or `flurry-sync` goes through `SetupActions`, so the views draw without a running agent.

/// What the window asks of the app. Every closure runs on the main thread unless noted.
public struct SetupActions {
    /// Records that the rules were agreed to. Capture can start from here (when the permission is there).
    public var agree: () -> Void = {}
    public var quit: () -> Void = {}
    /// Asks macOS for Input Monitoring (listing Flurry in System Settings) and opens that pane. Only called
    /// from the permission screen's button, after the rules were agreed to.
    public var requestPermission: () -> Void = {}
    /// Whether this running copy has the permission, as the agent last found out.
    public var permissionGranted: () -> Bool = { false }
    /// Quits and reopens Flurry: a running app is not told that the permission was granted. Returns what went
    /// wrong in plain words when it could not start the reopening, in which case Flurry is still running.
    public var relaunch: () -> String? = { nil }
    /// Has the agent ask macOS whether Flurry may notify.
    public var askNotifications: () -> Void = {}
    /// True when counting dictated words is off and the person has not yet been asked about it.
    public var wordOfferOpen: () -> Bool = { false }
    /// Records the answer to that.
    public var answerWords: (Bool) -> Void = { _ in }
    /// True when Claude Duet is on this Mac and the person has not yet been asked about counting what they say in it.
    public var duetOfferOpen: () -> Bool = { false }
    /// Records the answer to that; yes has the agent ask macOS for Accessibility.
    public var answerDuet: (Bool) -> Void = { _ in }
    /// The agent's report on notifications: `on`, `denied: …`, and so on.
    public var notificationStatus: () -> String? = { nil }
    /// Switches the login item on or off. Returns what went wrong in plain words, or nil.
    public var applyLogin: (Bool) -> String? = { _ in nil }
    /// The daily goal already set, in minutes of typing, when there is one of that kind.
    public var currentGoalMinutes: () -> Int? = { nil }
    /// Sets the daily goal to that many minutes of typing a day, or clears it with nil. Returns what went wrong, or nil.
    public var applyGoal: (Int?) -> String? = { _ in nil }
    /// Installs the editor extension in every editor found. Runs on a background queue.
    public var installExtension: () -> [(editor: String, installed: Bool, detail: String)] = { [] }
    /// Starts or renews (true) or clears (false) the request that makes the first minute's typing count as prose.
    public var holdFirstMinute: (Bool) -> Void = { _ in }
    /// Runs `flurry-sync` with these arguments. Runs on a background queue.
    public var runSync: ([String]) -> (status: Int32, output: String) = { _ in (-1, "Nothing to run here.") }
    /// Keeps the screen reached (a `SetupStep` raw value), or forgets it with nil.
    public var saveStep: (Int?) -> Void = { _ in }
    public var openDashboard: () -> Void = {}
    /// Opens the board's page; returns what went wrong, if anything.
    public var openBoard: (String?) -> String? = { _ in nil }
    public var close: () -> Void = {}

    public init() {}
}

/// The first minute of typing, in memory only. `typed` is what is in the box right now: it is compared with
/// the line and cleared when the line is done, and it is never stored.
public struct SetupWarmUp {
    public var target = ""
    public var typed = ""
    /// Seconds of typing so far; the pauses are left out.
    public var seconds = 0.0
    public var keystrokes = 0
    public var errors = 0
    public var characters = 0

    public init() {}

    public var wpm: Double? { seconds >= 2 ? Double(characters) / 5 / (seconds / 60) : nil }
    public var accuracy: Double? { keystrokes > 0 ? max(0, 1 - Double(errors) / Double(keystrokes)) : nil }
    public var fraction: Double { min(1, seconds / SetupFlow.firstMinuteSeconds) }
}

public enum SetupNotifications {
    case notAsked
    case asking
    case allowed
    /// macOS or the agent said no, with the reason as it gave it.
    case refused(String)
    case unanswered
}

public enum SetupOrganisations {
    case idle
    case loading
    case loaded(OrgListing)
    case failed(String)
}

/// How the last screen ended: the rank, or exactly what did not happen.
public enum SetupOutcome {
    case none
    case working(String)
    case standing(SetupStanding)
    case failed(what: String, why: String, fix: String)
    case skipped
}

/// Everything the screens show. One value, so a preview sets it and a screen reads it.
public struct SetupState {
    public var step: SetupStep = .welcome
    public var consented = false
    public var permissionGranted = false
    /// The button that asks macOS has been pressed.
    public var permissionAsked = false
    public var relaunching = false
    public var relaunchProblem: String?

    // The sign-in, mirrored from `BoardsModel`.
    public var handle: String?
    public var needsHandle = false
    public var signInBusy: String?
    public var signInFailure: String?
    public var signInCode: String?
    public var newHandle = ""

    public var organisations: SetupOrganisations = .idle
    public var organisationBusy: String?
    public var organisationNotice: String?
    public var organisationFailure: String?
    public var newOrganisation = ""

    public var notifications: SetupNotifications = .notAsked

    public var editors: [String] = []
    public var extensionBundled = false
    public var openAtLogin = true
    /// The daily goal picked on the same screen, in minutes of typing; nil for none. The easiest is the default.
    public var goalMinutes: Int? = DailyGoal.setupMinutes[0]
    public var installExtension = true
    /// Nobody was asked about counting dictated words yet: the screen shows its switch, on.
    public var offersWords = false
    public var countWords = true
    /// Claude Duet is on this Mac and the question is open: the screen shows its switch, on.
    public var offersDuet = false
    public var countDuet = true
    public var extrasBusy = false
    public var extrasApplied = false
    public var extrasProblems: [String] = []

    public var warmUp = SetupWarmUp()
    public var outcome: SetupOutcome = .none
    public var doneNotes: [String] = []
    /// Set when the board's page could not be opened.
    public var doneBoardProblem: String?

    public init() {}

    public var signedIn: Bool { handle != nil }
    public var canInstallExtension: Bool { !editors.isEmpty && extensionBundled }
    public var facts: SetupFacts { SetupFacts(consented: consented, signedIn: signedIn, permissionGranted: permissionGranted) }
}

/// The setup window's state and actions. Main thread only; child processes run on a background queue.
public final class SetupModel: ObservableObject {
    @Published public var state = SetupState()

    let boards: BoardsModel
    private let databaseURL: URL
    private let actions: SetupActions
    private let clock: () -> Date
    private var attempt = DrillAttempt(target: "")
    private var lastKey: Date?
    private var windowIsKey = true
    private var lastHold = Date.distantPast
    private var askedAt: Date?
    private var timer: Timer?
    private var subscriptions: [AnyCancellable] = []
    private let queue = DispatchQueue(label: "app.flurry.setup", qos: .userInitiated)
    /// Bumped by each send, so only the latest one's answer is shown.
    private var sendRound = 0

    /// `savedStep` is what the store kept from an earlier launch. `editors` are the names of the editors
    /// found and `extensionBundled` whether this build carries the extension.
    public init(
        databaseURL: URL, consented: Bool, permissionGranted: Bool, savedStep: Int?,
        editors: [String], extensionBundled: Bool, actions: SetupActions, now: @escaping () -> Date = Date.init
    ) {
        self.databaseURL = databaseURL
        self.actions = actions
        clock = now
        boards = BoardsModel(databaseURL: databaseURL)
        state.consented = consented
        state.permissionGranted = permissionGranted
        state.editors = editors
        state.extensionBundled = extensionBundled
        state.installExtension = !editors.isEmpty && extensionBundled
        state.offersWords = actions.wordOfferOpen()
        state.offersDuet = actions.duetOfferOpen()
        // Someone who set a goal before keeps it as the choice shown.
        if let existing = actions.currentGoalMinutes() { state.goalMinutes = existing }
        mirrorSignIn()
        let start = SetupFlow.start(saved: savedStep, state.facts)
        state.step = start
        enter(start, from: nil)
    }

    // MARK: Following the sign-in

    private func mirrorSignIn() {
        boards.$handle.sink { [weak self] in self?.state.handle = $0 }.store(in: &subscriptions)
        boards.$needsHandle.sink { [weak self] in self?.state.needsHandle = $0 }.store(in: &subscriptions)
        boards.$failure.sink { [weak self] in self?.state.signInFailure = $0 }.store(in: &subscriptions)
        boards.$busy.sink { [weak self] busy in
            guard let self else { return }
            self.state.signInBusy = busy
            // The page in the browser shows this code too; the person compares them.
            self.state.signInCode = busy?.hasPrefix("Finish") == true ? BoardsFiles(databaseURL: self.databaseURL).loadSignIn()?.code : nil
        }.store(in: &subscriptions)
    }

    public func signIn(_ provider: String) { boards.signIn(provider) }

    public func takeHandle() {
        guard Boards.isValidHandle(state.newHandle) else { return }
        boards.chooseHandle(state.newHandle)
    }

    // MARK: Timer

    /// Starts watching for the permission and the notification answer, and renewing the first minute's request.
    public func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    func tick() {
        let now = clock()
        if state.step == .inputMonitoring || state.step == .welcome {
            let granted = actions.permissionGranted()
            if granted != state.permissionGranted { state.permissionGranted = granted }
        }
        if case .asking = state.notifications, let askedAt {
            let waited = now.timeIntervalSince(askedAt)
            // The agent's first report comes after the request; before it the status is whatever it was.
            if waited >= 1, let status = actions.notificationStatus() {
                if status == "on" {
                    state.notifications = .allowed
                } else if status.hasPrefix("denied") || status.hasPrefix("unavailable") || status.hasPrefix("error") {
                    state.notifications = .refused(status)
                }
            }
            if case .asking = state.notifications, waited > 60 { state.notifications = .unanswered }
        }
        if state.step == .firstMinute, windowIsKey, now.timeIntervalSince(lastHold) >= 3 {
            lastHold = now
            actions.holdFirstMinute(true)
        }
    }

    // MARK: Moving between screens

    public var canGoBack: Bool { SetupFlow.previous(before: state.step, state.facts) != nil }

    public func advance() {
        guard let next = SetupFlow.next(after: state.step, state.facts) else { return }
        go(to: next)
    }

    public func back() {
        guard let previous = SetupFlow.previous(before: state.step, state.facts) else { return }
        go(to: previous)
    }

    private func go(to step: SetupStep) {
        let from = state.step
        leave(from)
        state.step = step
        enter(step, from: from)
    }

    private func leave(_ step: SetupStep) {
        if step == .firstMinute { endWarmUp() }
    }

    private func enter(_ step: SetupStep, from: SetupStep?) {
        actions.saveStep(SetupFlow.savedValue(for: step))
        switch step {
        case .organisation: loadOrganisations()
        case .inputMonitoring: state.permissionGranted = actions.permissionGranted() || state.permissionGranted
        case .firstMinute: beginWarmUp()
        case .done: buildDone()
        default: break
        }
    }

    /// Previews only: shows a screen without any of its side effects.
    public func preview(_ step: SetupStep) { state.step = step }

    /// The window closed. Forgets the screen reached once the permission screen was passed.
    public func windowClosed() {
        endWarmUp()
        stop()
        if SetupFlow.closingEndsSetup(at: state.step) { actions.saveStep(nil) }
    }

    /// The window gained or lost key status. While it is not in front the first minute's request is withdrawn,
    /// so nothing typed in Flurry's other windows is ever counted as prose.
    public func windowKeyChanged(_ key: Bool) {
        windowIsKey = key
        guard state.step == .firstMinute else { return }
        if key {
            lastHold = clock()
            actions.holdFirstMinute(true)
        } else {
            actions.holdFirstMinute(false)
        }
    }

    // MARK: 1. Welcome

    public func agree() {
        actions.agree()
        state.consented = true
        advance()
    }

    public func quit() { actions.quit() }

    // MARK: 3. Organisation

    public func loadOrganisations() {
        if case .loading = state.organisations { return }
        state.organisations = .loading
        state.organisationFailure = nil
        let run = actions.runSync
        queue.async {
            let result = run(["orgs"])
            let listing = result.status == 0 ? OrgListing.parse(result.output) : nil
            DispatchQueue.main.async {
                if let listing {
                    self.state.organisations = .loaded(listing)
                } else {
                    self.state.organisations = .failed(Self.firstLine(result.output, fallback: "it stopped with status \(result.status)"))
                }
            }
        }
    }

    public func join(_ org: OrgListing.Org) {
        organisationCommand(["join", org.code], busy: "Joining \(org.name)…")
    }

    public func createOrganisation() {
        let name = OrgListing.cleanName(state.newOrganisation)
        guard OrgListing.isPlausibleName(name) else {
            state.organisationFailure = "A name is 2 to 32 letters, digits or spaces."
            return
        }
        organisationCommand(["org-create", name], busy: "Creating \(name)…")
    }

    private func organisationCommand(_ arguments: [String], busy: String) {
        guard state.organisationBusy == nil else { return }
        state.organisationBusy = busy
        state.organisationFailure = nil
        state.organisationNotice = nil
        let run = actions.runSync
        queue.async {
            let result = run(arguments)
            // Whatever happened, the list is read again: it says where this person stands now.
            let listed = run(["orgs"])
            let listing = listed.status == 0 ? OrgListing.parse(listed.output) : nil
            DispatchQueue.main.async {
                self.state.organisationBusy = nil
                if let listing { self.state.organisations = .loaded(listing) }
                if result.status != 0 {
                    self.state.organisationFailure = Self.firstLine(result.output, fallback: "it stopped with status \(result.status)")
                } else {
                    self.state.organisationNotice = listing?.pendingSentence ?? Self.firstLine(result.output, fallback: "Done.")
                    self.state.newOrganisation = ""
                }
            }
        }
    }

    // MARK: 4. Input Monitoring

    public func openSystemSettings() {
        state.permissionAsked = true
        actions.requestPermission()
    }

    public func turnedItOn() {
        state.relaunching = true
        state.relaunchProblem = nil
        actions.saveStep(SetupStep.inputMonitoring.rawValue)
        if let problem = actions.relaunch() {
            state.relaunching = false
            state.relaunchProblem = problem
        }
    }

    // MARK: 5. Notifications

    public func askNotifications() {
        askedAt = clock()
        state.notifications = .asking
        actions.askNotifications()
    }

    // MARK: 6. Extras

    /// Applies the two switches. A problem stays on the screen and does not stop setup: the next press goes on.
    public func applyExtras() {
        guard !state.extrasApplied else {
            advance()
            return
        }
        state.extrasBusy = true
        state.extrasProblems = []
        var problems: [String] = []
        if let problem = actions.applyGoal(state.goalMinutes) { problems.append(problem) }
        if let problem = actions.applyLogin(state.openAtLogin) { problems.append(problem) }
        if state.offersWords { actions.answerWords(state.countWords) }
        if state.offersDuet { actions.answerDuet(state.countDuet) }
        guard state.canInstallExtension, state.installExtension else {
            finishExtras(problems)
            return
        }
        let install = actions.installExtension
        queue.async {
            let results = install()
            DispatchQueue.main.async {
                var all = problems
                let failed = results.filter { !$0.installed }
                if results.isEmpty {
                    all.append("The editor extension was NOT installed: no editor answered.")
                }
                for result in failed {
                    let why = BoardsCache.printable(result.detail, limit: 200)
                    all.append("The editor extension did NOT install in \(result.editor)" + (why.isEmpty ? "." : ": \(why)"))
                }
                self.finishExtras(all)
            }
        }
    }

    private func finishExtras(_ problems: [String]) {
        state.extrasBusy = false
        state.extrasProblems = problems
        state.extrasApplied = true
        if problems.isEmpty { advance() }
    }

    // MARK: 7. The first minute

    private static func line() -> String {
        var words: [String] = []
        while words.count < DrillBuilder.wordsPerLine {
            let word = CommonWords.all.randomElement() ?? "the"
            if !words.contains(word) { words.append(word) }
        }
        return words.joined(separator: " ")
    }

    private func beginWarmUp() {
        state.warmUp = SetupWarmUp()
        newLine()
        lastKey = nil
        lastHold = clock()
        actions.holdFirstMinute(true)
    }

    private func endWarmUp() {
        guard state.step == .firstMinute else { return }
        actions.holdFirstMinute(false)
        // The line and what was typed of it go with the screen.
        state.warmUp.typed = ""
        state.warmUp.target = ""
        attempt = DrillAttempt(target: "")
    }

    private func newLine() {
        let target = Self.line()
        attempt = DrillAttempt(target: target)
        state.warmUp.target = target
        state.warmUp.typed = ""
    }

    /// The box changed. Only a single character added or removed at the end is typing; anything else
    /// (a paste, an edit in the middle) is put back, and is not measured.
    public func warmUpTyped(_ text: String) {
        let old = Array(state.warmUp.typed)
        let new = Array(text)
        let now = clock()
        if new.count == old.count + 1, Array(new.prefix(old.count)) == old, let character = new.last {
            // A gap over two seconds is a pause: it is left out, so the meter counts typing only.
            if let lastKey, now.timeIntervalSince(lastKey) <= 2 { state.warmUp.seconds += now.timeIntervalSince(lastKey) }
            lastKey = now
            let before = attempt.errors
            attempt.type(character, at: now)
            state.warmUp.keystrokes += 1
            state.warmUp.characters += 1
            state.warmUp.errors += attempt.errors - before
        } else if new.count == old.count - 1, Array(old.prefix(new.count)) == new {
            attempt.backspace()
        } else {
            state.warmUp.typed = String(old)
            return
        }
        state.warmUp.typed = String(attempt.typed)
        if state.warmUp.seconds >= SetupFlow.firstMinuteSeconds {
            finishMinute(typed: true)
        } else if attempt.isComplete {
            newLine()
        }
    }

    public func skipFirstMinute() { finishMinute(typed: false) }

    private func finishMinute(typed: Bool) {
        state.outcome = typed ? .working("Saving your minute…") : .skipped
        go(to: .done)
        if typed { send() }
    }

    // MARK: 8. Done

    /// What did not happen, in words, for a screen that is reached without the minute.
    private func buildDone() {
        var notes: [String] = []
        if !state.signedIn {
            notes.append("You are not signed in, so you are not on the board. Sign in from Boards in the dashboard.")
        }
        if !state.permissionGranted {
            notes.append("Input Monitoring is off, so Flurry is not measuring yet. Click Flurry in the menu bar, then Set up Flurry.")
        }
        state.doneNotes = notes
        if case .working = state.outcome { return }
        if case .skipped = state.outcome { return }
        state.outcome = .none
    }

    /// Waits for the agent to save the burst (it does so three seconds after the last key), sends the days,
    /// reads today's board, and shows the place.
    private func send() {
        sendRound += 1
        let round = sendRound
        let run = actions.runSync
        let handle = state.handle ?? ""
        // The send goes on if the window is closed meanwhile: the days are sent whatever is on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
            guard self.sendRound == round else { return }
            self.state.outcome = .working("Sending it to the board…")
            self.queue.async {
                let pushed = run(["push"])
                let ranks = pushed.status == 0 ? run(["ranks"]) : pushed
                // Today's board is what a new person can place on; `ranks` saved the week for the dashboard.
                let today = ranks.status == 0 ? run(["today"]) : ranks
                DispatchQueue.main.async {
                    guard self.sendRound == round else { return }
                    self.state.outcome = Self.outcome(pushed: pushed, ranks: ranks, today: today, handle: handle)
                }
            }
        }
    }

    static func outcome(
        pushed: (status: Int32, output: String), ranks: (status: Int32, output: String),
        today: (status: Int32, output: String), handle: String
    ) -> SetupOutcome {
        let hourly = "Flurry sends your days by itself every hour; Boards in the dashboard shows the result."
        if pushed.status != 0 {
            return .failed(what: "Your first minute was NOT sent.", why: firstLine(pushed.output, fallback: "it stopped with status \(pushed.status)"), fix: hourly)
        }
        if ranks.status != 0 || today.status != 0 {
            let failed = ranks.status != 0 ? ranks : today
            return .failed(what: "Your minute was sent, but today's board could NOT be read.", why: firstLine(failed.output, fallback: "it stopped with status \(failed.status)"), fix: "Boards in the dashboard has a Refresh button.")
        }
        guard let standing = SetupStanding.parse(todayOutput: today.output, handle: handle) else {
            return .failed(what: "Your minute was sent, but the board's answer could not be understood.", why: "no line for the global board", fix: "Boards in the dashboard has a Refresh button.")
        }
        return .standing(standing)
    }

    static func firstLine(_ output: String, fallback: String) -> String {
        let line = output.split(separator: "\n").map(String.init).first { !$0.hasPrefix("{") && !$0.isEmpty } ?? fallback
        let text = line.hasPrefix("flurry-sync: ") ? String(line.dropFirst("flurry-sync: ".count)) : line
        return BoardsCache.printable(text, limit: 300)
    }

    public func openDashboard() { actions.openDashboard() }

    public func openBoard() {
        state.doneBoardProblem = actions.openBoard(state.handle)
    }

    public func close() { actions.close() }
}

// MARK: - Views

/// The window's content: step dots, one screen, Back and the primary button.
public struct SetupView: View {
    @ObservedObject var model: SetupModel

    public init(model: SetupModel) { self.model = model }

    private var state: SetupState { model.state }

    public var body: some View {
        VStack(spacing: 0) {
            StepDots(steps: SetupFlow.visibleSteps(state.facts), current: state.step)
                .padding(.top, 18)
            Group {
                switch state.step {
                case .welcome: WelcomeStep()
                case .signIn: SignInStep(model: model)
                case .organisation: OrganisationStep(model: model)
                case .inputMonitoring: PermissionStep(model: model)
                case .notifications: NotificationsStep(model: model)
                case .extras: ExtrasStep(model: model)
                case .firstMinute: FirstMinuteStep(model: model)
                case .done: DoneStep(model: model)
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider().overlay(Brand.line)
            footer
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
        }
        .frame(width: 640, height: 560)
        .background(Brand.ground)
        .foregroundStyle(Brand.text)
    }

    @ViewBuilder private var footer: some View {
        HStack {
            if state.step == .welcome {
                Button("Quit") { model.quit() }.buttonStyle(QuietButtonStyle())
            } else if model.canGoBack {
                Button("Back") { model.back() }.buttonStyle(QuietButtonStyle())
            }
            Spacer()
            primary
        }
    }

    @ViewBuilder private var primary: some View {
        switch state.step {
        case .welcome:
            Button(state.consented ? "Continue" : "Agree and continue") { state.consented ? model.advance() : model.agree() }
                .buttonStyle(InverseButtonStyle())
        case .signIn:
            if !state.signedIn {
                Button("Not now") { model.advance() }
                    .buttonStyle(.plain).foregroundStyle(Brand.muted)
                    .disabled(state.signInBusy != nil)
                    .padding(.trailing, 8)
            }
            Button("Continue") { model.advance() }
                .buttonStyle(InverseButtonStyle())
                .disabled(!state.signedIn)
                .opacity(state.signedIn ? 1 : 0.4)
        case .organisation:
            let inOne: Bool = { if case .loaded(let listing) = state.organisations { return !listing.yours.isEmpty }; return false }()
            Button(inOne ? "Continue" : "Skip for now") { model.advance() }
                .buttonStyle(InverseButtonStyle())
                .disabled(state.organisationBusy != nil)
                .opacity(state.organisationBusy != nil ? 0.4 : 1)
        case .inputMonitoring:
            Button("Continue") { model.advance() }
                .buttonStyle(InverseButtonStyle())
                .disabled(!state.permissionGranted)
                .opacity(state.permissionGranted ? 1 : 0.4)
        case .notifications:
            if case .notAsked = state.notifications {
                Button("Not now") { model.advance() }
                    .buttonStyle(.plain).foregroundStyle(Brand.muted)
                    .padding(.trailing, 8)
            }
            Button("Continue") { model.advance() }
                .buttonStyle(InverseButtonStyle())
                .disabled({ if case .asking = state.notifications { return true }; return false }())
        case .extras:
            Button(state.extrasApplied ? "Go on" : "Continue") { model.applyExtras() }
                .buttonStyle(InverseButtonStyle())
                .disabled(state.extrasBusy)
                .opacity(state.extrasBusy ? 0.4 : 1)
        case .firstMinute:
            Button("Skip") { model.skipFirstMinute() }.buttonStyle(QuietButtonStyle())
        case .done:
            Button("Open the dashboard") { model.openDashboard() }
                .buttonStyle(InverseButtonStyle())
        }
    }
}

private struct StepDots: View {
    let steps: [SetupStep]
    let current: SetupStep

    var body: some View {
        HStack(spacing: 8) {
            ForEach(steps, id: \.rawValue) { step in
                Circle()
                    .fill(step.rawValue <= current.rawValue ? Brand.ember : Brand.line)
                    .frame(width: step == current ? 9 : 7, height: step == current ? 9 : 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \((steps.firstIndex(of: current) ?? 0) + 1) of \(steps.count)")
    }
}

/// The heading and one or two sentences every screen starts with.
private struct StepHeader: View {
    let title: String
    let text: String?

    init(_ title: String, _ text: String? = nil) {
        self.title = title
        self.text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Brand.display(28)).kerning(-0.8).foregroundStyle(Brand.text)
            if let text {
                Text(text).font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 12)
    }
}

/// A problem, said plainly, in red.
private struct Problem: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(Brand.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

private struct Working: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct StatusLine: View {
    let good: Bool
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: good ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(good ? Brand.good : Brand.muted)
            Text(text).font(Brand.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: 1. Welcome

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                FlurryMark(size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Flurry").font(Brand.display(28)).kerning(-0.8)
                    Text("A typing meter for your menu bar").font(Brand.callout).foregroundStyle(Brand.muted)
                }
            }
            .padding(.bottom, 14)
            Text("Before it measures anything, the rules:").font(Brand.callout.weight(.semibold)).padding(.bottom, 6)
            PrivacyRulesList()
                .font(.system(size: 12))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(radius: 12)
        }
    }
}

// MARK: 2. Sign in

private struct SignInStep: View {
    @ObservedObject var model: SetupModel
    private var state: SetupState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepHeader("Join the board",
                       "Sign in to rank against other typists. Only daily totals are sent, under a handle name you pick: never what you type, and no email or name.")
            if let handle = state.handle {
                StatusLine(good: true, text: "You are signed in as \(handle).")
            } else if state.needsHandle {
                VStack(alignment: .leading, spacing: 8) {
                    Text("You are signed in. Pick the handle name the board shows you under:").font(Brand.callout)
                    HStack {
                        TextField("handle name", text: Binding(get: { model.state.newHandle }, set: { model.state.newHandle = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 240)
                            .onSubmit { model.takeHandle() }
                        Button("Join the global board") { model.takeHandle() }
                            .buttonStyle(InverseButtonStyle())
                            .disabled(state.signInBusy != nil || !Boards.isValidHandle(state.newHandle))
                            .opacity(state.signInBusy != nil || !Boards.isValidHandle(state.newHandle) ? 0.4 : 1)
                    }
                    Text("Public: 3 to 24 letters, digits, _ or -.").font(Brand.caption).foregroundStyle(Brand.muted)
                }
            } else {
                HStack(spacing: 10) {
                    Button("Sign in with GitHub") { model.signIn("github") }.buttonStyle(InverseButtonStyle())
                    Button("Sign in with Google") { model.signIn("google") }.buttonStyle(InverseButtonStyle())
                }
                .disabled(state.signInBusy != nil)
                .opacity(state.signInBusy != nil ? 0.4 : 1)
            }
            if let busy = state.signInBusy { Working(busy) }
            if let code = state.signInCode {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The page in your browser should show this code").font(Brand.caption).foregroundStyle(Brand.muted)
                    Text(code).font(.system(size: 30, weight: .semibold, design: .monospaced)).kerning(3).textSelection(.enabled)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(radius: 12)
            }
            if let failure = state.signInFailure { Problem(failure) }
            if state.handle == nil, !state.needsHandle {
                Text("The app works without the board. You can sign in later from the dashboard.")
                    .font(Brand.caption).foregroundStyle(Brand.muted)
            }
        }
    }
}

// MARK: 3. Organisation

private struct OrganisationStep: View {
    @ObservedObject var model: SetupModel
    private var state: SetupState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepHeader("Your organisation",
                       "Rank among your own team beside the global board. You can skip this and join one later.")
            switch state.organisations {
            case .idle, .loading:
                Working("Fetching the list…")
            case .failed(let why):
                Problem("The list of organisations could NOT be fetched: \(why)")
                Button("Try again") { model.loadOrganisations() }.buttonStyle(QuietButtonStyle())
            case .loaded(let listing):
                if !listing.yours.isEmpty {
                    ForEach(Array(listing.membershipSentences.enumerated()), id: \.offset) { _, line in
                        StatusLine(good: line.good, text: line.text)
                    }
                    if !listing.isFull {
                        Text("You can be in up to \(OrgListing.ownLimit). In Terminal, flurry board org joins another.")
                            .font(Brand.caption).foregroundStyle(Brand.muted)
                    }
                } else {
                    chooser(listing)
                }
            }
            if let busy = state.organisationBusy { Working(busy) }
            if let notice = state.organisationNotice, notice != shownMembership {
                Text(notice).font(Brand.callout).foregroundStyle(Brand.muted)
            }
            if let failure = state.organisationFailure { Problem(failure) }
        }
    }

    /// The sentence the screen already says about the organisation this person is in, so it is not said twice.
    private var shownMembership: String? {
        if case .loaded(let listing) = state.organisations { return listing.membershipSentence }
        return nil
    }

    @ViewBuilder private func chooser(_ listing: OrgListing) -> some View {
        if listing.orgs.isEmpty {
            Text("No organisation exists yet. Start yours below.").font(Brand.callout)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(listing.choices.enumerated()), id: \.element.code) { index, org in
                    if index > 0 { Divider().overlay(Brand.line) }
                    Button { model.join(org) } label: {
                        HStack {
                            Text(org.name).lineLimit(1)
                            Spacer()
                            Text("\(org.members) \(org.members == 1 ? "person" : "people")").foregroundStyle(Brand.muted)
                        }
                        .font(Brand.callout)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(state.organisationBusy != nil)
                }
            }
            .cardSurface(radius: 10)
            if listing.hasMore {
                Text("More exist. In Terminal, flurry board org list shows them all with their codes.")
                    .font(Brand.caption).foregroundStyle(Brand.muted)
            }
        }
        HStack {
            TextField("Create a new one: its name", text: Binding(get: { model.state.newOrganisation }, set: { model.state.newOrganisation = $0 }))
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.createOrganisation() }
            Button("Create") { model.createOrganisation() }
                .buttonStyle(QuietButtonStyle())
                .disabled(state.organisationBusy != nil || OrgListing.cleanName(state.newOrganisation).count < 2)
        }
        Text("Public: 2 to 32 letters, digits or spaces.").font(Brand.caption).foregroundStyle(Brand.muted)
    }
}

// MARK: 4. Input Monitoring

private struct PermissionStep: View {
    @ObservedObject var model: SetupModel
    private var state: SetupState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepHeader("Let Flurry see the keyboard",
                       "macOS only lets an app measure typing in other apps with your permission. Flurry counts keys and timings; it never keeps what you type.")
            VStack(alignment: .leading, spacing: 8) {
                numbered(1, "Open System Settings, Privacy & Security, Input Monitoring.")
                numbered(2, "Turn on Flurry in the list. If it is not there, press + and choose Flurry.")
                numbered(3, "Come back here and press \u{201C}I\u{2019}ve turned it on\u{201D}. Flurry restarts and this window opens again.")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(radius: 12)
            StatusLine(good: state.permissionGranted,
                       text: state.permissionGranted ? "Input Monitoring is on. Flurry can measure." : "Input Monitoring is not on yet.")
            if !state.permissionGranted {
                HStack(spacing: 10) {
                    Button("Open System Settings") { model.openSystemSettings() }.buttonStyle(InverseButtonStyle())
                    Button("I\u{2019}ve turned it on") { model.turnedItOn() }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(state.relaunching)
                }
                if state.relaunching { Working("Restarting Flurry…") }
                if let problem = state.relaunchProblem { Problem(problem) }
                Text("macOS does not tell a running app that the switch changed, so Flurry has to restart once. If macOS offers \u{201C}Quit & Reopen\u{201D}, that does the same.")
                    .font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func numbered(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(Brand.callout.weight(.semibold).monospacedDigit()).foregroundStyle(Brand.emberText)
                .frame(width: 14, alignment: .trailing)
            Text(text).font(Brand.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: 5. Notifications

private struct NotificationsStep: View {
    @ObservedObject var model: SetupModel
    private var state: SetupState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepHeader("Notifications",
                       state.signedIn
                           ? "Flurry tells you your place each morning, and what changed after an update."
                           : "Flurry tells you what changed after an update, and your place each morning once you join the board.")
            switch state.notifications {
            case .notAsked:
                Button("Allow notifications") { model.askNotifications() }.buttonStyle(InverseButtonStyle())
            case .asking:
                Working("Choose Allow on the macOS prompt, top right of the screen.")
            case .allowed:
                StatusLine(good: true, text: "Allowed.")
            case .refused(let why):
                Problem("Notifications are NOT allowed: \(BoardsCache.printable(why, limit: 200))")
                Text("You can change this later in System Settings, Notifications, Flurry.").font(Brand.callout).foregroundStyle(Brand.muted)
            case .unanswered:
                Problem("macOS did not answer in a minute, so notifications are NOT on.")
                Text("Turn them on in System Settings, Notifications, Flurry.").font(Brand.callout).foregroundStyle(Brand.muted)
            }
        }
    }
}

// MARK: 6. Extras

private struct ExtrasStep: View {
    @ObservedObject var model: SetupModel
    private var state: SetupState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepHeader("Pick a daily goal", "The easy one is picked for you.")
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Daily goal").font(Brand.callout.weight(.medium))
                    Text("Minutes of typing a day. Hit it to build a streak.")
                        .font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        ForEach(DailyGoal.setupMinutes, id: \.self) { minutes in
                            goalChip(minutes == DailyGoal.setupMinutes[0] ? "\(minutes) min · easy" : "\(minutes) min", selected: state.goalMinutes == minutes) {
                                model.state.goalMinutes = minutes
                            }
                        }
                        goalChip("No goal", selected: state.goalMinutes == nil) { model.state.goalMinutes = nil }
                        Spacer(minLength: 0)
                        Stepper(value: Binding(get: { model.state.goalMinutes ?? DailyGoal.setupMinutes[0] }, set: { model.state.goalMinutes = $0 }),
                                in: 1...600, step: 5) {
                            Text(state.goalMinutes.map { "\($0) min a day" } ?? "none").font(Brand.figures(12)).foregroundStyle(Brand.muted)
                        }
                        .help("Any number of minutes")
                    }
                }
                Divider()
                switchRow("Open Flurry at login", "So it is measuring whenever you are at the keyboard.",
                          Binding(get: { model.state.openAtLogin }, set: { model.state.openAtLogin = $0 }))
                if state.canInstallExtension {
                    switchRow("Install the editor extension in \(Self.names(state.editors))",
                              "It reports the language you type in and error counts, never code.",
                              Binding(get: { model.state.installExtension }, set: { model.state.installExtension = $0 }))
                }
                if state.offersWords {
                    switchRow("Count the words I dictate",
                              "Only for the word count: after a dictation, Flurry looks at the clipboard for a moment to count the words, then forgets it. Nobody sees the text, and it's never saved or sent.",
                              Binding(get: { model.state.countWords }, set: { model.state.countWords = $0 }))
                }
                if state.offersDuet {
                    switchRow("Count what I say in Claude Duet",
                              "Flurry reads your own spoken messages in Duet's chat, in memory, to count their words: not Claude's replies, not what you type, and no text is stored or sent. macOS will ask you to allow Flurry under Accessibility; say no and everything else works.",
                              Binding(get: { model.state.countDuet }, set: { model.state.countDuet = $0 }))
                }
            }
            .disabled(state.extrasBusy || state.extrasApplied)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(radius: 12)
            if state.extrasBusy { Working("Applying…") }
            ForEach(state.extrasProblems, id: \.self) { Problem($0) }
            if state.extrasApplied, !state.extrasProblems.isEmpty {
                Text("Setup goes on. You can fix these later in System Settings, or from the dashboard.")
                    .font(Brand.callout).foregroundStyle(Brand.muted)
            }
        }
    }

    private func goalChip(_ title: String, selected: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            Text(title).font(Brand.sans(13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Brand.onEmber : Brand.text)
                .padding(.horizontal, 12).frame(height: 30)
                .background(selected ? Brand.ember : Brand.chip, in: Capsule(style: .circular))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func switchRow(_ title: String, _ note: String, _ isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Brand.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Text(note).font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
        }
    }

    /// Cursor, VS Code and Windsurf, as a sentence.
    static func names(_ list: [String]) -> String {
        list.count > 1 ? list.dropLast().joined(separator: ", ") + " and " + list.last! : list.first ?? ""
    }
}

// MARK: 7. Your first minute

private struct FirstMinuteStep: View {
    @ObservedObject var model: SetupModel
    @FocusState private var focused: Bool
    private var warm: SetupWarmUp { model.state.warmUp }

    private func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepHeader("Your first minute",
                       "Type the lines below, as you would write to a friend. About a minute of typing puts you on today's board. It counts only while you type.")
            Text(PracticeView.marked(warm.target, score: DrillScorer.score(target: warm.target, attempt: warm.typed, seconds: 0)))
                .font(.system(size: 19, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .cardSurface(radius: 12)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.disabled)
            TextField("Type the line above", text: Binding(get: { model.state.warmUp.typed }, set: { model.warmUpTyped($0) }))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 17, design: .monospaced))
                .autocorrectionDisabled()
                .focused($focused)
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Brand.track)
                        Capsule().fill(Brand.ember).frame(width: proxy.size.width * warm.fraction)
                    }
                }
                .frame(height: 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Typed \(Int(warm.seconds)) of \(Int(SetupFlow.firstMinuteSeconds)) seconds")
                HStack {
                    Text("\(clock(warm.seconds)) of \(clock(SetupFlow.firstMinuteSeconds)) typed").monospacedDigit()
                    Spacer()
                    Text("\(Format.wpm(warm.wpm)) wpm · \(Format.percent(warm.accuracy, digits: 0)) accurate").monospacedDigit()
                }
                .font(Brand.callout)
                .foregroundStyle(Brand.muted)
            }
            Text("The box compares what you type with the line, in memory. Nothing you type here is saved; Flurry keeps only counts and timings.")
                .font(Brand.caption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { focused = true }
    }
}

// MARK: 8. Done

private struct DoneStep: View {
    @ObservedObject var model: SetupModel
    private var state: SetupState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state.outcome {
            case .working(let text):
                StepHeader("Almost there")
                Working(text)
            case .standing(let standing):
                StepHeader(standing.rank == nil ? "You are set" : "You are on the board", nil)
                standingView(standing)
            case .failed(let what, let why, let fix):
                StepHeader("You are set, with one problem")
                Problem(what)
                Text("Why: \(why)").font(Brand.callout).foregroundStyle(Brand.muted).textSelection(.enabled)
                Text(fix).font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            case .skipped:
                StepHeader(state.doneNotes.isEmpty ? "You are set" : "Setup is not finished",
                           "You skipped the first minute. Your rank shows once you have \(Boards.minimumActiveText) of typing.")
            case .none:
                if state.doneNotes.isEmpty {
                    StepHeader("You are set", "Flurry is in your menu bar.")
                } else {
                    StepHeader("Setup is not finished", "Flurry is in your menu bar, but:")
                }
            }
            ForEach(state.doneNotes, id: \.self) { Problem($0) }
            if let problem = state.doneBoardProblem { Problem(problem) }
            if state.signedIn {
                Button("See the board") { model.openBoard() }.buttonStyle(QuietButtonStyle())
            }
        }
    }

    @ViewBuilder private func standingView(_ standing: SetupStanding) -> some View {
        Text(standing.headline).font(Brand.title3.weight(.semibold)).foregroundStyle(standing.rank == nil ? Brand.text : Brand.emberText)
            .fixedSize(horizontal: false, vertical: true)
        Text(standing.detail).font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
        if !standing.top.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(standing.top.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().overlay(Brand.line) }
                    HStack {
                        Text("#\(row.rank)").monospacedDigit().foregroundStyle(Brand.muted).frame(width: 36, alignment: .leading)
                        Text(row.handle).fontWeight(row.handle == standing.handle ? .semibold : .regular)
                        if row.handle == standing.handle { Text("you").font(Brand.caption).foregroundStyle(Brand.emberText) }
                        Spacer()
                        Text("\(Format.wpm(row.value)) wpm").monospacedDigit().foregroundStyle(Brand.muted)
                    }
                    .font(Brand.callout)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
            .cardSurface(radius: 10)
        }
    }
}
