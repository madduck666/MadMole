import AppKit
import SwiftUI

// MARK: - Large and old files

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model
    @Bindable var store: LargeFilesStore
    @State private var confirmTrash = false

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(page: .largeFiles) {
                if store.scannedAt != nil {
                    Button {
                        store.scan()
                    } label: {
                        Label("Yeniden Tara", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isScanning || store.isTrashing)
                }
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 14)

            if let error = store.errorMessage {
                ErrorBanner(message: error) { store.scan() }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)
            }

            if store.isScanning {
                WorkingPanel(title: "Büyük dosyalar aranıyor…", detail: "Ev klasörünüz taranıyor (Kitaplık hariç)",
                             tint: Page.largeFiles.tint)
            } else if store.scannedAt == nil {
                HeroPrompt(page: .largeFiles,
                           title: "Unutulmuş büyük dosyalar",
                           message: "Ev klasörünüzdeki 100 MB'tan büyük dosyaları boyuta göre sıralar ve en son ne zaman açıldıklarını gösterir. Hiçbir şey kendiliğinden silinmez.",
                           bullets: [
                               "Kitaplık klasörü, gizli klasörler ve uygulama paketleri taranmaz",
                               "iCloud'da duran, Mac'te yer kaplamayan dosyalar listelenmez",
                               "Seçtikleriniz Çöp'e taşınır ya da harici diske aktarılabilir",
                           ]) {
                    Button {
                        store.scan()
                    } label: {
                        Label("Tara", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(GradientButtonStyle(tint: Page.largeFiles.tint))
                }
            } else {
                filters
                if store.visible.isEmpty {
                    ContentUnavailableView("Bu filtreye uyan dosya yok", systemImage: "checkmark.seal",
                                           description: Text("Boyut ya da süre filtresini değiştirmeyi deneyin."))
                } else {
                    list
                }
                footer
            }
        }
        .confirmationDialog("Seçilen dosyalar Çöp'e taşınsın mı?", isPresented: $confirmTrash) {
            Button("Çöp'e Taşı", role: .destructive) { store.trashSelected() }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("\(store.selectedFiles.count) dosya (\(TextUtils.formatBytes(store.selectedBytes))) Çöp'e taşınır. Çöp'ü boşaltana kadar geri alabilirsiniz.")
        }
    }

    private var filters: some View {
        HStack(spacing: 12) {
            Picker("Boyut", selection: $store.minimumSize) {
                ForEach(LargeFilesStore.MinimumSize.allCases) { Text($0.title).tag($0) }
            }
            .frame(maxWidth: 180)
            Picker("Süre", selection: $store.age) {
                ForEach(LargeFilesStore.Age.allCases) { Text($0.title).tag($0) }
            }
            .frame(maxWidth: 260)
            Spacer()
            let shown = store.visible
            Text("\(shown.count) dosya · \(TextUtils.formatBytes(shown.reduce(0) { $0 + $1.size }))")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(store.visible) { file in
                    FoundFileRow(file: file, selected: store.selection.contains(file.path),
                                 detail: Self.ageText(file)) {
                        store.toggle(file)
                    } menu: {
                        Button("Finder'da Göster") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
                        }
                        Button("Harici Diske Taşı…") { model.startMove(path: file.path) }
                    }
                    Divider().padding(.leading, 52)
                }
            }
            .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(Theme.cardBackground))
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }

    private var footer: some View {
        TrashFooter(count: store.selectedFiles.count, bytes: store.selectedBytes, busy: store.isTrashing,
                    refused: store.refused, tint: Page.largeFiles.tint, blocked: nil) {
            confirmTrash = true
        }
    }

    static func ageText(_ file: FoundFile) -> String {
        guard let date = file.lastTouched else { return "açılma tarihi bilinmiyor" }
        let days = Int(Date().timeIntervalSince(date) / 86_400)
        let when: String
        switch days {
        case ..<1: when = "bugün"
        case ..<31: when = "\(days) gün önce"
        case ..<365: when = "\(days / 30) ay önce"
        default: when = "\(days / 365) yıl önce"
        }
        return (file.lastUsed != nil ? "son açılış " : "son değişiklik ") + when
    }
}

// MARK: - Duplicates

struct DuplicatesView: View {
    @Bindable var store: DuplicatesStore
    @State private var confirmTrash = false

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(page: .duplicates) {
                if store.scannedAt != nil, !store.groups.isEmpty {
                    Button("Her grupta en eskisini tut") { store.selectAllButOldest() }
                        .disabled(store.isScanning || store.isTrashing)
                        .help("Her grubun en eski kopyası kalır, diğerleri seçilir")
                }
                if store.scannedAt != nil {
                    Button {
                        store.scan()
                    } label: {
                        Label("Yeniden Tara", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isScanning || store.isTrashing)
                }
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 14)

            if let error = store.errorMessage {
                ErrorBanner(message: error) { store.scan() }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)
            }

