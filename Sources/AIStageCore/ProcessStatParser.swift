import Foundation

public enum CPUUsage {
    /// CPU time delta as a percentage of a single core (100 means one core fully busy).
    public static func percent(
        from previous: CPUTickSample,
        to current: CPUTickSample,
        maxPercent: Double = 1600
    ) -> Double {
        let elapsed = current.capturedAt.timeIntervalSince(previous.capturedAt)
        guard elapsed > 0.01 else { return 0 }
        guard current.totalNanoseconds >= previous.totalNanoseconds else { return 0 }
        let busySeconds = Double(current.totalNanoseconds - previous.totalNanoseconds) / 1_000_000_000
        let value = (busySeconds / elapsed) * 100
        guard value.isFinite else { return 0 }
        return min(max(value, 0), maxPercent)
    }
}

public enum UptimeParser {
    /// Parses macOS `ps` etime: `mm:ss`, `hh:mm:ss`, or `dd-hh:mm:ss`.
    public static func parseEtime(_ raw: String) -> TimeInterval? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let dayParts = text.split(separator: "-", maxSplits: 1).map(String.init)
        let days: Int
        let clock: String
        if dayParts.count == 2 {
            guard let parsedDays = Int(dayParts[0]), parsedDays >= 0 else { return nil }
            days = parsedDays
            clock = dayParts[1]
        } else {
            days = 0
            clock = dayParts[0]
        }
        let pieces = clock.split(separator: ":").map(String.init)
        guard pieces.count == 2 || pieces.count == 3 else { return nil }
        let numbers = pieces.compactMap(Int.init)
        guard numbers.count == pieces.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        let hours: Int
        let minutes: Int
        let seconds: Int
        if numbers.count == 2 {
            hours = 0
            minutes = numbers[0]
            seconds = numbers[1]
        } else {
            hours = numbers[0]
            minutes = numbers[1]
            seconds = numbers[2]
        }
        guard minutes < 60, seconds < 60 else { return nil }
        return TimeInterval(days * 86_400 + hours * 3_600 + minutes * 60 + seconds)
    }
}

public enum ProcessStatParser {
    /// Parses `ps -ax -o pid=,pcpu=,rss=,etime=`. RSS is kilobytes, as on macOS.
    public static func parsePS(output: String) -> [ProcessSample] {
        var samples: [ProcessSample] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 3,
                  let pid = Int32(parts[0]),
                  let cpu = Double(parts[1]),
                  let rssKB = Double(parts[2]),
                  cpu.isFinite,
                  rssKB.isFinite
            else { continue }
            let uptime = parts.count >= 4 ? UptimeParser.parseEtime(parts[3]) : nil
            samples.append(
                ProcessSample(
                    pid: pid,
                    cpuPercent: cpu,
                    residentMemoryMB: rssKB / 1024,
                    uptime: uptime
                )
            )
        }
        return samples
    }
}
