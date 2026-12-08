// Logic tests for MadMole's external-disk move, app-data sizing and leftover
// finder. Built with plain swiftc against the engine-facing sources, so they
// run with Command Line Tools alone (no Xcode, no XCTest):
//
//   app/Tests/run_logic_tests.sh
//
// Every case works in a throwaway folder. Trash moves go to the engine's
// test-only Trash folder (MOLE_TEST_TRASH_DIR with MOLE_TEST_NO_AUTH=1) under
// a fixture HOME, so no real file is touched.
// Exit: 0 all passed, 1 a case failed.

import Foundation

setvbuf(stdout, nil, _IONBF, 0)

var failures = 0
var current = ""

@MainActor
func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL [\(current)] line \(line): \(message)")
    }
}

@MainActor
func test(_ name: String, _ body: () async throws -> Void) async {
    current = name
    let before = failures
    do {
        try await body()
    } catch {
        failures += 1
        print("  FAIL [\(name)] threw: \(error)")
    }
    print((failures == before ? "ok   " : "FAIL ") + name)
}

/// A throwaway folder for one case, removed afterwards.
final class Fixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("madmole-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }
    func path(_ relative: String) -> String { url(relative).path }

    @discardableResult
    func folder(_ relative: String, age days: Double? = nil) throws -> URL {
        let url = url(relative)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let days { try setAge(url, days: days) }
        return url
    }

    @discardableResult
    func file(_ relative: String, _ contents: String = "x", age days: Double? = nil) throws -> URL {
        let url = url(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        if let days { try setAge(url, days: days) }
        return url
    }

    func setAge(_ url: URL, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)],
                                              ofItemAtPath: url.path)
    }

    /// The helper against this checkout's engine, with a fixture HOME whose
    /// protected-path list is `whitelist`.
    func helper(whitelist: [String]) throws -> EngineHelper {
        try folder("home")
        try folder("trash")
        try file("home/.config/mole/whitelist", whitelist.joined(separator: "\n") + "\n")
        var environment = Engine.environment(terminal: false)
        environment["HOME"] = path("home")
        environment["MOLE_TEST_NO_AUTH"] = "1"
        environment["MOLE_TEST_TRASH_DIR"] = path("trash")
        return EngineHelper(script: repository.appendingPathComponent("app/Resources/madmole-helper.sh").path,
                            engineRoot: repository.path, environment: environment)
    }
}

guard CommandLine.arguments.count == 2 else {
    print("usage: logic_tests <repository-root>")
    exit(2)
}
let repository = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL

// MARK: - Move to an external disk

await test("an identical copy verifies") {
    let fx = try Fixture()
    try fx.file("src/Photos/a.jpg", String(repeating: "a", count: 10_000))
    try fx.file("src/Photos/b.jpg", "bbb")
    try fx.file("src/notes.txt", "hello")
    try fx.folder("src/Empty")
    try FileManager.default.createSymbolicLink(atPath: fx.path("src/link"), withDestinationPath: "notes.txt")
    try fx.folder("disk")

    let target = SafeMove.destination(for: fx.url("src"), in: fx.url("disk"))
    try await SafeMove.copy(from: fx.url("src"), to: target)
    let report = try SafeMove.verify(source: fx.url("src"), copy: target)

    expect(report.isIdentical, "copy should match: \(report)")
    expect(report.files == 3, "files \(report.files)")
    expect(report.folders == 3, "folders \(report.folders)")
    expect(report.links == 1, "links \(report.links)")
    expect(report.bytes == 10_008, "bytes \(report.bytes)")
}

await test("a single file verifies") {
    let fx = try Fixture()
    try fx.file("recording.mov", String(repeating: "z", count: 5000))
    try fx.folder("disk")
    let target = SafeMove.destination(for: fx.url("recording.mov"), in: fx.url("disk"))
    try await SafeMove.copy(from: fx.url("recording.mov"), to: target)
    let report = try SafeMove.verify(source: fx.url("recording.mov"), copy: target)
    expect(report.isIdentical && report.files == 1, "\(report)")
}

