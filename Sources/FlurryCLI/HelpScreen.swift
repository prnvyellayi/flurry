import FlurryCore
import Foundation

public enum HelpScreen {
    /// `■■  flurry 0.1.9`
    public static func titleLine(_ style: Style, version: String?) -> String {
        Style.margin + style.textMark + "  " + style.bold("flurry") + (version.map { " " + $0 } ?? "")
    }

    /// The short list: the commands most people use, in two groups, and where the rest is.
    public static func short(_ style: Style, version: String?) -> [String] {
        let groups: [(String, [(String, String)])] = [
            ("Look", [
                ("today", "today at a glance"), ("week", "the last seven days"), ("report", "last week against the one before"),
                ("board", "your rank on the global board"), ("open", "the dashboard"),
            ]),
            ("Control", [
                ("pause 1h", "stop measuring; resume starts again"), ("goal", "daily goal and streak"),
                ("status", "is it running, and why not"), ("setup", "set up, or repair a broken install"),
            ]),
        ]
        var lines = ["", titleLine(style, version: version)]
        for (title, entries) in groups {
            lines.append("")
            lines.append(Style.margin + style.bold(title))
            for (command, text) in entries {
                lines.append(Style.margin + "  " + Style.pad(style.bold(command), 11) + style.dim(text))
            }
        }
        lines.append("")
        lines.append(Style.margin + style.dim(Style.pad("Every command", 16)) + "flurry help all")
        lines.append(Style.margin + style.dim(Style.pad("Guide", 16)) + style.link("/guide"))
        lines.append(Style.margin + style.dim(Style.pad("Something broken", 16)) + " flurry feedback")
        lines.append("")
        return lines
    }

    /// The same commands as the plain help text, in groups. A command with a long name wraps on its own line.
    public static let groups: [(title: String, entries: [(command: String, text: String)])] = [
        ("Getting started", [
            ("flurry setup", "Accept the privacy rules, grant the permission, start at login"),
            ("flurry status", "Is capture running, current mode, permission state"),
            ("flurry open", "Open the dashboard"),
            ("flurry link", "Put the flurry command on your PATH"),
        ]),
        ("Your numbers", [
            ("flurry today", "Today at a glance; --full for everything"),
            ("flurry week", "The last seven days; --full for peak hours and letter pairs"),
            ("flurry report", "Last complete week against the one before, with one tip"),
            ("flurry report notify [on|off]", "Post that report as a notification once a week, from Monday 09:00"),
            ("flurry practice [<pair>|stats]", "Type drills for the letter pairs that cost you most; `stats` prints the pairs and whether it carries over"),
            ("flurry card [--out <path>] [--dark]", "Write last week's totals as a PNG to share (default flurry-week.png)"),
            ("flurry keyboards [--days N]", "Speed and accuracy per keyboard and keyboard layout"),
            ("flurry coach [--days N]", "Shortcuts that would replace long runs of arrow keys and deletes in code"),
            ("flurry editor [--days N]", "Per-language typing and error changes from the editor extension"),
        ]),
        ("Goals and breaks", [
            ("flurry goal", "Daily goal, today's progress and streak"),
            ("flurry goal minutes <n>", "Aim for n minutes of active typing a day; `words <n>` for correct words; `off` to clear"),
            ("flurry breaks [<min>|off]", "Remind you to take a break after that many minutes at the keyboard (10 to 180)"),
            ("flurry fatigue [on|off]", "Nudge you to take a break when typing slows and corrections rise in a session"),
            ("flurry voice [--days N]", "Dictation: time saved, voice speed, fix rate, share and streak; `voice words on|off` counts real words; `voice duet on|off` counts what you say in Claude Duet"),
        ]),
        ("Capture", [
            ("flurry pause [duration]", "Pause capture, for example: flurry pause 1h"),
            ("flurry resume", "Resume capture"),
            ("flurry login [on|off]", "Start Flurry at login; with no argument, show the current state"),
            ("flurry extension", "Install the editor extension in Cursor, VS Code, Windsurf, VSCodium"),
        ]),
        ("Modes and apps", [
            ("flurry modes", "List app-to-mode rules"),
            ("flurry modes set <app> <mode>", "Measure an app as a mode"),
            ("flurry modes reset <app>", "Put an app back on its default rule"),
            ("flurry modes add <name> [--token]", "Add a custom mode"),
            ("flurry exclude [app]", "Record nothing in an app; with no app, list exclusions"),
        ]),
        ("Export and sync", [
            ("flurry export [hourly|keys|bigrams] [--csv|--json] [--days N]", "Hourly totals, key stats or letter pairs, as CSV or JSON"),
            ("flurry export activitywatch [--days N] [--out <path>]", "Hourly totals as an ActivityWatch bucket file"),
            ("flurry sync", "Sync totals between your Macs through a folder: folder <path>, name <label>, now, off"),
            ("flurry today|week --all-macs", "Add your other Macs' totals from the sync folder, listed per Mac"),
        ]),
        ("Leaderboards", [
            ("flurry board [server <url>|register <handle>|create <name>|join <code>|leave <code>|preview|push|hide on|off|picture on|off|notify on|off|nudge on|off|org|voice|delete-me]",
             "Opt-in leaderboards; with no argument, show your rankings"),
        ]),
        ("Housekeeping", [
            ("flurry store", "Show exactly what is stored; --delete-all removes it"),
            ("flurry update [check|status|on|off]", "Check for a newer Flurry and install it, stats backed up first; on|off sets the daily automatic update"),
            ("flurry feedback [open]", "Where to report a problem, with details of this install to send along"),
            ("flurry uninstall", "Remove the app, its login item and all local data"),
        ]),
    ]

