import AuthenticationServices
import CryptoKit
import Foundation
import Security
import SwiftUI
import UIKit
import WebKit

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
    var pictureURL: String? = nil
    var channelHandle: String? = nil
}

struct CloudGoogleAccount: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let email: String
    let name: String
    let picture: String
    let expiresAt: String
    let addedAt: String
}

struct PCDeviceStatusSnapshot: Codable, Equatable, Sendable {
    let hwTier: String
    let modelVersion: String
    let statusLabel: String
    let freeRamMb: Int?
    let totalRamMb: Int?
    let vramTotalMb: Int?
    let hasRouterModel: Bool
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case hwTier = "hw_tier"
        case modelVersion = "model_version"
        case statusLabel = "status_label"
        case freeRamMb = "free_ram_mb"
        case totalRamMb = "total_ram_mb"
        case vramTotalMb = "vram_total_mb"
        case hasRouterModel = "has_router_model"
        case updatedAt = "updated_at"
    }
}

struct RemotePendingCommand: Codable, Identifiable, Equatable, Sendable {
    var id: String { commandId }
    let commandId: String
    let action: String
    let userText: String?
    let riskTier: String
    let sourceDevice: String
    let requiresConfirm: Bool
    let status: String
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case commandId = "command_id"
        case action
        case userText = "user_text"
        case riskTier = "risk_tier"
        case sourceDevice = "source_device"
        case requiresConfirm = "requires_confirm"
        case status
        case updatedAt = "updated_at"
    }
}

struct RemoteCommandRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String { commandId }
    let commandId: String
    let action: String
    let resolvedAction: String?
    let userText: String?
    let riskTier: String
    let requiresConfirm: Bool
    let status: String
    let resultText: String?
    let confirmDetails: String?
    let sourceLabel: String?
    let downgradedReason: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case commandId = "command_id"
        case action
        case resolvedAction = "resolved_action"
        case userText = "user_text"
        case riskTier = "risk_tier"
        case requiresConfirm = "requires_confirm"
        case status
        case resultText = "result_text"
        case confirmDetails = "confirm_details"
        case sourceLabel = "source_label"
        case downgradedReason = "downgraded_reason"
        case updatedAt = "updated_at"
    }
}

struct RemoteIceServer: Codable, Equatable, Sendable {
    let urls: [String]
    let username: String?
    let credential: String?

    init(urls: [String], username: String? = nil, credential: String? = nil) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let single = try? container.decode(String.self, forKey: .urls) {
            let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
            self.urls = trimmed.isEmpty ? [] : [trimmed]
        } else if let list = try? container.decode([String].self, forKey: .urls) {
            self.urls = list
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } else {
            self.urls = []
        }
        if let u = try? container.decodeIfPresent(String.self, forKey: .username) {
            let trimmed = u.trimmingCharacters(in: .whitespacesAndNewlines)
            self.username = trimmed.isEmpty ? nil : trimmed
        } else {
            self.username = nil
        }
        if let c = try? container.decodeIfPresent(String.self, forKey: .credential) {
            let trimmed = c.trimmingCharacters(in: .whitespacesAndNewlines)
            self.credential = trimmed.isEmpty ? nil : trimmed
        } else {
            self.credential = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case urls
        case username
        case credential
    }
}

private struct RemoteIceConfigResponse: Codable {
    let ok: Bool?
    let iceServers: [RemoteIceServer]?
    let turnConfigured: Bool?
    let provider: String?
    let ttlSec: Int?

    enum CodingKeys: String, CodingKey {
        case ok
        case iceServers
        case turnConfigured = "turn_configured"
        case provider
        case ttlSec = "ttl_sec"
    }
}

struct RemoteIceServersBundle: Equatable, Sendable {
    let iceServers: [RemoteIceServer]
    let turnConfigured: Bool
    let provider: String

    static let defaultStunFallback = RemoteIceServersBundle(
        iceServers: [
            RemoteIceServer(urls: ["stun:stun.cloudflare.com:3478"]),
            RemoteIceServer(urls: ["stun:stun.l.google.com:19302"]),
        ],
        turnConfigured: false,
        provider: "stun_fallback"
    )

    func iceServersJSONString() -> String {
        let objects: [[String: Any]] = iceServers.compactMap { server in
            guard !server.urls.isEmpty else { return nil }
            var obj: [String: Any] = [
                "urls": server.urls.count == 1 ? server.urls[0] : server.urls
            ]
            if let username = server.username, !username.isEmpty {
                obj["username"] = username
            }
            if let credential = server.credential, !credential.isEmpty {
                obj["credential"] = credential
            }
            return obj
        }
        guard !objects.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: objects),
              let json = String(data: data, encoding: .utf8) else {
            return "[{\"urls\":\"stun:stun.cloudflare.com:3478\"},{\"urls\":\"stun:stun.l.google.com:19302\"}]"
        }
        return json
    }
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

enum VaultClientError: LocalizedError {
    case unconfigured(String)
    case authCanceledOrFailed(String)
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .unconfigured(let msg):
            return msg
        case .authCanceledOrFailed(let msg):
            return msg
        case .serverError(let message):
            return message
        }
    }
}

enum KeychainTokenStore {
    private static let service = "com.pineplay.ios.cloudauth"
    private static let legacyService = "com.pineshield.dns.pinevault"
    private static let geminiAccount = "personal_gemini_key"

