use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use thiserror::Error;

pub const DEFAULT_OLLAMA_URL: &str = "http://127.0.0.1:11434";
pub const DEFAULT_MODEL_NAME: &str = "pinecore-9b-v2";
pub const MIN_COLD_TIMEOUT_SECS: u64 = 60;
pub const DEFAULT_NUM_CTX: u32 = 3072;
pub const DEFAULT_NUM_BATCH: u32 = 128;
pub const DEFAULT_SLIDING_WINDOW_TURNS: usize = 8;
pub const RETRY_SLIDING_WINDOW_TURNS: usize = 4;

fn default_num_batch() -> u32 {
    DEFAULT_NUM_BATCH
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OllamaConfig {
    pub base_url: String,
    pub model: String,
    pub timeout_secs: u64,
    pub temperature: f32,
    pub num_ctx: u32,
    #[serde(default = "default_num_batch")]
    pub num_batch: u32,
    /// Optional fallback switch; OFF by default for 100% local-first execution.
    pub cloud_advisor_enabled: bool,
}

impl Default for OllamaConfig {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_OLLAMA_URL.to_string(),
            model: DEFAULT_MODEL_NAME.to_string(),
            timeout_secs: 90,
            temperature: 0.2,
            num_ctx: DEFAULT_NUM_CTX,
            num_batch: DEFAULT_NUM_BATCH,
            cloud_advisor_enabled: false,
        }
    }
}

impl OllamaConfig {
    pub fn effective_timeout(&self) -> Duration {
        Duration::from_secs(self.timeout_secs.max(MIN_COLD_TIMEOUT_SECS))
    }

