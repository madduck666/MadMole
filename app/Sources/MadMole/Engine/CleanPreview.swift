import Foundation

/// The candidate list `mole clean --dry-run` writes to
/// `~/.config/mole/clean-list.txt`:
///
///     === Section ===
///     /path  # 1.23GB, 3 items
///     /path  # size unknown, counted under /parent
struct CleanPreview {
    struct Item: Identifiable, Hashable {
        let path: String
        let sizeBytes: Int64?
        let itemCount: Int
        let coveredBy: String?
        var id: String { path }
    }

    struct Section: Identifiable {
        let name: String
        var items: [Item]
        var id: String { name }

        /// Bytes this section adds to the total; rows inside another measured
        /// row are already counted there.
        var countedBytes: Int64 {
            items.filter { $0.coveredBy == nil }.reduce(0) { $0 + ($1.sizeBytes ?? 0) }
        }

        var countedItems: Int {
            items.filter { $0.coveredBy == nil }.reduce(0) { $0 + $1.itemCount }
        }
    }

    var sections: [Section]
    var generatedAt: Date?

    var totalBytes: Int64 { sections.reduce(0) { $0 + $1.countedBytes } }
    var totalItems: Int { sections.reduce(0) { $0 + $1.countedItems } }
    var hasUnknownSizes: Bool {
        sections.contains { $0.items.contains { $0.sizeBytes == nil && $0.coveredBy == nil } }
    }

    static func parse(_ text: String) -> CleanPreview {
        var sections: [Section] = []
        var current: Section?

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("=== "), line.hasSuffix(" ===") {
                if let section = current { sections.append(section) }
                let name = String(line.dropFirst(4).dropLast(4))
                current = Section(name: name, items: [])
                continue
            }
            guard let item = parseItem(line) else { continue }
            if current == nil { current = Section(name: "Diğer", items: []) }
            current?.items.append(item)
        }
        if let section = current { sections.append(section) }

        // A section name can repeat when the engine revisits it; merge them.
        var merged: [Section] = []
        for section in sections {
            if let index = merged.firstIndex(where: { $0.name == section.name }) {
                merged[index].items.append(contentsOf: section.items)
            } else {
                merged.append(section)
            }
        }
        return CleanPreview(sections: merged.filter { !$0.items.isEmpty }, generatedAt: nil)
    }

    private static func parseItem(_ line: String) -> Item? {
        guard let marker = line.range(of: "  # ", options: .backwards) else {
            return Item(path: line, sizeBytes: nil, itemCount: 1, coveredBy: nil)
        }
        let path = String(line[..<marker.lowerBound])
        let detail = String(line[marker.upperBound...])
        var size: Int64?
        var count = 1
        var coveredBy: String?

        for part in detail.components(separatedBy: ", ") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            if piece == "size unknown" {
                size = nil
            } else if piece.hasSuffix(" items"), let value = Int(piece.dropLast(" items".count)) {
                count = value
            } else if piece.hasPrefix("counted under ") {
                coveredBy = String(piece.dropFirst("counted under ".count))
            } else if let bytes = TextUtils.parseSize(piece) {
                size = bytes
            }
        }
        return Item(path: path, sizeBytes: size, itemCount: count, coveredBy: coveredBy)
    }
}

/// A progress line `mole clean --dry-run` prints when MadMole asks for a
/// parallel preview (MOLE_CLEAN_PREVIEW_JOBS). Sections scan at the same time;
/// a section *ends* when its own scan finishes and is *done* once every
/// section before it is done too, and then its rows are in the partial list.
enum PreviewProgress: Equatable {
    case started(section: String, number: Int, total: Int)
    case ended(section: String)
    case joined(section: String, done: Int, total: Int, partialList: String)

    static let prefix = "@@mole-preview\t"

    static func parse(_ line: String) -> PreviewProgress? {
        guard line.hasPrefix(prefix) else { return nil }
        let fields = line.dropFirst(prefix.count)
            .split(separator: "\t", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .newlines) }
        guard let kind = fields.first, fields.count >= 2, !fields[1].isEmpty else { return nil }
        switch kind {
        case "start":
            guard fields.count >= 4, let number = Int(fields[2]), let total = Int(fields[3]) else { return nil }
            return .started(section: fields[1], number: number, total: total)
        case "end":
            return .ended(section: fields[1])
        case "done":
            guard fields.count >= 5, let done = Int(fields[2]), let total = Int(fields[3]) else { return nil }
            return .joined(section: fields[1], done: done, total: total, partialList: fields[4])
        default:
            return nil
        }
    }
}

