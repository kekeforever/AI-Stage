#if os(macOS)
import AppKit
import SwiftUI
import AIStageCore

struct OrchDiffStats: Decodable {
    var files: Int
    var insertions: Int
    var deletions: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        files = try container.decodeIfPresent(Int.self, forKey: .files) ?? 0
        insertions = try container.decodeIfPresent(Int.self, forKey: .insertions) ?? 0
        deletions = try container.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case files, insertions, deletions
    }
}

struct OrchTests: Decodable {
    var ran: Bool
    var passed: Bool?
    var output: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ran = try container.decodeIfPresent(Bool.self, forKey: .ran) ?? false
        passed = try container.decodeIfPresent(Bool.self, forKey: .passed)
        output = try container.decodeIfPresent(String.self, forKey: .output)
    }

    private enum CodingKeys: String, CodingKey {
        case ran, passed, output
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
    var diffStats: OrchDiffStats
    var tests: OrchTests
    var adoptable: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        agent = try container.decodeIfPresent(String.self, forKey: .agent) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? agent
        role = try container.decodeIfPresent(String.self, forKey: .role) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        progress = try container.decodeIfPresent(String.self, forKey: .progress) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        error = try container.decodeIfPresent(String.self, forKey: .error)
        diffStats = try container.decodeIfPresent(OrchDiffStats.self, forKey: .diffStats) ?? OrchDiffStats.empty
        tests = try container.decodeIfPresent(OrchTests.self, forKey: .tests) ?? OrchTests.none
        adoptable = try container.decodeIfPresent(Bool.self, forKey: .adoptable) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case id, agent, role, status, progress, summary, error, tests, adoptable
        case displayName = "display_name"
        case diffStats = "diff_stats"
    }
}

extension OrchDiffStats {
    static let empty = OrchDiffStats(files: 0, insertions: 0, deletions: 0)
    init(files: Int, insertions: Int, deletions: Int) {
        self.files = files
        self.insertions = insertions
        self.deletions = deletions
    }
}

extension OrchTests {
    static let none = OrchTests(ran: false, passed: nil, output: nil)
    init(ran: Bool, passed: Bool?, output: String?) {
        self.ran = ran
        self.passed = passed
        self.output = output
    }
}

struct OrchScore: Decodable, Identifiable {
    var name: String
    var displayName: String
    var successMean: Double
    var observations: Int
    var id: String { name }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? name
        successMean = try container.decodeIfPresent(Double.self, forKey: .successMean) ?? 0
        observations = try container.decodeIfPresent(Int.self, forKey: .observations) ?? 0
    }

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
    var ranked: [OrchScore]?
    var winnerRunID: String?
    var adoptedRunID: String?
    var runs: [OrchRun]

    private enum CodingKeys: String, CodingKey {
        case id, status, error, strategy, explanation, ranked, runs
        case winnerRunID = "winner_run_id"
        case adoptedRunID = "adopted_run_id"
    }
}

struct OrchAgentRow: Decodable, Identifiable {
    var name: String
    var displayName: String
    var available: Bool
    var reason: String
    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, available, reason
        case displayName = "display_name"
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

    func create(prompt: String, repo: String, test: String, strategy: String) async throws -> OrchTask {
        var payload: [String: Any] = ["prompt": prompt, "repo": repo, "strategy": strategy]
        if !test.trimmingCharacters(in: .whitespaces).isEmpty {
            payload["test_cmd"] = test
        }
        let data = try await send(path: "tasks", method: "POST", body: payload)
        return try JSONDecoder().decode(TaskEnvelope.self, from: data).task
    }

    func task(_ id: String) async throws -> OrchTask {
        let data = try await send(path: "tasks/\(id)", method: "GET", body: nil)
        return try JSONDecoder().decode(TaskEnvelope.self, from: data).task
    }

    func adopt(task: String, run: String) async throws -> OrchTask {
        let data = try await send(path: "tasks/\(task)/adopt", method: "POST", body: ["run_id": run])
        return try JSONDecoder().decode(TaskEnvelope.self, from: data).task
    }

