import Foundation
import Testing
import AIStageCore

@Suite("Catalog & AppListEditor")
struct CatalogAndListTests {
    @Test func factoryCatalogMatchesInstalledApps() {
        let apps = BuiltinCatalog.apps
        #expect(apps.map(\.displayName) == [
            "ChatGPT", "Claude", "DeepSeek Harness", "Gemini", "Grok Bot", "MiniMax Code"
        ])
        #expect(apps.map(\.bundleIdentifier) == [
            "com.openai.codex",
            "com.anthropic.claudefordesktop",
            "com.deepseek.dsh",
            "com.google.GeminiMacOS",
            "com.anysphere.sand",
            "com.minimax.agent.cn"
        ])
        #expect(apps.map(\.path) == [
            "/Applications/ChatGPT.app",
            "/Applications/Claude.app",
            "/Applications/DeepSeek Harness.app",
            "/Applications/Gemini.app",
            "/Applications/Grok Bot.app",
            "/Applications/MiniMax Code.app"
        ])
        #expect(apps.map(\.order) == [0, 1, 2, 3, 4, 5])
        #expect(Set(apps.map(\.id)).count == 6)
    }

    @Test func knownAIDiscoveryFilter() {
        #expect(BuiltinCatalog.isKnownAIApp(bundleIdentifier: "com.openai.chat", fileName: "CustomName.app"))
        #expect(BuiltinCatalog.isKnownAIApp(bundleIdentifier: "com.unknown.bundle", fileName: "Cursor.app"))
        #expect(!BuiltinCatalog.isKnownAIApp(bundleIdentifier: "com.apple.Safari", fileName: "Safari.app"))
    }

    @Test func factoryConfigDefaults() {
        let config = StageConfig.factory()
        #expect(config.schemaVersion == 2)
        #expect(config.layout == .leftSidebar)
        #expect(config.sidebarExpanded)
        #expect(config.autoHideOthers)
        #expect(!config.parkInsteadOfHide)
        #expect(config.stripAlwaysOnTop)
        #expect(config.notificationsEnabled)
        #expect(!config.notificationSound)
        #expect(config.apps == BuiltinCatalog.apps)
    }

    @Test func addingRejectsDuplicateBundleIdentifier() {
        let existing = [makeApp(bundle: "com.example.a")]
        let duplicate = makeApp(name: "Other", bundle: "com.example.a")
        let result = AppListEditor.adding(duplicate, to: existing)
        #expect(result == .failure(.duplicateBundleIdentifier("com.example.a")))
    }

    @Test func addingAppendsAndNormalizesOrder() throws {
        let first = makeApp(name: "A", bundle: "a", order: 4)
        let second = makeApp(name: "B", bundle: "b", order: 0)
        let result = try AppListEditor.adding(second, to: [first]).get()
        #expect(result.map(\.bundleIdentifier) == ["a", "b"])
        #expect(result.map(\.order) == [0, 1])
    }

    @Test func removingReindexes() {
        let apps = BuiltinCatalog.apps
        let removed = AppListEditor.removing(id: BuiltinCatalog.claude, from: apps)
        #expect(removed.map(\.displayName) == ["ChatGPT", "DeepSeek Harness", "Gemini", "Grok Bot", "MiniMax Code"])
        #expect(removed.map(\.order) == [0, 1, 2, 3, 4])
    }

    @Test func movingWrapsWithinBounds() {
        var apps = BuiltinCatalog.apps
        apps = AppListEditor.moving(id: BuiltinCatalog.gemini, by: -1, in: apps)
        #expect(apps.map(\.displayName)[2] == "Gemini")
        #expect(apps.map(\.displayName)[3] == "DeepSeek Harness")
        let stuck = AppListEditor.moving(id: BuiltinCatalog.chatGPT, by: -1, in: BuiltinCatalog.apps)
        #expect(stuck.map(\.id) == BuiltinCatalog.apps.map(\.id))
    }

    @Test func shortcutsMapFirstNineSlotsAndReserveZero() {
        let apps = BuiltinCatalog.apps
        #expect(AppListEditor.shortcutLabel(for: 0) == "⌥1")
        #expect(AppListEditor.shortcutLabel(for: 5) == "⌥6")
        #expect(AppListEditor.shortcutLabel(for: 9) == nil)
        #expect(AppListEditor.app(forShortcut: 1, in: apps)?.displayName == "ChatGPT")
        #expect(AppListEditor.app(forShortcut: 6, in: apps)?.displayName == "MiniMax Code")
        #expect(AppListEditor.app(forShortcut: 0, in: apps) == nil)
        #expect(AppListEditor.app(forShortcut: 7, in: apps) == nil)
    }
}

