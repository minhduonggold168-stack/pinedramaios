import Foundation

enum AppConfig {
    /// TODO: Dán URL endpoint `/config` của Cloudflare Worker `pineplay-bridge` sau khi deploy thư mục `bridge/`.
    /// Ví dụ: "https://pineplay-bridge.<subdomain-cua-ban>.workers.dev/config"
    static let BRIDGE_CONFIG_URL = ""

    /// URL máy chủ PineVault mặc định (nếu không dùng trạm điều phối PinePlay Bridge).
    /// Để trống nếu lấy động từ BRIDGE_CONFIG_URL hoặc nhập trong Cài đặt → Cấu hình nâng cao.
    static let DEFAULT_VAULT_SERVER_URL = ""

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
