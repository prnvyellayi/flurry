import Foundation

/// The help text a pipe or a script gets: unchanged since before the terminal screens were redesigned.
/// A test pins it, so a change to it is a decision.
public enum PlainHelp {
    public static let text = """
flurry: typing stats from real work. Counts and timings only; never what you type.

  flurry setup                 Accept the privacy rules, grant the permission, start at login
  flurry status                Is capture running, current mode, permission state
  flurry today                 Today's net WPM, accuracy, active, session and blind time, split by mode
  flurry week                  7-day summary with peak hours and the costliest letter pairs
  flurry report                Last complete week against the one before, with one tip
  flurry report notify [on|off]  Post that report as a notification once a week, from Monday 09:00
  flurry practice [<pair>|stats]  Type drills for the letter pairs that cost you most; `stats` prints the pairs and whether it carries over
  flurry card [--out <path>] [--dark]   Write last week's totals as a PNG to share (default flurry-week.png)
  flurry goal                  Daily goal, today's progress and streak
  flurry goal minutes <n>      Aim for n minutes of active typing a day; `words <n>` for correct words; `off` to clear
  flurry breaks [<min>|off]    Remind you to take a break after that many minutes at the keyboard (10 to 180)
  flurry fatigue [on|off]      Nudge you to take a break when typing slows and corrections rise in a session
  flurry voice [--days N]      Dictation: time saved, voice speed, fix rate, share and streak; `voice words on|off` counts real words; `voice duet on|off` counts what you say in Claude Duet
  flurry pause [duration]      Pause capture, for example: flurry pause 1h
  flurry resume                Resume capture
  flurry keyboards [--days N]  Speed and accuracy per keyboard and keyboard layout
  flurry coach [--days N]      Shortcuts that would replace long runs of arrow keys and deletes in code
  flurry editor [--days N]     Per-language typing and error changes from the editor extension
  flurry extension             Install the editor extension in Cursor, VS Code, Windsurf, VSCodium
  flurry link                  Put the flurry command on your PATH
  flurry login [on|off]        Start Flurry at login; with no argument, show the current state
  flurry modes                 List app-to-mode rules
  flurry modes set <app> <mode>    Measure an app as a mode
  flurry modes reset <app>         Put an app back on its default rule
  flurry modes add <name> [--token]  Add a custom mode
  flurry exclude [app]         Record nothing in an app; with no app, list exclusions
  flurry export [hourly|keys|bigrams] [--csv|--json] [--days N]
  flurry export activitywatch [--days N] [--out <path>]   Hourly totals as an ActivityWatch bucket file
  flurry sync                  Sync totals between your Macs through a folder: folder <path>, name <label>, now, off
  flurry today|week --all-macs Add your other Macs' totals from the sync folder, listed per Mac
  flurry store                 Show exactly what is stored; --delete-all removes it
  flurry open                  Open the dashboard
  flurry board [server <url>|register <handle>|create <name>|join <code>|leave <code>|preview|push|hide on|off|picture on|off|notify on|off|nudge on|off|org|voice|delete-me]
                                Opt-in leaderboards; with no argument, show your rankings
  flurry update [check|status|on|off]  Check for a newer Flurry and install it, stats backed up first; on|off sets the automatic update
  flurry feedback [open]       Where to report a problem, with details of this install to send along
  flurry uninstall             Remove the app, its login item and all local data

  Every command accepts --json. Add --yes to skip confirmation prompts.
"""
}