await test("missing and different files are counted") {
    let fx = try Fixture()
    try fx.file("src/same.txt", "same")
    try fx.file("src/changed.txt", "AAAA")
    try fx.file("src/gone.txt", "gone")
    try fx.file("copy/same.txt", "same")
    try fx.file("copy/changed.txt", "AAAB") // same size, one byte differs

    let report = try SafeMove.verify(source: fx.url("src"), copy: fx.url("copy"))
    expect(!report.isIdentical, "must not verify")
    expect(report.missing == 1, "missing \(report.missing)")
    expect(report.different == 1, "different \(report.different)")
    expect(report.unreadable == 0, "unreadable \(report.unreadable)")
    expect(report.examples.contains("src/gone.txt") && report.examples.contains("src/changed.txt"), "\(report.examples)")
}

await test("a different symlink target is a difference") {
    let fx = try Fixture()
    try fx.folder("src")
    try fx.folder("copy")
    try FileManager.default.createSymbolicLink(atPath: fx.path("src/l"), withDestinationPath: "one")
    try FileManager.default.createSymbolicLink(atPath: fx.path("copy/l"), withDestinationPath: "two")
    let report = try SafeMove.verify(source: fx.url("src"), copy: fx.url("copy"))
    expect(report.different == 1 && !report.isIdentical, "\(report)")
}

await test("an unreadable source file blocks verification") {
    let fx = try Fixture()
    let secret = try fx.file("src/secret.txt", "s")
    try fx.file("copy/secret.txt", "s")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path) }
    let report = try SafeMove.verify(source: fx.url("src"), copy: fx.url("copy"))
    expect(report.unreadable == 1 && !report.isIdentical, "\(report)")
}

await test("an existing name at the destination stops the move") {
    let fx = try Fixture()
    try fx.file("FOTO/a.jpg")
    try fx.file("disk/FOTO/other.jpg")
    let problems = SafeMove.preflight(source: fx.url("FOTO"), folder: fx.url("disk"), sourceBytes: 1, availableBytes: nil)
    expect(problems.contains(.destinationExists(fx.path("disk/FOTO"))), "\(problems)")
}

await test("copy never overwrites an existing target") {
    let fx = try Fixture()
    try fx.file("src/a.txt", "new")
    try fx.file("disk/src/a.txt", "old")
    var threw = false
    do { try await SafeMove.copy(from: fx.url("src"), to: fx.url("disk/src")) } catch { threw = true }
    expect(threw, "copy must refuse")
    expect((try? String(contentsOf: fx.url("disk/src/a.txt"), encoding: .utf8)) == "old", "target changed")
}

await test("preflight checks space, nesting, missing folders and the same disk") {
    let fx = try Fixture()
    try fx.file("src/a.txt")
    try fx.folder("disk")

    let small = SafeMove.preflight(source: fx.url("src"), folder: fx.url("disk"), sourceBytes: 10_000_000_000, availableBytes: 1_000_000_000)
    expect(small.contains { if case .notEnoughSpace = $0 { return true } else { return false } }, "\(small)")
    expect(small.contains(.sameVolume), "fixture folders share one disk: \(small)")

    let nested = SafeMove.preflight(source: fx.url("src"), folder: fx.url("src"), sourceBytes: 1, availableBytes: nil)
    expect(nested.contains(.nested), "\(nested)")

    let missing = SafeMove.preflight(source: fx.url("src"), folder: fx.url("unplugged"), sourceBytes: 1, availableBytes: nil)
    expect(missing == [.destinationFolderMissing], "\(missing)")

    let gone = SafeMove.preflight(source: fx.url("nothing"), folder: fx.url("disk"), sourceBytes: 1, availableBytes: nil)
    expect(gone == [.sourceMissing], "\(gone)")
}

// MARK: - Engine helper (protected paths, Trash funnel, uninstall inventory)

