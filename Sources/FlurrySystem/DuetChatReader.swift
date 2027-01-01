import AppKit
import ApplicationServices
import FlurryCore

/// Reads the person's own messages in Claude Duet's chat, through the Accessibility interface, and
/// hands them out as numbers (`DuetMessage`: words, spoken or typed, a mark good for this run).
///
/// This is one of the few places in Flurry that sees text, and it is narrow on purpose. It opens
/// only elements Duet marks as the person's own message (`aibo-user-bubble`); every other element
/// in the chat, the assistant's replies among them, is passed over without its text being asked
/// for. The text of a message is held for as long as it takes to count its words.
///
/// It needs the Accessibility permission, which only `ask` requests, and only when the person has
/// turned the setting on. Without it every read answers nil. The names it looks for are Duet's own
/// and not a published interface: when they change, it finds nothing and nothing is counted.
public enum DuetChatReader {
    public static let bundleID = "com.anthropic.aibo.macOS"
    /// The family `DictationDetector.family` gives Duet and its helpers.
    public static let family = "com.anthropic.aibo"

    /// Whether macOS lets this process read other apps' windows. Asks nobody.
    public static var allowed: Bool { AXIsProcessTrusted() }

    /// Has macOS show its Accessibility prompt for this app, once. Call only from the consent flow.
    public static func ask() {
        let prompt = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    /// Whether Claude Duet is on this Mac, running or not.
    public static var installed: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    /// The process to read, when Duet is running.
    public static func runningProcess() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func find(_ identifier: String, under element: AXUIElement, depth: Int = 0, budget: inout Int) -> AXUIElement? {
        budget -= 1
        guard budget > 0, depth < 30 else { return nil }
        if attribute(element, "AXIdentifier") as? String == identifier { return element }
        for child in (attribute(element, "AXChildren") as? [AXUIElement]) ?? [] {
            if let found = find(identifier, under: child, depth: depth + 1, budget: &budget) { return found }
        }
        return nil
    }

    public struct Look: Equatable, Sendable {
        /// The person's own messages in view, in every chat window.
        public var messages: [DuetMessage] = []
        /// Messages of theirs whose labels did not have the expected shape: not counted.
        public var unreadable = 0
    }

    /// What is in view now. Nil without the permission, or when no chat is on screen. Slow enough
    /// (it asks another process many questions) to keep off the main thread.
    public static func look(process: pid_t) -> Look? {
        guard allowed else { return nil }
        let app = AXUIElementCreateApplication(process)
        // Duet being busy must not hold this up for long.
        AXUIElementSetMessagingTimeout(app, 0.5)
        var seen = Look()
        var found = false
        for window in (attribute(app, "AXWindows") as? [AXUIElement]) ?? [] {
            var budget = 3000
            guard let chat = find("chat-collection-view", under: window, budget: &budget) else { continue }
            found = true
            for child in (attribute(chat, "AXChildren") as? [AXUIElement]) ?? []
            where attribute(child, "AXIdentifier") as? String == "aibo-user-bubble" {
                if let message = DuetMessage.parse(description: attribute(child, "AXDescription") as? String ?? "",
                                                   value: attribute(child, "AXValue") as? String ?? "") {
                    seen.messages.append(message)
                } else {
                    seen.unreadable += 1
                }
            }
        }
        return found ? seen : nil
    }
}
