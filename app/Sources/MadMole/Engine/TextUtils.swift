import Foundation

enum TextUtils {
    private static let ansiPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]|\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)|\u{1B}[()][A-Za-z0-9]|\u{1B}[=>78]",
        options: []
    )

    /// Removes terminal escape sequences only; carriage returns stay.
    static func stripEscapes(_ text: String) -> String {
        guard let regex = ansiPattern else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// Removes terminal escape sequences and carriage-return redraws so engine
    /// output reads as plain text.
    static func stripANSI(_ text: String) -> String {
        var value = stripEscapes(text)
        // A spinner redraws a line with \r; keep only what the line ended as.
        if value.contains("\r") {
            value = value.split(separator: "\r", omittingEmptySubsequences: false).last.map(String.init) ?? value
        }
        return value
    }

    /// Parses the engine's human sizes ("1.23GB", "512KB", "40B", "1.5 MB").
    /// Mole uses decimal units, matching Finder.
    static func parseSize(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: " ", with: "")
        guard !trimmed.isEmpty else { return nil }
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("KB", 1e3), ("B", 1)]
        for (suffix, factor) in units where trimmed.hasSuffix(suffix) {
            let number = trimmed.dropLast(suffix.count)
            guard let value = Double(number) else { return nil }
            return Int64(value * factor)
        }
        return Int64(trimmed)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: max(bytes, 0))
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        formatBytes(Int64(clamping: bytes))
    }

    static func formatRate(_ megabytesPerSecond: Double) -> String {
        if megabytesPerSecond >= 1 {
            return String(format: "%.1f MB/s", megabytesPerSecond)
        }
        return String(format: "%.0f KB/s", megabytesPerSecond * 1000)
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value)
    }

    /// True for lines that only draw a rule, such as `=====` or `-----`.
    static func isDecoration(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3 else { return false }
        return trimmed.allSatisfy { "=-─━_*".contains($0) }
    }

    /// Re-formats an engine size string ("1.04GB") the way the app shows
    /// sizes; empty or zero sizes become a dash.
    static func displaySize(_ engineText: String?) -> String {
        guard let text = engineText, let bytes = parseSize(text), bytes > 0 else { return "—" }
        return formatBytes(bytes)
    }

    /// Shortens a path under the home directory to `~/...`.
    static func abbreviatePath(_ path: String) -> String {
        let home = Engine.homeDirectory
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
