import Foundation
import Testing
import AIStageCore

@Suite("AgentWorkState")
struct AgentWorkStateTests {
    private let app = BuiltinCatalog.apps[4]
    private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    private func step(
        _ state: ActivityTrackerState,
        _ observation: ProcessObservation,
        at time: Date,
        selected: Bool = false
    ) -> (ActivityTrackerState, AppRuntimeSnapshot) {
        StatusEngine.makeSnapshot(
            app: app,
            observation: observation,
            state: state,
            isSelected: selected,
            now: time
        )
    }

    @Test func idleRunningFinishedThenViewedReturnsToIdle() {
        let quiet = makeObservation(hidden: true, cpu: 40)
        #expect(step(.initial, quiet, at: t0).1.workState == .idle)

        let busy = makeObservation(hidden: true, session: .running, sessionDetail: "Codex 会话正在执行")
        let running = step(.initial, busy, at: t0)
        #expect(running.1.workState == .running)
        #expect(running.1.stateReason == "Codex 会话正在执行")

        let doneAt = t0.addingTimeInterval(24)
        let finished = step(running.0, makeObservation(hidden: true, session: .quiet), at: doneAt)
        #expect(finished.1.workState == .finished)
        #expect(finished.1.stateReason == "后台任务已完成，点击查看验收")
        #expect(StatusPresentation.taskLine(snapshot: finished.1, now: doneAt) == "任务结束 · 耗时 24s")

        let viewed = StatusEngine.acknowledgeFocus(finished.0, now: doneAt.addingTimeInterval(1))
        let idle = step(viewed, makeObservation(front: true, cpu: 0.2, children: 6), at: doneAt.addingTimeInterval(1))
        #expect(idle.1.workState == .idle)
        #expect(idle.1.stateReason == "已查看，等待下一轮任务")
    }

    @Test func reviewOutranksRunningAndClearsWhenTheSignalGoesAway() {
        let approval = makeObservation(hidden: true, title: "Approve tool call", cpu: 40, badge: "1")
        let second = step(.initial, approval, at: t0)
        #expect(second.1.activity == .idle)
        #expect(second.1.workState == .awaitingReview)
        #expect(second.1.stateReason == "窗口标题提示需要审核")

        let cleared = step(second.0, makeObservation(front: true, cpu: 0.1), at: t0.addingTimeInterval(4))
        #expect(cleared.1.workState == .idle)
    }

    @Test func backgroundDockBadgeRequestsReview() {
        let snap = step(.initial, makeObservation(hidden: true, cpu: 0.1, badge: "2"), at: t0).1
        #expect(snap.workState == .awaitingReview)
        #expect(snap.stateReason == "检测到 Dock 角标或审核弹窗")
        let front = step(.initial, makeObservation(front: true, cpu: 0.1, badge: "2"), at: t0).1
        #expect(front.workState != .awaitingReview)
    }

    @Test func manualReviewAndMarkIdle() {
        var state = ActivityTrackerState.initial
        state = StatusEngine.markAwaitingReview(state)
        let marked = step(state, makeObservation(hidden: true, cpu: 0.1), at: t0)
        #expect(marked.1.workState == .awaitingReview)
        let idle = StatusEngine.markIdle(marked.0, now: t0, statusToken: nil)
        let cleared = step(idle, makeObservation(hidden: true, cpu: 0.1, badge: "9"), at: t0.addingTimeInterval(1))
        #expect(cleared.1.workState == .idle)
    }

    @Test func statusFileOverrideAndStaleFile() {
        let now = t0
        let fresh = #"{"state":"awaiting_review","detail":"请批准写入文件"}"#.data(using: .utf8)!
        let encoded = AgentStatusFile.parse(data: fresh, now: now, fileModifiedAt: now.addingTimeInterval(-30))
        #expect(encoded?.state == .awaitingReview)
        #expect(encoded?.detail == "请批准写入文件")

        let staleJSON = #"{"state":"running","updatedAt":"2020-01-01T00:00:00Z"}"#.data(using: .utf8)!
        #expect(AgentStatusFile.parse(data: staleJSON, now: now, fileModifiedAt: now.addingTimeInterval(-1_000)) == nil)

        let drop = AgentStatusDrop(state: .running, detail: "hook: 正在改代码", token: "token-1")
        let overridden = step(.initial, makeObservation(hidden: true, cpu: 0.1, statusDrop: drop), at: t0)
        #expect(overridden.1.workState == .running)
        #expect(overridden.1.stateReason == "hook: 正在改代码")

        var acknowledged = ActivityTrackerState.initial
        acknowledged.acknowledgedStatusToken = "token-1"
        let sameToken = AgentStatusDrop(state: .finished, detail: nil, token: "token-1")
        let ignored = step(acknowledged, makeObservation(hidden: true, cpu: 0.1, statusDrop: sameToken), at: t0.addingTimeInterval(2))
        #expect(ignored.1.workState == .idle)

        let next = AgentStatusDrop(state: .finished, detail: "改完了", token: "token-2")
        let again = step(acknowledged, makeObservation(hidden: true, cpu: 0.1, statusDrop: next), at: t0.addingTimeInterval(3))
        #expect(again.1.workState == .finished)
        #expect(again.1.stateReason == "改完了")
    }

    @Test func sheetPromptIsReview() {
        let snap = step(.initial, makeObservation(hidden: true, cpu: 0.2, reviewPrompt: true), at: t0).1
        #expect(snap.workState == .awaitingReview)
        #expect(snap.stateReason == "检测到审核弹窗")
    }
}
