import Foundation

public struct ProcessNode: Equatable, Sendable {
    public var pid: Int32
    public var parentPID: Int32
    public var cpuPercent: Double
    public var residentMemoryMB: Double
    public var command: String
    public var uptime: TimeInterval?

    public init(
        pid: Int32,
        parentPID: Int32,
        cpuPercent: Double,
        residentMemoryMB: Double,
        command: String,
        uptime: TimeInterval? = nil
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.cpuPercent = cpuPercent
        self.residentMemoryMB = residentMemoryMB
        self.command = command
        self.uptime = uptime
    }
}

public struct ProcessTreeSnapshot: Equatable, Sendable {
    public var rootPID: Int32
    public var cpuPercent: Double
    public var memoryMB: Double
    public var processCount: Int
    public var childCount: Int
    public var activeWorkerCount: Int
    public var uptime: TimeInterval?

    public init(
        rootPID: Int32,
        cpuPercent: Double,
        memoryMB: Double,
        processCount: Int,
        childCount: Int,
        activeWorkerCount: Int,
        uptime: TimeInterval?
    ) {
        self.rootPID = rootPID
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.processCount = processCount
        self.childCount = childCount
        self.activeWorkerCount = activeWorkerCount
        self.uptime = uptime
    }

    public static func empty(root: Int32) -> ProcessTreeSnapshot {
        ProcessTreeSnapshot(
            rootPID: root,
            cpuPercent: 0,
            memoryMB: 0,
            processCount: 0,
            childCount: 0,
            activeWorkerCount: 0,
            uptime: nil
        )
    }
}

public enum ProcessTree {
    /// Tool and helper names spawned by Codex, Claude, DeepSeek Harness, Grok Bot, and MiniMax Code.
    public static let workerCommands: Set<String> = [
        "node", "nodejs", "python", "python3", "codex", "git", "bash", "zsh", "sh",
        "swift", "swiftc", "cargo", "npm", "npx", "pnpm", "yarn", "bun", "ruby",
        "go", "rustc", "clang", "make", "rg", "deno", "java", "ollama", "uv"
    ]

    /// A named tool counts once it is clearly scheduled. Any other descendant counts once it uses a full percent.
    public static let namedWorkerCPU = 0.4
    public static let unnamedWorkerCPU = 1.0

    /// `ps -axo pid=,ppid=,pcpu=,rss=,etime=,comm=`. RSS is kilobytes. `comm` may contain spaces.
    public static func parsePS(output: String) -> [ProcessNode] {
        var nodes: [ProcessNode] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let parts = line.split(maxSplits: 5, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 5,
                  let pid = Int32(parts[0]),
                  let parent = Int32(parts[1]),
                  let cpu = Double(parts[2]),
                  let rssKB = Double(parts[3]),
                  cpu.isFinite,
                  rssKB.isFinite
            else { continue }
            let command = parts.count >= 6 ? parts[5] : ""
            let uptime = UptimeParser.parseEtime(parts[4])
            nodes.append(
                ProcessNode(
                    pid: pid,
                    parentPID: parent,
                    cpuPercent: cpu,
                    residentMemoryMB: rssKB / 1024,
                    command: command,
                    uptime: uptime
                )
            )
        }
        return nodes
    }

    public static func isActiveWorker(command: String, cpuPercent: Double) -> Bool {
        let base = command
            .split(separator: "/")
            .last
            .map(String.init)?
            .lowercased() ?? command.lowercased()
        let known = workerCommands.contains(base)
        if known && cpuPercent >= namedWorkerCPU { return true }
        return cpuPercent >= unnamedWorkerCPU
    }

    /// Root plus every descendant. Cycles and a missing root produce a partial or empty tree.
    public static func aggregate(root: Int32, nodes: [ProcessNode]) -> ProcessTreeSnapshot {
        guard nodes.contains(where: { $0.pid == root }) else {
            return .empty(root: root)
        }
        var children: [Int32: [ProcessNode]] = [:]
        var byPID: [Int32: ProcessNode] = [:]
        for node in nodes {
            byPID[node.pid] = node
            children[node.parentPID, default: []].append(node)
        }
        guard let rootNode = byPID[root] else { return .empty(root: root) }

        var included: [ProcessNode] = []
        var stack: [Int32] = [root]
        var seen: Set<Int32> = []
        while let pid = stack.popLast() {
            if seen.contains(pid) { continue }
            seen.insert(pid)
            guard let node = byPID[pid] else { continue }
            included.append(node)
            for child in children[pid] ?? [] where child.pid != pid {
                stack.append(child.pid)
            }
        }

        let workers = included.filter { $0.pid != root && isActiveWorker(command: $0.command, cpuPercent: $0.cpuPercent) }
        let cpu = included.reduce(0) { $0 + $1.cpuPercent }
        let memory = included.reduce(0) { $0 + $1.residentMemoryMB }
        return ProcessTreeSnapshot(
            rootPID: root,
            cpuPercent: cpu,
            memoryMB: memory,
            processCount: included.count,
            childCount: max(0, included.count - 1),
            activeWorkerCount: workers.count,
            uptime: rootNode.uptime
        )
    }
}
