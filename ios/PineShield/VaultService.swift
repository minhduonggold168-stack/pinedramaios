import AuthenticationServices
import Foundation
import PhotosUI
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct VaultQuota: Codable, Equatable, Sendable {
    let usedBytes: Int64
    let reservedBytes: Int64?
    let activeUploads: Int?
    let limitBytes: Int64
    let remainingBytes: Int64
    let videoCount: Int
    let percentUsed: Double
}

struct VaultUser: Codable, Equatable, Sendable {
    let id: String
    let email: String
    let displayName: String
    let plan: String
    let quotaBytes: Int64
}

struct VaultAuthConfig: Codable, Equatable, Sendable {
    let googleEnabled: Bool
    let otpEnabled: Bool
    let allowedDomains: [String]
    let defaultUserQuotaGb: Int
    let globalQuotaGb: Int
    let chunkSizeMb: Int
}

struct VaultAuthMeResponse: Codable {
    let authenticated: Bool
    let user: VaultUser?
    let quota: VaultQuota?
}

struct OTPRequestResponse: Codable {
    let ok: Bool
    let email: String
    let expiresInSeconds: Int
    let devOtpPreview: String?
}

struct OTPVerifyResponse: Codable {
    let ok: Bool
    let token: String
    let user: VaultUser
    let quota: VaultQuota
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

struct BridgeConfigResponse: Codable {
    let vaultUrl: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case vaultUrl = "vault_url"
        case updatedAt = "updated_at"
    }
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
    case serverOffline
    case missingFileSize
    case quotaExceeded
    case authCanceledOrFailed(String)
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return VaultService.unconfiguredMessage
        case .serverOffline:
            return VaultService.pcOfflineMessage
        case .missingFileSize:
            return "Không đọc được kích thước file video."
        case .quotaExceeded:
            return "Không đủ dung lượng trong gói 10 GB miễn phí của tài khoản."
        case .authCanceledOrFailed(let msg):
            return msg
        case .serverError(let message):
            return message
        }
    }
}

enum KeychainTokenStore {
    private static let service = "com.pineshield.dns.pinevault"
    private static let account = "session_jwt"

    static func saveToken(_ token: String) {
        guard let data = token.data(using: .utf8) else { return }
        clearToken()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func clearToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
final class GoogleWebAuthCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                return window
            }
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
    }

    func authenticate(startURL: URL) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: startURL,
                callbackURLScheme: AppConfig.oauthCallbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor [weak self] in
                    self?.activeSession = nil
                }
                if let error {
                    continuation.resume(
                        throwing: VaultClientError.authCanceledOrFailed(
                            "Đăng nhập Google đã bị hủy hoặc gặp lỗi: \(error.localizedDescription)"
                        )
                    )
                    return
                }
                guard let callbackURL,
                      let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                      let token = comps.queryItems?.first(where: { $0.name == "token" })?.value,
                      !token.isEmpty else {
                    continuation.resume(
                        throwing: VaultClientError.authCanceledOrFailed(
                            "Không nhận được mã phiên đăng nhập từ Google."
                        )
                    )
                    return
                }
                continuation.resume(returning: token)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(
                    throwing: VaultClientError.authCanceledOrFailed(
                        "Không thể mở phiên đăng nhập Google."
                    )
                )
            }
        }
    }
}

@MainActor
final class VaultService: ObservableObject {
    static let unconfiguredMessage = "Chưa cấu hình trạm điều phối hoặc URL máy chủ PineVault"
    static let pcOfflineMessage = "Kho Video tạm nghỉ (PC đang tắt) — bảng tin YouTube và video Offline vẫn dùng bình thường"

    private enum Keys {
        static let baseURL = "pinevault.baseURL"
        static let manualOverride = "pinevault.useManualServerOverride"
        static let bridgeUpdatedAt = "pinevault.bridgeUpdatedAt"
    }

    @Published var vaultBaseURL: String {
        didSet {
            UserDefaults.standard.set(vaultBaseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.baseURL)
        }
    }

    @Published var useManualServerOverride: Bool {
        didSet {
            UserDefaults.standard.set(useManualServerOverride, forKey: Keys.manualOverride)
        }
    }

