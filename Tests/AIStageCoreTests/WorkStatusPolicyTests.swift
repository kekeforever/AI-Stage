import Foundation
import Testing
import AIStageCore

@Suite("Work status only for AI apps")
struct WorkStatusPolicyTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func factoryAndKnownClientsKeepStatusDetection() {
        #expect(BuiltinCatalog.apps.allSatisfy(BuiltinCatalog.tracksWorkStatus))
        let sessionBundles = [
            "com.openai.codex",
            "com.openai.chat",
            "com.anthropic.claudefordesktop",
            "com.minimax.agent.cn",
            "com.deepseek.dsh",
            "com.google.GeminiMacOS",
            "com.anysphere.sand"
        ]
        for bundle in sessionBundles {
            let renamed = ManagedApp(
                id: UUID(),
                displayName: "Renamed",
                bundleIdentifier: bundle,
                path: "/Users/me/Apps/Renamed.app",
                order: 0
            )
            #expect(BuiltinCatalog.tracksWorkStatus(renamed))
        }

        let cursorByName = ManagedApp(
            id: UUID(),
            displayName: "Cursor",
            bundleIdentifier: "com.example.not-in-catalog",
            path: "/Applications/Cursor.app",
            order: 0
        )
        #expect(BuiltinCatalog.tracksWorkStatus(cursorByName))