    static func saveToken(_ token: String, for accountId: String) {
        guard !accountId.isEmpty, let data = token.data(using: .utf8) else { return }
        clearToken(for: accountId)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "session_\(accountId)",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func loadToken(for accountId: String) -> String? {
        guard !accountId.isEmpty else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "session_\(accountId)",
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

    static func clearToken(for accountId: String) {
        guard !accountId.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "session_\(accountId)"
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func clearLegacyVaultToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyService,
            kSecAttrAccount as String: "session_jwt"
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func savePersonalGeminiKey(_ rawKey: String) {
        let clean = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        clearPersonalGeminiKey()
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: geminiAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func loadPersonalGeminiKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: geminiAccount,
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

    static func clearPersonalGeminiKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: geminiAccount
        ]
        SecItemDelete(query as CFDictionary)
    }

}

private enum PKCEGenerator {
    static func createPair() -> (verifier: String, challenge: String, state: String) {
        let verifier = randomURLSafe(byteCount: 32)
        let challengeDigest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URLEncode(Data(challengeDigest))
        let state = randomURLSafe(byteCount: 16)
        return (verifier, challenge, state)
    }

    private static func randomURLSafe(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let result = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if result != errSecSuccess {
            for idx in 0..<byteCount {
                bytes[idx] = UInt8.random(in: 0...255)
            }
        }
        return base64URLEncode(Data(bytes))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

@MainActor
final class GoogleOAuthSessionCoordinator: NSObject, ASWebAuthenticationPresentationContextProviding {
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

    func authenticate(authURL: URL, callbackScheme: String, expectedState: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor [weak self] in
                    self?.activeSession = nil
                }
                if let error {
                    let nsErr = error as NSError
                    if nsErr.domain == ASWebAuthenticationSessionError.errorDomain,
                       nsErr.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(
                            throwing: VaultClientError.authCanceledOrFailed(
                                "Đăng nhập Google gặp lỗi: \(error.localizedDescription)"
                            )
                        )
                    }
                    return
                }
                guard let callbackURL,
                      let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
                    continuation.resume(
                        throwing: VaultClientError.authCanceledOrFailed("Không đọc được phản hồi từ Google.")
                    )
                    return
                }
                if let errParam = comps.queryItems?.first(where: { $0.name == "error" })?.value, !errParam.isEmpty {
                    continuation.resume(
                        throwing: VaultClientError.authCanceledOrFailed("Google từ chối đăng nhập: \(errParam)")
                    )
                    return
                }
                let returnedState = comps.queryItems?.first(where: { $0.name == "state" })?.value ?? ""
                guard returnedState == expectedState,
                      let code = comps.queryItems?.first(where: { $0.name == "code" })?.value,
                      !code.isEmpty else {
                    continuation.resume(
                        throwing: VaultClientError.authCanceledOrFailed("Phiên xác thực Google không hợp lệ.")
                    )
                    return
                }
                continuation.resume(returning: code)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(
                    throwing: VaultClientError.authCanceledOrFailed("Không thể mở cửa sổ đăng nhập Google.")
                )
            }
        }
    }
}

private struct BridgeCloudConfigResponse: Codable {
    let ok: Bool?
    let authMode: String?
    let cloudSync: Bool?
    let iosGoogleClientId: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case authMode = "auth_mode"
        case cloudSync = "cloud_sync"
        case iosGoogleClientId = "ios_google_client_id"
    }
}

private struct CloudAuthSessionResponse: Codable {
    struct UserPayload: Codable {
        let id: String
        let email: String
        let name: String?
        let picture: String?
    }

    let sessionToken: String
    let expiresAt: String
    let user: UserPayload

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case expiresAt = "expires_at"
        case user
    }
}

private struct CloudSyncPullResponse: Codable {
    struct SyncRow: Codable {
        let collection: String
        let itemId: String
        let payload: [String: AnyCodableValue]?
        let updatedAt: String
        let deleted: Bool

        enum CodingKeys: String, CodingKey {
            case collection
            case itemId = "item_id"
            case payload
            case updatedAt = "updated_at"
            case deleted
        }
    }

    let serverTime: String
    let items: [SyncRow]

    enum CodingKeys: String, CodingKey {
        case serverTime = "server_time"
        case items
    }
}

enum AnyCodableValue: Codable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .null: try container.encodeNil()
        }
    }

    var rawValue: Any {
        switch self {
        case .string(let s): return s
        case .int(let i): return i
        case .double(let d): return d
        case .bool(let b): return b
        case .null: return NSNull()
        }
    }
}

private struct GitHubLatestReleaseResponse: Codable {
    struct Asset: Codable {
        let name: String
        let updatedAt: String
        let size: Int64
        let browserDownloadUrl: String

        enum CodingKeys: String, CodingKey {
            case name
            case updatedAt = "updated_at"
            case size
            case browserDownloadUrl = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let publishedAt: String?
    let htmlUrl: String
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case publishedAt = "published_at"
        case htmlUrl = "html_url"
        case assets
    }
}

@MainActor
final class VaultService: ObservableObject {
    static let unconfiguredMessage = "Tính năng đồng bộ Google đang chờ bật mã ứng dụng iOS. Bạn vẫn xem video và nghe tắt màn hình bình thường."
    static let pcOfflineMessage = "Đang dùng chế độ đám mây trực tiếp — không cần bật máy tính."

    private enum Keys {
        static let accounts = "pineplay.cloud.accounts.v1"
        static let activeAccountId = "pineplay.cloud.activeAccountId.v1"
        static let customIosClientId = "pineplay.cloud.customIosClientId.v1"
        static let remoteIosClientId = "pineplay.cloud.remoteIosClientId.v1"
        static let lastSyncMap = "pineplay.cloud.lastSyncMap.v1"
        static let seenReleaseTimestamp = "pineplay.app.seenReleaseAssetTimestamp.v1"
    }

    @Published var accounts: [CloudGoogleAccount] = []
    @Published var activeAccountId: String?
    @Published var currentUser: VaultUser?
    @Published var quota: VaultQuota? = nil
    @Published var videos: [VaultVideoItem] = []

