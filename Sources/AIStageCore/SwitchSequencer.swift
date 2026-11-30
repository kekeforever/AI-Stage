import Foundation

public enum SwitchStep: String, Equatable, Sendable {
    case hidePrevious
    case launch
    case unhideTarget
    case reopenTarget
    case activateTarget
    case unminimizeAndSnap
}

public enum SwitchSequencer {
    /// Hide runs before the target is raised when it is already running, and only after launch when it is not.
    /// The target bundle is never in the hide list.
    public static func steps(
        targetIsRunning: Bool,
        accessibilityTrusted: Bool,
        autoHideOthers: Bool,
        previousIsDifferent: Bool
    ) -> [SwitchStep] {
        var steps: [SwitchStep] = []
        let hide = autoHideOthers && previousIsDifferent
        if hide && targetIsRunning {
            steps.append(.hidePrevious)
        }
        if !targetIsRunning {
            steps.append(.launch)
        }
        steps.append(.unhideTarget)
        steps.append(.reopenTarget)
        steps.append(.activateTarget)
        if accessibilityTrusted {
            steps.append(.unminimizeAndSnap)
        }
        if hide && !targetIsRunning {
            steps.append(.hidePrevious)
        }
        return steps
    }

    public static func bundlesToHide(managedBundleIDs: [String], targetBundleID: String, autoHideOthers: Bool) -> [String] {
        guard autoHideOthers else { return [] }
        var seen: Set<String> = []
        return managedBundleIDs.filter { bundle in
            guard bundle != targetBundleID, seen.insert(bundle).inserted else { return false }
            return true
        }
    }
}
