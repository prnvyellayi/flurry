import XCTest
import FlurryCore
@testable import FlurryStore
@testable import FlurryUpdate

private let goodManifest: [String: Any] = [
    "version": "0.2.0", "build": 11, "sha256": String(repeating: "ab", count: 32), "size": 7_000_000,
    "path": "/download/Flurry.zip", "rollout": 100, "minimum_os": "14.0", "notes": "Faster.", "published": "2026-12-20",
]

final class VersionAndManifestTests: XCTestCase {
    func testVersionCompare() {
        XCTAssertTrue(AppVersion("0.1.9")! < AppVersion("0.2.0")!)
        XCTAssertTrue(AppVersion("0.9")! < AppVersion("0.10")!)
        XCTAssertEqual(AppVersion("0.2")!, AppVersion("0.2.0")!)
        XCTAssertFalse(AppVersion("0.2.0")! < AppVersion("0.2")!)
        for bad in ["1", "", "1.", "a.b", "1.2.3.4.5", "1..2", "1.2-beta", "1.2.3 ", "1234567.1", "-1.2"] { XCTAssertNil(AppVersion(bad), bad) }
    }

    func testAGoodManifestParses() throws {
        let data = try JSONSerialization.data(withJSONObject: goodManifest)
        let m = try UpdateManifest.parse(data)
        XCTAssertEqual(m.version, "0.2.0")
        XCTAssertEqual(m.rollout, 100)
    }

