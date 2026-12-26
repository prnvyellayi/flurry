import AppKit
import FlurryCore
import FlurryStore
import FlurryUpdate
import UserNotifications

/// Finds, fetches and verifies updates for the agent, and hands the install to `flurry update --auto`.
/// This process links no network code: the check and the download are `flurry-sync` child processes.
///
/// Five minutes after launch, then about every 4 hours (plus or minus 20 minutes), and when the panel
/// is opened (at most every half hour): when `autoUpdate` is on,
/// check; if a newer version exists, this Mac is in its rollout, the version has not failed before and
/// macOS is new enough, fetch and verify it. Once it is staged and trusted, wait until there has been no
/// key event for five minutes, then start `flurry update --auto` in a session of its own, so it outlives this agent.
/// The next check is a wall-clock time looked at by the 30-second poll, not a long timer: a timer's
/// countdown can stand still while the Mac sleeps, and a laptop that sleeps most of the day would then
/// go days between checks. A check that could not reach the site is tried again after half an hour.
/// Main thread only, except for the work sent to its queue.
final class UpdateScheduler {
    static let firstDelay: TimeInterval = 300
    static let interval: TimeInterval = 4 * 3600
    static let jitter: TimeInterval = 20 * 60
    static let retryAfterFailure: TimeInterval = 30 * 60
    /// Opening the panel looks for a newer version, but not more often than this.
    static let panelCheckGap: TimeInterval = 30 * 60
    static let idleNeeded: TimeInterval = 300

    private let capture: CaptureController
    private let queue = DispatchQueue(label: "app.flurry.update", qos: .utility)
    private var nextCheck = Date.distantFuture
    private var pollTimer: Timer?
    private var busy = false
    private var lastCheckStarted = Date.distantPast
    private var readyVersion: String?
    private var spawned = false
    private var spawnedAt = Date.distantPast
    /// An install that has not replaced this agent after this long did not happen; its reason is in the update state.
    static let installPatience: TimeInterval = 180
    private let notifier = UpdateNotifier()

    init(capture: CaptureController) {
        self.capture = capture
    }

    private var runningVersion: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }
    private var appURL: URL? { Bundle.main.bundlePath.hasSuffix(".app") ? Bundle.main.bundleURL : nil }

    func start() {
        // Outside an app bundle there is nothing to update.
        guard appURL != nil, runningVersion != nil else { return }
        nextCheck = Date().addingTimeInterval(Self.firstDelay)
        let poll = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.poll() }
        poll.tolerance = 5
        RunLoop.main.add(poll, forMode: .common)
        pollTimer = poll
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.poll() }
    }

    private func check() {
        guard capture.settings.autoUpdate, !busy, !spawned, let running = runningVersion, let app = appURL else { return }
        busy = true
        lastCheckStarted = Date()
        let databaseURL = capture.store.url
        let paths = UpdatePaths.current
        queue.async { [weak self] in
            var ready: String?
            var unreachable = false
            defer {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.busy = false
                    self.readyVersion = ready
                    // The panel may be open and waiting for this answer.
                    self.capture.onChange?()
                    if unreachable { self.nextCheck = min(self.nextCheck, Date().addingTimeInterval(Self.retryAfterFailure)) }
                }
            }
            func fail(_ message: String, version: String? = nil) {
                NSLog("Flurry: automatic update: %@", message)
                _ = try? UpdateFiles.updateState(paths) {
                    $0.lastResult = message
                    $0.lastResultAt = Date()
                    if let version, !$0.failedVersions.contains(version) { $0.failedVersions.append(version) }
                }
            }
            let checked = SyncTool.run(["update", "check"], databaseURL: databaseURL, capture: true)
            guard checked.status == 0, let available = UpdateFiles.loadAvailable(paths) else {
                unreachable = true
                fail("the check for a newer version failed: \(checked.output.split(separator: "\n").first.map(String.init) ?? "no reason given")")
                return
            }
            let manifest = available.manifest
            guard let bucket = try? UpdateFiles.bucket(paths), let state = try? UpdateFiles.loadState(paths) else { return }
            guard UpdateDecision.evaluate(manifest: manifest, running: running, bucket: bucket, failed: state.failedVersions, manual: false) == .eligible else { return }
            // An ad-hoc copy can never satisfy its own requirement: say so quietly in the panel instead of downloading.
            guard TrustCheck.isAdHoc(app: app) == false else { return }
            let staged = paths.staged(manifest.version).appendingPathComponent("Flurry.app")
            if !FileManager.default.fileExists(atPath: staged.path) {
                let fetched = SyncTool.run(["update", "fetch"], databaseURL: databaseURL, capture: true)
                guard fetched.status == 0 else {
                    unreachable = true
                    fail("fetching \(manifest.version) failed: \(fetched.output.split(separator: "\n").first.map(String.init) ?? "no reason given")")
                    return
                }
            }
            switch TrustCheck.check(staged: staged, running: app, expectedVersion: manifest.version, allowReduced: false) {
            case .trusted: ready = manifest.version
            case .reducedTrust, .cannotSelfUpdate: return
            case .untrusted(let why):
                try? FileManager.default.removeItem(at: paths.staged(manifest.version))
                fail("\(manifest.version) was refused: \(why)", version: manifest.version)
            }
        }
    }

    /// Every 30 seconds: start the install once the keyboard has been quiet, notify, and clear a permission warning that no longer holds.
    private func poll() {
        let paths = UpdatePaths.current
        // Still here long after an install was started: it failed or was refused. Let the panel offer it again.
        if spawned, Date().timeIntervalSince(spawnedAt) >= Self.installPatience { spawned = false }
        if Date() >= nextCheck {
            nextCheck = Date().addingTimeInterval(Self.interval + .random(in: -Self.jitter...Self.jitter))
            check()
        }
        if let version = readyVersion, !spawned, capture.settings.autoUpdate, capture.secondsSinceLastKey >= Self.idleNeeded {
            spawned = true
            spawnedAt = Date()
            readyVersion = nil
            if !startInstall() {
                spawned = false
                NSLog("Flurry: could not start `flurry update --auto` for %@", version)
            }
        }
        if capture.state.permissionGranted, (try? UpdateFiles.loadState(paths))?.permissionDropped == true {
            _ = try? UpdateFiles.updateState(paths) { $0.permissionDropped = false }
        }
        if let running = runningVersion { notifier.postIfNeeded(paths: paths, running: running, permissionGranted: capture.state.permissionGranted) }
        capture.onChange?()
    }

    private func startInstall(clicked: Bool = false) -> Bool {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/flurry").path
        guard FileManager.default.isExecutableFile(atPath: tool) else { return false }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // A session of its own: the update quits this agent, and must not go down with it.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var pid: pid_t = 0
        let arguments = [tool, "update", clicked ? "--clicked" : "--auto"]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        return posix_spawn(&pid, tool, &actions, &attributes, argv, environ) == 0
    }

    // MARK: - The panel

    /// What the menu-bar panel says about updates: a quiet line when a newer version cannot install by itself,
    /// and a note for the rest of the day after one did.
    func panelLines() -> PanelUpdateLines {
        let paths = UpdatePaths.current
        guard let running = runningVersion, let app = appURL, let state = try? UpdateFiles.loadState(paths) else { return PanelUpdateLines() }
        var updated: String?
        if state.installedVersion == running, let at = state.installedAt, Calendar.current.isDateInToday(at) { updated = "Flurry updated to \(running)." }
        var available: String?
        if let offer = UpdateFiles.loadAvailable(paths)?.manifest, let new = AppVersion(offer.version), let current = AppVersion(running), new > current,
           let bucket = try? UpdateFiles.bucket(paths), bucket <= offer.rollout {
            // A release-signed copy can install it from here, with a click; an ad-hoc one needs the command.
            if TrustCheck.isAdHoc(app: app) == false {
                return PanelUpdateLines(available: nil, updated: updated, button: offer.version, updating: spawned)
            }
            available = "Version \(offer.version) is available · flurry update"
        }
        return PanelUpdateLines(available: available, updated: updated)
    }

    // MARK: - From the panel

    /// The panel was opened: look for a newer version now, unless that was done in the last half hour.
    /// Nothing is asked when automatic updates are off.
    func panelOpened() {
        guard capture.settings.autoUpdate, !busy, !spawned, Date().timeIntervalSince(lastCheckStarted) >= Self.panelCheckGap else { return }
        nextCheck = Date().addingTimeInterval(Self.interval + .random(in: -Self.jitter...Self.jitter))
        check()
    }

    /// "Update now" in the panel: install without waiting for the keyboard to go quiet. The same
    /// backup, trust check and stats comparison as an automatic update; a version that failed before is tried again.
    func installNow() {
        guard !spawned else { return }
        spawned = true
        spawnedAt = Date()
        readyVersion = nil
        if !startInstall(clicked: true) {
            spawned = false
            NSLog("Flurry: could not start `flurry update --clicked`")
        }
        capture.onChange?()
    }
}

