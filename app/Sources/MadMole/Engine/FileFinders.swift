import CoreServices
import CryptoKit
import Darwin
import Foundation

/// One file a finder offers. Nothing is changed by finding it; the user picks
/// what goes to the Trash, through the engine's checks.
struct FoundFile: Identifiable, Hashable, Sendable {
    let path: String
    /// Space it takes on disk.
    let size: Int64
    let modified: Date?
    /// When the file was last opened, from Spotlight; nil when unknown.
    let lastUsed: Date?

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
    /// The date age filters compare: last opened, else last changed.
    var lastTouched: Date? { lastUsed ?? modified }
}

/// Walks folders for regular files the finders may offer. Shared rules:
/// hidden files and folders, packages (.app, .photoslibrary, ...), symbolic
/// links and ~/Library are skipped, and so are cloud files whose contents are
/// not on this Mac: they take no space here, and reading one would download it.
struct FileWalker: Sendable {
    var roots: [String]
    var skipped: [String] = [Engine.homeDirectory + "/Library"]
    var minimumBytes: Int64

    static let keys: [URLResourceKey] = [
        .isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
        .fileSizeKey, .contentModificationDateKey,
    ]

    struct Entry: Sendable {
        let path: String
        let size: Int64
        let logicalSize: Int64
        let modified: Date?
        let device: Int32
        let inode: UInt64
    }

    func walk(isCancelled: () -> Bool = { false }) -> [Entry] {
        var entries: [Entry] = []
        // The enumerator reports resolved paths (/var is /private/var), so
        // skip both spellings of each skipped folder.
        var skippedPaths = Set<String>()
        for folder in skipped {
            let trimmed = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
            skippedPaths.insert(trimmed)
            // Foundation's resolvingSymlinksInPath turns /private/var back into
            // /var; realpath gives the spelling the enumerator reports.
            if let real = Self.realPath(trimmed) { skippedPaths.insert(real) }
        }
        let skippedPrefixes = skippedPaths.map { $0 + "/" }
        for root in roots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(
                at: rootURL, includingPropertiesForKeys: Self.keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }
            ) else { continue }
            for case let url as URL in enumerator {
                if isCancelled() { return entries }
                let path = url.path
                if skippedPaths.contains(path) || skippedPrefixes.contains(where: { path.hasPrefix($0) }) {
                    enumerator.skipDescendants()
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: Set(Self.keys)),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let logical = Int64(values.fileSize ?? 0)
                guard logical >= minimumBytes else { continue }
                var info = stat()
                guard lstat(path, &info) == 0 else { continue }
                // SF_DATALESS: the contents live in the cloud, not on this disk.
                if info.st_flags & 0x4000_0000 != 0 { continue }
                let allocated = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? Int(logical))
                entries.append(Entry(path: path, size: allocated, logicalSize: logical,
                                     modified: values.contentModificationDate,
                                     device: info.st_dev, inode: UInt64(info.st_ino)))
            }
        }
        return entries
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// When Spotlight last saw the file opened.
    static func lastUsedDate(_ path: String) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, URL(fileURLWithPath: path) as CFURL),
              let value = MDItemCopyAttribute(item, kMDItemLastUsedDate) else { return nil }
        return value as? Date
    }
}

/// Large files in the home folder, biggest first.
struct LargeFileFinder: Sendable {
    var home: String = Engine.homeDirectory
    var minimumBytes: Int64 = 100 * 1024 * 1024
    var limit = 400

    func find(isCancelled: () -> Bool = { false }) -> [FoundFile] {
        let walker = FileWalker(roots: [home], skipped: [home + "/Library"], minimumBytes: minimumBytes)
        var seen = Set<String>()
        let entries = walker.walk(isCancelled: isCancelled)
            .filter { seen.insert("\($0.device):\($0.inode)").inserted }
            .sorted { $0.size > $1.size }
            .prefix(limit)
        return entries.map { entry in
            FoundFile(path: entry.path, size: entry.size, modified: entry.modified,
                      lastUsed: FileWalker.lastUsedDate(entry.path))
        }
    }
}

/// Files with identical contents. Candidates share a size; a hash of the
/// first and last 64 KB narrows them, and a SHA-256 of the whole file decides.
/// Hard links to one file are a single file and never count as copies.
struct DuplicateFinder: Sendable {
    struct Group: Identifiable, Hashable, Sendable {
        let id: String
        let size: Int64
        var files: [FoundFile]
        /// Space freed by keeping one copy.
        var reclaimable: Int64 { size * Int64(max(files.count - 1, 0)) }
    }

    var roots: [String] = ["Downloads", "Desktop", "Documents", "Pictures", "Movies", "Music"]
        .map { Engine.homeDirectory + "/" + $0 }
    var minimumBytes: Int64 = 1024 * 1024

    func find(isCancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) -> [Group] {
        let walker = FileWalker(roots: roots, skipped: [Engine.homeDirectory + "/Library"], minimumBytes: minimumBytes)
        var seen = Set<String>()
        let entries = walker.walk(isCancelled: isCancelled).filter { seen.insert("\($0.device):\($0.inode)").inserted }
        progress(0.2)

        let bySize = Dictionary(grouping: entries, by: \.logicalSize).values.filter { $0.count > 1 }
        var candidates: [[FileWalker.Entry]] = []
        for group in bySize {
            if isCancelled() { return [] }
            let byEdges = Dictionary(grouping: group) { Self.edgeHash($0.path, size: $0.logicalSize) ?? UUID().uuidString }
            candidates += byEdges.values.filter { $0.count > 1 }
        }
        progress(0.5)

        var groups: [Group] = []
        let total = max(candidates.count, 1)
        for (index, group) in candidates.enumerated() {
            if isCancelled() { return [] }
            let byContent = Dictionary(grouping: group) { Self.fullHash($0.path) ?? UUID().uuidString }
            for (hash, same) in byContent where same.count > 1 {
                let files = same.map { FoundFile(path: $0.path, size: $0.size, modified: $0.modified, lastUsed: nil) }
                    .sorted { ($0.modified ?? .distantFuture) < ($1.modified ?? .distantFuture) }
                groups.append(Group(id: hash, size: same[0].size, files: files))
            }
            progress(0.5 + 0.5 * Double(index + 1) / Double(total))
        }
        return groups.sorted { $0.reclaimable > $1.reclaimable }
    }

    static let edgeLength = 64 * 1024

    static func edgeHash(_ path: String, size: Int64) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let head: Data?
        do {
            head = try handle.read(upToCount: edgeLength)
        } catch {
            return nil
        }
        hasher.update(data: head ?? Data())
        if size > Int64(edgeLength * 2) {
            guard (try? handle.seek(toOffset: UInt64(size) - UInt64(edgeLength))) != nil,
                  let tail = try? handle.read(upToCount: edgeLength) else { return nil }
            hasher.update(data: tail)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func fullHash(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // nil and empty data both mean the end of the file; a throw is a
            // read error.
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 1024 * 1024)
            } catch {
                return nil
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The copies to move to the Trash when one per group is kept: the oldest
    /// stays, as the likeliest original.
    static func allButOldest(_ groups: [Group]) -> Set<String> {
        var picked = Set<String>()
        for group in groups {
            for file in group.files.dropFirst() { picked.insert(file.path) }
        }
        return picked
    }

    /// Groups whose every copy is selected; trashing them would keep none.
    static func fullySelected(_ groups: [Group], selection: Set<String>) -> [Group] {
        groups.filter { group in group.files.allSatisfy { selection.contains($0.path) } }
    }
}
