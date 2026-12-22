import Foundation

/// Cage Desktop keeps idle sessions marked "running". Observe recent writes
/// and changes to aggregate usage instead of the VM or terminal lifetime.
public struct CageActivity {
    private struct Usage: Decodable {
        struct Snapshot: Decodable {
            struct Entry: Decodable {
                let date: String
                let requests: Int
                let output_tokens: Int
            }
            let today: String
            let days: [Entry]
        }
        let snapshot: Snapshot
    }

    private var previous: (day: String, requests: Int, output: Int)?
    private var lastIncrease: Date?
    public init() {}

    public mutating func observe(sessionWrite: Date?, usage: Data?, now: Date) -> SessionReading {
        if let usage, let snapshot = try? JSONDecoder().decode(Usage.self, from: usage).snapshot {
            let today = snapshot.days.filter { $0.date == snapshot.today }
            let requests = today.reduce(0) { $0 + $1.requests }
            let output = today.reduce(0) { $0 + $1.output_tokens }
            if let previous, previous.day == snapshot.today,
               requests > previous.requests || output > previous.output {
                lastIncrease = now
            }
            previous = (snapshot.today, requests, output)
        }
        if let sessionWrite, (0...65).contains(now.timeIntervalSince(sessionWrite)) {
            return SessionReading(activity: .running, detail: "Cage 会话近期有写入，推测任务正在执行")
        }
        if let lastIncrease, (0...65).contains(now.timeIntervalSince(lastIncrease)) {
            return SessionReading(activity: .running, detail: "Cage 请求数或输出用量近期增加")
        }
        return .quiet
    }
}
