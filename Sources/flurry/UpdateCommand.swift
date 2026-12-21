import AppKit
import Foundation
import FlurryCore
import FlurryStore
import FlurryUpdate

// `flurry update`: look for a newer Flurry and install it. The CLI links no network code: it starts
// `flurry-sync update check|fetch` as a child, then verifies, backs up, swaps and checks with FlurryUpdate.

private let updateUsage = """
Usage: flurry update                 Check, show what changes, confirm, install
       flurry update check           Look for a newer version; install nothing
       flurry update status          Automatic updates on or off, versions, last check and result, backups kept
       flurry update on|off          Turn the automatic update on or off
       flurry update --auto          What the agent runs: no prompts, full trust check, quiet unless it fails
"""

private func appVersion(_ app: URL) -> String? {
    Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String
}

private func iso(_ date: Date?) -> Any { date.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull() }

private func runSync(_ command: String) throws {
    guard SyncTool.url != nil else {
        throw CLIError(message: "\(SyncTool.name) is missing: it should sit beside the flurry command. Updates cannot be fetched without it. Reinstall Flurry.")
    }
    let result = SyncTool.run(["update", command], databaseURL: Store.defaultURL, capture: true)
    guard result.status == 0 else {
        let reason = result.output.split(separator: "\n").first.map(String.init) ?? "no reason given"
        throw CLIError(message: "Update \(command) failed: \(reason)")
    }
}

private func stagedApp(_ paths: UpdatePaths, _ version: String) -> URL { paths.staged(version).appendingPathComponent("Flurry.app") }

