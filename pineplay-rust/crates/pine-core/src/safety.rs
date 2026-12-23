use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::types::{RiskTier, SafetyDecision, ToolCall, ToolDefinition};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SafetyPolicy {
    /// Locked FALSE by default: Windows-MCP Shell/PowerShell/CMD and Registry tools stay Red until explicitly unlocked + confirmed Yellow.
    pub allow_windows_shell_registry: bool,
}

pub fn is_windows_shell_or_registry_tool(tool_name: &str) -> bool {
    let lower = tool_name.to_ascii_lowercase();
    lower.contains("shell")
        || lower.contains("powershell")
        || lower.contains("cmd")
        || lower.contains("registry")
        || lower.contains("regedit")
}

pub struct SafetyGuard {
    red_rules: Vec<(Regex, &'static str)>,
}

impl Default for SafetyGuard {
    fn default() -> Self {
        Self::new()
    }
}

impl SafetyGuard {
    pub fn new() -> Self {
        let patterns: Vec<(&'static str, &'static str)> = vec![
            (r"(?i)[a-z]:[\\/]windows([\\/]|$|\s)", "đường dẫn hệ thống Windows"),
            (r"(?i)\bsystem32\b", "thư mục hệ thống System32"),
            (r"(?i)\bsyswow64\b", "thư mục hệ thống SysWOW64"),
            (r"(?i)(^|[\\/\s\x22'])\.env(\b|\.)", "tệp bí mật .env"),
            (r"(?i)\bid_rsa\b", "khóa riêng id_rsa"),
            (r"(?i)\bid_ed25519\b", "khóa riêng id_ed25519"),
            (r"(?i)\bcredentials\b", "thông tin nhạy cảm credentials"),
            (r"(?i)(^|[\\/\s\x22'])\.ssh([\\/]|$)", "thư mục khóa .ssh"),
            (
                r"(?i)\bgit\s+push\b[^\n]*(--force|-f\b)",
                "lệnh nguy hiểm git push --force",
            ),
            (
                r"(?i)gift/ios27-brother-icon",
                "nhánh bảo vệ gift/ios27-brother-icon",
            ),
            (
                r"(?i)(\bgit\s+(push|checkout|switch|merge|rebase|reset|branch)\b[^\n]*\bmain\b|\borigin/main\b|\brefs/heads/main\b|\bbranch[\x22']?\s*[:=]\s*[\x22']?main\b)",
                "nhánh bảo vệ main",
            ),
            (r"(?i)\bbak_pinedrama\b", "thư mục sao lưu bị khóa bak_pinedrama"),
            (
                r"(?i)\b(format|diskpart|regedit|bcdedit)\b",
                "lệnh quản trị phá hủy hệ thống",
            ),
            (r"(?i)\brm\s+-rf\s+/(\s|$|\*)", "lệnh xóa gốc rm -rf /"),
        ];

        let red_rules = patterns
            .into_iter()
            .map(|(pat, label)| {
                (
                    Regex::new(pat).expect("valid static red-tier safety regex"),
                    label,
                )
            })
            .collect();

        Self { red_rules }
    }

    pub fn check_red_text(&self, text: &str) -> Option<String> {
        if text.is_empty() {
            return None;
        }
        for (regex, label) in &self.red_rules {
            if regex.is_match(text) {
                return Some(format!("Chặn cứng (Đỏ): chạm tới {label}."));
            }
        }
        None
    }

    fn scan_value_for_red(&self, value: &Value) -> Option<String> {
        match value {
            Value::String(s) => self.check_red_text(s),
            Value::Array(items) => {
                for item in items {
                    if let Some(hit) = self.scan_value_for_red(item) {
                        return Some(hit);
                    }
                }
                None
            }
            Value::Object(map) => {
                for (k, v) in map {
                    if let Some(hit) = self.check_red_text(k) {
                        return Some(hit);
                    }
                    if let Some(hit) = self.scan_value_for_red(v) {
                        return Some(hit);
                    }
                }
                None
            }
            _ => None,
        }
    }

    pub fn evaluate(&self, call: &ToolCall, def: &ToolDefinition) -> SafetyDecision {
        self.evaluate_with_policy(call, def, &SafetyPolicy::default())
    }

