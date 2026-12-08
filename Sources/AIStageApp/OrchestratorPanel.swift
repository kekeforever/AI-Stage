#if os(macOS)
import AppKit
import ApplicationServices
import SwiftUI
import AIStageCore

struct OrchUsage: Decodable {
    var durationMS: Int?
    var vote: String?
    var bundleID: String?

    private enum CodingKeys: String, CodingKey {
        case durationMS = "duration_ms"
        case vote
        case bundleID = "bundle_id"
    }
}

struct OrchRun: Decodable, Identifiable {
    var id: String
    var agent: String
    var displayName: String
    var role: String
    var status: String
    var progress: String
    var summary: String
    var error: String?
    var usage: OrchUsage?

    private enum CodingKeys: String, CodingKey {
        case id, agent, role, status, progress, summary, error, usage
        case displayName = "display_name"
    }
}

struct OrchScore: Decodable, Identifiable {
    var name: String
    var displayName: String
    var successMean: Double
    var observations: Int
    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, observations
        case displayName = "display_name"
        case successMean = "success_mean"
    }
}

struct OrchTask: Decodable, Identifiable {
    var id: String
    var status: String
    var error: String?
    var strategy: String?
    var explanation: String
    var ranked: [OrchScore]
    var winnerRunID: String?
    var runs: [OrchRun]

    private enum CodingKeys: String, CodingKey {
        case id, status, error, strategy, explanation, ranked, runs
        case winnerRunID = "winner_run_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        error = try container.decodeIfPresent(String.self, forKey: .error)
        strategy = try container.decodeIfPresent(String.self, forKey: .strategy)
        explanation = try container.decodeIfPresent(String.self, forKey: .explanation) ?? ""
        ranked = try container.decodeIfPresent([OrchScore].self, forKey: .ranked) ?? []
        winnerRunID = try container.decodeIfPresent(String.self, forKey: .winnerRunID)
        runs = try container.decodeIfPresent([OrchRun].self, forKey: .runs) ?? []
    }
}

struct OrchAgentRow: Decodable, Identifiable {
    var name: String
    var displayName: String
    var available: Bool
    var reason: String
    var status: String
    var allowSend: Bool
    var bundleID: String
    var appPath: String
    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, available, reason, status
        case displayName = "display_name"
        case allowSend = "allow_send"
        case bundleID = "bundle_id"
        case appPath = "app_path"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? name
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        allowSend = try container.decodeIfPresent(Bool.self, forKey: .allowSend) ?? false
        bundleID = try container.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        appPath = try container.decodeIfPresent(String.self, forKey: .appPath) ?? ""
    }
}

struct OrchestratorClient {
    var base: URL
    var token: String?

