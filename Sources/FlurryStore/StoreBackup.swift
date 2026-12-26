import Foundation
import FlurryCore
import SQLite3

/// A summary of the stats tables that two copies of a database can be compared by: for each table,
/// its row count and the sum of every numeric column. Counts and timings only, which is all the
/// database holds.
public struct StatsFingerprint: Equatable, Codable, Sendable {
    public struct Table: Equatable, Codable, Sendable {
        public var rows: Int
        public var sums: [String: Double]
        public init(rows: Int, sums: [String: Double]) {
            self.rows = rows
            self.sums = sums
        }
    }

    public var tables: [String: Table]

    public init(tables: [String: Table]) {
        self.tables = tables
    }

    /// The tables that hold the person's typing. Settings, agent state and the editor spool's
    /// read offsets (`kv`, `editor_ingest`) are not stats.
    public static let statsTables = [
        "hourly", "key_stats", "bigram_stats", "bursts", "blind", "editor_stats",
        "keyboard_stats", "practice", "voice", "synced_hourly",
    ]

    private static func close(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= 1e-9 * max(1, abs(a), abs(b))
    }

    /// What differs from `other`, one line each. Empty when the two are the same.
    public func differences(from other: StatsFingerprint) -> [String] {
        var lines: [String] = []
        for name in Set(tables.keys).union(other.tables.keys).sorted() {
            guard let mine = tables[name], let theirs = other.tables[name] else {
                lines.append("table \(name) is missing from one copy")
                continue
            }
            if mine.rows != theirs.rows { lines.append("\(name): \(mine.rows) rows against \(theirs.rows)") }
            for column in Set(mine.sums.keys).union(theirs.sums.keys).sorted() {
                guard let a = mine.sums[column], let b = theirs.sums[column] else {
                    lines.append("\(name).\(column) is missing from one copy")
                    continue
                }
                if !Self.close(a, b) { lines.append("\(name).\(column): sum \(a) against \(b)") }
            }
        }
        return lines
    }

    /// What this fingerprint lost since `older`: a table or a column that is gone, fewer rows, or a
    /// smaller sum. Stats only ever grow, so after an update every figure must be at least what the
    /// backup held. Columns and tables the older one did not have are not looked at.
    public func losses(since older: StatsFingerprint) -> [String] {
        var lines: [String] = []
        for (name, before) in older.tables.sorted(by: { $0.key < $1.key }) {
            guard let now = tables[name] else {
                lines.append("table \(name) is gone")
                continue
            }
            if now.rows < before.rows { lines.append("\(name): \(now.rows) rows, was \(before.rows)") }
            for (column, was) in before.sums.sorted(by: { $0.key < $1.key }) {
                guard let value = now.sums[column] else {
                    lines.append("\(name).\(column) is gone")
                    continue
                }
                if value < was, !Self.close(value, was) { lines.append("\(name).\(column): sum \(value), was \(was)") }
            }
        }
        return lines
    }
}

extension Store {
    private static func quoted(_ identifier: String) -> String {
        "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func fingerprint(_ db: Database, schema: String = "main") throws -> StatsFingerprint {
        var tables: [String: StatsFingerprint.Table] = [:]
        for name in StatsFingerprint.statsTables {
            let columns = try db.query(
                "SELECT name FROM pragma_table_info(?, ?) WHERE type IN ('INTEGER','REAL') ORDER BY cid",
                [.text(name), .text(schema)]
            ) { $0.text(0) }
            // A table this schema does not have yet (a copy from an older version) is simply absent.
            guard !columns.isEmpty else { continue }
            let select = (["COUNT(*)"] + columns.map { "TOTAL(\(quoted($0)))" }).joined(separator: ", ")
            let row = try db.query("SELECT \(select) FROM \(schema).\(quoted(name))") { row in
                (row.int(0), columns.indices.map { row.double(Int32($0 + 1)) })
            }.first ?? (0, columns.map { _ in 0 })
            tables[name] = StatsFingerprint.Table(rows: row.0, sums: Dictionary(uniqueKeysWithValues: zip(columns, row.1)))
        }
        return StatsFingerprint(tables: tables)
    }

