import Foundation

/// Reads the dry-run summaries the one-button Smart Scan combines with the
/// clean preview and the leftover finder.
enum SmartScanSummary {
    /// `mo installer --dry-run`: "Would remove 3 installers, free 812.40MB".
    static func installers(_ lines: [String]) -> (count: Int, bytes: Int64)? {
        for line in lines.reversed() {
            guard let range = line.range(of: #"Would remove (\d+) installers?, free ([0-9.]+)MB"#, options: .regularExpression) else { continue }
            let match = String(line[range])
            let numbers = match.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).filter { !$0.isEmpty }
            guard numbers.count >= 2, let count = Int(numbers[0]), let megabytes = Double(numbers[1]) else { return nil }
            return (count, Int64(megabytes * 1024 * 1024))
        }
        return nil
    }

    /// `mo optimize --dry-run`: "Would apply 7 optimizations".
    static func optimizations(_ lines: [String]) -> Int? {
        for line in lines.reversed() {
            guard let range = line.range(of: #"Would apply (\d+) optimizations?"#, options: .regularExpression) else { continue }
            let digits = line[range].filter(\.isNumber)
            return Int(digits)
        }
        return nil
    }
}
