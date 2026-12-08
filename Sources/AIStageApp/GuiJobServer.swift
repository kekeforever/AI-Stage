#if os(macOS)
import ApplicationServices
import Foundation
import AIStageCore

enum OrchestratorPaths {
    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIStage", isDirectory: true)
    }

    static var guiConfig: URL { supportDirectory.appendingPathComponent("orchestrator-gui.json") }
    static var token: URL { supportDirectory.appendingPathComponent("orchestrator.token") }
    static var serverInfo: URL { supportDirectory.appendingPathComponent("orchestrator-server.json") }
}

struct OrchestratorGuiTarget: Codable, Equatable {
    var workspace: String
    var bundleIdentifier: String
    var appPath: String
    var allowSend: Bool

    init(workspace: String = "", bundleIdentifier: String = "", appPath: String = "", allowSend: Bool = false) {
        self.workspace = workspace
        self.bundleIdentifier = bundleIdentifier
        self.appPath = appPath
        self.allowSend = allowSend
    }

    private enum CodingKeys: String, CodingKey {
        case workspace, bundleIdentifier, appPath, allowSend
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try container.decodeIfPresent(String.self, forKey: .workspace) ?? ""
        bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier) ?? ""
        appPath = try container.decodeIfPresent(String.self, forKey: .appPath) ?? ""
        allowSend = try container.decodeIfPresent(Bool.self, forKey: .allowSend) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(workspace, forKey: .workspace)
        try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(appPath, forKey: .appPath)
        try container.encode(allowSend, forKey: .allowSend)
    }
}

struct OrchestratorGuiConfig: Codable, Equatable {
    var enabled: Bool
    var targets: [String: OrchestratorGuiTarget]

    static var factory: OrchestratorGuiConfig {
        var targets: [String: OrchestratorGuiTarget] = [:]
        for profile in GuiClientCatalog.bundled() {
            targets[profile.id] = OrchestratorGuiTarget(
                workspace: "",
                bundleIdentifier: profile.bundleId,
                appPath: profile.appPath,
                allowSend: false
            )
        }
        return OrchestratorGuiConfig(enabled: false, targets: targets)
    }

    func target(for id: String) -> OrchestratorGuiTarget {
        if let found = targets[id] { return found }
        let profile = GuiClientCatalog.named(id)
        return OrchestratorGuiTarget(
            workspace: "",
            bundleIdentifier: profile?.bundleId ?? "",
            appPath: profile?.appPath ?? "",
            allowSend: false
        )
    }
}

struct GuiJobSnapshot: Equatable {
    var id: String
    var state: String
    var dryRun: Bool
    var progress: String
    var summary: String
    var error: String?
    var role: String
    var title: String
    var found: Bool

    var json: [String: Any] {
        [
            "id": id,
            "state": state,
            "dry_run": dryRun,
            "progress": progress,
            "summary": summary,
            "error": error ?? NSNull(),
            "located": ["found": found, "role": role, "title": title],
        ]
    }
}

final class GuiJobRecord {
    let id: String
    var state: String
    var dryRun: Bool
    var agent: String
    var workspace: String
    var prompt: String
    var timeout: TimeInterval
    var progress: String
    var summary: String
    var error: String?
    var role: String
    var title: String
    var found: Bool
    var cancelRequested: Bool
    var profile: GuiClientProfile

    init(id: String, agent: String, workspace: String, prompt: String, dryRun: Bool, timeout: TimeInterval, profile: GuiClientProfile) {
        self.id = id
        self.state = "queued"
        self.dryRun = dryRun
        self.agent = agent
        self.workspace = workspace
        self.prompt = prompt
        self.timeout = timeout
        self.progress = "排队中"
        self.summary = ""
        self.role = ""
        self.title = ""
        self.found = false
        self.cancelRequested = false
        self.profile = profile
    }

    var snapshot: GuiJobSnapshot {
        GuiJobSnapshot(
            id: id, state: state, dryRun: dryRun, progress: progress, summary: summary,
            error: error, role: role, title: title, found: found
        )
    }
}

/// Loopback jobs for desktop clients. Each client has its own queue. Focus and the clipboard are global.
final class GuiJobServer {
    static let port: UInt16 = 8766

    weak var stage: StageController?
    private(set) var listening = false
    private let lock = NSLock()
    private let focusLock = NSLock()
    private var records: [String: GuiJobRecord] = [:]
    private var queues: [String: [String]] = [:]
    private var draining: Set<String> = []
    private let http = LoopbackHTTPServer()
    private let configLock = NSLock()

    func start() {
        http.handler = { [weak self] method, path, body in
            self?.handle(method: method, path: path, body: body) ?? (500, Data("{}".utf8))
        }
        do {
            _ = try http.start(port: GuiJobServer.port)
            listening = true
        } catch {
            listening = false
        }
    }