    private func refuses(_ change: (inout [String: Any]) -> Void, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        var object = goodManifest
        change(&object)
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try UpdateManifest.parse(data), label, file: file, line: line)
    }

    func testHostileManifestsAreRefused() throws {
        try refuses({ $0["version"] = 2 }, "version not a string")
        try refuses({ $0["version"] = "2" }, "version format")
        try refuses({ $0["build"] = "11" }, "build as text")
        try refuses({ $0["build"] = true }, "build as bool")
        try refuses({ $0["sha256"] = "abc" }, "short hash")
        try refuses({ $0["sha256"] = String(repeating: "zz", count: 32) }, "non-hex hash")
        try refuses({ $0["size"] = 0 }, "zero size")
        try refuses({ $0["size"] = 300 * 1024 * 1024 }, "huge size")
        try refuses({ $0["size"] = 1.5 }, "fractional size")
        try refuses({ $0["path"] = "https://evil.example/download/Flurry.zip" }, "other host")
        try refuses({ $0["path"] = "//evil.example/download/Flurry.zip" }, "scheme-relative")
        try refuses({ $0["path"] = "/download/../etc/passwd" }, "dotdot")
        try refuses({ $0["path"] = "/other/Flurry.zip" }, "not download")
        try refuses({ $0["path"] = "/download/Flurry.zip?x=1" }, "query")
        try refuses({ $0["path"] = "/download/%2e%2e/x" }, "percent")
        try refuses({ $0["rollout"] = 101 }, "rollout high")
        try refuses({ $0["rollout"] = -1 }, "rollout low")
        try refuses({ $0["rollout"] = "50" }, "rollout text")
        try refuses({ $0["minimum_os"] = "new" }, "os")
        try refuses({ $0["published"] = "yesterday" }, "date")
        try refuses({ $0["notes"] = String(repeating: "x", count: 301) }, "notes long")
        try refuses({ $0.removeValue(forKey: "sha256") }, "missing field")
        XCTAssertThrowsError(try UpdateManifest.parse(Data("[]".utf8)))
        XCTAssertThrowsError(try UpdateManifest.parse(Data("nope".utf8)))
        XCTAssertThrowsError(try UpdateManifest.parse(Data(repeating: 0x20, count: 70_000)))
    }

    func testTheNoticeAfterAnUpdateSaysWhatIsNew() {
        func manifest(_ version: String, _ notes: String) -> UpdateManifest {
            UpdateManifest(version: version, build: 30, sha256: String(repeating: "a", count: 64), size: 10, path: "/download/Flurry.zip",
                           rollout: 100, minimumOS: "14.0", notes: notes, published: "2026-12-26")
        }
        let told = UpdateNotice.text(running: "0.2.20", available: manifest("0.2.20", "Your organisation has its own board.  See it with flurry board."))
        XCTAssertEqual(told.title, "New in Flurry 0.2.20")
        XCTAssertEqual(told.body, "Your organisation has its own board. See it with flurry board.")
        // Notes for another version, no notes, or no manifest: only that it happened.
        for other in [manifest("0.2.21", "Something newer."), manifest("0.2.20", "  "), nil] {
            let plain = UpdateNotice.text(running: "0.2.20", available: other)
            XCTAssertEqual(plain.title, "Flurry updated to 0.2.20")
            XCTAssertEqual(plain.body, "Your stats were backed up first.")
        }
        let long = UpdateNotice.text(running: "0.2.20", available: manifest("0.2.20", String(repeating: "word ", count: 59)))
        XCTAssertLessThanOrEqual(long.body.count, UpdateNotice.bodyLimit + 1)
        XCTAssertTrue(long.body.hasSuffix("word…"), long.body)
    }

    func testNotesLoseControlCharacters() throws {
        var object = goodManifest
        object["notes"] = "one\nline\u{1B}[31m"
        let m = try UpdateManifest.parse(try JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(m.notes.contains("\n"))
        XCTAssertFalse(m.notes.contains("\u{1B}"))
    }

    func testDecision() throws {
        let m = try UpdateManifest.validate(goodManifest)
        let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)
        XCTAssertEqual(UpdateDecision.evaluate(manifest: m, running: "0.1.9", bucket: 50, failed: [], os: os, manual: false), .eligible)
        XCTAssertEqual(UpdateDecision.evaluate(manifest: m, running: "0.2.0", bucket: 1, failed: [], os: os, manual: true), .notNewer)
        XCTAssertEqual(UpdateDecision.evaluate(manifest: m, running: "0.3.0", bucket: 1, failed: [], os: os, manual: true), .notNewer)
        var zero = m
        zero.rollout = 0
        XCTAssertEqual(UpdateDecision.evaluate(manifest: zero, running: "0.1.9", bucket: 1, failed: [], os: os, manual: false), .notInRollout(bucket: 1, rollout: 0))
        XCTAssertEqual(UpdateDecision.evaluate(manifest: zero, running: "0.1.9", bucket: 1, failed: [], os: os, manual: true), .eligible)
        XCTAssertEqual(UpdateDecision.evaluate(manifest: m, running: "0.1.9", bucket: 1, failed: ["0.2.0"], os: os, manual: false), .failedBefore)
        XCTAssertEqual(UpdateDecision.evaluate(manifest: m, running: "0.1.9", bucket: 1, failed: ["0.2.0"], os: os, manual: true), .eligible)
        var old = m
        old.minimumOS = "99.0"
        XCTAssertEqual(UpdateDecision.evaluate(manifest: old, running: "0.1.9", bucket: 1, failed: [], os: os, manual: true), .osTooOld("99.0"))
        var half = m
        half.rollout = 40
        XCTAssertEqual(UpdateDecision.evaluate(manifest: half, running: "0.1.9", bucket: 40, failed: [], os: os, manual: false), .eligible)
        XCTAssertEqual(UpdateDecision.evaluate(manifest: half, running: "0.1.9", bucket: 41, failed: [], os: os, manual: false), .notInRollout(bucket: 41, rollout: 40))
    }

    func testBucketIsMadeOnceAndKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("flurry-upd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = UpdatePaths(dataDirectory: dir)
        let first = try UpdateFiles.bucket(paths)
        XCTAssertTrue((1...100).contains(first))
        for _ in 0..<5 { XCTAssertEqual(try UpdateFiles.bucket(paths), first) }
        try Data("999\n".utf8).write(to: paths.bucketFile)
        XCTAssertTrue((1...100).contains(try UpdateFiles.bucket(paths)), "an out-of-range file is replaced")
    }

    func testSettingsDecodeAutoUpdateAsTrueWhenAbsent() throws {
        let old = try JSONDecoder().decode(UserSettings.self, from: Data("{\"paused\":false}".utf8))
        XCTAssertTrue(old.autoUpdate)
        let off = try JSONDecoder().decode(UserSettings.self, from: Data("{\"autoUpdate\":false}".utf8))
        XCTAssertFalse(off.autoUpdate)
    }
}

