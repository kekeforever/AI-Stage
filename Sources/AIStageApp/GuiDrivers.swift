#if os(macOS)
import AppKit
import Foundation
import AIStageCore

struct GuiAgentSpec {
    var id: String
    var displayName: String
    var bundleIdentifier: String
    var appPath: String
    var inputRole: String
    var inputLabel: String
    var sendLabels: [String]
    /// False keeps the adapter able to locate its input without sending a task.
    var canSend: Bool

    static let antigravity = GuiAgentSpec(
        id: "antigravity",
        displayName: "Antigravity",
        bundleIdentifier: "com.google.GeminiMacOS",
        appPath: "/Applications/Gemini.app",
        inputRole: "AXComboBox",
        inputLabel: "Message input",
        sendLabels: ["Send", "发送"],
        canSend: true
    )

    static let minimax = GuiAgentSpec(
        id: "minimax",
        displayName: "MiniMax Code",
        bundleIdentifier: "com.minimax.agent.cn",
        appPath: "/Applications/MiniMax Code.app",
        inputRole: "AXTextArea",
        inputLabel: "输入消息",
        sendLabels: ["发送消息", "发送"],
        canSend: false
    )

    static func named(_ name: String) -> GuiAgentSpec? {
        switch name {
        case antigravity.id: return antigravity
        case minimax.id: return minimax
        default: return nil
        }
    }
}

struct GuiSendOutcome {
    var found: Bool
    var sent: Bool
    var role: String
    var title: String
    var detail: String
}

enum GuiDriver {
    /// Shows the app, waits for the accessibility tree, and either locates the input or pastes and sends.
    static func perform(
        spec: GuiAgentSpec,
        prompt: String,
        dryRun: Bool,
        stage: StageController?,
        cancelled: @escaping () -> Bool
    ) -> GuiSendOutcome {
        let bundle = spec.bundleIdentifier
        let appPath = spec.appPath
        defer {
            DispatchQueue.main.sync {
                stage?.releaseGuiApp(bundleIdentifier: bundle)
            }
        }
        guard show(bundle: bundle, appPath: appPath, stage: stage) else {
            return GuiSendOutcome(found: false, sent: false, role: "", title: "", detail: "没有打开 \(spec.displayName)")
        }
        guard wait(seconds: 3, cancelled: cancelled) else {
            return GuiSendOutcome(found: false, sent: false, role: "", title: "", detail: "已取消")
        }
        let located = DispatchQueue.main.sync { () -> (pid: pid_t?, match: AxMatch?) in
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
            guard let running else { return (nil, nil) }
            let application = AxTree.application(pid: running.processIdentifier)
            return (running.processIdentifier, AxTree.find(in: application, role: spec.inputRole, label: spec.inputLabel))
        }
        guard let match = located.match else {
            return GuiSendOutcome(
                found: false,
                sent: false,
                role: spec.inputRole,
                title: spec.inputLabel,
                detail: "没找到输入框 \(spec.inputRole)「\(spec.inputLabel)」。应用被隐藏时辅助功能树是空的，需要先显示它。"
            )
        }
        if dryRun {
            return GuiSendOutcome(
                found: true,
                sent: false,
                role: match.role,
                title: match.title,
                detail: "试运行：已找到 \(match.role)「\(match.title)」，没有发送"
            )
        }
        if !spec.canSend {
            return GuiSendOutcome(
                found: true,
                sent: false,
                role: match.role,
                title: match.title,
                detail: "已找到 \(match.role)「\(match.title)」。\(spec.displayName) 的发送留到下一版"
            )
        }
        let pasted = paste(prompt, into: match.element, stage: stage, bundle: bundle)
        guard pasted else {
            return GuiSendOutcome(found: true, sent: false, role: match.role, title: match.title, detail: "粘贴后输入框里没有任务文字，已停止，没有发送")
        }
        let pressed = DispatchQueue.main.sync { () -> Bool in
            guard let pid = located.pid else { return false }
            let application = AxTree.application(pid: pid)
            if let button = AxTree.findButton(in: application, labels: spec.sendLabels), button.enabled {
                AxTree.press(button.element)
                return true
            }
            AxTree.focus(match.element)
            Keystroke.post(Keystroke.returnKey)
            return true
        }
        guard pressed else {
            return GuiSendOutcome(found: true, sent: false, role: match.role, title: match.title, detail: "没能按下发送")
        }
        return GuiSendOutcome(found: true, sent: true, role: match.role, title: match.title, detail: "已发送")
    }

