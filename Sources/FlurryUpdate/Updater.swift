import AppKit
import FlurryCore
import FlurryStore
import Foundation

/// How the updater talks to the agent. The real one signals only the pid the database names.
public protocol AgentControl {
    /// The agent's saved state, when its process is alive.
    func running() -> AgentState?
    /// Asks it to quit and waits up to `timeout`; true once it is gone.
    func quit(_ state: AgentState, timeout: TimeInterval) -> Bool
    /// Starts the app without bringing it to the front.
    func launch(app: URL)
    /// Waits for an agent of `version`, started after `since`, to write its state; nil on timeout.
    func waitForReport(version: String, since: Date, timeout: TimeInterval) -> AgentState?
}

public struct DatabaseAgentControl: AgentControl {
    public var databaseURL: URL
    public init(databaseURL: URL) { self.databaseURL = databaseURL }

    private func state() -> AgentState? { try? Store.agentState(inFileAt: databaseURL) }

    public func running() -> AgentState? {
        guard let s = state(), kill(s.pid, 0) == 0 else { return nil }
        return s
    }

    public func quit(_ state: AgentState, timeout: TimeInterval) -> Bool {
        NSRunningApplication(processIdentifier: state.pid)?.terminate()
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if kill(state.pid, 0) != 0 { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return kill(state.pid, 0) != 0
    }

    public func launch(app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "-n", app.path]
        try? p.run()
        p.waitUntilExit()
    }

    public func waitForReport(version: String, since: Date, timeout: TimeInterval) -> AgentState? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let s = state(), s.version == version, s.updatedAt >= since, kill(s.pid, 0) == 0 { return s }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }
}

public struct UpdateResult {
    public var from: String
    public var to: String
    public var backup: URL
    public var agentWasRunning: Bool
    /// Nil when no agent was there to ask.
    public var permissionBefore: Bool?
    public var permissionAfter: Bool?
    public var permissionDropped: Bool { permissionBefore == true && permissionAfter == false }
}

/// The failure of an update that was started. `rolledBack` says whether the old app is back in place.
public struct UpdateFailure: Error, CustomStringConvertible {
    public var message: String
    public var rolledBack: Bool
    public var description: String { message }
}

public final class Updater {
    public var paths: UpdatePaths
    public var appURL: URL
    public var databaseURL: URL
    public var runningVersion: String
    public var agent: AgentControl
    public var log: (String) -> Void = { _ in }
    /// With no agent to report in: runs the NEW app's CLI once so it opens the database. True if it did.
    public var postCheck: (URL) -> Bool
    /// (staged app, version the manifest names, allow the reduced check)
    public var trust: (URL, String, Bool) -> TrustCheck.Outcome
    /// Test hook, set from `FLURRY_UPDATE_TEST_FORCE_MISMATCH`: the after-update fingerprint is treated as losing data.
    public var forceMismatch = false
    public var quitTimeout: TimeInterval = 10
    public var reportTimeout: TimeInterval = 20

    public init(paths: UpdatePaths, appURL: URL, databaseURL: URL, runningVersion: String, agent: AgentControl,
                postCheck: @escaping (URL) -> Bool, trust: ((URL, String, Bool) -> TrustCheck.Outcome)? = nil) {
        self.paths = paths
        self.appURL = appURL
        self.databaseURL = databaseURL
        self.runningVersion = runningVersion
        self.agent = agent
        self.postCheck = postCheck
        self.trust = trust ?? { staged, version, reduced in
            TrustCheck.check(staged: staged, running: appURL, expectedVersion: version, allowReduced: reduced)
        }
    }

    /// `auto` requires the full trust check; a person's own `flurry update` may take the reduced one on an ad-hoc copy.
    public func install(manifest: UpdateManifest, stagedApp: URL, auto: Bool) throws -> UpdateResult {
        let fm = FileManager.default
        guard let new = AppVersion(manifest.version), let current = AppVersion(runningVersion), new > current else {
            throw UpdateError("Version \(manifest.version) is not newer than the running \(runningVersion); not installing.")
        }
        guard fm.fileExists(atPath: stagedApp.path) else { throw UpdateError("Nothing is staged at \(stagedApp.path). Run `flurry update` again.") }
        switch trust(stagedApp, manifest.version, !auto) {
        case .trusted, .reducedTrust: break
        case .cannotSelfUpdate: throw UpdateError("This copy cannot update itself automatically: it was installed before signed releases. Run `flurry update` by hand.")
        case .untrusted(let why): throw UpdateError("Refused: \(why). Nothing was changed.")
        }
        let parent = appURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path), fm.isDeletableFile(atPath: appURL.path) else {
            throw UpdateError("Flurry cannot replace \(appURL.path): its folder is not writable by you. Nothing was changed.",
                              fix: "Move Flurry.app to ~/Applications, or make \(parent.path) writable, then run `flurry update` again.")
        }

        // 1. Backup and fingerprints, before anything is touched.
        let backup = try makeBackup(version: manifest.version)
        let wasRunning = agent.running()
        let permissionBefore = wasRunning?.permissionGranted

        // 2. Stop the agent so it flushes and lets go of the database.
        if let state = wasRunning {
            log("Asking Flurry to quit")
            guard agent.quit(state, timeout: quitTimeout) else {
                throw UpdateError("Flurry (pid \(state.pid)) did not quit within \(Int(quitTimeout)) seconds. Nothing was changed; quit it from the menu bar and run `flurry update` again.")
            }
        }