    static func load() -> OrchestratorClient {
        var port = 8765
        if let data = try? Data(contentsOf: OrchestratorPaths.serverInfo),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let number = object["port"] as? NSNumber {
            port = number.intValue
        }
        let token = (try? String(contentsOf: OrchestratorPaths.token, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return OrchestratorClient(base: URL(string: "http://127.0.0.1:\(port)")!, token: token)
    }

    func health() async -> Bool {
        var request = URLRequest(url: base.appendingPathComponent("health"))
        request.timeoutInterval = 1.2
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func agents() async throws -> [OrchAgentRow] {
        let data = try await send(path: "agents", method: "GET", body: nil)
        return try JSONDecoder().decode(AgentEnvelope.self, from: data).agents
    }

    func create(prompt: String, project: String, strategy: String, agent: String?) async throws -> OrchTask {
        var payload: [String: Any] = ["prompt": prompt, "project": project, "strategy": strategy]
        if let agent, !agent.isEmpty { payload["agent"] = agent }
        let data = try await send(path: "tasks", method: "POST", body: payload)
        return try JSONDecoder().decode(TaskEnvelope.self, from: data).task
    }

    func task(_ id: String) async throws -> OrchTask {
        let data = try await send(path: "tasks/\(id)", method: "GET", body: nil)
        return try JSONDecoder().decode(TaskEnvelope.self, from: data).task
    }

    func vote(task: String, run: String, up: Bool) async throws -> OrchTask {
        let data = try await send(path: "tasks/\(task)/feedback", method: "POST", body: ["run_id": run, "vote": up ? "up" : "down"])
        return try JSONDecoder().decode(TaskEnvelope.self, from: data).task
    }

    func saveRouterKey(_ key: String) async throws {
        _ = try await send(path: "router-key", method: "POST", body: ["api_key": key])
    }

    func testRouter() async throws -> String {
        let data = try await send(path: "router-test", method: "POST", body: [:])
        let object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if object["ok"] as? Bool == true { return "已连上 DeepSeek" }
        return (object["error"] as? String) ?? "没有连上"
    }

    private func send(path: String, method: String, body: [String: Any]?) async throws -> Data {
        guard let token, !token.isEmpty else {
            throw OrchClientError.message("读不到本机令牌。先等调度核心启动。")
        }
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(token, forHTTPHeaderField: "X-Orch-Token")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 {
            let message = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data).error) ?? "请求失败（\(status)）"
            throw OrchClientError.message(message)
        }
        if status == 0 { throw OrchClientError.offline }
        return data
    }

    private func endpoint(_ path: String) -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = base.port ?? 8765
        components.path = "/" + path
        return components.url ?? base
    }
}

private struct TaskEnvelope: Decodable { var task: OrchTask }
private struct AgentEnvelope: Decodable { var agents: [OrchAgentRow] }
private struct ErrorEnvelope: Decodable { var error: String? }

enum OrchClientError: LocalizedError {
    case offline
    case message(String)
    var errorDescription: String? {
        switch self {
        case .offline: return "调度核心没在运行"
        case .message(let text): return text
        }
    }
}

@MainActor
final class OrchestratorModel: ObservableObject {
    @Published var prompt = ""
    @Published var project = ""
    @Published var strategy = "auto"
    @Published var agent = ""
    @Published var agents: [OrchAgentRow] = []
    @Published var task: OrchTask?
    @Published var banner = ""
    @Published var connected = false
    @Published var submitting = false
    @Published var showKey = false
    @Published var keyDraft = ""
    @Published var keyNote = ""
    @Published var keyConfigured = false
    private var client = OrchestratorClient.load()
    private var poll: Task<Void, Never>?
    private let server: GuiJobServer

    init(server: GuiJobServer) {
        self.server = server
    }

    func refresh() async {
        keyConfigured = KeychainStore.loadDeepSeekKey() != nil
        client = OrchestratorClient.load()
        connected = await client.health()
        guard connected else { return }
        if let rows = try? await client.agents() {
            agents = rows
            if agent.isEmpty { agent = rows.first(where: \.available)?.name ?? rows.first?.name ?? "" }
        }
        if let current = task, let latest = try? await client.task(current.id) {
            task = latest
        }
    }

