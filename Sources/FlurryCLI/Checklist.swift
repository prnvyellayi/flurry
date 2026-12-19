import Foundation

/// One line of the setup checklist.
public struct ChecklistStep: Equatable, Sendable {
    public enum State: Equatable, Sendable { case pending, active, done, failed, skipped }
    public var label: String
    public var state: State
    public var detail: String

    public init(_ label: String, state: State = .pending, detail: String = "") {
        self.label = label
        self.state = state
        self.detail = detail
    }
}

public enum Checklist {
    public static let spinner = ["◐", "◓", "◑", "◒"]
    /// Where the detail column starts, after the margin and the mark.
    public static let labelWidth = 22

    /// A step as one line. `frame` picks the spinner's shape for the active step.
    public static func line(_ step: ChecklistStep, style: Style, frame: Int = 0) -> String {
        let label = step.label
        let tail: String
        let mark: String
        let text: String
        switch step.state {
        case .done:
            mark = style.good("✓")
            text = label
            tail = style.dim(step.detail)
        case .active:
            mark = style.ember(spinner[((frame % spinner.count) + spinner.count) % spinner.count])
            text = style.bold(label)
            tail = step.detail
        case .failed:
            mark = style.bad("✗")
            text = style.bold(label)
            tail = style.bad(step.detail)
        case .pending:
            mark = style.dim("·")
            text = style.dim(label)
            tail = ""
        case .skipped:
            mark = style.dim("·")
            text = style.dim(label)
            tail = style.dim(step.detail.isEmpty ? "skipped" : step.detail)
        }
        // The label's column is padded after it is coloured; a step with no detail has no column to fill.
        return Style.margin + mark + " " + (tail.isEmpty ? text : Style.pad(text, labelWidth) + tail)
    }

    public static func lines(_ steps: [ChecklistStep], style: Style, frame: Int = 0) -> [String] {
        steps.map { line($0, style: style, frame: frame) }
    }

    /// `0:42`, `5:00`, `12:03`.
    public static func elapsed(_ seconds: Int) -> String {
        String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
    }
}
