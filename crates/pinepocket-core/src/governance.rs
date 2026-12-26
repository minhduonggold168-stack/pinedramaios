use std::path::{Component, Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::error::PineError;
use crate::opsec::OpsecPolicy;
use crate::sandbox_guard::SandboxGuard;
use crate::types::{
    DEFAULT_NUM_CTX, MAX_SELF_HEAL_RETRIES, MAX_SYSTEM_PROMPT_CTX_RATIO, ThreatProfile,
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActionKind {
    ReadLocal,
    Render3DPreview,
    StripMetadataCopy,
    OverwriteFile,
    DeleteFile,
    BurnBrowserSession,
    LanMcpCall,
    SecurityScan,
    NetworkFetch,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ApprovalTier {
    AutoAllow,
    RequireOneTapApproval,
    HardBlock,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApprovalDecision {
    pub tier: ApprovalTier,
    pub reason: String,
    pub matched_rule: String,
}

pub fn evaluate_approval(
    action_kind: ActionKind,
    target: &str,
    profile: ThreatProfile,
    guard: &SandboxGuard,
) -> ApprovalDecision {
    let check_input = match action_kind {
        ActionKind::DeleteFile => format!("delete {target}"),
        ActionKind::OverwriteFile => format!("overwrite {target}"),
        _ => target.to_string(),
    };
    let guard_dec = guard.check_text(&check_input);
    if guard_dec.blocked {
        return ApprovalDecision {
            tier: ApprovalTier::HardBlock,
            reason: guard_dec.reason,
            matched_rule: guard_dec.matched_rule,
        };
    }

    let policy = OpsecPolicy::for_profile(profile);
    if !policy.allow_egress
        && matches!(
            action_kind,
            ActionKind::LanMcpCall | ActionKind::NetworkFetch | ActionKind::SecurityScan
        )
    {
        return ApprovalDecision {
            tier: ApprovalTier::HardBlock,
            reason: "Chế độ Air-Gapped khóa cứng mọi kết nối ra ngoài (allow_egress = false)."
                .to_string(),
            matched_rule: "air_gapped:egress_locked".to_string(),
        };
    }

    match action_kind {
        ActionKind::OverwriteFile
        | ActionKind::DeleteFile
        | ActionKind::BurnBrowserSession
        | ActionKind::LanMcpCall
        | ActionKind::SecurityScan => ApprovalDecision {
            tier: ApprovalTier::RequireOneTapApproval,
            reason: "Thao tác ghi đè, xóa hoặc gọi mạng LAN cần duyệt 1 chạm trước khi chạy."
                .to_string(),
            matched_rule: "approval_gate:one_tap".to_string(),
        },
        ActionKind::ReadLocal
        | ActionKind::Render3DPreview
        | ActionKind::StripMetadataCopy
        | ActionKind::NetworkFetch => ApprovalDecision {
            tier: ApprovalTier::AutoAllow,
            reason: "Thao tác an toàn trong phạm vi cho phép.".to_string(),
            matched_rule: "allow".to_string(),
        },
    }
}

fn normalize_lexical(path: &Path) -> Result<PathBuf, PineError> {
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            Component::Prefix(prefix) => out.push(prefix.as_os_str()),
            Component::RootDir => out.push(component.as_os_str()),
            Component::CurDir => {}
            Component::ParentDir => {
                if !out.pop() {
                    return Err(PineError::ScopeViolation(
                        "Phát hiện path traversal vượt khỏi gốc sandbox.".to_string(),
                    ));
                }
            }
            Component::Normal(part) => out.push(part),
        }
    }
    Ok(out)
}

/// Verifies that a candidate path stays strictly within `sandbox_root` and passes `SandboxGuard`.
pub fn check_sandbox_scope(
    sandbox_root: &Path,
    candidate_path: &Path,
    guard: &SandboxGuard,
) -> Result<PathBuf, PineError> {
    let candidate_str = candidate_path.to_string_lossy();
    if candidate_str.contains('\0') {
        return Err(PineError::ScopeViolation(
            "Đường dẫn chứa ký tự NUL không hợp lệ.".to_string(),
        ));
    }
    let guard_dec = guard.check_text(&candidate_str);
    if guard_dec.blocked {
        return Err(PineError::BlockedByPolicy(guard_dec.reason));
    }

    let root_norm = normalize_lexical(sandbox_root)?;
    let joined = if candidate_path.is_absolute() {
        candidate_path.to_path_buf()
    } else {
        root_norm.join(candidate_path)
    };
    let candidate_norm = normalize_lexical(&joined)?;
    if !candidate_norm.starts_with(&root_norm) {
        return Err(PineError::ScopeViolation(format!(
            "Đường dẫn nằm ngoài sandbox cho phép: {}",
            candidate_norm.display()
        )));
    }
    Ok(candidate_norm)
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BudgetCheckResult {
    pub allowed: bool,
    pub num_ctx: usize,
    pub estimated_system_tokens: usize,
    pub max_system_tokens: usize,
    pub retries_used: u32,
    pub max_retries: u32,
    pub reason: String,
}

pub struct BudgetGovernor;

impl BudgetGovernor {
    /// Conservative UTF-8 safe token estimate (slightly higher than typical SentencePiece to protect ctx budget).
    pub fn estimate_tokens(text: &str) -> usize {
        let char_count = text.chars().count();
        if char_count == 0 {
            return 0;
        }
        let by_chars = (char_count + 2) / 3;
        let by_words = (text.split_whitespace().count() * 3 + 1) / 2;
        by_chars.max(by_words)
    }

    pub fn check(system_prompt: &str, num_ctx: usize, retries_used: u32) -> BudgetCheckResult {
        let effective_ctx = if num_ctx == 0 { DEFAULT_NUM_CTX } else { num_ctx };
        let max_system_tokens = ((effective_ctx as f64) * MAX_SYSTEM_PROMPT_CTX_RATIO).floor() as usize;
        let estimated_system_tokens = Self::estimate_tokens(system_prompt);

        if estimated_system_tokens > max_system_tokens {
            return BudgetCheckResult {
                allowed: false,
                num_ctx: effective_ctx,
                estimated_system_tokens,
                max_system_tokens,
                retries_used,
                max_retries: MAX_SELF_HEAL_RETRIES,
                reason: format!(
                    "System prompt quá dài ({estimated_system_tokens} > trần {max_system_tokens} token = 30% num_ctx={effective_ctx})."
                ),
            };
        }

        if retries_used > MAX_SELF_HEAL_RETRIES {
            return BudgetCheckResult {
                allowed: false,
                num_ctx: effective_ctx,
                estimated_system_tokens,
                max_system_tokens,
                retries_used,
                max_retries: MAX_SELF_HEAL_RETRIES,
                reason: format!(
                    "Đã vượt giới hạn retry ({retries_used}/{MAX_SELF_HEAL_RETRIES})."
                ),
            };
        }

        BudgetCheckResult {
            allowed: true,
            num_ctx: effective_ctx,
            estimated_system_tokens,
            max_system_tokens,
            retries_used,
            max_retries: MAX_SELF_HEAL_RETRIES,
            reason: "Đạt giới hạn Budget Governor.".to_string(),
        }
    }
}