await test("protected paths and folders holding them are refused") {
    let fx = try Fixture()
    let home = fx.path("home")
    let helper = try fx.helper(whitelist: ["\(home)/Work/keep", "\(home)/Projects/*/secret"])
    try fx.file("home/Work/keep/a.txt")
    try fx.file("home/Work/other/b.txt")
    try fx.file("home/Projects/alpha/secret/c.txt")
    try fx.file("home/Movies/clip.mov")

    let results = try await helper.check(["\(home)/Work/keep", "\(home)/Work", "\(home)/Projects/alpha", "\(home)/Movies", "/System"])
    let verdict = Dictionary(uniqueKeysWithValues: results.map { ($0.path, $0.verdict) })
    expect(verdict["\(home)/Work/keep"] == .refused(reason: "whitelist"), "\(String(describing: verdict["\(home)/Work/keep"]))")
    expect(verdict["\(home)/Work"] != nil && verdict["\(home)/Work"] != .allowed, "parent of a protected path")
    expect(verdict["\(home)/Projects/alpha"] == .refused(reason: "contains-whitelisted"), "\(String(describing: verdict["\(home)/Projects/alpha"]))")
    expect(verdict["\(home)/Movies"] == .allowed, "\(String(describing: verdict["\(home)/Movies"]))")
    expect(verdict["/System"] == .refused(reason: "protected"), "\(String(describing: verdict["/System"]))")
}

await test("trash moves only allowed paths and logs every one") {
    let fx = try Fixture()
    let home = fx.path("home")
    let helper = try fx.helper(whitelist: ["\(home)/Data/keep"])
    try fx.file("home/Data/go/file.txt", "bye")
    try fx.file("home/Data/keep/file.txt", "stay")

    let results = try await helper.trash(["\(home)/Data/go", "\(home)/Data/keep"], command: "madmole-test")
    expect(results.first { $0.path.hasSuffix("/go") }?.verdict == .allowed, "\(results)")
    expect(results.first { $0.path.hasSuffix("/keep") }?.verdict == .refused(reason: "whitelist"), "\(results)")
    expect(!FileManager.default.fileExists(atPath: "\(home)/Data/go"), "moved folder still in place")
    expect(FileManager.default.fileExists(atPath: "\(home)/Data/keep/file.txt"), "protected folder touched")
    let trashed = (try? FileManager.default.contentsOfDirectory(atPath: fx.path("trash"))) ?? []
    expect(trashed.contains { $0.hasPrefix("go") }, "Trash holds \(trashed)")

    let log = (try? String(contentsOfFile: "\(home)/Library/Logs/mole/operations.log", encoding: .utf8)) ?? ""
    expect(log.contains("madmole-test run="), "session marker missing")
    expect(log.contains("TRASHED \(home)/Data/go"), "TRASHED row missing")
    expect(log.contains("SKIPPED \(home)/Data/keep (whitelist)"), "SKIPPED row missing")
}

await test("app files come from the uninstall inventory, one answer per app") {
    let fx = try Fixture()
    let home = fx.path("home")
    let helper = try fx.helper(whitelist: [])
    try fx.file("home/Library/Containers/com.example.editor/Data/x", String(repeating: "d", count: 100))
    try fx.file("home/Library/Application Support/com.example.editor/y")

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var byApp: [Int: [String]] = [:]
    }
    let box = Box()
    try await helper.appFiles([
        .init(bundleId: "com.example.editor", name: "Example Editor", path: "/Applications/Example Editor.app"),
        .init(bundleId: "com.example.none", name: "Nothing Here", path: "/Applications/Nothing Here.app"),
    ]) { index, files in
        box.lock.lock()
        box.byApp[index] = files
        box.lock.unlock()
    }
    expect(box.byApp.count == 2, "\(box.byApp)")
    expect(box.byApp[0]?.contains("\(home)/Library/Containers/com.example.editor") == true, "\(box.byApp[0] ?? [])")
    expect(box.byApp[0]?.contains("\(home)/Library/Application Support/com.example.editor") == true, "\(box.byApp[0] ?? [])")
    expect(box.byApp[1] == [], "\(box.byApp[1] ?? ["nil"])")
}

