use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tokio::net::TcpStream;

pub const DEFAULT_RUSTDESK_ID_PORT: u16 = 21116;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RustDeskConfig {
    pub id_server: String,
    #[serde(default)]
    pub relay_server: Option<String>,
    pub public_key_ed25519: String,
    pub enabled: bool,
    #[serde(default)]
    pub binary_path: Option<String>,
}

impl Default for RustDeskConfig {
    fn default() -> Self {
        Self {
            id_server: String::new(),
            relay_server: None,
            public_key_ed25519: String::new(),
            enabled: false,
            binary_path: None,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProbeResult {
    pub reachable: bool,
    pub target: String,
    pub latency_ms: Option<u64>,
    pub message: String,
}

impl RustDeskConfig {
    pub fn validate(&self) -> Result<(), String> {
        if !self.enabled {
            return Ok(());
        }
        let server = self.id_server.trim();
        if server.is_empty() {
            return Err("Thiếu địa chỉ `id_server` (hbbs) của RustDesk Server.".into());
        }
        if server.contains("://") {
            return Err("`id_server` chỉ nhập host/IP hoặc host:port (không kèm http://).".into());
        }
        let key = self.public_key_ed25519.trim();
        if key.is_empty() {
            return Err("Thiếu khóa công khai `public_key_ed25519` từ file `id_ed25519.pub`.".into());
        }
        if key.contains("PRIVATE KEY") || key.len() < 20 {
            return Err("`public_key_ed25519` không hợp lệ (chỉ nhập khóa công khai `.pub`).".into());
        }
        Ok(())
    }

    pub fn effective_id_host_port(&self) -> (String, u16) {
        let trimmed = self.id_server.trim();
        if let Some((host, port_str)) = trimmed.rsplit_once(':') {
            if let Ok(port) = port_str.parse::<u16>() {
                return (host.to_string(), port);
            }
        }
        (trimmed.to_string(), DEFAULT_RUSTDESK_ID_PORT)
    }

    pub fn launch_args(&self) -> Vec<String> {
        let mut args = Vec::new();
        if !self.id_server.trim().is_empty() {
            args.push("--config".into());
            args.push(format!(
                "rendezvous_server={};key={};relay_server={}",
                self.id_server.trim(),
                self.public_key_ed25519.trim(),
                self.relay_server
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| self.id_server.trim())
            ));
        }
        args
    }

    pub async fn probe_id_server(&self, timeout_ms: u64) -> ProbeResult {
        if let Err(err) = self.validate() {
            return ProbeResult {
                reachable: false,
                target: self.id_server.clone(),
                latency_ms: None,
                message: err,
            };
        }
        if self.id_server.trim().is_empty() {
            return ProbeResult {
                reachable: false,
                target: String::new(),
                latency_ms: None,
                message: "Chưa cấu hình `id_server` RustDesk.".into(),
            };
        }
        let (host, port) = self.effective_id_host_port();
        let target = format!("{host}:{port}");
        let start = Instant::now();
        let res = tokio::time::timeout(
            Duration::from_millis(timeout_ms.clamp(300, 10_000)),
            TcpStream::connect(&target),
        )
        .await;
        match res {
            Ok(Ok(_stream)) => {
                let ms = start.elapsed().as_millis() as u64;
                ProbeResult {
                    reachable: true,
                    target: target.clone(),
                    latency_ms: Some(ms),
                    message: format!("Kết nối TCP {target} thành công ({ms} ms)."),
                }
            }
            Ok(Err(e)) => ProbeResult {
                reachable: false,
                target: target.clone(),
                latency_ms: None,
                message: format!("Không mở được TCP {target}: {e}. Kiểm tra cổng 21116 TCP/UDP."),
            },
            Err(_) => ProbeResult {
                reachable: false,
                target: target.clone(),
                latency_ms: None,
                message: format!("Hết thời gian chờ khi kiểm tra {target}."),
            },
        }
    }

    pub fn launch_rustdesk(&self) -> Result<String, String> {
        self.validate()?;
        let default_win = r"C:\Program Files\RustDesk\rustdesk.exe";
        let bin = self
            .binary_path
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(default_win);
        if !Path::new(bin).exists() && bin != "rustdesk" && bin != "rustdesk.exe" {
            return Err(format!(
                "Không tìm thấy RustDesk tại `{bin}`. Hãy cài RustDesk hoặc chỉ định đường dẫn trong Cài đặt."
            ));
        }
        let mut cmd = Command::new(bin);
        for arg in self.launch_args() {
            cmd.arg(arg);
        }
        cmd.spawn()
            .map_err(|e| format!("Không khởi chạy được RustDesk: {e}"))?;
        Ok(format!("Đã mở RustDesk ({bin}) cho luồng 60 FPS."))
    }
}
