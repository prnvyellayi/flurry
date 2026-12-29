import Foundation
import FlurryStore

/// Keeps the leaderboards current for someone who opted in: every quarter of an hour it starts
/// `flurry-sync push` and then `flurry-sync ranks` as child processes. This process links no
/// network code and never connects to anything itself.
final class BoardsSync {
    /// A sync is one or two requests since 0.2.30 (it was 116), which is what makes this often affordable.
    static let interval: TimeInterval = 900
    /// The first run waits a little, so launch is not slowed by it.
    static let firstDelay: TimeInterval = 90

    private let databaseURL: URL
    private let queue = DispatchQueue(label: "app.flurry.boards-sync", qos: .utility)
    private var timers: [Timer] = []

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    func start() {
        timers = [
            Timer.scheduledTimer(withTimeInterval: Self.firstDelay, repeats: false) { [weak self] _ in self?.sync() },
            Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in self?.sync() },
        ]
    }

    /// Does nothing unless `boards.json` exists and holds a registered handle.
    private func sync() {
        let databaseURL = self.databaseURL
        queue.async {
            guard (try? BoardsFiles(databaseURL: databaseURL).loadCredentials())?.isRegistered == true else { return }
            for command in ["push", "ranks"] {
                let result = SyncTool.run([command], databaseURL: databaseURL, capture: true)
                if result.status != 0 {
                    // The tool's output holds days, counts and the server's reason, never typed text.
                    let firstLine = result.output.split(separator: "\n").first.map(String.init) ?? ""
                    NSLog("Flurry: flurry-sync %@ failed with status %d: %@", command, result.status, firstLine)
                }
            }
        }
    }
}