await test("helper output parsing") {
    let lines = "ok\t/a b\nrefused\twhitelist\t/c\nfailed\t7\t/d\nnoise\n"
    expect(EngineHelper.parsePathResults(lines) == [
        .init(path: "/a b", verdict: .allowed),
        .init(path: "/c", verdict: .refused(reason: "whitelist")),
        .init(path: "/d", verdict: .failed(status: "7")),
    ], "path results")
    let report = EngineHelper.parseOrphanReport("installed\tcom.x.app\norphan\t/p/one\nname\t/p/Two\n")
    expect(report.installedBundles == ["com.x.app"], "\(report.installedBundles)")
    expect(report.verdicts == ["/p/one": "orphan", "/p/Two": "name"], "\(report.verdicts)")
}

await test("nested app-data paths count once") {
    expect(DiskUsage.outermost(["/a/b/c", "/a/b", "/a/bc", "/a/b"]) == ["/a/b", "/a/bc"], "\(DiskUsage.outermost(["/a/b/c", "/a/b", "/a/bc"]))")
}

// MARK: - Leftover finder

func scanner(_ fx: Fixture) -> LeftoverScanner {
    LeftoverScanner(home: fx.path("home"), applicationFolders: [fx.path("Applications")])
}

await test("app data follows the engine verdict and skips extensions of installed apps") {
    let fx = try Fixture()
    try fx.folder("Applications/Editor.app")
    let gone = try fx.folder("home/Library/Containers/com.removed.app", age: 90)
    let ext = try fx.folder("home/Library/Containers/com.vendor.editor.ShareExtension", age: 90)
    let kept = try fx.folder("home/Library/Containers/com.vendor.editor", age: 90)
    let s = scanner(fx)
    let candidates = s.dataCandidates()
    expect(candidates.contains { $0.path == gone.path && $0.id == "com.removed.app" }, "candidate list")

    var report = EngineHelper.OrphanReport()
    report.installedBundles = ["com.vendor.editor"]
    report.verdicts = [gone.path: "orphan", ext.path: "orphan", kept.path: "keep"]
    let found = s.appData(candidates: candidates, report: report).map(\.path)
    expect(found == [gone.path], "\(found)")
}

await test("plain names need a program, an old date and no installed match") {
    let fx = try Fixture()
    try fx.folder("Applications/Google Chrome.app")
    let steam = try fx.folder("home/Library/Application Support/Steam")
    try fx.folder("home/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS")
    try fx.setAge(steam, days: 60)
    let google = try fx.folder("home/Library/Application Support/Google")
    try fx.folder("home/Library/Application Support/Google/Updater.app")
    try fx.setAge(google, days: 60)
    let plain = try fx.folder("home/Library/Application Support/Notes Export", age: 60)
    let fresh = try fx.folder("home/Library/Application Support/FreshTool")
    try fx.folder("home/Library/Application Support/FreshTool/Tool.app")
    let s = scanner(fx)

    var report = EngineHelper.OrphanReport()
    report.installedBundles = ["com.google.chrome"]
    for url in [steam, google, plain, fresh] { report.verdicts[url.path] = "name" }
    let found = s.appData(candidates: s.dataCandidates(), report: report)
    expect(found.map(\.path) == [steam.path], "\(found.map(\.path))")
    expect(found.first?.kind == .nameOnly, "kind")
}

await test("launch items need a missing or orphaned program") {
    let fx = try Fixture()
    let orphanFolder = fx.path("home/Library/Application Support/Steam")
    try fx.file("home/Library/Application Support/Steam/steamclean")
    let live = try fx.file("Applications/Live.app/Contents/MacOS/live")
    try fx.folder("home/Library/LaunchAgents")
    func agent(_ name: String, _ plist: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: fx.url("home/Library/LaunchAgents/\(name)"))
    }
    try agent("com.valvesoftware.steamclean.plist", ["ProgramArguments": ["\(orphanFolder)/steamclean"]])
    try agent("com.gone.agent.plist", ["Program": "/nonexistent/tool"])
    try agent("com.live.agent.plist", ["Program": live.path])
    try agent("com.noprogram.plist", ["Label": "x"])

    let names = scanner(fx).launchItems(orphanFolders: [orphanFolder]).map(\.name).sorted()
    expect(names == ["com.gone.agent.plist", "com.valvesoftware.steamclean.plist"], "\(names)")
}

