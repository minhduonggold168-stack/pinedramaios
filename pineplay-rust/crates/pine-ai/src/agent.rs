use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use pine_core::{
    PendingConfirmation, RiskTier, SafetyGuard, ToolCall, ToolRegistry, VramGuard,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use thiserror::Error;

use crate::ollama::{ChatMessage, LlmBackend, LlmError};
use crate::parser::{extract_media_search_call, parse_tool_calls};

pub const MAX_AGENT_STEPS: usize = 8;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolExecutionResult {
    pub ok: bool,
    pub exit_code: Option<i32>,
    pub payload: Value,
}

impl ToolExecutionResult {
    pub fn ok(payload: Value) -> Self {
        Self {
            ok: true,
            exit_code: Some(0),
            payload,
        }
    }

    pub fn err(exit_code: Option<i32>, payload: Value) -> Self {
        Self {
            ok: false,
            exit_code,
            payload,
        }
    }
}

pub type ExecFuture<'a> = Pin<Box<dyn Future<Output = ToolExecutionResult> + Send + 'a>>;

pub trait ToolExecutor: Send + Sync {
    fn execute<'a>(&'a self, call: &'a ToolCall) -> ExecFuture<'a>;
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ExecutedToolRecord {
    pub tool_name: String,
    pub arguments: Value,
    pub result: ToolExecutionResult,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum AgentOutcome {
    Completed {
        reply: String,
        media_search: Option<Value>,
        executed_tools: Vec<ExecutedToolRecord>,
        steps_used: usize,
    },
    PendingConfirm {
        reply: String,
        pending: PendingConfirmation,
        executed_tools: Vec<ExecutedToolRecord>,
        steps_used: usize,
    },
    Blocked {
        reply: String,
        reason: String,
        tool_name: String,
        steps_used: usize,
    },
    MaxStepsReached {
        reply: String,
        executed_tools: Vec<ExecutedToolRecord>,
        steps_used: usize,
    },
}

#[derive(Debug, Error)]
pub enum AgentError {
    #[error("Lỗi mô hình LLM: {0}")]
    Llm(#[from] LlmError),
    #[error("Lỗi lõi PineCore: {0}")]
    Core(#[from] pine_core::CoreError),
}

pub struct AgentRunner {
    registry: Arc<ToolRegistry>,
    safety: SafetyGuard,
    vram_guard: Option<VramGuard>,
    cloud_advisor_enabled: bool,
    max_steps: usize,
}

impl AgentRunner {
    pub fn new(
        registry: Arc<ToolRegistry>,
        vram_guard: Option<VramGuard>,
        cloud_advisor_enabled: bool,
    ) -> Self {
        Self {
            registry,
            safety: SafetyGuard::new(),
            vram_guard,
            cloud_advisor_enabled,
            max_steps: MAX_AGENT_STEPS,
        }
    }

    pub fn with_max_steps(mut self, max_steps: usize) -> Self {
        self.max_steps = max_steps.clamp(1, MAX_AGENT_STEPS);
        self
    }

    pub async fn run_turn(
        &self,
        backend: &dyn LlmBackend,
        executor: &dyn ToolExecutor,
        history: &[ChatMessage],
        user_text: &str,
    ) -> Result<AgentOutcome, AgentError> {
        let mut messages = Vec::with_capacity(history.len() + 2);
        if !history.iter().any(|m| m.role == "system") {
            messages.push(ChatMessage::system(ToolRegistry::default_system_prompt()));
        }
        messages.extend_from_slice(history);
        messages.push(ChatMessage::user(user_text));

        let mut executed_tools: Vec<ExecutedToolRecord> = Vec::new();
        let mut media_search: Option<Value> = None;

        for step in 1..=self.max_steps {
            let raw_reply = backend.chat(&messages).await?;
            let parsed = parse_tool_calls(&raw_reply);

            if parsed.tool_calls.is_empty() {
                if !parsed.parse_errors.is_empty() {
                    let err_payload = json!({
                        "ok": false,
                        "error": "invalid_tool_call_json",
                        "details": parsed.parse_errors
                    });
                    messages.push(ChatMessage::assistant(raw_reply));
                    messages.push(ChatMessage::tool(err_payload.to_string()));
                    continue;
                }
                return Ok(AgentOutcome::Completed {
                    reply: parsed.visible_text,
                    media_search,
                    executed_tools,
                    steps_used: step,
                });
            }

            messages.push(ChatMessage::assistant(raw_reply));
            let explicit_media_args = extract_media_search_call(&parsed);

            for call in &parsed.tool_calls {
                // 1. Validate against JSON Schema registry (14 tools)
                let def = match self.registry.validate_call(call) {
                    Ok(def) => def,
                    Err(err) => {
                        let tool_resp = json!({
                            "ok": false,
                            "error": "schema_validation_failed",
                            "tool": call.name,
                            "message": err.to_string()
                        });
                        messages.push(ChatMessage::tool(tool_resp.to_string()));
                        continue;
                    }
                };

                // 2. Enforce local-first policy on cloud_advisor
                if call.name == "cloud_advisor" && !self.cloud_advisor_enabled {
                    let disabled_resp = json!({
                        "ok": false,
                        "error": "cloud_advisor_disabled",
                        "message": "Chế độ 100% LOCAL đang bật: cloud_advisor bị tắt mặc định. Hãy trả lời hoặc dùng công cụ cục bộ (image_compose, sculta_3d, pine-nle)."
                    });
                    messages.push(ChatMessage::tool(disabled_resp.to_string()));
                    continue;
                }

                // 3. Evaluate 3-tier SafetyGuard
                let decision = self.safety.evaluate(call, def);
                if decision.blocked || decision.tier == RiskTier::Red {
                    return Ok(AgentOutcome::Blocked {
                        reply: format!("⛔ {}", decision.reason),
                        reason: decision.reason,
                        tool_name: call.name.clone(),
                        steps_used: step,
                    });
                }

                if decision.requires_confirm || decision.tier == RiskTier::Yellow {
                    let pending = PendingConfirmation::new(
                        call.name.clone(),
                        call.arguments.clone(),
                        decision.reason.clone(),
                        RiskTier::Yellow,
                    );
                    let reply = if parsed.visible_text.is_empty() {
                        format!(
                            "Cần bạn xác nhận trước khi thực hiện `{}`:\n{}",
                            call.name, decision.reason
                        )
                    } else {
                        parsed.visible_text.clone()
                    };
                    return Ok(AgentOutcome::PendingConfirm {
                        reply,
                        pending,
                        executed_tools,
                        steps_used: step,
                    });
                }

                // 4. Release VRAM strictly when requires_vram_release == true
                if let Some(vg) = &self.vram_guard {
                    if let Err(err) = vg.release_if_needed(def).await {
                        tracing::warn!("Không thể xả VRAM trước `{}`: {err}", call.name);
                    }
                }

                // 5. Execute Green-tier tool
                let mut result = executor.execute(call).await;

                // Ensure craft_mcp_not_installed always carries explicit fallback hint
                if call.name == "craft_mcp_control"
                    && result.payload.get("error").and_then(|v| v.as_str())
                        == Some("craft_mcp_not_installed")
                {
                    if let Some(obj) = result.payload.as_object_mut() {
                        obj.entry("fallback_hint".to_string())
                            .or_insert_with(|| Value::String("image_compose | pine-nle".into()));
                    }
                }

                // Record explicit media_search_play only when executed cleanly
                if call.name == "media_search_play" && result.ok {
                    media_search = explicit_media_args.clone().or_else(|| Some(call.arguments.clone()));
                }

                // If sculta_3d returns exit code 3 (--strict critique), pass exact JSON back for self-repair
                let tool_response_payload = if call.name == "sculta_3d" && result.exit_code == Some(3) {
                    json!({
                        "ok": false,
                        "exit_code": 3,
                        "tool": "sculta_3d",
                        "self_repair_required": true,
                        "critique": result.payload
                    })
                } else {
                    result.payload.clone()
                };

                executed_tools.push(ExecutedToolRecord {
                    tool_name: call.name.clone(),
                    arguments: call.arguments.clone(),
                    result,
                });
                messages.push(ChatMessage::tool(tool_response_payload.to_string()));
            }
        }

        Ok(AgentOutcome::MaxStepsReached {
            reply: format!(
                "Đã đạt giới hạn {} bước công cụ tự động trong một lượt. Hãy kiểm tra kết quả trung gian và thử tiếp.",
                self.max_steps
            ),
            executed_tools,
            steps_used: self.max_steps,
        })
    }

    pub async fn execute_approved(
        &self,
        pending: &PendingConfirmation,
        executor: &dyn ToolExecutor,
    ) -> Result<ToolExecutionResult, AgentError> {
        let call = ToolCall {
            name: pending.tool_name.clone(),
            arguments: pending.arguments.clone(),
        };
        let def = self.registry.validate_call(&call)?;
        let decision = self.safety.evaluate(&call, def);
        if decision.blocked || decision.tier == RiskTier::Red {
            return Err(AgentError::Core(pine_core::CoreError::BlockedRed(
                decision.reason,
            )));
        }

        if let Some(vg) = &self.vram_guard {
            if let Err(err) = vg.release_if_needed(def).await {
                tracing::warn!("Không thể xả VRAM trước `{}`: {err}", call.name);
            }
        }

        Ok(executor.execute(&call).await)
    }
}