    private func send(path: String, method: String, body: [String: Any]?) async throws -> Data {
        guard let token, !token.isEmpty else {
            throw OrchClientError.message("读不到本机令牌。先启动调度核心，它会写到 AI Stage 的支持目录。")
        }
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = method
        request.timeoutInterval = 8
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
        case .offline:
            return "调度核心没开。在仓库的 orchestrator 目录运行 .venv/bin/orch serve"
        case .message(let text):
            return text
        }
    }
}

@MainActor
final class OrchestratorModel: ObservableObject {
    @Published var prompt = ""
    @Published var repo = ""
    @Published var testCommand = ""
    @Published var strategy = "auto"
    @Published var banner = ""
    @Published var task: OrchTask?
    @Published var agents: [OrchAgentRow] = []
    @Published var connected = false
    @Published var guiEnabled = false
    @Published var guiWorkspace = ""
    @Published var dryRunMessage = "发送默认关闭。试运行只定位输入框。"
    @Published var submitting = false

    private let server: GuiJobServer
    private var pollTask: Task<Void, Never>?

    init(server: GuiJobServer) {
        self.server = server
        let config = server.currentConfig()
        guiEnabled = config.enabled
        guiWorkspace = config.target(for: .antigravity).workspace
        if let saved = UserDefaults.standard.string(forKey: "orch.lastRepo"), !saved.isEmpty {
            repo = saved
        }
    }

    var guiListening: Bool { server.listening }

    func refresh() async {
        let client = OrchestratorClient.load()
        connected = await client.health()
        guard connected else {
            agents = []
            return
        }
        agents = (try? await client.agents()) ?? []
    }

    func submit() async {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !root.isEmpty else {
            banner = "填写任务和仓库路径"
            return
        }
        submitting = true
        defer { submitting = false }
        do {
            let created = try await OrchestratorClient.load().create(
                prompt: text,
                repo: root,
                test: testCommand,
                strategy: strategy
            )
            UserDefaults.standard.set(root, forKey: "orch.lastRepo")
            task = created
            banner = ""
            watch(created.id)
        } catch {
            banner = error.localizedDescription
        }
    }

    func adopt(_ run: OrchRun) async {
        guard let task else { return }
        do {
            self.task = try await OrchestratorClient.load().adopt(task: task.id, run: run.id)
            banner = "已采纳 \(run.displayName) 的改动"
        } catch {
            banner = error.localizedDescription
        }
    }

    func setGuiEnabled(_ enabled: Bool) {
        if enabled && GuiWorkspaceGuard.normalize(guiWorkspace).isEmpty {
            guiEnabled = false
            banner = "先选择 Antigravity 的目标工作区，再允许发送"
            persistGui(enabled: false)
            return
        }
        guiEnabled = enabled
        persistGui(enabled: enabled)
        banner = enabled ? "已允许向这个工作区发送" : "图形发送已关闭"
    }

    func persistGui() {
        persistGui(enabled: guiEnabled && !GuiWorkspaceGuard.normalize(guiWorkspace).isEmpty)
    }

    func dryRun() {
        dryRunMessage = "正在显示应用并定位输入框…"
        let snap = server.enqueue(
            agent: GuiAgentSpec.antigravity.id,
            workspace: guiWorkspace,
            prompt: "",
            dryRun: true,
            timeout: 30
        )
        Task {
            for _ in 0..<50 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let current = server.snapshot(snap.id) else { return }
                dryRunMessage = current.progress
                if ["finished", "failed", "disabled", "timeout", "cancelled"].contains(current.state) {
                    return
                }
            }
        }
    }

    func stop() {
        pollTask?.cancel()
    }

    private func watch(_ id: String) {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                guard let latest = try? await OrchestratorClient.load().task(id) else { continue }
                task = latest
                if ["finished", "failed", "adopted", "decided", "cancelled"].contains(latest.status) { return }
            }
        }
    }

    private func persistGui(enabled: Bool) {
        var config = server.currentConfig()
        var target = config.target(for: .antigravity)
        target.workspace = guiWorkspace.trimmingCharacters(in: .whitespacesAndNewlines)
        config.targets[GuiAgentSpec.antigravity.id] = target
        config.enabled = enabled
        server.updateConfig(config)
        guiEnabled = enabled
    }
}

