import Foundation
import Testing
import AIStageCore

@Suite("Parsers, SwitchPlanner & ConfigStore")
struct ParserPlannerConfigTests {
    @Test func cpuDeltaPercent() {
        let start = CPUTickSample(totalNanoseconds: 1_000, capturedAt: Date(timeIntervalSince1970: 10))
        let halfSecond = CPUTickSample(totalNanoseconds: 1_000 + 500_000_000, capturedAt: Date(timeIntervalSince1970: 10.5))
        expectClose(CPUUsage.percent(from: start, to: halfSecond), 100)
        let backwards = CPUTickSample(totalNanoseconds: 10, capturedAt: Date(timeIntervalSince1970: 12))
        expectClose(CPUUsage.percent(from: halfSecond, to: backwards), 0)
        let tooSoon = CPUTickSample(totalNanoseconds: 2_000, capturedAt: Date(timeIntervalSince1970: 10.005))
        expectClose(CPUUsage.percent(from: start, to: tooSoon), 0)
    }

    @Test func etimeParser() {
        #expect(UptimeParser.parseEtime("12:03") == TimeInterval(12 * 60 + 3))
        #expect(UptimeParser.parseEtime("01:02:03") == TimeInterval(3_723))
        #expect(UptimeParser.parseEtime("2-01:02:03") == TimeInterval(2 * 86_400 + 3_723))
        #expect(UptimeParser.parseEtime("99:99") == nil)
        #expect(UptimeParser.parseEtime("") == nil)
        #expect(UptimeParser.parseEtime("1:2:3:4") == nil)
    }

    @Test func psParserSkipsGarbageAndConvertsKilobytes() {
        let output = """
          PID %CPU RSS
          10  12.5  2048 01:00:00
          11   0.0  1024
          not a row
        """
        let samples = ProcessStatParser.parsePS(output: output)
        #expect(samples.count == 2)
        #expect(samples[0].pid == 10)
        expectClose(samples[0].cpuPercent, 12.5)
        expectClose(samples[0].residentMemoryMB, 2)
        #expect(samples[0].uptime == TimeInterval(3_600))
        #expect(samples[1].pid == 11)
        #expect(samples[1].uptime == nil)
        expectClose(samples[1].residentMemoryMB, 1)
    }

    @Test func formatters() {
        #expect(StageFormat.memory(0) == "—")
        #expect(StageFormat.memory(128.2) == "128 MB")
        #expect(StageFormat.memory(1536) == "1.5 GB")
        #expect(StageFormat.cpu(12.2) == "12%")
        #expect(StageFormat.cpu(-1) == "—")
        #expect(StageFormat.uptime(45) == "45 秒")
        #expect(StageFormat.uptime(125) == "2 分钟")
        #expect(StageFormat.uptime(3_700) == "1 小时 1 分钟")
        #expect(StageFormat.uptime(90_000) == "1 天 1 小时")
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(StageFormat.relative(from: now.addingTimeInterval(-30), to: now) == "刚刚")
        #expect(StageFormat.relative(from: now.addingTimeInterval(-90), to: now) == "1 分钟前")
        #expect(StageFormat.relative(from: now.addingTimeInterval(-7_200), to: now) == "2 小时前")
        #expect(StageFormat.relative(from: now.addingTimeInterval(-172_800), to: now) == "2 天前")
    }

    @Test func switchPlans() {
        let launch = SwitchPlanner.plan(target: .notRunning, autoHideOthers: true, previousIsDifferent: true)
        #expect(launch.shouldLaunch)
        #expect(launch.shouldSnap)
        #expect(launch.shouldHidePrevious)
        #expect(launch.deferHideUntilSnapped)
        #expect(launch.shouldClearUnread)

        let alone = SwitchPlanner.plan(target: .notRunning, autoHideOthers: true, previousIsDifferent: false)
        #expect(!alone.shouldHidePrevious)

        let ready = SwitchPlanner.plan(target: .background, autoHideOthers: false, previousIsDifferent: true)
        #expect(!ready.shouldLaunch)
        #expect(!ready.deferHideUntilSnapped)
        #expect(!ready.shouldHidePrevious)

        let reopen = SwitchPlanner.plan(target: .noWindow, autoHideOthers: true, previousIsDifferent: true)
        #expect(!reopen.shouldLaunch)
        #expect(reopen.shouldActivate)
        #expect(reopen.deferHideUntilSnapped)
    }

