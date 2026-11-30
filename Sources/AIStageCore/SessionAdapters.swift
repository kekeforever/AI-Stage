import Foundation

public enum SessionActivity: String, Equatable, Sendable {
    case quiet
    case running
    case awaitingReview
    case finished
}

public struct SessionReading: Equatable, Sendable {
    public var activity: SessionActivity
    public var detail: String?

    public init(activity: SessionActivity, detail: String? = nil) {
        self.activity = activity
        self.detail = detail
    }

    public static let quiet = SessionReading(activity: .quiet)
}

public enum SessionSignals {
    public static func strongest(_ readings: [SessionReading]) -> SessionReading {
        let rank: [SessionActivity: Int] = [.awaitingReview: 3, .running: 2, .finished: 1, .quiet: 0]
        return readings.max { (rank[$0.activity] ?? 0) < (rank[$1.activity] ?? 0) } ?? .quiet
    }
}

public enum CodexRolloutParser {
    public static let recentWindow: TimeInterval = 180

    public static let recentRolloutSQL = """
    SELECT rollout_path FROM threads WHERE rollout_path IS NOT NULL AND rollout_path != '' ORDER BY updated_at DESC LIMIT 3;
    """

    public static func payloadTypes(in text: String) -> [String] {
        var types: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("{"), line.hasSuffix("}"),
                  let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = object["payload"] as? [String: Any],
                  let kind = payload["type"] as? String
            else { continue }
            let record = object["type"] as? String
            if record == "event_msg" {
                types.append(kind)
            } else if record == "response_item", isResponseRunning(kind) {
                types.append(kind)
            }
        }
        return types
    }

    public static func interpret(
        payloadTypes: [String],
        modifiedAt: Date,
        now: Date,
        lastFocusedAt: Date?,
        hasUnreadTurn: Bool = false,
        appStartedAt: Date? = nil
    ) -> SessionReading {
        guard let latest = payloadTypes.last(where: isRelevant) else { return .quiet }
        if isApproval(latest) {
            return SessionReading(activity: .awaitingReview, detail: "Codex 会话正在等待批准")
        }
        if latest == "task_complete" || latest == "turn_aborted" {
            if completionIsUnseen(
                modifiedAt: modifiedAt,
                now: now,
                lastFocusedAt: lastFocusedAt,
                appStartedAt: appStartedAt,
                hasUnreadTurn: hasUnreadTurn
            ) {
                return SessionReading(activity: .finished, detail: "Codex 任务已完成，点击查看")
            }
            return .quiet
        }
        if isRunningEvent(latest), now.timeIntervalSince(modifiedAt) <= recentWindow {
            return SessionReading(activity: .running, detail: "Codex 会话正在执行")
        }
        return .quiet
    }

    /// A completion from before AI Stage launched is not an unseen result.
    /// Unread receipts only count when this rollout itself is newer than the baseline.
    public static func completionIsUnseen(
        modifiedAt: Date,
        now: Date,
        lastFocusedAt: Date?,
        appStartedAt: Date?,
        hasUnreadTurn: Bool
    ) -> Bool {
        let baseline = lastFocusedAt ?? appStartedAt
        let newerThanBaseline = baseline.map { modifiedAt > $0 } ?? false
        let viewedAfterWrite = lastFocusedAt.map { modifiedAt <= $0 } ?? false
        let recentUnread = hasUnreadTurn
            && !viewedAfterWrite
            && newerThanBaseline
            && now.timeIntervalSince(modifiedAt) <= 86_400
        return newerThanBaseline || recentUnread
    }

    public static func hasUnreadTurn(sqliteOutput: String) -> Bool {
        sqliteOutput.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == "1" }
    }

    private static func isApproval(_ kind: String) -> Bool {
        kind == "exec_approval_request"
            || kind == "apply_patch_approval_request"
            || kind == "request_user_input"
            || kind.contains("approval_request")
    }

    private static func isResponseRunning(_ kind: String) -> Bool {
        kind == "reasoning" || kind == "custom_tool_call" || kind == "function_call"
    }

    private static func isRunningEvent(_ kind: String) -> Bool {
        ["task_started", "item_started", "item_completed", "agent_message_delta", "reasoning", "token_count", "custom_tool_call", "function_call"].contains(kind)
    }

    private static func isRelevant(_ kind: String) -> Bool {
        isApproval(kind) || isRunningEvent(kind) || kind == "task_complete" || kind == "turn_aborted"
    }
}

