import Foundation
import Testing
import AIStageCore

@Suite("ProcessTree & BackgroundTask")
struct ProcessTreeTests {
    @Test func parsesTreeLinesWithSpacedCommandNames() {
        let output = """
          10  1  0.2  2048 01:00:00 ChatGPT
          11  10  12.5  4096 00:10 node
          12  11  3.5  1024 00:04 codex
          99  1  40.0  8192 02:00 Other App
        """
        let nodes = ProcessTree.parsePS(output: output)
        #expect(nodes.map(\.pid) == [10, 11, 12, 99])
        #expect(nodes[0].command == "ChatGPT")
        #expect(nodes[1].parentPID == 10)
        expectClose(nodes[1].residentMemoryMB, 4)
        #expect(nodes[1].uptime == 10)
    }

    @Test func aggregatesMultilevelDescendantsAndIgnoresOtherTrees() {
        let nodes = [
            ProcessNode(pid: 10, parentPID: 1, cpuPercent: 0.2, residentMemoryMB: 100, command: "Claude"),
            ProcessNode(pid: 11, parentPID: 10, cpuPercent: 0.1, residentMemoryMB: 40, command: "Claude Helper"),
            ProcessNode(pid: 12, parentPID: 11, cpuPercent: 12.5, residentMemoryMB: 80, command: "node"),
            ProcessNode(pid: 13, parentPID: 12, cpuPercent: 3.4, residentMemoryMB: 20, command: "codex"),
            ProcessNode(pid: 50, parentPID: 1, cpuPercent: 30, residentMemoryMB: 500, command: "Safari"),
            ProcessNode(pid: 51, parentPID: 50, cpuPercent: 9, residentMemoryMB: 100, command: "node")
        ]
        let tree = ProcessTree.aggregate(root: 10, nodes: nodes)
        #expect(tree.processCount == 4)
        #expect(tree.childCount == 3)
        expectClose(tree.cpuPercent, 0.2 + 0.1 + 12.5 + 3.4)
        expectClose(tree.memoryMB, 240)
        #expect(tree.activeWorkerCount == 2)
    }

    @Test func idleNamedToolIsNotAnActiveWorker() {
        #expect(!ProcessTree.isActiveWorker(command: "node", cpuPercent: 0.1))
        #expect(ProcessTree.isActiveWorker(command: "/usr/local/bin/node", cpuPercent: 0.5))
        #expect(ProcessTree.isActiveWorker(command: "Claude Helper (Renderer)", cpuPercent: 1.2))
        #expect(!ProcessTree.isActiveWorker(command: "Claude Helper", cpuPercent: 0.2))
    }

    @Test func cycleDoesNotLoop() {
        let nodes = [
            ProcessNode(pid: 1, parentPID: 2, cpuPercent: 1, residentMemoryMB: 1, command: "a"),
            ProcessNode(pid: 2, parentPID: 1, cpuPercent: 2, residentMemoryMB: 1, command: "node")
        ]
        let tree = ProcessTree.aggregate(root: 1, nodes: nodes)
        #expect(tree.processCount == 2)
        #expect(tree.childCount == 1)
    }

    @Test func missingRootIsEmpty() {
        let tree = ProcessTree.aggregate(root: 7, nodes: [])
        #expect(tree.processCount == 0)
        expectClose(tree.cpuPercent, 0)
    }
}

@Suite("Background Task State")
struct BackgroundTaskTests {
    private let app = BuiltinCatalog.apps[2]
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func step(
        _ state: ActivityTrackerState,
        _ observation: ProcessObservation,
        at time: Date
    ) -> (ActivityTrackerState, AppRuntimeSnapshot) {
        StatusEngine.makeSnapshot(app: app, observation: observation, state: state, isSelected: false, now: time)
    }

    @Test func oneTickSpikeDoesNotStartBackgroundTask() {
        let spiked = step(.initial, makeObservation(hidden: true, cpu: 80, children: 4, workers: 3), at: t0)
        #expect(spiked.1.workState == .idle)
        let idle = step(spiked.0, makeObservation(hidden: true, cpu: 70, children: 4, workers: 2), at: t0.addingTimeInterval(1.5))
        #expect(idle.1.workState == .idle)
        #expect(!idle.1.unread)
    }

    @Test func sustainedSessionBecomesBackgroundTaskThenFinished() {
        let running = step(.initial, makeObservation(hidden: true, session: .running, sessionDetail: "Codex 会话正在执行"), at: t0)
        #expect(running.1.workState == .running)
        #expect(running.1.stateReason == "Codex 会话正在执行")
        #expect(StatusPresentation.runningTaskCaption(elapsed: 18) == "运行中 18s")

        let doneAt = t0.addingTimeInterval(24)
        let done = step(running.0, makeObservation(hidden: true, session: .quiet), at: doneAt)
        #expect(done.1.activity == .recentActivity)
        #expect(done.1.unread)
        #expect(done.1.finishedTaskDuration == 24)
        #expect(StatusPresentation.primaryLabel(lifecycle: .background, activity: .recentActivity, finishedTask: true) == "任务结束")
        #expect(StatusPresentation.finishedTaskCaption(duration: 24) == "任务结束 · 耗时 24s")
        #expect(StatusPresentation.taskLine(snapshot: done.1, now: doneAt) == "任务结束 · 耗时 24s")

        let focused = StatusEngine.acknowledgeFocus(done.0, now: doneAt.addingTimeInterval(2))
        let cleared = step(focused, makeObservation(front: true, cpu: 0.2, children: 6), at: doneAt.addingTimeInterval(2))
        #expect(!cleared.1.unread)
        #expect(cleared.1.activity == .idle)
        #expect(cleared.1.finishedTaskDuration == nil)
        #expect(StatusPresentation.primaryLabel(lifecycle: .ready, activity: .idle) == "空闲")
    }

    @Test func busyIndicatorNeedsTwoPolls() {
        let signal = makeObservation(hidden: true, cpu: 0.2, busyIndicator: true)
        let first = step(.initial, signal, at: t0)
        #expect(first.1.activity == .idle)
        let second = step(first.0, signal, at: t0.addingTimeInterval(1.5))
        #expect(second.1.activity == .active)
        #expect(second.1.hasBusyIndicator)
    }

    @Test func fleetCountsBackgroundTasksAndUnreadCompletions() {
        let busy = AppRuntimeSnapshot(
            id: UUID(),
            bundleIdentifier: "a",
            lifecycle: .background,
            activity: .active,
            unread: false,
            windowTitle: nil,
            cpuPercent: 10,
            memoryMB: 100,
            uptimeSeconds: nil,
            dockBadge: nil,
            lastFocusedAt: nil,
            lastSignalAt: t0,
            pid: 1,
            bundleExists: true,
            taskStartedAt: t0,
            workState: .running
        )
        let finished = AppRuntimeSnapshot(
            id: UUID(),
            bundleIdentifier: "b",
            lifecycle: .background,
            activity: .recentActivity,
            unread: true,
            windowTitle: nil,
            cpuPercent: 0,
            memoryMB: 80,
            uptimeSeconds: nil,
            dockBadge: nil,
            lastFocusedAt: nil,
            lastSignalAt: t0,
            pid: 2,
            bundleExists: true,
            finishedTaskDuration: 35,
            workState: .finished
        )
        let summary = FleetMetrics.summarize([busy, finished])
        #expect(summary.backgroundBusy == 1)
        #expect(summary.justFinished == 1)
        #expect(summary.busy == 1)
        expectClose(summary.totalCPUPercent, 10)
    }
}