    func stop() {
        http.stop()
        listening = false
    }

    func currentConfig() -> OrchestratorGuiConfig {
        configLock.lock()
        defer { configLock.unlock() }
        return Self.loadConfig()
    }

    func updateConfig(_ config: OrchestratorGuiConfig) {
        configLock.lock()
        defer { configLock.unlock() }
        Self.saveConfig(config)
    }

    func setAllowSend(agent: String, allowed: Bool) {
        var config = currentConfig()
        var target = config.target(for: agent)
        target.allowSend = allowed
        config.targets[agent] = target
        updateConfig(config)
    }

    func snapshot(_ id: String) -> GuiJobSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return records[id]?.snapshot
    }

    @discardableResult
    func enqueue(profile: GuiClientProfile, workspace: String, prompt: String, dryRun: Bool, timeout: TimeInterval, id: String? = nil) -> GuiJobSnapshot {
        let record = GuiJobRecord(
            id: id ?? "job_\(UUID().uuidString.prefix(8))",
            agent: profile.id,
            workspace: workspace,
            prompt: prompt,
            dryRun: dryRun,
            timeout: timeout,
            profile: profile
        )
        lock.lock()
        records[record.id] = record
        queues[profile.id, default: []].append(record.id)
        let start = draining.insert(profile.id).inserted
        let snap = record.snapshot
        lock.unlock()
        if start {
            DispatchQueue.global().async { [weak self] in self?.drain(profile.id) }
        }
        return snap
    }

    func cancel(_ id: String) {
        lock.lock()
        if let record = records[id] {
            record.cancelRequested = true
            if record.state == "queued" {
                record.state = "cancelled"
                record.progress = "已取消"
            }
        }
        lock.unlock()
    }

    private func drain(_ agent: String) {
        while true {
            lock.lock()
            guard var pending = queues[agent], !pending.isEmpty else {
                queues[agent] = nil
                draining.remove(agent)
                lock.unlock()
                return
            }
            let id = pending.removeFirst()
            queues[agent] = pending
            let record = records[id]
            let skip = record?.cancelRequested == true
            if skip {
                record?.state = "cancelled"
                record?.progress = "已取消"
            } else {
                record?.state = "running"
                record?.progress = "开始"
            }
            lock.unlock()
            if skip { continue }
            guard let record else { continue }
            run(record)
        }
    }

    private func run(_ record: GuiJobRecord) {
        let config = currentConfig()
        if !record.dryRun && !config.target(for: record.agent).allowSend {
            finish(record, state: "disabled", progress: "未允许", error: "还没允许向 \(record.profile.displayName) 发送")
            return
        }
        if !AXIsProcessTrusted() {
            finish(record, state: "failed", progress: "没有辅助功能权限", error: "没有辅助功能权限。重新安装 AI Stage 后要在系统设置里再授权一次。")
            return
        }
        progress(record, "正在打开 \(record.profile.displayName) 的新对话")
        focusLock.lock()
        let outcome = GuiDriver.openAndSend(
            profile: record.profile,
            prompt: record.prompt,
            project: record.workspace,
            dryRun: record.dryRun,
            stage: stage,
            cancelled: { [weak self] in self?.isCancelled(record.id) ?? true }
        )
        if !outcome.sent {
            GuiDriver.restore(bundle: record.profile.bundleId, wasHidden: outcome.wasHidden, stage: stage)
        }
        focusLock.unlock()
        lock.lock()
        record.found = outcome.found
        record.role = outcome.role
        record.title = outcome.title
        lock.unlock()
        if !outcome.sent {
            let state = outcome.found && record.dryRun ? "finished" : "failed"
            finish(record, state: state, progress: outcome.detail, summary: outcome.detail, error: outcome.found && record.dryRun ? nil : outcome.detail)
            return
        }
        progress(record, "已发送，正在等它做完")
        let wait = GuiDriver.waitForCompletion(
            profile: record.profile,
            project: record.workspace,
            wasHidden: outcome.wasHidden,
            timeout: record.timeout,
            stage: stage,
            cancelled: { [weak self] in self?.isCancelled(record.id) ?? true },
            withFocus: { [weak self] body in
                self?.focusLock.lock()
                let value = body()
                self?.focusLock.unlock()
                return value
            }
        )
        focusLock.lock()
        let reply = wait.finished ? GuiDriver.readReply(profile: record.profile, stage: stage) : ""
        GuiDriver.restore(bundle: record.profile.bundleId, wasHidden: outcome.wasHidden, stage: stage)
        focusLock.unlock()
        if isCancelled(record.id) {
            finish(record, state: "cancelled", progress: "已取消", error: "已取消")
            return
        }
        if !wait.finished {
            finish(record, state: "timeout", progress: wait.detail, error: wait.detail)
            return
        }
        let summary = reply.isEmpty ? "已完成，但没有从界面读到回复正文" : reply
        finish(record, state: "finished", progress: wait.detail, summary: summary, error: nil)
    }

    private func isCancelled(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return records[id]?.cancelRequested == true
    }

    private func progress(_ record: GuiJobRecord, _ text: String) {
        lock.lock()
        record.progress = text
        lock.unlock()
    }

    private func finish(_ record: GuiJobRecord, state: String, progress: String, summary: String = "", error: String? = nil) {
        lock.lock()
        record.state = state
        record.progress = progress
        if !summary.isEmpty { record.summary = summary }
        record.error = error
        lock.unlock()
    }

    private func handle(method: String, path: String, body: Data) -> (Int, Data) {
        let parts = path.split(separator: "?").first.map { String($0) } ?? path
        let bits = parts.split(separator: "/").map(String.init)
        if method == "GET" && parts == "/health" {
            return json(200, ["ok": true, "listening": true])
        }
        if method == "GET" && parts == "/gui/config" {
            return json(200, configJSON(currentConfig()))
        }
        if method == "GET" && parts == "/gui/clients" {
            return json(200, ["clients": clientSnapshots()])
        }
        if method == "POST" && parts == "/gui/jobs" {
            return acceptJob(body)
        }
        if bits.count >= 3 && bits[0] == "gui" && bits[1] == "jobs" {
            let id = bits[2]
            if method == "GET" && bits.count == 3 {
                guard let snap = snapshot(id) else { return json(404, ["error": "没有这个任务"]) }
                return json(200, snap.json)
            }
            if method == "POST" && bits.count == 4 && bits[3] == "cancel" {
                cancel(id)
                return json(200, snapshot(id)?.json ?? ["id": id, "state": "cancelled"])
            }
        }
        return json(404, ["error": "没有这个地址"])
    }

    private func acceptJob(_ body: Data) -> (Int, Data) {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return json(400, ["error": "请求不是 JSON"])
        }
        let agent = (object["agent"] as? String) ?? ""
        let workspace = (object["workspace"] as? String) ?? ""
        let prompt = (object["prompt"] as? String) ?? ""
        let dryRun = (object["dry_run"] as? NSNumber)?.boolValue ?? false
        let timeout = (object["timeout_s"] as? NSNumber)?.doubleValue ?? 600
        let id = (object["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let profile = profile(from: object, agent: agent) else {
            return json(400, ["error": "未知的客户端"])
        }
        if !dryRun && !currentConfig().target(for: agent).allowSend {
            return json(403, ["error": "还没允许向 \(profile.displayName) 发送", "state": "disabled"])
        }
        let snap = enqueue(profile: profile, workspace: workspace, prompt: prompt, dryRun: dryRun, timeout: max(30, timeout), id: id)
        return json(200, snap.json)
    }

    private func profile(from object: [String: Any], agent: String) -> GuiClientProfile? {
        if let raw = object["profile"] as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: ["clients": [raw]]),
           let loaded = try? GuiClientCatalog.load(from: data).first {
            return loaded
        }
        return GuiClientCatalog.named(agent)
    }

    private func clientSnapshots() -> [[String: Any]] {
        let trusted = AXIsProcessTrusted()
        lock.lock()
        let running = draining
        lock.unlock()
        return GuiClientCatalog.bundled().map { profile in
            let target = currentConfig().target(for: profile.id)
            let installed = FileManager.default.fileExists(atPath: profile.appPath)
            return [
                "id": profile.id,
                "installed": installed,
                "trusted": trusted,
                "allow_send": target.allowSend,
                "running": running.contains(profile.id),
            ]
        }
    }

    private func configJSON(_ config: OrchestratorGuiConfig) -> [String: Any] {
        var targets: [String: Any] = [:]
        for (key, value) in config.targets {
            targets[key] = [
                "workspace": value.workspace,
                "bundleIdentifier": value.bundleIdentifier,
                "appPath": value.appPath,
                "allowSend": value.allowSend,
            ]
        }
        return ["enabled": config.enabled, "targets": targets]
    }

    private func json(_ status: Int, _ object: [String: Any]) -> (Int, Data) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return (status, data)
    }

    private static func loadConfig() -> OrchestratorGuiConfig {
        guard let data = try? Data(contentsOf: OrchestratorPaths.guiConfig),
              let config = try? JSONDecoder().decode(OrchestratorGuiConfig.self, from: data)
        else { return .factory }
        var merged = OrchestratorGuiConfig.factory
        merged.enabled = config.enabled
        for (key, value) in config.targets {
            merged.targets[key] = value
        }
        return merged
    }

    private static func saveConfig(_ config: OrchestratorGuiConfig) {
        let directory = OrchestratorPaths.supportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: OrchestratorPaths.guiConfig, options: .atomic)
    }
}
#endif
