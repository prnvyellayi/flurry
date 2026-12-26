import Foundation
import FlurryStore

/// Where the updater keeps its files: `updates/` and `backups/` beside the database. Following the
/// database means `FLURRY_DB` redirects all of it for tests.
public struct UpdatePaths: Sendable {
    public var dataDirectory: URL

    public init(dataDirectory: URL) { self.dataDirectory = dataDirectory }

    public static var current: UpdatePaths { UpdatePaths(dataDirectory: Store.defaultURL.deletingLastPathComponent()) }

    public var updates: URL { dataDirectory.appendingPathComponent("updates", isDirectory: true) }
    public var availableFile: URL { updates.appendingPathComponent("available.json") }
    public var stateFile: URL { updates.appendingPathComponent("state.json") }
    public var bucketFile: URL { updates.appendingPathComponent("bucket") }
    public var stagedRoot: URL { updates.appendingPathComponent("staged", isDirectory: true) }
    public var previousApp: URL { updates.appendingPathComponent("previous/Flurry.app", isDirectory: true) }
    public var backups: URL { dataDirectory.appendingPathComponent("backups", isDirectory: true) }

    public func staged(_ version: String) -> URL { stagedRoot.appendingPathComponent(version, isDirectory: true) }
}

/// The notification posted once after an update: which version, and what is new in it.
public enum UpdateNotice {
    /// A notification shows a few lines; the notes are cut at a word to fit.
    public static let bodyLimit = 240

    /// `available` is the last manifest this Mac fetched. Its notes are used only when it describes
    /// the version now running; otherwise the notification says only that the update happened.
    public static func text(running: String, available: UpdateManifest?) -> (title: String, body: String) {
        let safe = "Your stats were backed up first."
        guard let available, available.version == running else { return ("Flurry updated to \(running)", safe) }
        var notes = available.notes.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !notes.isEmpty else { return ("Flurry updated to \(running)", safe) }
        if notes.count > bodyLimit {
            let cut = notes.prefix(bodyLimit)
            notes = String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]) + "…"
        }
        return ("New in Flurry \(running)", notes)
    }
}

public struct AvailableUpdate: Equatable, Sendable {
    public var manifest: UpdateManifest
    public var checkedAt: Date
    public init(manifest: UpdateManifest, checkedAt: Date) {
        self.manifest = manifest
        self.checkedAt = checkedAt
    }
}

/// What the updater remembers between runs: `updates/state.json`.
public struct UpdateState: Codable, Equatable, Sendable {
    public var lastCheck: Date?
    public var availableVersion: String?
    public var installedVersion: String?
    public var installedAt: Date?
    public var failedVersions: [String] = []
    public var lastResult: String?
    public var lastResultAt: Date?
    /// Input Monitoring as the agent reported it before and after the last update. Nil: not known.
    public var permissionBefore: Bool?
    public var permissionAfter: Bool?
    /// The loudest state: the permission was granted before an update and is not after it.
    public var permissionDropped = false
    /// What the agent has already posted a notification for, so each is posted once.
    public var notifiedInstalled: String?
    public var notifiedProblem: String?

    public init() {}
}

public enum UpdateFiles {
    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Written whole to a temporary name and renamed into place, readable by the owner only.
    static func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw UpdateError("Could not write \(url.path).")
        }
        guard rename(temporary.path, url.path) == 0 else {
            try? manager.removeItem(at: temporary)
            throw UpdateError("Could not move \(url.lastPathComponent) into place in \(url.deletingLastPathComponent().path).")
        }
    }

    // MARK: available.json

    public static func saveAvailable(_ available: AvailableUpdate, _ paths: UpdatePaths) throws {
        let object: [String: Any] = [
            "checked_at": ISO8601DateFormatter().string(from: available.checkedAt), "manifest": available.manifest.jsonObject,
        ]
        try write(try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]), to: paths.availableFile)
    }

    /// The saved check, validated again: the file is only as trustworthy as the disk. Nil when there is none or it is bad.
    public static func loadAvailable(_ paths: UpdatePaths) -> AvailableUpdate? {
        guard let data = try? Data(contentsOf: paths.availableFile), data.count <= UpdateManifest.maxBytes + 1024,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let when = (object["checked_at"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }),
              let raw = object["manifest"] as? [String: Any], let manifest = try? UpdateManifest.validate(raw) else { return nil }
        return AvailableUpdate(manifest: manifest, checkedAt: when)
    }

    // MARK: state.json

    public static func loadState(_ paths: UpdatePaths) throws -> UpdateState {
        guard let data = try? Data(contentsOf: paths.stateFile) else { return UpdateState() }
        do { return try decoder().decode(UpdateState.self, from: data) } catch {
            throw UpdateError("\(paths.stateFile.path) is not readable (\(error)). Delete it to start the update record afresh.")
        }
    }

    @discardableResult
    public static func updateState(_ paths: UpdatePaths, _ change: (inout UpdateState) -> Void) throws -> UpdateState {
        var state = try loadState(paths)
        change(&state)
        try write(try encoder().encode(state), to: paths.stateFile)
        return state
    }

    // MARK: bucket

    /// This Mac's rollout bucket, 1 to 100, made once and kept. Never sent anywhere.
    public static func bucket(_ paths: UpdatePaths) throws -> Int {
        if let text = try? String(contentsOf: paths.bucketFile, encoding: .utf8),
           let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...100).contains(value) { return value }
        let value = Int.random(in: 1...100)
        try write(Data("\(value)\n".utf8), to: paths.bucketFile)
        return value
    }
}
