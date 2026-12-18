import Foundation

enum AppConfig {
    /// Trạm điều phối Cloudflare Worker `pineplay-bridge` (Google OAuth + D1 Sync + AI Proxy).
    static let BRIDGE_BASE_URL = "https://pineplay-bridge.minhduonggold168.workers.dev"

    /// URL endpoint `/config` của Cloudflare Worker `pineplay-bridge`.
    static let BRIDGE_CONFIG_URL = "https://pineplay-bridge.minhduonggold168.workers.dev/config"

    /// Client ID OAuth loại iOS (lấy tự động từ `/config` `ios_google_client_id`, có thể gắn sẵn tại đây nếu có).
    static let DEFAULT_IOS_GOOGLE_CLIENT_ID = ""

    /// Hằng số tương thích ngược cho cấu hình máy chủ cũ (đã chuyển sang Cloud D1).
    static let DEFAULT_VAULT_SERVER_URL = ""

    static let githubReleasesAPIURL = URL(
        string: "https://api.github.com/repos/minhduonggold168-stack/pinedramaios/releases/latest"
    )!
    static let githubReleasesPageURL = URL(
        string: "https://github.com/minhduonggold168-stack/pinedramaios/releases/latest"
    )!

    static var bridgeBaseURL: URL {
        URL(string: BRIDGE_BASE_URL)!
    }

    static var bridgeConfigURL: URL? {
        let trimmed = BRIDGE_CONFIG_URL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "https",
              let host = comps.host,
              !host.isEmpty else {
            return nil
        }
        return comps.url
    }

    static let oauthCallbackScheme = "pineshield"
    static let oauthCallbackURL = "pineshield://auth/callback"

    static let gmailAppURL = URL(string: "googlegmail://")!
    static let gmailWebFallbackURL = URL(string: "https://mail.google.com/")!

    static let adguardDNSProfileURL = URL(
        string: "https://github.com/minhduonggold168-stack/pinedramaios/releases/download/latest/pineshield-adguard.mobileconfig"
    )!
    static let mullvadDNSProfileURL = URL(
        string: "https://github.com/minhduonggold168-stack/pinedramaios/releases/download/latest/pineshield-mullvad.mobileconfig"
    )!
}
