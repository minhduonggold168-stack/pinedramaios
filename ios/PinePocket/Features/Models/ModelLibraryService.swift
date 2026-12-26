import Foundation

struct LocalModelFile: Identifiable, Equatable {
    let id: String
    let url: URL
    let name: String
    let sizeBytes: Int64
    var sha256: String?
    var matchesKnownV2Hash: Bool
}

/// Manages `.gguf` files exclusively inside `Documents/Import_Models/` (the ONLY folder shared
/// via Files/iTunes — Vaults, Graphs, and Receipts remain completely hidden in Application Support).
@MainActor
final class ModelLibraryService: ObservableObject {
    static let expectedV2Filename = "pinepocket-v2-gemma3-1b-q4_k_m.gguf"
    static let knownV2SHA256 = "a41c1c19a7301845c199ef62a1201d9c8e3e679e48440c405fbd931d962e5440"

    @Published var models: [LocalModelFile] = []
    @Published var busyModelID: String?
    @Published var lastError: String?

    private let fm = FileManager.default

    func refresh() {
        let root = SandboxStorage.shared.importModelsRoot
        SandboxStorage.shared.markExcludedFromBackup(root)
        let files = (try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        models = files
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                SandboxStorage.shared.markExcludedFromBackup(url)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                return LocalModelFile(
                    id: url.path,
                    url: url,
                    name: url.lastPathComponent,
                    sizeBytes: size,
                    sha256: nil,
                    matchesKnownV2Hash: false
                )
            }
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
        var clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !clean.lowercased().hasSuffix(".gguf") {
            clean += ".gguf"
        }
        let dest = SandboxStorage.shared.importModelsRoot.appendingPathComponent((clean as NSString).lastPathComponent)
        do {
            try fm.moveItem(at: item.url, to: dest)
            SandboxStorage.shared.markExcludedFromBackup(dest)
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
            paramsJSON: "{\"model\":\"\(item.name)\"}",
            status: "success",
            exitCode: 0,
            artifactSha256: digest,
            summary: models[idx].matchesKnownV2Hash
                ? "SHA-256 khớp bản train PinePocket v2 chính thức."
                : "Đã tính SHA-256 cho \(item.name)."
        )
    }
}
