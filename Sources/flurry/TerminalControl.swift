import Darwin
import Foundation

// Raw mode and a hidden cursor change the terminal for as long as they are on, so every way out of
// the program puts it back: a normal return, `exit`, Ctrl-C and `kill`.

private var savedTermios = termios()
private var termiosSaved = false
private var cursorHidden = false

/// Safe to call from a signal handler: only `tcsetattr` and `write`.
private func restoreTerminalState() {
    if termiosSaved {
        var original = savedTermios
        tcsetattr(0, TCSANOW, &original)
        termiosSaved = false
    }
    if cursorHidden {
        cursorHidden = false
        _ = write(1, "\u{1B}[?25h", 6)
    }
}

private let interruptHandler: @convention(c) (Int32) -> Void = { signalNumber in
    restoreTerminalState()
    _ = write(1, "\n", 1)
    _exit(128 + signalNumber)
}

enum TerminalControl {
    private static var installed = false

    /// Makes Ctrl-C and `kill` restore the terminal before the program ends, and so does `exit`.
    static func installHandlers() {
        guard !installed else { return }
        installed = true
        signal(SIGINT, interruptHandler)
        signal(SIGTERM, interruptHandler)
        atexit { restoreTerminalState() }
    }

    /// Reads keys one at a time, without echo. Ctrl-C still raises SIGINT. False when there is no terminal to change.
    @discardableResult
    static func enterRaw() -> Bool {
        installHandlers()
        guard isatty(0) != 0, !termiosSaved, tcgetattr(0, &savedTermios) == 0 else { return false }
        var raw = savedTermios
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
        withUnsafeMutableBytes(of: &raw.c_cc) { bytes in
            bytes[Int(VMIN)] = 1
            bytes[Int(VTIME)] = 0
        }
        guard tcsetattr(0, TCSANOW, &raw) == 0 else { return false }
        termiosSaved = true
        return true
    }

    static func hideCursor() {
        installHandlers()
        guard !cursorHidden else { return }
        cursorHidden = true
        FileHandle.standardOutput.write(Data("\u{1B}[?25l".utf8))
    }

    /// Puts back the terminal's settings and the cursor.
    static func restore() { restoreTerminalState() }
}
