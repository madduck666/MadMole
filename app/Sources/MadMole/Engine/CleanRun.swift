import Foundation

/// Reads the output of a real `mole clean` that runs in a hidden terminal.
///
/// The cleanup runs in a pseudo-terminal, not a pipe, so the engine keeps its
/// interactive path: it asks whether to clean system caches, and sudo asks for
/// the password (or Touch ID) on that terminal. macOS ties a sudo session to
/// its terminal, so the answer has to reach the engine there; MadMole shows
/// its own buttons and password field and writes the answer to the terminal.
///
/// The parser is fed raw terminal bytes as text and reports what the app
/// shows: the section being cleaned, a question the engine is waiting on, and
/// the final summary.
struct CleanRunParser {
    enum Prompt: Equatable {
        /// "System caches need sudo. Enter continue, Space skip:"
        case systemAccess
        /// sudo's own password prompt; `retry` after a wrong password.
        case password(retry: Bool)
    }

    enum Event: Equatable {
        case section(String)
        case prompt(Prompt)
        /// The engine answered the admin question: granted, skipped or failed.
        case admin(AdminOutcome)
        case summary(Summary)
    }

    enum AdminOutcome: Equatable {
        case granted
        case skipped
        case failed
    }

    struct Summary: Equatable {
        /// "Cleanup complete", "Cleanup cancelled", ...
        var heading: String
        /// "Tracked cleanup: 1.2GB": as the engine wrote it, "+" included.
        var cleanedText: String?
        var cleanedBytes: Int64?
        var itemsCleaned: Int?
        /// "Free space: 67.33GB (+27.67GB)"
        var freeSpace: String?
        var freeSpaceChange: String?
        /// Every other line of the block, as written.
        var notes: [String] = []

        var succeeded: Bool {
            let lower = heading.lowercased()
            return lower.contains("complete") && !lower.contains("incomplete")
        }
    }

    /// Section names `mo clean` prints, so a question that also starts with
    /// the arrow is never read as a section.
    static let sectionNames: Set<String> = [
        "System", "User essentials", "App caches", "Browsers", "Cloud & Office",
        "Developer tools", "Apps & utilities", "Virtualization", "Application Support",
        "App leftovers", "Device backups & firmware", "Time Machine", "Large files",
        "Project artifacts", "External volume", "Apple Silicon updates",
    ]

    /// The last lines the engine printed, for the details view.
    private(set) var recentLines: [String] = []
    static let recentLimit = 400

    private var pending = ""
    private var openPrompt: Prompt?
    /// The question the app answered on the current, unfinished line; it is
    /// not reported again while the engine is still writing that line.
    private var answeredPrompt: Prompt?
    private var sawWrongPassword = false
    private var summaryLines: [String]?
    private var dividerCount = 0

    mutating func feed(_ chunk: String) -> [Event] {
        var events: [Event] = []
        // Swift reads "\r\n" as one Character, which never equals "\n", and a
        // terminal ends every line that way; fold it to "\n" before splitting.
        // A pair split across two reads is joined here first.
        pending += chunk
        if pending.contains("\r\n") {
            pending = pending.replacingOccurrences(of: "\r\n", with: "\n")
        }
        while let newline = pending.firstIndex(where: { $0 == "\n" }) {
            let raw = String(pending[..<newline])
            pending = String(pending[pending.index(after: newline)...])
            answeredPrompt = nil
            handle(line: Self.visibleText(raw), events: &events)
        }
        // A question waits on an unfinished line.
        let partial = Self.visibleText(pending)
        if let prompt = Self.prompt(in: partial, retry: sawWrongPassword), prompt != openPrompt, prompt != answeredPrompt {
            openPrompt = prompt
            events.append(.prompt(prompt))
        }
        return events
    }

    /// The app answered the open question; the next one is reported again.
    mutating func answered() {
        if let openPrompt { answeredPrompt = openPrompt }
        openPrompt = nil
    }

    private mutating func handle(line: String, events: inout [Event]) {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        remember(text)

        if text.hasPrefix("Sorry, try again") {
            sawWrongPassword = true
            return
        }
        if text.contains("System caches need sudo") {
            openPrompt = nil
            if text.hasSuffix("Skipped") {
                events.append(.admin(.skipped))
            }
            return
        }
        if text.contains("Admin access granted") || text.contains("Admin access already available") {
            openPrompt = nil
            sawWrongPassword = false
            events.append(.admin(.granted))
            return
        }
        if text.hasPrefix("Authentication failed") {
            openPrompt = nil
            sawWrongPassword = false
            events.append(.admin(.failed))
            return
        }
        if Self.prompt(in: text, retry: false) != nil {
            // A password prompt that ended its line was answered.
            openPrompt = nil
            return
        }

        if text.allSatisfy({ $0 == "=" }), text.count >= 10 {
            dividerCount += 1
            if summaryLines == nil {
                summaryLines = []
            } else if let lines = summaryLines {
                summaryLines = nil
                if let summary = Self.summary(from: lines) {
                    events.append(.summary(summary))
                }
            }
            return
        }
        if summaryLines != nil {
            summaryLines?.append(text)
            return
        }

        if text.hasPrefix("➤ ") {
            let name = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if Self.sectionNames.contains(name) {
                events.append(.section(name))
            }
        }
    }

