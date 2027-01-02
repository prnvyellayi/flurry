import AppKit
import Carbon
import FlurryCore
import FlurryStore
import FlurrySystem
import FlurryUI
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let openDashboard = Notification.Name("app.flurry.open-dashboard")
    static let showPanel = Notification.Name("app.flurry.show-panel")

    private var capture: CaptureController?
    private var statusItem: StatusItemController?
    private var hotKey: GlobalHotKey?
    private var panelHotKey: GlobalHotKey?
    private var dashboardWindow: NSWindow?
    private var dashboardModel: DashboardModel?
    private var setupWindow: NSWindow?
    private var setupModel: SetupModel?
    private var boardsSync: BoardsSync?
    private var updates: UpdateScheduler?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let capture: CaptureController
        do {
            capture = try CaptureController(store: Store())
        } catch {
            // Without the database nothing can work. Say why and stop, instead of running blind.
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Flurry can't open its database"
            alert.informativeText = "\(Store.defaultURL.path)\n\n\(error)"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.capture = capture

        let statusItem = StatusItemController(capture: capture)
        statusItem.onOpenDashboard = { [weak self] showStore in self?.showDashboard(section: showStore ? .store : .overview) }
        statusItem.onGrantPermission = { [weak self] in self?.showSetup() }
        self.statusItem = statusItem

        capture.onChange = { [weak self] in
            self?.statusItem?.refresh()
            self?.statusItem?.dataChanged()
            self?.permissionMayHaveChanged()
        }
        capture.onBurstStarted = { [weak statusItem] in statusItem?.burstStarted() }
        capture.onOpenDashboard = { [weak self] in self?.showDashboard(section: .overview) }
        capture.onOfferOpen = { [weak self] in self?.raiseOffers() }
        capture.start()
        boardsSync = BoardsSync(databaseURL: capture.store.url)
        boardsSync?.start()
        let updates = UpdateScheduler(capture: capture)
        updates.start()
        self.updates = updates
        statusItem.updateLines = { [weak updates] in updates?.panelLines() ?? PanelUpdateLines() }
        statusItem.onPanelOpened = { [weak updates] in updates?.panelOpened() }
        statusItem.onInstallUpdate = { [weak updates] in updates?.installNow() }

        // ⌃⌥⌘P pauses and resumes from anywhere.
        hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak statusItem] in
            statusItem?.togglePause()
        }
        if hotKey == nil {
            NSLog("Flurry: could not register the ⌃⌥⌘P pause hotkey; another app may own it")
        }
        // ⌃⌥⌘K opens the panel from anywhere: the way in when the menu bar is too full to show the item.
        panelHotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey | cmdKey), id: 2) { [weak self, weak statusItem] in
            guard let statusItem else { return }
            // With no item on screen there is nothing to hang the panel from; the dashboard opens instead.
            if statusItem.isOnScreen { statusItem.togglePanelFromHotKey() } else { self?.showDashboard(section: .overview) }
        }
        if panelHotKey == nil {
            NSLog("Flurry: could not register the ⌃⌥⌘K panel hotkey; another app may own it")
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Self.openDashboard, object: nil, queue: .main
        ) { [weak self] _ in self?.showDashboard(section: .overview) }
        DistributedNotificationCenter.default().addObserver(
            forName: Self.showPanel, object: nil, queue: .main
        ) { [weak self] _ in self?.statusItem?.showPanel() }

        let quiet = ProcessInfo.processInfo.environment["FLURRY_NO_ONBOARDING_WINDOW"] != nil
        if capture.settings.consentedAt == nil {
            if !quiet { showSetup() }
        } else if savedSetupStep() != nil {
            // Setup was under way when Flurry last quit (for example, to see the permission just granted): carry on there.
            if !quiet { showSetup() }
        } else if !capture.state.permissionGranted, ProcessInfo.processInfo.environment["FLURRY_NO_PERMISSION_REQUEST"] == nil {
            // Consent was given earlier (for example in `flurry setup`); ask macOS for the permission.
            // Setup restarts the agent while it waits for the switch, and those restarts do not ask again.
            capture.consentAndRequestPermission()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        capture?.shutdown()
    }

    /// Opening the app again (Finder, Spotlight) drops the menu-bar panel down. No window opens.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.showPanel()
        return false
    }

    // MARK: - Windows

    private func showDashboard(section: DashboardSection) {
        guard let capture else { return }
        // Rebuilt each time so it opens on the requested section with fresh numbers. Closing
        // releases the previous one through `windowWillClose`.
        dashboardWindow?.close()
        let model = DashboardModel(store: capture.store)
        dashboardModel = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.title = "Flurry"
        window.contentView = NSHostingView(rootView: DashboardView(model: model, section: section))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        dashboardWindow = window
        present(window)
    }

    /// The screen of the setup window reached before the last quit, if setup was left unfinished.
    private func savedSetupStep() -> Int? {
        do {
            return try capture?.store.setupStep()
        } catch {
            NSLog("Flurry: could not read the setup step: %@", String(describing: error))
            return nil
        }
    }

    /// The guided setup. An open window is brought forward, not rebuilt, so nothing the person has done is lost.
    /// One question at a time, and never one on top of another: a check that comes round while a
    /// question is still on screen does nothing, and the next question waits for a later check.
    private var asking = false
    private func raiseOffers() {
        guard let capture, !asking else { return }
        asking = true
        defer { asking = false }
        if WordCountOffer.appShouldAsk(capture.settings, setupOpen: setupWindow != nil) {
            offerWordCount()
        } else {
            offerDuetVoice()
        }
    }

    /// Word counting is off and nobody was asked: ask, once, with one press for yes. The question
    /// is closed before the window shows, so whatever happens to it, it is never asked twice.
    private func offerWordCount() {
        guard let capture else { return }
        capture.update { $0.wordCountOffered = Date() }
        let alert = NSAlert()
        alert.messageText = WordCountOffer.question
        alert.informativeText = WordCountOffer.explanation + "\n\n" + WordCountOffer.why + "\n\nmacOS may ask once whether Flurry may read what other apps paste. You can change this later on the dashboard's Voice page."
        alert.addButton(withTitle: WordCountOffer.yes)
        alert.addButton(withTitle: WordCountOffer.no)
        NSApp.activate(ignoringOtherApps: true)
        let yes = alert.runModal() == .alertFirstButtonReturn
        capture.update { WordCountOffer.answer(yes, &$0) }
    }

    /// Claude Duet is on this Mac and nobody was asked yet: ask, once, in a window of Flurry's own,
    /// with what it reads said before macOS is asked for anything. The question is closed before
    /// the window shows, so whatever happens to it, it is never asked twice.
    private func offerDuetVoice() {
        guard let capture, DuetOffer.appShouldAsk(capture.settings, duetInstalled: DuetChatReader.installed, setupOpen: setupWindow != nil) else { return }
        capture.update { $0.duetVoiceOffered = Date() }
        let alert = NSAlert()
        alert.messageText = DuetOffer.question
        alert.informativeText = DuetOffer.explanation + "\n\n" + DuetOffer.permission + "\n\nYou can change this later on the dashboard's Voice page, or with `flurry voice duet on` or `off`."
        alert.addButton(withTitle: "Count it")
        alert.addButton(withTitle: "Not now")
        NSApp.activate(ignoringOtherApps: true)
        let yes = alert.runModal() == .alertFirstButtonReturn
        capture.update { DuetOffer.answer(yes, &$0) }
    }

    private func showSetup() {
        guard let capture else { return }
        if let window = setupWindow {
            present(window)
            return
        }
        let model = SetupModel(
            databaseURL: capture.store.url,
            consented: capture.settings.consentedAt != nil,
            permissionGranted: capture.state.permissionGranted,
            savedStep: savedSetupStep(),
            editors: EditorInstall.installedEditors().map(\.name),
            extensionBundled: EditorInstall.bundledExtension(Bundle.main.bundleURL) != nil,
            actions: setupActions(capture)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.title = "Welcome to Flurry"
        window.contentView = NSHostingView(rootView: SetupView(model: model))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        setupWindow = window
        setupModel = model
        model.start()
        present(window)
    }

    private func setupActions(_ capture: CaptureController) -> SetupActions {
        var actions = SetupActions()
        actions.agree = { capture.update { if $0.consentedAt == nil { $0.consentedAt = Date() } } }
        actions.quit = { NSApp.terminate(nil) }
        actions.requestPermission = {
            // The one place macOS is asked, from the button on the permission screen, after the rules were agreed to.
            capture.consentAndRequestPermission()
            if !CGPreflightListenEventAccess() { NSWorkspace.shared.open(SystemProbes.inputMonitoringSettingsURL) }
        }
        actions.permissionGranted = { CGPreflightListenEventAccess() }
        actions.relaunch = { [weak self] in self?.relaunch() ?? "Flurry could not restart itself." }
        actions.askNotifications = { capture.update { $0.notificationAsk = Date() } }
        actions.wordOfferOpen = { WordCountOffer.isOpen(capture.settings) }
        actions.answerWords = { yes in capture.update { WordCountOffer.answer(yes, &$0) } }
        actions.duetOfferOpen = { DuetOffer.isOpen(capture.settings, duetInstalled: DuetChatReader.installed) }
        actions.answerDuet = { yes in capture.update { DuetOffer.answer(yes, &$0) } }
        actions.notificationStatus = { capture.state.breakReminderStatus }
        actions.currentGoalMinutes = {
            capture.settings.dailyGoal.flatMap { $0.kind == .activeMinutes ? $0.target : nil }
        }
        actions.applyGoal = { minutes in
            // A goal in words, set earlier from the terminal, is left alone unless the person picked minutes here.
            if minutes == nil, capture.settings.dailyGoal?.kind == .words { return nil }
            capture.update { $0.dailyGoal = minutes.map { DailyGoal(kind: .activeMinutes, target: $0) } }
            return nil
        }
        actions.applyLogin = { wanted in
            capture.update { $0.launchAtLogin = wanted }
            guard wanted else { return nil }
            let status = capture.state.loginItemStatus ?? "unknown"
            if status == "enabled" { return nil }
            if status.hasPrefix("needs approval") {
                return "Open at login is NOT on yet: macOS wants you to approve it in System Settings, General, Login Items."
            }
            return "Open at login is NOT on (macOS says: \(status)). You can change it in System Settings, General, Login Items."
        }
        let app = Bundle.main.bundleURL
        actions.installExtension = {
            guard let vsix = EditorInstall.bundledExtension(app) else { return [] }
            return EditorInstall.install(vsix: vsix).map { ($0.editor, $0.installed, $0.detail) }
        }
        actions.holdFirstMinute = { on in
            // What is typed in this window while the first minute is open is measured as prose; nothing else in it is.
            capture.update {
                if on {
                    $0.practiceHold = PracticeHold(until: Date().addingTimeInterval(PracticeHold.lifetime), bundleID: ModeRules.ownBundleID, countAs: "prose")
                } else if $0.practiceHold?.countAs != nil, $0.practiceHold?.bundleID?.lowercased() == ModeRules.ownBundleID {
                    $0.practiceHold = nil
                }
            }
        }
        let databaseURL = capture.store.url
        actions.runSync = { SyncTool.run($0, databaseURL: databaseURL, capture: true) }
        actions.saveStep = { step in
            do { try capture.store.setSetupStep(step) } catch { NSLog("Flurry: could not save the setup step: %@", String(describing: error)) }
        }
        actions.openDashboard = { [weak self] in
            self?.setupWindow?.close()
            self?.showDashboard(section: .overview)
        }
        actions.openBoard = { handle in
            let server = (try? BoardsFiles(databaseURL: databaseURL).loadCredentials())?.server ?? ""
            guard let url = SetupFlow.boardURL(server: server, handle: handle), url.scheme == "https" || url.scheme == "http" else {
                return "The board could not be opened: the address saved for it is not a web address."
            }
            NSWorkspace.shared.open(url)
            return nil
        }
        actions.close = { [weak self] in self?.setupWindow?.close() }
        return actions
    }

    /// Quits and opens Flurry again: macOS tells an app about a permission granted in System Settings only at
    /// its next start. A small helper waits for this process to go, then opens the app; the saved setup step
    /// brings the window back on the same screen. Returns what went wrong when the helper could not be started.
    private func relaunch() -> String? {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done; /usr/bin/open \"$0\"",
            Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier),
        ]
        do {
            try helper.run()
        } catch {
            return "Flurry could NOT restart itself: \(error.localizedDescription). Quit it from its menu-bar item and open it again from Applications; this window comes back on this screen."
        }
        NSApp.terminate(nil)
        return nil
    }

    private func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// A closed dashboard keeps nothing: the window, its hosting view and the model are let go.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === setupWindow {
            setupModel?.windowClosed()
            window.delegate = nil
            setupWindow = nil
            setupModel = nil
            DispatchQueue.main.async { window.contentView = nil }
            return
        }
        guard window === dashboardWindow else { return }
        window.delegate = nil
        dashboardWindow = nil
        dashboardModel = nil
        // The window is still closing. Hold it until this turn of the run loop is over, then drop
        // its view tree with it.
        DispatchQueue.main.async {
            window.contentView = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if (notification.object as? NSWindow) === setupWindow { setupModel?.windowKeyChanged(true) }
        dashboardModel?.reload()
    }

    func windowDidResignKey(_ notification: Notification) {
        if (notification.object as? NSWindow) === setupWindow { setupModel?.windowKeyChanged(false) }
    }

    private func permissionMayHaveChanged() {
        if dashboardWindow?.isVisible == true, dashboardModel?.agent?.permissionGranted != capture?.state.permissionGranted {
            dashboardModel?.reload()
        }
    }
}
