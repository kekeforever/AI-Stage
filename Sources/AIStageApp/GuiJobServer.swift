#if os(macOS)
import ApplicationServices
import Darwin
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
}

struct OrchestratorGuiConfig: Codable, Equatable {
    var enabled: Bool
    var targets: [String: OrchestratorGuiTarget]

    static var factory: OrchestratorGuiConfig {
        OrchestratorGuiConfig(
            enabled: false,
            targets: [
                GuiAgentSpec.antigravity.id: OrchestratorGuiTarget(
                    workspace: "",
                    bundleIdentifier: GuiAgentSpec.antigravity.bundleIdentifier,
                    appPath: GuiAgentSpec.antigravity.appPath
                ),
                GuiAgentSpec.minimax.id: OrchestratorGuiTarget(
                    workspace: "",
                    bundleIdentifier: GuiAgentSpec.minimax.bundleIdentifier,
                    appPath: GuiAgentSpec.minimax.appPath
                ),
            ]
        )
    }

    func target(for spec: GuiAgentSpec) -> OrchestratorGuiTarget {
        targets[spec.id] ?? OrchestratorGuiTarget(
            workspace: "",
            bundleIdentifier: spec.bundleIdentifier,
            appPath: spec.appPath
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
            "located": [
                "found": found,
                "role": role,
                "title": title,
            ],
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

    init(id: String, agent: String, workspace: String, prompt: String, dryRun: Bool, timeout: TimeInterval) {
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
    }

    var snapshot: GuiJobSnapshot {
        GuiJobSnapshot(
            id: id,
            state: state,
            dryRun: dryRun,
            progress: progress,
            summary: summary,
            error: error,
            role: role,
            title: title,
            found: found
        )
    }
}

/// Accepts GUI jobs on 127.0.0.1 and runs them one at a time.
final class GuiJobServer {
    static let port: UInt16 = 8766

    weak var stage: StageController?
    private(set) var listening = false
    private let lock = NSLock()
    private var records: [String: GuiJobRecord] = [:]
    private var queue: [String] = []
    private var draining = false
    private let worker = DispatchQueue(label: "ai-stage.gui-jobs")
    private let http = LoopbackHTTPServer()
    private let configLock = NSLock()

    func start() {
        http.handler = { [weak self] method, path, body in
            self?.handle(method: method, path: path, body: body) ?? (500, Data("{}".utf8))
        }
        do {
            try http.start(port: GuiJobServer.port)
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

    func snapshot(_ id: String) -> GuiJobSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return records[id]?.snapshot
    }

    @discardableResult
    func enqueue(agent: String, workspace: String, prompt: String, dryRun: Bool, timeout: TimeInterval, id: String? = nil) -> GuiJobSnapshot {
        let record = GuiJobRecord(
            id: id ?? "job_\(UUID().uuidString.prefix(8))",
            agent: agent,
            workspace: workspace,
            prompt: prompt,
            dryRun: dryRun,
            timeout: timeout
        )
        lock.lock()
        records[record.id] = record
        queue.append(record.id)
        let start = !draining
        draining = true
        let snap = record.snapshot
        lock.unlock()
        if start {
            worker.async { [weak self] in self?.drain() }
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

    private func drain() {
        while true {
            lock.lock()
            guard let id = queue.first else {
                draining = false
                lock.unlock()
                return
            }
            queue.removeFirst()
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
        guard var spec = GuiAgentSpec.named(record.agent) else {
            finish(record, state: "failed", progress: "失败", error: "没有这个图形适配器")
            return
        }
        let target = config.target(for: spec)
        if !target.bundleIdentifier.isEmpty { spec.bundleIdentifier = target.bundleIdentifier }
        if !target.appPath.isEmpty { spec.appPath = target.appPath }
        if !record.dryRun {
            if !spec.canSend {
                finish(record, state: "disabled", progress: "未启用", error: "\(spec.displayName) 的发送留到下一版")
                return
            }
            let allowed = config.enabled && GuiWorkspaceGuard.allowsSend(
                configuredRoot: target.workspace,
                jobWorkspace: record.workspace
            )
            if !allowed {
                finish(record, state: "disabled", progress: "未启用", error: "图形发送未启用，或任务目录不在配置的工作区里")
                return
            }
        }
        if !AXIsProcessTrusted() {
            finish(record, state: "failed", progress: "没有辅助功能权限", error: "没有辅助功能权限。重新安装 AI Stage 后要在系统设置里再授权一次。")
            return
        }
        progress(record, "正在显示 \(spec.displayName)")
        let outcome = GuiDriver.perform(
            spec: spec,
            prompt: record.prompt,
            dryRun: record.dryRun,
            stage: stage,
            cancelled: { [weak self] in self?.isCancelled(record.id) ?? true }
        )
        lock.lock()
        record.found = outcome.found
        record.role = outcome.role
        record.title = outcome.title
        lock.unlock()
        if record.dryRun || !outcome.sent {
            let state = outcome.found && record.dryRun ? "finished" : "failed"
            finish(record, state: state, progress: outcome.detail, summary: outcome.detail, error: outcome.sent || outcome.found && record.dryRun ? nil : outcome.detail)
            return
        }
        progress(record, "已发送，正在等它做完")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let wait = GuiDriver.waitUntilIdle(
            home: home,
            workspace: record.workspace,
            timeout: record.timeout,
            cancelled: { [weak self] in self?.isCancelled(record.id) ?? true }
        )
        if isCancelled(record.id) {
            finish(record, state: "cancelled", progress: "已取消", error: "已取消")
            return
        }
        if !wait.finished {
            finish(record, state: "timeout", progress: wait.detail, error: wait.detail)
            return
        }
        let reply = GuiDriver.replyText(bundle: spec.bundleIdentifier, excluding: spec.inputLabel)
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
        guard GuiAgentSpec.named(agent) != nil else {
            return json(400, ["error": "未知的图形适配器"])
        }
        if !dryRun {
            let config = currentConfig()
            let spec = GuiAgentSpec.named(agent)!
            if !spec.canSend {
                return json(409, ["error": "\(spec.displayName) 的发送留到下一版", "state": "disabled"])
            }
            let root = config.target(for: spec).workspace
            if !config.enabled || !GuiWorkspaceGuard.allowsSend(configuredRoot: root, jobWorkspace: workspace) {
                return json(403, ["error": "图形发送未启用，或任务目录不在配置的工作区里", "state": "disabled"])
            }
        }
        let snap = enqueue(agent: agent, workspace: workspace, prompt: prompt, dryRun: dryRun, timeout: max(30, timeout), id: id)
        return json(200, snap.json)
    }

    private func configJSON(_ config: OrchestratorGuiConfig) -> [String: Any] {
        var targets: [String: Any] = [:]
        for (key, value) in config.targets {
            targets[key] = [
                "workspace": value.workspace,
                "bundleIdentifier": value.bundleIdentifier,
                "appPath": value.appPath,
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

final class LoopbackHTTPServer {
    var handler: ((String, String, Data) -> (Int, Data))?
    private let queue = DispatchQueue(label: "ai-stage.gui-http")
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?

    func start(port: UInt16) throws {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { throw CocoaError(.fileWriteUnknown) }
        var reuse: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let converted = withUnsafeMutablePointer(to: &addr.sin_addr) { pointer in
            inet_pton(AF_INET, "127.0.0.1", pointer)
        }
        guard converted == 1 else {
            Darwin.close(sock)
            throw CocoaError(.fileWriteUnknown)
        }
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                Darwin.bind(sock, rebound, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(sock, 16) == 0 else {
            Darwin.close(sock)
            throw CocoaError(.fileWriteUnknown)
        }
        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)
        listenFD = sock
        let source = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPending()
        }
        source.setCancelHandler {
            Darwin.close(sock)
        }
        self.source = source
        source.resume()
    }

    func stop() {
        let current = listenFD
        listenFD = -1
        if current >= 0 {
            Darwin.shutdown(current, SHUT_RDWR)
        }
        source?.cancel()
        source = nil
    }

    private func acceptPending() {
        while listenFD >= 0 {
            var addr = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                    Darwin.accept(self.listenFD, rebound, &length)
                }
            }
            if client < 0 { return }
            var nosig: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            serve(client)
        }
    }

    private func serve(_ client: Int32) {
        defer { Darwin.close(client) }
        guard let request = readRequest(client), let handler else {
            writeAll(client, response(400, Data("{}".utf8)))
            return
        }
        let (status, body) = handler(request.method, request.path, request.body)
        writeAll(client, response(status, body))
    }

    private func readRequest(_ client: Int32) -> (method: String, path: String, body: Data)? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while buffer.count < 1_000_000 {
            let count = Darwin.read(client, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(contentsOf: chunk.prefix(count))
            guard let marker = buffer.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let headerData = buffer.subdata(in: 0..<marker.lowerBound)
            guard let header = String(data: headerData, encoding: .utf8) else { return nil }
            let length = contentLength(header)
            var body = buffer.subdata(in: marker.upperBound..<buffer.endIndex)
            while body.count < length && body.count < 1_000_000 {
                let more = Darwin.read(client, &chunk, chunk.count)
                if more <= 0 { break }
                body.append(contentsOf: chunk.prefix(more))
            }
            if body.count > length { body = body.prefix(length) }
            guard let first = header.split(separator: "\r\n", omittingEmptySubsequences: false).first else { return nil }
            let fields = first.split(separator: " ")
            guard fields.count >= 2 else { return nil }
            return (String(fields[0]), String(fields[1]), body)
        }
        return nil
    }

    private func contentLength(_ header: String) -> Int {
        for line in header.split(separator: "\r\n") where line.lowercased().hasPrefix("content-length:") {
            let value = line.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? ""
            return Int(value) ?? 0
        }
        return 0
    }

    private func response(_ status: Int, _ body: Data) -> Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 409: reason = "Conflict"
        default: reason = "Error"
        }
        let header = "HTTP/1.0 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(header.utf8)
        data.append(body)
        return data
    }

    private func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var left = data.count
            while left > 0 {
                let wrote = Darwin.write(fd, pointer, left)
                if wrote <= 0 { return }
                left -= wrote
                pointer = pointer.advanced(by: wrote)
            }
        }
    }
}
#endif
