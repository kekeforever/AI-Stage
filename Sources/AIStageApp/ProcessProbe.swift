#if os(macOS)
import Darwin
import Foundation
import AIStageCore

struct ProbeMeasure {
    var cpuPercent: Double
    var memoryMB: Double
    var uptime: TimeInterval?
    var childCount: Int = 0
    var activeWorkerCount: Int = 0
}

/// Reads per-PID CPU and resident memory. `proc_pidinfo` is preferred; `ps` covers uptime and the fallback.
final class ProcessProbe {
    private var ticks: [Int32: CPUTickSample] = [:]
    private let lock = NSLock()

    func processTree() -> [ProcessNode] {
        let output = run("/bin/ps", ["-axo", "pid=,ppid=,pcpu=,rss=,etime=,comm="])
        return ProcessTree.parsePS(output: output)
    }

    func prune(keeping activePIDs: Set<Int32>) {
        lock.lock()
        ticks = ticks.filter { activePIDs.contains($0.key) }
        lock.unlock()
    }

    func measureTree(root: pid_t, nodes: [ProcessNode], now: Date) -> ProbeMeasure {
        let tree = ProcessTree.aggregate(root: root, nodes: nodes)
        if tree.processCount > 0 {
            return ProbeMeasure(
                cpuPercent: tree.cpuPercent,
                memoryMB: tree.memoryMB,
                uptime: tree.uptime,
                childCount: tree.childCount,
                activeWorkerCount: tree.activeWorkerCount
            )
        }
        return measure(pid: root, fallback: nil, now: now)
    }

    func measure(pid: pid_t, fallback: ProcessSample?, now: Date) -> ProbeMeasure {
        if let task = taskStats(pid: pid, now: now) {
            let cpu = task.hasDelta ? task.cpuPercent : (fallback?.cpuPercent ?? 0)
            return ProbeMeasure(cpuPercent: cpu, memoryMB: task.memoryMB, uptime: fallback?.uptime)
        }
        return ProbeMeasure(
            cpuPercent: fallback?.cpuPercent ?? 0,
            memoryMB: fallback?.residentMemoryMB ?? 0,
            uptime: fallback?.uptime
        )
    }

    private struct TaskRead {
        var cpuPercent: Double
        var memoryMB: Double
        var hasDelta: Bool
    }

    private func taskStats(pid: pid_t, now: Date) -> TaskRead? {
        guard let info = readTaskInfo(pid: pid) else { return nil }
        guard info.resident > 0, info.resident < (1 << 42) else { return nil }
        let sample = CPUTickSample(totalNanoseconds: info.totalNanoseconds, capturedAt: now)
        lock.lock()
        let previous = ticks[pid]
        ticks[pid] = sample
        lock.unlock()
        let cpu: Double
        let hasDelta: Bool
        if let previous {
            cpu = CPUUsage.percent(from: previous, to: sample)
            hasDelta = true
        } else {
            cpu = 0
            hasDelta = false
        }
        return TaskRead(
            cpuPercent: cpu,
            memoryMB: Double(info.resident) / 1024 / 1024,
            hasDelta: hasDelta
        )
    }

    private struct TaskInfoBytes {
        var resident: UInt64
        var totalNanoseconds: UInt64
    }

    /// Layout matches `struct proc_taskinfo` in `<sys/proc_info.h>`.
    private struct ProcTaskInfo {
        var virtualSize: UInt64 = 0
        var residentSize: UInt64 = 0
        var totalUser: UInt64 = 0
        var totalSystem: UInt64 = 0
        var threadsUser: UInt64 = 0
        var threadsSystem: UInt64 = 0
        var policy: Int32 = 0
        var faults: Int32 = 0
        var pageins: Int32 = 0
        var cowFaults: Int32 = 0
        var messagesSent: Int32 = 0
        var messagesReceived: Int32 = 0
        var syscallsMach: Int32 = 0
        var syscallsUnix: Int32 = 0
        var contextSwitches: Int32 = 0
        var threadCount: Int32 = 0
        var runningThreads: Int32 = 0
        var priority: Int32 = 0
    }

    private func readTaskInfo(pid: pid_t) -> TaskInfoBytes? {
        guard let procPidInfo else { return nil }
        var info = ProcTaskInfo()
        let size = Int32(MemoryLayout<ProcTaskInfo>.stride)
        let written = withUnsafeMutablePointer(to: &info) { pointer in
            procPidInfo(pid, 4, 0, UnsafeMutableRawPointer(pointer), size)
        }
        guard written == size else { return nil }
        return TaskInfoBytes(
            resident: info.residentSize,
            totalNanoseconds: info.totalUser &+ info.totalSystem
        )
    }

    private func run(_ launchPath: String, _ arguments: [String]) -> String {
        SubprocessCapture.captureString(executable: URL(fileURLWithPath: launchPath), arguments: arguments)
    }
}

private typealias ProcPidInfoFunc = @convention(c) (
    Int32, Int32, UInt64, UnsafeMutableRawPointer?, Int32
) -> Int32

private let procPidInfo: ProcPidInfoFunc? = {
    let handle = dlopen(nil, RTLD_LAZY)
    guard let symbol = dlsym(handle, "proc_pidinfo") else { return nil }
    return unsafeBitCast(symbol, to: ProcPidInfoFunc.self)
}()
#endif
