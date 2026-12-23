use std::process::Stdio;
use std::time::Duration;

use pine_core::{
    assign_tokio_child_to_global_job, configure_background_tokio_command, PineRuntimePaths,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::Command;

use crate::config::McpHubConfig;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WebAgentEngine {
    Lightpanda,
    StealthBrowser,
    Unavailable,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WebAgentStatus {
    pub lightpanda_available: bool,
    pub lightpanda_runner: Option<String>, // "wsl2" | "docker"
    pub stealth_browser_path: Option<String>,
    pub active_engine: WebAgentEngine,
}

pub fn select_web_engine(
    preference: &str,
    lightpanda_available: bool,
    stealth_available: bool,
    prefer_lightpanda: bool,
) -> WebAgentEngine {
    match preference {
        "lightpanda" => {
            if lightpanda_available {
                WebAgentEngine::Lightpanda
            } else if stealth_available {
                WebAgentEngine::StealthBrowser
            } else {
                WebAgentEngine::Unavailable
            }
        }
        "stealth_browser" => {
            if stealth_available {
                WebAgentEngine::StealthBrowser
            } else if lightpanda_available {
                WebAgentEngine::Lightpanda
            } else {
                WebAgentEngine::Unavailable
            }
        }
        _ => {
            if prefer_lightpanda && lightpanda_available {
                WebAgentEngine::Lightpanda
            } else if stealth_available {
                WebAgentEngine::StealthBrowser
            } else if lightpanda_available {
                WebAgentEngine::Lightpanda
            } else {
                WebAgentEngine::Unavailable
            }
        }
    }
}

pub struct WebAgentMcpClient {
    paths: PineRuntimePaths,
    config: McpHubConfig,
}

impl WebAgentMcpClient {
    pub fn new(paths: PineRuntimePaths, config: McpHubConfig) -> Self {
        Self { paths, config }
    }

    pub fn resolve_stealth_binary(&self) -> Option<std::path::PathBuf> {
        if let Some(custom) = self.config.stealth_browser_bin.as_deref() {
            let p = std::path::PathBuf::from(custom);
            if p.exists() {
                return Some(p);
            }
        }
        self.paths
            .resolve_venv_tool("stealth-browser-mcp.exe")
            .or_else(|| self.paths.resolve_venv_tool("browserstealthmcp.exe"))
    }

    pub async fn detect_lightpanda_runner(&self) -> Option<String> {
        let probe_timeout = Duration::from_millis(1500);
        let wsl_fut = async {
            let mut cmd = Command::new("wsl");
            configure_background_tokio_command(&mut cmd, true);
            cmd.args(["-e", "which", "lightpanda"])
                .stdout(Stdio::null())
                .stderr(Stdio::null());
            let mut child = cmd.spawn().ok()?;
            let _ = assign_tokio_child_to_global_job(&child);
            let st = child.wait().await.ok()?;
            st.success().then(|| "wsl2".to_string())
        };
        let docker_fut = async {
            let mut cmd = Command::new("docker");
            configure_background_tokio_command(&mut cmd, true);
            cmd.args(["images", "-q", "lightpanda/browser"])
                .stdout(Stdio::piped())
                .stderr(Stdio::null());
            let child = cmd.spawn().ok()?;
            let _ = assign_tokio_child_to_global_job(&child);
            let out = child.wait_with_output().await.ok()?;
            (out.status.success() && !String::from_utf8_lossy(&out.stdout).trim().is_empty())
                .then(|| "docker".to_string())
        };
        let (wsl_res, docker_res) = tokio::join!(
            tokio::time::timeout(probe_timeout, wsl_fut),
            tokio::time::timeout(probe_timeout, docker_fut),
        );
        wsl_res
            .ok()
            .flatten()
            .or_else(|| docker_res.ok().flatten())
    }

    /// Instant filesystem-only check (0ms, zero child processes spawned).
    pub fn status_fast(&self) -> WebAgentStatus {
        let stealth = self.resolve_stealth_binary();
        let active = select_web_engine("auto", false, stealth.is_some(), self.config.prefer_lightpanda);
        WebAgentStatus {
            lightpanda_available: false,
            lightpanda_runner: None,
            stealth_browser_path: stealth.map(|p| p.to_string_lossy().into_owned()),
            active_engine: active,
        }
    }

    pub async fn status(&self) -> WebAgentStatus {
        let lp = self.detect_lightpanda_runner().await;
        let stealth = self.resolve_stealth_binary();
        let active = select_web_engine(
            "auto",
            lp.is_some(),
            stealth.is_some(),
            self.config.prefer_lightpanda,
        );
        WebAgentStatus {
            lightpanda_available: lp.is_some(),
            lightpanda_runner: lp,
            stealth_browser_path: stealth.map(|p| p.to_string_lossy().into_owned()),
            active_engine: active,
        }
    }

    pub async fn execute(&self, action: &str, url: &str, args: &Value, engine_pref: &str) -> Value {
        if !self.config.web_agent_enabled {
            return json!({"ok": false, "error": "web_agent_disabled"});
        }
        let st = self.status().await;
        let chosen = select_web_engine(
            engine_pref,
            st.lightpanda_available,
            st.stealth_browser_path.is_some(),
            self.config.prefer_lightpanda,
        );

        match chosen {
            WebAgentEngine::Lightpanda => {
                crate::manager::McpProcessManager::global().begin_call();
                let runner = st.lightpanda_runner.as_deref().unwrap_or("wsl2");
                let mut cmd = if runner == "docker" {
                    let mut c = Command::new("docker");
                    c.args(["run", "--rm", "lightpanda/browser", "fetch", "--dump", url]);
                    c
                } else {
                    let mut c = Command::new("wsl");
                    c.args(["-e", "lightpanda", "fetch", "--dump", url]);
                    c
                };
                configure_background_tokio_command(&mut cmd, true);
                cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
                let cmd_res = match cmd.spawn() {
                    Ok(child) => {
                        let _ = assign_tokio_child_to_global_job(&child);
                        child.wait_with_output().await
                    }
                    Err(e) => Err(e),
                };
                crate::manager::McpProcessManager::global().end_call();
                match cmd_res {
                    Ok(o) if o.status.success() => json!({
                        "ok": true,
                        "engine": "lightpanda",
                        "runner": runner,
                        "url": url,
                        "content": String::from_utf8_lossy(&o.stdout).chars().take(12_000).collect::<String>()
                    }),
                    Ok(o) => json!({
                        "ok": false,
                        "engine": "lightpanda",
                        "error": String::from_utf8_lossy(&o.stderr).into_owned()
                    }),
                    Err(e) => json!({"ok": false, "engine": "lightpanda", "error": e.to_string()}),
                }
            }
            WebAgentEngine::StealthBrowser => {
                let Some(bin) = st.stealth_browser_path else {
                    return json!({"ok": false, "error": "stealth_browser_not_installed"});
                };
                let mut payload = args.clone();
                if let Some(obj) = payload.as_object_mut() {
                    obj.entry("url").or_insert_with(|| Value::String(url.into()));
                }
                let rpc_init = json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"PinePlay","version":"1.0.1"}}});
                let rpc_call = json!({"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":action,"arguments":payload}});
                crate::manager::McpProcessManager::global().begin_call();
                let fut = async {
                    let mut cmd = Command::new(&bin);
                    configure_background_tokio_command(&mut cmd, true);
                    let mut child = cmd
                        .stdin(Stdio::piped())
                        .stdout(Stdio::piped())
                        .stderr(Stdio::null())
                        .spawn()?;
                    let _ = assign_tokio_child_to_global_job(&child);
                    if let Some(mut stdin) = child.stdin.take() {
                        stdin.write_all(format!("{rpc_init}\n{rpc_call}\n").as_bytes()).await?;
                        stdin.flush().await?;
                    }
                    let stdout = child
                        .stdout
                        .take()
                        .ok_or_else(|| std::io::Error::new(std::io::ErrorKind::Other, "no stdout"))?;
                    let mut lines = BufReader::new(stdout).lines();
                    let mut matched = String::new();
                    while let Some(line) = lines.next_line().await? {
                        if line.contains("\"id\":2") || line.contains("\"id\": 2") {
                            matched = line;
                            break;
                        }
                    }
                    let _ = child.kill().await;
                    Ok::<String, std::io::Error>(matched)
                };
                let res = tokio::time::timeout(Duration::from_secs(25), fut).await;
                crate::manager::McpProcessManager::global().end_call();
                match res {
                    Ok(Ok(line)) if !line.trim().is_empty() => json!({
                        "ok": true,
                        "engine": "stealth_browser",
                        "response": serde_json::from_str::<Value>(&line).unwrap_or(Value::String(line))
                    }),
                    _ => json!({
                        "ok": false,
                        "engine": "stealth_browser",
                        "error": "stealth_browser_mcp_unavailable"
                    }),
                }
            }
            WebAgentEngine::Unavailable => json!({
                "ok": false,
                "error": "web_agent_not_installed",
                "message": "Chưa có Lightpanda (WSL2/Docker) hoặc stealth-browser-mcp. Chạy `scripts/setup-v1-all.ps1` để cài stealth-browser-mcp."
            }),
        }
    }
}