public struct MiniMaxTaskSnapshot: Equatable, Sendable {
    public var outputModifiedAt: Date?
    public var summaryModifiedAt: Date?

    public init(outputModifiedAt: Date?, summaryModifiedAt: Date?) {
        self.outputModifiedAt = outputModifiedAt
        self.summaryModifiedAt = summaryModifiedAt
    }
}

public struct MiniMaxRuntimeCounts: Equatable, Sendable {
    public var pendingQuestionnaires: Int
    public var activeLocks: Int
    public var startedSessions: Int
    public var runningBackgroundTasks: Int
    public var latestUpdatedAt: Date?
    public var earliestLockExpiry: Date?

    public init(
        pendingQuestionnaires: Int,
        activeLocks: Int,
        startedSessions: Int,
        runningBackgroundTasks: Int,
        latestUpdatedAt: Date?,
        earliestLockExpiry: Date? = nil
    ) {
        self.pendingQuestionnaires = pendingQuestionnaires
        self.activeLocks = activeLocks
        self.startedSessions = startedSessions
        self.runningBackgroundTasks = runningBackgroundTasks
        self.latestUpdatedAt = latestUpdatedAt
        self.earliestLockExpiry = earliestLockExpiry
    }
}

public enum MiniMaxTaskParser {
    /// One read-only query. Expired questionnaires are excluded on purpose.
    public static let visibleSessionFilter = "archived = 0 AND visibility <> 'hidden' AND session_kind NOT IN ('peek', 'cron')"

    public static let countSQL = """
    SELECT
      (SELECT COUNT(*) FROM questionnaire_requests WHERE status IN ('pending', 'open', 'waiting') AND answered_at IS NULL AND dismissed_at IS NULL),
      (SELECT COUNT(*) FROM local_runtime_session_locks WHERE expires_at_ms > CAST(strftime('%s','now') AS INTEGER) * 1000),
      (SELECT COUNT(*) FROM local_runtime_sessions WHERE \(visibleSessionFilter) AND status IN ('started', 'running', 'busy', 'streaming', 'in_progress')),
      (SELECT COUNT(*) FROM local_runtime_background_tasks WHERE ended_at_ms IS NULL AND is_deleted = 0 AND status IN ('running', 'started', 'pending', 'queued')),
      (SELECT MAX(updated_at_ms) FROM local_runtime_sessions WHERE \(visibleSessionFilter)),
      (SELECT MIN(expires_at_ms) FROM local_runtime_session_locks WHERE expires_at_ms > CAST(strftime('%s','now') AS INTEGER) * 1000);
    """

    public static func parseCounts(_ output: String) -> MiniMaxRuntimeCounts? {
        guard let line = output.split(whereSeparator: \.isNewline).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 4,
              let pending = Int(parts[0]),
              let locks = Int(parts[1]),
              let sessions = Int(parts[2]),
              let tasks = Int(parts[3])
        else { return nil }
        let latest = millisecondsDate(parts, index: 4)
        let expiry = millisecondsDate(parts, index: 5)
        return MiniMaxRuntimeCounts(
            pendingQuestionnaires: pending,
            activeLocks: locks,
            startedSessions: sessions,
            runningBackgroundTasks: tasks,
            latestUpdatedAt: latest,
            earliestLockExpiry: expiry
        )
    }

    /// Lock rows expire by wall clock even when SQLite is not written again.
    public static func runtimeCacheIsStale(_ cached: MiniMaxRuntimeCounts, cachedAt: Date, now: Date) -> Bool {
        if let expiry = cached.earliestLockExpiry, now >= expiry {
            return true
        }
        if cached.activeLocks > 0, now.timeIntervalSince(cachedAt) > 5 {
            return true
        }
        return false
    }