    private mutating func remember(_ line: String) {
        recentLines.append(line)
        if recentLines.count > Self.recentLimit {
            recentLines.removeFirst(recentLines.count - Self.recentLimit)
        }
    }

    // MARK: Pure helpers

    /// What a terminal line shows: escape sequences removed and only the last
    /// text a carriage return left on it. A terminal ends every line with
    /// "\r\n" and the engine's spinners rewrite a line after "\r", so the
    /// visible text is the last nonblank piece between carriage returns.
    static func visibleText(_ raw: String) -> String {
        let plain = TextUtils.stripEscapes(raw).replacingOccurrences(of: "\r\n", with: "\n")
        let pieces = plain.split(separator: "\r", omittingEmptySubsequences: false)
        if let last = pieces.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return String(last)
        }
        return ""
    }

    static func prompt(in text: String, retry: Bool) -> Prompt? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("System caches need sudo"), trimmed.hasSuffix("skip:") {
            return .systemAccess
        }
        let lower = trimmed.lowercased()
        if lower.hasSuffix(":"), lower.contains("password") || lower.contains("parola") || lower.contains("şifre") {
            return .password(retry: retry)
        }
        return nil
    }

    static func summary(from lines: [String]) -> Summary? {
        guard let heading = lines.first else { return nil }
        var summary = Summary(heading: heading)
        for line in lines.dropFirst() {
            if line.hasPrefix("Tracked cleanup:") {
                let parts = line.dropFirst("Tracked cleanup:".count).components(separatedBy: "|")
                let size = parts[0].trimmingCharacters(in: .whitespaces)
                summary.cleanedText = size
                summary.cleanedBytes = TextUtils.parseSize(size.replacingOccurrences(of: "+", with: ""))
                for part in parts.dropFirst() {
                    let piece = part.trimmingCharacters(in: .whitespaces)
                    if piece.hasPrefix("Items cleaned:") {
                        summary.itemsCleaned = Int(piece.dropFirst("Items cleaned:".count).trimmingCharacters(in: .whitespaces))
                    }
                }
            } else if line.hasPrefix("Free space:") {
                let value = line.dropFirst("Free space:".count).trimmingCharacters(in: .whitespaces)
                if let open = value.firstIndex(of: "("), value.hasSuffix(")") {
                    summary.freeSpace = value[..<open].trimmingCharacters(in: .whitespaces)
                    summary.freeSpaceChange = String(value[value.index(after: open)..<value.index(before: value.endIndex)])
                } else {
                    summary.freeSpace = value
                }
            } else {
                summary.notes.append(line)
            }
        }
        return summary
    }

    /// The exit code inside a `waitpid` status, or nil for a signal.
    static func exitCode(fromWaitStatus status: Int32) -> Int32? {
        if status & 0x7f == 0 { return (status >> 8) & 0xff }
        return nil
    }
}

extension CleanPreview {
    /// True when the engine leaves `path` alone because of the unticked rows:
    /// the row itself, anything inside it, and any folder that holds it (the
    /// engine's whitelist keeps a folder whole when something inside is kept).
    static func isKept(_ path: String, by unticked: Set<String>) -> Bool {
        if unticked.isEmpty { return false }
        if unticked.contains(path) { return true }
        for kept in unticked {
            if path.hasPrefix(kept + "/") || kept.hasPrefix(path + "/") { return true }
        }
        return false
    }

    /// Whether a row adds to the selection: it is not kept, and it is not
    /// counted inside a measured folder that is still cleaned.
    static func counts(_ item: Item, unticked: Set<String>) -> Bool {
        guard !isKept(item.path, by: unticked) else { return false }
        guard let parent = item.coveredBy else { return true }
        return isKept(parent, by: unticked)
    }

    func selectedBytes(unticked: Set<String>) -> Int64 {
        sections.reduce(0) { $0 + $1.selectedBytes(unticked: unticked) }
    }

    func selectedItems(unticked: Set<String>) -> Int {
        sections.reduce(0) { total, section in
            total + section.items.filter { Self.counts($0, unticked: unticked) }.reduce(0) { $0 + $1.itemCount }
        }
    }
}

extension CleanPreview.Section {
    func selectedBytes(unticked: Set<String>) -> Int64 {
        items.filter { CleanPreview.counts($0, unticked: unticked) }.reduce(0) { $0 + ($1.sizeBytes ?? 0) }
    }
}

/// Decodes UTF-8 that may arrive split across terminal reads.
struct UTF8Stream {
    private var carry: [UInt8] = []

    mutating func decode(_ bytes: ArraySlice<UInt8>) -> String {
        var data = carry + bytes
        carry = []
        // Keep an incomplete trailing sequence for the next read.
        var cut = data.count
        var back = 0
        while back < 4, cut - back - 1 >= 0 {
            let byte = data[cut - back - 1]
            if byte & 0xC0 == 0x80 {
                back += 1
                continue
            }
            let need: Int
            switch byte {
            case 0x00...0x7F: need = 1
            case 0xC0...0xDF: need = 2
            case 0xE0...0xEF: need = 3
            case 0xF0...0xF7: need = 4
            default: need = 1
            }
            if back + 1 < need { cut = cut - back - 1 }
            break
        }
        if cut < data.count {
            carry = Array(data[cut...])
            data.removeSubrange(cut...)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