    @Published var remoteIosClientId: String {
        didSet {
            UserDefaults.standard.set(remoteIosClientId.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.remoteIosClientId)
        }
    }
    @Published var customIosClientIdOverride: String {
        didSet {
            UserDefaults.standard.set(customIosClientIdOverride.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.customIosClientId)
        }
    }
    @Published var hasPersonalGeminiKey: Bool = false

    @Published var isLoading = false
    @Published var isAuthenticating = false
    @Published var isSyncing = false
    @Published var isCheckingUpdate = false
    @Published var syncStatusMessage: String?
    @Published var errorMessage: String?
    @Published var updateStatusMessage: String?
    @Published var hasAvailableUpdate: Bool = false
    @Published var pcDeviceStatus: PCDeviceStatusSnapshot? = nil
    @Published var pendingRemoteCommands: [RemotePendingCommand] = []
    @Published var lastAssistantLogId: String? = nil

    var aiStatusDisplayLabel: String {
        guard let st = pcDeviceStatus else {
            return "Đang dùng gợi ý web"
        }
        switch st.hwTier {
        case "high_spec":
            return st.hasRouterModel ? "Trợ lý nhẹ trên máy" : "Suy luận sâu"
        case "balanced_swap":
            return st.hasRouterModel ? "Trợ lý nhẹ trên máy · tiết kiệm" : "Đang dùng gợi ý web"
        case "light":
            return st.hasRouterModel ? "Trợ lý nhẹ trên máy" : "Đang dùng gợi ý web"
        default:
            return "Đang dùng gợi ý web"
        }
    }

    private let session: URLSession
    private let oauthCoordinator = GoogleOAuthSessionCoordinator()
    private var lastSyncMap: [String: String] = [:]
    private var pendingOutbox: [[String: Any]] = []
    private var cachedRemoteIceBundle: (accountId: String, bundle: RemoteIceServersBundle, expiresAt: Date)? = nil

    init() {
        KeychainTokenStore.clearLegacyVaultToken()

        let savedOverride = UserDefaults.standard.string(forKey: Keys.customIosClientId) ?? ""
        let savedRemote = UserDefaults.standard.string(forKey: Keys.remoteIosClientId) ?? ""
        self.customIosClientIdOverride = savedOverride
        self.remoteIosClientId = savedRemote
        self.hasPersonalGeminiKey = KeychainTokenStore.loadPersonalGeminiKey()?.isEmpty == false
        self.lastSyncMap = UserDefaults.standard.dictionary(forKey: Keys.lastSyncMap) as? [String: String] ?? [:]

        var loadedAccounts: [CloudGoogleAccount] = []
        if let data = UserDefaults.standard.data(forKey: Keys.accounts),
           let decoded = try? JSONDecoder().decode([CloudGoogleAccount].self, from: data) {
            loadedAccounts = decoded
        }
        self.accounts = loadedAccounts
        let savedActiveId = UserDefaults.standard.string(forKey: Keys.activeAccountId)
        if let savedActiveId, loadedAccounts.contains(where: { $0.id == savedActiveId }) {
            self.activeAccountId = savedActiveId
        } else {
            self.activeAccountId = loadedAccounts.first?.id
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)

        refreshCurrentUserProjection()
    }

    var isSignedIn: Bool {
        currentUser != nil && activeSessionToken != nil
    }

    var activeSessionToken: String? {
        guard let activeAccountId else { return nil }
        return KeychainTokenStore.loadToken(for: activeAccountId)
    }

    var effectiveIosGoogleClientId: String {
        let custom = customIosClientIdOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        let remote = remoteIosClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remote.isEmpty { return remote }
        return AppConfig.DEFAULT_IOS_GOOGLE_CLIENT_ID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasGoogleSignInConfigured: Bool {
        Self.reversedGoogleScheme(from: effectiveIosGoogleClientId) != nil
    }

    var hasBridgeConfigured: Bool {
        AppConfig.bridgeConfigURL != nil
    }

    var currentAppVersionString: String {
        let short = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.3.0"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "23"
        return "\(short) (\(build))"
    }

    nonisolated static func reversedGoogleScheme(from clientId: String) -> String? {
        let clean = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        guard clean.hasSuffix(suffix), clean.count > suffix.count else {
            return nil
        }
        let prefix = String(clean.dropLast(suffix.count))
        guard !prefix.isEmpty, !prefix.contains(" ") else { return nil }
        return "com.googleusercontent.apps.\(prefix)"
    }

    nonisolated static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    func shortTag(for account: CloudGoogleAccount) -> String {
        if let idx = accounts.firstIndex(where: { $0.id == account.id }) {
            return "G\(idx + 1)"
        }
        return "G"
    }

    func savePersonalGeminiKey(_ rawKey: String) {
        KeychainTokenStore.savePersonalGeminiKey(rawKey)
        hasPersonalGeminiKey = KeychainTokenStore.loadPersonalGeminiKey()?.isEmpty == false
    }

    func refreshBridgeConfig(force: Bool = false) async {
        guard let configURL = AppConfig.bridgeConfigURL else { return }
        do {
            var req = URLRequest(
                url: configURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 6
            )
            req.httpMethod = "GET"
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(BridgeCloudConfigResponse.self, from: data) {
                if let iosId = decoded.iosGoogleClientId?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !iosId.isEmpty {
                    remoteIosClientId = iosId
                }
            }
        } catch {
            if force {
                errorMessage = "Không thể kết nối máy chủ cấu hình lúc này."
            }
        }
    }

    func addGoogleAccount(youtube: YouTubeService? = nil) async {
        isAuthenticating = true
        errorMessage = nil
        syncStatusMessage = nil
        defer { isAuthenticating = false }

        if !hasGoogleSignInConfigured {
            await refreshBridgeConfig(force: false)
        }

        let clientId = effectiveIosGoogleClientId
        guard let reversedScheme = Self.reversedGoogleScheme(from: clientId) else {
            errorMessage = Self.unconfiguredMessage
            return
        }

        let redirectUri = "\(reversedScheme):/oauth2redirect"
        let pkce = PKCEGenerator.createPair()

        var authComps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        authComps?.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectUri),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "prompt", value: "select_account"),
        ]
        guard let authURL = authComps?.url else {
            errorMessage = "Không tạo được liên kết đăng nhập Google."
            return
        }

