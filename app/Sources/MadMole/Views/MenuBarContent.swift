import AppKit
import SwiftUI

/// The optional menu bar item (off by default, Settings › Görünüm): free
/// space, what the last scan found, and shortcuts into the app.
struct MenuBarContent: View {
    static let storageKey = "menuBar.shown"

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Boş alan: \(Self.freeSpace())")
        if let preview = model.clean.preview, !preview.sections.isEmpty {
            Text("Temizlenebilir: \(TextUtils.formatBytes(preview.totalBytes))")
        } else if model.clean.isScanning {
            Text("Taranıyor…")
        }
        Divider()
        Button("Akıllı Taramayı Başlat") {
            show(.dashboard)
            model.startSmartScan()
        }
        .disabled(model.isSmartScanning || model.cleanRun.isRunning)
        Button("Akıllı Temizlik") { show(.clean) }
        Button("MadMole'u Aç") { show(nil) }
        Divider()
        Button("Çık") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func show(_ page: Page?) {
        if let page { model.page = page }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    static func freeSpace() -> String {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage else { return "—" }
        return TextUtils.formatBytes(bytes)
    }
}