final class StatsSafetyTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("flurry-upd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func store(_ name: String = "t.sqlite") throws -> Store { try Store(url: dir.appendingPathComponent(name)) }

    private func add(_ store: Store, chars: Int = 100, hour: Int = 9) throws {
        var d = PendingDeltas()
        var t = Totals()
        t.activeSeconds = 30
        t.chars = chars
        d.hourly[HourKey(day: "2026-12-01", hour: hour, modeID: "prose")] = t
        d.keys[KeyStatKey(day: "2026-12-01", modeID: "prose", keyCode: 0, char: "a")] = KeyStat(presses: 5, errors: 1, costSeconds: 1)
        try store.save(d)
    }

    func testBackupFingerprintEqualsLive() throws {
        let s = try store()
        try add(s)
        let backup = dir.appendingPathComponent("b.sqlite")
        try s.backUp(to: backup)
        let copy = try Store.fingerprint(ofFileAt: backup)
        XCTAssertEqual(copy.differences(from: try s.fingerprint()), [])
        XCTAssertEqual(copy.tables["hourly"]?.rows, 1)
        XCTAssertEqual(copy.tables["hourly"]?.sums["chars"], 100)
        XCTAssertThrowsError(try s.backUp(to: backup), "never overwrites a backup")
    }

    func testMismatchAndLossAreSeen() throws {
        let s = try store()
        try add(s)
        let backup = dir.appendingPathComponent("b.sqlite")
        try s.backUp(to: backup)
        let was = try Store.fingerprint(ofFileAt: backup)
        try add(s, chars: 50, hour: 10)
        let grown = try s.fingerprint()
        XCTAssertFalse(grown.differences(from: was).isEmpty)
        XCTAssertEqual(grown.losses(since: was), [])
        XCTAssertFalse(was.losses(since: grown).isEmpty, "fewer rows and smaller sums are losses")
        XCTAssertEqual(try Store.rowsMissing(from: dir.appendingPathComponent("t.sqlite"), comparedWith: backup), [])
        // A database that lost the backed-up row.
        let other = try store("o.sqlite")
        try add(other, chars: 7, hour: 20)
        XCTAssertFalse(try Store.rowsMissing(from: dir.appendingPathComponent("o.sqlite"), comparedWith: backup).isEmpty)
    }

    func testRestorePutsTheBackupBack() throws {
        let s = try store()
        try add(s)
        let backup = dir.appendingPathComponent("b.sqlite")
        try s.backUp(to: backup)
        try add(s, chars: 50, hour: 10)
        let url = dir.appendingPathComponent("t.sqlite")
        try Store.restore(backup: backup, over: url)
        let restored = try Store(url: url)
        XCTAssertEqual(try restored.fingerprint().tables["hourly"]?.rows, 1)
    }

    func testANewerSchemaIsRefused() throws {
        let url = dir.appendingPathComponent("new.sqlite")
        _ = try Store(url: url)
        let raw = try Database(path: url.path)
        try raw.execute("PRAGMA user_version = \(Store.schemaVersion + 1)")
        XCTAssertThrowsError(try Store(url: url)) { error in
            XCTAssertEqual(error as? StoreError, .newerSchema(found: Store.schemaVersion + 1, supported: Store.schemaVersion))
            XCTAssertTrue("\(error)".contains("written by a newer Flurry"))
            XCTAssertTrue("\(error)".contains("update Flurry"))
        }
        XCTAssertEqual(try Store.userVersion(ofFileAt: url), Store.schemaVersion + 1, "and it was not changed")
    }

    func testBackupRotationKeepsTheNewestThree() throws {
        let backups = dir.appendingPathComponent("backups")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        for i in 0..<5 {
            let url = Backups.url(in: backups, version: "0.2.\(i)", at: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 60))
            try Data("x".utf8).write(to: url)
        }
        try Data("keep me".utf8).write(to: backups.appendingPathComponent("notes.txt"))
        let removed = try Backups.rotate(in: backups)
        XCTAssertEqual(removed.count, 2)
        let left = Backups.list(in: backups).map(\.lastPathComponent)
        XCTAssertEqual(left.count, 3)
        XCTAssertTrue(left[0].contains("0.2.4"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backups.appendingPathComponent("notes.txt").path))
    }
}

/// An agent that is not there, or one that comes up when asked.
private final class FakeAgent: AgentControl {
    var alive: AgentState?
    var quits = true
    var comesUp = true
    var launched: [URL] = []
    func running() -> AgentState? { alive }
    func quit(_ state: AgentState, timeout: TimeInterval) -> Bool { if quits { alive = nil }; return quits }
    func launch(app: URL) { launched.append(app) }
    func waitForReport(version: String, since: Date, timeout: TimeInterval) -> AgentState? {
        guard comesUp else { return nil }
        var s = AgentState(pid: 1, startedAt: Date(), appPath: "x")
        s.version = version
        s.permissionGranted = false
        return s
    }
}

