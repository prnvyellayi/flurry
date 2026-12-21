import Foundation

/// Where problems are reported, and what `flurry feedback` offers to send with one: facts about the
/// install, never anything about the person or their typing. Flurry sends no error reports of its own,
/// so this is how a failure on someone's Mac is heard of.
public enum Feedback {
    public static let issuesAddress = "https://github.com/prnvyellayi/flurry/issues"

    /// The page for a new report with the details already in its text box. The person reads it there
    /// and decides whether to send it.
    public static func newIssueURL(details: [String]) -> URL? {
        var components = URLComponents(string: issuesAddress + "/new")
        let body = "**What happened**\n\n\n**What I expected**\n\n\n**This install** (from `flurry feedback`; nothing about my typing)\n```\n"
            + details.joined(separator: "\n") + "\n```\n"
        components?.queryItems = [URLQueryItem(name: "body", value: body)]
        return components?.url
    }

    /// A path with the home folder written as `~`, so a report does not carry the account's name.
    public static func withoutHome(_ text: String, home: String) -> String {
        home.isEmpty || home == "/" ? text : text.replacingOccurrences(of: home, with: "~")
    }

    public static func lines(_ style: Style, details: [String]) -> [String] {
        let margin = Style.margin
        var lines = ["", margin + [style.textMark, style.bold("Feedback")].filter { !$0.isEmpty }.joined(separator: "  "), ""]
        lines.append(margin + style.dim(Style.pad("Report a problem", 18)) + style.link("/issues", base: "https://github.com/prnvyellayi/flurry"))
        lines.append(margin + style.dim(Style.pad("Or run", 18)) + style.bold("flurry feedback open") + style.dim("  the page, with the lines below filled in"))
        lines.append("")
        lines.append(margin + style.dim("About this install. Nothing about you or your typing:"))
        for detail in details { lines.append(margin + "  " + detail) }
        lines.append("")
        return lines
    }
}
