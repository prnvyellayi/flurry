import Foundation
import FlurryCore
import FlurryStore

/// `flurry board …`: leaderboards. This tool opens no connection itself; it starts
/// `flurry-sync`, found beside it, and lets that program's output through.
func boardCommand() throws -> Int32 {
    let subcommand = arguments.isEmpty ? "ranks" : arguments.removeFirst()
    let known = ["ranks", "signin", "handle", "server", "register", "create", "join", "leave", "preview", "push", "hide", "delete-me"]
    guard known.contains(subcommand) else {
        throw CLIError(message: "Unknown board command \"\(subcommand)\". Use one of: \(known.joined(separator: ", ")).", code: 2)
    }
    guard SyncTool.url != nil else {
        throw CLIError(message: "\(SyncTool.name) is missing: it should sit beside the flurry command. Leaderboards cannot work without it.")
    }
    if subcommand == "delete-me",
       !confirm("This deletes your handle, your board memberships and every day you sent from the server, and removes boards.json from this Mac.") {
        print(Term.dim("Nothing was deleted."))
        return 0
    }
    if subcommand == "signin" {
        return signIn(provider: arguments.first)
    }
    return SyncTool.run([subcommand] + arguments, databaseURL: Store.defaultURL, capture: false).status
}

/// What `signIn` returns when a person who was required to sign in chose to stop instead.
let signInQuit: Int32 = 130

/// Signs in through the browser and, for a new account, asks for the public handle. Returns the
/// exit status. With no provider named it asks, when there is a terminal to ask on. `required`
/// (setup) takes away the ways to walk off: the questions repeat until they are answered.
func signIn(provider named: String?, required: Bool = false) -> Int32 {
    var provider = named
    while required, provider == nil, isatty(0) != 0 {
        print(Term.step("Sign in with  1) GitHub   2) Google   (quit stops setup): "), terminator: "")
        // End of input (Ctrl-D) counts as quit.
        guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return signInQuit }
        switch answer {
        case "1", "github": provider = "github"
        case "2", "google": provider = "google"
        case "quit", "q": return signInQuit
        default: print(Term.caution("Type 1 for GitHub or 2 for Google."))
        }
    }
    if provider == nil {
        guard isatty(0) != 0 else {
            warnLoud("Say which: flurry board signin github, or flurry board signin google.")
            return 2
        }
        print(Term.step("Sign in with  1) GitHub   2) Google : "), terminator: "")
        switch readLine()?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "github": provider = "github"
        case "2", "google": provider = "google"
        default:
            print(Term.dim("Nothing was sent."))
            return 0
        }
    }
    let status = SyncTool.run(["signin", provider ?? ""], databaseURL: Store.defaultURL, capture: false).status
    guard status == 3 else { return status }
    // Signed in for the first time: the account has no handle yet.
    guard isatty(0) != 0 else { return 0 }
    while BoardsFiles().loadSignIn()?.needsHandle == true {
        print(Term.step(required ? "Handle (public; 3 to 24 letters, digits, _ or -): "
                                 : "Handle (public; 3 to 24 letters, digits, _ or -), or Return to stop: "), terminator: "")
        guard let typed = readLine() else { return 1 }
        let handle = typed.trimmingCharacters(in: .whitespaces)
        if required, handle.isEmpty { continue }
        guard !handle.isEmpty else {
            print(Term.caution("No handle taken. `flurry board handle <name>` finishes within 10 minutes of signing in."))
            return 0
        }
        if SyncTool.run(["handle", handle], databaseURL: Store.defaultURL, capture: false).status == 0 { return 0 }
    }
    warnLoud("The sign-in ran out of time. Start again with `flurry board signin`.")
    return 1
}
