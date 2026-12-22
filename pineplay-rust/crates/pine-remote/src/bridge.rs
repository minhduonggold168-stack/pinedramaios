use std::time::Duration;

use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use thiserror::Error;

pub const DEFAULT_BRIDGE_BASE_URL: &str = "https://pineplay-bridge.minhduonggold168.workers.dev";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BridgeConfig {
    pub base_url: String,
    pub bearer_token: Option<String>,
    pub enabled: bool,
}

impl Default for BridgeConfig {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_BRIDGE_BASE_URL.to_string(),
            bearer_token: None,
            enabled: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IceServer {
    pub urls: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub username: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credential: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IceServersResponse {
    pub ok: bool,
    #[serde(rename = "iceServers")]
    pub ice_servers: Vec<IceServer>,
    #[serde(default)]
    pub turn_configured: bool,
    #[serde(default)]
    pub provider: String,
    #[serde(default)]
    pub ttl_sec: u64,
}

impl IceServersResponse {
    pub fn default_stun() -> Self {
        Self {
            ok: true,
            ice_servers: vec![
                IceServer {
                    urls: Value::String("stun:stun.cloudflare.com:3478".into()),
                    username: None,
                    credential: None,
                },
                IceServer {
                    urls: Value::String("stun:stun.l.google.com:19302".into()),
                    username: None,
                    credential: None,
                },
            ],
            turn_configured: false,
            provider: "stun_fallback".into(),
            ttl_sec: 300,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RemoteCommandRecord {
    pub command_id: String,
    #[serde(default)]
    pub schema_version: u32,
    #[serde(default)]
    pub source_device: String,
    pub action: String,
    #[serde(default)]
    pub args: Value,
    #[serde(default)]
    pub risk_tier: String,
    #[serde(default)]
    pub requires_confirm: bool,
    #[serde(default)]
    pub status: String,
    #[serde(default)]
    pub result_text: Option<String>,
    #[serde(default)]
    pub user_text: String,
    #[serde(default)]
    pub confirm_details: String,
    #[serde(default)]
    pub created_at: String,
    #[serde(default)]
    pub updated_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RemoteAckPayload {
    pub command_id: String,
    pub source_device: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub approved: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub risk_tier: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub requires_confirm: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result_text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub confirm_details: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resolved_action: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RemoteSignalPayload {
    pub session_id: String,
    pub sender: String,
    pub target: String,
    /// One of: offer, answer, ice, request_offer, hangup, pc_ready
    pub kind: String,
    pub payload: Value,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RemoteSignalRecord {
    pub signal_id: String,
    pub session_id: String,
    pub sender: String,
    pub target: String,
    pub kind: String,
    pub payload: Value,
    pub expires_at: u64,
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceStatusPayload {
    pub schema_version: u32,
    pub source_device: String,
    pub hw_tier: String,
    pub model_version: String,
    pub status_label: String,
    pub free_ram_mb: Option<u64>,
    pub total_ram_mb: Option<u64>,
    pub vram_total_mb: u64,
    pub has_router_model: bool,
}

#[derive(Debug, Error)]
pub enum BridgeError {
    #[error("Chưa đăng nhập phiên Google (G1) — thiếu Bearer token.")]
    MissingToken,
    #[error("Lỗi mạng tới pineplay-bridge: {0}")]
    Network(String),
    #[error("pineplay-bridge trả HTTP {status}: {body}")]
    Http { status: u16, body: String },
    #[error("Lỗi phân tích phản hồi JSON: {0}")]
    Parse(String),
}

#[derive(Clone)]
pub struct BridgeClient {
    config: BridgeConfig,
    http: Client,
}

impl BridgeClient {
    pub fn new(config: BridgeConfig) -> Self {
        let http = Client::builder()
            .timeout(Duration::from_secs(15))
            .build()
            .unwrap_or_else(|_| Client::new());
        Self { config, http }
    }

    pub fn base_url(&self) -> &str {
        self.config.base_url.trim_end_matches('/')
    }

    pub fn auth_header_value(&self) -> Result<String, BridgeError> {
        let token = self
            .config
            .bearer_token
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or(BridgeError::MissingToken)?;
        Ok(format!("Bearer {token}"))
    }

    pub async fn fetch_ice_servers(&self) -> IceServersResponse {
        let Ok(auth) = self.auth_header_value() else {
            return IceServersResponse::default_stun();
        };
        let url = format!("{}/api/remote/ice-servers", self.base_url());
        match self.http.get(&url).header("Authorization", auth).send().await {
            Ok(resp) if resp.status().is_success() => resp
                .json::<IceServersResponse>()
                .await
                .unwrap_or_else(|_| IceServersResponse::default_stun()),
            _ => IceServersResponse::default_stun(),
        }
    }

    pub async fn fetch_pending_commands(&self) -> Result<Vec<RemoteCommandRecord>, BridgeError> {
        let auth = self.auth_header_value()?;
        let url = format!("{}/api/remote/pending", self.base_url());
        let resp = self
            .http
            .get(&url)
            .header("Authorization", auth)
            .send()
            .await
            .map_err(|e| BridgeError::Network(e.to_string()))?;
        if !resp.status().is_success() {
            return Err(BridgeError::Http {
                status: resp.status().as_u16(),
                body: resp.text().await.unwrap_or_default(),
            });
        }
        let body: Value = resp
            .json()
            .await
            .map_err(|e| BridgeError::Parse(e.to_string()))?;
        let cmds = body
            .get("commands")
            .cloned()
            .unwrap_or_else(|| Value::Array(vec![]));
        serde_json::from_value(cmds).map_err(|e| BridgeError::Parse(e.to_string()))
    }

    pub async fn ack_command(
        &self,
        payload: &RemoteAckPayload,
    ) -> Result<RemoteCommandRecord, BridgeError> {
        let auth = self.auth_header_value()?;
        let url = format!("{}/api/remote/ack", self.base_url());
        let resp = self
            .http
            .post(&url)
            .header("Authorization", auth)
            .json(payload)
            .send()
            .await
            .map_err(|e| BridgeError::Network(e.to_string()))?;
        if !resp.status().is_success() {
            return Err(BridgeError::Http {
                status: resp.status().as_u16(),
                body: resp.text().await.unwrap_or_default(),
            });
        }
        let body: Value = resp
            .json()
            .await
            .map_err(|e| BridgeError::Parse(e.to_string()))?;
        let cmd = body.get("command").cloned().ok_or_else(|| {
            BridgeError::Parse("Thiếu trường `command` trong phản hồi ack".into())
        })?;
        serde_json::from_value(cmd).map_err(|e| BridgeError::Parse(e.to_string()))
    }

    pub async fn post_signal(&self, payload: &RemoteSignalPayload) -> Result<Value, BridgeError> {
        let auth = self.auth_header_value()?;
        let url = format!("{}/api/remote/signal", self.base_url());
        let resp = self
            .http
            .post(&url)
            .header("Authorization", auth)
            .json(payload)
            .send()
            .await
            .map_err(|e| BridgeError::Network(e.to_string()))?;
        if !resp.status().is_success() {
            return Err(BridgeError::Http {
                status: resp.status().as_u16(),
                body: resp.text().await.unwrap_or_default(),
            });
        }
        resp.json::<Value>()
            .await
            .map_err(|e| BridgeError::Parse(e.to_string()))
    }

    pub async fn poll_signals(
        &self,
        target: &str,
        session_id: &str,
        consume: bool,
    ) -> Result<Vec<RemoteSignalRecord>, BridgeError> {
        let auth = self.auth_header_value()?;
        let mut url = format!(
            "{}/api/remote/signal?target={target}&consume={}",
            self.base_url(),
            if consume { "1" } else { "0" }
        );
        if !session_id.is_empty() {
            url.push_str(&format!("&session_id={session_id}"));
        }
        let resp = self
            .http
            .get(&url)
            .header("Authorization", auth)
            .send()
            .await
            .map_err(|e| BridgeError::Network(e.to_string()))?;
        if !resp.status().is_success() {
            return Err(BridgeError::Http {
                status: resp.status().as_u16(),
                body: resp.text().await.unwrap_or_default(),
            });
        }
        let body: Value = resp
            .json()
            .await
            .map_err(|e| BridgeError::Parse(e.to_string()))?;
        let sigs = body
            .get("signals")
            .cloned()
            .unwrap_or_else(|| Value::Array(vec![]));
        serde_json::from_value(sigs).map_err(|e| BridgeError::Parse(e.to_string()))
    }

    pub async fn publish_device_status(
        &self,
        status: &DeviceStatusPayload,
    ) -> Result<(), BridgeError> {
        let auth = self.auth_header_value()?;
        let url = format!("{}/device/status", self.base_url());
        let resp = self
            .http
            .post(&url)
            .header("Authorization", auth)
            .json(status)
            .send()
            .await
            .map_err(|e| BridgeError::Network(e.to_string()))?;
        if !resp.status().is_success() {
            return Err(BridgeError::Http {
                status: resp.status().as_u16(),
                body: resp.text().await.unwrap_or_default(),
            });
        }
        Ok(())
    }
}
