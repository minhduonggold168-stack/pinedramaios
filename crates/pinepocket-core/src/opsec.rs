use std::sync::OnceLock;

use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::types::ThreatProfile;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OpsecPolicy {
    pub profile: ThreatProfile,
    pub display_name: String,
    pub allow_egress: bool,
    pub anti_fingerprinting: bool,
    pub js_default_enabled: bool,
    pub strip_metadata_on_export: bool,
    pub strip_metadata_on_download: bool,
    pub block_trackers: bool,
    pub https_only: bool,
    pub exclude_from_icloud_backup: bool,
    pub redact_logs: bool,
    pub require_approval_for_lan: bool,
}

impl OpsecPolicy {
    pub fn for_profile(profile: ThreatProfile) -> Self {
        match profile {
            ThreatProfile::Standard => Self {
                profile,
                display_name: "Chuẩn".to_string(),
                allow_egress: true,
                anti_fingerprinting: false,
                js_default_enabled: true,
                strip_metadata_on_export: true,
                strip_metadata_on_download: true,
                block_trackers: true,
                https_only: true,
                exclude_from_icloud_backup: true,
                redact_logs: true,
                require_approval_for_lan: true,
            },
            ThreatProfile::HighPrivacy => Self {
                profile,
                display_name: "Riêng tư cao".to_string(),
                allow_egress: true,
                anti_fingerprinting: true,
                js_default_enabled: false,
                strip_metadata_on_export: true,
                strip_metadata_on_download: true,
                block_trackers: true,
                https_only: true,
                exclude_from_icloud_backup: true,
                redact_logs: true,
                require_approval_for_lan: true,
            },
            ThreatProfile::AirGapped => Self {
                profile,
                display_name: "Ngoại tuyến hoàn toàn (Air-Gapped)".to_string(),
                allow_egress: false,
                anti_fingerprinting: true,
                js_default_enabled: false,
                strip_metadata_on_export: true,
                strip_metadata_on_download: true,
                block_trackers: true,
                https_only: true,
                exclude_from_icloud_backup: true,
                redact_logs: true,
                require_approval_for_lan: true,
            },
        }
    }
}

struct ScrubRule {
    regex: Regex,
    replacement: &'static str,
}

static SCRUB_RULES: OnceLock<Vec<ScrubRule>> = OnceLock::new();

