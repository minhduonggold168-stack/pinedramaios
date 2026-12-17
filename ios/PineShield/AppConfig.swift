import Foundation

enum AppConfig {
    /// Đặt URL máy chủ PineVault mặc định của bạn tại đây (ví dụ: "https://pinevault-100gb.ten-ban.workers.dev").
    /// Để trống nếu người dùng tự nhập trong Cài đặt → Cấu hình nâng cao.
    static let DEFAULT_VAULT_SERVER_URL = ""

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
