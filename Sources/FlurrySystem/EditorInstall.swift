import Foundation

/// Finding the VS Code-based editors on this Mac and putting the bundled extension into them. Shared by
/// `flurry extension` and the app's setup window. Blocks while a program runs: not for the main thread.
public enum EditorInstall {
    public struct Editor: Equatable, Sendable {
        public var name: String
        public var cli: String
    }

    public struct Result: Equatable, Sendable {
        public var editor: String
        public var installed: Bool
        public var detail: String
    }

    /// Editors built on VS Code that are installed here, with the command-line tool each ships.
    public static func installedEditors() -> [Editor] {
        let known: [(String, String, String)] = [
            ("Cursor", "/Applications/Cursor.app/Contents/Resources/app/bin/cursor", "cursor"),
            ("VS Code", "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code", "code"),
            ("Windsurf", "/Applications/Windsurf.app/Contents/Resources/app/bin/windsurf", "windsurf"),
            ("VSCodium", "/Applications/VSCodium.app/Contents/Resources/app/bin/codium", "codium"),
        ]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let searchPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var found: [Editor] = []
        for (name, bundled, command) in known {
            let candidates = [bundled, bundled.replacingOccurrences(of: "/Applications/", with: "\(home)/Applications/")]
                + searchPath.map { "\($0)/\(command)" }
            if let cli = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                found.append(Editor(name: name, cli: cli))
            }
        }
        return found
    }

    /// The packaged editor extension that ships inside the app.
    public static func bundledExtension(_ app: URL?) -> URL? {
        guard let url = app?.appendingPathComponent("Contents/Resources/flurry-editor.vsix"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Runs a program and returns its exit status and output.
    public static func run(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error.localizedDescription)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Installs the package into each editor found. One result per editor; empty when the package is missing.
    public static func install(vsix: URL) -> [Result] {
        installedEditors().map { editor in
            var arguments = ["--install-extension", vsix.path, "--force"]
            // Tests point this at a scratch folder so no real editor profile is touched.
            if let scratch = ProcessInfo.processInfo.environment["FLURRY_SETUP_EXTENSIONS_DIR"], !scratch.isEmpty {
                arguments = ["--extensions-dir", "\(scratch)/\(editor.name)"] + arguments
            }
            let outcome = run(editor.cli, arguments)
            let lastLine = outcome.output.split(separator: "\n").last.map(String.init) ?? ""
            return Result(editor: editor.name, installed: outcome.status == 0, detail: lastLine)
        }
    }
}
