import AppKit
import FlurryCore
import FlurryStore
import FlurrySystem
import ServiceManagement

/// Owns the event tap, the engine and the store, and decides when capture is on.
///
/// Capture is on only when all of these hold: the person accepted the privacy rules, macOS granted
/// Input Monitoring, capture is not paused, and the frontmost app is not excluded. Otherwise the tap
/// is disabled and receives nothing.
///
/// Main thread only.
final class CaptureController {
    let store: Store
    private let engine: TypingEngine
    private let tap = EventTap()
    /// Which apps record from the microphone, and what that and a program's paste add up to.
    private let microphone = MicrophoneWatcher()
    private var dictation = DictationDetector()
    private var senderNames: [pid_t: String] = [:]

    private(set) var settings: UserSettings
    private(set) var state: AgentState
    /// Today's saved totals, refreshed after each flush.
    private(set) var today = Totals.zero
    private(set) var frontmostName: String?
    /// Secure Event Input as last polled.
    private(set) var secureInput = SecureInputStatus(active: false)

    /// Called when anything the menu bar shows may have changed.
    var onChange: (() -> Void)?
    /// Called when the person clicks the weekly report's notification.
    var onOpenDashboard: (() -> Void)?
    /// Called about once a minute while the question of counting voice in Claude Duet is open, so
    /// the app can ask it. Whether to ask now is the app's to decide (`DuetOffer.appShouldAsk`).
    var onOfferOpen: (() -> Void)?
    private var lastOfferCheck = Date.distantPast
    /// Called when a burst begins, so the menu bar can start its live readout.
    var onBurstStarted: (() -> Void)?

    private var frontmostBundleID: String? {
        didSet { rememberWorkApp() }
    }
    private var lastWorkApp: (bundleID: String?, name: String?)?
    private var idleTimer: Timer?
    private var housekeepingTimer: Timer?
    private var secureInputTimer: Timer?
    private var blindTime = BlindTimeTracker()
    private var breaks = BreakTracker()
    private var fatigue = FatigueDetector()
    private let breakNotifier = BreakNotifier()
    private let folderSync = FolderSyncScheduler()
    private let widgets = WidgetSnapshotWriter()
    private var lastBreakStatusCheck = Date.distantPast
    /// Keyboards the system lists as attached, as of the last housekeeping pass.
    private var attachedKeyboards: [AttachedKeyboard] = []
    private var keyboardLabeler = KeyboardLabeler()
    /// Consent, permission, not paused, frontmost app not excluded: capture is on unless secure input hides the keys.
    private var captureWanted = false
    private var lastFlush = Date()
    /// When the last key event arrived, for the updater's "keyboard quiet for five minutes". The time alone.
    private var lastKeyAt: Date?
    private var lastWrittenState: AgentState?
    private var observers: [NSObjectProtocol] = []

    private static let flushInterval: TimeInterval = 30
    private static let secureInputPollInterval: TimeInterval = 2

    init(store: Store) throws {
        self.store = store
        settings = try store.loadSettings()
        engine = TypingEngine(checker: SpellWordChecker(), gapThreshold: settings.gapThreshold)
        state = AgentState(pid: ProcessInfo.processInfo.processIdentifier, startedAt: Date(), appPath: Bundle.main.bundlePath)
        state.version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        tap.onKey = { [weak self] in self?.received($0) }
        tap.onProgramInsert = { [weak self] in self?.programInserted(by: $0) }
        microphone.onStart = { [weak self] in
            self?.dictation.microphoneOn(app: $0, at: ProcessInfo.processInfo.systemUptime)
            if DictationDetector.family($0) == DuetChatReader.family { self?.duetRecording(true) }
        }
        microphone.onStop = { [weak self] in
            self?.dictation.microphoneOff(app: $0, at: ProcessInfo.processInfo.systemUptime)
            if DictationDetector.family($0) == DuetChatReader.family { self?.duetRecording(false) }
        }
        tap.keyboardLabel = { [weak self] type in self?.keyboardLabel(eventType: type) }
        do {
            keyboardLabeler.builtInType = try store.builtInKeyboardType()
        } catch {
            fail("Could not read the built-in keyboard's type: \(error)")
        }
        attachedKeyboards = KeyboardProbe.attachedKeyboards()
        breaks.thresholdMinutes = settings.breakAfterMinutes
        breakNotifier.onChange = { [weak self] in self?.breakStatusChanged() }
        breakNotifier.onOpenReport = { [weak self] in self?.onOpenDashboard?() }
        breakNotifier.onOpenBoard = { [weak self] in self?.openBoardPage() }
        engine.kindHint = { [weak self] start, end in self?.editorVerdict(burstStart: start, burstEnd: end) }
    }