            if store.isScanning {
                VStack(spacing: 14) {
                    ProgressView(value: store.progress)
                        .frame(maxWidth: 360)
                        .tint(Page.duplicates.tint)
                    Text("Kopyalar aranıyor… Aynı boyuttaki dosyaların içeriği karşılaştırılıyor.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.scannedAt == nil {
                HeroPrompt(page: .duplicates,
                           title: "Aynı dosyanın kopyaları",
                           message: "İndirilenler, Masaüstü, Belgeler, Resimler, Filmler ve Müzik klasörlerinde içeriği baytı baytına aynı olan dosyaları bulur.",
                           bullets: [
                               "Yalnızca içerik karşılaştırılır; adı farklı olsa da aynı dosya bulunur",
                               "Aynı dosyaya giden bağlantılar ve iCloud'da duran dosyalar sayılmaz",
                               "Her grupta en az bir kopya kalır; seçtikleriniz Çöp'e taşınır",
                           ]) {
                    Button {
                        store.scan()
                    } label: {
                        Label("Tara", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(GradientButtonStyle(tint: Page.duplicates.tint))
                }
            } else if store.groups.isEmpty {
                ContentUnavailableView("Kopya bulunamadı", systemImage: "checkmark.seal",
                                       description: Text("Bu klasörlerde içeriği aynı olan 1 MB'tan büyük dosya yok."))
            } else {
                HStack {
                    Text("\(store.groups.count) grup · tek kopya bırakılırsa \(TextUtils.formatBytes(store.reclaimable)) açılır")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 10)
                list
                TrashFooter(count: store.selection.count, bytes: store.selectedBytes, busy: store.isTrashing,
                            refused: store.refused, tint: Page.duplicates.tint,
                            blocked: store.groupsWithoutKeeper.isEmpty ? nil : "\(store.groupsWithoutKeeper.count) grupta bütün kopyalar seçili; her gruptan en az birinin işaretini kaldırın.") {
                    confirmTrash = true
                }
            }
        }
        .confirmationDialog("Seçilen kopyalar Çöp'e taşınsın mı?", isPresented: $confirmTrash) {
            Button("Çöp'e Taşı", role: .destructive) { store.trashSelected() }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("\(store.selection.count) kopya (\(TextUtils.formatBytes(store.selectedBytes))) Çöp'e taşınır; her grupta en az bir kopya kalır.")
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(store.groups) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("\(group.files.count) kopya · her biri \(TextUtils.formatBytes(group.size))")
                                .font(.callout.weight(.semibold))
                            Spacer()
                            Text("\(TextUtils.formatBytes(group.reclaimable)) açılabilir")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        Divider()
                        ForEach(Array(group.files.enumerated()), id: \.element.id) { index, file in
                            FoundFileRow(file: file, selected: store.selection.contains(file.path),
                                         detail: index == 0 ? "en eski kopya" : nil) {
                                store.toggle(file)
                            } menu: {
                                Button("Finder'da Göster") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
                                }
                            }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(Theme.cardBackground))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.hairline))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }
}

// MARK: - Shared rows

struct FoundFileRow<MenuContent: View>: View {
    let file: FoundFile
    let selected: Bool
    var detail: String?
    var onToggle: () -> Void
    @ViewBuilder var menu: () -> MenuContent
    @State private var hovering = false

    private var subtitle: String {
        let folder: String = TextUtils.abbreviatePath(file.folder)
        guard let detail else { return folder }
        return folder + " · " + detail
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { selected }, set: { _ in onToggle() })) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
            FileIcon(path: file.path, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(file.path)
            Spacer()
            Text(TextUtils.formatBytes(file.size))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
            SwiftUI.Menu {
                menu()
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .opacity(hovering ? 1 : 0.35)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(hovering ? Color.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct TrashFooter: View {
    let count: Int
    let bytes: Int64
    let busy: Bool
    let refused: [EngineHelper.PathResult]
    let tint: Color
    /// Why trashing is not allowed right now, if it is not.
    let blocked: String?
    let onTrash: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(refused, id: \.path) { result in
                Label("\(TextUtils.abbreviatePath(result.path)): \(Self.reason(result.verdict))", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let blocked {
                Label(blocked, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.orange)
            }
            HStack {
                Text(count == 0 ? "Seçim yok" : "\(count) seçili · \(TextUtils.formatBytes(bytes))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(action: onTrash) {
                    Label("Çöp'e Taşı", systemImage: "trash")
                }
                .buttonStyle(GradientButtonStyle(tint: tint))
                .disabled(count == 0 || busy || blocked != nil)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
    }

    static func reason(_ verdict: EngineHelper.Verdict) -> String {
        switch verdict {
        case .allowed: return "taşındı"
        case let .refused(reason): return EngineHelper.describe(reason: reason)
        case let .failed(status): return "taşınamadı (\(status))"
        }
    }
}
