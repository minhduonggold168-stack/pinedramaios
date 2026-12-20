import CryptoKit
import Foundation
import SwiftUI

struct OfflineVideoRecord: Codable, Equatable, Sendable {
    let video: VaultVideoItem
    let localFilename: String
    let downloadedAt: Date
    let fileSize: Int64
}

@MainActor
final class OfflineVideoStore: ObservableObject {
    static let shared = OfflineVideoStore()

    private enum Keys {
        static let records = "pinevault.offline.records.v1"
    }

    @Published private(set) var records: [String: OfflineVideoRecord] = [:]
    @Published private(set) var downloadingKeys: Set<String> = []
    @Published var lastError: String?

    private let storageDirectory: URL

    init() {
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.storageDirectory = docsDir.appendingPathComponent("OfflineVideos", isDirectory: true)
        ensureStorageDirectory()
        loadPersistedRecords()
    }

    var offlineVideos: [VaultVideoItem] {
        records.values
            .sorted { $0.downloadedAt > $1.downloadedAt }
            .map(\.video)
    }

    var totalOfflineBytes: Int64 {
        records.values.reduce(0) { $0 + $1.fileSize }
    }

    func localURL(for videoKey: String) -> URL? {
        guard let record = records[videoKey] else { return nil }
        let fileURL = storageDirectory.appendingPathComponent(record.localFilename)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return fileURL
    }

    func isDownloaded(_ video: VaultVideoItem) -> Bool {
        localURL(for: video.key) != nil
    }

    func isDownloading(_ video: VaultVideoItem) -> Bool {
        downloadingKeys.contains(video.key)
    }

    func download(video: VaultVideoItem, from remoteURL: URL) async {
        guard !downloadingKeys.contains(video.key) else { return }
        ensureStorageDirectory()

        downloadingKeys.insert(video.key)
        lastError = nil
        defer { downloadingKeys.remove(video.key) }

        do {
            let (tempURL, response) = try await URLSession.shared.download(from: remoteURL)
            defer {
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try? FileManager.default.removeItem(at: tempURL)
                }
            }

            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw VaultClientError.serverError("Tải ngoại tuyến thất bại (HTTP \(http.statusCode)).")
            }

            let filename = safeLocalFilename(for: video)
            let destinationURL = storageDirectory.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)

            let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
            let diskSize = (attrs?[.size] as? NSNumber)?.int64Value ?? video.size

            let record = OfflineVideoRecord(
                video: video,
                localFilename: filename,
                downloadedAt: Date(),
                fileSize: diskSize
            )
            records[video.key] = record
            persistRecords()
        } catch {
            lastError = "Không thể tải ngoại tuyến \"\(video.title)\": \(error.localizedDescription)"
        }
    }

    func removeOffline(videoKey: String) {
        if let existing = records[videoKey] {
            let url = storageDirectory.appendingPathComponent(existing.localFilename)
            try? FileManager.default.removeItem(at: url)
        }
        records.removeValue(forKey: videoKey)
        persistRecords()
    }

    func clearAllOffline() {
        for record in records.values {
            let url = storageDirectory.appendingPathComponent(record.localFilename)
            try? FileManager.default.removeItem(at: url)
        }
        records.removeAll()
        persistRecords()
    }

    private func ensureStorageDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: storageDirectory.path) {
            try? fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        }
        var mutableDir = storageDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableDir.setResourceValues(values)
    }

    private func safeLocalFilename(for video: VaultVideoItem) -> String {
        let digest = SHA256.hash(data: Data(video.key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let rawExt = URL(fileURLWithPath: video.filename).pathExtension.lowercased()
        let cleanExt = String(rawExt.filter { $0.isLetter || $0.isNumber }.prefix(8))
        let ext = cleanExt.isEmpty ? "mp4" : cleanExt
        return "\(hex).\(ext)"
    }

    private func loadPersistedRecords() {
        guard let data = UserDefaults.standard.data(forKey: Keys.records),
              let decoded = try? JSONDecoder().decode([String: OfflineVideoRecord].self, from: data) else {
            return
        }

        var valid: [String: OfflineVideoRecord] = [:]
        for (key, record) in decoded {
            let fileURL = storageDirectory.appendingPathComponent(record.localFilename)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                valid[key] = record
            }
        }
        records = valid
        if valid.count != decoded.count {
            persistRecords()
        }
    }

    private func persistRecords() {
        if let encoded = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(encoded, forKey: Keys.records)
        }
    }
}