    pub fn evaluate_with_policy(
        &self,
        call: &ToolCall,
        def: &ToolDefinition,
        policy: &SafetyPolicy,
    ) -> SafetyDecision {
        // 1. Red tier check across individual strings and serialized JSON.
        if let Some(reason) = self.scan_value_for_red(&call.arguments) {
            return SafetyDecision {
                tier: RiskTier::Red,
                requires_confirm: false,
                blocked: true,
                reason,
                requires_vram_release: false,
            };
        }
        if let Ok(serialized) = serde_json::to_string(&call.arguments) {
            if let Some(reason) = self.check_red_text(&serialized) {
                return SafetyDecision {
                    tier: RiskTier::Red,
                    requires_confirm: false,
                    blocked: true,
                    reason,
                    requires_vram_release: false,
                };
            }
        }

        // Special Red lock: Windows-MCP Shell / PowerShell / CMD / Registry
        if call.name == "windows_mcp_action" {
            let win_tool = call
                .arguments
                .get("tool_name")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            if is_windows_shell_or_registry_tool(win_tool) && !policy.allow_windows_shell_registry {
                return SafetyDecision {
                    tier: RiskTier::Red,
                    requires_confirm: false,
                    blocked: true,
                    reason: format!(
                        "Chặn cứng (Đỏ): nhóm Windows-MCP `{win_tool}` (Shell/PowerShell/CMD/Registry) đang bị khóa mặc định. Bật công tắc trong Hệ thống & MCP nếu cần dùng (sẽ vẫn hỏi duyệt Vàng)."
                    ),
                    requires_vram_release: false,
                };
            }
        }

        if call.name == "workspace_code" {
            let path = call
                .arguments
                .get("path")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let content = call
                .arguments
                .get("content")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            if let Some(reason) = self
                .check_red_text(path)
                .or_else(|| self.check_red_text(content))
            {
                return SafetyDecision {
                    tier: RiskTier::Red,
                    requires_confirm: false,
                    blocked: true,
                    reason,
                    requires_vram_release: false,
                };
            }
        }

        // 2. Yellow tier (pending_confirm)
        let yellow_reason: Option<String> = match call.name.as_str() {
            "timeline_render" => {
                let out = call
                    .arguments
                    .get("output_path")
                    .and_then(|v| v.as_str())
                    .unwrap_or("(unknown)");
                Some(format!(
                    "Xuất video `timeline_render` ra `{out}` cần xác nhận."
                ))
            }
            "prompt_to_video" => {
                let preset = call
                    .arguments
                    .get("preset")
                    .and_then(|v| v.as_str())
                    .unwrap_or("proxy_preview");
                if preset == "master_nvenc_1080p" || preset == "master_nvenc_4k" {
                    let out = call
                        .arguments
                        .get("output_path")
                        .and_then(|v| v.as_str())
                        .unwrap_or("(unknown)");
                    Some(format!(
                        "Xuất video AI chất lượng cao `prompt_to_video` ({preset}) ra `{out}` cần xác nhận."
                    ))
                } else {
                    None
                }
            }
            "windows_mcp_action" => {
                let win_tool = call
                    .arguments
                    .get("tool_name")
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                if is_windows_shell_or_registry_tool(win_tool) {
                    Some(format!(
                        "Lệnh Windows-MCP nhạy cảm `{win_tool}` (Shell/Registry) cần xác nhận trước khi thực thi."
                    ))
                } else {
                    None
                }
            }
            "workspace_code" => {
                let action = call
                    .arguments
                    .get("action")
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                if action == "patch" {
                    let target = call
                        .arguments
                        .get("path")
                        .and_then(|v| v.as_str())
                        .unwrap_or("(unknown)");
                    Some(format!(
                        "Ghi đè/vá tệp `{target}` bằng `workspace_code(patch)` cần xác nhận."
                    ))
                } else {
                    None
                }
            }
            "craft_mcp_control" => {
                let method = call
                    .arguments
                    .get("mcp_method")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();
                if method.contains("export")
                    || method.contains("overwrite")
                    || method.contains("delete")
                {
                    Some(format!(
                        "Thao tác `craft_mcp_control` (`{method}`) có ghi/xóa/xuất tệp cần xác nhận."
                    ))
                } else {
                    None
                }
            }
            _ => None,
        };

        if let Some(reason) = yellow_reason {
            return SafetyDecision {
                tier: RiskTier::Yellow,
                requires_confirm: true,
                blocked: false,
                reason,
                requires_vram_release: def.requires_vram_release,
            };
        }

        // 3. Green tier
        SafetyDecision {
            tier: RiskTier::Green,
            requires_confirm: false,
            blocked: false,
            reason: format!("Tầng Xanh: tự động thực thi `{}`.", call.name),
            requires_vram_release: def.requires_vram_release,
        }
    }
}
