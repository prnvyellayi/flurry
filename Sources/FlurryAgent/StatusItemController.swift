import AppKit
import FlurryCore
import FlurryStore
import FlurryUI
import FlurryUpdate
import SwiftUI

/// The menu-bar item: live net WPM while typing, today's active time when idle, a dot in the mode's colour.
/// While another app's secure input hides the keys it reads "Blind" with a grey dot.
/// Clicking it drops down the panel; Flurry never needs a window on screen to be useful.
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let capture: CaptureController
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let panel = PanelModel()
    private var liveTimer: Timer?
    private var outsideClickMonitor: Any?

    var onOpenDashboard: ((_ showStore: Bool) -> Void)?
    var onGrantPermission: (() -> Void)?
    /// The update lines for the panel: a version waiting for `flurry update`, and the note after an update.
    var updateLines: () -> PanelUpdateLines = { PanelUpdateLines() }
    /// The panel was opened; "Update now" was pressed.
    var onPanelOpened: (() -> Void)?
    var onInstallUpdate: (() -> Void)?

    /// A burst must run this long before its speed is shown; earlier the number jumps around.
    private static let liveAfterSeconds = 2.0

    init(capture: CaptureController) {
        self.capture = capture
        super.init()

        var actions = PanelActions()
        actions.pause = { [weak self] in self?.pause() }
        actions.pauseForAnHour = { [weak self] in self?.pauseForAnHour() }
        actions.resume = { [weak self] in self?.resume() }
        actions.setUp = { [weak self] in self?.closePanel(); self?.onGrantPermission?() }
        actions.openDashboard = { [weak self] in self?.closePanel(); self?.onOpenDashboard?(false) }
        actions.openStore = { [weak self] in self?.closePanel(); self?.onOpenDashboard?(true) }
        actions.quit = { NSApp.terminate(nil) }
        actions.installUpdate = { [weak self] in self?.onInstallUpdate?(); self?.reloadPanelData() }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(rootView: MenuBarPanelView(model: panel, actions: actions))
        // The panel's height depends on its state; let the popover follow it while open.
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host

        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        // Named, so macOS remembers where the person dragged it (⌘-drag) across launches.
        item.autosaveName = "app.flurry.Flurry.status"
        refresh()

        // macOS hides items that do not fit a full menu bar, and tells nobody. Watch for it.
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // The item is not placed yet when this runs; look once the menu bar has settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.fitMenuBar() }
        reportVisibility(after: 8)
    }

    /// Tells `flurry status` whether the item is on show, once the menu bar has had time to settle
    /// (and to try the item at its narrowest).
    private func reportVisibility(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.capture.noteMenuBarItem(visible: self.isOnScreen)
        }
    }

    // MARK: - A full menu bar

    /// True while the item is drawn in the menu bar. False when macOS has pushed it off for want
    /// of room (or behind the notch): its window is then not visible.
    var isOnScreen: Bool {
        guard let window = item.button?.window else { return false }
        return window.occlusionState.contains(.visible)
    }

    /// When set, the item is the mark alone, with no number beside it: the narrowest it can be.
    private var compact = false

    @objc private func visibilityChanged(_ notification: Notification) {
        guard (notification.object as? NSWindow) === item.button?.window else { return }
        fitMenuBar()
        reportVisibility(after: 4)
    }

    @objc private func screensChanged() {
        // Another display or resolution may have room for the full item: try it again.
        guard compact else { return }
        compact = false
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.fitMenuBar() }
    }

    /// Shrinks the item to the mark alone if the full one does not fit. It stays small until the
    /// screens change, so it cannot flip back and forth.
    private func fitMenuBar() {
        guard !compact, !isOnScreen else { return }
        compact = true
        refresh()
        NSLog("Flurry: the menu bar is full, so the item is shown without its number. ⌃⌥⌘K opens the panel.")
    }

    /// The panel hotkey: the same as a click on the item.
    func togglePanelFromHotKey() { togglePanel() }

    /// Starts the twice-a-second live readout. It stops itself when the burst ends.
    func burstStarted() {
        guard liveTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        liveTimer = timer
    }

    func refresh() {
        if capture.liveBurst == nil {
            liveTimer?.invalidate()
            liveTimer = nil
        }
        let (dot, text) = title()
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let string = NSAttributedString(string: compact ? "" : " " + text, attributes: [.font: font])
        item.button?.toolTip = compact ? "Flurry: \(text)" : nil
        if item.button?.attributedTitle != string {
            item.button?.attributedTitle = string
        }
        // The mark's bars stand where the dot stood, in the mode's colour. Grey states use the
        // menu bar's own colour, so they read on any wallpaper.
        if dot != glyphColor {
            glyphColor = dot
            item.button?.image = Brand.menuBarGlyph(dot == .systemGray ? nil : dot)
        }
        item.button?.imagePosition = compact ? .imageOnly : .imageLeading
        if popover.isShown { refreshPanelLive() }
    }

    private var glyphColor: NSColor?

    private func title() -> (NSColor, String) {
        let state = capture.state
        if capture.settings.consentedAt == nil { return (.systemGray, "Set up") }
        if !state.permissionGranted { return (.systemOrange, "Needs permission") }
        if state.paused { return (.systemGray, "Paused") }
        if capture.isBlind { return (.systemGray, "Blind") }
        let dot = capture.currentMode.map { Self.color($0.id) } ?? NSColor.systemGray
        if let burst = capture.liveBurst, burst.duration >= Self.liveAfterSeconds, burst.words > 0, !burst.isCode {
            return (dot, "\(Format.wpm(burst.netWPM)) wpm")
        }
        return (dot, Format.duration(capture.today.activeSeconds))
    }

    static func color(_ modeID: String) -> NSColor {
        switch modeID {
        case "prose": return NSColor(srgbRed: 0x3B / 255, green: 0x82 / 255, blue: 0xF6 / 255, alpha: 1)
        case "coding": return NSColor(srgbRed: 0xB4 / 255, green: 0x4B / 255, blue: 0xD8 / 255, alpha: 1)
        case "terminal": return NSColor(srgbRed: 0x3F / 255, green: 0xA7 / 255, blue: 0x5B / 255, alpha: 1)
        case "prompting": return NSColor(srgbRed: 0x6D / 255, green: 0x5B / 255, blue: 0xE8 / 255, alpha: 1)
        case "chat": return NSColor(srgbRed: 0xE8 / 255, green: 0x86 / 255, blue: 0x3A / 255, alpha: 1)
        case "browser": return NSColor(srgbRed: 0x1F / 255, green: 0xA6 / 255, blue: 0xB8 / 255, alpha: 1)
        case "other": return .systemGray
        default: return .systemPink
        }
    }

    // MARK: - Panel

    @objc private func togglePanel() {
        popover.isShown ? closePanel() : showPanel()
    }

    /// Drops the panel down from the menu-bar item. Flurry is not brought to the front, so the
    /// app being measured stays the active one.
    func showPanel() {
        guard let button = item.button, !popover.isShown else { return }
        onPanelOpened?()
        reloadPanelData()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // A click anywhere else closes it, as a menu would.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closePanel()
        }
    }

    func closePanel() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    /// Saved numbers changed: refresh the panel if it is on screen.
    func dataChanged() {
        if popover.isShown { reloadPanelData() }
    }

    /// "#2 of 5 on the voice board this week", from the rankings last fetched; nil when there is no place to name.
    static func voiceRank(_ cache: BoardsCache?) -> String? {
        guard let cache, !cache.hidden, cache.week == Boards.week(of: Date()) else { return nil }
        var parts: [String] = []
        for board in cache.boards {
            guard let view = board.view(week: cache.week, mode: "all", metric: Boards.voiceMetric), view.you.ranked, let rank = view.you.rank else { continue }
            let of = view.rows.count > 1 ? " of \(view.rows.count)" : ""
            parts.append(board.code == Boards.globalBoard ? "#\(rank)\(of) worldwide" : "#\(rank)\(of) at \(board.name)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ") + " on the voice board this week, by time saved"
    }

    /// Reads today's figures from the store. Called when the panel opens and after each save, not on every tick.
    func reloadPanelData() {
        let store = capture.store
        let range = DayRange.today()
        var snapshot = panel.snapshot
        do {
            snapshot.today = try store.totals(in: range)
            snapshot.byMode = try store.totalsByMode(in: range)
                .map { (mode: capture.settings.rules.mode(id: $0.key) ?? Mode(id: $0.key, name: $0.key.capitalized, wordRule: .dictionary), totals: $0.value) }
                .filter { $0.totals.activeSeconds >= 1 }
                .sorted { $0.totals.activeSeconds > $1.totals.activeSeconds }
            snapshot.byHour = try store.totalsByHour(in: range)
            snapshot.blindSeconds = try store.blindSeconds(in: range)
            snapshot.voice = try store.voiceTotals(in: range)
            snapshot.voiceByHour = try store.voiceByHour(in: range)
            // Today's dictations against the month's typing speed: one day of typing is too little to compare with.
            let month = try store.totalsByMode(in: .last(VoiceInsights.typingSpeedDays))
                .map { (mode: capture.settings.rules.mode(id: $0.key) ?? Mode(id: $0.key, name: $0.key.capitalized, wordRule: .dictionary), totals: $0.value) }
            snapshot.voiceInsights = VoiceInsights(
                totals: snapshot.voice, typingSeconds: snapshot.today.activeSeconds,
                typingWPM: month.splitByRule().sentences.netWPM, days: snapshot.voice.dictations > 0 ? 1 : 0
            )
            snapshot.voiceRank = Self.voiceRank(BoardsFiles(databaseURL: store.url).loadCache())
            snapshot.goal = try store.goalStatus(settings: capture.settings)
        } catch {
            snapshot.notes = ["Could not read today's numbers: \(error)"]
        }
        panel.snapshot = snapshot
        refreshPanelLive()
    }

    /// The parts that change while typing: status and the live burst.
    private func refreshPanelLive() {
        var snapshot = panel.snapshot
        snapshot.status = panelStatus()
        if let burst = capture.liveBurst, burst.duration >= Self.liveAfterSeconds, burst.words > 0, !burst.isCode {
            snapshot.live = burst
        } else {
            snapshot.live = nil
        }
        var notes: [String] = []
        if capture.state.composingInputSource { notes.append("A composing input method is on: speed is counted from keystrokes, words are not.") }
        if let error = capture.state.lastError { notes.append(error) }
        snapshot.notes = notes
        let lines = updateLines()
        snapshot.updateAvailable = lines.available
        snapshot.updatedNote = lines.updated
        snapshot.updateButton = lines.button
        snapshot.updating = lines.updating
        snapshot.permissionDroppedByUpdate = (try? UpdateFiles.loadState(UpdatePaths.current))?.permissionDropped == true
        panel.snapshot = snapshot
    }

    private func panelStatus() -> PanelSnapshot.Status {
        let state = capture.state
        if capture.settings.consentedAt == nil { return .notSetUp }
        if !state.permissionGranted { return .needsPermission }
        if state.paused { return .paused(until: capture.settings.pauseEnds) }
        // While Flurry's own panel or window is in front, describe the app the person was working in.
        let app = capture.workApp
        if capture.secureInput.active, case .mode = app.resolution {
            return .blind(holder: capture.secureInput.appName ?? capture.secureInput.bundleID ?? "An app")
        }
        switch app.resolution {
        case .excluded: return .excluded(app: app.name ?? "This app")
        case .mode(let mode): return .capturing(mode: mode, app: app.name)
        }
    }

    func pause() { capture.update { $0.pause(for: nil) } }
    func pauseForAnHour() { capture.update { $0.pause(for: 3600) } }
    func resume() { capture.update { $0.resume() } }

    func togglePause() {
        if capture.settings.isPaused() { resume() } else { pause() }
    }
}
