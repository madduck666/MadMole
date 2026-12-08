import Foundation
import Observation

/// Runs `mole clean --dry-run` without a terminal and reads the candidate list
/// the engine writes. The real cleanup runs in the terminal sheet so the
/// engine's own administrator prompt and safety checks stay in charge.
@MainActor
@Observable
final class CleanStore {
    enum Phase {
        case idle
        case scanning
        case loaded
        case failed(String)

        var isLoaded: Bool {
            if case .loaded = self { return true }
            return false
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var preview: CleanPreview?
    private(set) var lastLine = ""
    private(set) var startedAt: Date?
    private(set) var lastScan: Date?
    /// When the engine last printed anything; drives the "no output for a
    /// while" hint on the scanning screen.
    private(set) var lastActivity: Date?

    /// One `PERF [label] 1.234s` timing the engine writes in --debug runs.
    struct PerfEntry: Identifiable {
        let id = UUID()
        let label: String
        let seconds: Double
    }

    /// The slowest steps of the last verbose scan, slowest first.
    private(set) var perfReport: [PerfEntry] = []
    private(set) var lastScanDuration: TimeInterval?

    static var debugLog: URL {
        Engine.logDirectory.appendingPathComponent("mole_debug_session.log")
    }
    private(set) var systemPreviewIncluded = false

    /// How many sections the engine scans at once. The preview it writes is
    /// the one a sequential scan writes; only the wait is shorter.
    static let previewJobs = 4

    /// Live progress of a parallel scan: sections whose scan is running now,
    /// how many have finished, and the preview of the sections joined so far.
    private(set) var runningSections: [String] = []
    private(set) var sectionsFinished = 0
    private(set) var sectionsTotal = 0
    private(set) var livePreview: CleanPreview?
    private var liveDone = 0

    /// Preview rows the user unticked. The next cleanup keeps them (and the
    /// folders that hold them); a new scan starts with everything ticked.
    private(set) var unticked: Set<String> = []

    func isTicked(_ item: CleanPreview.Item) -> Bool {
        !unticked.contains(item.path)
    }

    func setTicked(_ ticked: Bool, _ items: [CleanPreview.Item]) {
        for item in items {
            if ticked { unticked.remove(item.path) } else { unticked.insert(item.path) }
        }
    }

    var console: ConsoleLog?
    private var task: Task<Void, Never>?

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    func scan(verbose: Bool = false) {
        guard !isScanning else { return }
        let arguments = ["clean", "--dry-run"] + (verbose ? ["--debug"] : [])
        if verbose { console?.isVisible = true }
        perfReport = []
        phase = .scanning
        lastLine = ""
        let started = Date()
        startedAt = started
        lastActivity = started
        systemPreviewIncluded = false
        runningSections = []
        sectionsFinished = 0
        sectionsTotal = 0
        livePreview = nil
        liveDone = 0
        unticked = []
        console?.append("mo " + arguments.joined(separator: " "), source: "clean")
        let consoleSink = console?.sink(source: "clean")
        var environment = Engine.environment(terminal: false)
        environment["MOLE_CLEAN_PREVIEW_JOBS"] = String(Self.previewJobs)
        task = Task {
            do {
                let result = try await CommandRunner.run(Engine.mole, arguments, environment: environment) { line in
                    if !line.hasPrefix(PreviewProgress.prefix) {
                        consoleSink?(line)
                    }
                    Task { @MainActor in self.noteLine(line) }
                }
                self.finish(result: result, startedAt: started)
                self.lastScanDuration = Date().timeIntervalSince(started)
                if verbose {
                    self.perfReport = Self.perfEntries(sessionStartedAfter: started)
                }
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = preview == nil ? .idle : .loaded
    }

    /// Reads the PERF timings of the newest debug session in the engine log.
    /// The engine empties the log when a --debug run starts, so an offset
    /// taken before the scan points into the old, longer file and skips most
    /// of the new timings; the session header marks where this run begins.
    static func perfEntries(sessionStartedAfter started: Date) -> [PerfEntry] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: debugLog.path)
        guard let modified = attributes?[.modificationDate] as? Date,
              modified >= started.addingTimeInterval(-2),
              let data = try? Data(contentsOf: debugLog) else { return [] }
        var text = String(decoding: data, as: UTF8.self)
        if let header = text.range(of: "Mole Debug Session", options: .backwards) {
            text = String(text[header.upperBound...])
        }
        var entries: [PerfEntry] = []
        for line in text.split(separator: "\n") {
            guard let start = line.range(of: "PERF ["),
                  let close = line.range(of: "] ", range: start.upperBound..<line.endIndex) else { continue }
            let label = String(line[start.upperBound..<close.lowerBound])
            let rest = line[close.upperBound...].trimmingCharacters(in: .whitespaces)
            guard rest.hasSuffix("s"), let seconds = Double(rest.dropLast()) else { continue }
            entries.append(PerfEntry(label: label, seconds: seconds))
        }
        return entries.sorted { $0.seconds > $1.seconds }
    }

    /// A short plain-text report of the slowest steps, to paste into a message.
    var perfReportText: String {
        var lines = ["MadMole ayrıntılı tarama"]
        if let duration = lastScanDuration {
            lines.append("Toplam süre: \(Int(duration)) sn")
        }
        lines.append("En yavaş adımlar:")
        for (index, entry) in perfReport.prefix(20).enumerated() {
            lines.append(String(format: "%2d. %@ — %.1f sn", index + 1, entry.label, entry.seconds))
        }
        return lines.joined(separator: "\n")
    }

    private func noteLine(_ line: String) {
        if let progress = PreviewProgress.parse(line) {
            apply(progress)
            return
        }
        let text = TextUtils.stripANSI(line).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        lastActivity = Date()
        guard !TextUtils.isDecoration(text) else { return }
        lastLine = text
        if text.contains("system preview included") {
            systemPreviewIncluded = true
        }
    }

    private func apply(_ progress: PreviewProgress) {
        guard isScanning else { return }
        lastActivity = Date()
        switch progress {
        case let .started(section, _, total):
            sectionsTotal = total
            if !runningSections.contains(section) { runningSections.append(section) }
        case let .ended(section):
            runningSections.removeAll { $0 == section }
            sectionsFinished += 1
        case let .joined(_, done, total, partialList):
            sectionsTotal = total
            loadLivePreview(partialList, done: done)
        }
    }

    /// Reads the engine's partial list off the main thread; an older list
    /// that arrives late never replaces a newer one.
    private func loadLivePreview(_ path: String, done: Int) {
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        Task.detached(priority: .utility) { [weak self] in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            let parsed = CleanPreview.parse(text)
            await MainActor.run {
                guard let self, self.isScanning, done >= self.liveDone else { return }
                self.liveDone = done
                self.livePreview = parsed
            }
        }
    }

    private func finish(result: CommandResult, startedAt: Date) {
        task = nil
        if Task.isCancelled {
            phase = preview == nil ? .idle : .loaded
            return
        }
        guard result.succeeded else {
            phase = .failed(CommandError.failed(status: result.status, message: result.stderr.isEmpty ? lastLine : result.stderr).localizedDescription)
            return
        }
        let file = Engine.cleanPreviewFile
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let modified = attributes?[.modificationDate] as? Date
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let modified, modified >= startedAt.addingTimeInterval(-2) else {
            // Nothing to clean leaves no fresh list behind.
            preview = CleanPreview(sections: [], generatedAt: Date())
            lastScan = Date()
            phase = .loaded
            return
        }
        var parsed = CleanPreview.parse(text)
        parsed.generatedAt = modified
        preview = parsed
        lastScan = Date()
        phase = .loaded
    }
}