@Test func workspaceToolsPreserveOrderAndRespectRemovals() throws {
    var config = StageConfig.factory()
    let installed = BuiltinCatalog.workspaceTools.map { tool in
        ManagedApp(id: UUID(), displayName: "Local", bundleIdentifier: tool.bundleIdentifier,
                   path: "/Applications/" + tool.bundleNames[0], order: 0)
    }
    config.addWorkspaceToolsOnce(from: installed.reversed())
    #expect(Array(config.apps.prefix(6)) == BuiltinCatalog.apps)
    #expect(config.apps.suffix(4).map(\.displayName) == ["WorkBuddy", "滴普Works", "Notion", "Claude Cage"])
    #expect(config.apps.suffix(4).map(BuiltinCatalog.tracksWorkStatus) == [true, true, false, true])
    config.apps.removeLast()
    var restored = try ConfigStore.decode(ConfigStore.encode(config)).config
    restored.addWorkspaceToolsOnce(from: installed)
    #expect(restored.apps == config.apps)

    var partial = StageConfig.factory()
    partial.apps = [installed[0]]
    partial.addWorkspaceToolsOnce(from: [installed[0], installed[2]])
    #expect(partial.apps.map(\.id) == [installed[0].id, installed[2].id])
}

@Test func islandReorderingSnapsAndPersists() throws {
    var config = StageConfig.factory()
    let original = config.apps
    func slots(_ dx: Double) -> Int {
        AppListEditor.dragOffset(from: 2, count: original.count, translation: dx, pitch: IslandGeometry.pitch)
    }
    #expect(slots(15) == 0)
    #expect(slots(16) == 1)
    #expect(slots(-16) == -1)
    #expect(slots(900) == 3)
    #expect(slots(-900) == -2)
    config.apps = AppListEditor.moving(id: original[2].id, by: slots(-70), in: original)
    let saved = try ConfigStore.decode(ConfigStore.encode(config)).config
    #expect(saved.apps.map(\.id) == [2, 0, 1, 3, 4, 5].map { original[$0].id })
    #expect(AppListEditor.app(forShortcut: 1, in: saved.apps)?.id == original[2].id)
    #expect(AppListEditor.moving(id: original[2].id, by: 2, in: saved.apps) == original)
}

@Test func frontmostIndicatorFollowsAppIdentityAndClearsForUnmanagedApps() {
    let apps = BuiltinCatalog.apps
    let first = apps[0]
    let second = apps[1]
    let path = URL(fileURLWithPath: first.path)
    #expect(AppListEditor.frontmostID(bundleIdentifier: first.bundleIdentifier, bundleURL: nil, in: apps) == first.id)
    #expect(AppListEditor.frontmostID(bundleIdentifier: second.bundleIdentifier, bundleURL: path, in: apps) == second.id)
    #expect(AppListEditor.frontmostID(bundleIdentifier: nil, bundleURL: path, in: apps) == first.id)
    #expect(AppListEditor.frontmostID(bundleIdentifier: "com.apple.finder", bundleURL: nil, in: apps) == nil)
    #expect(AppListEditor.frontmostID(bundleIdentifier: nil, bundleURL: nil, in: apps) == nil)
}