    static func waitUntilIdle(
        home: URL,
        workspace: String,
        timeout: TimeInterval,
        cancelled: @escaping () -> Bool
    ) -> (finished: Bool, detail: String) {
        let baseline = AntigravitySummaryReader.rows(home: home)
        let baselineWrite = AntigravitySummaryReader.newestConversationWrite(home: home)
        let started = Date()
        var sawBusy = false
        var movedAt: Date?
        var lastWrite = baselineWrite
        while Date().timeIntervalSince(started) < timeout {
            if cancelled() { return (false, "已取消") }
            let rows = AntigravitySummaryReader.rows(home: home)
            if rows.contains(where: { !$0.isIdle }) { sawBusy = true }
            let verdict = AntigravitySummaryParser.verdict(
                baseline: baseline,
                current: rows,
                sawBusy: sawBusy,
                workspace: workspace
            )
            if verdict.finished { return (true, "对话已回到空闲") }
            if let write = AntigravitySummaryReader.newestConversationWrite(home: home),
               write > (lastWrite ?? .distantPast) {
                lastWrite = write
                movedAt = Date()
            }
            if let movedAt, Date().timeIntervalSince(movedAt) > 8, rows.isEmpty || rows.allSatisfy(\.isIdle) {
                return (true, "会话文件已停止更新")
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return (false, "等待超时，没有看到对话结束")
    }

    static func replyText(bundle: String, excluding label: String) -> String {
        DispatchQueue.main.sync {
            guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
                return ""
            }
            let application = AxTree.application(pid: running.processIdentifier)
            return AxTree.tailText(in: application, excluding: label)
        }
    }

    private static func show(bundle: String, appPath: String, stage: StageController?) -> Bool {
        let visible = DispatchQueue.main.sync {
            stage?.revealGuiApp(bundleIdentifier: bundle) ?? false
        }
        if visible { return true }
        let semaphore = DispatchSemaphore(value: 0)
        var launched = false
        DispatchQueue.main.async {
            guard let stage else {
                semaphore.signal()
                return
            }
            stage.launchGuiApp(appPath: appPath) { ok in
                launched = ok
                semaphore.signal()
            }
        }
        if semaphore.wait(timeout: .now() + 8) == .timedOut { return false }
        guard launched else { return false }
        return DispatchQueue.main.sync {
            stage?.revealGuiApp(bundleIdentifier: bundle) ?? false
        }
    }

    private static func paste(_ text: String, into element: AXUIElement, stage: StageController?, bundle: String) -> Bool {
        let backup: [NSPasteboardItem] = DispatchQueue.main.sync {
            _ = stage?.revealGuiApp(bundleIdentifier: bundle)
            AxTree.focus(element)
            let items = ClipboardPaste.replaceWith(text)
            Keystroke.post(Keystroke.vKey, flags: .maskCommand)
            return items
        }
        Thread.sleep(forTimeInterval: 0.4)
        return DispatchQueue.main.sync {
            let ok = ClipboardPaste.inserted(text, in: element)
            ClipboardPaste.restore(backup)
            return ok
        }
    }

    private static func wait(seconds: TimeInterval, cancelled: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cancelled() { return false }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return !cancelled()
    }
}

enum AntigravitySummaryReader {
    static func rows(home: URL) -> [AntigravitySummarySnapshot] {
        let database = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: database.path),
              let tableList = ReadOnlySQLite.query(database.path, sql: "SELECT name FROM sqlite_master WHERE type='table'")
        else { return [] }
        for rawName in tableList.split(whereSeparator: \.isNewline) {
            let table = String(rawName).trimmingCharacters(in: .whitespacesAndNewlines)
            guard table.range(of: "^[A-Za-z0-9_]+$", options: .regularExpression) != nil else { continue }
            guard let info = ReadOnlySQLite.query(database.path, sql: "PRAGMA table_info(\(table))") else { continue }
            let columns = Set(info.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                return parts.count > 1 ? String(parts[1]) : nil
            })
            guard columns.contains("status") else { continue }
            func column(_ name: String, fallback: String) -> String {
                columns.contains(name) ? name : fallback
            }
            let select = [
                "status",
                column("not_fully_idle", fallback: "''"),
                column("step_count", fallback: "0"),
                column("last_modified_time", fallback: "''"),
                column("workspace_uris", fallback: "''"),
            ].joined(separator: ", ")
            let order = columns.contains("last_modified_time") ? " ORDER BY last_modified_time DESC" : ""
            guard let raw = ReadOnlySQLite.query(
                database.path,
                sql: "SELECT \(select) FROM \(table)\(order) LIMIT 8"
            ) else { continue }
            return parseRows(raw)
        }
        return []
    }

    static func newestConversationWrite(home: URL) -> Date? {
        let directory = home.appendingPathComponent(".gemini/antigravity/conversations")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return files.compactMap { url in
            try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
    }

    private static func parseRows(_ raw: String) -> [AntigravitySummarySnapshot] {
        raw.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5 else { return nil }
            return AntigravitySummarySnapshot(
                status: parts[0],
                notFullyIdle: AntigravitySummaryParser.parseFlag(parts[1]),
                stepCount: Int(parts[2]) ?? 0,
                lastModified: AntigravitySummaryParser.parseTimestamp(parts[3]),
                workspace: parts[4]
            )
        }
    }
}
#endif