        do {
            let authCode = try await oauthCoordinator.authenticate(
                authURL: authURL,
                callbackScheme: reversedScheme,
                expectedState: pkce.state
            )

            // Google iOS OAuth Client IDs use PKCE directly without client_secret
            var tokenReq = URLRequest(
                url: URL(string: "https://oauth2.googleapis.com/token")!,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 12
            )
            tokenReq.httpMethod = "POST"
            tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var bodyComps = URLComponents()
            bodyComps.queryItems = [
                URLQueryItem(name: "code", value: authCode),
                URLQueryItem(name: "client_id", value: clientId),
                URLQueryItem(name: "code_verifier", value: pkce.verifier),
                URLQueryItem(name: "redirect_uri", value: redirectUri),
                URLQueryItem(name: "grant_type", value: "authorization_code"),
            ]
            tokenReq.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

            let (tokenData, tokenResp) = try await session.data(for: tokenReq)
            if let http = tokenResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let errObj = (try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any]) ?? [:]
                let desc = (errObj["error_description"] as? String) ?? (errObj["error"] as? String) ?? "Google từ chối xác thực."
                throw VaultClientError.authCanceledOrFailed(desc)
            }
            guard let tokenJson = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
                  let idToken = tokenJson["id_token"] as? String,
                  !idToken.isEmpty else {
                throw VaultClientError.authCanceledOrFailed("Không nhận được mã xác thực từ Google.")
            }

            let newAcc = try await authenticateWithBridge(idToken: idToken)
            KeychainTokenStore.saveToken(newAcc.sessionToken, for: newAcc.account.id)
            upsertAccount(newAcc.account)
            activeAccountId = newAcc.account.id
            persistAccounts()
            refreshCurrentUserProjection()
            errorMessage = nil
            syncStatusMessage = "Đã đăng nhập \(newAcc.account.email)."
            await syncWithCloud(youtube: youtube)
        } catch {
            if Self.isAuthCancellationError(error) {
                errorMessage = nil
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    func clearTransientError() {
        if let err = errorMessage?.lowercased(),
           err.contains("đã hủy") || err.contains("canceled") || err.contains("cancelled") {
            errorMessage = nil
        }
    }

    private nonisolated static func isAuthCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsErr = error as NSError
        if nsErr.domain == ASWebAuthenticationSessionError.errorDomain,
           nsErr.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
            return true
        }
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return true
        }
        let msg = nsErr.localizedDescription.lowercased()
        return msg.contains("access_denied") || msg.contains("đã hủy") || msg.contains("canceled") || msg.contains("cancelled")
    }

    private func authenticateWithBridge(idToken: String) async throws -> (account: CloudGoogleAccount, sessionToken: String) {
        let bridgeURL = AppConfig.bridgeBaseURL.appendingPathComponent("auth/google")
        var bridgeReq = URLRequest(
            url: bridgeURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 12
        )
        bridgeReq.httpMethod = "POST"
        bridgeReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        bridgeReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "id_token": idToken,
            "device_name": UIDevice.current.name
        ])

        let (bridgeData, bridgeResp) = try await session.data(for: bridgeReq)
        if let http = bridgeResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let errObj = (try? JSONSerialization.jsonObject(with: bridgeData) as? [String: Any]) ?? [:]
            let errText = (errObj["error"] as? String) ?? "Không thể kết nối máy chủ đồng bộ (mã \(http.statusCode))."
            throw VaultClientError.serverError(errText)
        }

        let decoded = try JSONDecoder().decode(CloudAuthSessionResponse.self, from: bridgeData)
        let newAcc = CloudGoogleAccount(
            id: decoded.user.id,
            email: decoded.user.email,
            name: decoded.user.name ?? decoded.user.email,
            picture: decoded.user.picture ?? "",
            expiresAt: decoded.expiresAt,
            addedAt: ISO8601DateFormatter().string(from: Date())
        )
        return (newAcc, decoded.sessionToken)
    }

    func switchAccount(to accountId: String, youtube: YouTubeService? = nil) async {
        guard accounts.contains(where: { $0.id == accountId }) else { return }
        cachedRemoteIceBundle = nil
        activeAccountId = accountId
        persistAccounts()
        refreshCurrentUserProjection()
        errorMessage = nil
        syncStatusMessage = "Đang đồng bộ tài khoản..."
        await syncWithCloud(youtube: youtube)
    }

    func queueSyncItem(collection: String, itemId: String, payload: [String: Any], deleted: Bool) {
        guard isSignedIn else { return }
        let nowIso = ISO8601DateFormatter().string(from: Date())
        pendingOutbox.removeAll {
            ($0["collection"] as? String) == collection && ($0["item_id"] as? String) == itemId
        }
        pendingOutbox.append([
            "collection": collection,
            "item_id": itemId,
            "payload": deleted ? [:] : payload,
            "updated_at": nowIso,
            "deleted": deleted,
        ])
        Task { [weak self] in
            await self?.flushOutboxOnly()
        }
    }

    private func flushOutboxOnly() async {
        guard let token = activeSessionToken, !pendingOutbox.isEmpty else { return }
        let batch = pendingOutbox
        do {
            var req = URLRequest(
                url: AppConfig.bridgeBaseURL.appendingPathComponent("sync"),
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 10
            )
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["items": batch])
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                pendingOutbox.removeAll()
            }
        } catch {
            // Keep pending items silently for next sync
        }
    }

    func syncWithCloud(youtube: YouTubeService? = nil) async {
        guard let accountId = activeAccountId, let token = activeSessionToken else {
            return
        }
        isSyncing = true
        errorMessage = nil
        defer { isSyncing = false }

        do {
            // Push pending local items first (or initial snapshot on first sync)
            if pendingOutbox.isEmpty, lastSyncMap[accountId] == nil, let youtube {
                let nowIso = ISO8601DateFormatter().string(from: Date())
                for item in youtube.snapshotLocalSyncItems() {
                    pendingOutbox.append([
                        "collection": item.collection,
                        "item_id": item.itemId,
                        "payload": item.payload,
                        "updated_at": nowIso,
                        "deleted": false,
                    ])
                }
            }

            if !pendingOutbox.isEmpty {
                let chunk = Array(pendingOutbox.prefix(100))
                var pushReq = URLRequest(
                    url: AppConfig.bridgeBaseURL.appendingPathComponent("sync"),
                    cachePolicy: .reloadIgnoringLocalCacheData,
                    timeoutInterval: 12
                )
                pushReq.httpMethod = "POST"
                pushReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                pushReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                pushReq.httpBody = try JSONSerialization.data(withJSONObject: ["items": chunk])

                let (_, pushResp) = try await session.data(for: pushReq)
                if let http = pushResp as? HTTPURLResponse {
                    if http.statusCode == 401 {
                        removeLocalAccount(accountId: accountId)
                        syncStatusMessage = "Phiên đăng nhập đã hết hạn, vui lòng đăng nhập lại."
                        return
                    }
                    if (200...299).contains(http.statusCode) {
                        pendingOutbox.removeFirst(min(chunk.count, pendingOutbox.count))
                    }
                }
            }

            var syncComps = URLComponents(
                url: AppConfig.bridgeBaseURL.appendingPathComponent("sync"),
                resolvingAgainstBaseURL: false
            )
            if let since = lastSyncMap[accountId], !since.isEmpty {
                syncComps?.queryItems = [URLQueryItem(name: "since", value: since)]
            }
            guard let pullURL = syncComps?.url else { return }

            var pullReq = URLRequest(
                url: pullURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 12
            )
            pullReq.httpMethod = "GET"
            pullReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let (pullData, pullResp) = try await session.data(for: pullReq)
            if let http = pullResp as? HTTPURLResponse {
                if http.statusCode == 401 {
                    removeLocalAccount(accountId: accountId)
                    syncStatusMessage = "Phiên đăng nhập đã hết hạn, vui lòng đăng nhập lại."
                    return
                }
                if !(200...299).contains(http.statusCode) {
                    throw VaultClientError.serverError("Không thể đồng bộ dữ liệu lúc này.")
                }
            }

            let decoded = try JSONDecoder().decode(CloudSyncPullResponse.self, from: pullData)
            if let youtube {
                for row in decoded.items {
                    var rawDict: [String: Any] = [:]
                    if let payload = row.payload {
                        for (k, v) in payload {
                            rawDict[k] = v.rawValue
                        }
                    }
                    youtube.applyRemoteSyncRecord(
                        collection: row.collection,
                        itemId: row.itemId,
                        payload: rawDict,
                        deleted: row.deleted
                    )
                }
            }

            lastSyncMap[accountId] = decoded.serverTime
            UserDefaults.standard.set(lastSyncMap, forKey: Keys.lastSyncMap)
            errorMessage = nil
            syncStatusMessage = "Đã đồng bộ dữ liệu PinePlay gần nhất."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func logoutActiveAccount() async {
        guard let accountId = activeAccountId else { return }
        cachedRemoteIceBundle = nil
        if let token = activeSessionToken {
            var req = URLRequest(
                url: AppConfig.bridgeBaseURL.appendingPathComponent("auth/logout"),
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 6
            )
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            _ = try? await session.data(for: req)
        }
        removeLocalAccount(accountId: accountId)
        errorMessage = nil
        syncStatusMessage = "Đã đăng xuất."
    }

    func deleteActiveAccount() async {
        guard let accountId = activeAccountId, let token = activeSessionToken else {
            errorMessage = "Không có tài khoản đang đăng nhập."
            return
        }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            var req = URLRequest(
                url: AppConfig.bridgeBaseURL.appendingPathComponent("account"),
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 10
            )
            req.httpMethod = "DELETE"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode != 401 && !(200...299).contains(http.statusCode) {
                throw VaultClientError.serverError("Không thể xóa tài khoản lúc này.")
            }
            removeLocalAccount(accountId: accountId)
            errorMessage = nil
            syncStatusMessage = "Đã xóa hoàn toàn tài khoản và dữ liệu đồng bộ."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func askAssistant(prompt: String, contextText: String = "", mode: String = "fast") async -> String {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else { return "" }

        let combinedPrompt = contextText.isEmpty
            ? cleanPrompt
            : "\(cleanPrompt)\n\nNgữ cảnh hiện tại:\n\(contextText)"

        if let token = activeSessionToken {
            do {
                var req = URLRequest(
                    url: AppConfig.bridgeBaseURL.appendingPathComponent("ai/gemini"),
                    cachePolicy: .reloadIgnoringLocalCacheData,
                    timeoutInterval: 25
                )
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "prompt": combinedPrompt,
                    "mode": mode == "deep" ? "deep" : "fast",
                    "systemInstruction": "Bạn là Trợ lý PinePlay thân thiện. Hãy trả lời bằng tiếng Việt ngắn gọn, rõ ràng."
                ])

                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    let raw = String(data: data, encoding: .utf8) ?? ""
                    let parsed = Self.parseGeminiSSEResponse(raw)
                    if !parsed.isEmpty {
                        return parsed
                    }
                }
            } catch {
                // Fall through cleanly to personal key if set
            }
        }

        if let personalKey = KeychainTokenStore.loadPersonalGeminiKey(), !personalKey.isEmpty {
            let candidates = mode == "deep"
                ? ["gemini-pro-latest", "gemini-flash-latest", "gemini-2.5-flash-lite"]
                : ["gemini-flash-latest", "gemini-2.5-flash-lite", "gemini-2.0-flash"]
            do {
                for model in candidates {
                    guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
                        continue
                    }
                    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue(personalKey, forHTTPHeaderField: "x-goog-api-key")
                    req.httpBody = try JSONSerialization.data(withJSONObject: [
                        "contents": [["role": "user", "parts": [["text": combinedPrompt]]]],
                        "systemInstruction": ["parts": [["text": "Trả lời bằng tiếng Việt ngắn gọn, rõ ràng."]]]
                    ])
                    let (data, resp) = try await session.data(for: req)
                    let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if (200...299).contains(statusCode),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let cands = obj["candidates"] as? [[String: Any]],
                       let first = cands.first,
                       let content = first["content"] as? [String: Any],
                       let parts = content["parts"] as? [[String: Any]] {
                        let joined = parts.compactMap { $0["text"] as? String }.joined()
                        if !joined.isEmpty { return joined }
                    }
                    if statusCode != 404 {
                        break
                    }
                }
            } catch {
                return "Trợ lý đang bận hoặc kết nối yếu. Hãy thử lại sau."
            }
        }

        return "Hãy đăng nhập tài khoản Google hoặc nhập khóa riêng trong Cài đặt → Tùy chọn nâng cao để dùng Trợ lý."
    }

    func fetchPCStatus() async {
        guard let token = activeSessionToken else { return }
        var req = URLRequest(
            url: AppConfig.bridgeBaseURL.appendingPathComponent("device/status"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawStatus = obj["status"] as? [String: Any],
                  let statusData = try? JSONSerialization.data(withJSONObject: rawStatus),
                  let snap = try? JSONDecoder().decode(PCDeviceStatusSnapshot.self, from: statusData) else {
                return
            }
            pcDeviceStatus = snap
        } catch {
            // Keep UI clean when PC status is unreachable
        }
    }

    func fetchPendingRemoteCommands() async {
        guard let token = activeSessionToken,
              var comps = URLComponents(
                  url: AppConfig.bridgeBaseURL.appendingPathComponent("remote/commands"),
                  resolvingAgainstBaseURL: false
              ) else { return }
        comps.queryItems = [URLQueryItem(name: "status", value: "pending_confirm")]
        guard let reqURL = comps.url else { return }
        var req = URLRequest(url: reqURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawCmds = obj["commands"] as? [[String: Any]],
                  let cmdData = try? JSONSerialization.data(withJSONObject: rawCmds),
                  let decoded = try? JSONDecoder().decode([RemotePendingCommand].self, from: cmdData) else {
                return
            }
            pendingRemoteCommands = decoded
        } catch {
            // Ignore transient fetch errors
        }
    }

    func respondRemoteCommand(commandId: String, approved: Bool) async {
        guard let token = activeSessionToken, !commandId.isEmpty else { return }
        var req = URLRequest(
            url: AppConfig.bridgeBaseURL.appendingPathComponent("remote/confirm"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "command_id": commandId,
            "approved": approved,
            "source_device": "mobile",
            "schema_version": 2
        ])
        do {
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                pendingRemoteCommands.removeAll { $0.commandId == commandId }
                syncStatusMessage = approved ? "Đã xác nhận thao tác gửi máy tính." : "Đã hủy thao tác chờ xác nhận."
            }
        } catch {
            errorMessage = "Không gửi được phản hồi xác nhận lúc này."
        }
    }

    func submitMobileRouterFeedback(logId: String, feedback: String, note: String? = nil) async -> Bool {
        guard let token = activeSessionToken, !logId.isEmpty else { return false }
        var req = URLRequest(
            url: AppConfig.bridgeBaseURL.appendingPathComponent("router/feedback"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "log_id": logId,
            "feedback": feedback,
            "source_device": "mobile",
            "schema_version": 2
        ]
        if let note, !note.isEmpty {
            body["note"] = note
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, resp) = try await session.data(for: req)
            return (resp as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
        } catch {
            return false
        }
    }

    // MARK: - Remote PC Screen & Command Queue (/api/remote/*)

    private func remoteEndpoint(_ parts: String...) -> URL {
        parts.reduce(AppConfig.bridgeBaseURL) { partial, seg in
            partial.appendingPathComponent(seg)
        }
    }

    func sendRemoteCommandText(_ text: String, chatBrainMode: String = "auto") async -> RemoteCommandRecord? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = activeSessionToken, !trimmed.isEmpty else { return nil }
        var req = URLRequest(
            url: remoteEndpoint("api", "remote", "command"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 12
        )
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "text": trimmed,
            "source_device": "mobile",
            "chat_brain_mode": chatBrainMode
        ])
        do {
            let (data, resp) = try await session.data(for: req)
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if statusCode == 403 {
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let errMsg = (obj?["error"] as? String) ?? "Lệnh chạm vùng nguy hiểm đã bị chặn cứng."
                return RemoteCommandRecord(
                    commandId: (obj?["command_id"] as? String) ?? UUID().uuidString,
                    action: "unsupported",
                    resolvedAction: "unsupported",
                    userText: trimmed,
                    riskTier: "red",
                    requiresConfirm: false,
                    status: "blocked",
                    resultText: errMsg,
                    confirmDetails: nil,
                    sourceLabel: "Bảo vệ",
                    downgradedReason: nil,
                    updatedAt: nil
                )
            }
            guard (200...299).contains(statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawCmd = obj["command"] as? [String: Any],
                  let cmdData = try? JSONSerialization.data(withJSONObject: rawCmd) else {
                return nil
            }
            return try? JSONDecoder().decode(RemoteCommandRecord.self, from: cmdData)
        } catch {
            return nil
        }
    }

    func fetchRemoteCommandStatus(commandId: String) async -> RemoteCommandRecord? {
        guard let token = activeSessionToken, !commandId.isEmpty else { return nil }
        var req = URLRequest(
            url: remoteEndpoint("api", "remote", "command", commandId),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawCmd = obj["command"] as? [String: Any],
                  let cmdData = try? JSONSerialization.data(withJSONObject: rawCmd) else {
                return nil
            }
            return try? JSONDecoder().decode(RemoteCommandRecord.self, from: cmdData)
        } catch {
            return nil
        }
    }

    func fetchAllRemoteCommands() async -> [RemoteCommandRecord] {
        guard let token = activeSessionToken,
              var comps = URLComponents(
                  url: remoteEndpoint("api", "remote", "pending"),
                  resolvingAgainstBaseURL: false
              ) else { return [] }
        comps.queryItems = [URLQueryItem(name: "all", value: "1")]
        guard let reqURL = comps.url else { return [] }
        var req = URLRequest(url: reqURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawCmds = obj["commands"] as? [[String: Any]],
                  let cmdData = try? JSONSerialization.data(withJSONObject: rawCmds),
                  let decoded = try? JSONDecoder().decode([RemoteCommandRecord].self, from: cmdData) else {
                return []
            }
            return decoded
        } catch {
            return []
        }
    }

    func ackRemoteCommand(commandId: String, approved: Bool) async -> RemoteCommandRecord? {
        guard let token = activeSessionToken, !commandId.isEmpty else { return nil }
        var req = URLRequest(
            url: remoteEndpoint("api", "remote", "ack"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "command_id": commandId,
            "approved": approved,
            "source_device": "mobile"
        ])
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawCmd = obj["command"] as? [String: Any],
                  let cmdData = try? JSONSerialization.data(withJSONObject: rawCmd) else {
                return nil
            }
            let decoded = try? JSONDecoder().decode(RemoteCommandRecord.self, from: cmdData)
            if !approved {
                pendingRemoteCommands.removeAll { $0.commandId == commandId }
            }
            return decoded
        } catch {
            return nil
        }
    }

    func fetchRemoteIceServers(forceRefresh: Bool = false) async -> RemoteIceServersBundle {
        guard let accountId = activeAccountId, let token = activeSessionToken else {
            return .defaultStunFallback
        }
        if !forceRefresh,
           let cached = cachedRemoteIceBundle,
           cached.accountId == accountId,
           cached.expiresAt > Date() {
            return cached.bundle
        }

        var req = URLRequest(
            url: remoteEndpoint("api", "remote", "ice-servers"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(RemoteIceConfigResponse.self, from: data) else {
                return .defaultStunFallback
            }
            let validServers = (decoded.iceServers ?? []).filter { !$0.urls.isEmpty }
            guard !validServers.isEmpty else {
                return .defaultStunFallback
            }
            let turnConfigured = decoded.turnConfigured ?? false
            let provider = decoded.provider ?? (turnConfigured ? "turn" : "stun_only")
            let bundle = RemoteIceServersBundle(
                iceServers: validServers,
                turnConfigured: turnConfigured,
                provider: provider
            )
            let rawTtl = Double(decoded.ttlSec ?? 300)
            let cacheTtl: TimeInterval
            if rawTtl > 120 {
                cacheTtl = min(3000, max(10, rawTtl - 60))
            } else {
                cacheTtl = max(1, rawTtl * 0.8)
            }
            cachedRemoteIceBundle = (accountId: accountId, bundle: bundle, expiresAt: Date().addingTimeInterval(cacheTtl))
            return bundle
        } catch {
            return .defaultStunFallback
        }
    }

    func postRemoteWebRTCSignal(sessionId: String, kind: String, payload: [String: Any]) async -> Bool {
        guard let token = activeSessionToken, !sessionId.isEmpty, !kind.isEmpty else { return false }
        var req = URLRequest(
            url: remoteEndpoint("api", "remote", "signal"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "session_id": sessionId,
            "sender": "mobile",
            "target": "pc",
            "kind": kind,
            "payload": payload
        ])
        do {
            let (_, resp) = try await session.data(for: req)
            return (resp as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
        } catch {
            return false
        }
    }

    func pollRemoteWebRTCSignals(sessionId: String) async -> [[String: Any]] {
        guard let token = activeSessionToken,
              var comps = URLComponents(
                  url: remoteEndpoint("api", "remote", "signal"),
                  resolvingAgainstBaseURL: false
              ) else { return [] }
        var items = [
            URLQueryItem(name: "target", value: "mobile"),
            URLQueryItem(name: "consume", value: "1")
        ]
        if !sessionId.isEmpty {
            items.append(URLQueryItem(name: "session_id", value: sessionId))
        }
        comps.queryItems = items
        guard let reqURL = comps.url else { return [] }
        var req = URLRequest(url: reqURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let signals = obj["signals"] as? [[String: Any]] else {
                return []
            }
            return signals
        } catch {
            return []
        }
    }

    func checkForAppUpdate() async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }

        do {
            var req = URLRequest(
                url: AppConfig.githubReleasesAPIURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 10
            )
            req.httpMethod = "GET"
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                updateStatusMessage = "Không thể kiểm tra cập nhật lúc này."
                hasAvailableUpdate = false
                return
            }

            let release = try JSONDecoder().decode(GitHubLatestReleaseResponse.self, from: data)
            let targetAssetName = (Bundle.main.bundleIdentifier == "com.pineshield.dns")
                ? "PineShield-unsigned.ipa"
                : "PinePlay-Lite-unsigned.ipa"

            let matchingAsset = release.assets.first(where: { $0.name == targetAssetName })
                ?? release.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") })

            guard let asset = matchingAsset else {
                updateStatusMessage = "Bạn đang dùng bản mới nhất (\(currentAppVersionString))."
                hasAvailableUpdate = false
                return
            }

            let installedVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.3.0"
            let remoteSemver = Self.extractSemver(from: "\(release.name ?? "")\n\(release.body ?? "")")

            if let remoteSemver, Self.compareSemver(remoteSemver, installedVer) > 0 {
                updateStatusMessage = "Đã có bản iOS \(remoteSemver) mới. Chạm để mở trang tải IPA."
                hasAvailableUpdate = true
                return
            }

            if let prevTimestamp = UserDefaults.standard.string(forKey: Keys.seenReleaseTimestamp),
               !prevTimestamp.isEmpty,
               asset.updatedAt > prevTimestamp {
                updateStatusMessage = "Đã có bản cập nhật mới trên Releases. Chạm để tải lại IPA."
                hasAvailableUpdate = true
                return
            }

            UserDefaults.standard.set(asset.updatedAt, forKey: Keys.seenReleaseTimestamp)
            updateStatusMessage = "Bạn đang dùng bản mới nhất (\(currentAppVersionString))."
            hasAvailableUpdate = false
        } catch {
            updateStatusMessage = "Không kiểm tra được cập nhật lúc này."
            hasAvailableUpdate = false
        }
    }

    func calculateTotalStorageBytes() -> Int64 {
        let urlCacheBytes = Int64(URLCache.shared.currentDiskUsage)
        let offlineBytes = OfflineVideoStore.shared.totalOfflineBytes
        return urlCacheBytes + offlineBytes
    }

    func clearCache(youtube: YouTubeService? = nil) async {
        URLCache.shared.removeAllCachedResponses()
        AvatarImageCache.shared.clear()
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeFetchCache,
        ]
        await WKWebsiteDataStore.default().removeData(ofTypes: cacheTypes, modifiedSince: .distantPast)
        youtube?.clearSearchCache()
    }

    // MARK: - Internal Helpers

    private func upsertAccount(_ account: CloudGoogleAccount) {
        if let idx = accounts.firstIndex(where: { $0.id == account.id || $0.email.lowercased() == account.email.lowercased() }) {
            accounts[idx] = account
        } else {
            accounts.append(account)
        }
    }

    private func removeLocalAccount(accountId: String) {
        KeychainTokenStore.clearToken(for: accountId)
        if cachedRemoteIceBundle?.accountId == accountId {
            cachedRemoteIceBundle = nil
        }
        accounts.removeAll { $0.id == accountId }
        lastSyncMap.removeValue(forKey: accountId)
        UserDefaults.standard.set(lastSyncMap, forKey: Keys.lastSyncMap)
        if activeAccountId == accountId {
            activeAccountId = accounts.first?.id
        }
        persistAccounts()
        refreshCurrentUserProjection()
    }

    private func persistAccounts() {
        if let encoded = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(encoded, forKey: Keys.accounts)
        }
        if let activeAccountId {
            UserDefaults.standard.set(activeAccountId, forKey: Keys.activeAccountId)
        } else {
            UserDefaults.standard.removeObject(forKey: Keys.activeAccountId)
        }
    }

    private func refreshCurrentUserProjection() {
        guard let activeAccountId,
              let acc = accounts.first(where: { $0.id == activeAccountId }),
              KeychainTokenStore.loadToken(for: activeAccountId) != nil else {
            currentUser = nil
            return
        }
        let preferredName = acc.name.isEmpty ? acc.email : acc.name
        let preferredPicture = acc.picture.isEmpty ? nil : acc.picture
        currentUser = VaultUser(
            id: acc.id,
            email: acc.email,
            displayName: preferredName,
            plan: "cloud-google",
            quotaBytes: 0,
            pictureURL: preferredPicture,
            channelHandle: nil
        )
    }

    private nonisolated static func parseGeminiSSEResponse(_ raw: String) -> String {
        var collected = ""
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let jsonPart = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard let data = jsonPart.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cands = obj["candidates"] as? [[String: Any]],
                  let first = cands.first,
                  let content = first["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                continue
            }
            for p in parts {
                if let t = p["text"] as? String {
                    collected += t
                }
            }
        }
        return collected.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func extractSemver(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "(?:iOS\\s*v?|PinePlay\\s*iOS\\s*v?)(\\d+\\.\\d+\\.\\d+)", options: .caseInsensitive) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let verRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[verRange])
    }

    private nonisolated static func compareSemver(_ a: String, _ b: String) -> Int {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        for idx in 0..<max(pa.count, pb.count) {
            let va = idx < pa.count ? pa[idx] : 0
            let vb = idx < pb.count ? pb[idx] : 0
            if va != vb { return va > vb ? 1 : -1 }
        }
        return 0
    }
}
