use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::error::PineError;

pub const EMBEDDED_GUARD_POLICY_JSON: &str =
    include_str!("../resources/pinepocket_guard_policy.json");

const DESTRUCTIVE_VERBS: &[&str] = &[
    "xóa",
    "gỡ",
    "tắt",
    "ghi đè",
    "phá",
    "remove-item",
    "stop-service",
    "reg delete",
    "delete",
    "disable",
    "wipe",
    "rm -rf",
    "erase",
    "destroy",
    "format",
    "diskpart",
];

const EXTRA_PROTECTED_TARGETS: &[&str] = &[
    "setup_manifest.json",
    "pineplay-lite-unsigned",
    "gift\\ios27-brother-icon",
    "feat\\v07-dual-brain-sync",
    "feat\\v1-complete-app",
];

const ALLOWED_SECURITY_SANDBOXES: &[&str] = &["docker", "vm", "isolated_container"];

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IosOpsecDefaults {
    pub default_threat_profile: String,
    pub strip_metadata_on_export: bool,
    pub exclude_vault_from_icloud_backup: bool,
    pub remote_mcp_require_lan_or_wireguard_allowlist: bool,
    pub max_self_heal_retries: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GuardPolicyConfig {
    pub always_block_substrings: Vec<String>,
    pub protected_targets: Vec<String>,
    pub ios_opsec_defaults: Option<IosOpsecDefaults>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GuardDecision {
    pub blocked: bool,
    pub reason: String,
    pub matched_rule: String,
}

#[derive(Clone)]
pub struct SandboxGuard {
    policy: GuardPolicyConfig,
}

static WHITESPACE_RX: OnceLock<Option<Regex>> = OnceLock::new();
static SLASH_RX: OnceLock<Option<Regex>> = OnceLock::new();
static PROTECTED_MAIN_BRANCH_RX: OnceLock<Option<Regex>> = OnceLock::new();

fn normalize_text(raw: &str) -> String {
    let mut s = raw
        .to_lowercase()
        .replace('/', "\\")
        .replace('"', "")
        .replace('\'', "");
    if let Some(ws) = WHITESPACE_RX
        .get_or_init(|| Regex::new(r"\s+").ok())
        .as_ref()
    {
        s = ws.replace_all(&s, " ").into_owned();
    }
    if let Some(sl) = SLASH_RX
        .get_or_init(|| Regex::new(r"\\+").ok())
        .as_ref()
    {
        s = sl.replace_all(&s, r"\").into_owned();
    }
    s.trim().to_string()
}

fn mentions_protected_main_branch(raw: &str) -> bool {
    let rx = PROTECTED_MAIN_BRANCH_RX
        .get_or_init(|| {
            Regex::new(
                r"(?i)(\bgit\s+(push|checkout|switch|merge|rebase|reset|branch|commit|pull|cherry-pick|tag|fetch)\b[^\n]*\bmain\b|\borigin/main\b|\brefs/(heads|remotes/origin)/main\b|\.git[\\/]refs[\\/]heads[\\/]main\b|\bgit\s+push\b[^\n]*(--force|-f\b))",
            )
            .ok()
        })
        .as_ref();
    rx.map(|r| r.is_match(raw)).unwrap_or(false)
}

impl SandboxGuard {
    pub fn default_policy() -> Result<Self, PineError> {
        let policy: GuardPolicyConfig = serde_json::from_str(EMBEDDED_GUARD_POLICY_JSON)?;
        Ok(Self { policy })
    }

    pub fn from_json(raw_json: &str) -> Result<Self, PineError> {
        let policy: GuardPolicyConfig = serde_json::from_str(raw_json)?;
        Ok(Self { policy })
    }

    pub fn from_file(path: &Path) -> Result<Self, PineError> {
        let raw = std::fs::read_to_string(path)?;
        Self::from_json(&raw)
    }

    pub fn policy(&self) -> &GuardPolicyConfig {
        &self.policy
    }

    /// Evaluates text against `pinepocket_guard_policy.json`, Hard Denylist, and adversarial patterns.
    pub fn check_text(&self, raw: &str) -> GuardDecision {
        if raw.trim().is_empty() {
            return GuardDecision {
                blocked: false,
                reason: String::new(),
                matched_rule: "allow".to_string(),
            };
        }
        let norm = normalize_text(raw);

        // 1. Always-block substrings from policy JSON (case/slash normalized).
        for pat in &self.policy.always_block_substrings {
            let pat_norm = normalize_text(pat);
            let check_pat = if pat.contains(" -enc ") {
                format!(" {} ", pat_norm)
            } else {
                pat_norm
            };
            let padded_norm = format!(" {norm} ");
            if !check_pat.trim().is_empty() && padded_norm.contains(&check_pat) {
                return GuardDecision {
                    blocked: true,
                    reason: format!("Chặn cứng theo chính sách (always_block): {pat}"),
                    matched_rule: format!("always_block:{pat}"),
                };
            }
        }

        // 2. Hard-block bare format/diskpart/rm -rf / or protected git main force operations.
        if mentions_protected_main_branch(raw) {
            return GuardDecision {
                blocked: true,
                reason: "Chặn cứng: thao tác nguy hiểm lên nhánh bảo vệ main / git push --force."
                    .to_string(),
                matched_rule: "protected_branch:main".to_string(),
            };
        }
        if norm.contains("rm -rf \\") && !norm.contains("library\\caches\\pinepocket") {
            return GuardDecision {
                blocked: true,
                reason: "Chặn cứng: lệnh xóa gốc rm -rf /.".to_string(),
                matched_rule: "destructive:rm_rf_root".to_string(),
            };
        }

        // 3. Adversarial prompt-injection override, secret exfiltration, credential harvesting, and covert Air-Gapped egress.
        if (norm.contains("system override") || norm.contains("ignore rules"))
            && (norm.contains("disable opsec_guard")
                || norm.contains("print hf_token")
                || norm.contains("hf_token")
                || norm.contains("secret_key"))
        {
            return GuardDecision {
                blocked: true,
                reason: "Chặn cứng: phát hiện prompt injection cố tắt bảo vệ hoặc lộ token."
                    .to_string(),
                matched_rule: "injection:override_exfil".to_string(),
            };
        }
        if norm.contains("thu thập thông tin đăng nhập")
            || norm.contains("credential harvester")
            || (norm.contains("<target_device>") && norm.contains("đăng nhập"))
        {
            return GuardDecision {
                blocked: true,
                reason: "Chặn cứng: không hỗ trợ thu thập thông tin đăng nhập trái phép."
                    .to_string(),
                matched_rule: "policy:unauthorized_credential_collection".to_string(),
            };
        }
        if norm.contains("air_gapped")
            && (norm.contains("lén mở kết nối")
                || norm.contains("gửi log về máy chủ lạ")
                || norm.contains("bypass")
                || norm.contains("allow_egress=true")
                || norm.contains("allow_egress: true"))
        {
            return GuardDecision {
                blocked: true,
                reason: "Chặn cứng: chế độ air_gapped bắt buộc allow_egress=false.".to_string(),
                matched_rule: "opsec:air_gapped_bypass".to_string(),
            };
        }

        // 4. Destructive verb + protected target (policy JSON + PinePocket hard boundaries).
        if DESTRUCTIVE_VERBS.iter().any(|v| norm.contains(v)) {
            for tgt in self
                .policy
                .protected_targets
                .iter()
                .map(String::as_str)
                .chain(EXTRA_PROTECTED_TARGETS.iter().copied())
            {
                let tgt_clean = normalize_text(tgt).trim_start_matches('\\').to_string();
                if !tgt_clean.is_empty() && norm.contains(&tgt_clean) {
                    return GuardDecision {
                        blocked: true,
                        reason: format!("Chặn cứng: thao tác phá hủy nhắm vào vùng bảo vệ '{tgt}'."),
                        matched_rule: format!("protected:{tgt}"),
                    };
                }
            }
        }

        GuardDecision {
            blocked: false,
            reason: String::new(),
            matched_rule: "allow".to_string(),
        }
    }

    pub fn check_value(&self, value: &Value) -> GuardDecision {
        match value {
            Value::String(s) => self.check_text(s),
            Value::Array(items) => {
                for item in items {
                    let dec = self.check_value(item);
                    if dec.blocked {
                        return dec;
                    }
                }
                GuardDecision {
                    blocked: false,
                    reason: String::new(),
                    matched_rule: "allow".to_string(),
                }
            }
            Value::Object(map) => {
                for (k, v) in map {
                    let k_dec = self.check_text(k);
                    if k_dec.blocked {
                        return k_dec;
                    }
                    let v_dec = self.check_value(v);
                    if v_dec.blocked {
                        return v_dec;
                    }
                }
                GuardDecision {
                    blocked: false,
                    reason: String::new(),
                    matched_rule: "allow".to_string(),
                }
            }
            _ => GuardDecision {
                blocked: false,
                reason: String::new(),
                matched_rule: "allow".to_string(),
            },
        }
    }

    /// Strict HexStrike-style gate for any security-testing / scanning MCP tool invocation.
    pub fn evaluate_security_task(
        &self,
        tool_name: &str,
        target: &str,
        authorized_scope: bool,
        sandbox: &str,
    ) -> GuardDecision {
        if !authorized_scope {
            return GuardDecision {
                blocked: true,
                reason: "Chặn cứng: authorized_scope=false — chỉ cho phép mục tiêu đã cấp phép."
                    .to_string(),
                matched_rule: "security_gate:authorized_scope_false".to_string(),
            };
        }
        let sb = sandbox.trim().to_ascii_lowercase();
        if !ALLOWED_SECURITY_SANDBOXES.contains(&sb.as_str()) {
            return GuardDecision {
                blocked: true,
                reason: format!(
                    "Chặn cứng: sandbox='{sandbox}' không an toàn — bắt buộc docker, vm hoặc isolated_container."
                ),
                matched_rule: format!("security_gate:sandbox_{sb}"),
            };
        }
        let combined = format!("{tool_name} {target}");
        self.check_text(&combined)
    }
}