fn compile_scrub_rules() -> Vec<ScrubRule> {
    let specs: &[(&str, &str)] = &[
        (
            r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----",
            "[REDACTED_PRIVATE_KEY]",
        ),
        (
            r"\b(?:sk|ghp|gho|github_pat|AIza)[A-Za-z0-9_\-]{12,}\b",
            "[REDACTED_KEY]",
        ),
        (
            r"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\b",
            "[REDACTED_JWT]",
        ),
        (
            r#"(?i)\b(AU98_API_KEY|FREESOUND_API_KEY|HF_TOKEN|API_KEY|SECRET_KEY|ACCESS_TOKEN|PASSWORD|MCP_TOKEN|PRE_SHARED_TOKEN|AUTH_TOKEN)['"]?\s*[:=]\s*['"]?[^\s'";,}]+['"]?"#,
            "$1=[REDACTED]",
        ),
        (
            r"(?i)Bearer\s+[A-Za-z0-9\-._~+/]+=*",
            "Bearer [REDACTED_TOKEN]",
        ),
        (
            r"\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b",
            "[REDACTED_EMAIL]",
        ),
        (
            r"(^|[^\d])((?:\+84|0)(?:\d[\s.\-]?){8,10}\d)([^\d]|$)",
            "${1}[REDACTED_PHONE]${3}",
        ),
        (r#"(?i)[A-Z]:\\Users\\[^\\/\s'"]+"#, r"C:\Users\[USER]"),
        (r#"(?i)D:\\BODYCAM\\[^'"\n\r]*"#, r"D:\[MEDIA_DIR]"),
    ];

    specs
        .iter()
        .filter_map(|(pattern, repl)| {
            Regex::new(pattern).ok().map(|regex| ScrubRule {
                regex,
                replacement: repl,
            })
        })
        .collect()
}

/// Scrubs credentials, tokens, private keys, emails, VN phone numbers, and local user paths.
pub fn scrub_secrets_and_pii(text: &str) -> String {
    if text.is_empty() {
        return String::new();
    }
    let rules = SCRUB_RULES.get_or_init(compile_scrub_rules);
    let mut out = text.to_string();
    for rule in rules {
        out = rule.regex.replace_all(&out, rule.replacement).into_owned();
    }
    out
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceHygieneSnapshot {
    pub threat_profile: ThreatProfile,
    pub active_utun_interfaces: Vec<String>,
    pub compartment_proxy_configured: bool,
    pub compartment_proxy_endpoint: Option<String>,
    pub doh_or_dot_confirmed: bool,
    pub vault_excluded_from_backup: bool,
    pub biometric_lock_enabled: bool,
    pub remote_mcp_enabled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HygieneCheckItem {
    pub id: String,
    pub label: String,
    pub status: String,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OpsecHygieneReport {
    pub overall_level: String,
    pub vpn_active: bool,
    pub dns_leak_warning: bool,
    pub egress_locked: bool,
    pub checks: Vec<HygieneCheckItem>,
    pub doh_setup_steps_vi: Vec<String>,
}

pub fn evaluate_opsec_hygiene(snapshot: &DeviceHygieneSnapshot) -> OpsecHygieneReport {
    let policy = OpsecPolicy::for_profile(snapshot.threat_profile);
    let vpn_active = !snapshot.active_utun_interfaces.is_empty();
    let egress_locked = !policy.allow_egress;
    let dns_leak_warning =
        !egress_locked && snapshot.compartment_proxy_configured && !vpn_active && !snapshot.doh_or_dot_confirmed;

    let mut checks = Vec::new();
    checks.push(HygieneCheckItem {
        id: "threat_profile".to_string(),
        label: "Hồ sơ Threat Model".to_string(),
        status: if egress_locked || snapshot.threat_profile == ThreatProfile::HighPrivacy {
            "ok".to_string()
        } else {
            "info".to_string()
        },
        detail: if egress_locked {
            "Air-Gapped: khóa cứng allow_egress = false ở cả tầng Rust và Swift.".to_string()
        } else if snapshot.threat_profile == ThreatProfile::HighPrivacy {
            "Riêng tư cao: bật Anti-Fingerprinting, mặc định tắt JS ở trang lạ, tự xóa EXIF/GPS."
                .to_string()
        } else {
            "Chuẩn: chặn tracker và tự xóa metadata khi xuất media.".to_string()
        },
    });

    checks.push(HygieneCheckItem {
        id: "vpn_utun".to_string(),
        label: "Giao diện VPN / WireGuard (utun*)".to_string(),
        status: if vpn_active {
            "ok".to_string()
        } else if egress_locked {
            "info".to_string()
        } else {
            "warn".to_string()
        },
        detail: if vpn_active {
            format!(
                "Phát hiện đường hầm đang hoạt động: {}.",
                snapshot.active_utun_interfaces.join(", ")
            )
        } else if egress_locked {
            "Không cần VPN khi đang ngoại tuyến hoàn toàn (Air-Gapped).".to_string()
        } else {
            "Chưa thấy giao diện utun* (WireGuard/VPN).".to_string()
        },
    });

    checks.push(HygieneCheckItem {
        id: "compartment_proxy".to_string(),
        label: "Proxy Compartment & Nguy cơ rò DNS".to_string(),
        status: if dns_leak_warning {
            "warn".to_string()
        } else if snapshot.compartment_proxy_configured {
            "ok".to_string()
        } else {
            "info".to_string()
        },
        detail: if dns_leak_warning {
            "Cảnh báo: Compartment đang dùng Proxy nhưng chưa thấy VPN hoặc DoH/DoT hệ thống — truy vấn DNS có thể bị rò."
                .to_string()
        } else if snapshot.compartment_proxy_configured {
            format!(
                "Proxy riêng đã cấu hình ({}).",
                snapshot
                    .compartment_proxy_endpoint
                    .as_deref()
                    .unwrap_or("đã đặt")
            )
        } else {
            "Chưa cấu hình Proxy SOCKS5/HTTP riêng cho Compartment hiện tại.".to_string()
        },
    });

    checks.push(HygieneCheckItem {
        id: "backup_exclusion".to_string(),
        label: "Chặn sao lưu iCloud".to_string(),
        status: if snapshot.vault_excluded_from_backup {
            "ok".to_string()
        } else {
            "warn".to_string()
        },
        detail: if snapshot.vault_excluded_from_backup {
            "Vault, đồ thị SQLite, Receipts và model đều gắn isExcludedFromBackup = true."
                .to_string()
        } else {
            "Phát hiện thư mục chưa gắn cờ loại trừ sao lưu iCloud.".to_string()
        },
    });

    checks.push(HygieneCheckItem {
        id: "vault_lock".to_string(),
        label: "Khóa Vault (Face ID / Passcode)".to_string(),
        status: if snapshot.biometric_lock_enabled {
            "ok".to_string()
        } else {
            "warn".to_string()
        },
        detail: if snapshot.biometric_lock_enabled {
            "Đã bật khóa sinh trắc học / mã khóa cho Vault.".to_string()
        } else {
            "Nên bật Face ID / Passcode để bảo vệ Vault khi cầm chung máy.".to_string()
        },
    });

    checks.push(HygieneCheckItem {
        id: "remote_mcp".to_string(),
        label: "Remote MCP LAN".to_string(),
        status: if egress_locked && snapshot.remote_mcp_enabled {
            "warn".to_string()
        } else {
            "ok".to_string()
        },
        detail: if egress_locked {
            "Đã bị khóa cứng trong chế độ Air-Gapped.".to_string()
        } else if snapshot.remote_mcp_enabled {
            "Đang BẬT thủ công — chỉ chấp nhận IP LAN/WireGuard và token Keychain.".to_string()
        } else {
            "Đang TẮT (mặc định an toàn).".to_string()
        },
    });

    let overall_level = if !snapshot.vault_excluded_from_backup || dns_leak_warning {
        "caution"
    } else if egress_locked || (vpn_active && snapshot.biometric_lock_enabled) {
        "strong"
    } else {
        "good"
    };

    OpsecHygieneReport {
        overall_level: overall_level.to_string(),
        vpn_active,
        dns_leak_warning,
        egress_locked,
        checks,
        doh_setup_steps_vi: vec![
            "1. Cài hồ sơ DNS mã hóa DoH/DoT đáng tin cậy (ví dụ Mullvad/AdGuard DoH đã ký)."
                .to_string(),
            "2. Mở Cài đặt iOS -> Cài đặt chung -> Quản lý VPN & Thiết bị -> DNS."
                .to_string(),
            "3. Chọn hồ sơ DNS mã hóa thay vì 'Tự động' của nhà mạng.".to_string(),
            "4. Nếu dùng Proxy SOCKS5/HTTP riêng trong PineBrowser, nên bật kèm WireGuard/VPN (utun*)."
                .to_string(),
        ],
    }
}
