import Foundation
import Observation
import SwiftTerm

/// Runs the real `mole clean` in a hidden terminal and shows it natively:
/// the section being cleaned, the engine's admin question with MadMole's own
/// buttons and password field, and the result.
///
/// Every deletion still goes through the engine and its checks. The rows the
/// user unticked reach it as MOLE_CLEAN_SKIP_LIST, which protects them for
/// this run only; a list the engine cannot read stops the run before anything
/// is cleaned.
@MainActor
@Observable
final class CleanRunStore {
    enum Phase: Equatable {
        case idle
        case running
        case finished(exitCode: Int32?)
    }

    enum AdminState: Equatable {
        case none
        /// The engine asks whether to clean system caches.
        case asking
        /// Waiting for Touch ID or for the engine's next prompt.
        case waiting
        case password(retry: Bool)
        case granted
        case skipped
        case failed
    }

    private(set) var phase: Phase = .idle
    private(set) var admin: AdminState = .none
    private(set) var currentSection: String?
    private(set) var sectionsSeen: [String] = []
    /// Sections the preview found, in order; progress is measured against it.
    private(set) var plannedSections: [String] = []
    private(set) var summary: CleanRunParser.Summary?
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?
    private(set) var keptCount = 0
    var console: ConsoleLog?

    var recentLines: [String] { parser.recentLines }

    var isRunning: Bool { phase == .running }

    var progress: Double {
        guard isRunning else { return phase == .idle ? 0 : 1 }
        let planned = Set(plannedSections)
        let done = sectionsSeen.filter { planned.contains($0) }.count
        return min(Double(max(done - 1, 0)) / Double(max(plannedSections.count, 1)), 0.97)
    }

    @ObservationIgnored private var parser = CleanRunParser()
    @ObservationIgnored private var process: LocalProcess?
    @ObservationIgnored private var bridge: ProcessBridge?
    @ObservationIgnored private var skipListURL: URL?
    @ObservationIgnored private var consoleSink: (@Sendable (String) -> Void)?
    @ObservationIgnored private var decoder = UTF8Stream()
    @ObservationIgnored private var onFinish: ((Bool) -> Void)?

    /// Starts `mole clean`. `unticked` are the preview rows to keep.
    func start(unticked: Set<String>, plannedSections: [String], onFinish: ((Bool) -> Void)? = nil) {
        guard !isRunning else { return }
        parser = CleanRunParser()
        decoder = UTF8Stream()
        admin = .none
        currentSection = nil
        sectionsSeen = []
        self.plannedSections = plannedSections
        summary = nil
        startedAt = Date()
        finishedAt = nil
        keptCount = unticked.count
        self.onFinish = onFinish

        var environment = Engine.environmentList(terminal: true)
        if !unticked.isEmpty {
            do {
                let url = try Self.writeSkipList(unticked)
                skipListURL = url
                environment.append("MOLE_CLEAN_SKIP_LIST=\(url.path)")
            } catch {
                // Without the list the engine would clean what the user kept.
                phase = .finished(exitCode: nil)
                summary = CleanRunParser.Summary(
                    heading: "Temizlik başlatılamadı",
                    notes: ["Korunacak öğelerin listesi yazılamadı: \(error.localizedDescription)"]
                )
                return
            }
        }

        console?.append("mo clean" + (unticked.isEmpty ? "" : " (\(unticked.count) öğe korunuyor)"), source: "clean")
        consoleSink = console?.sink(source: "clean")
        phase = .running

        let bridge = ProcessBridge(owner: self)
        self.bridge = bridge
        let process = LocalProcess(delegate: bridge, dispatchQueue: .main)
        self.process = process
        process.startProcess(
            executable: Engine.mole,
            args: ["clean"],
            environment: environment,
            execName: nil,
            currentDirectory: Engine.homeDirectory
        )
    }

    // MARK: Answers to the engine

    /// Clean system caches too: the engine then asks for Touch ID or the
    /// password.
    func allowSystemCleanup() {
        guard admin == .asking else { return }
        admin = .waiting
        parser.answered()
        send("\r")
    }

    /// Clean only the user's own caches.
    func skipSystemCleanup() {
        guard admin == .asking else { return }
        admin = .skipped
        parser.answered()
        send(" ")
    }

    /// Writes the password to sudo's prompt on the hidden terminal. It is not
    /// kept anywhere: the terminal echo is off and the string is dropped here.
    func submitPassword(_ password: String) {
        guard case .password = admin, !password.isEmpty else { return }
        admin = .waiting
        parser.answered()
        send(password + "\n")
    }

    /// Ctrl-C, which the engine treats as a clean cancellation; the process is
    /// stopped if it is still there a few seconds later.
    func cancel() {
        guard isRunning else { return }
        send("\u{03}")
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.isRunning else { return }
            self.process?.terminate()
        }
    }

    func reset() {
        guard !isRunning else { return }
        phase = .idle
        admin = .none
        summary = nil
        currentSection = nil
        sectionsSeen = []
    }

    private func send(_ text: String) {
        process?.send(data: Array(text.utf8)[...])
    }

    // MARK: Process events

    fileprivate func received(_ bytes: ArraySlice<UInt8>) {
        let text = decoder.decode(bytes)
        guard !text.isEmpty else { return }
        for event in parser.feed(text) {
            apply(event)
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: true) {
            let visible = CleanRunParser.visibleText(String(line)).trimmingCharacters(in: .whitespaces)
            if !visible.isEmpty, !visible.lowercased().contains("password") {
                consoleSink?(visible)
            }
        }
    }

    private func apply(_ event: CleanRunParser.Event) {
        switch event {
        case let .section(name):
            currentSection = name
            if !sectionsSeen.contains(name) { sectionsSeen.append(name) }
        case let .prompt(prompt):
            switch prompt {
            case .systemAccess:
                admin = .asking
            case let .password(retry):
                admin = .password(retry: retry)
            }
        case let .admin(outcome):
            switch outcome {
            case .granted: admin = .granted
            case .skipped: admin = .skipped
            case .failed: admin = .failed
            }
        case let .summary(summary):
            self.summary = summary
        }
    }

    fileprivate func terminated(waitStatus: Int32?) {
        guard isRunning else { return }
        let code = waitStatus.flatMap(CleanRunParser.exitCode(fromWaitStatus:))
        phase = .finished(exitCode: code)
        finishedAt = Date()
        // The process and its bridge stay until the next run: the last output
        // (the summary) can arrive after the exit notice.
        if let url = skipListURL {
            try? FileManager.default.removeItem(at: url)
            skipListURL = nil
        }
        if admin == .asking || admin == .waiting {
            admin = .none
        }
        if case .password = admin { admin = .none }
        onFinish?(code == 0)
        onFinish = nil
    }

    // MARK: Helpers

    /// A private file with one unticked path per line.
    static func writeSkipList(_ paths: Set<String>) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MadMole", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent("clean-keep-\(UUID().uuidString).txt")
        let text = paths.sorted().joined(separator: "\n") + "\n"
        guard FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }
}

/// Receives LocalProcess callbacks (on the main queue) for the store.
private final class ProcessBridge: LocalProcessDelegate {
    weak var owner: CleanRunStore?

    init(owner: CleanRunStore) {
        self.owner = owner
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        MainActor.assumeIsolated {
            owner?.terminated(waitStatus: exitCode)
        }
    }

    func dataReceived(slice: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            owner?.received(slice)
        }
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 40, ws_col: 120, ws_xpixel: 0, ws_ypixel: 0)
    }
}