    /// `flurry help all`: every command, in groups, every line within the terminal's width.
    public static func all(_ style: Style, version: String?) -> [String] {
        let width = min(style.columns, 100)
        let column = 32
        func styleCommand(_ text: String) -> String {
            text.hasPrefix("flurry ") ? style.dim("flurry ") + style.bold(String(text.dropFirst(7))) : style.bold(text)
        }
        var lines = ["", titleLine(style, version: version), Style.margin + style.dim("Counts and timings only; never what you type.")]
        for group in groups {
            lines.append("")
            lines.append(Style.margin + style.bold(group.title))
            for entry in group.entries {
                if entry.command.count < column - 1, width - 4 - column >= 28 {
                    let described = wrap(entry.text, width: width - 4 - column)
                    lines.append("    " + Style.pad(styleCommand(entry.command), column) + style.dim(described[0]))
                    for more in described.dropFirst() { lines.append("    " + String(repeating: " ", count: column) + style.dim(more)) }
                } else {
                    // Too long for the column: the command wraps on its own lines, the text sits under it.
                    for (index, line) in wrap(entry.command, width: width - 8).enumerated() {
                        lines.append("    " + (index == 0 ? styleCommand(line) : "    " + style.bold(line)))
                    }
                    for line in wrap(entry.text, width: width - 8) { lines.append("        " + style.dim(line)) }
                }
            }
        }
        lines.append("")
        for line in wrap("Every command accepts --json. Add --yes to skip confirmation prompts.", width: width - 2) {
            lines.append(Style.margin + line.replacingOccurrences(of: "--json", with: style.bold("--json")).replacingOccurrences(of: "--yes", with: style.bold("--yes")))
        }
        lines.append(Style.margin + style.dim("Guide  ") + style.link("/guide"))
        lines.append("")
        return lines
    }

    /// Words wrapped to a width; a word is never split.
    static func wrap(_ text: String, width: Int) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ").map(String.init) {
            if !line.isEmpty, line.count + 1 + word.count > width {
                lines.append(line)
                line = ""
            }
            line += (line.isEmpty ? "" : " ") + word
        }
        lines.append(line)
        return lines
    }
}
