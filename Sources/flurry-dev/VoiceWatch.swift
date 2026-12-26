import AppKit
import CoreGraphics
import FlurryCore
import FlurrySystem

/// `flurry-dev voice-watch <seconds>`: runs the same microphone watcher and dictation detector the
/// agent uses, with a key tap of its own, and prints each dictation it finds. For checking detection
/// against a real dictation app without installing a build. It reads no characters and stores nothing.
/// The tap is made only if this terminal already has Input Monitoring; it never asks for it.
enum VoiceWatch {
    private static var detector = DictationDetector()
    private static var found = 0
    private static let started = Date()

    private static func log(_ text: String) {
        print(String(format: "%7.2f  ", Date().timeIntervalSince(started)) + text)
        fflush(stdout)
    }

    static func run(seconds: Double) -> Never {
        guard CGPreflightListenEventAccess() else {
            print("This terminal has no Input Monitoring, so program-sent keys cannot be seen. Nothing was asked for.")
            exit(1)
        }
        let callback: CGEventTapCallBack = { _, type, event, _ in
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            let sender = event.getIntegerValueField(.eventSourceUnixProcessID)
            guard sender != 0 else { return Unmanaged.passUnretained(event) }
            let flags = event.flags
            let paste = flags.contains(.maskCommand) && event.getIntegerValueField(.keyboardEventKeycode) == 9
            var carried = 0
            if !paste, !flags.contains(.maskCommand), !flags.contains(.maskControl) {
                event.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &carried, unicodeString: nil)
            }
            guard paste || carried > 0 else { return Unmanaged.passUnretained(event) }
            let name = NSRunningApplication(processIdentifier: pid_t(sender))?.bundleIdentifier ?? ""
            if let dictation = VoiceWatch.detector.textInserted(by: name, at: ProcessInfo.processInfo.systemUptime) {
                VoiceWatch.found += 1
                VoiceWatch.log("DICTATION \(VoiceWatch.found): \(String(format: "%.1f", dictation.seconds)) s speaking, put in by \(name), front app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")
            } else {
                VoiceWatch.log("text put in by \(name.isEmpty ? "an unnamed process" : name), not counted (more of the last dictation, or no recording before it)")
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue),
                                          callback: callback, userInfo: nil) else {
            print("The key tap could NOT be made.")
            exit(1)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        let watcher = MicrophoneWatcher()
        watcher.onStart = { name in
            detector.microphoneOn(app: name, at: ProcessInfo.processInfo.systemUptime)
            log("recording starts: \(name)")
        }
        watcher.onStop = { name in
            detector.microphoneOff(app: name, at: ProcessInfo.processInfo.systemUptime)
            log("recording stops:  \(name)")
        }
        watcher.onNotice = { why in log("(noticed by: \(why))") }
        watcher.refresh()
        log("watching for \(Int(seconds)) s")
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in watcher.refresh() }
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            log("done: \(found) dictation\(found == 1 ? "" : "s")")
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }
}
