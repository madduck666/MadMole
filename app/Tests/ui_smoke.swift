// UI smoke test for MadMole.app, run in CI on a real macOS session.
//
// Launches the app, clicks every sidebar row with real mouse events and checks
// that the page header changed to that row's title. A screenshot of each page
// goes to the output folder.
//
// Usage: ui_smoke <MadMole.app> [screenshot-dir]
// Exit:  0 all pages opened, 1 a page failed, 3 no Accessibility permission.

import AppKit
import ApplicationServices
import Foundation

setvbuf(stdout, nil, _IONBF, 0)

let pages = [
    "Akıllı Temizlik", "Proje Artıkları", "Kurulum Dosyaları",
    "Uygulama Kaldırıcı", "Sahipsiz Artıklar", "Uygulama İnceltme", "Disk Analizi",
    "Büyük ve Eski Dosyalar", "Kopya Dosyalar",
    "Harici Diske Taşı", "Optimizasyon", "Geçmiş", "Genel Bakış",
]

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func role(_ element: AXUIElement) -> String {
    attribute(element, kAXRoleAttribute) as? String ?? ""
}

func label(_ element: AXUIElement) -> String {
    for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
        if let text = attribute(element, key) as? String, !text.isEmpty { return text }
    }
    return ""
}

func walk(_ element: AXUIElement, depth: Int = 0, _ visit: (AXUIElement, Int) -> Void) {
    guard depth < 60 else { return }
    visit(element, depth)
    for child in children(element) {
        walk(child, depth: depth + 1, visit)
    }
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let position = attribute(element, kAXPositionAttribute),
          let size = attribute(element, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero
    var extent = CGSize.zero
    // swiftlint:disable force_cast
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    // swiftlint:enable force_cast
    return CGRect(origin: point, size: extent)
}

func click(_ point: CGPoint) {
    let source = CGEventSource(stateID: .hidSystemState)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(90000)
    }
}

func textCount(in root: AXUIElement, equalTo title: String) -> Int {
    var count = 0
    walk(root) { element, _ in
        if role(element) == "AXStaticText", label(element) == title { count += 1 }
    }
    return count
}

func sidebarRow(in root: AXUIElement, titled title: String) -> AXUIElement? {
    var found: AXUIElement?
    walk(root) { element, _ in
        guard found == nil, role(element) == "AXRow" else { return }
        walk(element) { inner, _ in
            if found == nil, label(inner) == title { found = element }
        }
    }
    return found
}

func dumpTree(_ root: AXUIElement, limit: Int = 250) {
    var printed = 0
    walk(root) { element, depth in
        guard printed < limit else { return }
        printed += 1
        let text = label(element)
        print(String(repeating: "  ", count: min(depth, 20)) + role(element) + (text.isEmpty ? "" : " \"\(text)\""))
    }
}

func screenshot(_ path: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", path]
    try? process.run()
    process.waitUntilExit()
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: ui_smoke <MadMole.app> [screenshot-dir]")
    exit(2)
}
let appPath = arguments[1]
let shotDirectory = arguments.count > 2 ? arguments[2] : nil

guard AXIsProcessTrusted() else {
    print("NOT_TRUSTED: this process has no Accessibility permission")
    exit(3)
}

let app = Process()
app.executableURL = URL(fileURLWithPath: appPath + "/Contents/MacOS/MadMole")
var environment = ProcessInfo.processInfo.environment
// Opens on the dashboard and skips the launch update check.
environment["MADMOLE_START_PAGE"] = "dashboard"
app.environment = environment
try app.run()

