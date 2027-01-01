import AppKit
import FlurryCore
import FlurrySystem

/// `flurry-dev chat-watch <seconds>`: runs the same reader and the same counter the agent uses on
/// Claude Duet's chat, and prints what they find, as numbers. For checking the counting against a
/// real voice chat without installing a build. It stores nothing and prints no text.
/// It runs only if this terminal already has Accessibility; it never asks for it.
enum ChatWatch {
    private static let started = Date()

    private static func log(_ text: String) {
        print(String(format: "%7.2f  ", Date().timeIntervalSince(started)) + text)
        fflush(stdout)
    }

    static func run(seconds: Double) -> Never {
        guard DuetChatReader.allowed else {
            print("This terminal has no Accessibility permission, so the chat cannot be looked at. Nothing was asked for.")
            exit(1)
        }
        guard let process = DuetChatReader.runningProcess() else {
            print("Claude Duet is not running.")
            exit(1)
        }
        var last: DuetChatReader.Look?
        var missing = false
        var counter = DuetVoiceCounter()
        var messages = 0
        var words = 0
        let watcher = MicrophoneWatcher()
        watcher.onStart = { name in if DictationDetector.family(name) == DuetChatReader.family { log("MICROPHONE ON   \(name)") } }
        watcher.onStop = { name in if DictationDetector.family(name) == DuetChatReader.family { log("MICROPHONE OFF  \(name)") } }
        watcher.refresh()
        log("watching Claude Duet's chat for \(Int(seconds)) s; counts only. What is in view now was said before and is not counted.")
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            guard let now = DuetChatReader.look(process: process) else {
                if !missing { log("the chat is not in view") }
                missing = true
                return
            }
            missing = false
            if now != last {
                last = now
                let each = now.messages.map { "#\($0.position) \($0.words)w \($0.spoken ? "spoken" : "typed")\($0.minute == nil ? " NO TIME" : "")" }.joined(separator: ", ")
                log("your messages in view: \(now.messages.count) [\(each)]\(now.unreadable > 0 ? "; \(now.unreadable) with labels of an UNEXPECTED SHAPE, not counted" : "")")
            }
            var clock = Calendar.current
            clock.timeZone = .current
            let parts = clock.dateComponents([.hour, .minute], from: Date())
            for count in counter.take(now.messages, minuteNow: (parts.hour ?? 0) * 60 + (parts.minute ?? 0)) {
                messages += 1
                words += count
                log("COUNTED: a spoken message of \(count) words, \(String(format: "%.0f", DuetVoiceCounter.seconds(forWords: count, pace: nil))) s at the ordinary pace; \(words) words over \(messages) messages so far")
            }
        }
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            log("done: \(messages) spoken message\(messages == 1 ? "" : "s"), \(words) words")
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }
}
