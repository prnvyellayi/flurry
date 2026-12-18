import AppKit
import FlurryCore
import FlurryStore
import FlurryUI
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

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(rootView: MenuBarPanelView(model: panel, actions: actions))
        // The panel's height depends on its state; let the popover follow it while open.
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host

        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        refresh()
    }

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
        let string = NSAttributedString(string: " " + text, attributes: [.font: font])
        if item.button?.attributedTitle != string {
            item.button?.attributedTitle = string
        }
        // The mark's bars stand where the dot stood, in the mode's colour. Grey states use the
        // menu bar's own colour, so they read on any wallpaper.
        if dot != glyphColor {
            glyphColor = dot
            item.button?.image = Brand.menuBarGlyph(dot == .systemGray ? nil : dot)
            item.button?.imagePosition = .imageLeading
        }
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
