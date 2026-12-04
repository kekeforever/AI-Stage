#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

public struct FileFingerprint: Equatable, Sendable {
    public var modifiedAt: Date
    public var size: Int

    public init(modifiedAt: Date, size: Int) {
        self.modifiedAt = modifiedAt
        self.size = size
    }

    /// mtime + size only, via `lstat`. `FileManager.attributesOfItem` also reads
    /// extended attributes and is far too expensive when a probe stats hundreds of
    /// files each tick. `URL.resourceValues` is avoided because it can return
    /// stale cached values when the same URL instance is reused.
    public static func read(at url: URL) -> FileFingerprint? {
        var info = stat()
        let status = url.path.withCString { lstat($0, &info) }
        guard status == 0 else { return nil }
        #if canImport(Darwin)
        let modified = info.st_mtimespec
        #elseif canImport(Glibc)
        let modified = info.st_mtim
        #else
        return nil
        #endif
        let seconds = TimeInterval(modified.tv_sec)
            + TimeInterval(modified.tv_nsec) / 1_000_000_000
        return FileFingerprint(modifiedAt: Date(timeIntervalSince1970: seconds), size: Int(info.st_size))
    }
}

public enum NestedDirectoryCache {
    /// A new session file updates its day folder, not the sessions root.
    public static let ttl: TimeInterval = 20

    public static func isFresh(listedAt: Date, now: Date, rootChanged: Bool, ancestorChanged: Bool) -> Bool {
        if rootChanged || ancestorChanged { return false }
        return now.timeIntervalSince(listedAt) < ttl
    }
}

public enum FileCacheGate {
    /// Reuse a cached read only when every watched file is still present with the same mtime and size.
    /// A missing database, or a WAL that appeared or disappeared, is a cache miss.
    public static func shouldReuse(cached: [FileFingerprint]?, current: [FileFingerprint]) -> Bool {
        guard let cached, !current.isEmpty else { return false }
        return cached == current
    }
}

public struct AxBudget: Equatable, Sendable {
    public var inspectWindows: Bool
    public var walkDock: Bool

    public init(inspectWindows: Bool, walkDock: Bool) {
        self.inspectWindows = inspectWindows
        self.walkDock = walkDock
    }
}

public enum PollSchedule {
    public static let activeInterval: TimeInterval = 3
    public static let idleInterval: TimeInterval = 8
    public static let activeTolerance: TimeInterval = 0.5
    public static let idleTolerance: TimeInterval = 1.5
    public static let recentActionWindow: TimeInterval = 10
    public static let eventDebounce: TimeInterval = 0.25

    public static func isHot(_ state: AgentWorkState) -> Bool {
        switch state {
        case .running, .awaitingReview, .launching:
            return true
        case .notRunning, .finished, .idle:
            return false
        }
    }

    public static func interval(states: [AgentWorkState], now: Date, lastActionAt: Date?) -> TimeInterval {
        if let lastActionAt, now.timeIntervalSince(lastActionAt) <= recentActionWindow {
            return activeInterval
        }
        if states.contains(where: isHot) {
            return activeInterval
        }
        return idleInterval
    }

    public static func tolerance(for interval: TimeInterval) -> TimeInterval {
        interval + 0.001 >= idleInterval ? idleTolerance : activeTolerance
    }

    public static func shouldReadProcessTree(runningCount: Int) -> Bool {
        shouldReadProcessTree(runningCount: runningCount, pollIndex: 0, hot: true)
    }

    /// Process-tree CPU is display-only. Idle fleets can refresh it every other tick.
    public static func shouldReadProcessTree(runningCount: Int, pollIndex: Int, hot: Bool) -> Bool {
        guard runningCount > 0 else { return false }
        if hot { return true }
        return pollIndex % 2 == 0
    }

    /// Dock and window walks only happen for live apps. Idle fleets take every other tick.
    public static func axBudget(pollIndex: Int, anyRunning: Bool, hot: Bool) -> AxBudget {
        guard anyRunning else { return AxBudget(inspectWindows: false, walkDock: false) }
        if hot {
            return AxBudget(inspectWindows: true, walkDock: pollIndex % 2 == 0)
        }
        let sample = pollIndex % 2 == 0
        return AxBudget(inspectWindows: sample, walkDock: sample)
    }
}

public enum PublishGate {
    /// Keep the previous published snapshot when the strip and overview would draw the same text.
    public static func stabilized(_ next: AppRuntimeSnapshot, previous: AppRuntimeSnapshot?) -> AppRuntimeSnapshot {
        guard let previous else { return next }
        guard previous.workState == next.workState,
              previous.tracksWorkStatus == next.tracksWorkStatus,
              previous.activity == next.activity,
              previous.lifecycle == next.lifecycle,
              previous.unread == next.unread,
              previous.windowTitle == next.windowTitle,
              previous.dockBadge == next.dockBadge,
              previous.pid == next.pid,
              previous.childCount == next.childCount,
              previous.activeWorkerCount == next.activeWorkerCount,
              previous.hasBusyIndicator == next.hasBusyIndicator,
              previous.stateReason == next.stateReason,
              previous.bundleExists == next.bundleExists
        else { return next }
        var stable = next
        if let old = previous.lastSignalAt, let new = next.lastSignalAt, abs(new.timeIntervalSince(old)) < 30 {
            stable.lastSignalAt = old
        }
        if let old = previous.lastFocusedAt, let new = next.lastFocusedAt, abs(new.timeIntervalSince(old)) < 30 {
            stable.lastFocusedAt = old
        }
        if Int(previous.cpuPercent.rounded()) == Int(next.cpuPercent.rounded()) {
            stable.cpuPercent = previous.cpuPercent
        }
        if StageFormat.memory(previous.memoryMB) == StageFormat.memory(next.memoryMB) {
            stable.memoryMB = previous.memoryMB
        }
        if let old = previous.uptimeSeconds, let new = next.uptimeSeconds, StageFormat.uptime(old) == StageFormat.uptime(new) {
            stable.uptimeSeconds = old
        }
        if previous.taskStartedAt == next.taskStartedAt {
            stable.finishedTaskDuration = previous.finishedTaskDuration ?? next.finishedTaskDuration
        }
        return stable
    }
}