    private static func millisecondsDate(_ parts: [String], index: Int) -> Date? {
        guard parts.count > index, let milliseconds = Int64(parts[index]), milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    /// `runtime == nil` means the database could not be read, so `bg_*` files are the fallback.
    public static func interpret(
        runtime: MiniMaxRuntimeCounts?,
        tasks: [MiniMaxTaskSnapshot],
        wasRunning: Bool,
        background: Bool,
        lastFocusedAt: Date?,
        now: Date,
        appStartedAt: Date? = nil
    ) -> SessionReading {
        if let runtime {
            if runtime.pendingQuestionnaires > 0 {
                return SessionReading(activity: .awaitingReview, detail: "MiniMax 正在等待你回复/确认")
            }
            if runtime.activeLocks > 0 || runtime.startedSessions > 0 || runtime.runningBackgroundTasks > 0 {
                return SessionReading(activity: .running, detail: "MiniMax 会话任务正在执行")
            }
            if background && unreadCompletion(runtime: runtime, tasks: tasks, wasRunning: wasRunning, lastFocusedAt: lastFocusedAt, now: now, appStartedAt: appStartedAt) {
                return SessionReading(activity: .finished, detail: "MiniMax 后台任务已完成，点击查看")
            }
            return .quiet
        }
        return interpretFiles(tasks: tasks, wasRunning: wasRunning, background: background, lastFocusedAt: lastFocusedAt, now: now, appStartedAt: appStartedAt)
    }

    private static func interpretFiles(
        tasks: [MiniMaxTaskSnapshot],
        wasRunning: Bool,
        background: Bool,
        lastFocusedAt: Date?,
        now: Date,
        appStartedAt: Date?
    ) -> SessionReading {
        let writing = tasks.contains { task in
            guard let output = task.outputModifiedAt else { return false }
            if now.timeIntervalSince(output) <= 10 { return true }
            return task.summaryModifiedAt == nil && now.timeIntervalSince(output) <= 120
        }
        if writing {
            return SessionReading(activity: .running, detail: "MiniMax 后台任务正在写入")
        }
        if background && unreadCompletion(runtime: nil, tasks: tasks, wasRunning: wasRunning, lastFocusedAt: lastFocusedAt, now: now, appStartedAt: appStartedAt) {
            return SessionReading(activity: .finished, detail: "MiniMax 后台任务已完成，点击查看")
        }
        return .quiet
    }

    private static func unreadCompletion(
        runtime: MiniMaxRuntimeCounts?,
        tasks: [MiniMaxTaskSnapshot],
        wasRunning: Bool,
        lastFocusedAt: Date?,
        now: Date,
        appStartedAt: Date?
    ) -> Bool {
        if wasRunning { return true }
        let earliest = now.addingTimeInterval(-86_400)
        let focus = lastFocusedAt ?? appStartedAt ?? now
        if let latest = runtime?.latestUpdatedAt, latest > focus, latest >= earliest {
            return true
        }
        return tasks.contains { task in
            guard let summary = task.summaryModifiedAt, summary > focus, summary >= earliest else { return false }
            return true
        }
    }
}

public struct FileStamp: Equatable, Sendable {
    public var modifiedAt: Date
    public var size: Int

    public init(modifiedAt: Date, size: Int) {
        self.modifiedAt = modifiedAt
        self.size = size
    }
}

public enum DeepSeekSessionParser {
    /// Model steps often pause longer than a file flush. A 10s gap was ending live turns.
    public static let activeWindow: TimeInterval = 45

    public static func interpret(
        newest: FileStamp?,
        previous: FileStamp?,
        wasRunning: Bool,
        background: Bool,
        now: Date
    ) -> SessionReading {
        guard let newest else { return .quiet }
        let age = now.timeIntervalSince(newest.modifiedAt)
        let grew = previous.map { newest.size != $0.size || newest.modifiedAt > $0.modifiedAt } ?? false
        if age <= activeWindow || (grew && age <= activeWindow) {
            return SessionReading(activity: .running, detail: "DeepSeek 会话文件正在增长")
        }
        if wasRunning && background {
            return SessionReading(activity: .finished, detail: "DeepSeek 会话已停止增长")
        }
        return .quiet
    }
}

public enum ClaudeLogParser {
    public static let activeWindow: TimeInterval = 25

