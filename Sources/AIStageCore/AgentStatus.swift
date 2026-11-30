import Foundation

public enum AgentWorkState: String, Equatable, Sendable {
    case notRunning
    case launching
    case running
    case awaitingReview
    case finished
    case idle

    public var localizedTitle: String {
        switch self {
        case .notRunning: return "未启动"
        case .launching: return "启动中"
        case .running: return "运行中"
        case .awaitingReview: return "等待审核"
        case .finished: return "任务结束"
        case .idle: return "空闲"
        }
    }
}

public struct AgentStatusDrop: Equatable, Sendable {
    public var state: AgentWorkState
    public var detail: String?
    public var token: String

    public init(state: AgentWorkState, detail: String?, token: String) {
        self.state = state
        self.detail = detail
        self.token = token
    }
}

public enum AgentStatusFile {
    public static let freshness: TimeInterval = 120

    public static func parse(data: Data, now: Date, fileModifiedAt: Date?) -> AgentStatusDrop? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let raw = object["state"] as? String, let state = parseState(raw) else { return nil }
        let updatedAt = isoDate(object["updatedAt"]) ?? fileModifiedAt
        guard let updatedAt else { return nil }
        guard now.timeIntervalSince(updatedAt) <= freshness, now.timeIntervalSince(updatedAt) >= -5 else { return nil }
        let detail = (object["detail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = object["updatedAt"] as? String ?? String(updatedAt.timeIntervalSince1970)
        return AgentStatusDrop(state: state, detail: detail?.isEmpty == true ? nil : detail, token: token)
    }

    private static func parseState(_ raw: String) -> AgentWorkState? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running": return .running
        case "awaiting_review", "awaitingreview": return .awaitingReview
        case "finished": return .finished
        case "idle": return .idle
        default: return nil
        }
    }

    private static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

public enum ReviewHints {
    public static func indicatesReview(_ title: String?) -> Bool {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return false }
        let lowered = title.lowercased()
        let chinese = ["审核", "确认", "批准", "审批", "等待回复"]
        if chinese.contains(where: { title.contains($0) }) { return true }
        let phrases = ["action required", "needs input", "awaiting review", "waiting for approval"]
        if phrases.contains(where: { lowered.contains($0) }) { return true }
        let words = Set(lowered.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let keywords: Set<String> = ["approve", "approval", "review", "permission", "question"]
        return !words.isDisjoint(with: keywords)
    }

    public static func indicatesRunning(_ title: String?) -> Bool {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !title.isEmpty else {
            return false
        }
        let phrases = ["thinking", "generating", "streaming", "思考中", "生成中", "正在思考"]
        return phrases.contains { title.contains($0) }
    }
}

public enum AgentWorkStateResolver {
    public static func resolve(
        lifecycle: AppLifecycle,
        activity: ActivitySignal,
        review: Bool
    ) -> AgentWorkState {
        switch lifecycle {
        case .notRunning:
            return .notRunning
        case .launching:
            return .launching
        case .ready, .background, .noWindow:
            if review { return .awaitingReview }
            if activity == .active { return .running }
            if activity == .recentActivity { return .finished }
            return .idle
        }
    }

    public static func wantsReview(
        observation: ProcessObservation,
        manualReview: Bool,
        suppressed: Bool,
        acknowledgedBadge: String? = nil
    ) -> (review: Bool, reason: String) {
        if manualReview && !suppressed {
            return (true, "已手动标记为等待审核")
        }
        if suppressed { return (false, "") }
        if observation.hasReviewPrompt {
            return (true, "检测到审核弹窗")
        }
        if ReviewHints.indicatesReview(observation.windowTitle) {
            return (true, "窗口标题提示需要审核")
        }
        if !observation.isFrontmost,
           let badge = StatusEngine.normalizedBadge(observation.dockBadge),
           badge != acknowledgedBadge {
            return (true, "检测到 Dock 角标或审核弹窗")
        }
        return (false, "")
    }
}