final class UpdaterTests: XCTestCase {
    var dir: URL!
    var apps: URL!
    var paths: UpdatePaths!
    var db: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("flurry-upd-\(UUID().uuidString)")
        apps = dir.appendingPathComponent("Applications")
        paths = UpdatePaths(dataDirectory: dir.appendingPathComponent("data"))
        db = dir.appendingPathComponent("data/flurry.sqlite")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let s = try Store(url: db)
        var d = PendingDeltas()
        var t = Totals()
        t.chars = 10
        d.hourly[HourKey(day: "2026-12-01", hour: 1, modeID: "prose")] = t
        try s.save(d)
        try fake(apps.appendingPathComponent("Flurry.app"), "old")
        try fake(paths.staged("0.2.0").appendingPathComponent("Flurry.app"), "new")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func fake(_ app: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: app.appendingPathComponent("Contents/marker"))
    }
    private func marker(_ app: URL) -> String? { try? String(contentsOf: app.appendingPathComponent("Contents/marker"), encoding: .utf8) }

    private func updater(_ agent: AgentControl, postCheck: @escaping (URL) -> Bool = { _ in true },
                         running: String = "0.1.9", trust: TrustCheck.Outcome = .trusted) -> Updater {
        let u = Updater(paths: paths, appURL: apps.appendingPathComponent("Flurry.app"), databaseURL: db, runningVersion: running,
                        agent: agent, postCheck: postCheck, trust: { _, _, _ in trust })
        u.quitTimeout = 0.2
        u.reportTimeout = 0.2
        return u
    }
    private var manifest: UpdateManifest { try! UpdateManifest.validate(goodManifest) }
    private var staged: URL { paths.staged("0.2.0").appendingPathComponent("Flurry.app") }

    func testSuccessSwapsAndKeepsThePreviousApp() throws {
        let result = try updater(FakeAgent()).install(manifest: manifest, stagedApp: staged, auto: true)
        XCTAssertEqual(marker(apps.appendingPathComponent("Flurry.app")), "new")
        XCTAssertEqual(marker(paths.previousApp), "old")
        XCTAssertEqual(Backups.list(in: paths.backups).count, 1)
        XCTAssertEqual(result.to, "0.2.0")
        XCTAssertEqual(try UpdateFiles.loadState(paths).installedVersion, "0.2.0")
    }

    func testDowngradeAndSameVersionAreRefusedBeforeAnythingChanges() throws {
        for running in ["0.2.0", "0.3.0"] {
            XCTAssertThrowsError(try updater(FakeAgent(), running: running).install(manifest: manifest, stagedApp: staged, auto: false))
        }
        XCTAssertEqual(marker(apps.appendingPathComponent("Flurry.app")), "old")
        XCTAssertEqual(Backups.list(in: paths.backups).count, 0)
    }

    func testUntrustedAndAdHocAutoAreRefused() throws {
        XCTAssertThrowsError(try updater(FakeAgent(), trust: .untrusted("wrong identity")).install(manifest: manifest, stagedApp: staged, auto: true))
        XCTAssertThrowsError(try updater(FakeAgent(), trust: .cannotSelfUpdate).install(manifest: manifest, stagedApp: staged, auto: true))
        XCTAssertEqual(marker(apps.appendingPathComponent("Flurry.app")), "old")
    }

    func testAgentThatWillNotQuitStopsBeforeTheSwap() throws {
        let agent = FakeAgent()
        agent.alive = AgentState(pid: 1, startedAt: Date(), appPath: "x")
        agent.quits = false
        XCTAssertThrowsError(try updater(agent).install(manifest: manifest, stagedApp: staged, auto: true))
        XCTAssertEqual(marker(apps.appendingPathComponent("Flurry.app")), "old")
    }

    func testNewVersionThatDoesNotReportInIsRolledBack() throws {
        let agent = FakeAgent()
        agent.alive = AgentState(pid: 1, startedAt: Date(), appPath: "x")
        agent.comesUp = false
        XCTAssertThrowsError(try updater(agent).install(manifest: manifest, stagedApp: staged, auto: true)) { error in
            XCTAssertTrue((error as? UpdateFailure)?.rolledBack == true)
        }
        XCTAssertEqual(marker(apps.appendingPathComponent("Flurry.app")), "old")
        XCTAssertEqual(try UpdateFiles.loadState(paths).failedVersions, ["0.2.0"])
    }

    func testForcedFingerprintMismatchRestoresTheBackupAndTheOldApp() throws {
        let u = updater(FakeAgent())
        u.forceMismatch = true
        XCTAssertThrowsError(try u.install(manifest: manifest, stagedApp: staged, auto: true)) { error in
            XCTAssertTrue("\(error)".contains("did not survive"))
        }
        XCTAssertEqual(marker(apps.appendingPathComponent("Flurry.app")), "old")
        XCTAssertEqual(try UpdateFiles.loadState(paths).failedVersions, ["0.2.0"])
        XCTAssertEqual(try Store.fingerprint(ofFileAt: db).tables["hourly"]?.rows, 1)
    }

    func testAnUnwritableAppFolderStopsCleanly() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: apps.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apps.path) }
        XCTAssertThrowsError(try updater(FakeAgent()).install(manifest: manifest, stagedApp: staged, auto: true)) { error in
            XCTAssertNotNil((error as? UpdateError)?.fix)
        }
        XCTAssertEqual(marker(apps.appendingPathComponent("Flurry.app")), "old")
        XCTAssertEqual(Backups.list(in: paths.backups).count, 0)
    }
}