await test("unfinished updates need age") {
    let fx = try Fixture()
    let old = try fx.folder("home/Library/Application Support/com.docker.install", age: 20)
    try fx.folder("home/Library/Application Support/com.fresh.install")
    let sparkle = try fx.folder("Applications/(A Document Being Saved By Sparkle)", age: 3)
    try fx.folder("Applications/(Sparkle Tarafından Kaydedilen Bir Belge)")
    let found = scanner(fx).partialUpdates()
    expect(Set(found.map(\.path)) == [old.path, sparkle.path], "\(found.map(\.path))")
    expect(found.first { $0.path == sparkle.path }?.kind == .sparkle, "kind")
}

await test("Sparkle leftover names in any language") {
    expect(LeftoverScanner.isSparkleLeftoverName("(A Document Being Saved By Sparkle)"), "English")
    expect(LeftoverScanner.isSparkleLeftoverName("(Sparkle Tarafından Kaydedilen Bir Belge)"), "Turkish")
    expect(!LeftoverScanner.isSparkleLeftoverName("Sparkle.app"), "an app")
    expect(!LeftoverScanner.isSparkleLeftoverName("(Untitled)"), "no Sparkle")
}

// MARK: - Scan progress

await test("parallel scan progress lines parse") {
    expect(PreviewProgress.parse("@@mole-preview\tstart\tApp caches\t3\t13") == .started(section: "App caches", number: 3, total: 13), "start")
    expect(PreviewProgress.parse("@@mole-preview\tend\tCloud & Office") == .ended(section: "Cloud & Office"), "end")
    expect(PreviewProgress.parse("@@mole-preview\tdone\tBrowsers\t5\t13\t/Users/a b/.cache/mole/tmp/x/preview.txt")
        == .joined(section: "Browsers", done: 5, total: 13, partialList: "/Users/a b/.cache/mole/tmp/x/preview.txt"), "done")
    expect(PreviewProgress.parse("➤ App caches") == nil, "an ordinary line")
    expect(PreviewProgress.parse("@@mole-preview\tstart\tApp caches") == nil, "start without numbers")
    expect(PreviewProgress.parse("@@mole-preview\tdone\tBrowsers\tfive\t13\t/x") == nil, "done without numbers")
    expect(PreviewProgress.parse("@@mole-preview\tsomething\tx") == nil, "unknown kind")
}

await test("a partial list parses like the final one") {
    let text = """
    # Mole Cleanup Preview - 2026-12-08 10:00:00

    === User essentials ===
    /Users/a/Library/Caches/shared  # 410KB, 4 items
    /Users/a/Library/Caches/early  # 102KB

    === App caches ===
    /Users/a/Library/Caches/shared/child  # 51KB, counted under /Users/a/Library/Caches/shared
    """
    let preview = CleanPreview.parse(text)
    expect(preview.sections.map(\.name) == ["User essentials", "App caches"], "\(preview.sections.map(\.name))")
    expect(preview.totalItems == 5, "items \(preview.totalItems)")
    expect(preview.sections[1].countedBytes == 0, "the child counts under its parent")
}

// MARK: - Cleanup in the hidden terminal