    func submit() async {
        guard !submitting else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            banner = "先写任务内容"
            return
        }
        submitting = true
        do {
            let created = try await client.create(
                prompt: text,
                project: project.trimmingCharacters(in: .whitespacesAndNewlines),
                strategy: strategy,
                agent: strategy == "single" ? agent : nil
            )
            task = created
            banner = ""
            if ["finished", "failed", "cancelled", "decided"].contains(created.status) {
                submitting = false
                return
            }
            startPolling(created.id)
        } catch {
            submitting = false
            banner = error.localizedDescription
        }
    }

    func vote(_ run: OrchRun, up: Bool) async {
        guard let task else { return }
        if let updated = try? await client.vote(task: task.id, run: run.id, up: up) {
            self.task = updated
        }
    }

    func dryRun(_ row: OrchAgentRow) {
        guard let profile = GuiClientCatalog.named(row.name) else { return }
        server.enqueue(profile: profile, workspace: project, prompt: "", dryRun: true, timeout: 40)
        banner = "正在试运行定位 \(row.displayName)，不会发送"
    }

    func setAllow(_ row: OrchAgentRow, allowed: Bool) {
        server.setAllowSend(agent: row.name, allowed: allowed)
        Task { await refresh() }
    }

    @discardableResult
    func saveKey() async -> Bool {
        let saved = KeychainStore.saveDeepSeekKey(keyDraft)
        guard saved else {
            keyNote = "没能写入钥匙串"
            keyConfigured = KeychainStore.loadDeepSeekKey() != nil
            return false
        }
        keyConfigured = KeychainStore.loadDeepSeekKey() != nil
        keyDraft = ""
        do {
            try await client.saveRouterKey(KeychainStore.loadDeepSeekKey() ?? "")
            keyNote = "已保存到钥匙串，正在让调度核心重新读取"
        } catch {
            keyNote = "已保存到钥匙串，正在重启调度核心"
        }
        return true
    }

    func testSavedKey() async {
        do {
            keyNote = try await client.testRouter()
        } catch {
            keyNote = error.localizedDescription
        }
    }

    func stop() {
        poll?.cancel()
        poll = nil
    }

    private func startPolling(_ id: String) {
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                guard let latest = try? await self.client.task(id) else { continue }
                self.task = latest
                if ["finished", "failed", "cancelled", "decided"].contains(latest.status) {
                    self.submitting = false
                    return
                }
            }
        }
    }
}

struct OrchestratorPanel: View {
    @ObservedObject var stage: StageController
    @ObservedObject var model: OrchestratorModel
    @ObservedObject var core: OrchestratorSupervisor

    var body: some View {
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
            StageTint.subtleHeroGlow.frame(height: 160).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    coreLine
                    if !AXIsProcessTrusted() { accessibilityBanner }
                    if core.phase == .missing { missingCore }
                    if !model.banner.isEmpty { note(model.banner, tint: .orange) }
                    taskBox
                    clientCards
                    if let task = model.task {
                        explanation(task)
                        results(task)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            core.configuredCommand = stage.config.orchestratorCommand
            core.startIfNeeded()
            Task { await model.refresh() }
        }
        .onDisappear { model.stop() }
        .sheet(isPresented: $model.showKey) { keySheet }
    }

