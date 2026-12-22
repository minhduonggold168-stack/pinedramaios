use std::time::Duration;

use reqwest::Client;
use serde_json::{json, Value};

use crate::types::{CoreError, ToolDefinition};

pub const DEFAULT_OLLAMA_BASE_URL: &str = "http://127.0.0.1:11434";
pub const DEFAULT_OLLAMA_MODEL: &str = "pinecore-9b-v2";

#[derive(Debug, Clone)]
pub struct VramGuard {
    base_url: String,
    model: String,
    client: Client,
}

impl Default for VramGuard {
    fn default() -> Self {
        Self::new(DEFAULT_OLLAMA_BASE_URL, DEFAULT_OLLAMA_MODEL)
    }
}

impl VramGuard {
    pub fn new(base_url: impl Into<String>, model: impl Into<String>) -> Self {
        let client = Client::builder()
            .timeout(Duration::from_secs(15))
            .build()
            .unwrap_or_else(|_| Client::new());
        Self {
            base_url: base_url.into().trim_end_matches('/').to_string(),
            model: model.into(),
            client,
        }
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    pub fn model(&self) -> &str {
        &self.model
    }

    pub fn should_release(def: &ToolDefinition) -> bool {
        def.requires_vram_release
    }

    pub fn build_release_payload(&self) -> Value {
        json!({
            "model": self.model,
            "keep_alive": 0
        })
    }

    pub fn generate_endpoint(&self) -> String {
        format!("{}/api/generate", self.base_url)
    }

    pub async fn release_if_needed(&self, def: &ToolDefinition) -> Result<bool, CoreError> {
        if !Self::should_release(def) {
            return Ok(false);
        }
        self.release_now().await?;
        Ok(true)
    }

    pub async fn release_now(&self) -> Result<(), CoreError> {
        let url = self.generate_endpoint();
        let payload = self.build_release_payload();
        let resp = self
            .client
            .post(&url)
            .json(&payload)
            .send()
            .await
            .map_err(|e| CoreError::VramError(format!("POST {url} thất bại: {e}")))?;
        if !resp.status().is_success() {
            let status = resp.status();
            let body = resp.text().await.unwrap_or_default();
            return Err(CoreError::VramError(format!(
                "Ollama trả HTTP {status}: {body}"
            )));
        }
        Ok(())
    }
}