        let cursorByDisplayName = ManagedApp(
            id: UUID(),
            displayName: "Cursor",
            bundleIdentifier: "com.example.not-in-catalog",
            path: "/Users/me/Downloads/Custom.app",
            order: 0
        )
        #expect(BuiltinCatalog.tracksWorkStatus(cursorByDisplayName))
    }

    @Test func workBuddyStaysAnAIClient() {
        let editions = [
            ("WorkBuddy", "com.tencent.workbuddy.mac", "/Applications/WorkBuddy.app"),
            ("WorkBuddy", "com.workbuddy.workbuddy", "/Applications/WorkBuddy.app"),
            ("WorkBuddy AI", "com.workbuddy.workbuddy-ai", "/Applications/WorkBuddy AI.app")
        ]
        for (name, bundle, path) in editions {
            let app = ManagedApp(
                id: UUID(),
                displayName: name,
                bundleIdentifier: bundle,
                path: path,
                order: 0
            )
            #expect(BuiltinCatalog.tracksWorkStatus(app))
            #expect(BuiltinCatalog.isKnownAIApp(bundleIdentifier: bundle, fileName: URL(fileURLWithPath: path).lastPathComponent))
        }
    }

    @Test func visualStudioCodeAndTerminalAreNotProbed() {
        let code = visualStudioCode()
        let terminal = appleTerminal()
        #expect(!BuiltinCatalog.tracksWorkStatus(code))
        #expect(!BuiltinCatalog.tracksWorkStatus(terminal))
        #expect(!BuiltinCatalog.isKnownAIApp(bundleIdentifier: code.bundleIdentifier, fileName: "Visual Studio Code.app"))
        #expect(!BuiltinCatalog.isKnownAIApp(bundleIdentifier: code.bundleIdentifier, fileName: "Code.app"))
        #expect(!BuiltinCatalog.tracksWorkStatus(bundleIdentifier: "com.apple.Terminal", fileName: "Terminal.app"))

        let stage = BuiltinCatalog.apps + [code, terminal]
        let tracked = BuiltinCatalog.appsTrackingWorkStatus(stage)
        #expect(tracked.map(\.id) == BuiltinCatalog.apps.map(\.id))
        #expect(tracked.map(\.bundleIdentifier) == BuiltinCatalog.apps.map(\.bundleIdentifier))
    }

    @Test func nonAIAppsStayInTheListAndCanStillBeOrdered() throws {
        let code = visualStudioCode()
        let terminal = appleTerminal()
        let added = try AppListEditor.adding(code, to: BuiltinCatalog.apps).get()
        let withTerminal = try AppListEditor.adding(terminal, to: added).get()
        #expect(withTerminal.map(\.bundleIdentifier).contains(code.bundleIdentifier))
        #expect(withTerminal.map(\.bundleIdentifier).contains(terminal.bundleIdentifier))

        let moved = AppListEditor.moving(id: code.id, by: -1, in: withTerminal)
        #expect(moved.contains { $0.id == code.id })
        #expect(moved.map(\.order) == Array(0..<moved.count))

        let removedAI = AppListEditor.removing(id: BuiltinCatalog.chatGPT, from: withTerminal)
        #expect(removedAI.contains { $0.id == code.id })
        #expect(removedAI.contains { $0.id == terminal.id })
    }

    @Test func noisySignalsDoNotBecomeTaskStatusForOtherApps() {
        let code = visualStudioCode()
        let noisy = makeObservation(
            hidden: true,
            front: false,
            title: "Approve this command",
            cpu: 80,
            badge: "3",
            children: 40,
            workers: 6,
            busyIndicator: true,
            reviewPrompt: true,
            statusDrop: AgentStatusDrop(state: .awaitingReview, detail: "请批准命令", token: "token-1"),
            session: .running,
            sessionDetail: "本地会话正在执行"
        )

        let first = StatusEngine.makeSnapshot(
            app: code,
            observation: noisy,
            state: .initial,
            isSelected: false,
            now: t0
        )
        let second = StatusEngine.makeSnapshot(
            app: code,
            observation: noisy,
            state: first.state,
            isSelected: false,
            now: t0.addingTimeInterval(2)
        )

        #expect(!second.snapshot.tracksWorkStatus)
        #expect(second.snapshot.lifecycle == .background)
        #expect(second.snapshot.pid == noisy.pid)
        #expect(second.snapshot.activity == .idle)
        #expect(!second.snapshot.unread)
        #expect(second.snapshot.workState != .running)
        #expect(second.snapshot.workState != .awaitingReview)
        #expect(second.snapshot.workState != .finished)
        #expect(second.snapshot.dockBadge == nil)
        #expect(second.snapshot.windowTitle == nil)
        #expect(second.snapshot.cpuPercent == 0)
        #expect(second.snapshot.memoryMB == 0)
        #expect(second.snapshot.childCount == 0)
        #expect(StatusPresentation.taskStatusLabel(snapshot: second.snapshot, now: t0) == nil)
        #expect(StatusPresentation.visibleInstallLabel(snapshot: second.snapshot) == nil)
        #expect(TransitionNotifier.evaluate(previous: first.snapshot, current: second.snapshot, appName: "Code") == nil)

        let ai = StatusEngine.makeSnapshot(
            app: BuiltinCatalog.apps[0],
            observation: noisy,
            state: .initial,
            isSelected: false,
            now: t0
        )
        #expect(ai.snapshot.tracksWorkStatus)
        #expect(ai.snapshot.workState == .awaitingReview)
        #expect(ai.snapshot.workState.localizedTitle == "等待审核")
        #expect(StatusPresentation.taskStatusLabel(snapshot: ai.snapshot, now: t0)?.isEmpty == false)
    }

    @Test func nonAILaunchStillExposesLifecycleForSwitching() {
        let terminal = appleTerminal()
        let pending = StatusEngine.noteLaunchRequested(.initial, now: t0)
        let waiting = StatusEngine.makeSnapshot(
            app: terminal,
            observation: makeObservation(running: false, window: false),
            state: pending,
            isSelected: true,
            now: t0.addingTimeInterval(1)
        )
        #expect(waiting.snapshot.lifecycle == .launching)
        #expect(waiting.state.launchPendingSince != nil)
        #expect(StatusPresentation.taskStatusLabel(snapshot: waiting.snapshot, now: t0) == nil)
        #expect(StatusPresentation.visibleInstallLabel(snapshot: waiting.snapshot) == nil)

        let running = StatusEngine.makeSnapshot(
            app: terminal,
            observation: makeObservation(hidden: true, front: false),
            state: pending,
            isSelected: false,
            now: t0.addingTimeInterval(2)
        )
        #expect(running.snapshot.lifecycle == .background)
        let plan = SwitchPlanner.plan(
            target: running.snapshot.lifecycle,
            autoHideOthers: true,
            previousIsDifferent: true
        )
        #expect(plan.shouldActivate)
        #expect(plan.shouldSnap)
        #expect(!plan.shouldLaunch)
    }

    @Test func missingNonAIBundleHasNoInstallOrTaskLabel() {
        let missing = StatusEngine.makeSnapshot(
            app: appleTerminal(),
            observation: makeObservation(running: false, window: false, exists: false),
            state: .initial,
            isSelected: false,
            now: t0
        ).snapshot
        #expect(missing.lifecycle == .notRunning)
        #expect(!missing.bundleExists)
        #expect(StatusPresentation.taskStatusLabel(snapshot: missing, now: t0) == nil)
        #expect(StatusPresentation.visibleInstallLabel(snapshot: missing) == nil)

        let missingAI = StatusEngine.makeSnapshot(
            app: BuiltinCatalog.apps[0],
            observation: makeObservation(running: false, window: false, exists: false),
            state: .initial,
            isSelected: false,
            now: t0
        ).snapshot
        #expect(StatusPresentation.visibleInstallLabel(snapshot: missingAI) == "未安装")
        #expect(StatusPresentation.taskStatusLabel(snapshot: missingAI, now: t0) == "未启动")
    }

    @Test func fleetCountsIgnoreAppsThatDoNotTrackWorkStatus() {
        let ai = AppRuntimeSnapshot(
            id: UUID(),
            bundleIdentifier: "com.openai.codex",
            lifecycle: .ready,
            activity: .idle,
            unread: false,
            windowTitle: nil,
            cpuPercent: 5,
            memoryMB: 100,
            uptimeSeconds: nil,
            dockBadge: nil,
            lastFocusedAt: nil,
            lastSignalAt: nil,
            pid: 1,
            bundleExists: true,
            workState: .idle,
            tracksWorkStatus: true
        )
        let code = StatusEngine.makeSnapshot(
            app: visualStudioCode(),
            observation: makeObservation(hidden: true, cpu: 40, memory: 900, children: 20),
            state: .initial,
            isSelected: false,
            now: t0
        ).snapshot
        let impostor = AppRuntimeSnapshot(
            id: UUID(),
            bundleIdentifier: "com.apple.Terminal",
            lifecycle: .background,
            activity: .active,
            unread: true,
            windowTitle: "Approve",
            cpuPercent: 40,
            memoryMB: 900,
            uptimeSeconds: 10,
            dockBadge: "1",
            lastFocusedAt: nil,
            lastSignalAt: t0,
            pid: 2,
            bundleExists: true,
            childCount: 4,
            activeWorkerCount: 2,
            workState: .running,
            tracksWorkStatus: false
        )

        let summary = FleetMetrics.summarize([ai, code, impostor])
        #expect(summary.total == 1)
        #expect(summary.running == 1)
        #expect(summary.idle == 1)
        #expect(summary.working == 0)
        #expect(summary.awaitingReview == 0)
        #expect(summary.justFinished == 0)
        #expect(summary.busy == 0)
        #expect(summary.unread == 0)
        expectClose(summary.totalCPUPercent, 5)
        expectClose(summary.totalMemoryMB, 100)
    }

    private func visualStudioCode() -> ManagedApp {
        ManagedApp(
            id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            displayName: "Code",
            bundleIdentifier: "com.microsoft.VSCode",
            path: "/Applications/Visual Studio Code.app",
            order: 6
        )
    }

    private func appleTerminal() -> ManagedApp {
        ManagedApp(
            id: UUID(uuidString: "BBBBBBBB-CCCC-DDDD-EEEE-FFFFFFFFFFFF")!,
            displayName: "终端",
            bundleIdentifier: "com.apple.Terminal",
            path: "/System/Applications/Utilities/Terminal.app",
            order: 7
        )
    }
}
