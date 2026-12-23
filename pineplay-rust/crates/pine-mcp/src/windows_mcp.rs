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

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub struct WindowsMcpToolSpec {
    pub name: &'static str,
    pub category: &'static str,
    pub description: &'static str,
    pub is_shell_or_registry: bool,
    pub default_enabled: bool,
}

pub const WINDOWS_MCP_TOOLS: &[WindowsMcpToolSpec] = &[
    WindowsMcpToolSpec { name: "Snapshot", category: "vision", description: "Chụp cây UI Automation & danh sách cửa sổ hiện tại", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Screenshot", category: "vision", description: "Chụp ảnh màn hình phục vụ kiểm tra giao diện", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Click", category: "mouse", description: "Nhấn chuột trái tại tọa độ màn hình", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "DoubleClick", category: "mouse", description: "Nhấn đúp chuột trái", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "RightClick", category: "mouse", description: "Nhấn chuột phải mở menu ngữ cảnh", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Move", category: "mouse", description: "Di chuyển con trỏ chuột", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Drag", category: "mouse", description: "Kéo thả chuột giữa hai điểm", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Scroll", category: "mouse", description: "Cuộn dọc/ngang tại cửa sổ", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Type", category: "keyboard", description: "Nhập văn bản Unicode tiếng Việt", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Shortcut", category: "keyboard", description: "Gửi tổ hợp phím tắt (Ctrl+C, Alt+Tab...)", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Key", category: "keyboard", description: "Nhấn một phím đơn", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Wait", category: "utility", description: "Chờ giao diện cập nhật", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "App", category: "window", description: "Mở, đóng hoặc chuyển cửa sổ ứng dụng", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "State", category: "system", description: "Đọc trạng thái desktop & cửa sổ đang focus", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Clipboard", category: "system", description: "Đọc hoặc ghi clipboard hệ thống", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "Scrape", category: "web", description: "Đọc nội dung trang web đang mở", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "MultiSelect", category: "mouse", description: "Chọn nhiều mục bằng Ctrl+Click", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "MultiEdit", category: "keyboard", description: "Chỉnh sửa nhiều trường nhập liệu liên tiếp", is_shell_or_registry: false, default_enabled: true },
    WindowsMcpToolSpec { name: "PowerShell", category: "shell", description: "Chạy lệnh PowerShell (KHÓA mặc định)", is_shell_or_registry: true, default_enabled: false },
    WindowsMcpToolSpec { name: "Shell", category: "shell", description: "Chạy lệnh CMD/Shell (KHÓA mặc định)", is_shell_or_registry: true, default_enabled: false },
    WindowsMcpToolSpec { name: "Registry", category: "registry", description: "Đọc/ghi Windows Registry (KHÓA mặc định)", is_shell_or_registry: true, default_enabled: false },
];

pub fn windows_mcp_catalog() -> Vec<WindowsMcpToolSpec> {
    WINDOWS_MCP_TOOLS.to_vec()
}

pub struct WindowsMcpClient {
    paths: PineRuntimePaths,
    config: McpHubConfig,
}

impl WindowsMcpClient {
    pub fn new(paths: PineRuntimePaths, config: McpHubConfig) -> Self {
        Self { paths, config }
    }

    pub fn resolve_binary(&self) -> Option<std::path::PathBuf> {
        self.paths.resolve_venv_tool("windows-mcp.exe")
    }

    pub async fn call_tool(&self, tool_name: &str, args: &Value) -> Value {
        if !self.config.windows_mcp_enabled {
            return json!({
                "ok": false,
                "error": "windows_mcp_disabled",
                "message": "Windows-MCP đang tắt trong Hệ thống & MCP."
            });
        }
        if !self.config.is_windows_tool_enabled(tool_name) {
            return json!({
                "ok": false,
                "error": "windows_mcp_tool_locked",
                "tool_name": tool_name,
                "message": format!("Công cụ Windows-MCP `{tool_name}` đang bị khóa hoặc tắt trong Hệ thống & MCP.")
            });
        }

        let Some(bin) = self.resolve_binary() else {
            return json!({
                "ok": false,
                "error": "windows_mcp_not_installed",
                "message": "Chưa cài `windows-mcp` trong %LOCALAPPDATA%\\PinePlay\\runtime\\.venv. Chạy `scripts/setup-v1-all.ps1`."
            });
        };

        let init_req = json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {
                "protocolVersion": "2024-11-05",
                "capabilities": {},
                "clientInfo": { "name": "PinePlay", "version": "1.0.0" }
            }
        });
        let call_req = json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": { "name": tool_name, "arguments": args }
        });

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
                stdin.write_all(format!("{init_req}\n{call_req}\n").as_bytes()).await?;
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

        let result = tokio::time::timeout(Duration::from_secs(20), fut).await;
        crate::manager::McpProcessManager::global().end_call();

        match result {
            Ok(Ok(line)) if !line.trim().is_empty() => serde_json::from_str::<Value>(&line)
                .unwrap_or_else(|e| json!({"ok": false, "error": "invalid_windows_mcp_json", "details": e.to_string()})),
            Ok(Ok(_)) => json!({"ok": false, "error": "windows_mcp_empty_response"}),
            Ok(Err(e)) => json!({"ok": false, "error": "windows_mcp_exec_error", "details": e.to_string()}),
            Err(_) => json!({"ok": false, "error": "windows_mcp_timeout"}),
        }
    }
}
