import Foundation
import Testing
import AIStageCore

@Suite("Probe Budget & Cache Gates")
struct ProbeBudgetTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func idleFleetPollsSlowlyAndActiveFleetPollsQuickly() {
        #expect(PollSchedule.interval(states: [.idle, .finished, .notRunning], now: now, lastActionAt: nil) == 8)
        #expect(PollSchedule.interval(states: [.idle, .running], now: now, lastActionAt: nil) == 3)
        #expect(PollSchedule.interval(states: [.awaitingReview], now: now, lastActionAt: nil) == 3)
        #expect(PollSchedule.interval(states: [.launching], now: now, lastActionAt: nil) == 3)
        #expect(PollSchedule.interval(states: [], now: now, lastActionAt: nil) == 8)
    }

    @Test func recentUserActionKeepsTheFastInterval() {
        let recent = now.addingTimeInterval(-10)
        #expect(PollSchedule.interval(states: [.idle, .finished], now: now, lastActionAt: recent) == 3)
        let stale = now.addingTimeInterval(-10.1)
        #expect(PollSchedule.interval(states: [.idle], now: now, lastActionAt: stale) == 8)
        #expect(PollSchedule.tolerance(for: 3) == 0.5)
        #expect(PollSchedule.tolerance(for: 8) == 1.5)
        #expect(PollSchedule.eventDebounce == 0.25)
    }

    @Test func fileCacheMissesWhenSizeMtimeOrWALChanges() {
        let original = FileFingerprint(modifiedAt: now, size: 100)
        let wal = FileFingerprint(modifiedAt: now.addingTimeInterval(-2), size: 40)
        #expect(!FileCacheGate.shouldReuse(cached: nil, current: [original]))
        #expect(!FileCacheGate.shouldReuse(cached: [original], current: []))
        #expect(FileCacheGate.shouldReuse(cached: [original, wal], current: [original, wal]))
        let grown = FileFingerprint(modifiedAt: original.modifiedAt, size: 101)
        #expect(!FileCacheGate.shouldReuse(cached: [original], current: [grown]))
        let touched = FileFingerprint(modifiedAt: now.addingTimeInterval(1), size: 100)
        #expect(!FileCacheGate.shouldReuse(cached: [original], current: [touched]))
        #expect(!FileCacheGate.shouldReuse(cached: [original], current: [original, wal]))
    }

    @Test func axBudgetSkipsStoppedAppsAndThrottlesIdleDockWalks() {
        #expect(PollSchedule.axBudget(pollIndex: 1, anyRunning: false, hot: false) == AxBudget(inspectWindows: false, walkDock: false))
        #expect(PollSchedule.axBudget(pollIndex: 2, anyRunning: true, hot: false) == AxBudget(inspectWindows: true, walkDock: true))
        #expect(PollSchedule.axBudget(pollIndex: 1, anyRunning: true, hot: false) == AxBudget(inspectWindows: false, walkDock: false))
        #expect(PollSchedule.axBudget(pollIndex: 3, anyRunning: true, hot: true) == AxBudget(inspectWindows: true, walkDock: false))
        #expect(!PollSchedule.shouldReadProcessTree(runningCount: 0))
        #expect(PollSchedule.shouldReadProcessTree(runningCount: 2))
        #expect(PollSchedule.shouldReadProcessTree(runningCount: 2, pollIndex: 3, hot: true))
        #expect(PollSchedule.shouldReadProcessTree(runningCount: 2, pollIndex: 2, hot: false))
        #expect(!PollSchedule.shouldReadProcessTree(runningCount: 2, pollIndex: 3, hot: false))
        #expect(!PollSchedule.shouldReadProcessTree(runningCount: 0, pollIndex: 2, hot: false))
    }

    @Test func fileFingerprintReadsMtimeAndSizeWithoutRequiringTheFileToStayOpen() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aistage-fingerprint-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let stamp = try #require(FileFingerprint.read(at: url))
        #expect(stamp.size == 5)
        #expect(abs(stamp.modifiedAt.timeIntervalSinceNow) < 5)
        #expect(FileFingerprint.read(at: url.deletingLastPathComponent().appendingPathComponent("missing-\(UUID().uuidString)")) == nil)
        try Data("hello!".utf8).write(to: url)
        let grown = try #require(FileFingerprint.read(at: url))
        #expect(grown.size == 6)
        #expect(grown != stamp)
    }

    @Test func nestedDirectoryListExpiresAndFollowsChildFolders() {
        let listed = now.addingTimeInterval(-5)
        #expect(NestedDirectoryCache.isFresh(listedAt: listed, now: now, rootChanged: false, ancestorChanged: false))
        #expect(!NestedDirectoryCache.isFresh(listedAt: listed, now: now, rootChanged: false, ancestorChanged: true))
        #expect(!NestedDirectoryCache.isFresh(
            listedAt: now.addingTimeInterval(-NestedDirectoryCache.ttl),
            now: now,
            rootChanged: false,
            ancestorChanged: false
        ))
    }
}