struct OrchestratorPanel: View {
    @ObservedObject var stage: StageController
    @ObservedObject var model: OrchestratorModel
    @ObservedObject var core: OrchestratorSupervisor

    var body: some View {
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
            StageTint.subtleHeroGlow.frame(height: 180).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    coreStatus
                    if !model.banner.isEmpty { note(model.banner, tint: .orange) }
                    form
                    guiCard
                    if !model.agents.isEmpty { agentStrip }
                    if let task = model.task {
                        decision(task)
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
    }

    private var header: some View {
        HStack(spacing: 12) {
            BrandEmblem(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("任务调度")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text(coreSubtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            PulseDot(color: model.connected ? Color(red: 0.16, green: 0.77, blue: 0.49) : .orange, pulsing: !model.connected)
        }
    }

    private var coreSubtitle: String {
        let phase = core.phase.localizedTitle
        return model.connected ? "调度核心已连接 · \(phase)" : "调度核心 · \(phase)"
    }

    private var coreStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("调度核心")
                    .font(.system(size: 13, weight: .semibold))
                Text(core.phase.localizedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(core.phase == .running ? Color(red: 0.12, green: 0.62, blue: 0.38) : .orange)
                Spacer()
                StageButton(title: "重启调度核心", systemImage: "arrow.clockwise", compact: true) {
                    core.configuredCommand = stage.config.orchestratorCommand
                    core.restart()
                    Task { await model.refresh() }
                }
            }
            Text("日志 \(core.logPath.isEmpty ? "~/Library/Logs/AIStage/orch.log" : core.logPath)")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if core.phase == .missing {
                Text("未找到 orch。在仓库根目录运行 ./setup-orchestrator.sh，它会用 Homebrew 的 python3.12 创建 orchestrator/.venv 并安装。也可以编译时执行 SETUP_ORCH=1 ./build-app.sh。可执行文件在别的位置时，在 ~/Library/Application Support/AIStage/config.json 里加上 orchestratorCommand，指向 orch。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if core.phase == .starting && !model.connected {
                Text("正在启动调度核心。若它马上退出，会按退避重试，输出写在上面的日志里。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("任务").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            TextEditor(text: $model.prompt)
                .font(.system(size: 13))
                .frame(minHeight: 72, maxHeight: 120)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                TextField("目标仓库路径", text: $model.repo)
                    .textFieldStyle(.roundedBorder)
                StageButton(title: "选择", systemImage: "folder", compact: true) {
                    chooseDirectory { model.repo = $0 }
                }
            }
            TextField("测试命令，例如 pytest -q。留空则不跑。", text: $model.testCommand)
                .textFieldStyle(.roundedBorder)
            HStack {
                Picker("策略", selection: $model.strategy) {
                    Text("自动").tag("auto")
                    Text("单个").tag("single")
                    Text("赛马").tag("race")
                    Text("流水线").tag("pipeline")
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                Spacer()
                StageButton(title: model.submitting ? "提交中" : "提交", systemImage: "paperplane.fill", prominent: true) {
                    Task { await model.submit() }
                }
                .disabled(model.submitting)
            }
        }
    }

    private var guiCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Antigravity 图形界面")
                .font(.system(size: 13, weight: .semibold))
            Text("只往你填的工作区里发。工作区要是仓库本身，这样每个智能体的隔离目录才在允许范围内。没配置之前不会发送。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("目标工作区", text: $model.guiWorkspace)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.persistGui() }
                StageButton(title: "选择", systemImage: "folder", compact: true) {
                    chooseDirectory {
                        model.guiWorkspace = $0
                        model.persistGui()
                    }
                }
            }
            HStack(spacing: 12) {
                Toggle("允许发送", isOn: Binding(get: { model.guiEnabled }, set: { model.setGuiEnabled($0) }))
                    .toggleStyle(.switch)
                StageButton(title: "试运行定位", systemImage: "scope", compact: true) { model.dryRun() }
                if !model.guiListening {
                    Text("图形服务未监听")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                if !stage.accessibilityTrusted {
                    Text("辅助功能未授权")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
            Text(model.dryRunMessage)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var agentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.agents) { agent in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.displayName).font(.system(size: 12, weight: .semibold))
                        Text(agent.available ? "可用" : agent.reason)
                            .font(.system(size: 11))
                            .foregroundStyle(agent.available ? Color(red: 0.12, green: 0.62, blue: 0.38) : .secondary)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }

    private func decision(_ task: OrchTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("路由").font(.system(size: 13, weight: .semibold))
                Text(taskStatusTitle(task.status))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(task.status == "cancelled" ? .orange : .secondary)
                Spacer()
                Text(strategyTitle(task.strategy)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }
            Text(task.explanation.isEmpty ? "正在决定派给谁…" : task.explanation)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
            if let ranked = task.ranked, !ranked.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(ranked) { item in
                        Text("\(item.displayName) 后验均值 \(String(format: "%.2f", item.successMean))（观察 \(item.observations) 次）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let error = task.error, !error.isEmpty, task.status == "failed" || task.status == "cancelled" {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func results(_ task: OrchTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("结果").font(.system(size: 13, weight: .semibold))
            if task.runs.isEmpty {
                Text("还没有智能体开始").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(task.runs) { run in
                            resultCard(run, task: task)
                        }
                    }
                }
            }
        }
    }

    private func resultCard(_ run: OrchRun, task: OrchTask) -> some View {
        let winner = task.winnerRunID == run.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(run.displayName).font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(statusTitle(run.status))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(statusColor(run.status))
            }
            Text(run.progress.isEmpty ? roleTitle(run.role) : run.progress)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("+\(run.diffStats.insertions) / -\(run.diffStats.deletions) · \(run.diffStats.files) 个文件")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
            Text(testTitle(run.tests))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(testColor(run.tests))
            if !run.summary.isEmpty {
                Text(run.summary).font(.system(size: 12)).lineLimit(6)
            }
            if let error = run.error, !error.isEmpty, run.summary.isEmpty {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange).lineLimit(4)
            }
            if run.adoptable {
                StageButton(
                    title: task.adoptedRunID == run.id ? "已采纳" : "采纳",
                    systemImage: "checkmark.circle",
                    prominent: winner,
                    compact: true
                ) {
                    Task { await model.adopt(run) }
                }
                .disabled(task.adoptedRunID != nil)
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
        .background(Color.primary.opacity(winner ? 0.07 : 0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(winner ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1.2)
        )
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
        panel.canCreateDirectories = false
        panel.prompt = "选择"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let path = url.path
            Task { @MainActor in
                assign(path)
            }
        }
    }

    private func taskStatusTitle(_ status: String) -> String {
        switch status {
        case "cancelled": return "已取消"
        case "failed": return "失败"
        case "finished": return "完成"
        case "running": return "进行中"
        case "adopted": return "已采纳"
        case "queued": return "排队"
        default: return status
        }
    }

    private func strategyTitle(_ raw: String?) -> String {
        switch raw {
        case "single": return "单个"
        case "race": return "赛马"
        case "pipeline": return "流水线"
        default: return "自动"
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
        case "quota": return "额度不足"
        case "auth": return "需要登录"
        case "unavailable": return "不可用"
        case "cancelled": return "已取消"
        default: return status
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "ok": return Color(red: 0.12, green: 0.62, blue: 0.38)
        case "running": return Color(red: 0.93, green: 0.49, blue: 0.13)
        case "failed", "timeout", "quota", "auth": return Color(red: 0.86, green: 0.25, blue: 0.27)
        default: return .secondary
        }
    }

    private func testTitle(_ tests: OrchTests) -> String {
        if !tests.ran { return "未跑测试" }
        return tests.passed == true ? "测试通过" : "测试未过"
    }

    private func testColor(_ tests: OrchTests) -> Color {
        if !tests.ran { return .secondary }
        return tests.passed == true ? Color(red: 0.12, green: 0.62, blue: 0.38) : Color(red: 0.86, green: 0.25, blue: 0.27)
    }
}

final class TasksWindowController: NSObject {
    let window: NSWindow
    let model: OrchestratorModel

    init(stage: StageController, server: GuiJobServer) {
        // 窗口控制器由 StageController 在主线程上创建；模型是 @MainActor。
        model = MainActor.assumeIsolated { OrchestratorModel(server: server) }
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 720),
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
        window.minSize = NSSize(width: 720, height: 520)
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
