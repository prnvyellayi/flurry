import AppKit
import Foundation
import FlurryCLI
import FlurryCore
import FlurryStore
import FlurryUpdate

/// Facts about this install for a problem report: versions, the permission, capture, updates. Counts
/// of key events are included; nothing typed, no stats, no handle.
private func installDetails() -> [String] {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let store = try? openStore(mustExist: false)
    let state = (try? store?.loadAgentState()) ?? nil
    let settings = (try? store?.loadSettings()) ?? UserSettings()
    let app = locateApp(state)
    let info = app.flatMap { Bundle(url: $0)?.infoDictionary }
    let version = (info?["CFBundleShortVersionString"] as? String) ?? "unknown"
    let build = (info?["CFBundleVersion"] as? String) ?? "?"
    let adHoc = app.flatMap { TrustCheck.isAdHoc(app: $0) }
    var machine = utsname()
    uname(&machine)
    let arch = withUnsafeBytes(of: &machine.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }

    var lines = ["Flurry \(version) (\(build)), \(adHoc == true ? "ad-hoc signed" : adHoc == false ? "release signed" : "signature unknown")"]
    let system = ProcessInfo.processInfo.operatingSystemVersion
    lines.append("macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion), \(arch)")
    lines.append("App: \(app.map { Feedback.withoutHome($0.path, home: home) } ?? "NOT found")")
    if let state, agentIsAlive(state) {
        lines.append("Agent: running\(state.version.map { " \($0)" } ?? ""), permission \(state.permissionGranted ? "granted" : "NOT granted"), key tap \(state.tapRunning ? "on" : "off")\(state.paused ? ", paused" : "")")
        lines.append("Key events since launch: \(state.eventsSeen) seen, \(state.eventsSynthetic) dropped")
        lines.append("Login item: \(state.loginItemStatus ?? "unknown"); editor extension: \(state.editorExtension ?? "not detected")")
        if let shown = state.menuBarItemVisible { lines.append("Menu-bar icon: \(shown ? "showing" : "NOT showing")") }
        if state.secureInputActive { lines.append("Secure input held by \(state.secureInputHolder ?? "another app")") }
        if let error = state.lastError { lines.append("Last error: \(Feedback.withoutHome(error, home: home))") }
    } else {
        lines.append("Agent: NOT running")
    }
    lines.append("Set up: \(settings.consentedAt == nil ? "no" : "yes")")
    let paths = UpdatePaths.current
    if let update = try? UpdateFiles.loadState(paths) {
        var text = "Updates: \(settings.autoUpdate ? "on" : "off"), last result: \(update.lastResult.map { Feedback.withoutHome($0, home: home) } ?? "none")"
        if !update.failedVersions.isEmpty { text += ", failed: \(update.failedVersions.joined(separator: " "))" }
        if update.permissionDropped { text += ", permission dropped by an update" }
        lines.append(text)
    }
    return lines
}

/// `flurry feedback`: where to report a problem and what to paste with it. `flurry feedback open`
/// opens the report page in the browser with those lines filled in; nothing is sent until the person
/// submits it there.
func feedbackCommand() throws {
    let details = installDetails()
    if json {
        try emit(["report_at": Feedback.issuesAddress, "details": details] as [String: Any])
        return
    }
    if arguments.first == "open" {
        guard let url = Feedback.newIssueURL(details: details), NSWorkspace.shared.open(url) else {
            throw CLIError(message: "Could not open the browser. Report at \(Feedback.issuesAddress)")
        }
        print(Term.ok("Opened \(Feedback.issuesAddress)/new with this install's details filled in. Nothing is sent until you submit it."))
        return
    }
    if Term.styled {
        Term.printLines(Feedback.lines(Term.screenStyle, details: details))
    } else {
        print("Report a problem: \(Feedback.issuesAddress)")
        print("`flurry feedback open` opens that page with these lines filled in. Nothing about you or your typing:")
        for detail in details { print("  " + detail) }
    }
}