await test("cleanup output: sections, admin question, password and summary") {
    var parser = CleanRunParser()
    var events: [CleanRunParser.Event] = []
    let esc = "\u{1B}"
    events += parser.feed("\(esc)[2J\(esc)[H\n\(esc)[0;35mClean Your Mac\(esc)[0m\n\n")
    // The question waits on an unfinished line.
    events += parser.feed("\(esc)[0;35m➤\(esc)[0m System caches need sudo. \(esc)[0;32mEnter\(esc)[0m continue, \(esc)[0;90mSpace\(esc)[0m skip: ")
    expect(events == [.prompt(.systemAccess)], "question \(events)")
    events = []
    // A repeated read of the same open question is not reported twice.
    events += parser.feed("")
    expect(events.isEmpty, "no repeat \(events)")
    parser.answered()
    events += parser.feed("\r\(esc)[K\(esc)[0;35m➤\(esc)[0m System cleanup requires admin access\nPassword:")
    expect(events == [.prompt(.password(retry: false))], "password \(events)")
    parser.answered()
    events = []
    events += parser.feed("\nSorry, try again.\nPassword:")
    expect(events == [.prompt(.password(retry: true))], "retry \(events)")
    parser.answered()
    events = []
    events += parser.feed("\n\(esc)[0;32m✓\(esc)[0m Admin access granted\n\n")
    events += parser.feed("\n\(esc)[1;35m➤ User essentials\(esc)[0m\n  \(esc)[0;32m✓\(esc)[0m User app cache\r\(esc)[K  ⠋ Cleaning...\r\(esc)[K  ✓ Logs\n")
    events += parser.feed("\n➤ App caches\n")
    events += parser.feed("\n======================================================================\n\(esc)[0;34mCleanup complete\(esc)[0m\nTracked cleanup: \(esc)[0;31m20.36GB\(esc)[0m | Items cleaned: 7106\nFree space: 67.33GB (+27.67GB)\n======================================================================\n")
    let summary = CleanRunParser.Summary(heading: "Cleanup complete", cleanedText: "20.36GB",
                                         cleanedBytes: TextUtils.parseSize("20.36GB"), itemsCleaned: 7106,
                                         freeSpace: "67.33GB", freeSpaceChange: "+27.67GB", notes: [])
    expect(events == [.admin(.granted), .section("User essentials"), .section("App caches"), .summary(summary)], "\(events)")
    expect(summary.succeeded, "succeeded")
    expect(parser.recentLines.contains("✓ Logs"), "the spinner line keeps its last text: \(parser.recentLines)")
}

await test("cleanup output: skipped admin access and a cancelled run") {
    var parser = CleanRunParser()
    var events = parser.feed("➤ System caches need sudo. Enter continue, Space skip: ")
    parser.answered()
    events += parser.feed(" Skipped\n\n➤ Browsers\n")
    events += parser.feed("======================================================================\nCleanup cancelled\nCancelled: clean_browsers timed out (exit 124). Remaining cleanup was skipped.\nFree space: 40.00GB\n======================================================================\n")
    expect(events.count == 4, "\(events)")
    expect(events[0] == .prompt(.systemAccess), "\(events)")
    expect(events[1] == .admin(.skipped), "\(events)")
    expect(events[2] == .section("Browsers"), "\(events)")
    if case let .summary(summary) = events[3] {
        expect(!summary.succeeded, "a cancelled run is not a success")
        expect(summary.cleanedText == nil && summary.freeSpace == "40.00GB" && summary.freeSpaceChange == nil, "\(summary)")
        expect(summary.notes.first?.hasPrefix("Cancelled: clean_browsers") == true, "\(summary.notes)")
    } else {
        expect(false, "no summary")
    }
    expect(!CleanRunParser.Summary(heading: "Cleanup incomplete").succeeded, "incomplete is no success")
}

await test("cleanup output read from a real terminal, which ends lines with CR LF") {
    var parser = CleanRunParser()
    var events = parser.feed("\r\n➤ User essentials\r\n  ✓ Logs\r\n")
    events += parser.feed("➤ System caches need sudo. Enter continue, Space skip: ")
    parser.answered()
    events += parser.feed(" Skipped\r\n\r\n")
    events += parser.feed("======================================================================\r\nCleanup complete\r\nTracked cleanup: 1.20GB | Items cleaned: 3\r\nFree space: 10.00GB (+1.20GB)\r\n======================================================================\r\n")
    expect(events.count == 4, "\(events)")
    expect(events.first == .section("User essentials"), "\(events)")
    expect(events.contains(.admin(.skipped)), "\(events)")
    if case let .summary(summary) = events.last {
        expect(summary.cleanedText == "1.20GB" && summary.itemsCleaned == 3 && summary.freeSpaceChange == "+1.20GB", "\(summary)")
    } else {
        expect(false, "no summary: \(events)")
    }
    expect(parser.recentLines.contains("✓ Logs"), "\(parser.recentLines)")
    expect(CleanRunParser.visibleText("  ✓ User app cache\r\u{1B}[K  ⠋ Cleaning...\r\u{1B}[K  ✓ Logs\r") == "  ✓ Logs", "spinner line")
}

