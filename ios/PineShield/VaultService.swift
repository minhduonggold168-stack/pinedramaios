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

struct YouTubeChannelProfile: Codable, Equatable, Sendable {
    let channelId: String
    let title: String
    let customUrl: String?
    let avatarURL: String?
}

struct YouTubeOAuthTokens: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var scope: String
}

struct CloudGoogleAccount: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let email: String
    let name: String
    let picture: String
    let expiresAt: String
    let addedAt: String
    var youtubeChannel: YouTubeChannelProfile? = nil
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

    static func saveYouTubeTokens(_ tokens: YouTubeOAuthTokens, for accountId: String) {
        guard !accountId.isEmpty, let data = try? JSONEncoder().encode(tokens) else { return }
        clearYouTubeTokens(for: accountId)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "yt_oauth_\(accountId)",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func loadYouTubeTokens(for accountId: String) -> YouTubeOAuthTokens? {
        guard !accountId.isEmpty else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "yt_oauth_\(accountId)",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(YouTubeOAuthTokens.self, from: data)
    }

    static func clearYouTubeTokens(for accountId: String) {
        guard !accountId.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "yt_oauth_\(accountId)"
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
    @Published var isConnectingYouTube = false
    @Published var isYouTubeConnected = false
    @Published var youtubeChannel: YouTubeChannelProfile? = nil
    @Published var youtubeSyncSummary: String? = nil
    @Published var isSyncing = false
    @Published var isCheckingUpdate = false
    @Published var syncStatusMessage: String?
    @Published var errorMessage: String?
    @Published var updateStatusMessage: String?
    @Published var hasAvailableUpdate: Bool = false

    private let session: URLSession
    private let oauthCoordinator = GoogleOAuthSessionCoordinator()
    private var lastSyncMap: [String: String] = [:]
    private var pendingOutbox: [[String: Any]] = []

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
        let short = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.0"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "21"
        return "\(short) (\(build))"
    }

    func normalizedOriginURL() -> URL? {
        nil
    }

    func streamURL(for video: VaultVideoItem) -> URL? {
        nil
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
            let nsErr = error as NSError
            if nsErr.domain == ASWebAuthenticationSessionError.errorDomain,
               nsErr.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                errorMessage = nil
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    func connectYouTubeChannel(youtube: YouTubeService? = nil) async {
        guard !isConnectingYouTube else { return }
        isConnectingYouTube = true
        errorMessage = nil
        defer { isConnectingYouTube = false }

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
            URLQueryItem(name: "scope", value: "openid email profile https://www.googleapis.com/auth/youtube.readonly"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "include_granted_scopes", value: "true"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
        ]
        guard let authURL = authComps?.url else {
            errorMessage = "Không tạo được liên kết kết nối kênh YouTube."
            return
        }

        do {
            let authCode = try await oauthCoordinator.authenticate(
                authURL: authURL,
                callbackScheme: reversedScheme,
                expectedState: pkce.state
            )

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
                let desc = (errObj["error_description"] as? String) ?? (errObj["error"] as? String) ?? "Google từ chối cấp quyền YouTube."
                throw VaultClientError.authCanceledOrFailed(desc)
            }

            guard let tokenJson = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
                  let accessToken = tokenJson["access_token"] as? String,
                  !accessToken.isEmpty else {
                throw VaultClientError.authCanceledOrFailed("Không nhận được quyền đọc kênh YouTube.")
            }

            let expiresIn = (tokenJson["expires_in"] as? NSNumber)?.doubleValue ?? 3500
            let scope = (tokenJson["scope"] as? String) ?? "https://www.googleapis.com/auth/youtube.readonly"
            let rawRefresh = (tokenJson["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

            var targetAccountId = activeAccountId
            if let idToken = tokenJson["id_token"] as? String, !idToken.isEmpty {
                let bridgeResult = try await authenticateWithBridge(idToken: idToken)
                KeychainTokenStore.saveToken(bridgeResult.sessionToken, for: bridgeResult.account.id)
                upsertAccount(bridgeResult.account)
                targetAccountId = bridgeResult.account.id
                activeAccountId = bridgeResult.account.id
                persistAccounts()
                refreshCurrentUserProjection()
            }

            guard let resolvedAccountId = targetAccountId else {
                throw VaultClientError.authCanceledOrFailed("Hãy đăng nhập tài khoản Google trước khi kết nối YouTube.")
            }

            let existingTokens = KeychainTokenStore.loadYouTubeTokens(for: resolvedAccountId)
            let updatedTokens = YouTubeOAuthTokens(
                accessToken: accessToken,
                refreshToken: (rawRefresh?.isEmpty == false) ? rawRefresh : existingTokens?.refreshToken,
                expiresAt: Date().addingTimeInterval(max(60, expiresIn - 60)),
                scope: scope
            )
            KeychainTokenStore.saveYouTubeTokens(updatedTokens, for: resolvedAccountId)
            isYouTubeConnected = true
            errorMessage = nil

            await syncYouTubeAccount(youtube: youtube)
            await syncWithCloud(youtube: youtube)
        } catch {
            let nsErr = error as NSError
            if nsErr.domain == ASWebAuthenticationSessionError.errorDomain,
               nsErr.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                errorMessage = nil
                return
            }
            errorMessage = error.localizedDescription
        }
    }

    func disconnectYouTubeChannel() {
        guard let accountId = activeAccountId else { return }
        KeychainTokenStore.clearYouTubeTokens(for: accountId)
        if let idx = accounts.firstIndex(where: { $0.id == accountId }) {
            accounts[idx].youtubeChannel = nil
            persistAccounts()
        }
        isYouTubeConnected = false
        youtubeChannel = nil
        youtubeSyncSummary = nil
        refreshCurrentUserProjection()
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
        let existingChannel = accounts.first(where: { $0.id == decoded.user.id })?.youtubeChannel
        let newAcc = CloudGoogleAccount(
            id: decoded.user.id,
            email: decoded.user.email,
            name: decoded.user.name ?? decoded.user.email,
            picture: decoded.user.picture ?? "",
            expiresAt: decoded.expiresAt,
            addedAt: ISO8601DateFormatter().string(from: Date()),
            youtubeChannel: existingChannel
        )
        return (newAcc, decoded.sessionToken)
    }

    func validYouTubeAccessToken(for accountId: String) async -> String? {
        guard var tokens = KeychainTokenStore.loadYouTubeTokens(for: accountId) else {
            return nil
        }
        if tokens.expiresAt > Date().addingTimeInterval(90) {
            return tokens.accessToken
        }
        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            return nil
        }
        let clientId = effectiveIosGoogleClientId
        guard !clientId.isEmpty else { return nil }

        var req = URLRequest(
            url: URL(string: "https://oauth2.googleapis.com/token")!,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 10
        )
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var bodyComps = URLComponents()
        bodyComps.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
        ]
        req.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse {
                if !(200...299).contains(http.statusCode) {
                    if let errObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       (errObj["error"] as? String) == "invalid_grant" {
                        KeychainTokenStore.clearYouTubeTokens(for: accountId)
                        if accountId == activeAccountId {
                            isYouTubeConnected = false
                        }
                    }
                    return nil
                }
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let freshToken = json["access_token"] as? String,
               !freshToken.isEmpty {
                let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3500
                tokens.accessToken = freshToken
                tokens.expiresAt = Date().addingTimeInterval(max(60, expiresIn - 60))
                if let rotatedRefresh = json["refresh_token"] as? String, !rotatedRefresh.isEmpty {
                    tokens.refreshToken = rotatedRefresh
                }
                KeychainTokenStore.saveYouTubeTokens(tokens, for: accountId)
                return freshToken
            }
        } catch {
            return nil
        }
        return nil
    }

    func syncYouTubeAccount(youtube: YouTubeService?) async {
        guard let accountId = activeAccountId,
              let accessToken = await validYouTubeAccessToken(for: accountId) else {
            return
        }

        errorMessage = nil
        var syncedHandle: String? = youtubeChannel?.customUrl
        var syncedChannelName: String = youtubeChannel?.title ?? ""

        if let ch = await fetchMineYouTubeChannel(accessToken: accessToken) {
            if let idx = accounts.firstIndex(where: { $0.id == accountId }) {
                accounts[idx].youtubeChannel = ch
                persistAccounts()
            }
            youtubeChannel = ch
            isYouTubeConnected = true
            refreshCurrentUserProjection()
            syncedHandle = ch.customUrl
            syncedChannelName = ch.title
        }

        let subs = await fetchYouTubeSubscriptions(accessToken: accessToken)
        let liked = await fetchYouTubeLikedVideos(accessToken: accessToken)
        let playlists = await fetchYouTubePlaylists(accessToken: accessToken)

        if let youtube {
            if !subs.isEmpty {
                youtube.mergeYouTubeSubscriptions(subs)
            }
            if !liked.isEmpty {
                youtube.mergeYouTubeLikedVideos(liked)
            }
            if !playlists.isEmpty {
                youtube.mergeYouTubePlaylists(playlists)
            }
            if !subs.isEmpty {
                await youtube.loadHomeFeed(forceRefresh: true)
            }
        }

        let label = (syncedHandle?.isEmpty == false) ? syncedHandle! : syncedChannelName
        if !label.isEmpty {
            youtubeSyncSummary = "Kênh \(label) · \(subs.count) kênh đăng ký · \(liked.count) thích · \(playlists.count) playlist"
        } else {
            youtubeSyncSummary = "Đã đồng bộ \(subs.count) kênh đăng ký · \(liked.count) video đã thích · \(playlists.count) playlist"
        }
        errorMessage = nil
    }

    func loadRemotePlaylistItems(playlistID: String, youtube: YouTubeService) async {
        guard let accountId = activeAccountId,
              let accessToken = await validYouTubeAccessToken(for: accountId) else {
            return
        }
        let rawPlaylistId = playlistID.hasPrefix("yt:") ? String(playlistID.dropFirst(3)) : playlistID
        guard !rawPlaylistId.isEmpty else { return }

        var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/playlistItems")
        comps?.queryItems = [
            URLQueryItem(name: "part", value: "snippet,contentDetails"),
            URLQueryItem(name: "playlistId", value: rawPlaylistId),
            URLQueryItem(name: "maxResults", value: "50"),
        ]
        guard let url = comps?.url else { return }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["items"] as? [[String: Any]] else {
                return
            }

            let parsed: [YouTubeVideoItem] = rows.compactMap { row in
                guard let snippet = row["snippet"] as? [String: Any] else { return nil }
                let contentDetails = row["contentDetails"] as? [String: Any]
                let resourceId = snippet["resourceId"] as? [String: Any]
                let videoId = (contentDetails?["videoId"] as? String) ?? (resourceId?["videoId"] as? String) ?? ""
                guard YouTubeService.isValidVideoID(videoId) else { return nil }
                let title = (snippet["title"] as? String) ?? ""
                guard !title.isEmpty, title != "Private video", title != "Deleted video" else { return nil }
                let channelTitle = (snippet["videoOwnerChannelTitle"] as? String)
                    ?? (snippet["channelTitle"] as? String)
                    ?? "YouTube"
                let channelId = snippet["videoOwnerChannelId"] as? String
                let publishedAt = (snippet["publishedAt"] as? String) ?? ""
                let thumb = Self.extractBestThumbnail(from: snippet["thumbnails"])
                    ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
                return YouTubeVideoItem(
                    id: videoId,
                    title: YouTubeService.decodeHTMLEntities(title),
                    channelTitle: YouTubeService.decodeHTMLEntities(channelTitle),
                    thumbnailURL: thumb,
                    publishedAt: publishedAt,
                    channelId: channelId
                )
            }
            if !parsed.isEmpty {
                youtube.updatePlaylistItems(playlistID: playlistID, items: parsed)
            }
        } catch {
            // Keep UI clean if transient network error occurs
        }
    }

    func switchAccount(to accountId: String, youtube: YouTubeService? = nil) async {
        guard accounts.contains(where: { $0.id == accountId }) else { return }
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
        youtubeSyncSummary = nil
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
            youtubeSyncSummary = nil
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
            let model = mode == "deep" ? "gemini-2.5-pro" : "gemini-2.5-flash"
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
                return "Không kết nối được trợ lý lúc này."
            }
            do {
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue(personalKey, forHTTPHeaderField: "x-goog-api-key")
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "contents": [["role": "user", "parts": [["text": combinedPrompt]]]],
                    "systemInstruction": ["parts": [["text": "Trả lời bằng tiếng Việt ngắn gọn, rõ ràng."]]]
                ])
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let cands = obj["candidates"] as? [[String: Any]],
                   let first = cands.first,
                   let content = first["content"] as? [String: Any],
                   let parts = content["parts"] as? [[String: Any]] {
                    let joined = parts.compactMap { $0["text"] as? String }.joined()
                    if !joined.isEmpty { return joined }
                }
            } catch {
                return "Trợ lý đang bận hoặc kết nối yếu. Hãy thử lại sau."
            }
        }

        return "Hãy đăng nhập tài khoản Google hoặc nhập khóa riêng trong Cài đặt → Tùy chọn nâng cao để dùng Trợ lý."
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

            let installedVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.0"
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
        KeychainTokenStore.clearYouTubeTokens(for: accountId)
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
            youtubeChannel = nil
            isYouTubeConnected = false
            return
        }
        youtubeChannel = acc.youtubeChannel
        isYouTubeConnected = (KeychainTokenStore.loadYouTubeTokens(for: activeAccountId) != nil)
        let preferredName = acc.youtubeChannel?.title.isEmpty == false ? acc.youtubeChannel!.title : (acc.name.isEmpty ? acc.email : acc.name)
        let preferredPicture = (acc.youtubeChannel?.avatarURL?.isEmpty == false ? acc.youtubeChannel?.avatarURL : nil)
            ?? (acc.picture.isEmpty ? nil : acc.picture)
        currentUser = VaultUser(
            id: acc.id,
            email: acc.email,
            displayName: preferredName,
            plan: "cloud-google",
            quotaBytes: 0,
            pictureURL: preferredPicture,
            channelHandle: acc.youtubeChannel?.customUrl
        )
    }

    // MARK: - YouTube Data API v3 Readonly Sync Helpers

    private nonisolated static func extractBestThumbnail(from raw: Any?) -> String? {
        guard let dict = raw as? [String: Any] else { return nil }
        for key in ["maxres", "standard", "high", "medium", "default"] {
            if let entry = dict[key] as? [String: Any],
               let urlStr = entry["url"] as? String,
               !urlStr.isEmpty {
                return urlStr
            }
        }
        return nil
    }

    private func fetchMineYouTubeChannel(accessToken: String) async -> YouTubeChannelProfile? {
        var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/channels")
        comps?.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "mine", value: "true"),
        ]
        guard let url = comps?.url else { return nil }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = root["items"] as? [[String: Any]],
                  let first = items.first,
                  let chId = first["id"] as? String,
                  let snippet = first["snippet"] as? [String: Any],
                  let title = snippet["title"] as? String else {
                return nil
            }
            let customUrl = snippet["customUrl"] as? String
            let avatarURL = Self.extractBestThumbnail(from: snippet["thumbnails"])
            return YouTubeChannelProfile(
                channelId: chId,
                title: title,
                customUrl: customUrl,
                avatarURL: avatarURL
            )
        } catch {
            return nil
        }
    }

    private func fetchYouTubeSubscriptions(accessToken: String) async -> [YouTubeSubscribedChannel] {
        var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/subscriptions")
        comps?.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "mine", value: "true"),
            URLQueryItem(name: "maxResults", value: "50"),
            URLQueryItem(name: "order", value: "relevance"),
        ]
        guard let url = comps?.url else { return [] }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["items"] as? [[String: Any]] else {
                return []
            }
            return rows.compactMap { row in
                guard let snippet = row["snippet"] as? [String: Any],
                      let resourceId = snippet["resourceId"] as? [String: Any],
                      let channelId = resourceId["channelId"] as? String,
                      !channelId.isEmpty,
                      let title = snippet["title"] as? String,
                      !title.isEmpty else {
                    return nil
                }
                let avatar = Self.extractBestThumbnail(from: snippet["thumbnails"])
                return YouTubeSubscribedChannel(
                    id: channelId,
                    name: YouTubeService.decodeHTMLEntities(title),
                    avatarURL: avatar
                )
            }
        } catch {
            return []
        }
    }

    private func fetchYouTubeLikedVideos(accessToken: String) async -> [YouTubeVideoItem] {
        var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/videos")
        comps?.queryItems = [
            URLQueryItem(name: "part", value: "snippet,contentDetails"),
            URLQueryItem(name: "myRating", value: "like"),
            URLQueryItem(name: "maxResults", value: "50"),
        ]
        guard let url = comps?.url else { return [] }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["items"] as? [[String: Any]] else {
                return []
            }
            return rows.compactMap { row in
                guard let videoId = row["id"] as? String,
                      YouTubeService.isValidVideoID(videoId),
                      let snippet = row["snippet"] as? [String: Any],
                      let title = snippet["title"] as? String,
                      !title.isEmpty else {
                    return nil
                }
                let channelTitle = (snippet["channelTitle"] as? String) ?? "YouTube"
                let channelId = snippet["channelId"] as? String
                let publishedAt = (snippet["publishedAt"] as? String) ?? ""
                let contentDetails = row["contentDetails"] as? [String: Any]
                let dur = (contentDetails?["duration"] as? String).flatMap { YouTubeService.formatISO8601Duration($0) }
                let thumb = Self.extractBestThumbnail(from: snippet["thumbnails"])
                    ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
                return YouTubeVideoItem(
                    id: videoId,
                    title: YouTubeService.decodeHTMLEntities(title),
                    channelTitle: YouTubeService.decodeHTMLEntities(channelTitle),
                    thumbnailURL: thumb,
                    publishedAt: publishedAt,
                    channelId: channelId,
                    durationText: dur
                )
            }
        } catch {
            return []
        }
    }

    private func fetchYouTubePlaylists(accessToken: String) async -> [YouTubePlaylist] {
        var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/playlists")
        comps?.queryItems = [
            URLQueryItem(name: "part", value: "snippet,contentDetails"),
            URLQueryItem(name: "mine", value: "true"),
            URLQueryItem(name: "maxResults", value: "50"),
        ]
        guard let url = comps?.url else { return [] }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = root["items"] as? [[String: Any]] else {
                return []
            }
            return rows.compactMap { row in
                guard let playlistId = row["id"] as? String,
                      !playlistId.isEmpty,
                      let snippet = row["snippet"] as? [String: Any],
                      let title = snippet["title"] as? String,
                      !title.isEmpty else {
                    return nil
                }
                let contentDetails = row["contentDetails"] as? [String: Any]
                let itemCount = (contentDetails?["itemCount"] as? NSNumber)?.intValue
                let thumb = Self.extractBestThumbnail(from: snippet["thumbnails"])
                return YouTubePlaylist(
                    id: "yt:\(playlistId)",
                    name: YouTubeService.decodeHTMLEntities(title),
                    items: [],
                    createdAt: Date(),
                    isYouTubeRemote: true,
                    thumbnailURL: thumb,
                    itemCountHint: itemCount
                )
            }
        } catch {
            return []
        }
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
