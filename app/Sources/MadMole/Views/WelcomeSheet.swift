import AppKit
import SwiftUI

/// Shown once, at the first launch: what MadMole does, the one permission it
/// needs to see everything, and a first Smart Scan.
struct WelcomeSheet: View {
    static let storageKey = "welcome.shown.v1"

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var access = Permissions.fullDiskAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                IconTile(symbol: "sparkles", tint: Page.clean.tint, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MadMole'a hoş geldiniz")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("Mac'iniz için güvenli bakım")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                point("magnifyingglass", "Önce bakar, sonra sorar", "Her tarama yalnızca okur. Neyin silineceğini görür, istemediğinizin işaretini kaldırırsınız.")
                point("lock.shield", "Korunan yollar", "Sistem dosyalarına, belgelerinize ve korunan yollar listenize hiç dokunulmaz.")
                point("clock.arrow.circlepath", "Her işlem kayıtlı", "Silinen her öğe Geçmiş ekranında görünür; kaldırılan uygulamalar ve artıklar Çöp'e gider.")
            }

            Divider()

            HStack(alignment: .top, spacing: 12) {
                Image(systemName: access == .granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(access == .granted ? Theme.green : Theme.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(access == .granted ? "Tam Disk Erişimi açık" : "Tam Disk Erişimi gerekli")
                        .font(.headline)
                    Text(access == .granted
                        ? "MadMole korumalı klasörleri de görebilir."
                        : "Sistem Ayarları › Gizlilik ve Güvenlik › Tam Disk Erişimi'nde MadMole'u açın. İzin olmadan tarama eksik kalır ve macOS klasör klasör soru sorar.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if access != .granted {
                        HStack {
                            Button("Ayarları Aç") { PrivacyPane.open(.fullDiskAccess) }
                            Button("Tekrar Kontrol Et") { access = Permissions.fullDiskAccess }
                                .buttonStyle(.borderless)
                        }
                        .padding(.top, 4)
                    }
                }
            }

            HStack {
                Button("Şimdilik Geç") { finish(scan: false) }
                    .buttonStyle(.borderless)
                Spacer()
                Button {
                    finish(scan: true)
                } label: {
                    Label("Akıllı Taramayı Başlat", systemImage: "wand.and.stars")
                }
                .buttonStyle(GradientButtonStyle(tint: Page.clean.tint))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 520)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access = Permissions.fullDiskAccess
        }
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Page.clean.tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func finish(scan: Bool) {
        UserDefaults.standard.set(true, forKey: Self.storageKey)
        dismiss()
        if scan {
            model.page = .dashboard
            model.startSmartScan()
        }
    }
}
