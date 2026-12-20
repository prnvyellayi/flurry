import Foundation

/// The database backups taken before an update: `flurry-before-<version>-<UTC timestamp>.sqlite`.
public enum Backups {
    public static let keep = 3
    private static let prefix = "flurry-before-"

    public static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: date)
    }

    public static func url(in directory: URL, version: String, at date: Date) -> URL {
        directory.appendingPathComponent("\(prefix)\(version)-\(timestamp(date)).sqlite")
    }

    /// Backups here, newest first. Only files named as this code names them.
    public static func list(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".sqlite") }
            .sorted { stamp($0) > stamp($1) }
            .map { directory.appendingPathComponent($0) }
    }

    private static func stamp(_ name: String) -> String {
        String(name.dropLast(".sqlite".count).suffix(16))
    }

    /// Deletes all but the newest `keep`. Returns what it deleted.
    @discardableResult
    public static func rotate(in directory: URL, keep: Int = Backups.keep) throws -> [URL] {
        let doomed = Array(list(in: directory).dropFirst(keep))
        for url in doomed { try FileManager.default.removeItem(at: url) }
        return doomed
    }
}