    /// Inspects recent MCP / agent tool log timestamps from Claude Desktop (`~/Library/Logs/Claude/mcp*.log`).
    public static func interpret(
        newestMCPWrite: FileStamp?,
        previousMCPWrite: FileStamp?,
        wasRunning: Bool,
        background: Bool,
        now: Date
    ) -> SessionReading {
        guard let newestMCPWrite else { return .quiet }
        let age = now.timeIntervalSince(newestMCPWrite.modifiedAt)
        let advanced = previousMCPWrite.map {
            newestMCPWrite.size != $0.size || newestMCPWrite.modifiedAt > $0.modifiedAt
        } ?? false
        if advanced && age <= activeWindow {
            return SessionReading(activity: .running, detail: "Claude MCP 工具正在交互")
        }
        if wasRunning && age <= activeWindow {
            return SessionReading(activity: .running, detail: "Claude MCP 工具正在交互")
        }
        if wasRunning && background {
            return SessionReading(activity: .finished, detail: "Claude 工具调用已完成")
        }
        return .quiet
    }
}

public struct GeminiConversationStamp: Equatable, Sendable {
    public var databaseModifiedAt: Date
    public var lastUserViewSeconds: Int?

    public init(databaseModifiedAt: Date, lastUserViewSeconds: Int?) {
        self.databaseModifiedAt = databaseModifiedAt
        self.lastUserViewSeconds = lastUserViewSeconds
    }
}

public enum GeminiConversationParser {
    /// Thinking pauses write the WAL, not the main database, and can last well past 10 seconds.
    public static let activeWindow: TimeInterval = 45

    public static func lastUserViewSeconds(in annotation: String) -> Int? {
        guard let range = annotation.range(of: "last_user_view_time") else { return nil }
        let tail = annotation[range.lowerBound...]
        guard let seconds = tail.range(of: "seconds:") else { return nil }
        let digits = tail[seconds.upperBound...].prefix { $0.isNumber || $0 == " " || $0 == "\t" }
        return Int(digits.filter(\.isNumber))
    }

    public static func interpret(
        conversations: [GeminiConversationStamp],
        lastFocusedAt: Date?,
        now: Date
    ) -> SessionReading {
        if conversations.contains(where: { now.timeIntervalSince($0.databaseModifiedAt) <= activeWindow }) {
            return SessionReading(activity: .running, detail: "Gemini 对话数据库正在更新")
        }
        let unread = conversations.contains { item in
            guard now.timeIntervalSince(item.databaseModifiedAt) > activeWindow else { return false }
            guard now.timeIntervalSince(item.databaseModifiedAt) <= 86_400 else { return false }
            if let lastFocusedAt, item.databaseModifiedAt <= lastFocusedAt { return false }
            guard let viewed = item.lastUserViewSeconds else { return false }
            return item.databaseModifiedAt.timeIntervalSince1970 - Double(viewed) > 3
        }
        if unread {
            return SessionReading(activity: .finished, detail: "Gemini 对话新于上次查看")
        }
        return .quiet
    }
}


public struct GrokAgentSnapshot: Equatable, Sendable {
    public var lastActivityAt: Date?
    public var lastViewedAt: Date?
    public var awaitingUserResponse: Bool
    public var hasUnread: Bool
    public var isStreaming: Bool

    public init(
        lastActivityAt: Date? = nil,
        lastViewedAt: Date? = nil,
        awaitingUserResponse: Bool = false,
        hasUnread: Bool = false,
        isStreaming: Bool = false
    ) {
        self.lastActivityAt = lastActivityAt
        self.lastViewedAt = lastViewedAt
        self.awaitingUserResponse = awaitingUserResponse
        self.hasUnread = hasUnread
        self.isStreaming = isStreaming
    }
}

public enum GrokPersistenceKind: Equatable, Sendable {
    case roster([GrokAgentSnapshot])
    case transcript(streaming: Bool)
    case sendJournal(inFlight: Bool)
    case ignored
}

/// Read-only parser for Grok Bot's local `sand-client-persistence` blobs.
/// Only inspects structured status fields — never chat text or message bodies.
public enum GrokBotSessionParser {
    public static let activeWindow: TimeInterval = 90
    public static let finishedWindow: TimeInterval = 86_400
    public static let maxBlobBytes = 4_000_000

    public static func classify(data: Data) -> GrokPersistenceKind {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["value"] as? [String: Any]
        else { return .ignored }
        if let rows = value["rows"] as? [[String: Any]] {
            return .roster(rows.map(parseAgent))
        }
        if let entries = value["entries"] as? [[String: Any]] {
            let streaming = entries.contains { ($0["isStreaming"] as? Bool) == true }
            return .transcript(streaming: streaming)
        }
        if let records = value["records"] as? [[String: Any]] {
            return .sendJournal(inFlight: records.contains(where: isInFlightSend))
        }
        return .ignored
    }

