import Foundation

public enum StatusCopy {
    public static let heuristicNote = "状态来自本地会话与任务文件（Codex、ChatGPT、Claude、MiniMax、DeepSeek、Gemini、Grok Bot）、Cage 会话文件更新时间与汇总用量变化、可选状态文件、Dock 角标和辅助功能里的审核或停止控件。点击应用造成的 CPU 波动不会当成正在跑任务，也不会读取聊天正文。只有 AI 应用会检测这些状态；手动加入的其他应用仍可切换和吸附，但不展示任务状态，也不计入状态数量。"
}

public enum StatusPresentation {
    public static func primaryLabel(
        lifecycle: AppLifecycle,
        activity: ActivitySignal,
        finishedTask _: Bool = false
    ) -> String {
        switch (lifecycle, activity) {
        case (.ready, .active), (.background, .active), (.noWindow, .active):
            return "运行中"
        case (.ready, .idle), (.background, .idle), (.noWindow, .idle):
            return "空闲"
        case (.ready, .recentActivity), (.background, .recentActivity), (.noWindow, .recentActivity):
            return "任务结束"
        default:
            return lifecycle.localizedTitle
        }
    }

    public static func runningTaskCaption(elapsed: TimeInterval) -> String {
        "运行中 \(max(0, Int(elapsed.rounded(.down))))s"
    }

    public static func finishedTaskCaption(duration: TimeInterval) -> String {
        "任务结束 · 耗时 \(max(0, Int(duration.rounded())))s"
    }

    public static func taskDetail(cpu: Double, childCount: Int, activeWorkers: Int, memoryMB: Double) -> String {
        let cpuText = String(format: "%.1f", cpu.isFinite ? cpu : 0)
        return "进程树 CPU \(cpuText)% · 含子进程 \(childCount) 个（活跃 \(activeWorkers)）· 内存 \(StageFormat.memory(memoryMB))"
    }

    /// Task-status copy for the strip, overview, and menus. Nil when this app is not an AI client.
    public static func taskStatusLabel(snapshot: AppRuntimeSnapshot, now: Date) -> String? {
        guard snapshot.tracksWorkStatus else { return nil }
        return taskLine(snapshot: snapshot, now: now)
    }

    public static func taskLine(snapshot: AppRuntimeSnapshot, now: Date) -> String {
        switch snapshot.workState {
        case .running:
            let elapsed = Int((snapshot.taskElapsed(at: now) ?? 0).rounded(.down))
            return "运行中（已持续 \(elapsed)s）"
        case .awaitingReview:
            return snapshot.stateReason.isEmpty ? "等待审核" : snapshot.stateReason
        case .finished:
            let seconds = Int((snapshot.finishedTaskDuration ?? 0).rounded())
            return "任务结束 · 耗时 \(seconds)s"
        case .idle:
            return "空闲"
        case .launching:
            return "启动中"
        case .notRunning:
            return "未启动"
        }
    }

    public static func secondaryLabel(lifecycle: AppLifecycle, activity: ActivitySignal) -> String? {
        switch activity {
        case .idle:
            return nil
        case .active, .recentActivity:
            return lifecycle.localizedTitle
        }
    }

    public static func availabilityLabel(bundleExists: Bool, lifecycle: AppLifecycle) -> String? {
        if !bundleExists && lifecycle == .notRunning {
            return "未安装"
        }
        return nil
    }

    /// Install note on the stage. Non-AI apps show icon and name only, so this stays nil for them.
    public static func visibleInstallLabel(snapshot: AppRuntimeSnapshot) -> String? {
        guard snapshot.tracksWorkStatus else { return nil }
        return availabilityLabel(bundleExists: snapshot.bundleExists, lifecycle: snapshot.lifecycle)
    }
}

