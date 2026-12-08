import AppKit
import SwiftUI

/// The cleanup itself, inside the app: progress, the engine's admin question
/// with MadMole's own buttons and password field, then the result.
struct CleanRunView: View {
    @Environment(AppModel.self) private var model
    let run: CleanRunStore
    var onDone: () -> Void

    @State private var password = ""
    @State private var showDetails = false
    @FocusState private var passwordFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if run.isRunning {
                    progressCard
                    adminCard
                } else {
                    resultCard
                }
                detailsCard
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    // MARK: Running

    private var progressCard: some View {
        Card(padding: 18) {
            HStack(spacing: 22) {
                ZStack {
                    Circle().stroke(Page.clean.tint.opacity(0.14), lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: max(0.03, run.progress))
                        .stroke(AngularGradient(colors: [Page.clean.tint, Theme.blue, Page.clean.tint], center: .center),
                                style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.5), value: run.progress)
                    Image(systemName: "sparkles")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Page.clean.tint)
                        .symbolEffect(.pulse, options: .repeating)
                }
                .frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Temizleniyor…")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    if let section = run.currentSection {
                        Text(CleanSectionStyle.title(for: section))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .contentTransition(.opacity)
                            .animation(.easeOut, value: section)
                    }
                    if let startedAt = run.startedAt {
                        TimelineView(.periodic(from: startedAt, by: 1)) { context in
                            Text("Geçen süre: \(Int(context.date.timeIntervalSince(startedAt))) sn")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    if run.keptCount > 0 {
                        Text("İşaretini kaldırdığınız \(run.keptCount) öğe korunuyor")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Durdur", role: .cancel) { run.cancel() }
                    .help("Temizliği güvenli bir şekilde durdurur; o ana kadar silinenler geri gelmez")
            }
        }
    }

    @ViewBuilder
    private var adminCard: some View {
        switch run.admin {
        case .asking:
            Card(title: "Sistem önbellekleri", symbol: "lock.shield", tint: Theme.indigo) {
                Text("Sistem önbelleklerini de temizlemek için yönetici izni gerekiyor. İzin verirseniz Touch ID ya da Mac şifreniz istenir; atlarsanız yalnızca sizin kullanıcı dosyalarınız temizlenir.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        run.allowSystemCleanup()
                    } label: {
                        Label("İzin Ver", systemImage: "touchid")
                    }
                    .buttonStyle(GradientButtonStyle(tint: Theme.indigo))
                    .keyboardShortcut(.defaultAction)
                    Button("Sistem önbelleklerini atla") { run.skipSystemCleanup() }
                        .controlSize(.large)
                    Spacer()
                }
            }
        case .waiting:
            Card(padding: 14) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Touch ID ya da şifre bekleniyor… Ekranda macOS'un Touch ID penceresi açıldıysa parmağınızı okutun.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        case let .password(retry):
            Card(title: "Mac şifreniz", symbol: "key.fill", tint: Theme.indigo) {
                Text("Yönetici izni için Mac'e giriş şifrenizi yazın. Şifre doğrudan macOS'un sudo istemine iletilir; MadMole onu hiçbir yere kaydetmez.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if retry {
                    Label("Şifre yanlış, tekrar deneyin.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(Theme.red)
                }
                HStack {
                    SecureField("Şifre", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 280)
                        .focused($passwordFocused)
                        .onSubmit(submitPassword)
                    Button("Gönder", action: submitPassword)
                        .keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty)
                    Spacer()
                }
            }
            .onAppear { passwordFocused = true }
        case .granted, .skipped, .failed, .none:
            EmptyView()
        }
    }

    private func submitPassword() {
        let secret = password
        password = ""
        run.submitPassword(secret)
    }

    // MARK: Result

    private var resultCard: some View {
        let summary = run.summary
        let succeeded = summary?.succeeded ?? (run.phase == .finished(exitCode: 0))
        let tint = succeeded ? Theme.green : Theme.orange
        return Card(padding: 20) {
            HStack(alignment: .top, spacing: 22) {
                ZStack {
                    Circle().fill(tint.opacity(0.14)).frame(width: 84, height: 84)
                    Image(systemName: succeeded ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(tint)
                        .symbolEffect(.bounce, value: succeeded)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.title(for: summary, exit: run.phase))
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    if let cleaned = summary?.cleanedText {
                        Text(cleaned.replacingOccurrences(of: "Partially measured", with: "Kısmen ölçüldü"))
                            .font(.system(size: 38, weight: .heavy, design: .rounded))
                            .foregroundStyle(LinearGradient(colors: [Page.clean.tint, Theme.blue], startPoint: .leading, endPoint: .trailing))
                        Text(Self.cleanedCaption(summary?.itemsCleaned))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let free = summary?.freeSpace {
                        Label(Self.freeSpaceCaption(free, change: summary?.freeSpaceChange), systemImage: "internaldrive")
                            .font(.callout)
                    }
                    ForEach(notes(summary), id: \.self) { note in
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if run.admin == .skipped {
                        Text("Sistem önbellekleri atlandı.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if run.admin == .failed {
                        Text("Yönetici izni alınamadı; yalnızca kullanıcı dosyaları temizlendi.")
                            .font(.caption)
                            .foregroundStyle(Theme.orange)
                    }
                    if run.keptCount > 0 {
                        Text("İşaretini kaldırdığınız \(run.keptCount) öğe korundu.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Tamam", action: onDone)
                            .buttonStyle(GradientButtonStyle(tint: Page.clean.tint))
                            .keyboardShortcut(.defaultAction)
                        Button("Geçmişte Gör") {
                            onDone()
                            model.page = .history
                        }
                        .controlSize(.large)
                    }
                    .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
        }
    }

    static func cleanedCaption(_ items: Int?) -> String {
        guard let items else { return "temizlendi" }
        return "temizlendi · \(items) öğe"
    }

    static func freeSpaceCaption(_ free: String, change: String?) -> String {
        guard let change else { return "Boş alan: \(free)" }
        return "Boş alan: \(free) (\(change))"
    }

    private func notes(_ summary: CleanRunParser.Summary?) -> [String] {
        guard let summary else {
            return ["Motor bir özet yazmadan bitti. Ayrıntılar aşağıda ve Konsol'da (⌘J)."]
        }
        return summary.notes.filter { !$0.hasPrefix("Detailed file list") && !$0.hasPrefix("Use ") }
    }

    static func title(for summary: CleanRunParser.Summary?, exit: CleanRunStore.Phase) -> String {
        let heading = summary?.heading.lowercased() ?? ""
        if heading.contains("complete"), !heading.contains("incomplete") { return "Temizlik tamamlandı" }
        if heading.contains("cancel") || heading.contains("interrupt") { return "Temizlik durduruldu" }
        if heading.contains("incomplete") { return "Temizlik yarım kaldı" }
        // A heading the app wrote itself (the run could not start).
        if let heading = summary?.heading, !heading.isEmpty, !heading.lowercased().hasPrefix("cleanup") { return heading }
        if case .finished(exitCode: 0) = exit { return "Temizlik tamamlandı" }
        return "Temizlik bitti"
    }

    // MARK: Details

    private var detailsCard: some View {
        DisclosureGroup(isExpanded: $showDetails) {
            ScrollView {
                Text(run.recentLines.suffix(200).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
        } label: {
            Text("Motorun çıktısı")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }
}
