import Foundation

public enum OrchestratorCorePhase: String, Equatable, Sendable {
    case starting
    case running
    case missing
    case stopped

    public var localizedTitle: String {
        switch self {
        case .starting: return "启动中"
        case .running: return "运行中"
        case .missing: return "未找到 orch"
        case .stopped: return "已停止"
        }
    }
}

public struct OrchestratorLaunchPlan: Equatable, Sendable {
    public var phase: OrchestratorCorePhase
    public var executable: String?
    public var candidates: [String]
    public var alreadyRunning: Bool

    public init(phase: OrchestratorCorePhase, executable: String?, candidates: [String], alreadyRunning: Bool) {
        self.phase = phase
        self.executable = executable
        self.candidates = candidates
        self.alreadyRunning = alreadyRunning
    }
}

public enum OrchestratorCommandResolver {
    /// Owner's checkout: the venv created by `setup-orchestrator.sh`.
    public static let defaultExecutableRelative = "Applications/AI-Stage-github/orchestrator/.venv/bin/orch"

    public static func logFileURL(home: URL) -> URL {
        home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("AIStage", isDirectory: true)
            .appendingPathComponent("orch.log")
    }

    public static func guiLogFileURL(home: URL) -> URL {
        logFileURL(home: home).deletingLastPathComponent().appendingPathComponent("gui.log")
    }

    public static func expand(_ path: String, home: URL) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" {
            return home.path
        }
        if trimmed.hasPrefix("~/") {
            return home.appendingPathComponent(String(trimmed.dropFirst(2))).path
        }
        return trimmed
    }

    /// Configured path, then the default venv, then each `PATH` directory.
    public static func candidates(configured: String?, home: URL, pathEnvironment: String) -> [String] {
        var paths: [String] = []
        func append(_ path: String) {
            let expanded = expand(path, home: home)
            guard !expanded.isEmpty, !paths.contains(expanded) else { return }
            paths.append(expanded)
        }
        if let configured {
            append(configured)
        }
        append(home.appendingPathComponent(defaultExecutableRelative).path)
        for directory in pathEnvironment.split(separator: ":") where !directory.isEmpty {
            append(URL(fileURLWithPath: String(directory)).appendingPathComponent("orch").path)
        }
        return paths
    }

    public static func firstExecutable(_ paths: [String], isExecutable: (String) -> Bool) -> String? {
        paths.first(where: isExecutable)
    }

    /// Do not spawn when something is already answering on the port.
    public static func plan(
        configured: String?,
        home: URL,
        pathEnvironment: String,
        portOpen: Bool,
        isExecutable: (String) -> Bool
    ) -> OrchestratorLaunchPlan {
        let candidates = candidates(configured: configured, home: home, pathEnvironment: pathEnvironment)
        if portOpen {
            return OrchestratorLaunchPlan(
                phase: .running,
                executable: firstExecutable(candidates, isExecutable: isExecutable),
                candidates: candidates,
                alreadyRunning: true
            )
        }
        guard let executable = firstExecutable(candidates, isExecutable: isExecutable) else {
            return OrchestratorLaunchPlan(phase: .missing, executable: nil, candidates: candidates, alreadyRunning: false)
        }
        return OrchestratorLaunchPlan(phase: .starting, executable: executable, candidates: candidates, alreadyRunning: false)
    }
}

public enum OrchestratorRestartPolicy {
    /// 1s, 2s, 4s, 8s, 16s, then 30s.
    public static func delaySeconds(afterFailure failure: Int) -> Double {
        guard failure > 0 else { return 0 }
        let exponent = min(failure - 1, 5)
        return min(30, pow(2.0, Double(exponent)))
    }
}