public enum FleetMetrics {
    public static func summarize(_ snapshots: [AppRuntimeSnapshot]) -> FleetSummary {
        let snapshots = snapshots.filter(\.tracksWorkStatus)
        let running = snapshots.filter { $0.lifecycle != .notRunning }.count
        let busy = snapshots.filter { $0.activity == .active }.count
        let unread = snapshots.filter(\.unread).count
        let memory = snapshots.reduce(0) { $0 + $1.memoryMB }
        let cpu = snapshots.reduce(0) { $0 + ($1.cpuPercent.isFinite ? max(0, $1.cpuPercent) : 0) }
        let backgroundBusy = snapshots.filter { $0.workState == .running && isBackground($0.lifecycle) }.count
        let justFinished = snapshots.filter { $0.workState == .finished }.count
        let working = snapshots.filter { $0.workState == .running }.count
        let awaiting = snapshots.filter { $0.workState == .awaitingReview }.count
        let calm = snapshots.filter { $0.workState == .idle }.count
        return FleetSummary(
            total: snapshots.count,
            running: running,
            busy: busy,
            unread: unread,
            totalMemoryMB: memory,
            backgroundBusy: backgroundBusy,
            justFinished: justFinished,
            working: working,
            awaitingReview: awaiting,
            idle: calm,
            totalCPUPercent: cpu
        )
    }

    public static func isBackground(_ lifecycle: AppLifecycle) -> Bool {
        lifecycle == .background || lifecycle == .noWindow
    }

    public static func isBackgroundTask(_ snapshot: AppRuntimeSnapshot) -> Bool {
        isBackground(snapshot.lifecycle) && snapshot.activity == .active
    }
}

public struct TransitionAlert: Equatable, Sendable {
    public var appID: UUID
    public var title: String
    public var body: String
    public var workState: AgentWorkState

    public init(appID: UUID, title: String, body: String, workState: AgentWorkState) {
        self.appID = appID
        self.title = title
        self.body = body
        self.workState = workState
    }
}

public enum TransitionNotifier {
    /// Emits an alert only when an app freshly enters `.awaitingReview` or `.finished` from another state.
    public static func evaluate(
        previous: AppRuntimeSnapshot?,
        current: AppRuntimeSnapshot,
        appName: String
    ) -> TransitionAlert? {
        guard let previous else { return nil }
        guard previous.workState != current.workState else { return nil }
        switch current.workState {
        case .awaitingReview:
            let detail = current.stateReason.isEmpty ? "需要你的确认或回复" : current.stateReason
            return TransitionAlert(
                appID: current.id,
                title: "\(appName) 等待审核",
                body: detail,
                workState: .awaitingReview
            )
        case .finished:
            let detail: String
            if let duration = current.finishedTaskDuration, duration >= 1 {
                detail = "后台任务已完成（耗时 \(Int(duration.rounded()))s），点击切换查看"
            } else if !current.stateReason.isEmpty {
                detail = current.stateReason
            } else {
                detail = "后台任务已完成，点击切换查看"
            }
            return TransitionAlert(
                appID: current.id,
                title: "\(appName) 任务已完成",
                body: detail,
                workState: .finished
            )
        default:
            return nil
        }
    }
}

public enum StatusEngine {
    public static let minimumBusyPolls = 2
    /// Only while the process itself has not appeared. A running app is never "启动中".
    public static let launchTimeout: TimeInterval = 10

    public static func normalizedBadge(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty, trimmed != "0" else {
            return nil
        }
        return trimmed
    }

    public static func lifecycle(
        for observation: ProcessObservation,
        launchPendingSince: Date?,
        now: Date
    ) -> AppLifecycle {
        let launchIsFresh = launchPendingSince.map { now.timeIntervalSince($0) <= launchTimeout } ?? false
        guard observation.isRunning else {
            return launchIsFresh ? .launching : .notRunning
        }
        if observation.isHidden || !observation.isFrontmost {
            return .background
        }
        if !observation.hasStandardWindow {
            return .noWindow
        }
        return .ready
    }

    public static func noteLaunchRequested(_ state: ActivityTrackerState, now: Date) -> ActivityTrackerState {
        var copy = state
        if copy.launchPendingSince == nil {
            copy.launchPendingSince = now
        }
        return copy
    }

