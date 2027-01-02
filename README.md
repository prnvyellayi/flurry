# Flurry

A macOS menu-bar app that measures how you type during real work: speed, accuracy, which keys and
letter pairs cost you time, and when in the day you type best. It stores counts and timings only,
never what you type. "Flurry" is a working name.

This repository is the first build from the PRD. It covers the capture engine, storage, the
menu-bar agent, the dashboard and the `flurry` command-line tool. See [Status](#status-as-of-2026-12-08) for what
is verified, what is written but unverified, and what is not built.

## Install

```sh
make install
```

That one command builds the app, copies it to `/Applications`, and runs `flurry setup`, which:

1. shows the privacy rules and asks you to agree;
2. starts Flurry and opens System Settings at Input Monitoring. Switching Flurry on there is the
   one step you do by hand: macOS lets no installer grant it;
3. waits for the permission (`flurry status` shows whether keys are arriving);
4. turns on start at login;
5. puts the `flurry` command on your PATH;
6. offers to install the editor extension in Cursor, VS Code, Windsurf and VSCodium, whichever
   you have.

To install a released build instead of building from source, the same script checks the download
against its published checksum first:

```sh
scripts/install.sh --from Flurry.zip --sha256 <checksum>
```

`make release` produces that zip and checksum.

### For people without this repository

One command installs the newest release:

```sh
curl -fsSL https://flurry.prnvyellayi.dev/install.sh | sh
```

It downloads `Flurry.zip` and `Flurry.zip.sha256` from the release address, refuses anything
that is not https, checks the download against its checksum and the app's code signature, checks
the Mac's macOS version and processor, installs to `/Applications`, and runs `flurry setup`.

Releases are what `make release` leaves in `build/release`: `Flurry.zip`, its checksum and the manifest
`latest.json`, copied to `server/public/download/` for the site to serve. The build is universal (Apple
Silicon and Intel; the Intel half has been built but never run), signed with one self-signed certificate
and not notarized (see [Updates](#updates)). Until there is an Apple Developer ID behind it, the desktop
widgets do not load, and a download made in a browser would be stopped by Gatekeeper; `curl` does not mark
what it downloads, so the command above is not. A Homebrew cask needs a notarized build as well.

### Homebrew cask

`scripts/make-cask.sh <https download url> [homepage url]` writes `build/flurry.rb`, a cask for
the zip from `make release`: the version read from the app inside the zip, the zip's sha256, the
url (with the version written as `#{version}` where the url repeats it), the app, a `binary`
stanza that links the `flurry` command, and a `zap` stanza for the data folder and the login
item. It stops if `build/Flurry.zip` is missing, is not the app's zip, or no longer matches the
checksum `make release` wrote beside it.

**A cask needs a notarized build to pass Gatekeeper.** Homebrew no longer lets a cask skip
quarantine, so an app that is only ad-hoc signed, as `make release` builds it here, is blocked
on first launch. Notarizing needs an Apple Developer ID, which this project does not have yet.
Until then the generated cask is good for checking the cask, not for publishing. If `flurry
setup` already linked the command into Homebrew's `bin`, the cask's `binary` stanza will find a
link there that it did not make.

## Build and run

Requires macOS 14 or later and Swift 5.9.

```sh
make test     # unit tests (needs Xcode installed for XCTest)
make app      # builds build/Flurry.app, ad-hoc signed
make run      # builds and opens it
make demo     # simulated typing in a throwaway database, dashboard rendered to build/demo/screens
```

Flurry lives in the menu bar and opens no window of its own. Click its menu-bar item for a
panel with today's speed, accuracy, typing time, speed by hour and a split by mode; the full
dashboard is one button away. Opening the app again just drops that panel down.

On first launch the app shows its privacy rules. After you agree, macOS asks for Input Monitoring
(System Settings → Privacy & Security). Until that is granted the menu bar reads "Needs permission"
and nothing is measured.

The CLI is inside the bundle: `build/Flurry.app/Contents/MacOS/flurry help`.

macOS ties the Input Monitoring grant to the app's code signature. Run `scripts/dev-signing.sh`
once to create a signing identity for this Mac; builds then keep the grant across rebuilds.
Without it each build is ad-hoc signed and you have to grant the permission again every time.
Releases use a separate identity, see [Updates](#updates).

## Layout

| Path | What it is |
| --- | --- |
| `Sources/FlurryCore` | The engine: key classification, the 3-second burst rule, clean words, error attribution, mode rules, metrics. Pure Foundation, no I/O. |
| `Sources/FlurryStore` | SQLite storage of aggregates, settings and agent state. |
| `Sources/FlurrySystem` | Adapters to macOS: the clean-word check backed by the system spell checker, and the probes for Secure Input, attached keyboards and layout, and microphone use. |
| `Sources/FlurryUpdate` | Updates: version comparison, the release manifest's validation, the rollout bucket, the trust check on a downloaded bundle, the stats backup and fingerprint, the swap and the rollback. No network code. |
| `Sources/FlurryUI` | SwiftUI dashboard and the guided setup window (`SetupView`). Talks only to the store, never to the event tap. |
| `Sources/FlurryAgent` | The menu-bar agent: event tap, capture control, status item, hotkey. |
| `Sources/FlurryWidgetViews` | What the desktop widgets draw, in plain SwiftUI. Reads a `WidgetSnapshot`, nothing else. |
| `Sources/FlurryWidgets` | The WidgetKit extension. `scripts/bundle.sh` wraps it into `Flurry.app/Contents/PlugIns/FlurryWidgets.appex`. |
| `Sources/flurry` | The CLI. |
| `Sources/flurry-sync` | Leaderboard sync: the only target with network code. The agent, the CLI and the dashboard start it as a child process. |
| `server` | The leaderboard service and its two web pages, the global board and Stats. SQLite on one machine, MongoDB on Vercel; see [Leaderboards](#leaderboards). |
| `editor-extension` | Optional VS Code / Cursor extension: language, typed versus inserted characters, error changes. |
| `Sources/flurry-dev` | Developer tool: simulated data, offscreen dashboard and widget renders, a Secure Input probe test, and the keyboard and microphone probes printed. Not shipped. |

Data lives in `~/Library/Application Support/Flurry/flurry.sqlite`, readable by the owner only.
Set `FLURRY_DB` to point every binary at a different file.

## The first rank, and the morning notification

- **Setup ends with a minute of typing.** For someone signed in, `flurry setup` finishes with a
  warm-up: lines of everyday words until 64 seconds of typing have gone by (Esc skips). It is real
  typing and it is counted: while it runs the CLI keeps a `practiceHold` with `countAs: "prose"`, and
  the agent measures the terminal as prose instead of in lines. Setup then waits for the burst to be
  saved, runs `flurry-sync push` and `ranks`, prints the board and says "You start at #N". A drill
  (`flurry practice`) is the opposite: its hold has no `countAs` and nothing typed in it is counted.
- **A notification each morning.** The first time the agent runs on or after 09:00 it posts the
  person's place on the global board this week (speed, all typing), in one of a few wordings, made
  from ranks and speeds alone: it names nobody. Only for someone signed in whose rank is not hidden,
  and only from rankings fetched in the last 3 hours for the current week. It is on by default
  (`flurry board notify off`, or the switch under Apps & modes); the first time it is due, the agent
  asks macOS once for permission to notify.
- **Personal chat is out of the speed.** People chat in whatever language and spelling they like
  (Hinglish, Telugu in English letters), which the dictionary counts as misspelt. The Chat mode
  (`Mode.countsForSpeed` is false for it) is still measured and shown as its own row with its time,
  but is in no sentence speed, peak hours or weekly-report speed, is never sent (`Boards.days`
  drops it), and the server leaves it out of days taken in and of days stored earlier
  (`OFF_BOARD_MODES`). Slack and Teams count as Prose: chat at work is written like the rest of it.
- **Organisations.** A board with a public, unique name (`POST /v1/orgs`), listed to anyone signed
  in (`GET /v1/orgs`, with member counts). `flurry setup` asks which one to join, or to start one,
  after sign-in; `flurry board org` asks again. A person can be in up to five, those they
  are waiting to be let into included; an admin of several names the one a command is about with
  `--org <name or code>`, and the notifications quote the one with the most people ranked. Whoever starts one is
  its admin; joining is a request (`role: pending`, not ranked, cannot read the ranking) until an
  admin lets the person in: `flurry board org members | allow <handle name>... | allow --all |
  remove | admin | unadmin`. When the last admin leaves, the member whose handle name sorts first
  takes over. The morning notification gives both places, and tells an admin how many are waiting.
- **Dictations.** When a dictation app (Wispr Flow, Willow and the like) types for the person,
  the agent counts it. It learns this from two facts: CoreAudio says which app is recording
  (`MicrophoneWatcher`, by notification, no audio stream), and the key tap sees that same app
  send a paste or characters right after (`DictationDetector`). A call never pastes and a text
  expander never records, so neither counts. **Voice in Claude Duet** is the one case read
  another way, and only with `flurry voice duet on` and the Accessibility permission: a voice
  chat there puts the words into Duet's own chat and never pastes, so while Duet records
  `DuetChatReader` looks once a second at the person's own messages in its window (the elements
  marked `aibo-user-bubble`; no other element's text is asked for, so the assistant's replies are
  never read) and `DuetVoiceCounter` counts each newly spoken one once: its words, measured, and
  a speaking time reckoned from them at the person's measured speaking pace, or 150 words a
  minute, because the message arrives whole. Typed messages are not counted. The labels it
  relies on are Duet's own English ones and not a published interface; when they do not match,
  nothing is counted. Voice chats in the Claude and ChatGPT apps, or in a browser, are not
  counted at all: nothing there can be read, and a guess from microphone time is not a count.
  Nobody has to find the switch (`DuetOffer`): with Duet on the Mac, setup asks (a switch on
  the goal screen of the window, a y/n in `flurry setup`; `--yes` does not answer it), and the
  running app asks once in an alert when Duet turns up later or an update brings the feature,
  ten minutes or more after the rules were agreed to and never while setup is open or capture
  is paused. The answer, or using the switch, sets `duetVoiceOffered` and it is never asked again.
  Stored per hour in `voice`: how many, and the
  seconds spent speaking. Shown as "Voice" in `flurry today` and `flurry week`, in the menu-bar
  panel and as a Dictations tile on the dashboard. A signed-in Mac sends each day's two numbers
  with its totals (`"voice": {"dictations", "seconds"}`, optional in the day's body), and the
  boards have a fourth ranking, `metric=voice`: minutes spoken, with no modes and no minimum of
  typing. Voice is a board of its own on the website (Typing | Voice), with nine rankings, time
  saved first: `voice_saved`, `voice_faster`, `voice_speed`, `voice_fix` (fewest first),
  `voice_share`, `voice`, `voice_count`, `voice_avg`, `voice_days`. `flurry board voice` prints the
  time-saved ranking. With `countDictatedWords` on the
  agent counts the words of each dictation from the clipboard, in memory, and a day also sends
  `words` with `counted_seconds`; `fixes` (delete keys within 30 s of a dictation) is always
  sent. Figures built on words are marked "≈" for anyone whose words were reckoned at 150 a
  minute rather than counted. That estimate runs for as long as the microphone is on, pauses
  included, so it can put time saved too high; so Flurry asks everyone to count
  (`WordCountOffer`), and never switches it on silently: setup has the switch, already on, and
  the running app asks once, in an alert with one press for yes, anyone who has counting off
  and was never asked (ten minutes after consent at the earliest, not while setup is open or
  capture is paused). The answer, or using the switch (`flurry voice words on|off`, the Voice
  page), sets `wordCountOffered` and it is never asked again. `flurry voice` prints one person's figures. Needs macOS 14.2
  or later for the per-app recording state; on older systems nothing is counted. `flurry-dev
  voice-watch <seconds>` runs the same detector live for checking against a real app.
- **A nudge after an hour away.** When no key has been seen for an hour, between 09:00 and 21:00,
  the agent posts one notification calling the person back to the board, once for each quiet spell.
  A Mac that slept through the hour says nothing on waking. Same conditions as the morning one:
  signed in, capture not paused, macOS allowing notifications. `flurry board nudge off` stops it.
  Clicking either notification opens the board in the browser; the agent opens the address and
  makes no connection itself.
- **Setup asks for notifications.** After the checklist, `flurry setup` has the agent ask macOS
  whether Flurry may notify and waits up to a minute for the answer; a refusal does not stop setup.
- **Setup inside the app.** Opening Flurry before it is set up (a `.dmg` install, no terminal) shows a
  guided window, `SetupView` in `Sources/FlurryUI/SetupView.swift`: the rules, sign-in, organisation,
  Input Monitoring, notifications, login item and editor extension, a first minute of typing, and the
  rank. Which screen follows which is `SetupFlow` in `FlurryCore`. The screen reached is kept in the
  store (`setup_step`), because macOS tells a running app about a newly granted Input Monitoring only
  after a restart: "I've turned it on" relaunches Flurry and the window opens on the same screen. The
  first minute is typed in Flurry's own window, which capture excludes; for those minutes only, a
  `practiceHold` naming Flurry's own bundle id and `countAs: "prose"` makes the agent count it
  (`UserSettings.countsOwnWindow`). The hold is withdrawn when the window loses focus or the screen is
  left, so the dashboard's Practice view stays uncounted. `flurry setup` in a terminal is unchanged.

## Reporting a problem

Flurry sends no error reports, so a failure on someone's Mac is only known when they say so.
`flurry feedback` prints where to report it (this repository's issues) and a few lines about the
install to send along: versions, how the app is signed, the permission, whether the agent runs, the
count of key events, the last update's result. Nothing typed, no stats, no handle, and the home
folder is written as `~`. `flurry feedback open` opens the new-issue page with those lines filled in;
nothing is sent until the person submits it. Setup points to it when it stops, and so does
`flurry update status` after a failed update.

## Updates

Flurry updates itself, in steps that keep your stats intact. The agent asks `flurry-boards.vercel.app` every few
hours (5 minutes after launch, then about every 4 hours, by the clock, so sleep does not delay it, and
when the menu-bar panel is opened, at most every half hour) whether a newer version exists. A newer
version shows in the panel with an "Update now" button, which installs it without waiting for a quiet keyboard. The
request carries nothing about you or your typing: a plain GET with the user agent `Flurry`, no identifier
and no version. `flurry update off` stops it. `flurry update` does the same by hand.

```sh
flurry update                # check, show "0.1.9 → 0.2.0" and the notes, confirm (--yes skips), install
flurry update check          # look only
flurry update status         # automatic on or off, current, available, last check and result, backups kept
flurry update on|off         # the daily automatic update; also a switch under Apps & modes
flurry update --auto         # what the agent runs: no prompts, quiet unless it fails
```

How an update goes:

1. **Check.** `flurry-sync update check` fetches `/download/latest.json` (at most 64 KB) from the public
   service (`FLURRY_UPDATE_BASE` replaces the address for tests; https only, except localhost). Every
   field is validated and a manifest with any bad field is refused whole.
2. **Rollout.** Each Mac makes a random number from 1 to 100 once, kept in `updates/bucket` and never
   sent anywhere. The automatic path installs only when that number is at most the manifest's `rollout`
   percentage. `flurry update` by hand ignores it. `make rollout PERCENT=0` halts a rollout.
3. **Fetch.** `flurry-sync update fetch` downloads the zip named by the manifest (a `/download/` path on
   the same host), holds it to the manifest's size while streaming, checks its SHA-256, unpacks it with
   `ditto` and requires exactly one `Flurry.app`. Anything wrong deletes it. Nothing from the download is run.
4. **Trust.** The new bundle must have the running app's bundle identifier, the version the manifest
   names, a valid strict deep code signature, and must satisfy the running app's own designated
   requirement. No other key is embedded. The automatic path requires all of it.
5. **Back up.** The write-ahead log is folded in and the database is copied with `VACUUM INTO` to
   `backups/flurry-before-<version>-<UTC time>.sqlite` (the newest 3 are kept). A fingerprint (row count and
   the sum of every numeric column, per stats table) of the live database must equal the backup's.
6. **Swap.** The agent is asked to quit (it flushes first; 10 seconds). The old app moves to
   `updates/previous/Flurry.app` and the new one takes its place. The agent starts again without being
   brought to the front and must report in within 20 seconds, or the old app is put back.
7. **Check the stats.** Every table's rows and sums must be at least the backup's and no row from the
   backup may be missing. If not, the agent is stopped, the backup is restored, the old app is put back
   and the version is recorded as failed, loudly. A failed version is not retried automatically.

The agent waits until there has been no key event for 5 minutes before it starts `flurry update --auto`, in
a session of its own so it outlives the agent. A Mac that cannot update itself (`autoUpdate` off, or an
ad-hoc copy) shows one quiet line in the menu-bar panel, "Version X is available · flurry update". After an
update the agent posts "Flurry updated to X" if notifications are already allowed (it never asks), and the
panel says so for the rest of the day. If Input Monitoring was granted before an update and is not after
it, `flurry status` says "NOT measuring: the update dropped the Input Monitoring permission", the panel
shows its needs-permission state, and a notification is posted.

A database written by a newer Flurry is refused by an older build ("this database was written by a newer
Flurry; update Flurry"), which is why a rollback restores the backup if the new version had migrated it.

**Everything the updater reads or writes can be redirected for tests:** `FLURRY_DB` (the data folder is its
folder), `FLURRY_APP` (the app to inspect and replace), `FLURRY_UPDATE_BASE`, and the test hook
`FLURRY_UPDATE_TEST_FORCE_MISMATCH=1`.

### How a release is signed

There is no Apple Developer account, so no Developer ID and no notarization. Every release is instead signed
with one self-signed certificate, "Flurry Release Signing". macOS ties the Input Monitoring grant to an
app's designated requirement (bundle identifier plus the certificate's hash), and an ad-hoc build's
requirement is its code hash, which changes with every build. Releases signed with the same certificate
therefore share a requirement, so an update from one to the next keeps the grant. **This has only been
observed on the developer's own Mac; it has not been shown on any other.** The same certificate is the
update's trust anchor. A copy installed before signed releases is ad hoc: it cannot update itself
automatically, `flurry update` by hand does a reduced check (SHA-256, valid signature, bundle id, version)
and warns first that macOS will ask for Input Monitoring once more.

```sh
scripts/release-signing.sh                  # once: make the identity in its own keychain
scripts/release-signing.sh --export <dir>   # back it up: a password-protected .p12 and the password
make release                                # signs with it; FAILS if it does not exist
ROLLOUT=10 RELEASE_NOTES="One line." make release   # offer it to about 10% of Macs
make rollout PERCENT=50                     # rewrites only `rollout` in server/public/download/latest.json; 0 halts
```

`make release` refuses to build without the identity. `FLURRY_ALLOW_ADHOC_RELEASE=1` permits an ad-hoc
release with a loud warning that updates from it drop the permission. **Back up the key.** Losing it means a
new certificate, a different requirement, and every user re-grants Input Monitoring once. `make rollout`
and `make release` change files only; deploying the site is what publishes them.

`scripts/update-e2e.sh` proves the update path on throwaway identities in a scratch folder.

## Leaderboards

Off until you sign in. The app uses the public service at
`https://flurry-boards.vercel.app`, whose `/board` page shows the global board (the front page shows its top rows), ranked over a day, a week
or a month (`?day=yyyy-mm-dd`, `?week=yyyy-Www`, `?month=yyyy-mm` on `/v1/public/global`). Each ranked row carries the
days of the period with typing, the speed and accuracy over it, and the rank held in the period before;
`/board?you=<handle>` marks that row, and `flurry board` prints the link that way. You join by signing
in with GitHub or Google. `flurry setup` requires it as its second step, before anything is
switched on: it keeps asking until you are signed in, and typing `quit` there stops setup with
nothing changed (run without a terminal, or with `--yes`, setup cannot sign in and says so).
Someone who opens the app without running setup sees the two buttons across the top of the
dashboard until they sign in or wave them away, and `flurry board signin` does it from Terminal. The browser opens, you sign in there, check that the page shows the same
four-character code Flurry shows, and press Continue; the first time, you then pick a handle.
Signing in puts you on the global board and starts the hourly send of daily totals.

The service asks GitHub for no scope and Google for `openid profile`, and keeps the account's
number there (`github:123`), so the same person gets the same handle back on another Mac, and for
Google the address of the profile picture. It never asks for an email and keeps no name. The board
shows the account's profile picture beside the handle: `/v1/public/avatar/<handle>` fetches it from
GitHub (by account number) or Google and passes it on, so a visitor's browser talks to this site
alone and the address does not give the account away. `flurry board picture off` (`PUT /v1/me
{"picture": false}`) removes it, and a hidden rank has none. People who signed in with Google
before this have no picture until they sign in again. Signing in again on a second Mac
makes new credentials, so the first Mac's stop working until it signs in again.

`flurry board register <handle>` (a handle with no sign-in) works only against a server run
with open registration, which is how `server/flurry_boards.py` runs on your own machine.

```sh
flurry board signin [github|google]          # sign in, pick a handle, join the global board
flurry board server <url>                    # only to use another server; https, except localhost
flurry board preview                         # exactly what would be sent; sends nothing
flurry board register <handle>               # 3 to 24 of A-Z a-z 0-9 _ -; public
flurry board join global                     # or: flurry board create <name>, join <code>
flurry board push                            # the days that changed; the agent also does this every 15 minutes
flurry board                                 # rankings, also saved for the dashboard's Boards section
flurry board hide on|off                     # stay a member, leave every ranked list and the Stats page
flurry board leave <code>                    # leaving your last board deletes what you sent
flurry board delete-me                       # removes handle, memberships and days at once
```

- What is sent, and nothing else: the handle; per day and mode net WPM, accuracy, active minutes,
  clean-word count, median burst WPM and burst count; per day whether the goal was met; and one
  rhythm figure per day and mode (the spread of the gaps between keys) for the macro check. A
  custom mode is sent as `other`, so its name stays on the Mac. Days are sent only while you are on
  a board.
- Ranking: weeks run Monday to Sunday, with an all-time view; 1 active minute in the period and
  mode to be ranked. Speed is the median of daily median-burst WPM weighted by burst count,
  accuracy is weighted by active minutes, consistency is days on goal. A day over 220 net WPM, or
  with a rhythm figure under 0.05 (or none) across 30 active minutes or more, is kept but unranked.
- Requests are signed with HMAC-SHA256 over method, path with query, timestamp and body, under a
  secret kept in `boards.json` beside the database, mode 0600. Signing shows which install sent
  a request, not that a person typed. Boards are for fun, not prizes.
- There is no manager or admin role: a board's creator is a member like any other, and no
  endpoint returns another person's days. The service asks for no email.
- `scripts/boards-e2e.sh` runs the whole flow on localhost with scratch data. Server tests:
  `python3 -m unittest discover -s server/tests`.

Limits of the service as written: no rate limiting on registration or joins, no player reports or
bans, no TLS of its own (it belongs behind something that terminates TLS), no avatar or keyboard
label, no web page for sharing, and a signed request can be replayed within its five-minute
window.

### The service and the web page

`server/flurry_boards.py` is the whole service. It keeps the boards in a SQLite file, or in
MongoDB when the address starts with `mongodb` (that needs `pymongo`; SQLite needs nothing beyond
Python):

```sh
python3 server/flurry_boards.py --db boards.sqlite --port 8787    # then open http://localhost:8787
python3 -m unittest discover -s server/tests                       # SQLite
FLURRY_TEST_MONGO=mongodb://127.0.0.1:27017 python3 -m unittest discover -s server/tests
```

The site has two pages, and each reads one address that answers without a signed request. Private
boards have no public address.

- `/` shows the global board. It reads `/v1/public/global`: rank, handle, figure and active
  minutes for people who are ranked and not hidden.
- `/stats` shows the global board's statistics for a week or all time. It reads
  `/v1/public/stats`: anonymous totals (typists, clean words, active time, bursts, days on goal,
  time and average speed per kind of typing, active minutes per weekday), and seven awards
  (Marathoner, Wordsmith, Sharpshooter, Sprinter, Metronome, Regular, All-rounder), each with its
  winner's handle and the winning figure. An award needs 1 active minute in the period. Hidden
  members are left out of the totals and the awards, as are days marked as machine-typed. Members
  under 1 active minute are in the totals but cannot win. It uses only the figures already listed
  under "What is sent"; nothing new is stored or sent.

Signing in needs `--public-url` (or `FLURRY_PUBLIC_URL`) and, per provider, `GITHUB_CLIENT_ID` and
`GITHUB_CLIENT_SECRET` or `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`, each from an OAuth app whose
callback address is `<public url>/v1/auth/callback/github` or `.../google`.

On Vercel the project's root is `server/`: `api/index.py` runs the service as a function,
`vercel.json` sends `/v1/...` to it and `/stats` to `public/stats.html`, and `public/index.html`
and `public/stats.html` are served as files. The database
address is the project's `MONGODB_URI` environment variable and appears nowhere in the code.
Vercel hands the function a rewritten path, so `api/index.py` puts back the one the caller
signed before the signature is checked.

## Code or sentences

Apps set the mode, but in coding and terminal apps what is typed decides how it is scored. Each
burst there is judged from counts alone (share of code symbols, identifiers shaped like code,
share of dictionary words):

- Code stays under Coding or Terminal and is scored in **lines per minute** (Return presses per
  active minute). There is no word check for code.
- Sentences, such as a prompt to an agent or a commit message, are filed under **Prompting** and
  scored in net words per minute with the dictionary, like any other prose.
- Figures in words per minute that cover several modes (median burst, net speed by day, peak
  hours, the `sentences` object of `--json`) read the dictionary-rule modes only. Gross speed is
  the exception: it is every keystroke ÷ 5, code included.
- A burst too short to judge follows the burst before it if that ended within two minutes, and
  otherwise counts as code.

The thresholds are in `Sources/FlurryCore/TypingKind.swift`. They are a first guess checked on
hand-written examples, not tuned on real typing. Flurry sees key presses, not files, so on its
own it cannot know the file type.

In a coding app with the editor extension installed, the extension decides instead of the guess.
It reports, live, which language is in front and when typing last landed in that document
(`Sources/FlurryCore/EditorHint.swift`). When a burst ends:

- Typing that landed in the document is code, unless the document's language is one written in
  sentences (Markdown, MDX, plain text, LaTeX, reStructuredText, AsciiDoc, commit and rebase
  messages, the source-control box, logs): that is Prompting.
- Typing in the same editor that did not land in the document (the agent chat box, the integrated
  terminal, a search field) is Prompting.
- If the extension has not reported for 12 seconds, or its window is not in front, the guess
  above stands. So does it in terminal apps, where there is no extension.

The live readout in the menu bar still follows the guess while a burst is in progress; the
extension's verdict applies when the burst is filed.

## Editor extension

`editor-extension/` is an optional extension for VS Code, Cursor and other VS Code-based editors.
It tells Flurry what key presses cannot: the language of the file you typed in, how many
characters arrived without being typed, and how many errors appeared and cleared while you typed.
It writes counts only, to a spool folder the app reads; see its README. `flurry editor` shows
the result per language.

It also decides the Coding and Prompting split in coding apps (see "Code or sentences"). For that
each editor window keeps one small live file beside the spool, `<window id>.live`, holding whether
the window is in front, the language of the file in front and when typing last landed in it. The
app reads it when a burst ends (`EditorHintReader`), with the same distrust as spool lines.
`flurry status` shows `Editor ext.` as `connected (python)` while an editor window with the
extension is in front, and `not detected` otherwise, including when the extension is installed
but its editor is not the frontmost window. The per-language counts from the spool still do not
feed the main numbers.

## Goals, breaks, the weekly report and the fatigue nudge

- **Daily goal:** `flurry goal minutes 60` or `flurry goal words 1500` (`off` clears it); also
  on the dashboard overview. Minutes are active typing over all modes; words are clean words in
  sentences, so code does not count. The streak is the number of days in a row the goal was met,
  ending today, or yesterday while today's goal is still open. It is worked out from stored days
  against the goal as it is now, so changing the goal changes the streak.
- **Break reminders:** `flurry breaks 50` (10 to 180 minutes, `off` to stop); also under Apps &
  modes. A notification arrives once a working session, keyboard use with no gap over 5 minutes,
  passes that length, and again after each further full stretch. Only keys Flurry captures count,
  so a long spell in an excluded app or while paused starts a new session. macOS is asked for
  permission to notify when you turn this on, not before. The reminder holds the minute count and
  nothing else.
- **Weekly report:** `flurry report`, and the "Last week" card on the overview. It covers the
  last complete Monday-to-Sunday week against the one before: active time, speed in sentences,
  lines per minute in code, accuracy, the typical burst, the best day (fastest in sentences among
  days with at least 5 minutes of them), peak hours, the costliest letter pair, and one tip. The
  tip is the first that applies: accuracy fell 2 points or more; a letter pair cost over 30
  seconds; a peak window exists.
- **Weekly report notification:** `flurry report notify on` (off by default), or the switch in
  the "Last week" card. The agent posts "Your typing last week" once a week, the first time it is
  running on or after Monday 09:00 local time in a week it has not yet notified for, so a Mac
  that was off on Monday gets it later in the week, and turning the setting on mid-week posts it
  at once. The text is the week's active time, speed in sentences with its change, and the tip
  if there is one (the tip may name one letter pair). Clicking it opens the dashboard. A week
  with nothing typed in the one before it gets no notification. The week notified for is kept in
  the database's key-value table, and nothing is marked as sent until macOS allows notifications.
- **Fatigue nudge:** `flurry fatigue on` (off by default), or the switch beside the break
  controls. Within a working session (keyboard use with no gap over 5 minutes) the agent keeps
  ten-minute windows that hold at least 200 characters. Once there are four, it posts one
  notification per session when the last two together are at least 15% slower, in characters per
  active minute, than the first two and their share of backspaces is at least 1.5 points higher.
  The detector is given the time of each key and whether it was a character or a backspace,
  never the key. Active time uses a fixed 3-second pause rule; a held key counts once.

## Keyboards, the shortcut coach and calls

- **Keyboard and layout:** `flurry keyboards [--days N]` (30 days by default) and the "By
  keyboard and layout" card in the Keyboard section, drawn when there is more than one row, show
  active time, speed (characters in clean words ÷ 5 per active minute, over everything typed,
  code included) and accuracy per keyboard and layout. The layout is the one selected in macOS,
  read again whenever the input source changes. A key event does not say which device sent it,
  so the keyboard is worked out (`KeyboardLabeler`):
  1. No external keyboard attached: "Built-in". The keyboard type the event carries is
     remembered as the built-in keyboard's type (in the key-value table).
  2. No built-in keyboard, as on a desktop Mac: the external keyboard.
  3. Both attached: "Built-in" when the event's keyboard type is the remembered one, otherwise
     the external keyboard; "Unknown" until a type has been remembered.

  "The external keyboard" is its product name when exactly one is attached, otherwise
  "External". Attached keyboards are HID devices whose primary use is a keyboard, read from the
  IORegistry every 5 seconds, which needs no permission. Known limits: an external keyboard of
  the same keyboard type as the built-in one is counted as "Built-in" while both are attached;
  two external keyboards are not told apart; a device that only claims to be a keyboard (some
  mouse receivers) counts as one; a keyboard plugged in is noticed up to 5 seconds late. Typing
  from before this existed is not split.
- **Shortcut coach:** `flurry coach [--days N]` (7 days by default) and a card on the overview,
  drawn only when there is something to say. In coding, terminal and custom token modes the
  engine counts runs of 6 or more plain arrow-key presses, and of 6 or more single-character
  deletes, each less than a second after the one before. ⌥ with an arrow or with Delete is the
  shortcut itself and ends a run, as any other key does. A held key counts once per repeat. The
  counts stay with the app's mode even when the burst around them is filed as Prompting.
- **Calls:** see "How capture works". `flurry today` and `week` print how much typing was during
  calls, their `--json` carries `call_seconds` and `call_chars`, and the overview shows the line.

## How speed is counted

- **Typing time** is the sum of gaps between keystrokes of 3 seconds or less (adjustable). Longer
  pauses are left out entirely.
- **Net WPM**, the headline for sentences = correct words ÷ typing minutes. These are real
  words, not five-character units. A word you typed wrong and then corrected is a correct word:
  what counts is the word as it ended up. Punctuation and spaces are not counted.
- **A word is correct** when its final form is one the system dictionary knows, in your own
  languages. Numbers, tokens with digits and short all-capital abbreviations are taken as correct
  without checking, and so is a word whose start you deleted, since its content is no longer
  known. A name or a term the dictionary does not know counts as not correct; add it to the macOS
  dictionary (right-click, Learn Spelling) and it will count.
- **Gross WPM** stays in five-character units, the usual convention for raw speed, so it is not
  directly comparable with net: real words average a little over five characters with their space.
- **Clean words** (the PRD's term) are words right first time: correct and never corrected. They
  are kept as a figure of their own.
- **Code** counts identifiers as words (brackets and operators are not words) with no dictionary
  check; its headline is lines per minute.

## Practice drills

The dashboard's Practice section builds short drills from the five letter pairs that cost the most
time in the last 7 days (the same ranking as "Costliest pairs": at least 5 uses and one error).
Each drill is a line of 8 words holding the pair, drawn first from Flurry's own list of everyday words
(`CommonWords`, about 1,750) and then from `/usr/share/dict/words` (lowercase,
3 to 8 letters) with a seeded generator, so the same day and round give the same line. That list
is an old dictionary and many of its words are obscure. Without it, the line is made-up patterns
around the pair.

- Drills are typed in Flurry's own window, which capture excludes by default, so practice never
  reaches the real-work numbers. If your own rules assign that window to a mode, the section says
  so and offers no drill.
- While you type it shows speed (characters ÷ 5 per minute since the first key) and accuracy
  (characters matching the line at their position), and marks wrong characters. A line ends when
  as many characters as it holds are typed, right or wrong; the next pair follows.
- The text field's content is held in memory while a line is typed and is never stored. Saved per
  day and pair: lines finished, characters typed, characters that did not match, seconds (table
  `practice`).
- "Is it carrying over?" puts each practised pair's real-work error rate in the 7 days before its
  first practice next to its rate from the day after onwards. It says lower, higher or the same
  only when both sides have at least 50 uses, and never that practice caused it: the PRD notes no
  study shows drills improve everyday typing.
- `flurry practice` runs the same drill in a terminal (`flurry practice th` for a pair you pick;
  Tab skips to the next pair, Esc ends). Keys typed in a terminal are normally captured as real
  work, so while the drill is open it keeps a short-lived `practiceHold` in the settings (renewed
  every 3 seconds, 10 seconds long, dropped a minute after the last key) naming the app in front,
  and the agent switches its key tap off while that app is in front. If the agent does not answer
  within two seconds the drill says, in red, that the lines will also count as terminal typing.
  The typed characters are compared with the line in memory and dropped, as in the dashboard.
- `flurry practice stats`, and `flurry practice` on a pipe, with `NO_COLOR` or with `--json`,
  print the pairs and that table.

## Improve

The dashboard's Improve section (the `Improve` button at the top of the Overview, or the sidebar)
lists up to five places where typing is slipping, each with its figures and one thing to try. It is
worked out from tables the store already holds (`Improvements` in `FlurryCore`, gathered by
`Store.improvements`); nothing new is captured or stored, and no text is involved. A finding is shown
only when its own sample and size minimums are met, so the list is often short or empty; nothing
anywhere promises that the advice will help. Nothing is said at all until there is typing on 3 of
the last 14 days.

| Finding | Computed from | Minimum to appear |
| --- | --- | --- |
| Letter pair costs time | the pair's correction time over the last 7 days (the "Costliest pairs" table); action opens Practice | 30 uses, 3 slips, 10 s lost, two plain letters |
| Accuracy down | deleted over typed characters, last 7 days against the 7 before, overall or in one mode (the largest drop wins) | 2,000 characters in each week; 1.5 points lower |
| Speed down | net wpm (lines per minute in code modes) per mode, same two weeks | 20 minutes of typing in each week; 10% slower |
| Weak hours | two-hour bands of sentence typing over 30 days against the person's own norm, speed and accuracy | 7 days with typing; 30 minutes and 1,000 characters in the band; 15% slower or 2 points less accurate |
| Shortcuts | the coach's long arrow and delete runs, last 7 days; action goes to the coach on the Overview | 10 runs |
| Goal missed | days before today (today is still open) under the daily goal | 3 of the 6 days |
| No goal | no daily goal set; action goes to the goal card | typing on 5 of the last 14 days |
| Fatigue | finished bursts of the last 14 days cut into sessions and ten-minute windows, with the live fatigue detector's thresholds (15% slower, 1.5 points more backspaces, first two windows against the last two); action turns on the fatigue nudge | 4 long sessions, 3 of them tiring and at least half |

Findings are ordered by estimated seconds lost in the last 7 days where there is an estimate (pairs:
their correction time; accuracy: extra deleted characters at this week's correction cost; speed: time
over what the same typing would have taken at last week's speed; weak hours: the same against the
norm, scaled to a week), then the rest by size of the drop. The minimums are named constants in
`Improvements.swift`, each with its reason.

## Shareable card

`flurry card [--out <path>] [--dark]` writes a 1200 × 630 PNG (default `flurry-week.png` in the
current folder) for the last complete Monday-to-Sunday week: active time, speed in sentences, lines
per minute in code, accuracy, a bar of active time by mode, the dates and the word "Flurry". The
"Last week" card on the overview has a "Save weekly card…" button for the same image. The card is
drawn from a type that has no field for keys, letter pairs, app names or hours of the day. Modes
you named yourself appear together as "Custom", since a name you chose could say what you were
working on. With no typing in that week the command writes nothing and exits 1.

## Integrations

`integrations/README.md` has the details and says what was and was not checked.

- **ActivityWatch:** `flurry export activitywatch [--days N] [--out <path>]` writes hourly totals
  as an ActivityWatch bucket export file (bucket `flurry-typing`, no hostname).
- **Raycast:** three Script Commands in `integrations/raycast/`: today's stats, pause for an hour,
  resume.
- **tmux and Starship:** `integrations/statusline.sh` turns `flurry today --json` into one line.
- Apple Shortcuts actions are not built: App Intents need Xcode's metadata step.

## Sync between your Macs, through a folder

The PRD's iCloud sync needs CloudKit entitlements, which this build cannot have. Instead each Mac
writes its hourly totals to a folder you choose and reads the other Macs' files from it. A folder
in iCloud Drive, or any folder another tool keeps in step, carries them across. Flurry itself
only reads and writes files there; it still has no network code.

```sh
flurry sync folder ~/Library/Mobile\ Documents/com~apple~CloudDocs/Flurry   # the folder must exist
flurry sync name "MacBook"     # how this Mac is listed on the others (default "Mac")
flurry sync now                # write this Mac's file and read the others
flurry sync                    # status: folder, last sync, other Macs read, anything refused
flurry sync off                # stop, and delete what was read from other Macs
flurry today --all-macs        # also `week --all-macs`: each Mac's totals, and the total
```

- Each Mac has a random id, made on first use. Its file is `flurry-<id>.json`: a schema version,
  the id, the label, and every stored hourly row (the same counts and timings as the `hourly`
  table, per hour and mode). No per-key or letter-pair data leaves the Mac. The file is written
  whole and moved into place, readable by you only.
- Other Macs' files are untrusted input, read with the same care as the editor spool: a plain
  file (no links) under 16 MB, whose id matches its name, with exactly the expected fields and
  every number in range. One bad row refuses the whole file; what was read from that Mac before is
  kept, and `flurry sync` and `flurry status` say which file was refused and why.
- What is read lands in the table `synced_hourly`, replaced per Mac on every sync, and never mixes
  into this Mac's own numbers: only `--all-macs` adds it. A Mac whose file is gone from the folder
  is forgotten. "Delete all data" clears these rows too; the next sync reads them again.
- The agent syncs every 15 minutes while a folder is set, off the main thread.
- `flurry sync off` leaves this Mac's own file in the folder and says where it is: your other
  Macs keep counting it until you delete it.
- Days are each Mac's local days. Two Macs restored from one database copy share an id and would
  overwrite each other's file.

## Desktop widgets

One widget, "Flurry", in three sizes:

- **Small:** today's speed in sentences (lines per minute on a day of only code), accuracy, and a
  ring of today's progress towards the daily goal with the time typed in the middle. With no goal
  set the time is a plain figure.
- **Medium:** minutes typed in each hour of today, and today's four longest modes.
- **Large:** a grid of weekday by hour for the last 28 days, the busiest weekday and hour, and the
  three keys with the highest error rate over those days (keys pressed at least 20 times).

The widget extension is sandboxed and never opens the database. The agent writes what the widgets
show to `widget.json` beside the database (`WidgetSnapshot` in `Sources/FlurryCore`): after each
save, at most once a minute, at launch and when the day changes, then asks WidgetKit to reload.
The file holds counts and timings, mode names and key names; it is readable by the owner only.
The extension's sandbox grants it read access to that one file and nothing else of Flurry's.
With `FLURRY_DB` set, the file goes beside that database instead.

`make demo` draws all three sizes, light and dark, and the empty states, to
`build/demo/screens/widgets*.png`.

**macOS does not show these widgets from this build.** See [Status](#status-as-of-2026-12-10) for
what was tried and what the system said.

## How capture works

- A listen-only `CGEventTap` on key-down events feeds `TypingEngine`. Events generated by another
  program (text expanders, automation) are dropped.
- The tap is switched off, so it receives nothing, while capture is paused, while an excluded app
  is in front, and until the privacy rules are accepted.
- The word being typed is held in a small buffer until it is committed, checked, then zeroed.
  The engine hands out only counts and timings, which are saved every 30 seconds and when a burst
  ends.
- Net WPM is (characters in clean words ÷ 5) ÷ active minutes. With a composing input method,
  words are not counted and every character keystroke counts instead, so net equals gross.
- In coding, terminal and custom token modes, Tab counts as a shortcut, not as typing.
- Working-session time is the sum of gaps of up to 5 minutes between key events of any kind. A
  gap that spans an excluded app (or Flurry's own panel) still counts, under the mode of the key
  that ends it. Pausing capture, or losing the permission, ends the session.
- While another app holds Secure Event Input (a password field, Terminal's Secure Keyboard Entry),
  no key reaches the tap. The agent polls for this every 2 seconds and, when capture would
  otherwise be on, stores that time as blind time under the bundle identifier of the app macOS
  names as the holder. The menu bar reads "Blind" meanwhile.
- While any process is recording from the default microphone, typing is also marked as "during a
  call" (`call_s` and `call_chars` per hour); it still counts under its mode. The agent asks
  CoreAudio every 5 seconds whether the default input device is in use, which needs no permission
  and hears nothing. Dictation, voice memos and anything else that records use the microphone
  too, so they are marked the same way: "during calls" really means "while the microphone was on".
  A call taken on mute in an app that releases the microphone is not seen.
- The database carries a schema version (`PRAGMA user_version`). Rows saved by the first schema
  have no clean-character count or session time; their net WPM shows as "–", not 0.
- Network code lives in one target, `flurry-sync`. The agent, the CLI, the dashboard and the
  libraries they link contain none, and `NetworkBoundaryTests` greps them to keep it so. That includes
  updates: the agent starts `flurry-sync update check` and `fetch` as child processes.

## Status (as of 2026-12-10)

**Verified here** (tests, or run and checked):

- Engine, mode rules, metrics and storage, including the blind-time tracker: unit tests in
  `Tests/` (`make test`).
- Engine to SQLite to CLI and dashboard, on simulated typing, including working-session time and
  blind time.
- Every dashboard section and every screen of the guided setup window (`setup-*.png`), rendered offscreen; the first screen in light and dark.
- Live key capture on real typing: the event tap delivers physical key presses, none are wrongly
  dropped as program-generated, and the aggregates reach the database and the CLI.
- Migration of a real first-schema database, with its rows intact.
- Blind time in the running agent: with `flurry-dev secure-input 8` holding secure input, the
  agent reported the holder in `flurry status` and saved 6 seconds of blind time (two-second
  polling counts only intervals that were blind at both ends).
- Start at login: `flurry login on` made macOS report the login item as enabled, for this ad-hoc
  build outside `/Applications`. Not tested across an actual logout and login.

- Editor extension live file: written by the extension inside VS Code 1.103 and Cursor (API 1.128)
  through `scripts/host-test.sh`, with the language, the time of the last typing and no language
  for an untitled document. The app side (parsing, verdict, the engine taking the verdict,
  `flurry status` output) is unit-tested or run against a scratch database.

- Per-keyboard filing, the keyboard-labelling rule, run counting for the shortcut coach, call
  marking, the fatigue rule and the weekly notification's schedule and text: unit tests, store
  tests on saved rows (including a version 3 database gaining the new columns and table), the
  `flurry keyboards`, `coach`, `fatigue` and `report notify` commands run against simulated
  data, and the new cards, lines and switches looked at in the offscreen renders.
- The system probes, run on one MacBook with nothing plugged in: `flurry-dev keyboards` listed
  the built-in keyboard and the selected layout, and `flurry-dev mic` printed `idle`.

- Daily goal and streak, the break-reminder timing rule and the weekly report: unit tests for the
  rules, store tests on saved rows, the `flurry goal`, `breaks` and `report` commands run against
  simulated data, and the goal line, goal card, break controls and "Last week" card looked at in
  the offscreen renders.

- Leaderboards on localhost: the service's rules (`unittest` tests, run against SQLite and against a
  real MongoDB in Docker), payload building, request
  signing and the credentials file (unit tests), and the whole flow through `flurry board` and
  `flurry-sync` against the service with two simulated databases (`scripts/boards-e2e.sh`). The
  Boards section looked at in the offscreen renders, registered and not.

- Practice drills: unit tests for the drill builder, the scorer and the carry-over comparison,
  store tests for the `practice` table, `flurry practice` run against simulated data, and the
  Practice section looked at in the offscreen renders (light and dark) with a line half typed.

- Shareable card: store tests for what it holds (and that custom mode names, pairs and keys are
  not in it), `flurry card` run against simulated data (1200 × 630 PNG written; exit 1 and no
  file for an empty week), and the card looked at in light and dark.

- Integrations: the ActivityWatch file's shape is unit-tested and was compared with the bucket,
  event and import code in ActivityWatch's server source; the Raycast scripts and the status-line
  script were run from a shell against scratch databases.

- Folder sync: unit tests for the file format (every header and row field checked), store tests
  with two databases and a shared folder (each sees the other's totals; tampered, misnamed, linked
  and junk files are refused; `off` deletes what was read), and the same run by hand through the
  CLI with two scratch databases, including `today --all-macs` and `week --all-macs`.

- Cask generator: run on a stand-in zip made the way `make release` makes one. The cask passed
  `ruby -c` and `brew style` (as a file in a tap's `Casks` folder); a missing zip, a zip without
  the app, a stale checksum file, a non-https url and a url with quotes or `#` are each refused.

- Widget snapshot and views: unit tests for the snapshot, its file format, the once-a-minute rule
  and the store query; the three sizes looked at in the offscreen renders, light and dark.
- Widget extension, as far as an ad-hoc build goes (macOS 27.0.1, a copy built under
  `app.flurry.Flurry.spike`, then unregistered): `scripts/bundle.sh` builds it for both processor
  types, embeds and signs it, and `codesign --verify --strict --deep` passes; `pluginkit` lists it
  once registered; the agent, started with a scratch database, wrote `widget.json` within a
  second; and the extension's executable, run by hand, entered the App Sandbox and read that file.

**Tried, and refused by macOS:**

- **The widgets do not reach the widget gallery from an ad-hoc signed build.** The system's widget
  service (`chronod`) saw the extension and logged, as an error, `Requested to add extension, but
  purging instead because we shouldn't cache it`, and answered the agent's reload request with
  `Ignoring restricted or unknown extension`. It never started the extension. Enabling the plug-in
  explicitly (`pluginkit -e use`) changed nothing. Whether the cause is the ad-hoc signature or
  that the app was registered from a build folder instead of `/Applications` was not separated:
  the copy was not allowed to be installed. `WidgetCenter.getCurrentConfigurations` in the agent
  still returned success, with no widgets.
- **An App Group container cannot be used by an ad-hoc build.** `containermanagerd` logged
  `Requestor's signature does not allow it to access a TCC-protected group container. Group
  containers identifiers should be prefixed by requestor's team ID`, and the kernel denied every
  write there, sandboxed or not. This is why the snapshot is a file beside the database, reached
  through a sandbox read exception for that single path.

- Updates, on throwaway identities in a scratch folder (`scripts/update-e2e.sh`): update A to B with the
  stats fingerprint unchanged, the backup, the same designated requirement, a tampered zip, another
  identity, an ad-hoc B, a downgrade, rollout 0, an unwritable folder, a forced mismatch and a newer-schema
  database. Unit tests for version comparison, manifest validation, the bucket, fingerprints, backup
  rotation, the schema guard, the swap and its rollbacks.

**Written but not verified:**

- Updates in the running agent: the agent's schedule, quitting and relaunching around a swap, its idle
  wait, its notifications and panel lines have never run. No update has been made on a real install, with
  the real agent, and no Input Monitoring grant has been seen to survive one. Nothing has been tried on a
  second Mac. The widgets, the editor extension and the Intel half are not part of that check either.

- Leaderboards on the hosted service (Vercel and MongoDB Atlas): the released app's `flurry board`
  commands run against it with two simulated databases: register, a taken handle refused, join,
  create, push, rankings, the public board's data, unsigned reads of a private board refused, and
  delete. The web page's data address was checked this way; the page itself has not been looked
  at in a browser. The agent's `flurry-sync push` and `ranks`, every 15 minutes, the Boards buttons clicked in the
  real dashboard, and `flurry-sync` inside a bundle built by `scripts/bundle.sh` have not been
  run.
- Everything above in the running agent. None of it has been run with the app capturing:
  the keyboard label on real key events (the event's keyboard type is only ever read inside the
  event tap), the layout following a real input-source change, the microphone poll marking real
  typing, and run counts from real arrow keys.
- Keyboard detection with an external keyboard: none was available. The rule for telling a
  built-in from an external keyboard rests on the two having different keyboard types, which
  has not been observed on any hardware.
- The microphone probe reading "in use": only the idle reading has been seen. Which apps keep
  the microphone open while muted is not known.
- The fatigue nudge and the weekly report's notification arriving, and a click on the weekly
  notification opening the dashboard. Like break reminders, they depend on macOS letting this
  ad-hoc signed build notify, which is not known.
- The fatigue thresholds (15%, 1.5 points, 200 characters, four windows) come from the work
  order, not from real typing.

- The cask itself: never run on the real zip from `make release`, never installed with
  `brew install --cask`, and `brew audit` was not run. Whether `zap login_item:` removes a login
  item that the app registered through `SMAppService` (not the older System Events kind) is not
  known.

- Folder sync in the running agent: the 15-minute timer and its background queue have not been
  run; only the "is a sync due" rule is tested. It has not been tried through iCloud Drive or
  between two real Macs, so how it behaves with files iCloud has not downloaded yet is unknown
  (a placeholder is not named `flurry-*.json`, so that Mac should simply not be read until the
  file arrives).

- Integrations in their hosts: the ActivityWatch file has not been imported into ActivityWatch,
  the scripts have not been loaded into Raycast, and the tmux and Starship snippets have not been
  seen inside tmux or Starship.

- The "Save weekly card…" button: drawn offscreen in the overview, never clicked, so the save
  panel and the file it writes have not been seen.

- Practice in the real dashboard: nobody has typed a drill in the running app. The text field,
  focus, moving to the next pair, and that the agent really records nothing while its own window
  is in front during a drill have not been observed; only the exclusion rule is unit-tested.

- Widgets on the desktop: nobody has seen one in the gallery or drawn by WidgetKit, and with an
  ad-hoc build nobody can (above). The timeline provider, the reload after each write and the
  midnight entry have therefore never run inside WidgetKit.
- Break reminders in the running agent: nobody has yet turned them on with the app running,
  answered the macOS notification prompt and seen a reminder arrive. Whether macOS lets this
  ad-hoc signed build notify at all is not known. `flurry status` says why when it does not.
- The goal line in the real menu-bar panel, and the goal and break controls clicked in the real
  dashboard: they have only been drawn offscreen.

- The editor extension's verdict in the running agent: nobody has yet typed in an editor with the
  extension installed and the agent capturing, and checked that code is filed under Coding and
  chat-box typing under Prompting. Whether the agent chat box in Cursor really leaves the
  document's last-typed time untouched has not been observed either.

- The menu-bar live readout, the "Blind" menu-bar title and the ⌃⌥⌘P pause hotkey: nobody has
  yet confirmed them by watching.
- `flurry setup`, including the manual Input Monitoring steps it prints: the permission was
  granted through the app instead, so the command has not been run.
- Composing input methods (Japanese, Chinese, transliteration): pausing word counts and the
  keystrokes ÷ 5 fallback are unit-tested, never tried with a real input method.
- Which app is named as holding secure input when an ordinary app holds it. See the open question.

**Not built:**

- Widgets that macOS will show. The extension is built and embedded, but needs a build signed by
  a team (Developer ID or development certificate) to be accepted; this Mac has no signing
  identity. With one, an App Group (`<team id>.app.flurry`) could replace the read exception.
- Avatars, player reports and bans on the leaderboards.
- iCloud sync through CloudKit (folder sync stands in), Focus filter modes, Apple Shortcuts actions.
- A published Homebrew tap (the cask generator exists; publishing needs a notarized build),
  notarization.

## Where this build differs from the PRD

- **Storage library:** plain SQLite through a small wrapper, not GRDB, to avoid a dependency.
- **Store location and widgets:** the PRD puts the store in an App Group container that the
  widgets read. macOS gives an ad-hoc signed build no access to one, so the store stays in
  Application Support and the widgets read a snapshot file the agent writes there.
- **Medium widget:** minutes typed per hour of today, not a WPM sparkline. An hour's speed from a
  few minutes of typing jumps about; time typed is what the hourly rows support well.
- **Spell check languages:** words are checked against the user's own languages, not the spell
  checker's automatic mode. The automatic mode accepted "teh" as a word.
- **Error attribution:** the PRD charges a key or letter pair when a backspace follows it, which
  blames the key hit by mistake ("tj" for a missed "th"). This build charges the key and pair that
  were meant: the first character typed after a slip's backspaces, and the pair it forms with the
  letter left before it. A backspace after a pause or a cursor move is editing and charges no key.
- **Per-mode extras** shown are the ones the stored aggregates support: shortcut ratio, typing
  versus navigation time, clean-word counts, symbol accuracy, Terminal's retype rate (characters
  deleted ÷ typed) and Chat's bursts (how many, and their median length). Sentence rhythm is not
  computed.

## Open design questions found while building

- **Whose name does macOS give as the secure-input holder?** `flurry-dev secure-input` turns
  secure input on from a command-line process, and the IORegistry (`kCGSSessionSecureInputPID`)
  named Cursor both times, in whose terminal the tool was running and which was also in front. It
  may be naming the app responsible for the process, or the frontmost app. Blind time is filed
  under whatever that value says. To settle it: turn on Terminal's Secure Keyboard Entry, switch
  to another app, and see which one `flurry status` names.
- **Net WPM across modes.** It is now character-based in every mode, which removed the old bias
  towards modes with short tokens. Whether clean tokens in code and clean dictionary words are
  comparable measures of "clean" is still a judgment call.
- **Working-session time for history.** Rows saved before session time existed hold 0, so a period
  that mixes old and new rows under-reports it. The dashboard shows "–" only when the whole period is 0.
- **Memory:** about 50 MB running idle with no window open, about 72 MB with a window open,
  against the PRD's 60 MB target. Not yet measured during sustained typing. The agent now lets go
  of the dashboard window, its views and its model when the window closes; `flurry-dev
  dashboard-memory <db>` rebuilds that sequence offscreen and showed about 1.5 MB of resident
  memory coming back per close, with no growth over five open-and-close rounds. The two figures
  above were taken before that change and have not been taken again in the running agent.

## Licence

MIT. See `LICENSE`.
