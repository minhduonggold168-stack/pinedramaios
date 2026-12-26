import Foundation

enum ModelSource: String, Codable, Equatable {
    case bundled
    case imported

    var isBuiltIn: Bool { self == .bundled }

    var badgeLabel: String {
        switch self {
        case .bundled: return "Built-in"
        case .imported: return "Import_Models"
        }
    }
}

struct LocalModelFile: Identifiable, Equatable {
    let id: String
    let url: URL
    let name: String
    let sizeBytes: Int64
    let source: ModelSource
    var sha256: String?
    var matchesKnownV2Hash: Bool

    var isBuiltIn: Bool { source.isBuiltIn }
    var isRecognizedV2Name: Bool {
        ModelLibraryService.isRecognizedV2Filename(name)
    }
}

/// Manages `.gguf` files from two sources:
/// (a) Read-only `Bundle.main/BundledModels/` (`Built-in`, opened straight via `llama.cpp` `mmap`
///     without copying to `Documents/` to save ~800 MB on iPhone 11), and
/// (b) `Documents/Import_Models/` (the ONLY folder shared via Files/iTunes — Vaults, Graphs,
///     and Receipts stay hidden in `Library/Application Support/`).
@MainActor
final class ModelLibraryService: ObservableObject {
    nonisolated static let expectedV2Filename = "pinepocket-v2-gemma3-1b-heretic-q4_k_m.gguf"
    nonisolated static let expectedV2Filenames = [
        "pinepocket-v2-gemma3-1b-heretic-q4_k_m.gguf",
        "pinepocket-v2-gemma3-1b-q4_k_m.gguf"
    ]
    nonisolated static let knownV2SHA256 = "a41c1c19a7301845c199ef62a1201d9c8e3e679e48440c405fbd931d962e5440"
    private static let selectedModelKey = "pinepocket.v2.selected_model_id"

    @Published var models: [LocalModelFile] = []
    @Published var selectedModelID: String?
    @Published var busyModelID: String?
    @Published var lastError: String?

    private let fm = FileManager.default

    nonisolated static func isRecognizedV2Filename(_ name: String) -> Bool {
        let lower = name.lowercased()
        return expectedV2Filenames.contains { $0.lowercased() == lower }
    }

    var selectedModel: LocalModelFile? {
        guard let selectedModelID else { return nil }
        return models.first(where: { $0.id == selectedModelID })
    }

    func refreshAsync() async {
        let cachedHashes: [String: (String?, Bool)] = Dictionary(
            uniqueKeysWithValues: models.map { ($0.id, ($0.sha256, $0.matchesKnownV2Hash)) }
        )
        let sorted = await Task.detached(priority: .userInitiated) {
            Self.scanModelsOnDisk(cachedHashes: cachedHashes)
        }.value
        applyScannedModels(sorted)
    }

    func refresh() {
        let cachedHashes: [String: (String?, Bool)] = Dictionary(
            uniqueKeysWithValues: models.map { ($0.id, ($0.sha256, $0.matchesKnownV2Hash)) }
        )
        applyScannedModels(Self.scanModelsOnDisk(cachedHashes: cachedHashes))
    }

