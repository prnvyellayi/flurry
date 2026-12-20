import Foundation

/// A dotted version such as `0.2.0`, compared numerically by component. `0.2` equals `0.2.0`.
public struct AppVersion: Comparable, Equatable, CustomStringConvertible, Sendable {
    public let components: [Int]

    /// `\d+(\.\d+){1,3}`, each component at most 6 digits. Anything else is nil.
    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 6, part.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        components = numbers
    }

    public var description: String { components.map(String.init).joined(separator: ".") }

    private func padded(_ count: Int) -> [Int] { components + Array(repeating: 0, count: max(0, count - components.count)) }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(n) == b.padded(n)
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(n).lexicographicallyPrecedes(b.padded(n))
    }
}

/// Why an update step was refused or failed. The message is shown to the person as it is.
public struct UpdateError: Error, CustomStringConvertible {
    public var message: String
    /// The one command that fixes it, where there is one.
    public var fix: String?
    public init(_ message: String, fix: String? = nil) {
        self.message = message
        self.fix = fix
    }
    public var description: String { message }
}
