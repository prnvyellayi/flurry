import Foundation

/// `latest.json`, as the website serves it. Everything in it came from the network, so every field
/// is checked before it is used, and a file that fails any check is refused whole.
public struct UpdateManifest: Equatable, Sendable {
    public static let maxBytes = 64 * 1024
    public static let maxPackageBytes = 200 * 1024 * 1024

    public var version: String
    public var build: Int
    public var sha256: String
    public var size: Int
    public var path: String
    public var rollout: Int
    public var minimumOS: String
    public var notes: String
    public var published: String

    public init(version: String, build: Int, sha256: String, size: Int, path: String, rollout: Int,
                minimumOS: String, notes: String, published: String) {
        self.version = version
        self.build = build
        self.sha256 = sha256
        self.size = size
        self.path = path
        self.rollout = rollout
        self.minimumOS = minimumOS
        self.notes = notes
        self.published = published
    }

    public static func parse(_ data: Data) throws -> UpdateManifest {
        guard data.count <= maxBytes else { throw UpdateError("The update manifest is larger than \(maxBytes / 1024) KB; refused.") }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UpdateError("The update manifest is not a JSON object; refused.")
        }
        return try validate(object)
    }

    private static func integer(_ object: [String: Any], _ key: String, _ range: ClosedRange<Int>) throws -> Int {
        guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              "qislQISL".contains(String(cString: number.objCType)) else {
            throw UpdateError("The update manifest's \"\(key)\" is not a whole number; refused.")
        }
        guard number.doubleValue >= Double(range.lowerBound), number.doubleValue <= Double(range.upperBound) else {
            throw UpdateError("The update manifest's \"\(key)\" is out of range (\(number)); refused.")
        }
        return number.intValue
    }

    private static func string(_ object: [String: Any], _ key: String) throws -> String {
        guard let text = object[key] as? String else { throw UpdateError("The update manifest's \"\(key)\" is missing or not text; refused.") }
        return text
    }

    public static func validate(_ object: [String: Any]) throws -> UpdateManifest {
        let version = try string(object, "version")
        guard AppVersion(version) != nil else { throw UpdateError("The update manifest's version \"\(version.prefix(30))\" is not a version number; refused.") }
        let build = try integer(object, "build", 1...10_000_000)
        let sha = try string(object, "sha256").lowercased()
        guard sha.count == 64, sha.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw UpdateError("The update manifest's sha256 is not 64 hex digits; refused.")
        }
        let size = try integer(object, "size", 1...maxPackageBytes)
        let path = try string(object, "path")
        try validatePath(path)
        let rollout = try integer(object, "rollout", 0...100)
        let minimumOS = try string(object, "minimum_os")
        guard let os = AppVersion(minimumOS), os.components.count <= 3 else {
            throw UpdateError("The update manifest's minimum_os is not a version number; refused.")
        }
        let notes = try string(object, "notes")
        guard notes.count <= 300 else { throw UpdateError("The update manifest's notes are longer than 300 characters; refused.") }
        let clean = String(notes.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : Character($0) })
        let published = try string(object, "published")
        guard published.range(of: #"^\d{4}-\d{2}-\d{2}(T[0-9:.]{1,20}Z)?$"#, options: .regularExpression) != nil else {
            throw UpdateError("The update manifest's published date is not a date; refused.")
        }
        return UpdateManifest(version: version, build: build, sha256: sha, size: size, path: path, rollout: rollout,
                              minimumOS: minimumOS, notes: clean, published: published)
    }

    /// Exactly a `/download/...` path on the same host: no scheme, no host, no query, no `..`.
    static func validatePath(_ path: String) throws {
        let allowed = path.range(of: #"^/download(/[A-Za-z0-9._-]+)+$"#, options: .regularExpression) != nil
        let parts = path.split(separator: "/")
        guard allowed, path.count <= 200, !parts.contains(".."), !parts.contains(".") else {
            throw UpdateError("The update manifest's path is not a /download/ path on this site; refused.")
        }
    }

    public var jsonObject: [String: Any] {
        ["version": version, "build": build, "sha256": sha256, "size": size, "path": path, "rollout": rollout,
         "minimum_os": minimumOS, "notes": notes, "published": published]
    }
}
