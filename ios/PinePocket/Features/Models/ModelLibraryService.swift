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

enum ModelQuantProfile: String, Codable, Equatable {
    case q3KM
    case bonsai25Q20
    case q4KM
    case other

    var displayName: String {
        switch self {
        case .q3KM: return "PineRing Q3 (Khuyên dùng)"
        case .bonsai25Q20: return "Bonsai 2.5 (Q2_0 · Thử nghiệm)"
        case .q4KM: return "Q4_K_M (RAM cao)"
        case .other: return "Tùy chỉnh"
        }
    }

    var isExperimental: Bool { self == .bonsai25Q20 }
    var isQ4HighRAM: Bool { self == .q4KM }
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

    var quantProfile: ModelQuantProfile {
        let lower = name.lowercased()
        if lower.contains("bonsai") || lower.contains("q2_0") || lower.contains("ptq1_0") || lower.contains("tq1_0") {
            return .bonsai25Q20
        }
        if lower.contains("q3_k") || lower.contains("q3_") {
            return .q3KM
        }
        if lower.contains("q4_k") || lower.contains("q4_") {
            return .q4KM
        }
        return .other
    }

    var requiresRAMWarningOn4GB: Bool {
        MemoryArbitrator.isLowRAMDevice && quantProfile == .q4KM
    }
}

/// Manages `.gguf` files from `Bundle.main/BundledModels/` and `Documents/Import_Models/`.
/// Defaults to `Q3_K_M` on iPhone 11 (4 GB RAM), supports experimental `Bonsai 2.5 2B/4B (Q2_0)`,
/// and runs 100% of disk scanning, file importing, and hashing off `@MainActor`.
@MainActor
final class ModelLibraryService: ObservableObject {
    nonisolated static let expectedV2Filename = "pinering-v3-q3_k_m.gguf"
    nonisolated static let expectedV2Filenames = [
        "pinering-v3-q3_k_m.gguf",
        "pinering-v3-gemma3-1b-q3_k_m.gguf",
        "bonsai-2.5-2b-q2_0.gguf",
        "bonsai-2.5-4b-q2_0.gguf",
        "pinepocket-v2-gemma3-1b-heretic-q4_k_m.gguf",
        "pinepocket-v2-gemma3-1b-q4_k_m.gguf"
    ]
    nonisolated static let knownV2SHA256 = "a41c1c19a7301845c199ef62a1201d9c8e3e679e48440c405fbd931d962e5440"
    private static let selectedModelKey = "pinering.v3.selected_model_id"
    private static let legacySelectedModelKey = "pinepocket.v2.selected_model_id"

    @Published var models: [LocalModelFile] = []
    @Published var selectedModelID: String?
    @Published var busyModelID: String?
    @Published var lastError: String?

    nonisolated static func isRecognizedV2Filename(_ name: String) -> Bool {
        let lower = name.lowercased()
        return expectedV2Filenames.contains { $0.lowercased() == lower }
    }

    var selectedModel: LocalModelFile? {
        guard let selectedModelID else { return nil }
        return models.first(where: { $0.id == selectedModelID })
    }

    func preferredModel(forProfile profile: ModelQuantProfile) -> LocalModelFile? {
        models.first(where: { $0.quantProfile == profile && $0.isBuiltIn })
            ?? models.first(where: { $0.quantProfile == profile })
    }

    func preferredFallbackModel(excludingQ4: Bool = true) -> LocalModelFile? {
        if let q3 = preferredModel(forProfile: .q3KM) { return q3 }
        if let bonsai = preferredModel(forProfile: .bonsai25Q20) { return bonsai }
        if excludingQ4 {
            return models.first(where: { $0.quantProfile != .q4KM })
        }
        return models.first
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
        Task { [weak self] in
            await self?.refreshAsync()
        }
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
        let isLowRAM = MemoryArbitrator.isLowRAMDevice

        let savedID = selectedModelID
            ?? UserDefaults.standard.string(forKey: Self.selectedModelKey)
            ?? UserDefaults.standard.string(forKey: Self.legacySelectedModelKey)

        if let savedID, let existing = models.first(where: { $0.id == savedID }) {
            // Auto-prefer Q3_K_M on 4 GB RAM if user never manually picked Q4 under PineRing v3.
            if isLowRAM && existing.quantProfile == .q4KM && UserDefaults.standard.string(forKey: Self.selectedModelKey) == nil,
               let q3 = preferredFallbackModel(excludingQ4: true) {
                selectedModelID = q3.id
                UserDefaults.standard.set(q3.id, forKey: Self.selectedModelKey)
            } else {
                selectedModelID = existing.id
            }
        } else {
            let bestDefault: LocalModelFile?
            if isLowRAM {
                bestDefault =
                    models.first(where: { $0.quantProfile == .q3KM && $0.isBuiltIn })
                    ?? models.first(where: { $0.quantProfile == .q3KM })
                    ?? models.first(where: { $0.quantProfile == .bonsai25Q20 })
                    ?? models.first(where: { $0.isBuiltIn })
                    ?? models.first
            } else {
                bestDefault =
                    models.first(where: { $0.isBuiltIn && $0.quantProfile == .q3KM })
                    ?? models.first(where: { $0.isBuiltIn })
                    ?? models.first
            }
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
        Task { [weak self] in
            let copyResult = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                let accessed = sourceURL.startAccessingSecurityScopedResource()
                defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
                let fm = FileManager.default
                let dest = SandboxStorage.shared.importModelsRoot.appendingPathComponent(sourceURL.lastPathComponent)
                do {
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: sourceURL, to: dest)
                    SandboxStorage.shared.markExcludedFromBackup(dest)
                    return .success(dest)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            switch copyResult {
            case .success:
                self.lastError = nil
                await self.refreshAsync()
            case .failure(let error):
                self.lastError = error.localizedDescription
            }
        }
    }

    func renameModel(_ item: LocalModelFile, to newName: String) {
        guard !item.isBuiltIn else {
            lastError = "Không thể đổi tên mô hình có sẵn."
            return
        }
        var clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !clean.lowercased().hasSuffix(".gguf") {
            clean += ".gguf"
        }
        let dest = SandboxStorage.shared.importModelsRoot.appendingPathComponent((clean as NSString).lastPathComponent)
        let oldID = item.id
        let oldURL = item.url
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    try FileManager.default.moveItem(at: oldURL, to: dest)
                    SandboxStorage.shared.markExcludedFromBackup(dest)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            switch result {
            case .success:
                if self.selectedModelID == oldID {
                    self.selectedModelID = dest.path
                    UserDefaults.standard.set(dest.path, forKey: Self.selectedModelKey)
                }
                self.lastError = nil
                await self.refreshAsync()
            case .failure(let error):
                self.lastError = error.localizedDescription
            }
        }
    }

    func deleteModel(_ item: LocalModelFile) {
        guard !item.isBuiltIn else {
            lastError = "Không thể xóa mô hình có sẵn."
            return
        }
        let oldID = item.id
        let oldURL = item.url
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    try FileManager.default.removeItem(at: oldURL)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            switch result {
            case .success:
                if self.selectedModelID == oldID {
                    self.selectedModelID = nil
                    UserDefaults.standard.removeObject(forKey: Self.selectedModelKey)
                }
                self.lastError = nil
                await self.refreshAsync()
            case .failure(let error):
                self.lastError = error.localizedDescription
            }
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
                ? "Tệp mô hình khớp bản PineRing/PinePocket chính thức."
                : "Đã kiểm tra tính toàn vẹn cho \(item.name)."
        )
    }
}