/// What the menu-bar panel says about updates.
struct PanelUpdateLines {
    /// A newer version this copy cannot install by itself, with the command that does.
    var available: String?
    /// "Flurry updated to X", for the rest of the day after an update.
    var updated: String?
    /// A newer version the panel can install with a click.
    var button: String?
    /// That install has been started.
    var updating = false
}

/// Posts the update notifications. It never asks macOS for permission to notify: it only posts when
/// notifications are already allowed, and says nothing otherwise. Each is posted once.
final class UpdateNotifier {
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else { return nil }
        return UNUserNotificationCenter.current()
    }

    func postIfNeeded(paths: UpdatePaths, running: String, permissionGranted: Bool) {
        guard let state = try? UpdateFiles.loadState(paths) else { return }
        var notices: [(id: String, key: String, title: String, body: String)] = []
        if state.installedVersion == running, state.notifiedInstalled != running {
            // What is new comes from the notes published with this version, kept from the check that found it.
            let text = UpdateNotice.text(running: running, available: UpdateFiles.loadAvailable(paths)?.manifest)
            notices.append(("app.flurry.updated", running, text.title, text.body))
        }
        if state.permissionDropped, !permissionGranted, state.notifiedProblem != "permission-\(running)" {
            notices.append(("app.flurry.update-problem", "permission-\(running)", "Flurry stopped measuring",
                            "The update dropped the Input Monitoring permission. Run `flurry setup`."))
        }
        if let result = state.lastResult, result.hasPrefix("UPDATE TO"), let at = state.lastResultAt, state.notifiedProblem != "failed-\(at.timeIntervalSince1970)" {
            notices.append(("app.flurry.update-problem", "failed-\(at.timeIntervalSince1970)", "Flurry update failed", String(result.prefix(180))))
        }
        guard let notice = notices.first, let center else { return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)) { error in
                guard error == nil else { return }
                _ = try? UpdateFiles.updateState(paths) {
                    if notice.id == "app.flurry.updated" { $0.notifiedInstalled = notice.key } else { $0.notifiedProblem = notice.key }
                }
            }
        }
    }
}