    private var header: some View {
        HStack(spacing: 12) {
            BrandEmblem(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("任务调度").font(.system(size: 22, weight: .bold, design: .rounded))
                Text(model.connected ? "调度核心已连接" : "调度核心 · \(core.phase.localizedTitle)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            StageButton(title: "路由密钥", systemImage: "key", compact: true) { model.showKey = true }
        }
    }

    private var coreLine: some View {
        HStack(spacing: 8) {
            Text(core.phase.localizedTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(core.phase == .running ? Color(red: 0.12, green: 0.62, blue: 0.38) : .orange)
            Text(core.logPath.isEmpty ? "~/Library/Logs/AIStage/orch.log" : core.logPath)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            StageButton(title: "重启调度核心", systemImage: "arrow.clockwise", compact: true) {
                core.configuredCommand = stage.config.orchestratorCommand
                core.restart()
            }
        }
    }

    private var accessibilityBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("辅助功能还没授权。重新安装之后系统会忘掉授权，定位和发送都会失败。")
                .font(.system(size: 12.5))
            StageButton(title: "打开辅助功能设置", systemImage: "lock.open", compact: true) {
                stage.openAccessibilitySettings()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var missingCore: some View {
        note("未找到 orch。在仓库根目录运行 ./setup-orchestrator.sh（需要 Homebrew 的 python3.12），或执行 SETUP_ORCH=1 ./build-app.sh。也可以在 config.json 里写 orchestratorCommand。", tint: .orange)
    }

    private var taskBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("任务").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            TextEditor(text: $model.prompt)
                .font(.system(size: 13))
                .frame(minHeight: 88, maxHeight: 140)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                TextField("项目目录，可选", text: $model.project)
                    .textFieldStyle(.roundedBorder)
                StageButton(title: "选择", systemImage: "folder", compact: true) { chooseDirectory { model.project = $0 } }
            }
            Text("不需要 git 仓库。目录会写进提示；支持工作区的客户端会尽量在这个目录里开新对话。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            HStack {
                Picker("策略", selection: $model.strategy) {
                    Text("自动").tag("auto")
                    Text("单个").tag("single")
                    Text("赛马").tag("race")
                    Text("流水线").tag("pipeline")
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                if model.strategy == "single" {
                    Picker("客户端", selection: $model.agent) {
                        ForEach(shownAgents) { row in
                            Text(row.displayName).tag(row.name)
                        }
                    }
                    .frame(maxWidth: 180)
                }
                Text(model.keyConfigured ? "路由密钥：已设置" : "路由密钥：未设置")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.keyConfigured ? Color(red: 0.12, green: 0.62, blue: 0.38) : .orange)
                StageButton(title: "路由密钥", systemImage: "key", compact: true) { model.showKey = true }
                Spacer()
                StageButton(title: model.submitting ? "提交中" : "提交", systemImage: "paperplane.fill", prominent: true) {
                    Task { await model.submit() }
                }
                .disabled(model.submitting || !model.connected)
            }
        }
    }

    private var clientCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("客户端").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(shownAgents) { row in
                        clientCard(row)
                    }
                }
            }
        }
    }

    private func clientCard(_ row: OrchAgentRow) -> some View {
        let installed = row.appPath.isEmpty ? true : FileManager.default.fileExists(atPath: row.appPath)
        let label = clientLabel(row, installed: installed)
        return VStack(alignment: .leading, spacing: 8) {
            Text(row.displayName).font(.system(size: 13, weight: .semibold))
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(label == "就绪" ? Color(red: 0.12, green: 0.62, blue: 0.38) : .orange)
            Toggle("允许发送", isOn: Binding(
                get: { row.allowSend },
                set: { model.setAllow(row, allowed: $0) }
            ))
            .toggleStyle(.switch)
            .font(.system(size: 11.5))
            StageButton(title: "试运行", systemImage: "scope", compact: true) { model.dryRun(row) }
                .disabled(!installed)
        }
        .padding(12)
        .frame(width: 180, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func explanation(_ task: OrchTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.explanation.isEmpty ? taskStatusTitle(task.status) : task.explanation)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            if !task.ranked.isEmpty {
                DisclosureGroup("详情") {
                    ForEach(task.ranked) { score in
                        Text("\(score.displayName) · 后验均值 \(String(format: "%.2f", score.successMean)) · 观察 \(score.observations) 次")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12))
            }
            if let error = task.error, !error.isEmpty {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
            }
        }
    }

    private func results(_ task: OrchTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("结果").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(task.runs) { run in
                        resultCard(task, run)
                    }
                }
            }
        }
    }

    private func resultCard(_ task: OrchTask, _ run: OrchRun) -> some View {
        let winner = task.winnerRunID == run.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(run.displayName).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(statusTitle(run.status)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(statusColor(run.status))
            }
            Text(roleTitle(run.role))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if let ms = run.usage?.durationMS {
                Text(String(format: "%.1f 秒", Double(ms) / 1000))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(run.summary.isEmpty ? (run.error ?? run.progress) : run.summary)
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                StageButton(title: "复制", systemImage: "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(run.summary, forType: .string)
                }
                StageButton(title: "在客户端中打开", systemImage: "macwindow", compact: true) {
                    let bundle = run.usage?.bundleID ?? ""
                    if !bundle.isEmpty { _ = stage.revealGuiApp(bundleIdentifier: bundle) }
                }
                StageButton(title: run.usage?.vote == "up" ? "已赞" : "👍", systemImage: "hand.thumbsup", compact: true) {
                    Task { await model.vote(run, up: true) }
                }
                StageButton(title: run.usage?.vote == "down" ? "已踩" : "👎", systemImage: "hand.thumbsdown", compact: true) {
                    Task { await model.vote(run, up: false) }
                }
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .background(Color.primary.opacity(winner ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var keySheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("DeepSeek 路由密钥").font(.system(size: 18, weight: .semibold))
            Text("只放进钥匙串，不写进 config.json，也不会打进日志。没有密钥时按规则选客户端。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            SecureField("sk-...", text: $model.keyDraft)
                .textFieldStyle(.roundedBorder)
            HStack {
                StageButton(title: "保存", systemImage: "key", prominent: true) {
                    Task {
                        if await model.saveKey() {
                            core.configuredCommand = stage.config.orchestratorCommand
                            core.restart()
                        }
                    }
                }
                StageButton(title: "测试连接", systemImage: "antenna.radiowaves.left.and.right", compact: true) {
                    Task {
                        if await model.saveKey() {
                            core.configuredCommand = stage.config.orchestratorCommand
                            core.restart()
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                        }
                        await model.testSavedKey()
                    }
                }
                Spacer()
                StageButton(title: "关闭", systemImage: "xmark", compact: true) { model.showKey = false }
            }
            if !model.keyNote.isEmpty {
                Text(model.keyNote).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private var shownAgents: [OrchAgentRow] {
        if !model.agents.isEmpty { return model.agents }
        return GuiClientCatalog.bundled().map { profile in
            OrchAgentRow(
                name: profile.id,
                displayName: profile.displayName,
                available: false,
                reason: profile.enabled ? "未连接" : profile.disabledReason,
                status: profile.enabled ? "未连接" : "已停用",
                allowSend: false,
                bundleID: profile.bundleId,
                appPath: profile.appPath
            )
        }
    }

    private func clientLabel(_ row: OrchAgentRow, installed: Bool) -> String {
        if !installed { return "未安装" }
        if !AXIsProcessTrusted() { return "未授权" }
        if !row.status.isEmpty { return row.status }
        return row.reason.isEmpty ? "未连接" : row.reason
    }

    private func note(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(tint)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func chooseDirectory(_ assign: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "选择"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let path = url.path
            Task { @MainActor in assign(path) }
        }
    }

    private func taskStatusTitle(_ status: String) -> String {
        switch status {
        case "cancelled": return "已取消"
        case "failed": return "失败"
        case "finished": return "完成"
        case "running": return "进行中"
        default: return status
        }
    }

    private func roleTitle(_ role: String) -> String {
        switch role {
        case "plan": return "方案"
        case "code": return "实现"
        case "review": return "审查"
        case "race": return "赛马"
        default: return "执行"
        }
    }

    private func statusTitle(_ status: String) -> String {
        switch status {
        case "running": return "进行中"
        case "ok": return "完成"
        case "failed": return "失败"
        case "timeout": return "超时"
        case "unavailable": return "不可用"
        case "cancelled": return "已取消"
        default: return status
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "ok": return Color(red: 0.12, green: 0.62, blue: 0.38)
        case "running": return Color(red: 0.93, green: 0.49, blue: 0.13)
        case "failed", "timeout", "unavailable": return Color(red: 0.86, green: 0.25, blue: 0.27)
        default: return .secondary
        }
    }
}

extension OrchAgentRow {
    init(name: String, displayName: String, available: Bool, reason: String, status: String, allowSend: Bool, bundleID: String, appPath: String) {
        self.name = name
        self.displayName = displayName
        self.available = available
        self.reason = reason
        self.status = status
        self.allowSend = allowSend
        self.bundleID = bundleID
        self.appPath = appPath
    }
}

final class TasksWindowController: NSObject {
    let window: NSWindow
    let model: OrchestratorModel

    init(stage: StageController, server: GuiJobServer) {
        model = MainActor.assumeIsolated { OrchestratorModel(server: server) }
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "任务调度"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 560)
        window.level = stage.config.stripAlwaysOnTop ? .floating : .normal
        window.contentView = NSHostingView(rootView: OrchestratorPanel(stage: stage, model: model, core: stage.orchestratorCore))
    }

    func setFloating(_ floating: Bool) {
        window.level = floating ? .floating : .normal
    }

    func show() {
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        Task { @MainActor in await model.refresh() }
    }
}
#endif
