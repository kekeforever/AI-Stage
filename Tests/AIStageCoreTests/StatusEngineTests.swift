import Foundation
import Testing
import AIStageCore

@Suite("StatusEngine")
struct StatusEngineTests {
    private let app = BuiltinCatalog.apps[0]
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func reduce(
        _ state: ActivityTrackerState,
        _ observation: ProcessObservation,
        selected: Bool = false,
        at time: Date
    ) -> (ActivityTrackerState, AppRuntimeSnapshot) {
        StatusEngine.makeSnapshot(
            app: app,
            observation: observation,
            state: state,
            isSelected: selected,
            now: time
        )
    }

    @Test func lifecycleLabels() {
        #expect(AppLifecycle.notRunning.localizedTitle == "未启动")
        #expect(AppLifecycle.launching.localizedTitle == "启动中")
        #expect(AppLifecycle.ready.localizedTitle == "运行中（已就绪）")
        #expect(AppLifecycle.background.localizedTitle == "后台运行")
        #expect(AppLifecycle.noWindow.localizedTitle == "无窗口")
        #expect(ActivitySignal.active.localizedTitle == "活跃中")
        #expect(ActivitySignal.recentActivity.localizedTitle == "刚有动态")
    }

    @Test func processLifecycleBranches() {
        let absent = reduce(.initial, makeObservation(running: false, window: false), at: t0).1
        #expect(absent.lifecycle == .notRunning)

        let launching = StatusEngine.noteLaunchRequested(.initial, now: t0)
        let waiting = reduce(launching, makeObservation(running: false, window: false), at: t0.addingTimeInterval(2)).1
        #expect(waiting.lifecycle == .launching)

        let pending = StatusEngine.noteLaunchRequested(.initial, now: t0)
        let appeared = reduce(
            pending,
            makeObservation(running: true, window: false, hidden: true),
            at: t0.addingTimeInterval(1)
        )
        #expect(appeared.1.lifecycle == .background)
        #expect(appeared.0.launchPendingSince == nil)
        #expect(StatusPresentation.primaryLabel(lifecycle: appeared.1.lifecycle, activity: appeared.1.activity) == "空闲")

        let timedOut = reduce(
            pending,
            makeObservation(running: false, window: false),
            at: t0.addingTimeInterval(11)
        )
        #expect(timedOut.1.lifecycle == .notRunning)
        #expect(timedOut.0.launchPendingSince == nil)

        let ready = reduce(.initial, makeObservation(front: true), at: t0).1
        #expect(ready.lifecycle == .ready)

        let frontWindowless = reduce(.initial, makeObservation(window: false, front: true), at: t0).1
        #expect(frontWindowless.lifecycle == .noWindow)

        let hidden = reduce(.initial, makeObservation(hidden: true, front: false), at: t0).1
        #expect(hidden.lifecycle == .background)

        let inactive = reduce(.initial, makeObservation(hidden: false, front: false), at: t0).1
        #expect(inactive.lifecycle == .background)
    }

    @Test func shortCPUSpikeDoesNotMarkUnread() {
        let first = reduce(.initial, makeObservation(cpu: 80, workers: 4), at: t0)
        let second = reduce(first.0, makeObservation(cpu: 60, workers: 3), at: t0.addingTimeInterval(2))
        #expect(first.1.workState == .idle)
        #expect(second.1.workState == .idle)
        #expect(!second.1.unread)
    }

    @Test func burstEndWhileBackgroundMarksRecentActivity() {
        let first = reduce(.initial, makeObservation(hidden: true, session: .running, sessionDetail: "Codex 会话正在执行"), at: t0)
        #expect(first.1.activity == .active)
        #expect(first.1.workState == .running)
        let third = reduce(first.0, makeObservation(hidden: true, session: .quiet), at: t0.addingTimeInterval(20))
        #expect(third.1.activity == .recentActivity)
        #expect(third.1.unread)
        #expect(third.1.workState == .finished)
        #expect(StatusPresentation.primaryLabel(lifecycle: third.1.lifecycle, activity: third.1.activity, finishedTask: true) == "任务结束")
    }

    @Test func burstEndWhileFrontmostDoesNotMarkUnread() {
        let first = reduce(.initial, makeObservation(front: true, session: .running), at: t0)
        #expect(first.1.activity == .active)
        let third = reduce(first.0, makeObservation(front: true, session: .quiet), at: t0.addingTimeInterval(4))
        #expect(third.1.lifecycle == .ready)
        #expect(third.1.activity == .idle)
        #expect(third.1.workState == .idle)
        #expect(!third.1.unread)
    }