    @Published var bridgeUpdatedAt: String? {
        didSet {
            if let bridgeUpdatedAt, !bridgeUpdatedAt.isEmpty {
                UserDefaults.standard.set(bridgeUpdatedAt, forKey: Keys.bridgeUpdatedAt)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.bridgeUpdatedAt)
            }
        }
    }

    @Published var currentUser: VaultUser?
    @Published var authConfig: VaultAuthConfig?
    @Published var videos: [VaultVideoItem] = []
    @Published var quota: VaultQuota?
    @Published var isLoading = false
    @Published var isAuthenticating = false
    @Published var isUploading = false
    @Published var isRefreshingBridge = false
    @Published var isServerOffline = false
    @Published var bridgeStatusMessage: String?
    @Published var uploadProgress: VaultUploadProgress?
    @Published var authMessage: String?
    @Published var errorMessage: String?

    private let session: URLSession
    private var sessionToken: String?
    private let googleCoordinator = GoogleWebAuthCoordinator()

    init() {
        let manualOverride = UserDefaults.standard.bool(forKey: Keys.manualOverride)
        let saved = UserDefaults.standard.string(forKey: Keys.baseURL)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.useManualServerOverride = manualOverride
        self.bridgeUpdatedAt = UserDefaults.standard.string(forKey: Keys.bridgeUpdatedAt)
        self.vaultBaseURL = saved.isEmpty ? AppConfig.DEFAULT_VAULT_SERVER_URL : saved
        self.sessionToken = KeychainTokenStore.loadToken()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: config)
    }

    var hasBridgeConfigured: Bool {
        AppConfig.bridgeConfigURL != nil
    }

    var bridgeEndpointDisplay: String {
        AppConfig.bridgeConfigURL?.absoluteString ?? ""
    }

    var isBridgeConfiguredWithoutActivePC: Bool {
        !useManualServerOverride && hasBridgeConfigured && !isConfigured
    }

    static func sanitizeHTTPSURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        var clean = URLComponents()
        clean.scheme = "https"
        clean.host = host
        clean.port = components.port
        let cleanPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !cleanPath.isEmpty {
            clean.path = "/" + cleanPath
        }
        return clean.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func isValidGmailAddress(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = String(parts[0])
        let domain = String(parts[1])
        guard !local.isEmpty, local.count <= 64,
              domain == "gmail.com" || domain == "googlemail.com" else {
            return false
        }
        return local.range(of: "^[a-z0-9._+-]+$", options: .regularExpression) != nil
    }

    var isConfigured: Bool {
        normalizedOriginURL() != nil
    }

    var isSignedIn: Bool {
        currentUser != nil && sessionToken != nil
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
        return URL(string: origin.absoluteString + video.streamPath)
    }

    func resolveBridgeServerURLIfNeeded(force: Bool = false) async {
        if useManualServerOverride {
            if force {
                bridgeStatusMessage = "Đang bật Ghi đè URL thủ công."
            }
            return
        }

        guard let bridgeURL = AppConfig.bridgeConfigURL else {
            if !isConfigured {
                bridgeStatusMessage = Self.unconfiguredMessage
            }
            return
        }

        if isRefreshingBridge && !force {
            return
        }

        isRefreshingBridge = true
        defer { isRefreshingBridge = false }

        do {
            var req = URLRequest(
                url: bridgeURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 5
            )
            req.httpMethod = "GET"
            let (data, response) = try await session.data(for: req)
            try validateHTTP(response: response, data: data)
            let decoded = try JSONDecoder().decode(BridgeConfigResponse.self, from: data)
            bridgeUpdatedAt = decoded.updatedAt

            if let rawVaultURL = decoded.vaultUrl,
               let cleanURL = Self.sanitizeHTTPSURL(rawVaultURL) {
                if vaultBaseURL != cleanURL {
                    vaultBaseURL = cleanURL
                }
                isServerOffline = false
                errorMessage = nil
                bridgeStatusMessage = "Đã cập nhật URL máy chủ từ PinePlay Bridge."
            } else {
                isServerOffline = true
                bridgeStatusMessage = Self.pcOfflineMessage
            }
        } catch {
            bridgeStatusMessage = "Không đọc được trạm điều phối: \(error.localizedDescription)"
        }
    }

    func refreshServerFromBridgeAndSync() async {
        await resolveBridgeServerURLIfNeeded(force: true)
        if isConfigured {
            await connectAndSync()
        }
    }

    func connectAndSync() async {
        await fetchAuthConfig()
        await fetchCurrentUser()
        if isSignedIn {
            await refreshLibrary()
        }
    }

    func fetchAuthConfig() async {
        guard let origin = normalizedOriginURL() else {
            if !hasBridgeConfigured {
                errorMessage = Self.unconfiguredMessage
            }
            return
        }
        do {
            let url = origin.appendingPathComponent("api/auth/config")
            var req = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 8
            )
            req.httpMethod = "GET"
            let (data, response) = try await session.data(for: req)
            try validateHTTP(response: response, data: data)
            self.authConfig = try JSONDecoder().decode(VaultAuthConfig.self, from: data)
            self.isServerOffline = false
            self.errorMessage = nil
        } catch {
            handleRequestError(error)
        }
    }

    func fetchCurrentUser() async {
        guard let origin = normalizedOriginURL() else { return }
        guard let token = sessionToken, !token.isEmpty else {
            self.currentUser = nil
            return
        }
        do {
            var req = URLRequest(
                url: origin.appendingPathComponent("api/auth/me"),
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 8
            )
            applyAuthHeader(to: &req)
            let (data, response) = try await session.data(for: req)
            try validateHTTP(response: response, data: data)
            let decoded = try JSONDecoder().decode(VaultAuthMeResponse.self, from: data)
            self.isServerOffline = false
            if decoded.authenticated, let user = decoded.user {
                self.currentUser = user
                if let q = decoded.quota {
                    self.quota = q
                }
                self.errorMessage = nil
            } else {
                clearSessionState()
            }
        } catch {
            handleRequestError(error)
        }
    }

    func requestOTP(email: String, displayName: String) async -> OTPRequestResponse? {
        guard Self.isValidGmailAddress(email) else {
            errorMessage = "Vui lòng nhập địa chỉ Gmail hợp lệ (ví dụ: tenban@gmail.com)."
            return nil
        }
        guard let origin = normalizedOriginURL() else {
            errorMessage = VaultClientError.invalidServerURL.localizedDescription
            return nil
        }
        isAuthenticating = true
        authMessage = nil
        errorMessage = nil
        defer { isAuthenticating = false }

        do {
            var req = URLRequest(
                url: origin.appendingPathComponent("api/auth/otp/request"),
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 10
            )
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
                "displayName": displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            ])
            let (data, response) = try await session.data(for: req)
            try validateHTTP(response: response, data: data)
            let decoded = try JSONDecoder().decode(OTPRequestResponse.self, from: data)
            isServerOffline = false
            if let preview = decoded.devOtpPreview {
                authMessage = "Mã OTP thử nghiệm cục bộ: \(preview)"
            } else {
                authMessage = "Đã gửi mã xác thực 6 số tới \(decoded.email)."
            }
            return decoded
        } catch {
            handleRequestError(error)
            return nil
        }
    }

    func verifyOTP(email: String, code: String, displayName: String) async -> Bool {
        guard let origin = normalizedOriginURL() else {
            errorMessage = VaultClientError.invalidServerURL.localizedDescription
            return false
        }
        isAuthenticating = true
        authMessage = nil
        errorMessage = nil
        defer { isAuthenticating = false }

        do {
            var req = URLRequest(
                url: origin.appendingPathComponent("api/auth/otp/verify"),
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 10
            )
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
                "code": code.trimmingCharacters(in: .whitespacesAndNewlines),
                "displayName": displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            ])
            let (data, response) = try await session.data(for: req)
            try validateHTTP(response: response, data: data)
            let decoded = try JSONDecoder().decode(OTPVerifyResponse.self, from: data)
            isServerOffline = false
            sessionToken = decoded.token
            KeychainTokenStore.saveToken(decoded.token)
            currentUser = decoded.user
            quota = decoded.quota
            await refreshLibrary()
            return true
        } catch {
            handleRequestError(error)
            return false
        }
    }

    func signInWithGoogle() async {
        guard let origin = normalizedOriginURL() else {
            errorMessage = VaultClientError.invalidServerURL.localizedDescription
            return
        }
        isAuthenticating = true
        authMessage = nil
        errorMessage = nil
        defer { isAuthenticating = false }

        do {
            var comps = URLComponents(
                url: origin.appendingPathComponent("api/auth/google/start"),
                resolvingAgainstBaseURL: false
            )
            comps?.queryItems = [URLQueryItem(name: "client", value: "ios")]
            guard let startURL = comps?.url else {
                throw VaultClientError.invalidServerURL
            }
            let token = try await googleCoordinator.authenticate(startURL: startURL)
            sessionToken = token
            KeychainTokenStore.saveToken(token)
            await fetchCurrentUser()
            if isSignedIn {
                await refreshLibrary()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func logout() async {
        if let origin = normalizedOriginURL() {
            var req = URLRequest(
                url: origin.appendingPathComponent("api/auth/logout"),
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 5
            )
            req.httpMethod = "POST"
            applyAuthHeader(to: &req)
            _ = try? await session.data(for: req)
        }
        clearSessionState()
    }

    func refreshLibrary() async {
        guard let origin = normalizedOriginURL(), isSignedIn else {
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            let url = origin.appendingPathComponent("api/videos")
            var req = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 10
            )
            applyAuthHeader(to: &req)
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                clearSessionState()
                return
            }
            try validateHTTP(response: response, data: data)
            let decoded = try JSONDecoder().decode(VaultVideosResponse.self, from: data)
            self.videos = decoded.videos
            self.quota = decoded.quota
            self.isServerOffline = false
            self.errorMessage = nil
        } catch {
            handleRequestError(error)
        }
    }

    func deleteVideo(_ video: VaultVideoItem) async {
        guard let origin = normalizedOriginURL(), isSignedIn else { return }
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
            self.isServerOffline = false
            await refreshLibrary()
        } catch {
            handleRequestError(error)
        }
    }

    func uploadVideo(fileURL: URL, title: String) async {
        guard let origin = normalizedOriginURL() else {
            errorMessage = VaultClientError.invalidServerURL.localizedDescription
            return
        }
        guard let token = sessionToken, !token.isEmpty else {
            errorMessage = "Vui lòng đăng nhập Gmail trước khi tải video lên."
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
            let chunkMb = authConfig?.chunkSizeMb ?? 16
            let defaultChunkSize = max(5, chunkMb) * 1024 * 1024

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
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

                let (data, response) = try await session.upload(for: req, from: bodyData)
                try validateHTTP(response: response, data: data)
                self.isServerOffline = false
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
            initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            initReq.httpBody = try JSONSerialization.data(withJSONObject: initPayload)

            let (initData, initResp) = try await session.data(for: initReq)
            try validateHTTP(response: initResp, data: initData)
            let initInfo = try JSONDecoder().decode(MultipartInitResponse.self, from: initData)

            let chunkSize = max(5 * 1024 * 1024, initInfo.chunkSizeBytes)
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }

            var uploadedParts: [UploadedPartResponse] = []
            var uploadedBytes: Int64 = 0
            var partNumber = 1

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
                partReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

                let (partData, partResp) = try await session.upload(for: partReq, from: chunkData)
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
            completeReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            completeReq.httpBody = try JSONSerialization.data(withJSONObject: completeBody)

            let (completeData, completeResp) = try await session.data(for: completeReq)
            try validateHTTP(response: completeResp, data: completeData)
            self.isServerOffline = false
            await refreshLibrary()
        } catch {
            handleRequestError(error)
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

    private func clearSessionState() {
        sessionToken = nil
        KeychainTokenStore.clearToken()
        currentUser = nil
        videos = []
        quota = nil
        authMessage = nil
    }

    private func applyAuthHeader(to request: inout URLRequest) {
        if let token = sessionToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if [502, 503, 530].contains(http.statusCode) {
            throw VaultClientError.serverOffline
        }
        guard (200...299).contains(http.statusCode) else {
            if let decoded = try? JSONDecoder().decode(VaultErrorResponse.self, from: data),
               let msg = decoded.error, !msg.isEmpty {
                throw VaultClientError.serverError(msg)
            }
            throw VaultClientError.serverError("Máy chủ trả về lỗi HTTP \(http.statusCode).")
        }
    }

    private func handleRequestError(_ error: Error) {
        if case VaultClientError.serverOffline = error {
            isServerOffline = true
            errorMessage = Self.pcOfflineMessage
            return
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,
                 .cannotConnectToHost,
                 .cannotFindHost,
                 .networkConnectionLost,
                 .dnsLookupFailed,
                 .notConnectedToInternet,
                 .cannotLoadFromNetwork:
                isServerOffline = true
                errorMessage = Self.pcOfflineMessage
                return
            default:
                break
            }
        }
        isServerOffline = false
        errorMessage = error.localizedDescription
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
