#if os(macOS)
import Foundation
import AIStageCore

@MainActor
final class OrchestratorSupervisor: ObservableObject {
    @Published private(set) var phase: OrchestratorCorePhase = .stopped
    @Published private(set) var logPath: String = ""
    @Published private(set) var executable: String?

    var configuredCommand: String?

    private var process: Process?
    private var logHandle: FileHandle?
    private var restartTask: Task<Void, Never>?
    private var launchInFlight = false
    private var generation = 0
    private var failures = 0
    private var stopped = true
    private var ownsProcess = false
    private let port = 8765

    func startIfNeeded() {
        stopped = false
        logPath = OrchestratorCommandResolver.logFileURL(
            home: FileManager.default.homeDirectoryForCurrentUser
        ).path
        let ticket = generation
        Task { await ensureStarted(ticket: ticket) }
    }

    func restart() {
        restartTask?.cancel()
        failures = 0
        stopped = false
        generation += 1
        let ticket = generation
        let owned = ownsProcess
        killOwned()
        Task { [weak self] in
            for _ in 0..<20 {
                if self?.launchInFlight == false { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if owned {
                for _ in 0..<20 {
                    if await self?.portIsOpen() == false { break }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }
            await self?.ensureStarted(ticket: ticket)
        }
    }

    func stop() {
        stopped = true
        generation += 1
        restartTask?.cancel()
        killOwned()
        phase = .stopped
    }

    private func ensureStarted(ticket: Int) async {
        if stopped || ticket != generation || launchInFlight { return }
        launchInFlight = true
        defer { launchInFlight = false }
        let open = await portIsOpen()
        if stopped || ticket != generation { return }
        if open {
            phase = .running
            failures = 0
            return
        }
        if ownsProcess, process?.isRunning == true {
            phase = .starting
            return
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let plan = OrchestratorCommandResolver.plan(
            configured: configuredCommand,
            home: home,
            pathEnvironment: ProcessInfo.processInfo.environment["PATH"] ?? "",
            portOpen: false,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        )
        executable = plan.executable
        guard let binary = plan.executable else {
            phase = .missing
            return
        }
        phase = .starting
        spawn(binary)
    }

    private func spawn(_ binary: String) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let token = OrchestratorTokenFile.ensure(at: OrchestratorPaths.token)
        let logURL = OrchestratorCommandResolver.logFileURL(home: home)
        logPath = logURL.path
        do {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: logURL)
            _ = handle.seekToEndOfFile()
            let stamp = ISO8601DateFormatter().string(from: Date())
            if let data = "\n--- \(stamp) 启动 \(binary) serve ---\n".data(using: .utf8) {
                handle.write(data)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["serve"]
            var environment = ProcessInfo.processInfo.environment
            environment["AI_STAGE_ORCH_TOKEN"] = token
            if let key = KeychainStore.loadDeepSeekKey(), !key.isEmpty {
                environment["AI_STAGE_DEEPSEEK_API_KEY"] = key
            }
            process.environment = environment
            process.standardOutput = handle
            process.standardError = handle
            process.terminationHandler = { [weak self] proc in
                let status = proc.terminationStatus
                Task { @MainActor in
                    self?.handleExit(status: status)
                }
            }
            try process.run()
            self.process = process
            self.logHandle = handle
            ownsProcess = true
            watchUntilHealthy()
        } catch {
            failures += 1
            phase = .starting
            appendLog("启动失败：\(error.localizedDescription)")
            scheduleRestart()
        }
    }

    private func scheduleRestart() {
        let delay = OrchestratorRestartPolicy.delaySeconds(afterFailure: failures)
        let ticket = generation
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { return }
            await self?.ensureStarted(ticket: ticket)
        }
    }

    private func handleExit(status: Int32) {
        ownsProcess = false
        process = nil
        if stopped { return }
        failures += 1
        phase = .starting
        let delay = OrchestratorRestartPolicy.delaySeconds(afterFailure: failures)
        appendLog("进程退出（\(status)），\(Int(delay)) 秒后重试")
        scheduleRestart()
    }

    private func watchUntilHealthy() {
        Task { [weak self] in
            for _ in 0..<25 {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 300_000_000)
                let open = await self?.portIsOpen() == true
                if open {
                    await MainActor.run {
                        guard let self, !self.stopped else { return }
                        self.phase = .running
                        self.failures = 0
                    }
                    return
                }
            }
        }
    }

    private func killOwned() {
        guard ownsProcess, let process else { return }
        process.terminationHandler = nil
        if process.isRunning {
            process.terminate()
        }
        ownsProcess = false
        self.process = nil
    }

    private func appendLog(_ line: String) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        logHandle?.write(data)
    }

    private func portIsOpen() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.8
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
}

enum OrchestratorTokenFile {
    static func ensure(at url: URL) -> String {
        if let existing = try? String(contentsOf: url, encoding: .utf8) {
            let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? token.appending("\n").write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return token
    }
}
#endif