    public static func acknowledgeFocus(
        _ state: ActivityTrackerState,
        now: Date,
        statusToken: String? = nil,
        currentBadge: String? = nil
    ) -> ActivityTrackerState {
        var copy = state
        copy.unread = false
        copy.manualReview = false
        if copy.activity == .recentActivity {
            copy.activity = .idle
        }
        copy.finishedTaskDuration = nil
        copy.lastFocusedAt = now
        if let statusToken {
            copy.acknowledgedStatusToken = statusToken
        }
        if let normalized = normalizedBadge(currentBadge) {
            copy.acknowledgedBadge = normalized
        } else if let prev = copy.previousBadge {
            copy.acknowledgedBadge = prev
        }
        return copy
    }

    public static func markAwaitingReview(_ state: ActivityTrackerState) -> ActivityTrackerState {
        var copy = state
        copy.manualReview = true
        copy.pinnedIdle = false
        return copy
    }

    public static func markIdle(
        _ state: ActivityTrackerState,
        now: Date,
        statusToken: String?,
        currentBadge: String? = nil
    ) -> ActivityTrackerState {
        var copy = acknowledgeFocus(state, now: now, statusToken: statusToken, currentBadge: currentBadge)
        copy.manualReview = false
        copy.pinnedIdle = true
        copy.activity = .idle
        copy.finishedTaskDuration = nil
        copy.unread = false
        copy.elevatedPolls = 0
        copy.candidateBusySince = nil
        return copy
    }

    public static func makeSnapshot(
        app: ManagedApp,
        observation: ProcessObservation,
        state: ActivityTrackerState,
        isSelected: Bool,
        now: Date
    ) -> (state: ActivityTrackerState, snapshot: AppRuntimeSnapshot) {
        guard BuiltinCatalog.tracksWorkStatus(app) else {
            return presenceSnapshot(app: app, observation: observation, state: state, now: now)
        }
        var reduced = reduce(state: state, observation: observation, isSelected: isSelected, now: now)
        let life = lifecycle(for: observation, launchPendingSince: reduced.launchPendingSince, now: now)
        let presentation = present(
            observation: observation,
            state: &reduced,
            lifecycle: life,
            now: now
        )
        let snapshot = AppRuntimeSnapshot(
            id: app.id,
            bundleIdentifier: app.bundleIdentifier,
            lifecycle: life,
            activity: reduced.activity,
            unread: reduced.unread,
            windowTitle: observation.windowTitle,
            cpuPercent: observation.isRunning ? observation.cpuPercent : 0,
            memoryMB: observation.isRunning ? observation.memoryMB : 0,
            uptimeSeconds: observation.isRunning ? observation.uptimeSeconds : nil,
            dockBadge: normalizedBadge(observation.dockBadge),
            lastFocusedAt: reduced.lastFocusedAt,
            lastSignalAt: reduced.lastSignalAt,
            pid: observation.pid,
            bundleExists: observation.bundleExists,
            childCount: observation.isRunning ? observation.childCount : 0,
            activeWorkerCount: observation.isRunning ? observation.activeWorkerCount : 0,
            hasBusyIndicator: observation.isRunning && observation.hasBusyIndicator,
            taskStartedAt: reduced.activity == .active ? reduced.taskStartedAt : nil,
            finishedTaskDuration: reduced.activity == .recentActivity ? reduced.finishedTaskDuration : nil,
            workState: presentation.state,
            stateReason: presentation.reason,
            tracksWorkStatus: true
        )
        return (reduced, snapshot)
    }

