import Foundation

/// Whether an available update should be installed on this Mac, and how it reads in `flurry status`.
public enum UpdateDecision {
    public enum Verdict: Equatable {
        case notNewer
        case osTooOld(String)
        case failedBefore
        case notInRollout(bucket: Int, rollout: Int)
        case eligible
    }

    /// `manual` is a person asking: the rollout percentage and an earlier failure do not stop them.
    public static func evaluate(manifest: UpdateManifest, running: String, bucket: Int, failed: [String],
                                os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion, manual: Bool) -> Verdict {
        guard let new = AppVersion(manifest.version), let current = AppVersion(running), new > current else { return .notNewer }
        let osText = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        if let need = AppVersion(manifest.minimumOS), let have = AppVersion(osText), have < need { return .osTooOld(manifest.minimumOS) }
        if manual { return .eligible }
        if failed.contains(manifest.version) { return .failedBefore }
        if bucket > manifest.rollout { return .notInRollout(bucket: bucket, rollout: manifest.rollout) }
        return .eligible
    }
}

public enum UpdateSummary {
    /// The `Updates` row of `flurry status`, and whether it needs attention.
    public static func line(autoUpdate: Bool, running: String?, available: AvailableUpdate?, state: UpdateState,
                            adHoc: Bool, bucket: Int?) -> (text: String, attention: Bool) {
        if let available, let running, let new = AppVersion(available.manifest.version), let cur = AppVersion(running), new > cur {
            let v = available.manifest.version
            if state.failedVersions.contains(v) { return ("\(v) failed to install last time: flurry update to retry", true) }
            let inRollout = (bucket ?? 1) <= available.manifest.rollout
            if !autoUpdate { return ("\(v) available: flurry update", false) }
            if adHoc { return ("\(v) available: flurry update", false) }
            if inRollout { return ("\(v) available: flurry update", false) }
        }
        return (autoUpdate ? "automatic · up to date" : "off", false)
    }
}
