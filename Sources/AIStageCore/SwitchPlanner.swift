import Foundation

public enum SwitchPlanner {
    public static func plan(
        target: AppLifecycle,
        autoHideOthers: Bool,
        previousIsDifferent: Bool
    ) -> SwitchPlan {
        let hide = autoHideOthers && previousIsDifferent
        switch target {
        case .notRunning:
            return SwitchPlan(
                shouldLaunch: true,
                shouldActivate: true,
                shouldSnap: true,
                shouldHidePrevious: hide,
                shouldClearUnread: true,
                deferHideUntilSnapped: true
            )
        case .launching, .noWindow:
            return SwitchPlan(
                shouldLaunch: false,
                shouldActivate: true,
                shouldSnap: true,
                shouldHidePrevious: hide,
                shouldClearUnread: true,
                deferHideUntilSnapped: true
            )
        case .ready, .background:
            return SwitchPlan(
                shouldLaunch: false,
                shouldActivate: true,
                shouldSnap: true,
                shouldHidePrevious: hide,
                shouldClearUnread: true,
                deferHideUntilSnapped: false
            )
        }
    }
}
