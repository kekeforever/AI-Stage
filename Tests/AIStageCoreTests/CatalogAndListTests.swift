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
        #expect(config.orchestratorCommand == nil)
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
