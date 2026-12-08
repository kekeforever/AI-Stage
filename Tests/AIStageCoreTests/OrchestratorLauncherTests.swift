import Foundation
import Testing
@testable import AIStageCore

struct OrchestratorLauncherTests {
    private let home = URL(fileURLWithPath: "/Users/lieast", isDirectory: true)

    @Test func candidatesPreferConfiguredPathThenVenvThenPath() {
        let paths = OrchestratorCommandResolver.candidates(
            configured: "~/bin/custom-orch",
            home: home,
            pathEnvironment: "/opt/bin:/usr/local/bin:"
        )
        #expect(paths == [
            "/Users/lieast/bin/custom-orch",
            "/Users/lieast/Applications/AI-Stage-github/orchestrator/.venv/bin/orch",
            "/opt/bin/orch",
            "/usr/local/bin/orch"
        ])
    }

    @Test func blankConfiguredPathIsSkipped() {
        let paths = OrchestratorCommandResolver.candidates(configured: "   ", home: home, pathEnvironment: "")
        #expect(paths == [home.appendingPathComponent(OrchestratorCommandResolver.defaultExecutableRelative).path])
    }

    @Test func firstExecutableStopsAtTheFirstHit() {
        let chosen = OrchestratorCommandResolver.firstExecutable(
            ["/missing", "/found", "/also"],
            isExecutable: { $0 == "/found" }
        )
        #expect(chosen == "/found")
    }

    @Test func openPortDoesNotAskToSpawn() {
        let plan = OrchestratorCommandResolver.plan(
            configured: nil,
            home: home,
            pathEnvironment: "/usr/bin",
            portOpen: true,
            isExecutable: { _ in true }
        )
        #expect(plan.phase == .running)
        #expect(plan.alreadyRunning)
        #expect(plan.executable == home.appendingPathComponent(OrchestratorCommandResolver.defaultExecutableRelative).path)
    }

    @Test func missingBinaryIsReportedInsteadOfSpawned() {
        let plan = OrchestratorCommandResolver.plan(
            configured: "/tmp/no-such-orch",
            home: home,
            pathEnvironment: "/usr/bin",
            portOpen: false,
            isExecutable: { _ in false }
        )
        #expect(plan.phase == .missing)
        #expect(plan.executable == nil)
        #expect(plan.alreadyRunning == false)
        #expect(plan.phase.localizedTitle == "未找到 orch")
    }

    @Test func closedPortSpawnsTheFirstExecutable() {
        let plan = OrchestratorCommandResolver.plan(
            configured: nil,
            home: home,
            pathEnvironment: "/opt/bin",
            portOpen: false,
            isExecutable: { $0 == "/opt/bin/orch" }
        )
        #expect(plan.phase == .starting)
        #expect(plan.executable == "/opt/bin/orch")
        #expect(plan.alreadyRunning == false)
        #expect(plan.phase.localizedTitle == "启动中")
        #expect(OrchestratorCorePhase.running.localizedTitle == "运行中")
    }

    @Test func restartBackoffCapsAtThirtySeconds() {
        #expect(OrchestratorRestartPolicy.delaySeconds(afterFailure: 0) == 0)
        #expect(OrchestratorRestartPolicy.delaySeconds(afterFailure: 1) == 1)
        #expect(OrchestratorRestartPolicy.delaySeconds(afterFailure: 2) == 2)
        #expect(OrchestratorRestartPolicy.delaySeconds(afterFailure: 3) == 4)
        #expect(OrchestratorRestartPolicy.delaySeconds(afterFailure: 6) == 30)
        #expect(OrchestratorRestartPolicy.delaySeconds(afterFailure: 12) == 30)
    }

    @Test func logLivesUnderTheAIStageLogDirectory() {
        let log = OrchestratorCommandResolver.logFileURL(home: home)
        #expect(log.path == "/Users/lieast/Library/Logs/AIStage/orch.log")
    }

    @Test func orchestratorCommandRoundTripsAndStaysOptional() throws {
        var config = StageConfig.factory()
        #expect(config.orchestratorCommand == nil)
        let omitted = try ConfigStore.encode(config)
        #expect(!String(decoding: omitted, as: UTF8.self).contains("orchestratorCommand"))
        config.orchestratorCommand = "~/Applications/AI-Stage-github/orchestrator/.venv/bin/orch"
        let data = try ConfigStore.encode(config)
        let decoded = try ConfigStore.decode(data)
        #expect(decoded.config.orchestratorCommand == config.orchestratorCommand)
        let blank = """
        {"schemaVersion":2,"apps":[],"orchestratorCommand":"  "}
        """
        let blankConfig = try ConfigStore.decode(Data(blank.utf8))
        #expect(blankConfig.config.orchestratorCommand == nil)
    }
}