var window: AXUIElement?
let axApp = AXUIElementCreateApplication(app.processIdentifier)
for _ in 0..<40 {
    NSRunningApplication(processIdentifier: app.processIdentifier)?.activate(options: [])
    if let windows = attribute(axApp, kAXWindowsAttribute) as? [AXUIElement], let first = windows.first {
        window = first
        break
    }
    usleep(500_000)
}
guard let window else {
    print("FAIL: MadMole opened no window")
    if app.isRunning {
        let windows = (attribute(axApp, kAXWindowsAttribute) as? [AXUIElement])?.count ?? -1
        print("  the app is still running; accessibility windows: \(windows)")
        dumpTree(axApp)
        // A main thread that never answers is busy or blocked; show where.
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = [String(app.processIdentifier), "3", "-mayDie"]
        let pipe = Pipe()
        sampler.standardOutput = pipe
        sampler.standardError = pipe
        if (try? sampler.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            sampler.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            if let start = text.range(of: "Call graph:") {
                print(text[start.lowerBound...].prefix(12000))
            } else {
                print(text.prefix(4000))
            }
        }
    } else {
        print("  the app exited: status \(app.terminationStatus), reason \(app.terminationReason == .uncaughtSignal ? "signal" : "exit")")
    }
    // A crash report names the failing frame.
    let reports = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DiagnosticReports")
    if let names = try? FileManager.default.contentsOfDirectory(atPath: reports.path) {
        for name in names where name.hasPrefix("MadMole") {
            print("--- \(name)")
            if let text = try? String(contentsOf: reports.appendingPathComponent(name), encoding: .utf8) {
                print(text.prefix(6000))
            }
        }
    }
    app.terminate()
    exit(1)
}
sleep(3)

var failures: [String] = []
for (index, title) in pages.enumerated() {
    NSRunningApplication(processIdentifier: app.processIdentifier)?.activate(options: [])
    // The sidebar scrolls: a row below its visible part (the last ones on a
    // small screen) is brought into view first, as a user would scroll to it.
    if let row = sidebarRow(in: window, titled: title) {
        AXUIElementPerformAction(row, "AXScrollToVisible" as CFString)
        usleep(400_000)
    }
    // A row under the settings footer at the bottom of the sidebar still
    // reports a frame, but a click there lands on the footer: scroll the
    // sidebar down with the wheel, as a user would, and measure again.
    // The same goes for a row under the app name at the top, once the list
    // has scrolled down: scroll toward whichever edge hides the row.
    if let row = sidebarRow(in: window, titled: title), let rowRect = frame(row), let windowRect = frame(window) {
        var wheel: Int32 = 0
        if rowRect.maxY > windowRect.maxY - 120 { wheel = -5 }
        if rowRect.minY < windowRect.minY + 110 { wheel = 5 }
        if wheel != 0 {
            let point = CGPoint(x: rowRect.midX, y: windowRect.midY)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            for _ in 0..<5 {
                CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: wheel, wheel2: 0, wheel3: 0)?
                    .post(tap: .cghidEventTap)
                usleep(80_000)
            }
            usleep(500_000)
        }
    }
    guard let row = sidebarRow(in: window, titled: title), let rect = frame(row) else {
        failures.append("\(title): no sidebar row")
        print("FAIL \(title): no sidebar row")
        continue
    }
    click(CGPoint(x: rect.midX, y: rect.midY))
    usleep(1_800_000)
    let count = textCount(in: window, equalTo: title)
    let selected = attribute(row, kAXSelectedAttribute) as? Bool ?? false
    if count >= 2 {
        print("PASS \(title) (selected=\(selected))")
    } else {
        failures.append("\(title): page did not open")
        print("FAIL \(title): page did not open (title texts=\(count), selected=\(selected), row=\(rect), window=\(frame(window).map { "\($0)" } ?? "?"))")
    }
    if let shotDirectory {
        screenshot("\(shotDirectory)/ui-\(index + 1).png")
    }
}

if !failures.isEmpty {
    print("\nAccessibility tree for debugging:")
    dumpTree(window)
    print("\n\(failures.count) page(s) failed:")
    failures.forEach { print("  - \($0)") }
    app.terminate()
    exit(1)
}
print("\nAll \(pages.count) sidebar pages opened by click.")
app.terminate()
exit(0)
