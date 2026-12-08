import Foundation
import Observation

/// Large files in the home folder that have not been opened for a while.
/// Picked files go to the Trash through the engine's checks.
@MainActor
@Observable
final class LargeFilesStore {
    enum Age: Int, CaseIterable, Identifiable {
        case all = 0
        case months3 = 90
        case months6 = 180
        case year = 365

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .all: return "Hepsi"
            case .months3: return "3 aydır açılmamış"
            case .months6: return "6 aydır açılmamış"
            case .year: return "1 yıldır açılmamış"
            }
        }
    }

    enum MinimumSize: Int64, CaseIterable, Identifiable {
        case mb100 = 104_857_600
        case mb500 = 524_288_000
        case gb1 = 1_073_741_824

        var id: Int64 { rawValue }
        var title: String {
            switch self {
            case .mb100: return "100 MB+"
            case .mb500: return "500 MB+"
            case .gb1: return "1 GB+"
            }
        }
    }

    private(set) var files: [FoundFile] = []
    private(set) var isScanning = false
    private(set) var isTrashing = false
    private(set) var scannedAt: Date?
    private(set) var errorMessage: String?
    private(set) var refused: [EngineHelper.PathResult] = []
    var selection: Set<String> = []
    var age: Age = .months6
    var minimumSize: MinimumSize = .mb100
    var console: ConsoleLog?
    var helper = EngineHelper()
    private var task: Task<Void, Never>?

    var visible: [FoundFile] {
        let cutoff = Date().addingTimeInterval(-Double(age.rawValue) * 86_400)
        return files.filter { file in
            guard file.size >= minimumSize.rawValue else { return false }
            guard age != .all else { return true }
            return (file.lastTouched ?? .distantPast) < cutoff
        }
    }

    var selectedFiles: [FoundFile] { files.filter { selection.contains($0.path) } }
    var selectedBytes: Int64 { selectedFiles.reduce(0) { $0 + $1.size } }

    func scan() {
        guard !isScanning, !isTrashing else { return }
        isScanning = true
        errorMessage = nil
        selection = []
        refused = []
        console?.append("Büyük dosya taraması", source: "large-files")
        task = Task {
            let found = await Task.detached(priority: .utility) { LargeFileFinder().find() }.value
            self.files = found
            self.scannedAt = Date()
            self.isScanning = false
            self.console?.append("\(found.count) büyük dosya bulundu", source: "large-files")
        }
    }

    func toggle(_ file: FoundFile) {
        if selection.contains(file.path) { selection.remove(file.path) } else { selection.insert(file.path) }
    }

    func trashSelected() {
        let paths = selectedFiles.map(\.path)
        guard !paths.isEmpty, !isTrashing else { return }
        isTrashing = true
        refused = []
        console?.append("Çöp'e taşınıyor: \(paths.count) dosya", source: "large-files")
        Task {
            do {
                let results = try await helper.trash(paths, command: "madmole-large-files")
                let moved = Set(results.filter { $0.verdict == .allowed }.map(\.path))
                self.files.removeAll { moved.contains($0.path) }
                self.selection.subtract(moved)
                self.refused = results.filter { $0.verdict != .allowed }
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.isTrashing = false
        }
    }
}

/// Copies with identical contents in the user's own folders.
@MainActor
@Observable
final class DuplicatesStore {
    private(set) var groups: [DuplicateFinder.Group] = []
    private(set) var isScanning = false
    private(set) var isTrashing = false
    private(set) var progress: Double = 0
    private(set) var scannedAt: Date?
    private(set) var errorMessage: String?
    private(set) var refused: [EngineHelper.PathResult] = []
    var selection: Set<String> = []
    var console: ConsoleLog?
    var helper = EngineHelper()

    var reclaimable: Int64 { groups.reduce(0) { $0 + $1.reclaimable } }

    var selectedBytes: Int64 {
        groups.reduce(0) { total, group in
            total + group.files.filter { selection.contains($0.path) }.reduce(0) { $0 + $1.size }
        }
    }

    /// Groups whose every copy is ticked: trashing is refused until one stays.
    var groupsWithoutKeeper: [DuplicateFinder.Group] {
        DuplicateFinder.fullySelected(groups, selection: selection)
    }

    func scan() {
        guard !isScanning, !isTrashing else { return }
        isScanning = true
        progress = 0
        errorMessage = nil
        selection = []
        refused = []
        console?.append("Kopya dosya taraması", source: "duplicates")
        Task {
            let found = await Task.detached(priority: .utility) { () -> [DuplicateFinder.Group] in
                DuplicateFinder().find(progress: { value in
                    Task { @MainActor [weak self] in self?.progress = value }
                })
            }.value
            self.groups = found
            self.scannedAt = Date()
            self.isScanning = false
            self.progress = 1
            self.console?.append("\(found.count) kopya grubu bulundu", source: "duplicates")
        }
    }

    func toggle(_ file: FoundFile) {
        if selection.contains(file.path) { selection.remove(file.path) } else { selection.insert(file.path) }
    }

    /// Ticks every copy but the oldest in each group.
    func selectAllButOldest() {
        selection = DuplicateFinder.allButOldest(groups)
    }

    func trashSelected() {
        guard groupsWithoutKeeper.isEmpty, !isTrashing else { return }
        let paths = groups.flatMap(\.files).map(\.path).filter { selection.contains($0) }
        guard !paths.isEmpty else { return }
        isTrashing = true
        refused = []
        console?.append("Çöp'e taşınıyor: \(paths.count) kopya", source: "duplicates")
        Task {
            do {
                let results = try await helper.trash(paths, command: "madmole-duplicates")
                let moved = Set(results.filter { $0.verdict == .allowed }.map(\.path))
                self.groups = self.groups.compactMap { group in
                    var group = group
                    group.files.removeAll { moved.contains($0.path) }
                    return group.files.count > 1 ? group : nil
                }
                self.selection.subtract(moved)
                self.refused = results.filter { $0.verdict != .allowed }
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.isTrashing = false
        }
    }
}