    nonisolated private static func scanModelsOnDisk(
        cachedHashes: [String: (String?, Bool)]
    ) -> [LocalModelFile] {
        let fm = FileManager.default
        var discovered: [LocalModelFile] = []

        // (a) Read-only built-in models bundled inside Payload/PinePocket.app/BundledModels/
        if let bundledRoot = SandboxStorage.shared.bundledModelsRoot {
            let bundledFiles = (try? fm.contentsOfDirectory(
                at: bundledRoot,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            )) ?? []

            for url in bundledFiles where url.pathExtension.lowercased() == "gguf" {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                let cached = cachedHashes[url.path]
                discovered.append(
                    LocalModelFile(
                        id: url.path,
                        url: url,
                        name: url.lastPathComponent,
                        sizeBytes: size,
                        source: .bundled,
                        sha256: cached?.0,
                        matchesKnownV2Hash: cached?.1 ?? false
                    )
                )
            }
        }

        // (b) User-imported models inside Documents/Import_Models/
        let importRoot = SandboxStorage.shared.importModelsRoot
        SandboxStorage.shared.markExcludedFromBackup(importRoot)
        let importedFiles = (try? fm.contentsOfDirectory(
            at: importRoot,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        for url in importedFiles where url.pathExtension.lowercased() == "gguf" {
            SandboxStorage.shared.markExcludedFromBackup(url)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let cached = cachedHashes[url.path]
            discovered.append(
                LocalModelFile(
                    id: url.path,
                    url: url,
                    name: url.lastPathComponent,
                    sizeBytes: size,
                    source: .imported,
                    sha256: cached?.0,
                    matchesKnownV2Hash: cached?.1 ?? false
                )
            )
        }

        return discovered.sorted { lhs, rhs in
            if lhs.source != rhs.source {
                return lhs.isBuiltIn && !rhs.isBuiltIn
            }
            return lhs.name < rhs.name
        }
    }

    private func applyScannedModels(_ sorted: [LocalModelFile]) {
        models = sorted

        // Restore saved selection if still present, otherwise auto-select best default.
        let savedID = selectedModelID ?? UserDefaults.standard.string(forKey: Self.selectedModelKey)
        if let savedID, models.contains(where: { $0.id == savedID }) {
            selectedModelID = savedID
        } else {
            let bestDefault =
                models.first(where: { $0.isBuiltIn && $0.isRecognizedV2Name })
                ?? models.first(where: { $0.isBuiltIn })
                ?? models.first(where: { !$0.isBuiltIn && $0.isRecognizedV2Name })
                ?? models.first
            selectedModelID = bestDefault?.id
            if let id = selectedModelID {
                UserDefaults.standard.set(id, forKey: Self.selectedModelKey)
            }
        }
    }

    func selectModel(_ item: LocalModelFile) {
        selectedModelID = item.id
        UserDefaults.standard.set(item.id, forKey: Self.selectedModelKey)
    }

    func importModel(from sourceURL: URL) {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let dest = SandboxStorage.shared.importModelsRoot.appendingPathComponent(sourceURL.lastPathComponent)
        do {
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: sourceURL, to: dest)
            SandboxStorage.shared.markExcludedFromBackup(dest)
            lastError = nil
            refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func renameModel(_ item: LocalModelFile, to newName: String) {
        guard !item.isBuiltIn else {
            lastError = "Không thể đổi tên model Built-in nằm trong Bundle chỉ đọc."
            return
        }
        var clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !clean.lowercased().hasSuffix(".gguf") {
            clean += ".gguf"
        }
        let dest = SandboxStorage.shared.importModelsRoot.appendingPathComponent((clean as NSString).lastPathComponent)
        do {
            try fm.moveItem(at: item.url, to: dest)
            SandboxStorage.shared.markExcludedFromBackup(dest)
            if selectedModelID == item.id {
                selectedModelID = dest.path
                UserDefaults.standard.set(dest.path, forKey: Self.selectedModelKey)
            }
            lastError = nil
            refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func deleteModel(_ item: LocalModelFile) {
        guard !item.isBuiltIn else {
            lastError = "Không thể xóa model Built-in nằm trong Bundle chỉ đọc."
            return
        }
        do {
            try fm.removeItem(at: item.url)
            if selectedModelID == item.id {
                selectedModelID = nil
                UserDefaults.standard.removeObject(forKey: Self.selectedModelKey)
            }
            lastError = nil
            refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func verifySHA256(for item: LocalModelFile, appState: AppState) async {
        busyModelID = item.id
        defer { busyModelID = nil }
        let path = item.url.path
        let digest = await Task.detached(priority: .userInitiated) {
            try? PinePocketCoreBridge.shared.sha256File(path: path)
        }.value

        guard let digest, let idx = models.firstIndex(where: { $0.id == item.id }) else {
            lastError = "Không thể tính SHA-256 cho \(item.name)."
            return
        }
        models[idx].sha256 = digest
        models[idx].matchesKnownV2Hash = (digest.lowercased() == Self.knownV2SHA256)
        appState.recordReceipt(
            toolName: "model_verify_sha256",
            paramsJSON: "{\"model\":\"\(item.name)\",\"source\":\"\(item.source.rawValue)\"}",
            status: "success",
            exitCode: 0,
            artifactSha256: digest,
            summary: models[idx].matchesKnownV2Hash
                ? "SHA-256 khớp bản train PinePocket v2 chính thức."
                : "Đã tính SHA-256 cho \(item.name)."
        )
    }
}
