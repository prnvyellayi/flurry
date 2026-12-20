import Foundation
import Security

/// Decides whether a downloaded bundle may replace the running app. Nothing in the bundle is executed.
///
/// An update is trusted when its code signature is valid and it satisfies the RUNNING app's own
/// designated requirement: for a release signed with the stable "Flurry Release Signing"
/// certificate, that is the bundle identifier plus the certificate's hash. No other key is embedded.
public enum TrustCheck {
    public enum Outcome: Equatable {
        /// The full check passed.
        case trusted
        /// The running copy is ad-hoc signed, so its requirement is a code hash nothing can satisfy.
        /// Only SHA-256 (checked on fetch), a valid signature, the bundle id and the version were checked.
        case reducedTrust
        /// Ad-hoc running copy, and the caller wants the full check: this copy cannot update itself automatically.
        case cannotSelfUpdate
        case untrusted(String)
    }

    private static let strict = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode))

    private static func info(_ app: URL) -> [String: Any]? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    private static func staticCode(_ url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        return SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess ? code : nil
    }

    /// The running app's designated requirement as text, or nil when it has none (unsigned).
    public static func designatedRequirement(of app: URL) -> String? {
        guard let code = staticCode(app) else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }

    /// True when the app is ad-hoc signed (its requirement is a code hash). Nil when unsigned or unreadable.
    public static func isAdHoc(app: URL) -> Bool? {
        designatedRequirement(of: app).map { $0.contains("cdhash") }
    }

    public static func check(staged: URL, running: URL, expectedVersion: String, allowReduced: Bool) -> Outcome {
        guard let stagedInfo = info(staged) else { return .untrusted("the downloaded app has no Info.plist") }
        guard let runningInfo = info(running), let runningID = runningInfo["CFBundleIdentifier"] as? String else {
            return .untrusted("the installed app's Info.plist could not be read")
        }
        guard stagedInfo["CFBundleIdentifier"] as? String == runningID else {
            return .untrusted("the downloaded app's bundle identifier is not \(runningID)")
        }
        guard stagedInfo["CFBundleShortVersionString"] as? String == expectedVersion else {
            return .untrusted("the downloaded app's version is \(stagedInfo["CFBundleShortVersionString"] as? String ?? "missing"), not \(expectedVersion) as published")
        }
        guard let stagedCode = staticCode(staged) else { return .untrusted("the downloaded app's code could not be read") }
        var error: Unmanaged<CFError>?
        guard SecStaticCodeCheckValidityWithErrors(stagedCode, strict, nil, &error) == errSecSuccess else {
            let why = error?.takeRetainedValue().localizedDescription ?? "invalid"
            return .untrusted("the downloaded app's code signature is not valid (\(why))")
        }
        guard let text = designatedRequirement(of: running), let runningCode = staticCode(running) else {
            return allowReduced ? .reducedTrust : .cannotSelfUpdate
        }
        if text.contains("cdhash") { return allowReduced ? .reducedTrust : .cannotSelfUpdate }
        var requirement: SecRequirement?
        var copy: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(runningCode, [], &copy) == errSecSuccess, let copy else { return .cannotSelfUpdate }
        requirement = copy
        var failure: Unmanaged<CFError>?
        guard SecStaticCodeCheckValidityWithErrors(stagedCode, strict, requirement, &failure) == errSecSuccess else {
            return .untrusted("the downloaded app was not signed by the same identity as the installed one (\(text))")
        }
        return .trusted
    }
}
