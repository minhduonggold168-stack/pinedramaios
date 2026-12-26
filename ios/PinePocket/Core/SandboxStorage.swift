import Foundation

/// Manages single-user local sandbox directories.
/// Vaults, Compartments, SQLite Graphs, Receipts, and Exports live strictly in Application Support
/// so Files/iTunes file sharing ONLY exposes `Documents/Import_Models/`.
final class SandboxStorage {
    static let shared = SandboxStorage()

    let appSupportRoot: URL
    let graphDBURL: URL
    let vaultsRoot: URL
    let compartmentsRoot: URL
    let exportsRoot: URL
    let logsRoot: URL
    let brainLogURL: URL
    let importModelsRoot: URL

    private let fm = FileManager.default

    private init() {
        let baseSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let baseDocs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory

        appSupportRoot = baseSupport.appendingPathComponent("PinePocket", isDirectory: true)
        graphDBURL = appSupportRoot.appendingPathComponent("pinepocket_graph.db", isDirectory: false)
        vaultsRoot = appSupportRoot.appendingPathComponent("Vaults", isDirectory: true)
        compartmentsRoot = appSupportRoot.appendingPathComponent("Compartments", isDirectory: true)
        exportsRoot = appSupportRoot.appendingPathComponent("Exports", isDirectory: true)
        logsRoot = appSupportRoot.appendingPathComponent("logs", isDirectory: true)
        brainLogURL = logsRoot.appendingPathComponent("brain.log", isDirectory: false)
        importModelsRoot = baseDocs.appendingPathComponent("Import_Models", isDirectory: true)

        bootstrapDirectories()
    }

    func bootstrapDirectories() {
        let dirs = [appSupportRoot, vaultsRoot, compartmentsRoot, exportsRoot, logsRoot, importModelsRoot]
        for dir in dirs {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            markExcludedFromBackup(dir)
        }
        markExcludedFromBackup(graphDBURL)
        markExcludedFromBackup(brainLogURL)
    }

    @discardableResult
    func markExcludedFromBackup(_ url: URL) -> Bool {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try mutable.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    func isExcludedFromBackup(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup ?? false
    }

    func compartmentDirectory(id: String) -> URL {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let dir = compartmentsRoot.appendingPathComponent(safe.isEmpty ? "default" : safe, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        markExcludedFromBackup(dir)
        return dir
    }

    func vaultDirectory(id: String) -> URL {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let dir = vaultsRoot.appendingPathComponent(safe.isEmpty ? "personal" : safe, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        markExcludedFromBackup(dir)
        return dir
    }

    func exportURL(filename: String) -> URL {
        let safeName = (filename as NSString).lastPathComponent
        let target = exportsRoot.appendingPathComponent(safeName, isDirectory: false)
        markExcludedFromBackup(exportsRoot)
        return target
    }

    var bundledModelsRoot: URL? {
        Bundle.main.url(forResource: "BundledModels", withExtension: nil)
    }

    var allProtectedExcluded: Bool {
        [appSupportRoot, vaultsRoot, compartmentsRoot, exportsRoot, logsRoot, importModelsRoot]
            .allSatisfy { isExcludedFromBackup($0) }
    }
}
