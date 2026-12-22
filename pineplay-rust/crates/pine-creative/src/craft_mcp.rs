use std::path::Path;
use std::process::Stdio;
use std::time::Duration;

use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::Command;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum CraftApp {
    Photocraft,
    Filmcraft,
}

impl CraftApp {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Photocraft => "photocraft",
            Self::Filmcraft => "filmcraft",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CraftMcpConfig {
    pub enabled: bool,
    pub photocraft_bin: Option<String>,
    pub filmcraft_bin: Option<String>,
    pub photocraft_http_url: Option<String>,
    pub filmcraft_http_url: Option<String>,
    pub timeout_secs: u64,
}

impl Default for CraftMcpConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            photocraft_bin: None,
            filmcraft_bin: None,
            photocraft_http_url: None,
            filmcraft_http_url: None,
            timeout_secs: 30,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CraftMcpRequest {
    pub app: CraftApp,
    pub mcp_method: String,
    #[serde(default)]
    pub args: Value,
}

pub struct CraftMcpClient {
    config: CraftMcpConfig,
    http: Client,
}

impl CraftMcpClient {
    pub fn new(config: CraftMcpConfig) -> Self {
        let http = Client::builder()
            .timeout(Duration::from_secs(config.timeout_secs.max(5)))
            .build()
            .unwrap_or_else(|_| Client::new());
        Self { config, http }
    }

    pub fn not_installed_response(app: CraftApp) -> Value {
        json!({
            "ok": false,
            "error": "craft_mcp_not_installed",
            "app": app.as_str(),
            "fallback_hint": "image_compose | pine-nle",
            "message": format!(
                "{} (ArtCraft MCP) chưa được cài đặt hoặc chưa bật trong Cài đặt. Tự động dùng `image_compose` / `pine-nle` cục bộ.",
                app.as_str()
            )
        })
    }

    fn bin_for(&self, app: CraftApp) -> Option<&str> {
        let raw = match app {
            CraftApp::Photocraft => self.config.photocraft_bin.as_deref(),
            CraftApp::Filmcraft => self.config.filmcraft_bin.as_deref(),
        };
        raw.filter(|p| !p.trim().is_empty())
    }

    fn http_url_for(&self, app: CraftApp) -> Option<&str> {
        let raw = match app {
            CraftApp::Photocraft => self.config.photocraft_http_url.as_deref(),
            CraftApp::Filmcraft => self.config.filmcraft_http_url.as_deref(),
        };
        raw.filter(|u| !u.trim().is_empty())
    }

    pub async fn call(&self, req: &CraftMcpRequest) -> Value {
        if !self.config.enabled {
            return Self::not_installed_response(req.app);
        }

        let rpc_payload = json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": req.mcp_method,
                "arguments": req.args
            }
        });

        // 1. Optional HTTP/SSE endpoint
        if let Some(url) = self.http_url_for(req.app) {
            return match self.http.post(url).json(&rpc_payload).send().await {
                Ok(resp) if resp.status().is_success() => {
                    resp.json::<Value>().await.unwrap_or_else(|e| {
                        json!({"ok": false, "error": "invalid_mcp_json", "details": e.to_string()})
                    })
                }
                Ok(resp) => json!({
                    "ok": false,
                    "error": "craft_mcp_http_error",
                    "status": resp.status().as_u16(),
                    "fallback_hint": "image_compose | pine-nle"
                }),
                Err(_) => Self::not_installed_response(req.app),
            };
        }

        // 2. Local stdio MCP binary
        let Some(bin) = self.bin_for(req.app) else {
            return Self::not_installed_response(req.app);
        };
        if !Path::new(bin).exists() {
            return Self::not_installed_response(req.app);
        }

        let call_res = async {
            let mut child = Command::new(bin)
                .arg("--mcp-stdio")
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()?;
            if let Some(mut stdin) = child.stdin.take() {
                let line = format!("{}\n", rpc_payload);
                stdin.write_all(line.as_bytes()).await?;
                stdin.flush().await?;
            }
            let stdout = child
                .stdout
                .take()
                .ok_or_else(|| std::io::Error::new(std::io::ErrorKind::Other, "no stdout"))?;
            let mut reader = BufReader::new(stdout).lines();
            let line = reader.next_line().await?.unwrap_or_default();
            let _ = child.kill().await;
            Ok::<String, std::io::Error>(line)
        }
        .await;

        match call_res {
            Ok(line) if !line.trim().is_empty() => serde_json::from_str::<Value>(&line)
                .unwrap_or_else(|e| json!({"ok": false, "error": "invalid_mcp_response", "details": e.to_string()})),
            _ => Self::not_installed_response(req.app),
        }
    }
}
