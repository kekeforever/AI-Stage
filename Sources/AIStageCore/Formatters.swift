import Foundation

public enum StageFormat {
    public static func memory(_ megabytes: Double) -> String {
        guard megabytes.isFinite, megabytes > 0.5 else { return "—" }
        if megabytes >= 1024 {
            return String(format: "%.1f GB", megabytes / 1024)
        }
        return String(format: "%.0f MB", megabytes.rounded())
    }

    public static func cpu(_ percent: Double) -> String {
        guard percent.isFinite, percent >= 0 else { return "—" }
        return String(format: "%.0f%%", percent.rounded())
    }

    public static func uptime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded(.down))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分钟" }
        if minutes > 0 { return "\(minutes) 分钟" }
        return "\(secs) 秒"
    }

    public static func relative(from date: Date, to now: Date) -> String {
        let delta = now.timeIntervalSince(date)
        if delta < 60 { return "刚刚" }
        let minutes = Int(delta / 60)
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = Int(delta / 3_600)
        if hours < 24 { return "\(hours) 小时前" }
        let days = max(1, Int(delta / 86_400))
        return "\(days) 天前"
    }
}
