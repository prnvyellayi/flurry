import Foundation

/// The sign-in picker's keys, and what the picker looks like. Both are pure: reading the keyboard in
/// raw mode is the command's business.
public enum PickerKey: Equatable, Sendable {
    case up, down, enter, quit, interrupt
    /// A choice named by its number or first letter: the index into the options.
    case choose(Int)
    case other

    /// Reads the bytes of one key press. Arrow keys arrive as ESC [ A and ESC [ B (or ESC O A and
    /// ESC O B in application mode). `options` are the names to pick from, so `g` and `1` both choose
    /// the first of GitHub and Google.
    public static func parse(_ bytes: [UInt8], options: [String]) -> PickerKey {
        guard !bytes.isEmpty else { return .other }
        if bytes.count >= 3, bytes[0] == 0x1B, bytes[1] == UInt8(ascii: "[") || bytes[1] == UInt8(ascii: "O") {
            switch bytes[2] {
            case UInt8(ascii: "A"): return .up
            case UInt8(ascii: "B"): return .down
            default: return .other
            }
        }
        guard bytes.count == 1 else { return .other }
        switch bytes[0] {
        case 0x0D, 0x0A: return .enter
        case 0x03: return .interrupt
        // Ctrl-D, like the end of input, stops.
        case 0x04: return .quit
        case UInt8(ascii: "k"): return .up
        case UInt8(ascii: "j"): return .down
        case UInt8(ascii: "q"): return .quit
        default:
            let character = Character(UnicodeScalar(bytes[0])).lowercased()
            if let number = Int(character), number >= 1, number <= options.count { return .choose(number - 1) }
            if let index = options.firstIndex(where: { $0.lowercased().hasPrefix(character) }) { return .choose(index) }
            return .other
        }
    }

    /// What a typed answer means on a line-based prompt: a number, a name or its first letter, or quit.
    public static func parseAnswer(_ text: String, options: [String]) -> PickerKey {
        let answer = text.trimmingCharacters(in: .whitespaces).lowercased()
        if answer == "quit" || answer == "q" { return .quit }
        if let number = Int(answer), number >= 1, number <= options.count { return .choose(number - 1) }
        if let index = options.firstIndex(where: { $0.lowercased() == answer }) { return .choose(index) }
        if answer.count == 1, let index = options.firstIndex(where: { $0.lowercased().hasPrefix(answer) }) { return .choose(index) }
        return .other
    }
}

public enum PickerScreen {
    /// The options, the chosen one marked with an ember arrow, then the dim instruction.
    public static func lines(_ style: Style, options: [String], selected: Int) -> [String] {
        var lines = options.enumerated().map { index, name in
            Style.margin + (index == selected ? style.ember("› " + name) : "  " + name)
        }
        lines.append(Style.margin + style.dim("↑↓ to move, Return to pick"))
        return lines
    }

    /// Moves the selection by a key, wrapping at the ends. Returns nil when the key ends the picker.
    public static func move(_ selected: Int, by key: PickerKey, count: Int) -> Int {
        guard count > 0 else { return 0 }
        switch key {
        case .up: return (selected + count - 1) % count
        case .down: return (selected + 1) % count
        default: return selected
        }
    }
}
