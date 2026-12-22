import Foundation

public struct KnownAIAppCandidate: Equatable, Sendable {
    public var displayName: String
    public var bundleIdentifier: String
    public var bundleNames: [String]

    public init(displayName: String, bundleIdentifier: String, bundleNames: [String]) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.bundleNames = bundleNames
    }
}

public enum BuiltinCatalog {
    public static let chatGPT = UUID(uuidString: "6F0A6B2E-7C1D-4E5A-9B11-100000000001")!
    public static let claude = UUID(uuidString: "6F0A6B2E-7C1D-4E5A-9B11-100000000002")!
    public static let deepSeek = UUID(uuidString: "6F0A6B2E-7C1D-4E5A-9B11-100000000003")!
    public static let gemini = UUID(uuidString: "6F0A6B2E-7C1D-4E5A-9B11-100000000004")!
    public static let grok = UUID(uuidString: "6F0A6B2E-7C1D-4E5A-9B11-100000000005")!
    public static let miniMax = UUID(uuidString: "6F0A6B2E-7C1D-4E5A-9B11-100000000006")!

    public static let apps: [ManagedApp] = [
        ManagedApp(
            id: chatGPT,
            displayName: "ChatGPT",
            bundleIdentifier: "com.openai.codex",
            path: "/Applications/ChatGPT.app",
            order: 0
        ),
        ManagedApp(
            id: claude,
            displayName: "Claude",
            bundleIdentifier: "com.anthropic.claudefordesktop",
            path: "/Applications/Claude.app",
            order: 1
        ),
        ManagedApp(
            id: deepSeek,
            displayName: "DeepSeek Harness",
            bundleIdentifier: "com.deepseek.dsh",
            path: "/Applications/DeepSeek Harness.app",
            order: 2
        ),
        ManagedApp(
            id: gemini,
            displayName: "Gemini",
            bundleIdentifier: "com.google.GeminiMacOS",
            path: "/Applications/Gemini.app",
            order: 3
        ),
        ManagedApp(
            id: grok,
            displayName: "Grok Bot",
            bundleIdentifier: "com.anysphere.sand",
            path: "/Applications/Grok Bot.app",
            order: 4
        ),
        ManagedApp(
            id: miniMax,
            displayName: "MiniMax Code",
            bundleIdentifier: "com.minimax.agent.cn",
            path: "/Applications/MiniMax Code.app",
            order: 5
        )
    ]

    // Ordered additions to the original six slots. Notion is a window-only tool.
    public static let workspaceTools = [
        KnownAIAppCandidate(displayName: "WorkBuddy", bundleIdentifier: "com.tencent.workbuddy.mac", bundleNames: ["WorkBuddy.app"]),
        KnownAIAppCandidate(displayName: "滴普Works", bundleIdentifier: "com.deepexi.deepexiworks", bundleNames: ["滴普Works.app", "DeepexiWorks.app"]),
        KnownAIAppCandidate(displayName: "Notion", bundleIdentifier: "notion.id", bundleNames: ["Notion.app"]),
        KnownAIAppCandidate(displayName: "Claude Cage", bundleIdentifier: "io.github.lee-xeo.claude-cage", bundleNames: ["Cage.app", "Claude Cage.app", "ClaudeCage.app"])
    ]

    public static func workspaceTool(for bundleIdentifier: String) -> KnownAIAppCandidate? {
        workspaceTools.first { $0.bundleIdentifier == bundleIdentifier }
    }

