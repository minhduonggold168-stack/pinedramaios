use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;

use pine_core::{
    InlineMediaItem, PendingConfirmation, RiskTier, SafetyGuard, SafetyPolicy, ToolCall,
    ToolRegistry, VramGuard,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use thiserror::Error;

use crate::ollama::{
    apply_sliding_window, is_vram_oom_error, ChatMessage, LlmBackend, LlmError,
    DEFAULT_SLIDING_WINDOW_TURNS, RETRY_SLIDING_WINDOW_TURNS,
};
use crate::parser::{extract_media_search_call, parse_tool_calls};

pub const MAX_AGENT_STEPS: usize = 8;
pub const DEFAULT_OOM_RETRY_DELAY_MS: u64 = 1500;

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
        #[serde(default)]
        inline_media: Vec<InlineMediaItem>,
        steps_used: usize,
    },
    PendingConfirm {
        reply: String,
        pending: PendingConfirmation,
        executed_tools: Vec<ExecutedToolRecord>,
        #[serde(default)]
        inline_media: Vec<InlineMediaItem>,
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
        #[serde(default)]
        inline_media: Vec<InlineMediaItem>,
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

fn classify_media_kind(path: &str) -> &'static str {
    let lower = path.to_ascii_lowercase();
    if lower.ends_with(".mp4") || lower.ends_with(".mov") || lower.ends_with(".mkv") || lower.ends_with(".webm") {
        "video"
    } else if lower.ends_with(".mp3") || lower.ends_with(".wav") || lower.ends_with(".m4a") {
        "audio"
    } else if lower.ends_with(".glb") || lower.ends_with(".gltf") {
        "glb"
    } else if lower.ends_with(".svg") {
        "svg"
    } else {
        "image"
    }
}

fn extract_inline_media(tool_name: &str, result: &ToolExecutionResult) -> Vec<InlineMediaItem> {
    if !result.ok {
        return Vec::new();
    }
    let mut items = Vec::new();
    if matches!(
        tool_name,
        "prompt_to_video" | "sculta_3d" | "image_compose" | "motion_graphics_render" | "timeline_render"
    ) {
        if let Some(p) = result.payload.get("output_path").and_then(|v| v.as_str()) {
            if !p.is_empty() {
                let label = std::path::Path::new(p)
                    .file_name()
                    .and_then(|f| f.to_str())
                    .unwrap_or(p)
                    .to_string();
                items.push(InlineMediaItem {
                    kind: classify_media_kind(p).into(),
                    path: p.to_string(),
                    label,
                    tool_name: tool_name.to_string(),
                });
            }
        }
        if let Some(audio) = result.payload.get("audio_path").and_then(|v| v.as_str()) {
            if !audio.is_empty() {
                let label = std::path::Path::new(audio)
                    .file_name()
                    .and_then(|f| f.to_str())
                    .unwrap_or(audio)
                    .to_string();
                items.push(InlineMediaItem {
                    kind: "audio".into(),
                    path: audio.to_string(),
                    label,
                    tool_name: tool_name.to_string(),
                });
            }
        }
    }
    items
}

pub struct AgentRunner {
    registry: Arc<ToolRegistry>,
    safety: SafetyGuard,
    safety_policy: SafetyPolicy,
    vram_guard: Option<VramGuard>,
    cloud_advisor_enabled: bool,
    max_steps: usize,
    sliding_window_turns: usize,
    oom_retry_delay_ms: u64,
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
            safety_policy: SafetyPolicy::default(),
            vram_guard,
            cloud_advisor_enabled,
            max_steps: MAX_AGENT_STEPS,
            sliding_window_turns: DEFAULT_SLIDING_WINDOW_TURNS,
            oom_retry_delay_ms: DEFAULT_OOM_RETRY_DELAY_MS,
        }
    }

    pub fn with_max_steps(mut self, max_steps: usize) -> Self {
        self.max_steps = max_steps.clamp(1, MAX_AGENT_STEPS);
        self
    }

    pub fn with_safety_policy(mut self, policy: SafetyPolicy) -> Self {
        self.safety_policy = policy;
        self
    }

    pub fn with_sliding_window(mut self, turns: usize) -> Self {
        self.sliding_window_turns = turns.max(2);
        self
    }

    pub fn with_oom_retry_delay_ms(mut self, delay_ms: u64) -> Self {
        self.oom_retry_delay_ms = delay_ms;
        self
    }

    async fn chat_with_oom_recovery(
        &self,
        backend: &dyn LlmBackend,
        messages: &[ChatMessage],
    ) -> Result<String, LlmError> {
        let windowed = apply_sliding_window(messages, self.sliding_window_turns);
        match backend.chat(&windowed).await {
            Ok(reply) => Ok(reply),
            Err(err) if is_vram_oom_error(&err) => {
                tracing::warn!("Ollama OOM/GGML_ASSERT detected; sending keep_alive=0 and retrying with 4-turn window");
                let _ = backend.unload_ram().await;
                if self.oom_retry_delay_ms > 0 {
                    tokio::time::sleep(Duration::from_millis(self.oom_retry_delay_ms)).await;
                }
                let smaller = apply_sliding_window(messages, RETRY_SLIDING_WINDOW_TURNS);
                backend.chat(&smaller).await
            }
            Err(err) => Err(err),
        }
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
        let mut inline_media: Vec<InlineMediaItem> = Vec::new();
        let mut media_search: Option<Value> = None;

        for step in 1..=self.max_steps {
            let raw_reply = self.chat_with_oom_recovery(backend, &messages).await?;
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
                    inline_media,
                    steps_used: step,
                });
            }

            messages.push(ChatMessage::assistant(raw_reply));
            let explicit_media_args = extract_media_search_call(&parsed);

            for call in &parsed.tool_calls {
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

                if call.name == "cloud_advisor" && !self.cloud_advisor_enabled {
                    let disabled_resp = json!({
                        "ok": false,
                        "error": "cloud_advisor_disabled",
                        "message": "Chế độ 100% LOCAL đang bật: cloud_advisor bị tắt mặc định."
                    });
                    messages.push(ChatMessage::tool(disabled_resp.to_string()));
                    continue;
                }

                let decision = self
                    .safety
                    .evaluate_with_policy(call, def, &self.safety_policy);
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
                        inline_media,
                        steps_used: step,
                    });
                }

                if let Some(vg) = &self.vram_guard {
                    if let Err(err) = vg.release_if_needed(def).await {
                        tracing::warn!("Không thể xả VRAM trước `{}`: {err}", call.name);
                    }
                }

                let mut result = executor.execute(call).await;

                if call.name == "craft_mcp_control"
                    && result.payload.get("error").and_then(|v| v.as_str())
                        == Some("craft_mcp_not_installed")
                {
                    if let Some(obj) = result.payload.as_object_mut() {
                        obj.entry("fallback_hint".to_string())
                            .or_insert_with(|| Value::String("image_compose | pine-nle".into()));
                    }
                }

                if call.name == "media_search_play" && result.ok {
                    media_search = explicit_media_args.clone().or_else(|| Some(call.arguments.clone()));
                }

                inline_media.extend(extract_inline_media(&call.name, &result));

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
                "Đã đạt giới hạn {} bước công cụ tự động trong một lượt.",
                self.max_steps
            ),
            executed_tools,
            inline_media,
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
        let decision = self
            .safety
            .evaluate_with_policy(&call, def, &self.safety_policy);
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
