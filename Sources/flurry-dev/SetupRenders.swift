import AppKit
import FlurryCore
import FlurryStore
import FlurryUI
import SwiftUI

/// The guided setup window, every screen, drawn from made-up state in a throwaway data folder. Nothing
/// here asks macOS for anything, starts `flurry-sync` or reads a real database.
func renderSetup(output: URL) throws {
    let folder = output.appendingPathComponent("setup-demo", isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let databaseURL = folder.appendingPathComponent("flurry.sqlite")
    let size = NSSize(width: 640, height: 560)

    func model(_ step: SetupStep, signedIn: Bool = false, permission: Bool = false, _ change: (inout SetupState) -> Void = { _ in }) -> SetupModel {
        let model = SetupModel(
            databaseURL: databaseURL, consented: step != .welcome, permissionGranted: permission, savedStep: nil,
            editors: ["Cursor", "VS Code"], extensionBundled: true, actions: SetupActions()
        )
        model.preview(step)
        model.state.consented = step != .welcome
        model.state.permissionGranted = permission
        if signedIn { model.state.handle = "demo_you" }
        change(&model.state)
        return model
    }
    func draw(_ name: String, dark: Bool = false, _ model: SetupModel) throws {
        try render(SetupView(model: model), size: size, dark: dark, to: output.appendingPathComponent("setup-\(name)\(dark ? "-dark" : "").png"))
    }

    try draw("1-welcome", model(.welcome))
    try draw("1-welcome", dark: true, model(.welcome))

    try draw("2-sign-in", model(.signIn))
    try draw("2-sign-in-code", model(.signIn) {
        $0.signInBusy = "Finish signing in with GitHub in your browser. Continue there only if it shows the code 4F7-K2Q."
        $0.signInCode = "4F7-K2Q"
    })
    try draw("2-sign-in-handle", model(.signIn) { $0.needsHandle = true; $0.newHandle = "demo_" })
    try draw("2-sign-in-failed", model(.signIn) { $0.signInFailure = "The sign-in was not finished in the browser within 10 minutes." })
    try draw("2-sign-in-done", model(.signIn, signedIn: true))

    let orgs = OrgListing(orgs: [
        .init(code: "k7m2p9qx", name: "Friday typists", members: 12), .init(code: "a1b2c3", name: "Night owls", members: 41),
        .init(code: "d4e5f6", name: "Acme Support", members: 7), .init(code: "g7h8i9", name: "Writers' room", members: 23),
        .init(code: "j1k2l3", name: "Ops", members: 3), .init(code: "m4n5o6", name: "Design guild", members: 18),
        .init(code: "p7q8r9", name: "Interns 2026", members: 9), .init(code: "s1t2u3", name: "Lonely org", members: 1),
    ])
    try draw("3-organisation", model(.organisation, signedIn: true) { $0.organisations = .loaded(orgs) })
    var pending = orgs
    pending.yours = [.init(code: "a1b2c3", name: "Night owls", role: "pending")]
    try draw("3-organisation-pending", model(.organisation, signedIn: true) {
        $0.organisations = .loaded(pending)
        $0.organisationNotice = pending.pendingSentence
    })
    try draw("3-organisation-failed", model(.organisation, signedIn: true) {
        $0.organisations = .loaded(orgs)
        $0.organisationFailure = "That name is taken."
        $0.newOrganisation = "Night owls"
    })

    try draw("4-input-monitoring", model(.inputMonitoring, signedIn: true) { $0.permissionAsked = true })
    try draw("4-input-monitoring-granted", model(.inputMonitoring, signedIn: true, permission: true))

    try draw("5-notifications", model(.notifications, signedIn: true, permission: true))
    try draw("5-notifications-refused", model(.notifications, signedIn: true, permission: true) {
        $0.notifications = .refused("denied: turn on notifications for Flurry in System Settings → Notifications")
    })

    try draw("6-extras", model(.extras, signedIn: true, permission: true) { $0.offersWords = true })
    try draw("6-extras-duet", model(.extras, signedIn: true, permission: true) { $0.offersWords = true; $0.offersDuet = true })
    try draw("6-extras-failed", model(.extras, signedIn: true, permission: true) {
        $0.extrasApplied = true
        $0.extrasProblems = ["Open at login is NOT on yet: macOS wants you to approve it in System Settings, General, Login Items.",
                             "The editor extension did NOT install in Cursor: command failed"]
    })

    try draw("7-first-minute", model(.firstMinute, signedIn: true, permission: true) {
        $0.warmUp.target = "water bring there house after again little paper only"
        $0.warmUp.typed = "water bring thare ho"
        $0.warmUp.seconds = 23.4
        $0.warmUp.characters = 70
        $0.warmUp.keystrokes = 72
        $0.warmUp.errors = 3
    })

    let rows = [("quiet_keys", 78.4), ("mara-types", 71.9), ("demo_you", 66.2), ("tab_not_spaces", 61.0), ("o11y", 58.7)]
        .enumerated().map { BoardsCache.Row(rank: $0.offset + 1, handle: $0.element.0, value: $0.element.1, activeMinutes: 4) }
    let standing = SetupStanding(rank: 3, ranked: 6, wpm: 66.2, orgName: "Friday typists", orgRank: 1, orgRanked: 4, top: rows, handle: "demo_you")
    try draw("8-done", model(.done, signedIn: true, permission: true) { $0.outcome = .standing(standing) })
    try draw("8-done-failed", model(.done, signedIn: true, permission: true) {
        $0.outcome = .failed(what: "Your first minute was NOT sent.", why: "could not reach the board: The Internet connection appears to be offline.",
                             fix: "Flurry sends your days by itself every hour; Boards in the dashboard shows the result.")
    })
    try draw("8-done-skipped", model(.done) {
        $0.outcome = .skipped
        $0.doneNotes = ["You are not signed in, so you are not on the board. Sign in from Boards in the dashboard.",
                        "Input Monitoring is off, so Flurry is not measuring yet. Click Flurry in the menu bar, then Set up Flurry."]
    })
}
