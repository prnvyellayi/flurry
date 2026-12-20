import Foundation

/// What `flurry status` shows on a terminal, worked out by the caller from the agent's state and
/// the settings.
public struct StatusScreen: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Capture is on.
        case measuring
        /// Capture is off for a reason the person chose or that passes by itself: paused, an excluded app, secure input.
        case waiting
        /// Capture is off and something is wrong.
        case stopped
    }

    public var kind: Kind
    /// `Coding`, or the cause: `the app is not running`.
    public var detail: String
    public var fix: String?
    public var help: String?
    /// Reminders that cannot arrive, as a sentence, when the agent is not running.
    public var also: String?
    public var permission: String
    public var board: String
    public var reminders: String
    public var remindersProblem: Bool
    public var version: String?
    /// The `Updates` row: `automatic · up to date`, `0.2.0 available: flurry update`, `off`. Nil leaves the row out.
    public var updates: String?
    public var updatesProblem = false
    /// Everything else status has to say: a held secure input, the last error, a moved app.
    public var notes: [String]
    /// The headline word when `kind` is `.waiting` (`Paused`); `.stopped` always says NOT measuring.
    public var waitingTitle: String

    public init(kind: Kind, detail: String, fix: String? = nil, help: String? = nil, also: String? = nil, permission: String,
                board: String, reminders: String, remindersProblem: Bool = false, version: String? = nil, notes: [String] = [],
                waitingTitle: String = "NOT measuring", updates: String? = nil, updatesProblem: Bool = false) {
        self.updates = updates
        self.updatesProblem = updatesProblem
        self.kind = kind
        self.detail = detail
        self.fix = fix
        self.help = help
        self.also = also
        self.permission = permission
        self.board = board
        self.reminders = reminders
        self.remindersProblem = remindersProblem
        self.version = version
        self.notes = notes
        self.waitingTitle = waitingTitle
    }

    private func row(_ style: Style, _ label: String, _ value: String) -> String {
        Style.margin + style.dim(Style.pad(label, 14)) + value
    }

    public func lines(_ style: Style) -> [String] {
        var lines: [String] = [""]
        switch kind {
        case .measuring:
            lines.append(Style.margin + style.good(style.bold("●")) + " " + style.good(style.bold(Style.pad("Measuring", 12))) + style.bold(detail))
        case .waiting:
            lines.append(Style.margin + style.caution(style.bold("○")) + " " + style.caution(style.bold(waitingTitle)) + "   " + style.bold(detail))
        case .stopped:
            lines.append(Style.margin + style.bad(style.bold("○")) + " " + style.bad(style.bold("NOT measuring")) + "   " + style.bold(detail))
        }
        if kind == .measuring {
            lines.append("")
            lines.append(row(style, "Permission", permission))
            lines.append(row(style, "Board", board))
            lines.append(row(style, "Reminders", remindersProblem ? style.caution(reminders) : reminders))
            if let version { lines.append(row(style, "Version", version)) }
            if let updates { lines.append(row(style, "Updates", updatesProblem ? style.caution(updates) : updates)) }
        } else {
            var cause: [String] = []
            if let fix { cause.append(row(style, "Fix", style.bold(fix))) }
            if let help { cause.append(row(style, "Help", help)) }
            if let also { cause.append(row(style, "Also", also)) }
            if !cause.isEmpty { lines.append(""); lines += cause }
            lines.append("")
            lines.append(row(style, "Permission", permission))
            lines.append(row(style, "Board", board))
            if let version { lines.append(row(style, "Version", version)) }
            if let updates { lines.append(row(style, "Updates", updatesProblem ? style.caution(updates) : updates)) }
        }
        for note in notes {
            let pieces = HelpScreen.wrap(note, width: max(30, min(style.columns, 100) - 16))
            for (index, piece) in pieces.enumerated() { lines.append(row(style, index == 0 ? "Note" : "", style.caution(piece))) }
        }
        lines.append("")
        return lines
    }
}

/// An error on a terminal: what did not happen, and the one thing to run about it where the code knows one.
public enum ErrorScreen {
    public static func lines(_ style: Style, message: String, fix: String? = nil, example: String? = nil) -> [String] {
        let pieces = message.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var lines = [Style.margin + style.bad("✗") + " " + style.bad(style.bold(pieces.first ?? ""))]
        for piece in pieces.dropFirst() where !piece.isEmpty { lines.append("    " + piece) }
        if let fix { lines.append(Style.margin + style.dim(Style.pad("Fix", 6)) + fix) }
        if let example { lines.append(Style.margin + style.dim(Style.pad("Try", 6)) + example) }
        return lines
    }
}
