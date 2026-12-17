import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct VaultQuota: Codable, Equatable, Sendable {
    let usedBytes: Int64
    let limitBytes: Int64
    let remainingBytes: Int64
    let videoCount: Int
    let percentUsed: Double
}

struct VaultVideoItem: Codable, Identifiable, Equatable, Sendable {
    var id: String { key }
    let key: String
    let title: String
    let filename: String
    let contentType: String
    let size: Int64
    let uploadedAt: String
    let etag: String
    let streamPath: String
}

struct VaultVideosResponse: Codable {
    let videos: [VaultVideoItem]
    let quota: VaultQuota
}

struct MultipartInitResponse: Codable {
    let key: String
    let uploadId: String
    let chunkSizeBytes: Int
}

struct UploadedPartResponse: Codable, Sendable {
    let partNumber: Int
    let etag: String
}

struct VaultErrorResponse: Codable {
    let error: String?
}

struct VaultUploadProgress: Equatable {
    let title: String
    let uploadedBytes: Int64
    let totalBytes: Int64
    let statusText: String

    var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(uploadedBytes) / Double(totalBytes))
    }
}

struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mp4" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("pinevault-\(UUID().uuidString).\(ext)")
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

enum VaultClientError: LocalizedError {
    case invalidServerURL
    case missingFileSize
    case quotaExceeded
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "URL Worker Vault không hợp lệ. Vui lòng nhập URL bắt đầu bằng https://."
        case .missingFileSize:
            return "Không đọc được kích thước file video."
        case .quotaExceeded:
            return "Kho lưu trữ đã đầy hạn mức 100 GB."
        case .serverError(let message):
            return message
        }
    }
}

@MainActor
final class VaultService: ObservableObject {
    private enum Keys {
        static let baseURL = "pinevault.baseURL"
        static let accessKey = "pinevault.accessKey"
    }

    @Published var vaultBaseURL: String {
        didSet {
            UserDefaults.standard.set(vaultBaseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.baseURL)
        }
    }

    @Published var vaultAccessKey: String {
        didSet {
            UserDefaults.standard.set(vaultAccessKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.accessKey)
        }
    }

    @Published var videos: [VaultVideoItem] = []
    @Published var quota: VaultQuota?
    @Published var isLoading = false
    @Published var isUploading = false
    @Published var uploadProgress: VaultUploadProgress?
    @Published var errorMessage: String?

    private let session: URLSession