    pub fn build_chat_payload(&self, messages: &[ChatMessage]) -> Value {
        json!({
            "model": self.model,
            "messages": messages,
            "stream": false,
            "options": {
                "temperature": self.temperature,
                "num_ctx": self.num_ctx,
                "num_batch": if self.num_batch == 0 { DEFAULT_NUM_BATCH } else { self.num_batch }
            }
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatMessage {
    pub role: String,
    pub content: String,
}

impl ChatMessage {
    pub fn system(content: impl Into<String>) -> Self {
        Self {
            role: "system".to_string(),
            content: content.into(),
        }
    }

    pub fn user(content: impl Into<String>) -> Self {
        Self {
            role: "user".to_string(),
            content: content.into(),
        }
    }

    pub fn assistant(content: impl Into<String>) -> Self {
        Self {
            role: "assistant".to_string(),
            content: content.into(),
        }
    }

    pub fn tool(content: impl Into<String>) -> Self {
        Self {
            role: "tool".to_string(),
            content: content.into(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OllamaHealth {
    pub reachable: bool,
    pub model_loaded: bool,
    pub target_model: String,
    pub available_models: Vec<String>,
    pub flash_attention_env: Option<String>,
    pub message: String,
}

#[derive(Debug, Error)]
pub enum LlmError {
    #[error("Không kết nối được Ollama: {0}")]
    Connection(String),
    #[error("Ollama trả lỗi HTTP {status}: {body}")]
    Http { status: u16, body: String },
    #[error("Phản hồi Ollama không hợp lệ: {0}")]
    Parse(String),
}

pub fn is_vram_oom_error(err: &LlmError) -> bool {
    let raw = match err {
        LlmError::Http { body, .. } => body.as_str(),
        LlmError::Connection(s) | LlmError::Parse(s) => s.as_str(),
    };
    let lower = raw.to_ascii_lowercase();
    lower.contains("bad_alloc") || lower.contains("ggml_assert")
}

/// Keeps all system messages at the front and retains at most the last `max_turns` non-system messages.
pub fn apply_sliding_window(messages: &[ChatMessage], max_turns: usize) -> Vec<ChatMessage> {
    let mut system_msgs = Vec::new();
    let mut conv_msgs = Vec::new();
    for m in messages {
        if m.role == "system" {
            system_msgs.push(m.clone());
        } else {
            conv_msgs.push(m.clone());
        }
    }
    let keep = max_turns.max(1);
    let skip = conv_msgs.len().saturating_sub(keep);
    system_msgs.extend(conv_msgs.into_iter().skip(skip));
    system_msgs
}

pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

pub trait LlmBackend: Send + Sync {
    fn chat<'a>(&'a self, messages: &'a [ChatMessage]) -> BoxFuture<'a, Result<String, LlmError>>;
    fn unload_ram<'a>(&'a self) -> BoxFuture<'a, Result<(), LlmError>>;
}

#[derive(Clone)]
pub struct OllamaClient {
    config: OllamaConfig,
    client: Client,
}

impl OllamaClient {
    pub fn new(config: OllamaConfig) -> Self {
        let client = Client::builder()
            .timeout(config.effective_timeout())
            .build()
            .unwrap_or_else(|_| Client::new());
        Self { config, client }
    }

    pub fn config(&self) -> &OllamaConfig {
        &self.config
    }

    pub async fn health_check(&self) -> OllamaHealth {
        let base = self.config.base_url.trim_end_matches('/');
        let url = format!("{base}/api/tags");
        let flash_env = std::env::var("OLLAMA_FLASH_ATTENTION").ok();

        match self.client.get(&url).send().await {
            Ok(resp) if resp.status().is_success() => {
                let json: Value = resp.json().await.unwrap_or_default();
                let models: Vec<String> = json
                    .get("models")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|m| m.get("name").and_then(|n| n.as_str()).map(String::from))
                            .collect()
                    })
                    .unwrap_or_default();
                let target = self.config.model.clone();
                let loaded = models.iter().any(|m| {
                    m == &target
                        || m.strip_suffix(":latest").unwrap_or(m)
                            == target.strip_suffix(":latest").unwrap_or(&target)
                });
                OllamaHealth {
                    reachable: true,
                    model_loaded: loaded,
                    target_model: target.clone(),
                    available_models: models,
                    flash_attention_env: flash_env,
                    message: if loaded {
                        format!("Ollama sẵn sàng với mô hình `{target}`.")
                    } else {
                        format!("Ollama đang chạy nhưng chưa thấy mô hình `{target}`.")
                    },
                }
            }
            Ok(resp) => OllamaHealth {
                reachable: false,
                model_loaded: false,
                target_model: self.config.model.clone(),
                available_models: vec![],
                flash_attention_env: flash_env,
                message: format!("Ollama trả HTTP {}.", resp.status()),
            },
            Err(e) => OllamaHealth {
                reachable: false,
                model_loaded: false,
                target_model: self.config.model.clone(),
                available_models: vec![],
                flash_attention_env: flash_env,
                message: format!("Chưa kết nối được Ollama tại {}: {e}", self.config.base_url),
            },
        }
    }
}

impl LlmBackend for OllamaClient {
    fn chat<'a>(&'a self, messages: &'a [ChatMessage]) -> BoxFuture<'a, Result<String, LlmError>> {
        Box::pin(async move {
            let base = self.config.base_url.trim_end_matches('/');
            let url = format!("{base}/api/chat");
            let payload = self.config.build_chat_payload(messages);

            let resp = self
                .client
                .post(&url)
                .json(&payload)
                .send()
                .await
                .map_err(|e| LlmError::Connection(format!("{url}: {e}")))?;

            if !resp.status().is_success() {
                let status = resp.status().as_u16();
                let body = resp.text().await.unwrap_or_default();
                return Err(LlmError::Http { status, body });
            }

            let body: Value = resp
                .json()
                .await
                .map_err(|e| LlmError::Parse(e.to_string()))?;
            let content = body
                .get("message")
                .and_then(|m| m.get("content"))
                .and_then(|c| c.as_str())
                .ok_or_else(|| LlmError::Parse("Thiếu trường message.content".into()))?;
            Ok(content.to_string())
        })
    }

    fn unload_ram<'a>(&'a self) -> BoxFuture<'a, Result<(), LlmError>> {
        Box::pin(async move {
            let base = self.config.base_url.trim_end_matches('/');
            let url = format!("{base}/api/generate");
            let payload = json!({
                "model": self.config.model,
                "keep_alive": 0
            });
            let resp = self
                .client
                .post(&url)
                .json(&payload)
                .send()
                .await
                .map_err(|e| LlmError::Connection(format!("{url}: {e}")))?;
            if !resp.status().is_success() {
                let status = resp.status().as_u16();
                let body = resp.text().await.unwrap_or_default();
                return Err(LlmError::Http { status, body });
            }
            Ok(())
        })
    }
}
