#if os(macOS)
import AppKit
import ApplicationServices
import Foundation
import AIStageCore

struct GuiSendOutcome {
    var found: Bool
    var sent: Bool
    var role: String
    var title: String
    var detail: String
    var wasHidden: Bool
}

enum GuiStepLog {
    static func write(_ step: String) {
        let line = step.replacingOccurrences(of: "\n", with: " ")
        let url = OrchestratorCommandResolver.guiLogFileURL(home: FileManager.default.homeDirectoryForCurrentUser)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            _ = handle.seekToEndOfFile()
            let stamp = ISO8601DateFormatter().string(from: Date())
            if let data = "\(stamp) \(line)\n".data(using: .utf8) {
                handle.write(data)
            }
        } catch {
            return
        }
    }
}

enum GuiDriver {
    /// Unhide, open a new chat, paste, and send. The caller restores visibility after the reply is read.
    static func openAndSend(
        profile: GuiClientProfile,
        prompt: String,
        project: String,
        dryRun: Bool,
        stage: StageController?,
        cancelled: @escaping () -> Bool
    ) -> GuiSendOutcome {
        let bundle = profile.bundleId
        let wasHidden = DispatchQueue.main.sync { stage?.guiWasHidden(bundleIdentifier: bundle) ?? true }
        guard show(bundle: bundle, appPath: profile.appPath, stage: stage) else {
            GuiStepLog.write("unhide failed \(profile.id)")
            return GuiSendOutcome(found: false, sent: false, role: "", title: "", detail: "没有打开 \(profile.displayName)", wasHidden: wasHidden)
        }
        guard wait(seconds: 3, cancelled: cancelled) else {
            restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
            return GuiSendOutcome(found: false, sent: false, role: "", title: "", detail: "已取消", wasHidden: wasHidden)
        }
        let windowCount = DispatchQueue.main.sync { () -> Int in
            guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return 0 }
            return AxTree.windows(in: AxTree.application(pid: running.processIdentifier)).count
        }
        GuiStepLog.write("unhide \(profile.id) windows=\(windowCount)")
        if AxSearch.windowPlan(windowCount: windowCount, didReopen: false, elapsed: 0) == .reopenThenWait {
            GuiStepLog.write("reopen \(profile.id)")
            _ = reopen(appPath: profile.appPath, stage: stage)
            let started = Date()
            while Date().timeIntervalSince(started) < AxSearch.reopenWait {
                if cancelled() { break }
                let count = DispatchQueue.main.sync { () -> Int in
                    guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return 0 }
                    return AxTree.windows(in: AxTree.application(pid: running.processIdentifier)).count
                }
                let plan = AxSearch.windowPlan(windowCount: count, didReopen: true, elapsed: Date().timeIntervalSince(started))
                GuiStepLog.write("reopen \(profile.id) windows=\(count)")
                if plan == .useExisting || plan == .timedOut { break }
                Thread.sleep(forTimeInterval: AxSearch.inputRetryInterval)
            }
        }
        let prepared = DispatchQueue.main.sync { () -> (pid: pid_t?, skipped: Bool) in
            guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else {
                return (nil, false)
            }
            let application = AxTree.application(pid: running.processIdentifier)
            let preview = AxTree.findInput(in: application, role: profile.input.role, labels: profile.input.descriptions)
            let skip = dryRun && AxSearch.alreadyEmptyNewChat(
                windowTitle: AxTree.windowTitle(in: application),
                titleNeedle: profile.newChat.titleContains,
                inputValue: preview?.value,
                foundInput: preview != nil,
                emptyUnreliable: profile.input.emptyUnreliable
            )
            return (running.processIdentifier, skip)
        }
        guard let pid = prepared.pid else {
            restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
            return GuiSendOutcome(found: false, sent: false, role: "", title: "", detail: "应用没有留在前台", wasHidden: wasHidden)
        }
        if prepared.skipped {
            GuiStepLog.write("new-chat skipped \(profile.id) already empty")
        } else {
            let pressed = DispatchQueue.main.sync { () -> Bool in
                let application = AxTree.application(pid: pid)
                return openNewChat(application, profile: profile, project: project)
            }
            GuiStepLog.write(pressed ? "new-chat pressed \(profile.id)" : "new-chat failed \(profile.id)")
            guard pressed else {
                restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
                return GuiSendOutcome(found: false, sent: false, role: "", title: "", detail: "没能打开新对话，已停止，没有粘贴", wasHidden: wasHidden)
            }
            let confirmed = pollConfirmation(pid: pid, profile: profile, cancelled: cancelled)
            GuiStepLog.write(confirmed ? "new-chat confirmed \(profile.id)" : "new-chat unconfirmed \(profile.id)")
            guard confirmed else {
                restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
                return GuiSendOutcome(found: false, sent: false, role: "", title: "", detail: "新对话没有确认成功，已停止，没有粘贴", wasHidden: wasHidden)
            }
        }
        DispatchQueue.main.sync {
            let application = AxTree.application(pid: pid)
            if let mode = profile.mode {
                selectMode(application, mode, client: profile.id)
            }
        }
        let located = pollInput(pid: pid, profile: profile, cancelled: cancelled)
        if let located {
            GuiStepLog.write("input found \(profile.id) depth=\(located.depth) role=\(located.role)")
        } else {
            GuiStepLog.write("input missing \(profile.id)")
        }
        guard let match = located else {
            restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
            return GuiSendOutcome(
                found: false,
                sent: false,
                role: profile.input.role,
                title: profile.input.description,
                detail: "没找到输入框 \(profile.input.role)「\(profile.input.descriptions.joined(separator: " / "))」",
                wasHidden: wasHidden
            )
        }
        if dryRun {
            GuiStepLog.write("dry-run \(profile.id) no paste")
            restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
            return GuiSendOutcome(
                found: true,
                sent: false,
                role: match.role,
                title: match.title,
                detail: "试运行：已找到 \(match.role)「\(match.title)」，没有发送",
                wasHidden: wasHidden
            )
        }
        let pasted = paste(prompt, into: match.element, profile: profile, stage: stage, bundle: bundle, pid: pid)
        GuiStepLog.write(pasted ? "paste \(profile.id)" : "paste failed \(profile.id)")
        guard pasted else {
            restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
            return GuiSendOutcome(found: true, sent: false, role: match.role, title: match.title, detail: "粘贴后输入框里没有任务文字，已停止，没有发送", wasHidden: wasHidden)
        }
        let pressed = waitForSend(pid: pid, profile: profile, input: match.element, cancelled: cancelled)
        GuiStepLog.write(pressed ? "send \(profile.id)" : "send failed \(profile.id)")
        guard pressed else {
            restore(bundle: bundle, wasHidden: wasHidden, stage: stage)
            return GuiSendOutcome(found: true, sent: false, role: match.role, title: match.title, detail: "没能按下发送", wasHidden: wasHidden)
        }
        return GuiSendOutcome(found: true, sent: true, role: match.role, title: match.title, detail: "已发送", wasHidden: wasHidden)
    }

    static func waitForCompletion(
        profile: GuiClientProfile,
        project: String,
        wasHidden: Bool,
        timeout: TimeInterval,
        stage: StageController?,
        cancelled: @escaping () -> Bool,
        withFocus: @escaping (@escaping () -> Bool) -> Bool
    ) -> (finished: Bool, detail: String) {
        let outcome: (Bool, String)
        switch profile.completion.kind {
        case "ax_buttons":
            let waited = waitForButtons(profile: profile, wasHidden: wasHidden, timeout: timeout, stage: stage, cancelled: cancelled, withFocus: withFocus)
            outcome = (waited.finished, waited.detail)
        case "lock_gone":
            let waited = waitForLock(profile: profile, timeout: timeout, cancelled: cancelled)
            outcome = (waited.finished, waited.detail)
        case "minimax_sqlite":
            let waited = waitForSQLiteStatus(profile: profile, timeout: timeout, cancelled: cancelled)
            outcome = (waited.finished, waited.detail)
        default:
            let waited = waitUntilIdle(home: homeDirectory(), workspace: project, timeout: timeout, cancelled: cancelled)
            outcome = (waited.finished, waited.detail)
        }
        GuiStepLog.write("completion \(profile.id) \(outcome.1)")
        return (finished: outcome.0, detail: outcome.1)
    }

    static func readReply(profile: GuiClientProfile, stage: StageController?) -> String {
        DispatchQueue.main.sync {
            _ = stage?.revealGuiApp(bundleIdentifier: profile.bundleId)
            guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: profile.bundleId).first else {
                return ""
            }
            let application = AxTree.application(pid: running.processIdentifier)
            if !profile.completion.heading.isEmpty,
               let heading = AxTree.find(in: application, role: "AXHeading", label: profile.completion.heading) {
                let tail = AxTree.tailText(in: application, excluding: profile.input.description)
                if !tail.isEmpty { return tail }
                return heading.title
            }
            return AxTree.tailText(in: application, excluding: profile.input.description)
        }
    }

    static func restore(bundle: String, wasHidden: Bool, stage: StageController?) {
        DispatchQueue.main.sync {
            stage?.restoreGuiApp(bundleIdentifier: bundle, wasHidden: wasHidden)
        }
    }

    private static func openNewChat(_ application: AXUIElement, profile: GuiClientProfile, project: String) -> Bool {
        if !project.isEmpty && profile.supportsWorkspace {
            let projectButtons = profile.newChat.buttons.filter {
                $0.localizedCaseInsensitiveContains("project") || $0.contains("项目")
            }
            if let button = AxTree.findButton(in: application, labels: projectButtons) {
                AxTree.press(button.element)
                return true
            }
        }
        if profile.newChat.menu.count >= 2, pressMenu(application, path: profile.newChat.menu) {
            return true
        }
        if let button = AxTree.findButton(in: application, labels: profile.newChat.buttons) {
            AxTree.press(button.element)
            return true
        }
        return false
    }

    private static func pressMenu(_ application: AXUIElement, path: [String]) -> Bool {
        guard let menuBar = AxTree.find(in: application, role: "AXMenuBar", label: "") else { return false }
        guard let top = AxTree.find(in: menuBar.element, role: "AXMenuBarItem", label: path[0]) else { return false }
        AxTree.press(top.element)
        Thread.sleep(forTimeInterval: 0.2)
        let refreshed = AxTree.application(pid: pidOf(application) ?? 0)
        let root = pidOf(application) == nil ? application : refreshed
        guard let item = AxTree.find(in: root, role: "AXMenuItem", label: path[1]) else { return false }
        AxTree.press(item.element)
        return true
    }

    private static func pidOf(_ application: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(application, &pid) == .success else { return nil }
        return pid
    }

    private static func verifyNewChat(_ application: AXUIElement, profile: GuiClientProfile) -> Bool {
        let needle = profile.newChat.titleContains.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return true }
        let title = AxTree.windowTitle(in: application)
        return title.localizedCaseInsensitiveContains(needle)
    }

    private static func selectMode(_ application: AXUIElement, _ mode: GuiModeSpec, client: String) {
        guard let popup = AxTree.find(in: application, role: "AXPopUpButton", label: mode.popupDescription) else { return }
        if AxSearch.shouldSkipMode(title: popup.title, detail: popup.detail, skipWhenContains: mode.skipWhenContains) {
            GuiStepLog.write("mode skipped \(client)")
            return
        }
        AxTree.press(popup.element)
        Thread.sleep(forTimeInterval: 0.25)
        if let option = AxTree.find(in: application, role: "AXMenuItem", label: mode.option) {
            AxTree.press(option.element)
            GuiStepLog.write("mode selected \(client)")
        }
    }

    private static func pollConfirmation(pid: pid_t, profile: GuiClientProfile, cancelled: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(AxSearch.confirmWait)
        while Date() < deadline {
            if cancelled() { return false }
            let ok = DispatchQueue.main.sync {
                verifyNewChat(AxTree.application(pid: pid), profile: profile)
            }
            if ok { return true }
            Thread.sleep(forTimeInterval: AxSearch.inputRetryInterval)
        }
        return false
    }

    private static func pollInput(pid: pid_t, profile: GuiClientProfile, cancelled: @escaping () -> Bool) -> AxMatch? {
        let deadline = Date().addingTimeInterval(AxSearch.inputRetryWindow)
        while Date() < deadline {
            if cancelled() { return nil }
            let match = DispatchQueue.main.sync {
                AxTree.findInput(
                    in: AxTree.application(pid: pid),
                    role: profile.input.role,
                    labels: profile.input.descriptions
                )
            }
            if let match { return match }
            Thread.sleep(forTimeInterval: AxSearch.inputRetryInterval)
        }
        return nil
    }

    private static func reopen(appPath: String, stage: StageController?) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        var launched = false
        DispatchQueue.main.async {
            guard let stage else {
                semaphore.signal()
                return
            }
            stage.launchGuiApp(appPath: appPath, background: true) { ok in
                launched = ok
                semaphore.signal()
            }
        }
        if semaphore.wait(timeout: .now() + 8) == .timedOut { return false }
        return launched
    }

    private static func paste(
        _ text: String,
        into element: AXUIElement,
        profile: GuiClientProfile,
        stage: StageController?,
        bundle: String,
        pid: pid_t
    ) -> Bool {
        let backup: [NSPasteboardItem] = DispatchQueue.main.sync {
            _ = stage?.revealGuiApp(bundleIdentifier: bundle)
            AxTree.focus(element)
            if profile.input.valueSettable {
                _ = AxTree.setValue(element, text)
            }
            let items = ClipboardPaste.replaceWith(text)
            Keystroke.post(Keystroke.vKey, flags: .maskCommand)
            return items
        }
        Thread.sleep(forTimeInterval: 0.45)
        return DispatchQueue.main.sync {
            let inserted = ClipboardPaste.inserted(text, in: element)
            let enabled = AxTree.findButton(in: AxTree.application(pid: pid), labels: profile.send.labels)?.enabled == true
            ClipboardPaste.restore(backup)
            if inserted { return true }
            return profile.input.emptyUnreliable && enabled
        }
    }

    private static func waitForSend(pid: pid_t, profile: GuiClientProfile, input: AXUIElement, cancelled: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if cancelled() { return false }
            let pressed = DispatchQueue.main.sync { () -> Bool in
                let application = AxTree.application(pid: pid)
                if let button = AxTree.findButton(in: application, labels: profile.send.labels), button.enabled {
                    AxTree.press(button.element)
                    return true
                }
                return false
            }
            if pressed { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        guard profile.send.fallback == "return" else { return false }
        DispatchQueue.main.sync {
            AxTree.focus(input)
            Keystroke.post(Keystroke.returnKey)
        }
        return true
    }

    private static func waitForButtons(
        profile: GuiClientProfile,
        wasHidden: Bool,
        timeout: TimeInterval,
        stage: StageController?,
        cancelled: @escaping () -> Bool,
        withFocus: @escaping (@escaping () -> Bool) -> Bool
    ) -> (finished: Bool, detail: String) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cancelled() { return (false, "已取消") }
            let ready = withFocus {
                DispatchQueue.main.sync {
                    _ = stage?.revealGuiApp(bundleIdentifier: profile.bundleId)
                    guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: profile.bundleId).first else {
                        return false
                    }
                    let application = AxTree.application(pid: running.processIdentifier)
                    if !profile.completion.heading.isEmpty,
                       AxTree.find(in: application, role: "AXHeading", label: profile.completion.heading) != nil {
                        return true
                    }
                    return AxTree.findButton(in: application, labels: profile.completion.labels) != nil
                }
            }
            if ready { return (true, "回复按钮已经出现") }
            if wasHidden {
                restore(bundle: profile.bundleId, wasHidden: true, stage: stage)
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return (false, "等待超时，没有看到回复结束")
    }

    private static func waitForLock(profile: GuiClientProfile, timeout: TimeInterval, cancelled: @escaping () -> Bool) -> (finished: Bool, detail: String) {
        let root = expanded(profile.completion.path)
        let baseline = Set(lockFiles(under: root))
        let deadline = Date().addingTimeInterval(timeout)
        var seen: Set<String> = []
        while Date() < deadline {
            if cancelled() { return (false, "已取消") }
            let now = Set(lockFiles(under: root))
            let fresh = now.subtracting(baseline)
            if !fresh.isEmpty { seen.formUnion(fresh) }
            if !seen.isEmpty && seen.isDisjoint(with: now) {
                return (true, "会话锁已经释放")
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return (false, "等待超时，会话锁没有结束")
    }

    private static func waitForSQLiteStatus(profile: GuiClientProfile, timeout: TimeInterval, cancelled: @escaping () -> Bool) -> (finished: Bool, detail: String) {
        let path = expanded(profile.completion.path).path
        let baseline = ReadOnlySQLite.query(path, sql: "SELECT status FROM local_runtime_sessions ORDER BY rowid DESC LIMIT 1") ?? ""
        let deadline = Date().addingTimeInterval(timeout)
        var sawChange = false
        while Date() < deadline {
            if cancelled() { return (false, "已取消") }
            let current = ReadOnlySQLite.query(path, sql: "SELECT status FROM local_runtime_sessions ORDER BY rowid DESC LIMIT 1") ?? ""
            if current != baseline { sawChange = true }
            if sawChange && isIdleStatus(current) { return (true, "会话已经空闲") }
            Thread.sleep(forTimeInterval: 1)
        }
        return (false, "等待超时，没有看到会话结束")
    }

    private static func isIdleStatus(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["idle", "completed", "complete", "done", "finished", "stopped", "success", "succeeded"].contains(text)
    }

    private static func lockFiles(under root: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var found: [String] = []
        for case let url as URL in enumerator where url.lastPathComponent == "session.lock" {
            found.append(url.path)
            if found.count > 200 { break }
        }
        return found
    }

    private static func expanded(_ path: String) -> URL {
        let text = (path as NSString).expandingTildeInPath
        if text.isEmpty { return homeDirectory() }
        return URL(fileURLWithPath: text)
    }

    private static func homeDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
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

    private static func wait(seconds: TimeInterval, cancelled: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cancelled() { return false }
            Thread.sleep(forTimeInterval: 0.2)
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
