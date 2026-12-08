import Foundation
import Testing
@testable import AIStageCore

struct AxSearchTests {
    @Test func deepInputInsideAWindowIsFoundPastTheOldDepthCap() {
        let input = AxNode(role: "AXTextArea", detail: "Do anything", editable: true)
        let window = AxNode(role: "AXWindow", title: "ChatGPT", children: [nest(input, levels: 30)])
        let app = AxNode(role: "AXApplication", children: [nest(window, levels: 4)])
        let hit = AxSearch.findInput(in: [app], role: "AXTextArea", labels: ["Do anything", "Work with ChatGPT"])
        #expect(hit?.detail == "Do anything")
        #expect(hit?.depth == 31)
        #expect(AxSearch.maxDepth >= 60)
        #expect(AxSearch.nodeBudget >= 8000)
    }

    @Test func selectorListFallsThroughToTheSecondDescription() {
        let input = AxNode(role: "AXTextArea", detail: "Work with ChatGPT", editable: true)
        let window = AxNode(role: "AXWindow", children: [input])
        let hit = AxSearch.find(in: [window], role: "AXTextArea", labels: ["Do anything", "Work with ChatGPT"])
        #expect(hit?.detail == "Work with ChatGPT")
    }

    @Test func onlyEditableInputIsTheFallback() {
        let field = AxNode(role: "AXTextArea", detail: "composer", editable: true)
        let window = AxNode(role: "AXWindow", children: [field, AxNode(role: "AXButton", title: "Send")])
        let hit = AxSearch.findInput(in: [window], role: "AXTextArea", labels: ["Do anything"])
        #expect(hit?.detail == "composer")
        let second = AxNode(role: "AXTextArea", detail: "other", editable: true)
        let ambiguous = AxNode(role: "AXWindow", children: [field, second])
        #expect(AxSearch.onlyEditableInput(in: [ambiguous], role: "AXTextArea") == nil)
    }

    @Test func modePopupIsSkippedWhenItAlreadyShowsCodex() {
        #expect(AxSearch.shouldSkipMode(title: "", detail: "Switch mode, current mode: Codex", skipWhenContains: "current mode: Codex"))
        #expect(!AxSearch.shouldSkipMode(title: "", detail: "Switch mode, current mode: ChatGPT", skipWhenContains: "current mode: Codex"))
    }

    @Test func emptyNewChatSkipsAnotherNewChatPress() {
        #expect(AxSearch.alreadyEmptyNewChat(
            windowTitle: "Gemini — New chat",
            titleNeedle: "New chat",
            inputValue: "",
            foundInput: true,
            emptyUnreliable: false
        ))
        #expect(!AxSearch.alreadyEmptyNewChat(
            windowTitle: "Gemini — New chat",
            titleNeedle: "New chat",
            inputValue: "hello",
            foundInput: true,
            emptyUnreliable: false
        ))
        #expect(AxSearch.alreadyEmptyNewChat(
            windowTitle: "Chat",
            titleNeedle: "",
            inputValue: "",
            foundInput: true,
            emptyUnreliable: false
        ))
        #expect(!AxSearch.alreadyEmptyNewChat(
            windowTitle: "Chat",
            titleNeedle: "",
            inputValue: "",
            foundInput: true,
            emptyUnreliable: true
        ))
    }

    @Test func zeroWindowsReopenOnceThenWait() {
        #expect(AxSearch.windowPlan(windowCount: 0, didReopen: false, elapsed: 0) == .reopenThenWait)
        #expect(AxSearch.windowPlan(windowCount: 0, didReopen: true, elapsed: 1) == .waiting)
        #expect(AxSearch.windowPlan(windowCount: 0, didReopen: true, elapsed: 5) == .timedOut)
        #expect(AxSearch.windowPlan(windowCount: 1, didReopen: false, elapsed: 0) == .useExisting)
        #expect(AxSearch.reopenWait == 5)
        #expect(AxSearch.confirmWait == 5)
        #expect(AxSearch.inputRetryInterval == 0.4)
        #expect(AxSearch.inputRetryWindow == 8)
    }

    @Test func guiLogSitsNextToTheOrchestratorLog() {
        let home = URL(fileURLWithPath: "/Users/lieast", isDirectory: true)
        #expect(
            OrchestratorCommandResolver.guiLogFileURL(home: home).path
                == "/Users/lieast/Library/Logs/AIStage/gui.log"
        )
    }

    private func nest(_ child: AxNode, levels: Int) -> AxNode {
        var node = child
        for _ in 0..<levels {
            node = AxNode(role: "AXGroup", children: [node])
        }
        return node
    }
}