    /// Curated directory of popular macOS AI clients and coding agents for 1-click local discovery.
    public static let knownCandidates: [KnownAIAppCandidate] = [
        KnownAIAppCandidate(displayName: "ChatGPT", bundleIdentifier: "com.openai.chat", bundleNames: ["ChatGPT.app"]),
        KnownAIAppCandidate(displayName: "Codex", bundleIdentifier: "com.openai.codex", bundleNames: ["Codex.app", "ChatGPT.app"]),
        KnownAIAppCandidate(displayName: "Claude", bundleIdentifier: "com.anthropic.claudefordesktop", bundleNames: ["Claude.app"]),
        KnownAIAppCandidate(displayName: "Gemini", bundleIdentifier: "com.google.GeminiMacOS", bundleNames: ["Gemini.app", "Google Gemini.app"]),
        KnownAIAppCandidate(displayName: "DeepSeek Harness", bundleIdentifier: "com.deepseek.dsh", bundleNames: ["DeepSeek Harness.app", "DeepSeek.app"]),
        KnownAIAppCandidate(displayName: "Cursor", bundleIdentifier: "com.todesktop.230313mzl4w4u92", bundleNames: ["Cursor.app"]),
        KnownAIAppCandidate(displayName: "Windsurf", bundleIdentifier: "com.exafunction.windsurf", bundleNames: ["Windsurf.app"]),
        KnownAIAppCandidate(displayName: "Grok Bot", bundleIdentifier: "com.anysphere.sand", bundleNames: ["Grok Bot.app", "Grok.app"]),
        KnownAIAppCandidate(displayName: "MiniMax Code", bundleIdentifier: "com.minimax.agent.cn", bundleNames: ["MiniMax Code.app", "MiniMax.app"]),
        KnownAIAppCandidate(displayName: "Trae", bundleIdentifier: "com.bytedance.trae", bundleNames: ["Trae.app", "Trae CN.app"]),
        KnownAIAppCandidate(displayName: "豆包", bundleIdentifier: "com.bytedance.doubao.desktop", bundleNames: ["Doubao.app", "豆包.app"]),
        KnownAIAppCandidate(displayName: "Kimi", bundleIdentifier: "com.moonshot.kimi", bundleNames: ["Kimi.app"]),
        KnownAIAppCandidate(displayName: "Cherry Studio", bundleIdentifier: "com.kangfenmao.CherryStudio", bundleNames: ["Cherry Studio.app"]),
        KnownAIAppCandidate(displayName: "ChatWise", bundleIdentifier: "app.chatwise", bundleNames: ["ChatWise.app"]),
        KnownAIAppCandidate(displayName: "LM Studio", bundleIdentifier: "ai.elementlabs.lmstudio", bundleNames: ["LM Studio.app"]),
        KnownAIAppCandidate(displayName: "Ollama", bundleIdentifier: "com.electron.ollama", bundleNames: ["Ollama.app"]),
        KnownAIAppCandidate(displayName: "Perplexity", bundleIdentifier: "ai.perplexity.mac", bundleNames: ["Perplexity.app"]),
        KnownAIAppCandidate(displayName: "Poe", bundleIdentifier: "com.quora.poe.electron", bundleNames: ["Poe.app"]),
        KnownAIAppCandidate(displayName: "Antigravity", bundleIdentifier: "com.google.antigravity", bundleNames: ["Antigravity.app"]),
        KnownAIAppCandidate(displayName: "Zed", bundleIdentifier: "dev.zed.Zed", bundleNames: ["Zed.app"]),
        KnownAIAppCandidate(displayName: "Warp", bundleIdentifier: "dev.warp.Warp-Stable", bundleNames: ["Warp.app"]),
        // WorkBuddy ships two editions with different bundle ids. Both are AI clients.
        KnownAIAppCandidate(displayName: "WorkBuddy", bundleIdentifier: "com.workbuddy.workbuddy", bundleNames: ["WorkBuddy.app"]),
        KnownAIAppCandidate(displayName: "WorkBuddy AI", bundleIdentifier: "com.workbuddy.workbuddy-ai", bundleNames: ["WorkBuddy AI.app", "WorkBuddy.app"])
    ] + workspaceTools.filter { $0.bundleIdentifier != "notion.id" }

    public static let knownBundleIdentifiers: Set<String> = Set(knownCandidates.map(\.bundleIdentifier))
    public static let knownBundleNames: Set<String> = Set(knownCandidates.flatMap(\.bundleNames).map { $0.lowercased() })

    /// Pure filter used when scanning `/Applications` and `~/Applications`.
    public static func isKnownAIApp(bundleIdentifier: String, fileName: String) -> Bool {
        if bundleIdentifier == "notion.id" { return false }
        if knownBundleIdentifiers.contains(bundleIdentifier) { return true }
        if knownBundleNames.contains(fileName.lowercased()) { return true }
        return false
    }

    /// Task-status detection (session files, status drops, Dock badges, accessibility hints)
    /// applies only to AI clients. A manually added app still qualifies when its bundle id,
    /// `.app` file name, or display name matches this catalog, so the six defaults are not
    /// the whole set. Other apps stay in the list for switching, snapping, and ordering.
    public static func tracksWorkStatus(bundleIdentifier: String, fileName: String) -> Bool {
        isKnownAIApp(bundleIdentifier: bundleIdentifier, fileName: fileName)
    }

    public static func tracksWorkStatus(_ app: ManagedApp) -> Bool {
        if app.bundleIdentifier == "notion.id" { return false }
        let fileName = URL(fileURLWithPath: app.path).lastPathComponent
        if tracksWorkStatus(bundleIdentifier: app.bundleIdentifier, fileName: fileName) {
            return true
        }
        let trimmed = app.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let displayFile = trimmed.lowercased().hasSuffix(".app") ? trimmed : trimmed + ".app"
        return knownBundleNames.contains(displayFile.lowercased())
    }

    public static func appsTrackingWorkStatus(_ apps: [ManagedApp]) -> [ManagedApp] {
        apps.filter(tracksWorkStatus)
    }
}