    /// Names the keyboard a key event came from. The built-in keyboard's type is learned while it
    /// is the only keyboard attached and kept in the store, so it is still known after a restart
    /// with an external keyboard plugged in.
    private func keyboardLabel(eventType: Int) -> String? {
        let known = keyboardLabeler.builtInType
        let label = keyboardLabeler.label(eventType: eventType, attached: attachedKeyboards)
        if let learned = keyboardLabeler.builtInType, learned != known {
            do {
                try store.setBuiltInKeyboardType(learned)
            } catch {
                fail("Could not save the built-in keyboard's type: \(error)")
            }
        }
        return label
    }

    /// What the editor extension says a burst was. Nil outside coding apps, and whenever no
    /// extension is vouching, so the engine's own judgement stands.
    private func editorVerdict(burstStart: Date, burstEnd: Date) -> TypingKind? {
        // The engine asks while the burst's mode is still current, also when a mode switch ends the burst.
        guard engine.mode?.id == Mode.coding.id else { return nil }
        let now = Date()
        return EditorHintReader.newest(now: now)?.verdict(burstStart: burstStart, burstEnd: burstEnd, now: now)
    }

    /// For `flurry status`: whether an editor extension is vouching right now, and for which language.
    private func refreshEditorExtension() {
        let now = Date()
        if let hint = EditorHintReader.newest(now: now), hint.focused, hint.isFresh(now: now) {
            state.editorExtension = hint.language ?? "connected"
        } else {
            state.editorExtension = nil
        }
    }

    /// The app the person is working in: the frontmost one, or the one before it while Flurry's
    /// own panel or window is in front. For display only; capture always follows the real frontmost app.
    var workApp: (name: String?, resolution: AppResolution) {
        let app = lastWorkApp ?? (bundleID: frontmostBundleID, name: frontmostName)
        return (app.name, settings.rules.resolve(bundleID: app.bundleID))
    }

    private func rememberWorkApp() {
        guard frontmostBundleID?.lowercased() != ModeRules.ownBundleID else { return }
        lastWorkApp = (frontmostBundleID, frontmostName)
    }

    var secondsSinceLastKey: TimeInterval { lastKeyAt.map { Date().timeIntervalSince($0) } ?? .infinity }
    var liveBurst: LiveBurst? { engine.liveBurst }
    var currentMode: Mode? { engine.mode }
    /// Capture would be on, but another app's secure input is hiding the keys.
    var isBlind: Bool { secureInput.active && captureWanted }

