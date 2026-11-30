import Foundation
import Testing
import AIStageCore

@Suite("SwitchReliability")
struct SwitchReliabilityTests {
    private let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    private let app = BuiltinCatalog.apps[0]

    @Test func alreadyRunningHiddenAppIsNeverLaunchingWithoutAccessibility() {
        let observation = makeObservation(
            running: true,
            window: false,
            hidden: true,
            front: false,
            cpu: 0.2
        )
        let pending = StatusEngine.noteLaunchRequested(.initial, now: t0)
        let result = StatusEngine.makeSnapshot(
            app: app,
            observation: observation,
            state: pending,
            isSelected: false,
            now: t0.addingTimeInterval(2)
        )
        #expect(result.snapshot.lifecycle == .background)
        #expect(result.state.launchPendingSince == nil)
        #expect(StatusPresentation.primaryLabel(lifecycle: result.snapshot.lifecycle, activity: result.snapshot.activity) == "空闲")
    }

    @Test func launchingExpiresAndOnlyAppliesBeforeTheProcessExists() {
        let requested = StatusEngine.noteLaunchRequested(.initial, now: t0)
        let waiting = StatusEngine.makeSnapshot(
            app: app,
            observation: makeObservation(running: false, window: false),
            state: requested,
            isSelected: true,
            now: t0.addingTimeInterval(3)
        )
        #expect(waiting.snapshot.lifecycle == .launching)

        let expired = StatusEngine.makeSnapshot(
            app: app,
            observation: makeObservation(running: false, window: false),
            state: waiting.state,
            isSelected: false,
            now: t0.addingTimeInterval(10.1)
        )
        #expect(expired.snapshot.lifecycle == .notRunning)
        #expect(expired.state.launchPendingSince == nil)
    }

    @Test func switchHidesOthersBeforeRaisingARunningTarget() {
        let steps = SwitchSequencer.steps(
            targetIsRunning: true,
            accessibilityTrusted: false,
            autoHideOthers: true,
            previousIsDifferent: true
        )
        #expect(steps.first == .hidePrevious)
        #expect(steps == [.hidePrevious, .unhideTarget, .reopenTarget, .activateTarget])
        #expect(!steps.contains(.launch))
        #expect(!steps.contains(.unminimizeAndSnap))
    }

    @Test func switchNeverHidesTheTargetBundle() {
        let bundles = [
            "com.openai.codex",
            "com.anthropic.claudefordesktop",
            "com.deepseek.dsh",
            "com.openai.codex"
        ]
        let hidden = SwitchSequencer.bundlesToHide(
            managedBundleIDs: bundles,
            targetBundleID: "com.openai.codex",
            autoHideOthers: true
        )
        #expect(hidden == ["com.anthropic.claudefordesktop", "com.deepseek.dsh"])
        #expect(!hidden.contains("com.openai.codex"))
        #expect(SwitchSequencer.bundlesToHide(
            managedBundleIDs: bundles,
            targetBundleID: "com.openai.codex",
            autoHideOthers: false
        ).isEmpty)
    }

    @Test func freshLaunchHidesPreviousOnlyAfterTheTargetSteps() throws {
        let steps = SwitchSequencer.steps(
            targetIsRunning: false,
            accessibilityTrusted: true,
            autoHideOthers: true,
            previousIsDifferent: true
        )
        #expect(steps.first == .launch)
        #expect(steps.last == .hidePrevious)
        let hideIndex = try #require(steps.firstIndex(of: .hidePrevious))
        let activateIndex = try #require(steps.firstIndex(of: .activateTarget))
        #expect(hideIndex > activateIndex)
    }
}