await test("a recorded engine cleanup in a terminal reads back, whatever the read sizes") {
    let fixture = repository.appendingPathComponent("app/Tests/LogicTests/fixtures/clean_tty_skip.txt")
    let bytes = Array(try Data(contentsOf: fixture))
    for step in [1, 7, 64, 4096] {
        var parser = CleanRunParser()
        var stream = UTF8Stream()
        var events: [CleanRunParser.Event] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + step, bytes.count)
            let new = parser.feed(stream.decode(bytes[offset..<end]))
            events += new
            if new.contains(.prompt(.systemAccess)) { parser.answered() }
            offset = end
        }
        let sections = events.compactMap { event -> String? in
            if case let .section(name) = event { return name }
            return nil
        }
        expect(sections.first == "User essentials" && sections.last == "Project artifacts" && sections.count == 13, "step \(step): \(sections)")
        // Read back from a recording, the answer can arrive in the same read
        // as the question; a live run always waits for it.
        expect(events.filter { $0 == .prompt(.systemAccess) }.count <= 1, "step \(step): one question at most")
        expect(events.contains(.admin(.skipped)), "step \(step): skipped")
        let summaries = events.compactMap { event -> CleanRunParser.Summary? in
            if case let .summary(summary) = event { return summary }
            return nil
        }
        expect(summaries.count == 1, "step \(step): \(summaries)")
        if let summary = summaries.first {
            expect(summary.succeeded && summary.cleanedText == "303KB" && summary.itemsCleaned == 1, "step \(step): \(summary)")
            expect(summary.freeSpaceChange == "+295KB", "step \(step): \(summary)")
        }
    }
}

await test("cleanup output: a question line is never a section") {
    var parser = CleanRunParser()
    let events = parser.feed("➤ System cleanup requires admin access\n➤ Enter your credentials:\n➤ Something new\n➤ Large files\n")
    expect(events == [.section("Large files")], "\(events)")
}

await test("waitpid statuses decode to exit codes") {
    expect(CleanRunParser.exitCode(fromWaitStatus: 0) == 0, "0")
    expect(CleanRunParser.exitCode(fromWaitStatus: 130 << 8) == 130, "130")
    expect(CleanRunParser.exitCode(fromWaitStatus: 15) == nil, "signal")
}

await test("unticked rows keep themselves, their contents and their folders") {
    func item(_ path: String, _ kb: Int64, under parent: String? = nil) -> CleanPreview.Item {
        CleanPreview.Item(path: path, sizeBytes: kb * 1024, itemCount: 1, coveredBy: parent)
    }
    let caches = "/Users/a/Library/Caches"
    let preview = CleanPreview(sections: [
        CleanPreview.Section(name: "User essentials", items: [
            item("\(caches)/Google", 400),
            item("\(caches)/Other", 100),
        ]),
        CleanPreview.Section(name: "Browsers", items: [
            item("\(caches)/Google/Chrome/Cache", 300, under: "\(caches)/Google"),
            item("\(caches)/Google/Chrome/Code Cache", 50, under: "\(caches)/Google"),
        ]),
    ], generatedAt: nil)
    expect(preview.selectedBytes(unticked: []) == 500 * 1024, "all ticked")
    // Unticking a row inside Google keeps the whole Google folder; its other
    // measured child is then cleaned on its own.
    let unticked: Set<String> = ["\(caches)/Google/Chrome/Cache"]
    expect(CleanPreview.isKept("\(caches)/Google", by: unticked), "the folder that holds it")
    expect(CleanPreview.isKept("\(caches)/Google/Chrome/Cache/f", by: unticked), "its contents")
    expect(!CleanPreview.isKept("\(caches)/Google/Chrome/Cache2", by: unticked), "a sibling with the same prefix")
    expect(preview.selectedBytes(unticked: unticked) == 150 * 1024, "\(preview.selectedBytes(unticked: unticked) / 1024)")
    expect(preview.selectedItems(unticked: unticked) == 2, "\(preview.selectedItems(unticked: unticked))")
}