    @Test func configRoundTripPreservesUnicodeSpacesAndNewPreferences() throws {
        var config = StageConfig.factory()
        config.apps[2].displayName = "深度求索"
        config.layout = .topTabStrip
        config.parkInsteadOfHide = true
        config.stripAlwaysOnTop = false
        config.notificationsEnabled = false
        config.notificationSound = true
        let data = try ConfigStore.encode(config)
        let outcome = try ConfigStore.decode(data)
        #expect(!outcome.migrated)
        #expect(outcome.config == config)
        #expect(outcome.config.apps[2].path == "/Applications/DeepSeek Harness.app")
        #expect(outcome.config.apps[2].displayName == "深度求索")
        #expect(!outcome.config.stripAlwaysOnTop)
        #expect(outcome.config.notificationSound)
    }

    @Test func partialModernConfigUsesDefaults() throws {
        let json = """
        {"schemaVersion":2,"apps":[{"displayName":"Claude","bundleIdentifier":"com.anthropic.claudefordesktop","path":"/Applications/Claude.app"}]}
        """
        let outcome = try ConfigStore.decode(Data(json.utf8))
        #expect(!outcome.migrated)
        #expect(outcome.config.schemaVersion == 2)
        #expect(outcome.config.apps.count == 1)
        #expect(outcome.config.apps[0].order == 0)
        #expect(outcome.config.autoHideOthers)
        #expect(outcome.config.sidebarExpanded)
        #expect(outcome.config.stripAlwaysOnTop)
        #expect(outcome.config.notificationsEnabled)
        #expect(!outcome.config.notificationSound)
        #expect(outcome.config.workspace == StageConfig.factoryWorkspace)
    }

    @Test func schemaOneMigrates() throws {
        let json = """
        {"schemaVersion":1,"apps":[{"displayName":"Gemini","bundleIdentifier":"com.google.GeminiMacOS","path":"/Applications/Gemini.app","order":3}]}
        """
        let outcome = try ConfigStore.decode(Data(json.utf8))
        #expect(outcome.migrated)
        #expect(outcome.config.schemaVersion == 2)
        #expect(outcome.config.apps[0].order == 0)
    }

    @Test func legacyDocumentMigrates() throws {
        let json = """
        {
          "applications": [
            {"name": "ChatGPT", "bundleID": "com.openai.codex", "appPath": "/Applications/ChatGPT.app"},
            {"name": "Broken"}
          ],
          "frame": {"x": 12, "y": 34, "w": 800, "h": 600},
          "hideOthers": false,
          "expanded": false,
          "layout": "topTabStrip"
        }
        """
        let outcome = try ConfigStore.decode(Data(json.utf8))
        #expect(outcome.migrated)
        #expect(outcome.config.apps.count == 1)
        #expect(outcome.config.apps[0].bundleIdentifier == "com.openai.codex")
        #expect(outcome.config.apps[0].displayName == "ChatGPT")
        expectRect(outcome.config.workspace, Rect(x: 12, y: 34, width: 800, height: 600))
        #expect(!outcome.config.autoHideOthers)
        #expect(!outcome.config.sidebarExpanded)
        #expect(outcome.config.layout == .topTabStrip)
        #expect(outcome.config.schemaVersion == 2)
    }

    @Test func invalidDocumentThrows() {
        #expect(throws: ConfigError.invalidFormat) {
            try ConfigStore.decode(Data("{}".utf8))
        }
        #expect(throws: (any Error).self) {
            try ConfigStore.decode(Data("[]".utf8))
        }
    }

    @Test func loadMissingMigratedAndCorrupt() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("config.json")
        let missing = ConfigStore.load(from: url)
        #expect(missing.status == .missing)
        #expect(missing.config.apps.count == 6)

        var legacy = StageConfig.factory()
        legacy.schemaVersion = 1
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(legacy).write(to: url)
        let migrated = ConfigStore.load(from: url)
        #expect(migrated.status == .migrated)
        #expect(migrated.config.schemaVersion == 2)

        try Data("not-json".utf8).write(to: url)
        let recovered = ConfigStore.load(from: url)
        #expect(recovered.status == .recoveredFromCorrupt)
        #expect(recovered.config.apps.map(\.bundleIdentifier) == BuiltinCatalog.apps.map(\.bundleIdentifier))
        let backup = try #require(recovered.backupURL)
        #expect(try Data(contentsOf: backup) == Data("not-json".utf8))

        try ConfigStore.save(StageConfig.factory(), to: url)
        let loaded = ConfigStore.load(from: url)
        #expect(loaded.status == .loaded)
        #expect(loaded.config == StageConfig.factory())
    }

    @Test func configPath() {
        let home = URL(fileURLWithPath: "/Users/example")
        #expect(
            ConfigStore.fileURL(home: home).path ==
            "/Users/example/Library/Application Support/AIStage/config.json"
        )
    }
}
