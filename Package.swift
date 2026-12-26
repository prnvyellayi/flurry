// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Flurry",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FlurryAgent", targets: ["FlurryAgent"]),
        .executable(name: "flurry", targets: ["flurry"]),
        .executable(name: "flurry-dev", targets: ["flurry-dev"]),
        .executable(name: "flurry-sync", targets: ["flurry-sync"]),
        .executable(name: "FlurryWidgets", targets: ["FlurryWidgets"]),
    ],
    targets: [
        // Pure logic: classification, burst rule, metrics, leaderboard payload and signing. No AppKit, no I/O, no network.
        .target(name: "FlurryCore"),
        // SQLite persistence of aggregates and settings.
        .target(name: "FlurryStore", dependencies: ["FlurryCore"], linkerSettings: [.linkedLibrary("sqlite3")]),
        // Adapters to macOS services the engine needs, kept out of the pure core.
        .target(name: "FlurrySystem", dependencies: ["FlurryCore"]),
        // Updates: version comparison, the release manifest's validation, rollout bucket, trust check on a downloaded
        // bundle, stats backup and the swap. No network code: `flurry-sync update` does the fetching.
        .target(name: "FlurryUpdate", dependencies: ["FlurryCore", "FlurryStore"]),
        // SwiftUI dashboard and onboarding views.
        .target(name: "FlurryUI", dependencies: ["FlurryCore", "FlurryStore"]),
        // What the desktop widgets draw, apart from WidgetKit so the developer tool can render them.
        .target(name: "FlurryWidgetViews", dependencies: ["FlurryCore"]),
        // The widget extension's executable. `scripts/bundle.sh` wraps it into an .appex.
        .executableTarget(name: "FlurryWidgets", dependencies: ["FlurryCore", "FlurryWidgetViews"]),
        // The menu-bar agent that owns the event tap.
        .executableTarget(name: "FlurryAgent", dependencies: ["FlurryCore", "FlurryStore", "FlurrySystem", "FlurryUI", "FlurryUpdate"]),
        // What the `flurry` command prints on a terminal: the welcome screen, summaries, help, status, the checklist.
        // Pure functions over a `Style`, so tests can run them. No I/O, no network.
        .target(name: "FlurryCLI", dependencies: ["FlurryCore"]),
        // The `flurry` command-line tool.
        .executableTarget(name: "flurry", dependencies: ["FlurryCore", "FlurryStore", "FlurrySystem", "FlurryUI", "FlurryCLI", "FlurryUpdate"]),
        // Leaderboard sync. The only target with network code; the others start it as a child process.
        .executableTarget(name: "flurry-sync", dependencies: ["FlurryCore", "FlurryStore", "FlurryUpdate"]),
        // Developer tool: simulated data and offscreen dashboard renders. Not shipped.
        .executableTarget(name: "flurry-dev", dependencies: ["FlurryCore", "FlurryStore", "FlurrySystem", "FlurryUI", "FlurryWidgetViews"]),
        .testTarget(name: "FlurryCoreTests", dependencies: ["FlurryCore"]),
        .testTarget(name: "FlurryStoreTests", dependencies: ["FlurryCore", "FlurryStore"]),
        .testTarget(name: "FlurryUpdateTests", dependencies: ["FlurryCore", "FlurryStore", "FlurryUpdate"]),
        .testTarget(name: "FlurryCLITests", dependencies: ["FlurryCore", "FlurryCLI"]),
        .testTarget(name: "FlurryUITests", dependencies: ["FlurryCore", "FlurryStore", "FlurryUI"]),
    ]
)
