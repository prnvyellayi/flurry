# Flurry

macOS menu-bar typing-stats app. README.md has the layout, status and open design questions.
The PRD is the spec: docs/PRD.pdf (19-page revision of 8 Dec 2026). It, `tasks/` and `reports/`
are kept out of the public repository; `scripts/publish.sh` leaves them behind.

If your prompt starts with `ROLE: EXECUTOR`, you are an executor: do the work order yourself and
never spawn subagents; if it is ambiguous or blocked, report back. Otherwise you coordinate:
see docs/delegation.md before delegating.

## Privacy constraints (hard rules: the product's promise depends on them)
- Typed text never reaches disk, logs, `print`/`NSLog`, or any stored or returned type. Only two
  places see characters: `TypingEngine` in the app, and the change handler in
  `editor-extension/src/extension.ts`, which reads inserted text for its length and shape and drops
  it. Everything either hands out is counts, timings and, from the extension, language names.
  Four inputs of the app's own are apart from this: the practice drill box, `flurry practice` in a
  terminal (it reads keys to compare them with the drill line in memory, and stores counts and
  seconds), the first-minute box of the app's setup window (the same comparison; its keys are also
  measured by the capture process as prose, under a `PracticeHold`), and the handle and
  organisation name boxes, whose text is the public name the person chose to send.
- Keys sent by other programs are never read. `EventTap` passes on only that a program pasted or
  typed (asking for the event's length with no buffer), and `DictationDetector` joins that with
  which app was recording from the microphone. An app that records and never pastes (a call, a
  voice chat with the Claude or ChatGPT apps) is not counted: its length says nothing about how
  much the person spoke. What is stored is counts and seconds per hour:
  no app name, no audio, no text. Flurry never opens an audio stream.
- A third place sees text, and only when the person has turned `countDuetVoice` on and granted
  Accessibility: `DuetChatReader` (FlurrySystem) reads the person's own messages in Claude Duet's
  chat, the elements Duet marks `aibo-user-bubble` and no others, and hands out `DuetMessage`:
  words, spoken or typed, and a per-process hash. It must never ask for the text of any other
  element (the assistant's replies), and nothing may read another app's window anywhere else.
  The Accessibility prompt is shown only by `DuetChatReader.ask`, from the agent, when the person
  turns the setting on or says yes to Flurry's own question about it (`DuetOffer`: asked once, in
  setup or in an alert, always with what is read said first). `flurry-dev chat-watch` runs the same reader for checking it.
- One more place sees text, and only while `countDictatedWords` is on:
  `CaptureController.programInserted` reads the clipboard once, 80 ms after a dictation app's
  paste, hands it to `VoiceInsights.wordCount`, and keeps the number. Nowhere else may read the
  clipboard, and never when the setting is off. The setting is never switched on silently:
  Flurry asks (`WordCountOffer`), in setup with a switch that is already on, and once in an
  alert for anyone who has it off. What the question says must stay true: Flurry does look at
  the clipboard for that moment, so never write that it does not.
- Network code lives only in the `flurry-sync` target (opt-in leaderboards). The agent, the CLI,
  the UI and the libraries they link stay free of it: no URLSession, no sockets. They reach the
  leaderboard service only by starting `flurry-sync` as a child process. `NetworkBoundaryTests`
  greps the other targets. The capture process must stay offline.
- The widget extension is sandboxed and reads one file, `widget.json`, which only the agent
  writes (`WidgetSnapshot`: counts, timings, mode and key names). Never give it the database.
- Never develop against the real database or spool. Set `FLURRY_DB` and `FLURRY_SPOOL` to
  scratch paths; `make demo` and `editor-extension/scripts/host-test.sh` do.
- Everything in the spool folder comes from outside the app. Treat it as untrusted: record lines
  go through `EditorRecord.parse`, live files (`<writer>.live`) through `EditorHintReader` and
  `EditorHint.parse`, and nowhere else.
- Do not trigger the Input Monitoring prompt or call `CGRequestListenEventAccess` outside the
  consent flow.

## Build and verify
- `make test`, not `swift test`: XCTest needs Xcode, and xcode-select points at the Command Line
  Tools here. It builds into `.build-test`, separate from `swift build`'s `.build`, because the
  two compilers cannot share build products. Check its exit code before committing. One test: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter <Class>/<test>`.
- Toolchain is Swift 5.9: no Swift 6 features.
- UI changes: `make demo`, then look at the PNGs in build/demo/screens. Live capture cannot be
  tested without a person granting the permission; say so when a change depends on it.
- `make app` signs with the local identity from `scripts/dev-signing.sh` if it exists, which keeps
  the Input Monitoring grant across rebuilds. Without it builds are ad-hoc signed and every
  rebuild drops the grant.

## Editor extension
- `editor-extension/` is a zero-dependency VS Code extension (TypeScript). `npm test` for unit
  tests; `scripts/host-test.sh [editor binary]` runs it inside a real editor with a throwaway
  profile. It must use stable APIs only and keep `engines.vscode` old: Cursor lags upstream.
- `reference/` holds clones of other projects for study. It is git-ignored; never run their code,
  and do not copy from `aw-watcher-vscode` (MPL-2.0).

## Gotchas
- Virtual key codes are not ASCII (97 is F6, 116 is Page Up). In tests use key code 0 for
  printable keys; the engine tells them apart by character.
- The settings type is `UserSettings`: `Settings` clashes with SwiftUI. Top-level CLI functions
  named `pause` or `resume` clash with POSIX.
- `SpellWordChecker` checks the user's own languages on purpose. The checker's automatic mode,
  and checking every regional variant, both accept "teh".
- `TypingEngine`, `CaptureController` and `DashboardModel` are main-thread only.