    /// The stats of this database as it is now.
    public func fingerprint() throws -> StatsFingerprint {
        try Self.fingerprint(db)
    }

    /// The stats in a database file, opened read-only and not migrated.
    public static func fingerprint(ofFileAt url: URL) throws -> StatsFingerprint {
        try fingerprint(try Database(path: url.path, readOnly: true))
    }

    /// The file's `PRAGMA user_version`, read without opening it as a `Store`. 0 for a file that has none.
    public static func userVersion(ofFileAt url: URL) throws -> Int {
        try Database(path: url.path, readOnly: true).query("PRAGMA user_version") { $0.int(0) }.first ?? 0
    }

    /// Writes a consistent copy of the database to `url`, which must not exist: the write-ahead log
    /// is folded into the file first, then `VACUUM INTO` makes the copy. Readable by the owner only.
    public func backUp(to url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        _ = try db.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }
        try db.execute("VACUUM INTO '\(url.path.replacingOccurrences(of: "'", with: "''"))'")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// The rows of the backup's stats tables whose key is not in the live database. Each is a
    /// line, naming the table and how many. Empty when nothing from the backup is missing.
    public static func rowsMissing(from liveURL: URL, comparedWith backupURL: URL) throws -> [String] {
        let db = try Database(path: liveURL.path)
        try db.execute("ATTACH DATABASE '\(backupURL.path.replacingOccurrences(of: "'", with: "''"))' AS old")
        var lines: [String] = []
        for name in StatsFingerprint.statsTables {
            let key = try db.query("SELECT name FROM pragma_table_info(?, 'old') WHERE pk > 0 ORDER BY pk", [.text(name)]) { $0.text(0) }
            let hasLive = try db.query("SELECT 1 FROM pragma_table_info(?, 'main') LIMIT 1", [.text(name)]) { _ in 1 }.first != nil
            guard !key.isEmpty else { continue }
            guard hasLive else {
                lines.append("table \(name) is gone")
                continue
            }
            let match = key.map { "n.\(quoted($0)) = o.\(quoted($0))" }.joined(separator: " AND ")
            let missing = try db.query(
                "SELECT COUNT(*) FROM old.\(quoted(name)) AS o WHERE NOT EXISTS (SELECT 1 FROM main.\(quoted(name)) AS n WHERE \(match))"
            ) { $0.int(0) }.first ?? 0
            if missing > 0 { lines.append("\(name): \(missing) rows from before are missing") }
        }
        return lines
    }

    /// Puts a backup in place of the database, removing the write-ahead log and shared-memory files
    /// that belonged to the old one. Nothing may have the database open: stop the agent first.
    public static func restore(backup: URL, over databaseURL: URL) throws {
        let manager = FileManager.default
        let temporary = databaseURL.deletingLastPathComponent().appendingPathComponent(".restore-\(UUID().uuidString)")
        try manager.copyItem(at: backup, to: temporary)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        for suffix in ["-wal", "-shm"] where manager.fileExists(atPath: databaseURL.path + suffix) {
            try manager.removeItem(atPath: databaseURL.path + suffix)
        }
        guard rename(temporary.path, databaseURL.path) == 0 else {
            let code = errno
            try? manager.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

extension Store {
    /// The agent's state as it is in a database file, read-only and without migrating it: for a
    /// process that must look at the file after a newer build has changed its schema. Nil when none is saved.
    public static func agentState(inFileAt url: URL) throws -> AgentState? {
        let db = try Database(path: url.path, readOnly: true)
        guard let text = try db.query("SELECT value FROM kv WHERE key = 'agent_state'", [], { $0.text(0) }).first else { return nil }
        return try JSONDecoder().decode(AgentState.self, from: Data(text.utf8))
    }
}