    @Test func acknowledgedBadgePreventsRepeatedReviewUntilBadgeChanges() {
        let bgWithBadge = reduce(.initial, makeObservation(hidden: true, badge: "2"), at: t0)
        #expect(bgWithBadge.1.workState == .awaitingReview)

        let viewed = reduce(bgWithBadge.0, makeObservation(front: true, badge: "2"), at: t0.addingTimeInterval(1))
        #expect(viewed.1.workState == .idle)

        let backToBackgroundSameBadge = reduce(viewed.0, makeObservation(hidden: true, badge: "2"), at: t0.addingTimeInterval(2))
        #expect(backToBackgroundSameBadge.1.workState == .idle)

        let badgeIncremented = reduce(backToBackgroundSameBadge.0, makeObservation(hidden: true, badge: "3"), at: t0.addingTimeInterval(3))
        #expect(badgeIncremented.1.workState == .awaitingReview)
    }

    @Test func zeroBadgeIsIgnored() {
        #expect(StatusEngine.normalizedBadge(" 0 ") == nil)
        #expect(StatusEngine.normalizedBadge("   ") == nil)
        #expect(StatusEngine.normalizedBadge(" 2 ") == "2")
        let snap = reduce(.initial, makeObservation(hidden: true, badge: "0"), at: t0).1
        #expect(snap.dockBadge == nil)
    }

    @Test func acknowledgeFocusClearsUnread() {
        var state = ActivityTrackerState.initial
        state.activity = .recentActivity
        state.unread = true
        let cleared = StatusEngine.acknowledgeFocus(state, now: t0)
        #expect(!cleared.unread)
        #expect(cleared.activity == .idle)
        #expect(cleared.lastFocusedAt == t0)
    }

    @Test func missingBundleShowsNotInstalledOnlyWhenStopped() {
        #expect(StatusPresentation.availabilityLabel(bundleExists: false, lifecycle: .notRunning) == "未安装")
        #expect(StatusPresentation.availabilityLabel(bundleExists: false, lifecycle: .ready) == nil)
        #expect(StatusPresentation.availabilityLabel(bundleExists: true, lifecycle: .notRunning) == nil)
    }

    @Test func stoppedAppDropsResourceNumbers() {
        var state = ActivityTrackerState.initial
        state.activity = .active
        state.unread = true
        let snap = reduce(state, makeObservation(running: false, cpu: 80, memory: 900), selected: true, at: t0).1
        #expect(snap.lifecycle == .notRunning)
        expectClose(snap.cpuPercent, 0)
        expectClose(snap.memoryMB, 0)
        #expect(snap.uptimeSeconds == nil)
        #expect(!snap.unread)
    }

    @Test func transitionNotifierEmitsAlertsOnReviewAndFinishedOnly() {
        let base = snapshot(.background, .active, memory: 200, unread: false, workState: .running)
        let review = snapshot(.background, .idle, memory: 200, unread: true, workState: .awaitingReview)
        let finished = snapshot(.background, .recentActivity, memory: 200, unread: true, workState: .finished)

        let reviewAlert = TransitionNotifier.evaluate(previous: base, current: review, appName: "Claude")
        #expect(reviewAlert?.workState == .awaitingReview)
        #expect(reviewAlert?.title == "Claude 等待审核")

        let doneAlert = TransitionNotifier.evaluate(previous: base, current: finished, appName: "Codex")
        #expect(doneAlert?.workState == .finished)
        #expect(doneAlert?.title == "Codex 任务已完成")

        #expect(TransitionNotifier.evaluate(previous: nil, current: finished, appName: "Codex") == nil)
        #expect(TransitionNotifier.evaluate(previous: finished, current: finished, appName: "Codex") == nil)
    }

    private func snapshot(
        _ lifecycle: AppLifecycle,
        _ activity: ActivitySignal,
        memory: Double,
        unread: Bool,
        workState: AgentWorkState = .idle
    ) -> AppRuntimeSnapshot {
        AppRuntimeSnapshot(
            id: UUID(),
            bundleIdentifier: "test",
            lifecycle: lifecycle,
            activity: activity,
            unread: unread,
            windowTitle: nil,
            cpuPercent: 0,
            memoryMB: memory,
            uptimeSeconds: nil,
            dockBadge: nil,
            lastFocusedAt: nil,
            lastSignalAt: activity == .idle ? nil : t0,
            pid: nil,
            bundleExists: true,
            workState: workState
        )
    }
}
