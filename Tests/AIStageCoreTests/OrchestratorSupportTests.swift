import Foundation
import Testing
import AIStageCore

@Suite("Orchestrator support")
struct OrchestratorSupportTests {
    @Test func workspaceGuardAllowsOnlyTheConfiguredTree() {
        #expect(GuiWorkspaceGuard.allowsSend(configuredRoot: "/repo", jobWorkspace: "/repo"))
        #expect(GuiWorkspaceGuard.allowsSend(configuredRoot: "/repo", jobWorkspace: "/repo/.orchestrator/wt/task-antigravity-gui"))
        #expect(GuiWorkspaceGuard.allowsSend(configuredRoot: "/repo/", jobWorkspace: "/repo"))
        #expect(!GuiWorkspaceGuard.allowsSend(configuredRoot: "/repo", jobWorkspace: "/repo-other"))
        #expect(!GuiWorkspaceGuard.allowsSend(configuredRoot: "/", jobWorkspace: "/repo"))
        #expect(!GuiWorkspaceGuard.allowsSend(configuredRoot: "", jobWorkspace: "/repo"))
        #expect(!GuiWorkspaceGuard.allowsSend(configuredRoot: "relative", jobWorkspace: "/repo"))
        #expect(GuiWorkspaceGuard.allowsSend(configuredRoot: "/tmp/foo/../bar", jobWorkspace: "/tmp/bar/child"))
    }

    @Test func summaryParserTreatsIdleAfterAChangeAsFinished() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let baseline = [
            AntigravitySummarySnapshot(
                status: AntigravitySummaryParser.idleStatus,
                notFullyIdle: false,
                stepCount: 3,
                lastModified: start,
                workspace: "file:///repo"
            )
        ]
        let busy = [
            AntigravitySummarySnapshot(
                status: "CASCADE_RUN_STATUS_RUNNING",
                notFullyIdle: true,
                stepCount: 4,
                lastModified: start.addingTimeInterval(2),
                workspace: "file:///repo"
            )
        ]
        let done = [
            AntigravitySummarySnapshot(
                status: AntigravitySummaryParser.idleStatus,
                notFullyIdle: false,
                stepCount: 5,
                lastModified: start.addingTimeInterval(8),
                workspace: "file:///repo"
            )
        ]
        let unchanged = AntigravitySummaryParser.verdict(
            baseline: baseline,
            current: baseline,
            sawBusy: false,
            workspace: "/repo"
        )
        #expect(!unchanged.finished)

        let mid = AntigravitySummaryParser.verdict(
            baseline: baseline,
            current: busy,
            sawBusy: true,
            workspace: "/repo"
        )
        #expect(!mid.finished)
        #expect(mid.sawBusy)

        let finished = AntigravitySummaryParser.verdict(
            baseline: baseline,
            current: done,
            sawBusy: true,
            workspace: "/repo"
        )
        #expect(finished.finished)
        #expect(AntigravitySummaryParser.parseFlag("1"))
        #expect(!AntigravitySummaryParser.parseFlag("0"))
        #expect(AntigravitySummaryParser.parseTimestamp("1700000000000") == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(AntigravitySummaryParser.parseTimestamp("1700000000") == Date(timeIntervalSince1970: 1_700_000_000))
    }
}