    /// Lifecycle only. Session files, badges, and review hints are not consulted.
    static func presenceSnapshot(
        app: ManagedApp,
        observation: ProcessObservation,
        state: ActivityTrackerState,
        now: Date
    ) -> (state: ActivityTrackerState, snapshot: AppRuntimeSnapshot) {
        var reduced = state
        let launchIsFresh = reduced.launchPendingSince.map { now.timeIntervalSince($0) <= launchTimeout } ?? false
        if observation.isRunning || !launchIsFresh {
            reduced.launchPendingSince = nil
        }
        let life = lifecycle(for: observation, launchPendingSince: state.launchPendingSince, now: now)
        reduced.activity = .idle
        reduced.unread = false
        reduced.manualReview = false
        reduced.pinnedIdle = false
        reduced.elevatedPolls = 0
        reduced.candidateBusySince = nil
        reduced.taskStartedAt = nil
        reduced.finishedTaskDuration = nil
        reduced.burstStartedAt = nil
        reduced.acknowledgedStatusToken = nil
        reduced.previousBadge = nil
        reduced.acknowledgedBadge = nil
        let workState: AgentWorkState
        switch life {
        case .notRunning:
            workState = .notRunning
        case .launching:
            workState = .launching
        case .ready, .background, .noWindow:
            workState = .idle
        }
        let snapshot = AppRuntimeSnapshot(
            id: app.id,
            bundleIdentifier: app.bundleIdentifier,
            lifecycle: life,
            activity: .idle,
            unread: false,
            windowTitle: nil,
            cpuPercent: 0,
            memoryMB: 0,
            uptimeSeconds: nil,
            dockBadge: nil,
            lastFocusedAt: nil,
            lastSignalAt: nil,
            pid: observation.isRunning ? observation.pid : nil,
            bundleExists: observation.bundleExists,
            workState: workState,
            stateReason: "",
            tracksWorkStatus: false
        )
        return (reduced, snapshot)
    }

    public static func reduce(
        state: ActivityTrackerState,
        observation: ProcessObservation,
        isSelected: Bool,
        now: Date
    ) -> ActivityTrackerState {
        var next = state
        let launchIsFresh = next.launchPendingSince.map { now.timeIntervalSince($0) <= launchTimeout } ?? false
        if observation.isRunning || !launchIsFresh {
            next.launchPendingSince = nil
        }

        let life = lifecycle(for: observation, launchPendingSince: next.launchPendingSince, now: now)
        if life == .ready {
            next.lastFocusedAt = now
        }

        guard observation.isRunning else {
            next.activity = .idle
            next.burstStartedAt = nil
            next.elevatedPolls = 0
            next.candidateBusySince = nil
            next.taskStartedAt = nil
            next.finishedTaskDuration = nil
            next.previousTitle = nil
            next.previousBadge = nil
            next.acknowledgedBadge = nil
            next.hasBadgeBaseline = false
            if isSelected {
                next.unread = false
            }
            return next
        }

        let badge = normalizedBadge(observation.dockBadge)
        if badge == nil {
            next.acknowledgedBadge = nil
        } else if life == .ready {
            next.acknowledgedBadge = badge
        } else if let ack = next.acknowledgedBadge, ack != badge {
            next.acknowledgedBadge = nil
        }

        if looksBusy(observation) {
            if next.candidateBusySince == nil {
                next.candidateBusySince = now
            }
            if observation.sessionActivity == .running {
                next.elevatedPolls = max(next.elevatedPolls, minimumBusyPolls - 1)
            }
            next.elevatedPolls += 1
            let confirmed = next.elevatedPolls >= minimumBusyPolls
            if next.activity == .active || confirmed {
                if confirmed {
                    next.pinnedIdle = false
                }
                if next.taskStartedAt == nil {
                    next.taskStartedAt = next.candidateBusySince ?? now
                }
                next.burstStartedAt = next.taskStartedAt
                next.activity = .active
                next.finishedTaskDuration = nil
                next.lastSignalAt = now
            }
        } else if looksIdle(observation) {
            let wasActive = next.activity == .active
            let started = next.taskStartedAt ?? next.candidateBusySince
            next.elevatedPolls = 0
            next.candidateBusySince = nil
            next.burstStartedAt = nil
            next.taskStartedAt = nil
            if wasActive, let started, life != .ready {
                next.activity = .recentActivity
                next.unread = true
                next.finishedTaskDuration = max(0, now.timeIntervalSince(started))
                next.lastSignalAt = now
            } else if wasActive {
                next.activity = .idle
                next.finishedTaskDuration = nil
                if life == .ready {
                    next.unread = false
                }
            }
        } else if next.activity == .active {
            next.lastSignalAt = now
        }

        if let title = observation.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            next.previousTitle = title
        }
        next.hasBadgeBaseline = true
        next.previousBadge = badge