private func makeUpdater(app: URL, version: String, paths: UpdatePaths) -> Updater {
    let environment = ProcessInfo.processInfo.environment
    let updater = Updater(
        paths: paths, appURL: app, databaseURL: Store.defaultURL, runningVersion: version,
        agent: DatabaseAgentControl(databaseURL: Store.defaultURL),
        postCheck: { newApp in
            // No agent to ask: the new build's own CLI opens the database once, which runs its migration.
            let process = Process()
            process.executableURL = newApp.appendingPathComponent("Contents/MacOS/flurry")
            process.arguments = ["update", "verify-open"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
    )
    updater.forceMismatch = environment["FLURRY_UPDATE_TEST_FORCE_MISMATCH"] == "1"
    updater.log = { if Term.styled { print(Term.dim($0)) } }
    return updater
}

func updateCommand() throws -> Int32 {
    // "Update now" in the menu-bar panel: an automatic run the person asked for, so a version that
    // failed before is tried again.
    let clicked = flag("--clicked")
    let auto = flag("--auto") || clicked
    let paths = UpdatePaths.current
    switch arguments.first {
    case "on", "off":
        let on = arguments[0] == "on"
        let store = try openStore(mustExist: false)
        try store.updateSettings { $0.autoUpdate = on }
        Store.notifySettingsChanged()
        if json { try emit(["auto_update": on]) } else {
            print(Term.ok(on ? "Automatic updates are on. Flurry asks flurry-boards.vercel.app every few hours; your stats are backed up first."
                             : "Automatic updates are off. Flurry no longer asks the website for new versions; `flurry update` still works."))
        }
        return 0
    case "status": return try updateStatus(paths)
    case "check": return try updateCheck(paths)
    case "verify-open":
        // Run by the old CLI after a swap when no agent was running: opening the store migrates it.
        _ = try Store()
        return 0
    case nil: return try updateInstall(paths, auto: auto, clicked: clicked)
    default: throw CLIError(message: updateUsage, code: 2)
    }
}

private func updateCheck(_ paths: UpdatePaths) throws -> Int32 {
    guard let app = locateApp(nil), let current = appVersion(app) else { throw CLIError(message: "Can't find Flurry.app, so its version is unknown.") }
    try runSync("check")
    guard let available = UpdateFiles.loadAvailable(paths) else { throw CLIError(message: "The update check left no usable answer.") }
    let newer = AppVersion(available.manifest.version).flatMap { v in AppVersion(current).map { v > $0 } } ?? false
    if json {
        try emit(["current": current, "available": available.manifest.version, "newer": newer, "notes": available.manifest.notes,
                  "rollout": available.manifest.rollout, "checked_at": iso(available.checkedAt)])
    } else if newer {
        print(Term.ok("\(current) → \(available.manifest.version) is available. Install it with `flurry update`."))
        if !available.manifest.notes.isEmpty { print(Term.dim(available.manifest.notes)) }
    } else {
        print(Term.ok("Flurry \(current) is up to date."))
    }
    return 0
}

private func updateStatus(_ paths: UpdatePaths) throws -> Int32 {
    let settings = (try? openStore(mustExist: false).loadSettings()) ?? UserSettings()
    let app = locateApp(nil)
    let current = app.flatMap(appVersion)
    let state = try UpdateFiles.loadState(paths)
    let available = UpdateFiles.loadAvailable(paths)
    let backups = Backups.list(in: paths.backups)
    let adHoc = app.flatMap { TrustCheck.isAdHoc(app: $0) }
    if json {
        try emit([
            "auto_update": settings.autoUpdate, "current": current ?? NSNull(), "available": available?.manifest.version ?? NSNull(),
            "rollout": available?.manifest.rollout ?? NSNull(), "last_check": iso(state.lastCheck ?? available?.checkedAt),
            "last_result": state.lastResult ?? NSNull(), "last_result_at": iso(state.lastResultAt),
            "installed_version": state.installedVersion ?? NSNull(), "installed_at": iso(state.installedAt),
            "failed_versions": state.failedVersions, "permission_dropped": state.permissionDropped,
            "ad_hoc_copy": adHoc ?? NSNull(), "backups": backups.map(\.lastPathComponent),
        ] as [String: Any])
        return 0
    }
    func row(_ label: String, _ value: String) { print(Term.styled ? Term.row(label, value, width: 13) : "\(label.padding(toLength: 13, withPad: " ", startingAt: 0))\(value)") }
    if Term.styled { print(Term.title("Updates")); print("") }
    row("Automatic", settings.autoUpdate ? "on" : "off")
    row("Current", current ?? "unknown")
    row("Available", available.map { $0.manifest.version + (AppVersion($0.manifest.version).flatMap { v in current.flatMap(AppVersion.init).map { v > $0 } } == true ? "" : " (not newer)") } ?? "unknown: no check yet")
    if let date = state.lastCheck ?? available?.checkedAt { row("Last check", date.formatted(date: .abbreviated, time: .shortened)) } else { row("Last check", "never") }
    row("Last result", state.lastResult ?? "none")
    if !state.failedVersions.isEmpty {
        row("Failed", state.failedVersions.joined(separator: ", ") + " (not retried automatically)")
        row("Report", "flurry feedback")
    }
    row("Backups", backups.isEmpty ? "none kept" : "\(backups.count) kept in \(paths.backups.path)")
    if adHoc == true { row("This copy", "ad-hoc signed: it cannot update itself automatically") }
    if state.permissionDropped { warnLoud("The last update dropped the Input Monitoring permission. Run `flurry setup`.") }
    return 0
}

/// Records a failure of an automatic run, so it is not retried and `flurry update status` says why.
private func recordFailure(_ paths: UpdatePaths, version: String?, _ message: String, markFailed: Bool) {
    _ = try? UpdateFiles.updateState(paths) {
        $0.lastResult = message
        $0.lastResultAt = Date()
        if markFailed, let version, !$0.failedVersions.contains(version) { $0.failedVersions.append(version) }
    }
}

private func updateInstall(_ paths: UpdatePaths, auto: Bool, clicked: Bool = false) throws -> Int32 {
    guard let app = locateApp(nil), let current = appVersion(app) else {
        throw CLIError(message: "Can't find Flurry.app, so there is nothing to update.")
    }
    // The agent has just checked; do not ask the website again within hours.
    if auto, let saved = UpdateFiles.loadAvailable(paths), Date().timeIntervalSince(saved.checkedAt) < 6 * 3600 {
    } else {
        do { try runSync("check") } catch let error as CLIError {
            if auto { recordFailure(paths, version: nil, error.message, markFailed: false) }
            throw error
        }
    }
    guard let available = UpdateFiles.loadAvailable(paths) else { throw CLIError(message: "The update check left no usable answer.") }
    let manifest = available.manifest
    let bucket = try UpdateFiles.bucket(paths)
    let failed = try UpdateFiles.loadState(paths).failedVersions
    switch UpdateDecision.evaluate(manifest: manifest, running: current, bucket: bucket, failed: clicked ? [] : failed, manual: !auto) {
    case .notNewer:
        if auto { recordFailure(paths, version: nil, "up to date (\(current))", markFailed: false); return 0 }
        if json { try emit(["updated": false, "current": current, "available": manifest.version]) } else { print(Term.ok("Flurry \(current) is up to date.")) }
        return 0
    case .osTooOld(let need):
        throw CLIError(message: "Flurry \(manifest.version) needs macOS \(need) or later; this Mac is older. Nothing was changed.")
    case .failedBefore:
        recordFailure(paths, version: nil, "\(manifest.version) failed before and is not retried automatically; `flurry update` retries it", markFailed: false)
        return 0
    case .notInRollout(let b, let rollout):
        recordFailure(paths, version: nil, "\(manifest.version) is not offered to this Mac yet (rollout \(rollout)%, this Mac's place is \(b))", markFailed: false)
        return 0
    case .eligible: break
    }

    let adHoc = TrustCheck.isAdHoc(app: app) != false
    if !auto {
        if Term.styled { print(Term.title("Update Flurry")); print("") }
        print("\(current) → \(manifest.version)")
        if !manifest.notes.isEmpty { print(Term.dim(manifest.notes)) }
        if adHoc {
            print(Term.caution("This copy was installed before signed releases. macOS will ask for Input Monitoring again after this update; later updates keep it."))
        }
        guard confirm("Install Flurry \(manifest.version)? Your stats are backed up first.") else { throw CLIError(message: "Nothing changed.") }
    }
    if !FileManager.default.fileExists(atPath: stagedApp(paths, manifest.version).path) {
        do { try runSync("fetch") } catch let error as CLIError {
            if auto { recordFailure(paths, version: manifest.version, error.message, markFailed: true) }
            throw error
        }
    }
    let updater = makeUpdater(app: app, version: current, paths: paths)
    do {
        let result = try updater.install(manifest: manifest, stagedApp: stagedApp(paths, manifest.version), auto: auto)
        if json {
            try emit(["updated": true, "from": result.from, "to": result.to, "backup": result.backup.path,
                      "permission_dropped": result.permissionDropped, "agent_was_running": result.agentWasRunning])
        } else if !auto || result.permissionDropped {
            print(Term.ok("Updated Flurry \(result.from) → \(result.to). Stats backed up to \(result.backup.path) and checked."))
            if !result.agentWasRunning { print(Term.dim("The agent was not running; open Flurry to start it.")) }
        }
        if result.permissionDropped {
            warnLoud("NOT measuring: the update dropped the Input Monitoring permission. Run `flurry setup`; help: \(Boards.publicAddress)/help/permission")
            return 1
        }
        return 0
    } catch let failure as UpdateFailure {
        throw CLIError(message: failure.message)
    } catch let error as UpdateError {
        if auto { recordFailure(paths, version: manifest.version, error.message, markFailed: true) }
        else { recordFailure(paths, version: nil, error.message, markFailed: false) }
        throw CLIError(message: error.message, fix: error.fix)
    }
}
