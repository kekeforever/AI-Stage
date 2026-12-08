import Foundation

/// Sending is allowed only when the job directory is the workspace the user configured,
/// or a folder inside it. The filesystem root is never a valid target.
public enum GuiWorkspaceGuard {
    public static func allowsSend(configuredRoot: String, jobWorkspace: String) -> Bool {
        let root = normalize(configuredRoot)
        let job = normalize(jobWorkspace)
        guard !root.isEmpty, root != "/", !job.isEmpty, job != "/" else { return false }
        if root == job { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return job.hasPrefix(prefix)
    }

    public static func normalize(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return "" }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }
}

public struct AntigravitySummarySnapshot: Equatable, Sendable {
    public var status: String
    public var notFullyIdle: Bool
    public var stepCount: Int
    public var lastModified: Date?
    public var workspace: String

    public init(
        status: String,
        notFullyIdle: Bool,
        stepCount: Int,
        lastModified: Date?,
        workspace: String
    ) {
        self.status = status
        self.notFullyIdle = notFullyIdle
        self.stepCount = stepCount
        self.lastModified = lastModified
        self.workspace = workspace
    }

    public var isIdle: Bool {
        AntigravitySummaryParser.isIdle(status: status, notFullyIdle: notFullyIdle)
    }
}

public struct AntigravityWatchVerdict: Equatable, Sendable {
    public var finished: Bool
    public var sawBusy: Bool
    public var changed: Bool

    public init(finished: Bool, sawBusy: Bool, changed: Bool) {
        self.finished = finished
        self.sawBusy = sawBusy
        self.changed = changed
    }
}

/// Interprets `conversation_summaries` rows. The stage's normal status probe still
/// does not read chat text; this is only the orchestrator's completion signal.
public enum AntigravitySummaryParser {
    public static let idleStatus = "CASCADE_RUN_STATUS_IDLE"

    public static func isIdle(status: String, notFullyIdle: Bool) -> Bool {
        status.trimmingCharacters(in: .whitespacesAndNewlines) == idleStatus && !notFullyIdle
    }

    public static func parseFlag(_ raw: String) -> Bool {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes":
            return true
        default:
            return false
        }
    }

    public static func parseTimestamp(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let number = Double(text) {
            if number > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: number / 1000)
            }
            if number > 1_000_000_000 {
                return Date(timeIntervalSince1970: number)
            }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// Prefer rows whose workspace mentions the job directory. Otherwise keep the newest row.
    public static func relevant(
        _ rows: [AntigravitySummarySnapshot],
        workspace: String
    ) -> [AntigravitySummarySnapshot] {
        let needle = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            let matched = rows.filter { row in
                !row.workspace.isEmpty && (row.workspace.contains(needle) || needle.contains(row.workspace))
            }
            if !matched.isEmpty { return matched }
        }
        return Array(rows.sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }.prefix(1))
    }

    /// Finished when the relevant rows changed after send and are all idle.
    /// A fast run may never be observed mid-flight; a moved step count is enough.
    public static func verdict(
        baseline: [AntigravitySummarySnapshot],
        current: [AntigravitySummarySnapshot],
        sawBusy: Bool,
        workspace: String
    ) -> AntigravityWatchVerdict {
        let before = relevant(baseline, workspace: workspace)
        let after = relevant(current, workspace: workspace)
        let changed = signature(after) != signature(before)
        let idle = !after.isEmpty && after.allSatisfy(\.isIdle)
        let busyNow = after.contains { !$0.isIdle }
        return AntigravityWatchVerdict(
            finished: changed && idle,
            sawBusy: sawBusy || busyNow,
            changed: changed
        )
    }

    private static func signature(_ rows: [AntigravitySummarySnapshot]) -> String {
        rows.map { row in
            let stamp = row.lastModified?.timeIntervalSince1970 ?? 0
            return "\(row.status)|\(row.notFullyIdle)|\(row.stepCount)|\(stamp)|\(row.workspace)"
        }
        .sorted()
        .joined(separator: ";")
    }
}