    func start() {
        let workspace = NSWorkspace.shared
        let front = workspace.frontmostApplication
        // Name first: setting the bundle identifier records the pair as the app being worked in.
        frontmostName = front?.localizedName
        frontmostBundleID = front?.bundleIdentifier

        observers.append(workspace.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontmostName = app?.localizedName
            self?.frontmostBundleID = app?.bundleIdentifier
            self?.apply()
        })
        // Close the burst and save before the Mac sleeps or the session is switched away.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.finishBurst()
                // The monotonic clock stops while the Mac sleeps, so the gap would go unseen.
                self?.breaks.endSession()
                self?.fatigue.endSession()
            })
        }
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: Store.settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadSettings()
        })
        observers.append(distributed.addObserver(forName: SystemProbes.inputSourceChanged, object: nil, queue: .main) { [weak self] _ in
            self?.apply()
        })

        let idle = Timer(timeInterval: 1e9, repeats: true) { [weak self] _ in self?.finishBurst() }
        idle.fireDate = .distantFuture
        RunLoop.main.add(idle, forMode: .common)
        idleTimer = idle

        let housekeeping = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.housekeeping() }
        housekeeping.tolerance = 1
        RunLoop.main.add(housekeeping, forMode: .common)
        housekeepingTimer = housekeeping

        let secure = Timer(timeInterval: Self.secureInputPollInterval, repeats: true) { [weak self] _ in self?.pollSecureInput() }
        secure.tolerance = 0.5
        RunLoop.main.add(secure, forMode: .common)
        secureInputTimer = secure

        refreshToday()
        writeWidgetSnapshot()
        applyLoginItem()
        // At launch the permission to notify is only read, never asked for.
        onBoard = Self.readOnBoard(store.url)
        breakNotifier.settingChanged(enabled: wantsNotifications(settings), turnedOn: false)
        state.breakReminderStatus = breakNotifier.status
        apply()
    }

    /// Saves what is pending. Call before the app quits.
    func shutdown() {
        duetTimer?.invalidate()
        saveVoiceFixes()
        microphone.stop()
        tap.setEnabled(false)
        engine.setMode(nil)
        flush()
        state.tapRunning = false
        state.modeID = nil
        writeState(force: true)
    }

    // MARK: - Settings

    func update(_ change: (inout UserSettings) -> Void) {
        let before = settings
        do {
            settings = try store.updateSettings(change)
        } catch {
            fail("Could not save settings: \(error)")
        }
        settingsApplied(before: before)
    }

    func reloadSettings() {
        do {
            let loaded = try store.loadSettings()
            guard loaded != settings else { return }
            let before = settings
            settings = loaded
            settingsApplied(before: before)
        } catch {
            fail("Could not read settings: \(error)")
        }
    }

    private func settingsApplied(before: UserSettings) {
        engine.gapThreshold = settings.gapThreshold
        // The widgets show the goal and name the modes.
        if settings.dailyGoal != before.dailyGoal || settings.rules != before.rules { widgets.markDirty() }
        applyLoginItem()
        breaks.thresholdMinutes = settings.breakAfterMinutes
        // Going from off to on is the person turning a notification on: the moment to ask macOS.
        // The person just turned on counting what they say in Claude Duet: the moment to ask macOS
        // for Accessibility, once. Someone who never turns it on is never asked.
        if settings.countDuetVoice, let ask = settings.accessibilityAsk, ask != before.accessibilityAsk,
           abs(Date().timeIntervalSince(ask)) < 120, !DuetChatReader.allowed {
            DuetChatReader.ask()
        }
        state.duetVoice = duetVoiceStatus
        let turnedOn = Self.notificationsOn(settings).subtracting(Self.notificationsOn(before))
        if let ask = settings.notificationAsk, ask != before.notificationAsk, abs(Date().timeIntervalSince(ask)) < 120 {
            // `flurry setup` is waiting at the terminal for the answer: ask macOS now.
            onBoard = Self.readOnBoard(store.url)
            lastOnBoardCheck = Date()
            do { try store.setBoardNoticeAsked() } catch { fail("Could not record that macOS was asked about notifications: \(error)") }
            breakNotifier.settingChanged(enabled: true, turnedOn: true)
            state.breakReminderStatus = breakNotifier.status
        } else if !turnedOn.isEmpty || wantsNotifications(settings) != wantsNotifications(before) {
            breakNotifier.settingChanged(enabled: wantsNotifications(settings), turnedOn: !turnedOn.isEmpty)
            state.breakReminderStatus = breakNotifier.status
        }
        apply()
    }

    /// The notifications the person has switched on, by name.
    private static func notificationsOn(_ settings: UserSettings) -> Set<String> {
        var on: Set<String> = []
        if settings.breakAfterMinutes != nil { on.insert("breaks") }
        if settings.fatigueNudges { on.insert("fatigue") }
        if settings.weeklyReportNotification { on.insert("weekly report") }
        return on
    }

    /// The board notification counts as wanted only for someone signed in to the board: nobody else
    /// has a place to hear about.
    private func wantsNotifications(_ settings: UserSettings) -> Bool {
        !Self.notificationsOn(settings).isEmpty || ((settings.boardNotification || settings.awayNudge) && onBoard)
    }

    /// Signed in to the leaderboard with a handle. Read from `boards.json`, which `flurry-sync` writes.
    private var onBoard = false
    private var lastOnBoardCheck = Date.distantPast
    private var lastBoardNoticeTry = Date.distantPast
    private static func readOnBoard(_ databaseURL: URL) -> Bool {
        (try? BoardsFiles(databaseURL: databaseURL).loadCredentials())?.isRegistered == true
    }

    /// The menu-bar item appeared or was pushed off; `flurry status` says so, since a hidden item is
    /// otherwise a running app nobody can see.
    func noteMenuBarItem(visible: Bool) {
        guard state.menuBarItemVisible != visible else { return }
        state.menuBarItemVisible = visible
        writeState()
    }

    /// The notifier learned whether reminders can arrive; pass it on to `flurry status`.
    private func breakStatusChanged() {
        state.breakReminderStatus = breakNotifier.status
        writeState()
        onChange?()
    }

    /// Records consent to the privacy rules and asks macOS for Input Monitoring.
    func consentAndRequestPermission() {
        if settings.consentedAt == nil {
            update { $0.consentedAt = Date() }
        }
        if !CGPreflightListenEventAccess() {
            // Shows the system prompt the first time, and lists the app under Input Monitoring.
            CGRequestListenEventAccess()
        }
        apply()
    }

    // MARK: - Deciding whether to capture

    private func apply() {
        let granted = CGPreflightListenEventAccess()
        let consented = settings.consentedAt != nil
        if granted, consented, !tap.isInstalled, !tap.install() {
            fail("macOS reports Input Monitoring as granted but refused to create the event tap. Quit and reopen Flurry.")
        }
        let paused = settings.isPaused()
        let resolution = settings.rules.resolve(bundleID: frontmostBundleID)
        // A drill open in the terminal in front: its keys are practice, not work, exactly as in the dashboard's own window.
        let practising = settings.holdsPractice(frontmost: frontmostBundleID)
        // The setup window's first minute is typed in Flurry's own window, which is otherwise excluded.
        let ownWarmUp = resolution == .excluded && settings.countsOwnWindow(frontmost: frontmostBundleID)
        let warmUp = settings.warmUpMode(frontmost: frontmostBundleID).flatMap { settings.rules.mode(id: $0) }
        var mode: Mode?
        if tap.isInstalled, granted, !paused, !practising {
            switch resolution {
            case .mode(let resolved):
                // Setup's warm-up is real typing of words, measured as the mode it names wherever it is typed.
                mode = warmUp ?? resolved
            case .excluded:
                if ownWarmUp { mode = warmUp }
            }
        }

        let burstWasOpen = engine.liveBurst != nil
        tap.setEnabled(mode != nil)
        engine.setMode(mode)
        // An excluded app in front leaves the working session open; a pause or a missing permission ends it.
        if paused || !granted { engine.resetSession() }
        engine.wordLogicPaused = SystemProbes.composingInputSource
        // Runs on every input-source change and every housekeeping pass.
        engine.layout = KeyboardProbe.currentLayout()
        if burstWasOpen, engine.liveBurst == nil { flush() }

        state.permissionGranted = granted
        state.tapRunning = tap.isEnabled
        state.modeID = mode?.id
        state.frontmostExcluded = resolution == .excluded && !ownWarmUp
        state.paused = paused
        captureWanted = granted && consented && !paused && (resolution != .excluded || ownWarmUp) && !practising
        state.composingInputSource = engine.wordLogicPaused
        writeState()
        onChange?()
    }

    private func housekeeping() {
        // Settings can change without a notification reaching us; a timed pause can run out;
        // permission can be granted or revoked in System Settings.
        reloadSettings()
        if settings.paused, !settings.isPaused() {
            update { $0.resume() }
        }
        if Date().timeIntervalSince(lastFlush) >= Self.flushInterval { flush() }
        // Notifications can be switched off in System Settings at any time; look once a minute.
        if Date().timeIntervalSince(lastOnBoardCheck) >= 60 {
            lastOnBoardCheck = Date()
            let now = Self.readOnBoard(store.url)
            if now != onBoard {
                onBoard = now
                breakNotifier.settingChanged(enabled: wantsNotifications(settings), turnedOn: false)
                state.breakReminderStatus = breakNotifier.status
            }
        }
        if wantsNotifications(settings), Date().timeIntervalSince(lastBreakStatusCheck) >= 60 {
            lastBreakStatusCheck = Date()
            breakNotifier.refresh()
        }
        // Take in what the editor extension wrote, if it is installed. Listing an empty folder is cheap.
        if settings.consentedAt != nil {
            do {
                let result = try SpoolIngester(store: store).ingest()
                if result.rejected > 0 { NSLog("Flurry: skipped %d invalid lines in the editor spool", result.rejected) }
            } catch {
                fail("Could not read the editor extension's records: \(error)")
            }
            refreshEditorExtension()
            folderSync.tick(storeURL: store.url) { [weak self] message in self?.fail(message) }
        }
        pollMicrophone()
        state.duetVoice = duetVoiceStatus
        // Word counting off and never asked about, Claude Duet installed after Flurry, or an
        // update that brought either question: noticed here. Asked
        // after this pass is over, not in the middle of it.
        let duetUnasked = settings.duetVoiceOffered == nil && !settings.countDuetVoice
        if settings.consentedAt != nil, WordCountOffer.isOpen(settings) || duetUnasked,
           Date().timeIntervalSince(lastOfferCheck) >= 60 {
            lastOfferCheck = Date()
            if WordCountOffer.isOpen(settings) || DuetChatReader.installed {
                RunLoop.main.perform(inModes: [.common]) { [weak self] in self?.onOfferOpen?() }
            }
        }
        // Follows a change of microphone; a no-op otherwise. Watching starts with consent.
        if settings.consentedAt != nil { microphone.refresh() }
        dictation.prune(before: ProcessInfo.processInfo.systemUptime - 60)
        saveVoiceFixes()
        if senderNames.count > 200 { senderNames.removeAll() }
        postWeeklyReportIfDue()
        postBoardNoticeIfDue()
        postAwayNudgeIfDue()
        // A keyboard plugged in or removed is noticed here, within one housekeeping interval.
        attachedKeyboards = KeyboardProbe.attachedKeyboards()
        if tap.eventsSeen >= 50, tap.eventsSynthetic == tap.eventsSeen {
            fail("Every key event so far looked program-generated and was dropped. Nothing is being measured; this is a bug in physical-key detection.")
        }
        // Catches up on a write held back by the once-a-minute limit, and on the day changing.
        writeWidgetSnapshot()
        apply()
    }

    // MARK: - Weekly report

    /// Posts the weekly report's notification the first time this runs on or after Monday 09:00 in
    /// a week not yet notified for. It waits until macOS allows notifications, so a week is not
    /// marked as done for a notification that could not be shown. A week with nothing typed in
    /// the one before it is marked as done without a notification.
    private func postWeeklyReportIfDue() {
        guard settings.weeklyReportNotification, breakNotifier.status == "on" else { return }
        do {
            guard let week = WeeklyReportNotice.weekDue(now: Date(), lastNotifiedWeek: try store.weeklyReportNotifiedWeek()) else { return }
            let report = try store.weeklyReport(settings: settings)
            try store.setWeeklyReportNotifiedWeek(week)
            if let body = WeeklyReportNotice.body(report) { breakNotifier.postWeeklyReport(body: body) }
        } catch {
            fail("Could not prepare the weekly report's notification: \(error)")
        }
    }

    // MARK: - Board notification

    /// Posts where the person stands on the board, the first time this runs on or after 09:00 on a day
    /// not yet notified for. Only for someone signed in, with the notification on. The first time it
    /// is due and macOS has not been asked, it asks, once; a day is marked done only when a
    /// notification could be shown, or when there was nothing fresh to say by the end of it.
    private func postBoardNoticeIfDue() {
        guard settings.boardNotification, onBoard, Date().timeIntervalSince(lastBoardNoticeTry) >= 60 else { return }
        lastBoardNoticeTry = Date()
        do {
            guard let day = BoardNotice.dayDue(now: Date(), lastNotifiedDay: try store.boardNoticeDay()) else { return }
            guard breakNotifier.status == "on" else {
                if try !store.boardNoticeAsked() {
                    try store.setBoardNoticeAsked()
                    breakNotifier.settingChanged(enabled: true, turnedOn: true)
                    state.breakReminderStatus = breakNotifier.status
                }
                return
            }
            // Rankings from before the hourly fetch, or last week's on a Monday morning: wait for fresh ones.
            let cache = BoardsFiles(databaseURL: store.url).loadCache()
            guard let standing = BoardNotice.standing(cache: cache, now: Date()) else { return }
            try store.setBoardNoticeDay(day)
            let variety = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
            let body = BoardNotice.body(standing, org: BoardNotice.organisation(cache: cache, now: Date()), variety: variety)
            breakNotifier.postBoard(body: body + (BoardNotice.waitingNote(cache: cache).map { " " + $0 } ?? ""))
        } catch {
            fail("Could not prepare the board notification: \(error)")
        }
    }

    /// Opens the board's page in the browser, with this person's row marked. The address is the one
    /// in `boards.json`; the agent itself still makes no connection.
    private func openBoardPage() {
        guard let credentials = try? BoardsFiles(databaseURL: store.url).loadCredentials(),
              let server = try? Boards.serverAddress(credentials.server), var parts = URLComponents(string: Boards.site(for: server) + "/board") else {
            fail("Could not open the board: this Mac is not signed in to one.")
            return
        }
        parts.queryItems = [URLQueryItem(name: "period", value: "week")]
            + (credentials.handle.map { [URLQueryItem(name: "you", value: $0)] } ?? [])
        guard let url = parts.url, url.scheme == "https" || url.scheme == "http" else {
            fail("Could not open the board: its address is not a web address.")
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Away nudge

    /// The last key the nudge was posted about, so one quiet spell gets one nudge.
    private var awayNudgedFor: Date?

    /// Posts a nudge once the keyboard has been quiet for an hour. Only for someone signed in, with
    /// the nudge on, capture not paused, and macOS allowing notifications; it never asks for that itself.
    private func postAwayNudgeIfDue() {
        guard settings.awayNudge, onBoard, !settings.isPaused(), breakNotifier.status == "on",
              AwayNotice.isDue(now: Date(), lastKey: lastKeyAt, notifiedFor: awayNudgedFor) else { return }
        awayNudgedFor = lastKeyAt
        let cache = BoardsFiles(databaseURL: store.url).loadCache()
        let standing = BoardNotice.standing(cache: cache, now: Date())
        let now = Calendar.current.dateComponents([.day, .hour], from: Date())
        breakNotifier.postAway(body: AwayNotice.body(standing, org: BoardNotice.organisation(cache: cache, now: Date()), variety: (now.day ?? 0) + (now.hour ?? 0)))
    }

    // MARK: - Calls

    /// While any process records from the default microphone, typing is marked as during a call.
    /// Polled with housekeeping, so a call is noticed within one interval of starting or ending.
    private func pollMicrophone() {
        switch MicrophoneProbe.read() {
        case .inUse:
            engine.duringCall = true
            state.microphoneInUse = true
        case .idle:
            engine.duringCall = false
            state.microphoneInUse = false
        case .noInputDevice:
            engine.duringCall = false
            state.microphoneInUse = nil
        case .failed(let code):
            engine.duringCall = false
            state.microphoneInUse = nil
            fail("Could not ask macOS whether the microphone is in use (CoreAudio error \(code)). Typing is not being marked as during calls.")
        }
    }

    // MARK: - Secure input

    /// Reads who holds Secure Event Input and counts the time since the last poll as blind when
    /// capture would otherwise have been on at both ends of it.
    private func pollSecureInput() {
        let status = SecureInputProbe.read()
        blindTime.poll(
            now: ProcessInfo.processInfo.systemUptime, wall: Date(),
            // The lock screen holds secure input too, but nobody is working then: it is not blind time.
            blind: status.active && captureWanted && status.bundleID != "com.apple.loginwindow",
            holder: status.active ? status.holder : nil
        )
        guard status != secureInput else { return }
        secureInput = status
        state.secureInputActive = status.active
        state.secureInputHolder = status.active ? status.holder : nil
        writeState()
        onChange?()
    }

    // MARK: - Dictation

    /// A program sent a paste or typed for the person. With that app's recording just before it, this
    /// is a dictation: one more for the hour, with the seconds spent speaking. The tap delivers this
    /// only while capture is on, so nothing is counted in an excluded app or while paused.
    private func programInserted(by sender: pid_t) {
        let name: String
        if let known = senderNames[sender] {
            name = known
        } else {
            name = NSRunningApplication(processIdentifier: sender)?.bundleIdentifier ?? ""
            senderNames[sender] = name
        }
        guard !name.isEmpty, let found = dictation.textInserted(by: name, at: ProcessInfo.processInfo.systemUptime) else { return }
        saveVoiceFixes()
        lastDictationUptime = ProcessInfo.processInfo.systemUptime
        var clock = DayClock()
        let when = clock.dayHour(Date())
        lastDictationHour = when
        guard settings.countDictatedWords else {
            saveDictation(found, at: when, words: nil)
            return
        }
        // The app puts its text on the clipboard, sends the paste, and takes the text off again a
        // moment later. Looked at once in between, for how many words it holds, and let go.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            let words = NSPasteboard.general.string(forType: .string).map(VoiceInsights.wordCount)
            self?.saveDictation(found, at: when, words: words)
        }
    }

    // MARK: - Voice in Claude Duet

    /// A voice chat in Claude Duet sends no paste: the spoken words go into Duet's own chat. With
    /// the person's say-so (`countDuetVoice`) and the Accessibility permission, their own spoken
    /// messages there are looked at for how many words each holds. Nothing else is read: not a
    /// typed message's count, and not one element of the assistant's replies.
    private var duetCounter = DuetVoiceCounter()
    private var duetTimer: Timer?
    /// Looking stops at this uptime. Nil while Duet is recording.
    private var duetLookUntil: TimeInterval?
    private var duetLooking = false
    private let duetQueue = DispatchQueue(label: "flurry.duet-chat", qos: .utility)
    /// A spoken message lands in the chat a moment after the microphone goes off.
    private static let duetGrace: TimeInterval = 20

    private var duetVoiceStatus: String {
        guard settings.countDuetVoice else { return "off" }
        return DuetChatReader.allowed ? "on" : "needs Accessibility"
    }

    private func duetRecording(_ on: Bool) {
        duetLookUntil = on ? nil : ProcessInfo.processInfo.systemUptime + Self.duetGrace
        guard on, duetTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.lookAtDuet() }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        duetTimer = timer
    }

    private func lookAtDuet() {
        if let until = duetLookUntil, ProcessInfo.processInfo.systemUptime > until {
            duetTimer?.invalidate()
            duetTimer = nil
            return
        }
        // Off, or not allowed: Duet's window is not touched at all.
        guard settings.countDuetVoice, settings.consentedAt != nil, !duetLooking, DuetChatReader.allowed,
              let process = DuetChatReader.runningProcess() else { return }
        duetLooking = true
        duetQueue.async { [weak self] in
            let look = DuetChatReader.look(process: process)
            DispatchQueue.main.async {
                guard let self else { return }
                self.duetLooking = false
                if let look { self.tookDuetLook(look) }
            }
        }
    }

    private func tookDuetLook(_ look: DuetChatReader.Look) {
        let now = Date()
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        // Taken even while paused, so that what was said then is not counted later.
        let spoken = duetCounter.take(look.messages, minuteNow: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        let excluded = settings.rules.resolve(bundleID: DuetChatReader.bundleID) == .excluded
        guard !spoken.isEmpty, settings.countDuetVoice, !settings.isPaused(), !excluded else { return }
        var clock = DayClock()
        let when = clock.dayHour(now)
        do {
            // The person's own speaking pace, when a dictation app has given one; nil otherwise.
            let pace = VoiceInsights(totals: try store.voiceTotals(in: DayRange.last(VoiceInsights.typingSpeedDays)), typingSeconds: 0, typingWPM: nil).voiceWPM
            for words in spoken {
                try store.addDictation(day: when.day, hour: when.hour, seconds: DuetVoiceCounter.seconds(forWords: words, pace: pace), words: words)
            }
        } catch {
            fail("Could not save what was said in Claude Duet: \(error)")
        }
    }

    private var lastDictationUptime: TimeInterval?
    private var lastDictationHour: (day: String, hour: Int)?
    private var pendingVoiceFixes = 0

    private func saveDictation(_ found: DictationDetector.Dictation, at when: (day: String, hour: Int), words: Int?) {
        do {
            try store.addDictation(day: when.day, hour: when.hour, seconds: found.seconds, words: words)
        } catch {
            fail("Could not save a dictation: \(error)")
        }
    }

    /// A delete key pressed within half a minute of a dictation is a correction to what it typed.
    /// Only the key's kind and the time are looked at.
    private func noteVoiceFix(_ input: KeyInput) {
        guard let last = lastDictationUptime, input.keyCode == 51 || input.keyCode == 117,
              input.uptime >= last, input.uptime - last <= VoiceInsights.fixWindow else { return }
        pendingVoiceFixes += 1
    }

    /// Writes the corrections counted since the last dictation. Called before the next one is
    /// counted and with each housekeeping pass, so a write does not ride on every key.
    private func saveVoiceFixes() {
        guard pendingVoiceFixes > 0, let when = lastDictationHour else { return }
        do {
            try store.addVoiceFixes(day: when.day, hour: when.hour, count: pendingVoiceFixes)
            pendingVoiceFixes = 0
        } catch {
            fail("Could not save corrections after a dictation: \(error)")
        }
    }

    // MARK: - Keys

    private func received(_ input: KeyInput) {
        lastKeyAt = Date()
        noteVoiceFix(input)
        // Only the time of the event is passed on; a reminder is due at most once per threshold.
        if let minutes = breaks.key(at: input.uptime) { breakNotifier.post(minutes: minutes) }
        // The fatigue detector gets the time and the kind of key, never the key itself. It always
        // runs; the setting decides whether its report becomes a notification.
        if fatigue.key(at: input.uptime, Self.fatigueKey(input)), settings.fatigueNudges {
            breakNotifier.postFatigue()
        }
        let wasIdle = engine.liveBurst == nil
        engine.handle(input)
        guard engine.liveBurst != nil else { return }
        idleTimer?.fireDate = Date(timeIntervalSinceNow: engine.gapThreshold + 0.05)
        if wasIdle { onBurstStarted?() }
    }

    /// A held key counts once, when it went down: its repeats are neither typing nor corrections.
    private static func fatigueKey(_ input: KeyInput) -> FatigueDetector.Key {
        guard !input.isRepeat else { return .other }
        switch KeyKind.classify(input) {
        case .character: return .character
        case .backspace: return .backspace
        case .navigation, .shortcut, .ignored: return .other
        }
    }

    private func finishBurst() {
        idleTimer?.fireDate = .distantFuture
        engine.endBurst()
        flush()
        onChange?()
    }

    private func flush() {
        lastFlush = Date()
        let blind = blindTime.drain()
        for (key, seconds) in blind {
            do {
                try store.addBlindTime(day: key.day, hour: key.hour, holder: key.holder, seconds: seconds)
            } catch {
                fail("Could not save blind time (\(Int(seconds.rounded())) s lost): \(error)")
            }
        }
        let deltas = engine.drain()
        guard !deltas.isEmpty else { return }
        do {
            try store.save(deltas)
        } catch {
            // The counts for this interval are gone. Say so instead of hiding it.
            fail("Could not save typing stats (\(deltas.hourly.count) buckets lost): \(error)")
        }
        refreshToday()
        widgets.markDirty()
        writeWidgetSnapshot()
    }

    private func writeWidgetSnapshot() {
        if let problem = widgets.writeIfDue(store: store, settings: settings) { fail(problem) }
    }

    private func refreshToday() {
        do {
            today = try store.totals(in: .today())
        } catch {
            fail("Could not read today's stats: \(error)")
        }
    }

    // MARK: - State and login item

    private func fail(_ message: String) {
        if state.lastError != message {
            NSLog("Flurry: %@", message)
        }
        state.lastError = message
    }

    private func writeState(force: Bool = false) {
        state.eventsSeen = tap.eventsSeen
        state.eventsSynthetic = tap.eventsSynthetic
        guard force || state != lastWrittenState else { return }
        state.updatedAt = Date()
        do {
            try store.saveAgentState(state)
            lastWrittenState = state
        } catch {
            NSLog("Flurry: could not write agent state: %@", String(describing: error))
        }
    }

    private func applyLoginItem() {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else {
            state.loginItemStatus = "unavailable: not running from the app bundle"
            return
        }
        let service = SMAppService.mainApp
        do {
            if settings.launchAtLogin, service.status != .enabled {
                try service.register()
            } else if !settings.launchAtLogin, service.status == .enabled {
                try service.unregister()
            }
        } catch {
            fail("Could not change the login item: \(error.localizedDescription)")
        }
        switch service.status {
        case .enabled: state.loginItemStatus = "enabled"
        case .notRegistered: state.loginItemStatus = "off"
        case .requiresApproval: state.loginItemStatus = "needs approval in System Settings → General → Login Items"
        // What macOS reports for an app that has never registered a login item.
        case .notFound: state.loginItemStatus = "off (never turned on)"
        @unknown default: state.loginItemStatus = "unknown"
        }
    }
}