    public static func interpret(
        agents: [GrokAgentSnapshot],
        transcriptStreaming: Bool,
        sendInFlight: Bool,
        newestWrite: FileStamp?,
        previousWrite: FileStamp?,
        wasRunning: Bool,
        background: Bool,
        lastFocusedAt: Date?,
        now: Date
    ) -> SessionReading {
        if agents.contains(where: \.awaitingUserResponse) {
            return SessionReading(activity: .awaitingReview, detail: "Grok Bot 正在等待你回复")
        }
        if transcriptStreaming || sendInFlight || agents.contains(where: \.isStreaming) {
            return SessionReading(activity: .running, detail: "Grok Bot 会话正在执行")
        }
        if let newestWrite {
            let age = now.timeIntervalSince(newestWrite.modifiedAt)
            let grew = previousWrite.map {
                newestWrite.size != $0.size || newestWrite.modifiedAt > $0.modifiedAt
            } ?? false
            if age <= activeWindow || (grew && age <= activeWindow) {
                return SessionReading(activity: .running, detail: "Grok Bot 会话文件正在更新")
            }
        }
        if background && unreadCompletion(
            agents: agents,
            wasRunning: wasRunning,
            lastFocusedAt: lastFocusedAt,
            now: now
        ) {
            return SessionReading(activity: .finished, detail: "Grok Bot 后台任务已完成，点击查看")
        }
        return .quiet
    }

    private static func unreadCompletion(
        agents: [GrokAgentSnapshot],
        wasRunning: Bool,
        lastFocusedAt: Date?,
        now: Date
    ) -> Bool {
        if wasRunning { return true }
        let earliest = now.addingTimeInterval(-finishedWindow)
        return agents.contains { agent in
            let activity = agent.lastActivityAt
            if let activity, activity < earliest { return false }
            if let activity, let lastFocusedAt, activity <= lastFocusedAt { return false }
            if agent.hasUnread { return true }
            if let activity, let viewed = agent.lastViewedAt, activity > viewed.addingTimeInterval(1) {
                return true
            }
            return false
        }
    }

    public static func parseAgent(_ row: [String: Any]) -> GrokAgentSnapshot {
        let unreadCount = intValue(row["unreadCount"]) ?? 0
        let unreadThreads = intValue(row["unreadThreadCount"]) ?? 0
        let hasUnread = boolValue(row["hasUnread"]) || unreadCount > 0 || unreadThreads > 0
        return GrokAgentSnapshot(
            lastActivityAt: millisecondDate(row["lastActivityAt"]) ?? millisecondDate(row["updatedAt"]),
            lastViewedAt: millisecondDate(row["lastViewedAt"]),
            awaitingUserResponse: boolValue(row["awaitingUserResponse"]),
            hasUnread: hasUnread,
            isStreaming: boolValue(row["isStreaming"])
        )
    }

    private static func isInFlightSend(_ record: [String: Any]) -> Bool {
        if record["failedAtMs"] != nil { return false }
        let phase = ((record["phase"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let settled: Set<String> = [
            "prepared", "failed", "acked", "acknowledged", "completed", "complete",
            "cancelled", "canceled", "dropped", "expired"
        ]
        if phase.isEmpty || settled.contains(phase) { return false }
        return true
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        if let value = raw as? Bool { return value }
        if let value = raw as? NSNumber { return value.boolValue }
        if let value = raw as? String {
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            default: return false
            }
        }
        return false
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    public static func millisecondDate(_ raw: Any?) -> Date? {
        let milliseconds: Double
        if let value = raw as? Double {
            milliseconds = value
        } else if let value = raw as? Int {
            milliseconds = Double(value)
        } else if let value = raw as? Int64 {
            milliseconds = Double(value)
        } else if let value = raw as? NSNumber {
            milliseconds = value.doubleValue
        } else if let value = raw as? String, let parsed = Double(value) {
            milliseconds = parsed
        } else {
            return nil
        }
        guard milliseconds > 0 else { return nil }
        let seconds = milliseconds >= 10_000_000_000 ? milliseconds / 1000 : milliseconds
        return Date(timeIntervalSince1970: seconds)
    }
}