await test("split UTF-8 survives two reads") {
    var stream = UTF8Stream()
    let bytes = Array("➤ Uygulama önbellekleri".utf8)
    let first = stream.decode(bytes[0..<2])
    let second = stream.decode(bytes[2...])
    expect(first + second == "➤ Uygulama önbellekleri", "\(first)|\(second)")
}

// MARK: - Smart Scan

await test("smart scan reads the installer and optimize dry-run summaries") {
    let installer = ["Dry run complete - no changes made", "Would remove 3 installers, free 812.40MB"]
    let found = SmartScanSummary.installers(installer)
    expect(found?.count == 3, "\(String(describing: found))")
    expect(found?.bytes == Int64(812.40 * 1024 * 1024), "\(String(describing: found))")
    expect(SmartScanSummary.installers(["Would remove 1 installer, free 5.00MB"])?.count == 1, "singular")
    expect(SmartScanSummary.installers(["No installers found"]) == nil, "nothing")
    expect(SmartScanSummary.optimizations(["Would apply 7 optimizations", "Run without --dry-run to apply these changes"]) == 7, "optimize")
    expect(SmartScanSummary.optimizations(["Optimization Complete"]) == nil, "no count")
}

// MARK: - Large and duplicate files

await test("large files skip Library, hidden folders, packages and hard links") {
    let fx = try Fixture()
    let big = String(repeating: "x", count: 5000)
    let movie = try fx.file("home/Movies/film.mov", big)
    try fx.file("home/Documents/small.txt", "x")
    try fx.file("home/Library/Caches/huge.bin", big)
    try fx.file("home/.hidden/secret.bin", big)
    try fx.file("home/Applications/Tool.app/Contents/Resources/payload.bin", big)
    let link = fx.path("home/Movies/film-link.mov")
    try FileManager.default.linkItem(atPath: movie.path, toPath: link)
    func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
    let finder = LargeFileFinder(home: fx.path("home"), minimumBytes: 1000)
    let found = finder.find().map { resolved($0.path) }
    expect(found.count == 1, "\(found)")
    expect(found.first == resolved(movie.path) || found.first == resolved(link), "\(found)")
}

await test("duplicates need identical contents and are never hard links") {
    let fx = try Fixture()
    let content = String(repeating: "a", count: 200_000)
    let original = try fx.file("home/Downloads/report.pdf", content, age: 10)
    let copy = try fx.file("home/Desktop/report copy.pdf", content, age: 1)
    // Same size, same first and last 64 KB, different middle byte.
    try fx.folder("home/Documents")
    var middle = Array(content.utf8)
    middle[100_000] = UInt8(ascii: "b")
    try Data(middle).write(to: fx.url("home/Documents/near.pdf"))
    try FileManager.default.linkItem(atPath: original.path, toPath: fx.path("home/Downloads/report-link.pdf"))
    try fx.file("home/Downloads/.hidden.pdf", content)
    let finder = DuplicateFinder(roots: ["Downloads", "Desktop", "Documents"].map { fx.path("home/" + $0) }, minimumBytes: 1000)
    let groups = finder.find()
    expect(groups.count == 1, "\(groups.map { $0.files.map(\.path) })")
    if let group = groups.first {
        func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        let found = Set(group.files.map { resolved($0.path) })
        let paths = Set(group.files.map(\.path))
        expect(found.count == 2 && found.contains(resolved(copy.path)), "\(found)")
        expect(found.contains(resolved(original.path)) || found.contains(resolved(fx.path("home/Downloads/report-link.pdf"))), "\(found)")
        // The oldest copy stays.
        let picked = DuplicateFinder.allButOldest(groups)
        expect(picked.map(resolved) == [resolved(copy.path)], "\(picked)")
        expect(DuplicateFinder.fullySelected(groups, selection: picked).isEmpty, "one copy kept")
        expect(DuplicateFinder.fullySelected(groups, selection: paths).count == 1, "every copy selected")
    }
}

print(failures == 0 ? "\nAll logic tests passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
