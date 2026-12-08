import Foundation
import Testing
@testable import AIStageCore

@Test func bundledClientProfilesMatchTheDesktopRecon() throws {
    let clients = GuiClientCatalog.embedded()
    let byID = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
    #expect(Set(byID.keys) == ["antigravity", "codex", "deepseek", "minimax", "claude"])
    let antigravity = try #require(byID["antigravity"])
    #expect(antigravity.newChat.menu == ["File", "New Chat"])
    #expect(antigravity.input.role == "AXComboBox")
    #expect(antigravity.input.description == "Message input")
    #expect(antigravity.send.labels == ["Send", "发送"])
    #expect(antigravity.completion.kind == "antigravity_sqlite")
    let codex = try #require(byID["codex"])
    #expect(codex.mode?.option == "Codex")
    #expect(codex.mode?.skipWhenContains == "current mode: Codex")
    #expect(codex.input.descriptions == ["Do anything", "Work with ChatGPT"])
    #expect(codex.completion.labels.contains("Copy"))
    let deepseek = try #require(byID["deepseek"])
    #expect(deepseek.newChat.buttons == ["New session"])
    #expect(deepseek.input.descriptions == ["Describe what you want to build", "Message or run a task"])
    #expect(deepseek.completion.kind == "lock_gone")
    let minimax = try #require(byID["minimax"])
    #expect(minimax.input.emptyUnreliable)
    #expect(minimax.newChat.buttons.contains("新建任务"))
    let claude = try #require(byID["claude"])
    #expect(!claude.enabled)
    #expect(claude.disabledReason.contains("Organization disabled"))
}

@Test func supportFileOverridesEmbeddedClientsAndABrokenFileFallsBack() throws {
    let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("aistage-clients-\(UUID().uuidString)", isDirectory: true)
    let file = ConfigStore.directoryURL(home: home).appendingPathComponent("clients.json")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let only = """
    {"clients":[{"id":"only","display_name":"Only","bundle_id":"b","app_path":"/Applications/Only.app","enabled":true,"allow_send":false,"supports_workspace":false,"disabled_reason":"","cost":0.1,"speed":0.2,"supports_vision":false,"skills":{"default":0.5},"new_chat":{"menu":[],"buttons":[],"title_contains":""},"input":{"role":"AXTextArea","description":"Message","value_settable":true,"empty_unreliable":false},"send":{"labels":["Send"],"fallback":"return"},"completion":{"kind":"ax_buttons","path":"","idle_buttons":[],"labels":[],"heading":""}}]}
    """
    try only.write(to: file, atomically: true, encoding: .utf8)
    #expect(GuiClientCatalog.bundled(home: home).map(\.id) == ["only"])
    try "not json".write(to: file, atomically: true, encoding: .utf8)
    #expect(GuiClientCatalog.bundled(home: home).contains { $0.id == "antigravity" })
}
