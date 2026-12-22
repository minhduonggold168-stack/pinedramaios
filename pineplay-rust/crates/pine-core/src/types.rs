use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use thiserror::Error;
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolDefinition {
    pub name: String,
    pub category: String,
    pub tier: String,
    #[serde(default)]
    pub requires_vram_release: bool,
    pub description: String,
    pub parameters: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ToolCall {
    pub name: String,
    #[serde(default = "default_object")]
    pub arguments: Value,
}

fn default_object() -> Value {
    Value::Object(serde_json::Map::new())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RiskTier {
    Green,
    Yellow,
    Red,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SafetyDecision {
    pub tier: RiskTier,
    pub requires_confirm: bool,
    pub blocked: bool,
    pub reason: String,
    pub requires_vram_release: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingConfirmation {
    pub id: String,
    pub tool_name: String,
    pub arguments: Value,
    pub summary: String,
    pub risk_tier: RiskTier,
    pub created_at: DateTime<Utc>,
}

impl PendingConfirmation {
    pub fn new(tool_name: String, arguments: Value, summary: String, risk_tier: RiskTier) -> Self {
        Self {
            id: format!("pcmd_{}", Uuid::new_v4().simple()),
            tool_name,
            arguments,
            summary,
            risk_tier,
            created_at: Utc::now(),
        }
    }
}

#[derive(Debug, Error)]
pub enum CoreError {
    #[error("Không thể nạp schema công cụ: {0}")]
    SchemaLoad(String),
    #[error("Công cụ không tồn tại trong registry: {0}")]
    UnknownTool(String),
    #[error("Tham số công cụ `{tool}` không hợp lệ theo JSON Schema: {details}")]
    ValidationFailed { tool: String, details: String },
    #[error("Lệnh bị chặn cứng ở tầng Đỏ: {0}")]
    BlockedRed(String),
    #[error("Lỗi giải phóng VRAM Ollama: {0}")]
    VramError(String),
}
