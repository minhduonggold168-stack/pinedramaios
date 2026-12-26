use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};

use crate::types::{
    HealAction, MAX_SELF_HEAL_RETRIES, REQUIRED_BODYCAM_LABEL, VALID_ASPECTS, VALID_PRESETS,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StructuredErrorKind {
    Timeout,
    SchemaMismatch,
    OomWarning,
    InvalidArg,
    NetworkUnreachable,
    SandboxDenied,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HealDecision {
    pub action: HealAction,
    pub attempt_next: u32,
    pub max_attempts: u32,
    pub reason: String,
    pub next_params: Value,
}

fn ensure_object_map(params: &Value) -> Map<String, Value> {
    params.as_object().cloned().unwrap_or_default()
}

/// Bounded HexStrike-style self-healing capped strictly at 2 retries.
/// Stops cleanly and escalates to manual control when `attempt_used >= 2` or on `SandboxDenied`.
pub fn compute_heal_decision(
    error_kind: StructuredErrorKind,
    attempt_used: u32,
    params: &Value,
) -> HealDecision {
    if error_kind == StructuredErrorKind::SandboxDenied {
        return HealDecision {
            action: HealAction::Escalate,
            attempt_next: attempt_used,
            max_attempts: MAX_SELF_HEAL_RETRIES,
            reason: "Bị chặn bởi Sandbox Guard — không tự thử lại, chuyển về thủ công.".to_string(),
            next_params: params.clone(),
        };
    }

    if attempt_used >= MAX_SELF_HEAL_RETRIES {
        return HealDecision {
            action: HealAction::Escalate,
            attempt_next: attempt_used,
            max_attempts: MAX_SELF_HEAL_RETRIES,
            reason: format!(
                "Đã đạt giới hạn {MAX_SELF_HEAL_RETRIES}/{MAX_SELF_HEAL_RETRIES} lượt tự phục hồi — dừng sạch và chuyển về thao tác thủ công."
            ),
            next_params: params.clone(),
        };
    }

    let attempt_next = attempt_used + 1;
    let mut next = ensure_object_map(params);

    match error_kind {
        StructuredErrorKind::OomWarning => {
            let current_res = next
                .get("resolution")
                .and_then(Value::as_str)
                .unwrap_or("4k")
                .to_ascii_lowercase();
            let downgraded = match current_res.as_str() {
                "4k" | "2160p" => "1080p",
                "1080p" => "720p",
                _ => "540p",
            };
            next.insert("resolution".to_string(), json!(downgraded));
            next.insert("clay_mode".to_string(), json!(true));
            next.insert("suspend_background_tabs".to_string(), json!(true));
            let ctx = next.get("num_ctx").and_then(Value::as_u64).unwrap_or(2048);
            next.insert("num_ctx".to_string(), json!(ctx.min(1024)));
            HealDecision {
                action: HealAction::Retry,
                attempt_next,
                max_attempts: MAX_SELF_HEAL_RETRIES,
                reason: format!(
                    "Áp lực RAM iPhone 11: tự hạ độ phân giải {current_res} -> {downgraded}, bật Clay và ngủ tab nền ({attempt_next}/{MAX_SELF_HEAL_RETRIES})."
                ),
                next_params: Value::Object(next),
            }
        }
        StructuredErrorKind::Timeout => {
            let cur_ms = next
                .get("timeout_ms")
                .and_then(Value::as_u64)
                .unwrap_or(8000);
            let next_ms = (cur_ms.saturating_mul(2)).clamp(5000, 30000);
            next.insert("timeout_ms".to_string(), json!(next_ms));
            if next.get("pass").and_then(Value::as_str) == Some("final") {
                next.insert("pass".to_string(), json!("draft"));
            }
            HealDecision {
                action: HealAction::Retry,
                attempt_next,
                max_attempts: MAX_SELF_HEAL_RETRIES,
                reason: format!(
                    "Quá thời gian: tăng timeout lên {next_ms} ms và hạ về bản nháp nếu có ({attempt_next}/{MAX_SELF_HEAL_RETRIES})."
                ),
                next_params: Value::Object(next),
            }
        }
        StructuredErrorKind::SchemaMismatch => {
            next.insert("repair_mode".to_string(), json!(true));
            if next.get("preset").and_then(Value::as_str) == Some("bodycam_diagram_navy") {
                next.insert("label".to_string(), json!(REQUIRED_BODYCAM_LABEL));
            }
            if let Some(turns) = next.get("max_turns").and_then(Value::as_i64) {
                next.insert("max_turns".to_string(), json!(turns.clamp(1, 4)));
            }
            HealDecision {
                action: HealAction::Retry,
                attempt_next,
                max_attempts: MAX_SELF_HEAL_RETRIES,
                reason: format!(
                    "Lệch JSON schema: bật repair_mode và bổ sung ràng buộc bắt buộc ({attempt_next}/{MAX_SELF_HEAL_RETRIES})."
                ),
                next_params: Value::Object(next),
            }
        }
        StructuredErrorKind::InvalidArg => {
            if let Some(preset) = next.get("preset").and_then(Value::as_str) {
                if !VALID_PRESETS.contains(&preset) {
                    next.insert("preset".to_string(), json!("studio_clean"));
                }
            }
            if let Some(aspect) = next.get("aspect").and_then(Value::as_str) {
                if !VALID_ASPECTS.contains(&aspect) {
                    next.insert("aspect".to_string(), json!("9:16"));
                }
            }
            if let Some(cam) = next.get_mut("camera").and_then(Value::as_object_mut) {
                let d = cam.get("distance").and_then(Value::as_f64).unwrap_or(-1.0);
                if !d.is_finite() || d <= 0.0 {
                    cam.insert("distance".to_string(), json!(8.0));
                }
            }
            if let Some(motion) = next.get_mut("motion").and_then(Value::as_object_mut) {
                let dur = motion
                    .get("duration_s")
                    .and_then(Value::as_f64)
                    .unwrap_or(-1.0);
                if !dur.is_finite() || dur <= 0.0 {
                    motion.insert("duration_s".to_string(), json!(6.0));
                }
            }
            HealDecision {
                action: HealAction::Retry,
                attempt_next,
                max_attempts: MAX_SELF_HEAL_RETRIES,
                reason: format!(
                    "Tham số không hợp lệ: tự chuẩn hóa giá trị biên an toàn ({attempt_next}/{MAX_SELF_HEAL_RETRIES})."
                ),
                next_params: Value::Object(next),
            }
        }
        StructuredErrorKind::NetworkUnreachable => {
            if attempt_used == 0 {
                next.insert("timeout_ms".to_string(), json!(4000));
                HealDecision {
                    action: HealAction::Retry,
                    attempt_next,
                    max_attempts: MAX_SELF_HEAL_RETRIES,
                    reason: format!(
                        "Không tới được MCP LAN: thử lại 1 lần với timeout ngắn ({attempt_next}/{MAX_SELF_HEAL_RETRIES})."
                    ),
                    next_params: Value::Object(next),
                }
            } else {
                next.insert("fallback".to_string(), json!("local_offline"));
                HealDecision {
                    action: HealAction::SwitchTool,
                    attempt_next,
                    max_attempts: MAX_SELF_HEAL_RETRIES,
                    reason: format!(
                        "MCP LAN vẫn mất kết nối: chuyển sang xử lý ngoại tuyến cục bộ ({attempt_next}/{MAX_SELF_HEAL_RETRIES})."
                    ),
                    next_params: Value::Object(next),
                }
            }
        }
        StructuredErrorKind::SandboxDenied => HealDecision {
            action: HealAction::Escalate,
            attempt_next: attempt_used,
            max_attempts: MAX_SELF_HEAL_RETRIES,
            reason: "Bị chặn bởi Sandbox Guard.".to_string(),
            next_params: params.clone(),
        },
    }
}
