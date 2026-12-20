import Foundation

public enum ByteFormat {
    public static func speed(_ bytesPerSecond: Int64) -> String {
        let parts = speedComponents(bytesPerSecond)
        return "\(parts.value) \(parts.unit)"
    }

    static func speedComponents(_ bytesPerSecond: Int64) -> (value: String, unit: String) {
        let val = Double(max(bytesPerSecond, 0))
        if val < 1024 { return (String(Int(val)), "B/s") }
        if val < 1024 * 1024 { return (String(format: "%.1f", val / 1024), "KB/s") }
        if val < 1024 * 1024 * 1024 { return (String(format: "%.2f", val / (1024 * 1024)), "MB/s") }
        return (String(format: "%.2f", val / (1024 * 1024 * 1024)), "GB/s")
    }

    /// Fixed-width friendly compact speed for menu bar & HUD capsule
    public static func compactSpeed(_ bytesPerSecond: Int64) -> String {
        let val = Double(max(bytesPerSecond, 0))
        if val < 1024 {
            return String(format: "%3d B/s", Int(val))
        } else if val < 1024 * 100 {
            return String(format: "%.1f K/s", val / 1024.0)
        } else if val < 1024 * 1024 {
            return String(format: "%.0f K/s", val / 1024.0)
        } else if val < 1024 * 1024 * 100 {
            return String(format: "%.1f M/s", val / (1024.0 * 1024.0))
        } else if val < 1024 * 1024 * 1024 {
            return String(format: "%.0f M/s", val / (1024.0 * 1024.0))
        } else {
            return String(format: "%.1f G/s", val / (1024.0 * 1024.0 * 1024.0))
        }
    }

    /// Ultra-short format for single-line menu bar mode
    public static func miniSpeed(_ bytesPerSecond: Int64) -> String {
        let val = Double(max(bytesPerSecond, 0))
        if val < 1024 {
            return "\(Int(val))B"
        } else if val < 1024 * 1024 {
            return String(format: "%.0fK", val / 1024.0)
        } else if val < 100 * 1024 * 1024 {
            return String(format: "%.1fM", val / (1024.0 * 1024.0))
        } else if val < 1024 * 1024 * 1024 {
            return String(format: "%.0fM", val / (1024.0 * 1024.0))
        } else {
            return String(format: "%.1fG", val / (1024.0 * 1024.0 * 1024.0))
        }
    }

    public static func bytes(_ count: Int64) -> String {
        let val = Double(max(count, 0))
        if val < 1024 {
            return "\(Int(val)) B"
        } else if val < 1024 * 1024 {
            return String(format: "%.1f KB", val / 1024.0)
        } else if val < 1024 * 1024 * 1024 {
            return String(format: "%.2f MB", val / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB", val / (1024.0 * 1024.0 * 1024.0))
        }
    }

    public static func relativeDuration(since date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \((seconds % 3600) / 60)m"
    }
}
