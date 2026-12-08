import Foundation
import Testing
@testable import AIStageCore

@Test func bundledClientProfilesMatchTheDesktopRecon() throws {
    let clients = GuiClientCatalog.bundled()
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
    #expect(codex.input.description == "Work with ChatGPT")
    #expect(codex.completion.labels.contains("Copy"))
    let deepseek = try #require(byID["deepseek"])
    #expect(deepseek.newChat.buttons == ["New session"])
    #expect(deepseek.completion.kind == "lock_gone")
    let minimax = try #require(byID["minimax"])
    #expect(minimax.input.emptyUnreliable)
    #expect(minimax.newChat.buttons.contains("新建任务"))
    let claude = try #require(byID["claude"])
    #expect(!claude.enabled)
    #expect(claude.disabledReason.contains("Organization disabled"))
}