        if life == .ready || (isSelected && life == .launching) {
            next.unread = false
            if next.activity == .recentActivity {
                next.activity = .idle
                next.finishedTaskDuration = nil
            }
        }

        return next
    }

    static func present(
        observation: ProcessObservation,
        state: inout ActivityTrackerState,
        lifecycle: AppLifecycle,
        now: Date
    ) -> (state: AgentWorkState, reason: String) {
        let drop = observation.statusDrop
        let dropIsNew = drop.map { $0.token != state.acknowledgedStatusToken } ?? false
        if dropIsNew {
            state.pinnedIdle = false
        }
        if let drop, observation.isRunning, dropIsNew {
            switch drop.state {
            case .running:
                if state.taskStartedAt == nil { state.taskStartedAt = now }
                state.activity = .active
                state.finishedTaskDuration = nil
            case .awaitingReview:
                break
            case .finished:
                state.activity = .recentActivity
                if state.finishedTaskDuration == nil { state.finishedTaskDuration = 0 }
            case .idle:
                state.activity = .idle
                state.finishedTaskDuration = nil
            case .notRunning, .launching:
                break
            }
        }
        if state.pinnedIdle && state.activity == .recentActivity {
            state.activity = .idle
            state.finishedTaskDuration = nil
        }
        var review = AgentWorkStateResolver.wantsReview(
            observation: observation,
            manualReview: state.manualReview,
            suppressed: state.pinnedIdle,
            acknowledgedBadge: state.acknowledgedBadge
        )
        if let drop, observation.isRunning, dropIsNew, drop.state == .awaitingReview {
            review = (true, drop.detail ?? "本地状态文件：等待审核")
        } else if let drop, observation.isRunning, dropIsNew, drop.state != .awaitingReview {
            review = (false, drop.detail ?? "")
        } else if let detail = drop?.detail, dropIsNew, review.reason.isEmpty {
            review.reason = detail
        }
        if observation.sessionActivity == .awaitingReview, !state.pinnedIdle {
            review = (true, observation.sessionDetail ?? "本地会话等待审核")
        }
        if observation.sessionActivity == .finished,
           !state.pinnedIdle,
           lifecycle != .ready,
           lifecycle != .notRunning,
           lifecycle != .launching,
           state.activity != .active {
            state.activity = .recentActivity
            if state.finishedTaskDuration == nil { state.finishedTaskDuration = 0 }
            if review.reason.isEmpty, let detail = observation.sessionDetail {
                review.reason = detail
            }
        }
        let resolved = AgentWorkStateResolver.resolve(
            lifecycle: lifecycle,
            activity: state.activity,
            review: review.review && lifecycle != .notRunning && lifecycle != .launching
        )
        let reason: String
        switch resolved {
        case .running:
            reason = review.reason.isEmpty
                ? (observation.sessionDetail ?? (observation.hasBusyIndicator ? "检测到停止按钮或进度指示" : "本地会话正在执行任务"))
                : review.reason
        case .awaitingReview:
            reason = review.reason.isEmpty ? "检测到 Dock 角标或审核弹窗" : review.reason
        case .finished:
            reason = review.reason.isEmpty ? "后台任务已完成，点击查看验收" : review.reason
        case .idle:
            reason = lifecycle == .notRunning || lifecycle == .launching
                ? ""
                : (review.reason.isEmpty ? "已查看，等待下一轮任务" : review.reason)
        case .notRunning, .launching:
            reason = ""
        }
        return (resolved, reason)
    }

    static func looksBusy(_ observation: ProcessObservation) -> Bool {
        observation.sessionActivity == .running || observation.hasBusyIndicator || ReviewHints.indicatesRunning(observation.windowTitle)
    }

    static func looksIdle(_ observation: ProcessObservation) -> Bool {
        observation.sessionActivity != .running && !observation.hasBusyIndicator && !ReviewHints.indicatesRunning(observation.windowTitle)
    }
}
