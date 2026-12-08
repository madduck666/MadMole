import SwiftUI

/// One button for everything that can be found without changing anything:
/// cleanable files, leftovers of removed apps, installer files and the
/// maintenance steps the optimizer would run. Each row opens its own page,
/// where the user decides.
struct SmartScanCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let scanning = model.isSmartScanning
        Card(title: "Akıllı Tarama", symbol: "wand.and.stars", tint: Page.clean.tint) {
            if model.smartScanStartedAt == nil && model.clean.preview == nil && !scanning {
                HStack(alignment: .center, spacing: 16) {
                    Text("Tek tuşla temizlenebilir dosyaları, kaldırılmış uygulamaların artıklarını, unutulmuş kurulum dosyalarını ve bakım adımlarını bulur. Hiçbir şey silinmez; her sonucu kendi sayfasında inceleyip siz karar verirsiniz.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    startButton(title: "Akıllı Taramayı Başlat")
                }
            } else {
                VStack(spacing: 2) {
                    row(page: .clean, symbol: "sparkles", title: "Temizlenebilir dosyalar",
                        running: model.clean.isScanning, value: cleanValue)
                    row(page: .leftovers, symbol: "shippingbox", title: "Kaldırılmış uygulama artıkları",
                        running: model.leftovers.isScanning, value: leftoversValue)
                    row(page: .installer, symbol: "opticaldiscdrive", title: "Kurulum dosyaları",
                        running: model.tools[.installer]?.isRunning ?? false, value: installerValue)
                    row(page: .optimize, symbol: "bolt.heart", title: "Bakım adımları",
                        running: model.tools[.optimize]?.isRunning ?? false, value: optimizeValue)
                }
                HStack {
                    if scanning {
                        ProgressView().controlSize(.small)
                        Text("Taranıyor… Bu sırada başka sayfalara geçebilirsiniz.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        let total = reclaimableBytes
                        Text(total > 0 ? "Toplam açılabilecek alan: \(TextUtils.formatBytes(total))" : "Açılacak belirgin bir alan bulunmadı.")
                            .font(.callout.weight(.semibold))
                    }
                    Spacer()
                    if !scanning {
                        startButton(title: "Yeniden Tara")
                    }
                }
            }
        }
    }

    private func startButton(title: String) -> some View {
        Button {
            model.startSmartScan()
        } label: {
            Label(title, systemImage: "wand.and.stars")
        }
        .buttonStyle(GradientButtonStyle(tint: Page.clean.tint))
        .disabled(model.cleanRun.isRunning)
    }

    private func row(page: Page, symbol: String, title: String, running: Bool, value: String?) -> some View {
        Button {
            model.page = page
        } label: {
            HStack(spacing: 10) {
                IconTile(symbol: symbol, tint: page.tint, size: 26)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                if running {
                    ProgressView().controlSize(.small)
                } else {
                    Text(value ?? "—")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(value == nil ? .secondary : .primary)
                        .monospacedDigit()
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Values

    private var cleanValue: String? {
        guard let preview = model.clean.preview else { return nil }
        if preview.sections.isEmpty { return "Temiz" }
        let size: String = TextUtils.formatBytes(preview.totalBytes)
        return preview.hasUnknownSizes ? size + "+" : size
    }

    private var leftoversValue: String? {
        guard model.leftovers.scannedAt != nil else { return nil }
        let items = model.leftovers.items
        if items.isEmpty { return "Yok" }
        return "\(items.count) öğe · \(TextUtils.formatBytes(model.leftovers.totalBytes))"
    }

    private var installers: (count: Int, bytes: Int64)? {
        guard let store = model.tools[.installer], store.finished else { return nil }
        return SmartScanSummary.installers(store.output) ?? (0, 0)
    }

    private var installerValue: String? {
        guard let found = installers else { return nil }
        if found.count == 0 { return "Yok" }
        return "\(found.count) dosya · \(TextUtils.formatBytes(found.bytes))"
    }

    private var optimizeValue: String? {
        guard let store = model.tools[.optimize], store.finished else { return nil }
        guard let count = SmartScanSummary.optimizations(store.output) else { return "Hazır" }
        return "\(count) adım"
    }

    private var reclaimableBytes: Int64 {
        var total: Int64 = 0
        if let preview = model.clean.preview { total += preview.totalBytes }
        if model.leftovers.scannedAt != nil { total += model.leftovers.totalBytes }
        if let found = installers { total += found.bytes }
        return total
    }
}