    init() {
        self.vaultBaseURL = UserDefaults.standard.string(forKey: Keys.baseURL) ?? ""
        self.vaultAccessKey = UserDefaults.standard.string(forKey: Keys.accessKey) ?? ""
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: config)
    }

    var isConfigured: Bool {
        normalizedOriginURL() != nil
    }

    func normalizedOriginURL() -> URL? {
        let trimmed = vaultBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        let isLocal = host == "127.0.0.1" || host == "localhost"
        guard scheme == "https" || (scheme == "http" && isLocal) else {
            return nil
        }
        var clean = URLComponents()
        clean.scheme = scheme
        clean.host = host
        clean.port = components.port
        return clean.url
    }

    func streamURL(for video: VaultVideoItem) -> URL? {
        guard let origin = normalizedOriginURL() else { return nil }
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let encodedKey = video.key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? video.key
        components.percentEncodedPath = "/stream/" + encodedKey
        let trimmedKey = vaultAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            components.queryItems = [URLQueryItem(name: "key", value: trimmedKey)]
        }
        return components.url
    }

    func refreshLibrary() async {
        guard let origin = normalizedOriginURL() else {
            errorMessage = nil
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            let url = origin.appendingPathComponent("api/videos")
            var req = URLRequest(url: url)
            applyAuthHeader(to: &req)
            let (data, response) = try await session.data(for: req)
            try validateHTTP(response: response, data: data)
            let decoded = try JSONDecoder().decode(VaultVideosResponse.self, from: data)
            self.videos = decoded.videos
            self.quota = decoded.quota
            self.errorMessage = nil
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func deleteVideo(_ video: VaultVideoItem) async {
        guard let origin = normalizedOriginURL() else { return }
        do {
            guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
                throw VaultClientError.invalidServerURL
            }
            let encodedKey = video.key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? video.key
            components.percentEncodedPath = "/api/videos/" + encodedKey
            guard let url = components.url else { throw VaultClientError.invalidServerURL }

            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            applyAuthHeader(to: &req)
            let (data, response) = try await session.data(for: req)
            try validateHTTP(response: response, data: data)
            await refreshLibrary()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func uploadVideo(fileURL: URL, title: String) async {
        guard let origin = normalizedOriginURL() else {
            errorMessage = VaultClientError.invalidServerURL.localizedDescription
            return
        }

        isUploading = true
        errorMessage = nil
        defer {
            isUploading = false
            uploadProgress = nil
        }

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            guard let rawSize = attrs[.size] as? NSNumber else {
                throw VaultClientError.missingFileSize
            }
            let totalBytes = rawSize.int64Value
            if totalBytes <= 0 {
                throw VaultClientError.missingFileSize
            }
            if let quota, totalBytes > quota.remainingBytes {
                throw VaultClientError.quotaExceeded
            }

            let filename = fileURL.lastPathComponent.isEmpty ? "video.mp4" : fileURL.lastPathComponent
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? filename
                : title.trimmingCharacters(in: .whitespacesAndNewlines)
            let contentType = mimeType(forExtension: fileURL.pathExtension)
            let defaultChunkSize = 8 * 1024 * 1024

            if totalBytes <= Int64(defaultChunkSize) {
                uploadProgress = VaultUploadProgress(
                    title: cleanTitle,
                    uploadedBytes: 0,
                    totalBytes: totalBytes,
                    statusText: "Đang tải video lên..."
                )
                let bodyData = try Data(contentsOf: fileURL)
                var req = URLRequest(url: origin.appendingPathComponent("api/uploads/simple"))
                req.httpMethod = "PUT"
                req.setValue(contentType, forHTTPHeaderField: "Content-Type")
                req.setValue(
                    filename.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? filename,
                    forHTTPHeaderField: "X-Video-Filename"
                )
                req.setValue(
                    cleanTitle.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanTitle,
                    forHTTPHeaderField: "X-Video-Title"
                )
                applyAuthHeader(to: &req)

                let (data, response) = try await session.upload(for: req, from: bodyData)
                try validateHTTP(response: response, data: data)
                uploadProgress = VaultUploadProgress(
                    title: cleanTitle,
                    uploadedBytes: totalBytes,
                    totalBytes: totalBytes,
                    statusText: "Hoàn tất!"
                )
                await refreshLibrary()
                return
            }

            uploadProgress = VaultUploadProgress(
                title: cleanTitle,
                uploadedBytes: 0,
                totalBytes: totalBytes,
                statusText: "Đang khởi tạo phiên đa luồng..."
            )

            let initPayload: [String: Any] = [
                "filename": filename,
                "title": cleanTitle,
                "contentType": contentType,
                "size": totalBytes
            ]
            var initReq = URLRequest(url: origin.appendingPathComponent("api/uploads/init"))
            initReq.httpMethod = "POST"
            initReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            initReq.httpBody = try JSONSerialization.data(withJSONObject: initPayload)
            applyAuthHeader(to: &initReq)

            let (initData, initResp) = try await session.data(for: initReq)
            try validateHTTP(response: initResp, data: initData)
            let initInfo = try JSONDecoder().decode(MultipartInitResponse.self, from: initData)

            let chunkSize = max(5 * 1024 * 1024, initInfo.chunkSizeBytes)
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }

            var uploadedParts: [UploadedPartResponse] = []
            var uploadedBytes: Int64 = 0
            var partNumber = 1
            let accessKeySnapshot = vaultAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let urlSession = self.session

            while true {
                guard let chunkData = try handle.read(upToCount: chunkSize), !chunkData.isEmpty else {
                    break
                }

                let currentPart = partNumber
                partNumber += 1

                uploadProgress = VaultUploadProgress(
                    title: cleanTitle,
                    uploadedBytes: uploadedBytes,
                    totalBytes: totalBytes,
                    statusText: "Đang tải mảnh \(currentPart)..."
                )

                var components = URLComponents(
                    url: origin.appendingPathComponent("api/uploads/part"),
                    resolvingAgainstBaseURL: false
                )
                components?.queryItems = [
                    URLQueryItem(name: "key", value: initInfo.key),
                    URLQueryItem(name: "uploadId", value: initInfo.uploadId),
                    URLQueryItem(name: "partNumber", value: "\(currentPart)")
                ]
                guard let partURL = components?.url else {
                    throw VaultClientError.invalidServerURL
                }

                var partReq = URLRequest(url: partURL)
                partReq.httpMethod = "PUT"
                partReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                if !accessKeySnapshot.isEmpty {
                    partReq.setValue(accessKeySnapshot, forHTTPHeaderField: "X-Vault-Key")
                }

                let (partData, partResp) = try await urlSession.upload(for: partReq, from: chunkData)
                try validateHTTP(response: partResp, data: partData)
                let uploadedPart = try JSONDecoder().decode(UploadedPartResponse.self, from: partData)
                uploadedParts.append(uploadedPart)
                uploadedBytes += Int64(chunkData.count)

                uploadProgress = VaultUploadProgress(
                    title: cleanTitle,
                    uploadedBytes: uploadedBytes,
                    totalBytes: totalBytes,
                    statusText: "Đã tải \(Self.formatBytes(uploadedBytes)) / \(Self.formatBytes(totalBytes))"
                )
            }

            uploadProgress = VaultUploadProgress(
                title: cleanTitle,
                uploadedBytes: totalBytes,
                totalBytes: totalBytes,
                statusText: "Đang ghép video..."
            )

            let sortedParts = uploadedParts.sorted { $0.partNumber < $1.partNumber }
            let completeBody: [String: Any] = [
                "key": initInfo.key,
                "uploadId": initInfo.uploadId,
                "parts": sortedParts.map { ["partNumber": $0.partNumber, "etag": $0.etag] }
            ]
            var completeReq = URLRequest(url: origin.appendingPathComponent("api/uploads/complete"))
            completeReq.httpMethod = "POST"
            completeReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            completeReq.httpBody = try JSONSerialization.data(withJSONObject: completeBody)
            applyAuthHeader(to: &completeReq)

            let (completeData, completeResp) = try await session.data(for: completeReq)
            try validateHTTP(response: completeResp, data: completeData)
            await refreshLibrary()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let gb = Double(bytes) / (1024.0 * 1024.0 * 1024.0)
        if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    private func applyAuthHeader(to request: inout URLRequest) {
        let trimmed = vaultAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            request.setValue(trimmed, forHTTPHeaderField: "X-Vault-Key")
        }
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            if let decoded = try? JSONDecoder().decode(VaultErrorResponse.self, from: data),
               let msg = decoded.error, !msg.isEmpty {
                throw VaultClientError.serverError(msg)
            }
            throw VaultClientError.serverError("Máy chủ trả về lỗi HTTP \(http.statusCode).")
        }
    }

    private func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "mov":
            return "video/quicktime"
        case "m4v":
            return "video/x-m4v"
        case "webm":
            return "video/webm"
        case "mkv":
            return "video/x-matroska"
        case "m3u8":
            return "application/vnd.apple.mpegurl"
        default:
            return "video/mp4"
        }
    }
}