        // 3. Swap.
        let swapStart = Date()
        let previous = paths.previousApp
        do {
            try fm.createDirectory(at: previous.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
            try fm.moveItem(at: appURL, to: previous)
        } catch {
            if let state = wasRunning { _ = state; agent.launch(app: appURL) }
            throw UpdateError("Could not move the old app aside: \(error.localizedDescription). Nothing was changed.")
        }
        do {
            try fm.moveItem(at: stagedApp, to: appURL)
        } catch {
            try? fm.moveItem(at: previous, to: appURL)
            if wasRunning != nil { agent.launch(app: appURL) }
            throw UpdateError("Could not move the new app into place: \(error.localizedDescription). The old app was put back.")
        }
        log("Swapped the app")

        // 4. The new version must come up.
        var permissionAfter: Bool?
        var up = false
        if wasRunning != nil {
            agent.launch(app: appURL)
            if let s = agent.waitForReport(version: manifest.version, since: swapStart, timeout: reportTimeout) {
                up = true
                permissionAfter = s.permissionGranted
            }
        } else {
            up = postCheck(appURL)
        }
        guard up else {
            throw rollBack(manifest: manifest, backup: backup, wasRunning: wasRunning != nil, restoreDatabase: false,
                           why: wasRunning != nil ? "the new version did not report in within \(Int(reportTimeout)) seconds"
                                                  : "the new version could not open the database")
        }

        // 5. The stats must all still be there.
        let verdict = verifyStats(backup: backup)
        if !verdict.isEmpty {
            throw rollBack(manifest: manifest, backup: backup, wasRunning: wasRunning != nil, restoreDatabase: true,
                           why: "the stats did not survive the update (\(verdict.prefix(3).joined(separator: "; ")))")
        }

        try? fm.removeItem(at: paths.staged(manifest.version))
        let result = UpdateResult(from: runningVersion, to: manifest.version, backup: backup, agentWasRunning: wasRunning != nil,
                                  permissionBefore: permissionBefore, permissionAfter: permissionAfter)
        try UpdateFiles.updateState(paths) {
            $0.installedVersion = manifest.version
            $0.installedAt = Date()
            $0.failedVersions.removeAll { $0 == manifest.version }
            $0.lastResult = "installed \(manifest.version)"
            $0.lastResultAt = Date()
            $0.permissionBefore = permissionBefore
            $0.permissionAfter = permissionAfter
            $0.permissionDropped = result.permissionDropped
            $0.notifiedProblem = nil
        }
        return result
    }

    // MARK: - Backup

    private func makeBackup(version: String) throws -> URL {
        let store: Store
        do { store = try Store(url: databaseURL) } catch {
            throw UpdateError("Could not open the database to back it up: \(error). Nothing was changed.")
        }
        let target = Backups.url(in: paths.backups, version: version, at: Date())
        var lastProblem = ""
        for attempt in 1...3 {
            if attempt > 1 { try? FileManager.default.removeItem(at: target) }
            let before = try store.fingerprint()
            try store.backUp(to: target)
            let after = try store.fingerprint()
            let copy = try Store.fingerprint(ofFileAt: target)
            // The agent may save between the three reads; the copy must equal the live data either side of it.
            if copy.differences(from: before).isEmpty || copy.differences(from: after).isEmpty {
                try Backups.rotate(in: paths.backups)
                return target
            }
            lastProblem = copy.differences(from: after).prefix(3).joined(separator: "; ")
        }
        try? FileManager.default.removeItem(at: target)
        throw UpdateError("The backup of your stats does not match the database (\(lastProblem)). Nothing was changed.")
    }

    /// Every figure in the live database must be at least what the backup holds, and no row of the backup may be missing.
    private func verifyStats(backup: URL) -> [String] {
        do {
            let backed = try Store.fingerprint(ofFileAt: backup)
            var problems = forceMismatch ? ["forced by the test hook"] : []
            problems += try Store.fingerprint(ofFileAt: databaseURL).losses(since: backed)
            problems += try Store.rowsMissing(from: databaseURL, comparedWith: backup)
            return problems
        } catch {
            return ["could not compare the stats: \(error)"]
        }
    }

    // MARK: - Roll back

    private func rollBack(manifest: UpdateManifest, backup: URL, wasRunning: Bool, restoreDatabase: Bool, why: String) -> UpdateFailure {
        let fm = FileManager.default
        var notes: [String] = []
        if let state = agent.running(), !agent.quit(state, timeout: quitTimeout) {
            notes.append("the new agent (pid \(state.pid)) would not quit")
        }
        do {
            let broken = appURL.deletingLastPathComponent().appendingPathComponent(".Flurry-failed-\(manifest.version).app")
            try? fm.removeItem(at: broken)
            try fm.moveItem(at: appURL, to: broken)
            try fm.moveItem(at: paths.previousApp, to: appURL)
            try? fm.removeItem(at: broken)
        } catch {
            notes.append("the old app could NOT be put back (\(error.localizedDescription)); it is at \(paths.previousApp.path)")
        }
        // An old build refuses a database a newer one has migrated, so the backup goes back too in that case.
        var restore = restoreDatabase
        if !restore, let was = try? Store.userVersion(ofFileAt: backup), let now = try? Store.userVersion(ofFileAt: databaseURL), now > was { restore = true }
        if restore {
            do { try Store.restore(backup: backup, over: databaseURL); notes.append("the stats were restored from \(backup.path)") }
            catch { notes.append("the stats could NOT be restored: \(error); the backup is \(backup.path)") }
        }
        if wasRunning { agent.launch(app: appURL) }
        let message = "UPDATE TO \(manifest.version) FAILED and was rolled back: \(why)." + (notes.isEmpty ? "" : " " + notes.joined(separator: "; ") + ".")
        _ = try? UpdateFiles.updateState(paths) {
            if !$0.failedVersions.contains(manifest.version) { $0.failedVersions.append(manifest.version) }
            $0.lastResult = message
            $0.lastResultAt = Date()
        }
        return UpdateFailure(message: message, rolledBack: true)
    }
}
