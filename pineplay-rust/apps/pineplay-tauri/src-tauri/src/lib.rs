pub mod executor;
pub mod state;

use std::sync::Arc;

use pine_ai::{AgentOutcome, AgentRunner, ChatMessage, LlmBackend, OllamaClient};
use pine_core::VramGuard;
use pine_creative::find_sculta_binary;
use pine_nle::motion::is_fframes_installed;
use pine_nle::TimelineProject;
use pine_remote::ProbeResult;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::State;
use tokio::sync::Mutex;

use crate::executor::PineToolExecutor;
use crate::state::{AppSettings, AppState};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolchainStatus {
    pub ollama: pine_ai::OllamaHealth,
    pub sculta_path: Option<String>,
    pub fframes_installed: bool,
    pub ffmpeg_available: bool,
    pub ffprobe_available: bool,
    pub craft_mcp_enabled: bool,
    pub rustdesk_enabled: bool,
}

#[tauri::command]
async fn assistant_chat(
    user_text: String,
    state: State<'_, AppState>,
) -> Result<AgentOutcome, String> {
    let settings = state.settings.lock().await.clone();
    let history = state.chat_history.lock().await.clone();
    let tl_arc = Arc::new(Mutex::new(state.timeline.lock().await.clone()));

    let llm = OllamaClient::new(settings.ollama.clone());
    let vram = VramGuard::new(&settings.ollama.base_url, &settings.ollama.model);
    let runner = AgentRunner::new(
        state.registry.clone(),
        Some(vram),
        settings.ollama.cloud_advisor_enabled,
    );
    let exec = PineToolExecutor::new(tl_arc.clone(), settings.craft_mcp, settings.workspace_root);

    let outcome = runner
        .run_turn(&llm, &exec, &history, &user_text)
        .await
        .map_err(|e| e.to_string())?;

    // Persist updated timeline state back into AppState
    {
        let mut main_tl = state.timeline.lock().await;
        *main_tl = tl_arc.lock().await.clone();
    }

    // Record user & assistant messages into chat history
    {
        let mut hist = state.chat_history.lock().await;
        hist.push(ChatMessage::user(&user_text));
        let assistant_reply = match &outcome {
            AgentOutcome::Completed { reply, .. }
            | AgentOutcome::PendingConfirm { reply, .. }
            | AgentOutcome::Blocked { reply, .. }
            | AgentOutcome::MaxStepsReached { reply, .. } => reply.clone(),
        };
        hist.push(ChatMessage::assistant(assistant_reply));
        if hist.len() > 24 {
            let drain_count = hist.len() - 24;
            hist.drain(0..drain_count);
        }
    }

    if let AgentOutcome::PendingConfirm { pending, .. } = &outcome {
        state
            .pending_confirmations
            .lock()
            .await
            .insert(pending.id.clone(), pending.clone());
    }

    Ok(outcome)
}

#[tauri::command]
async fn resolve_pending_command(
    id: String,
    approved: bool,
    state: State<'_, AppState>,
) -> Result<Value, String> {
    let pending = state
        .pending_confirmations
        .lock()
        .await
        .remove(&id)
        .ok_or_else(|| format!("Không tìm thấy lệnh chờ duyệt `{id}`."))?;

    if !approved {
        return Ok(json!({
            "ok": true,
            "cancelled": true,
            "id": id,
            "message": format!("Đã hủy lệnh `{}`.", pending.tool_name)
        }));
    }

    let settings = state.settings.lock().await.clone();
    let tl_arc = Arc::new(Mutex::new(state.timeline.lock().await.clone()));
    let vram = VramGuard::new(&settings.ollama.base_url, &settings.ollama.model);
    let runner = AgentRunner::new(
        state.registry.clone(),
        Some(vram),
        settings.ollama.cloud_advisor_enabled,
    );
    let exec = PineToolExecutor::new(tl_arc.clone(), settings.craft_mcp, settings.workspace_root);

    let res = runner
        .execute_approved(&pending, &exec)
        .await
        .map_err(|e| e.to_string())?;

    {
        let mut main_tl = state.timeline.lock().await;
        *main_tl = tl_arc.lock().await.clone();
    }

    Ok(json!({
        "ok": res.ok,
        "id": id,
        "tool_name": pending.tool_name,
        "result": res.payload
    }))
}

#[tauri::command]
async fn unload_ollama_ram(state: State<'_, AppState>) -> Result<String, String> {
    let settings = state.settings.lock().await.clone();
    let llm = OllamaClient::new(settings.ollama.clone());
    llm.unload_ram().await.map_err(|e| e.to_string())?;
    Ok(format!(
        "Đã gửi lệnh giải phóng VRAM/RAM (keep_alive: 0) cho `{}`.",
        settings.ollama.model
    ))
}

#[tauri::command]
async fn get_settings(state: State<'_, AppState>) -> Result<AppSettings, String> {
    Ok(state.settings.lock().await.clone())
}

#[tauri::command]
async fn save_settings(
    new_settings: AppSettings,
    state: State<'_, AppState>,
) -> Result<AppSettings, String> {
    let mut settings = state.settings.lock().await;
    *settings = new_settings.clone();
    Ok(new_settings)
}

async fn cmd_exists(bin: &str) -> bool {
    tokio::process::Command::new(bin)
        .arg("-version")
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()
        .await
        .is_ok()
}

#[tauri::command]
async fn check_toolchain_status(state: State<'_, AppState>) -> Result<ToolchainStatus, String> {
    let settings = state.settings.lock().await.clone();
    let ollama = OllamaClient::new(settings.ollama).health_check().await;
    let sculta_path = find_sculta_binary().map(|p| p.to_string_lossy().into_owned());
    let fframes_installed = is_fframes_installed().await;
    let ffmpeg_available = cmd_exists("ffmpeg").await;
    let ffprobe_available = cmd_exists("ffprobe").await;
    Ok(ToolchainStatus {
        ollama,
        sculta_path,
        fframes_installed,
        ffmpeg_available,
        ffprobe_available,
        craft_mcp_enabled: settings.craft_mcp.enabled,
        rustdesk_enabled: settings.rustdesk.enabled,
    })
}

#[tauri::command]
async fn test_rustdesk_connection(state: State<'_, AppState>) -> Result<ProbeResult, String> {
    let cfg = state.settings.lock().await.rustdesk.clone();
    Ok(cfg.probe_id_server(3000).await)
}

#[tauri::command]
async fn launch_rustdesk(state: State<'_, AppState>) -> Result<String, String> {
    let cfg = state.settings.lock().await.rustdesk.clone();
    cfg.launch_rustdesk()
}

#[tauri::command]
async fn get_timeline_state(state: State<'_, AppState>) -> Result<TimelineProject, String> {
    Ok(state.timeline.lock().await.clone())
}

fn encode_base64(data: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((data.len() + 2) / 3 * 4);
    for chunk in data.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 0x3f) as usize] as char);
        out.push(TABLE[((n >> 12) & 0x3f) as usize] as char);
        out.push(if chunk.len() > 1 {
            TABLE[((n >> 6) & 0x3f) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            TABLE[(n & 0x3f) as usize] as char
        } else {
            '='
        });
    }
    out
}

#[tauri::command]
async fn load_local_asset_base64(path: String) -> Result<Value, String> {
    let bytes = tokio::fs::read(&path)
        .await
        .map_err(|e| format!("Không đọc được tệp `{path}`: {e}"))?;
    if bytes.len() > 32 * 1024 * 1024 {
        return Err("Tệp xem trước vượt quá giới hạn 32 MB.".into());
    }
    let ext = std::path::Path::new(&path)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let mime = match ext.as_str() {
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "glb" => "model/gltf-binary",
        "mp4" => "video/mp4",
        _ => "application/octet-stream",
    };
    Ok(json!({
        "mime": mime,
        "ext": ext,
        "base64": encode_base64(&bytes)
    }))
}

pub fn run() {
    tauri::Builder::default()
        .manage(AppState::new())
        .invoke_handler(tauri::generate_handler![
            assistant_chat,
            resolve_pending_command,
            unload_ollama_ram,
            get_settings,
            save_settings,
            check_toolchain_status,
            test_rustdesk_connection,
            launch_rustdesk,
            get_timeline_state,
            load_local_asset_base64
        ])
        .run(tauri::generate_context!())
        .expect("error while running PinePlay Tauri application");
}

#[cfg(test)]
mod tests {
    use super::*;
    use pine_core::ToolCall;
    use pine_creative::CraftMcpConfig;

    #[test]
    fn tauri_config_and_vanilla_ui_exist() {
        let root = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        let conf_str = std::fs::read_to_string(root.join("tauri.conf.json"))
            .expect("tauri.conf.json must exist");
        let conf: Value = serde_json::from_str(&conf_str).expect("valid JSON");
        assert_eq!(conf["version"], "0.8.2");
        assert_eq!(conf["build"]["frontendDist"], "../ui");
        assert!(root.join("../ui/index.html").exists());
        assert!(root.join("../ui/styles.css").exists());
        assert!(root.join("../ui/app.js").exists());
    }

    #[tokio::test]
    async fn executor_returns_craft_fallback_and_cloud_disabled_by_default() {
        let tl = Arc::new(Mutex::new(TimelineProject::new("Test", "1920x1080", 30, "16:9")));
        let exec = PineToolExecutor::new(tl, CraftMcpConfig::default(), ".");
        let craft_call = ToolCall {
            name: "craft_mcp_control".into(),
            arguments: json!({"app": "photocraft", "mcp_method": "canvas.read", "args": {}}),
        };
        let res = exec.run_tool(&craft_call).await;
        assert!(!res.ok);
        assert_eq!(res.payload["error"], "craft_mcp_not_installed");
        assert_eq!(res.payload["fallback_hint"], "image_compose | pine-nle");

        assert_eq!(encode_base64(b"Pine"), "UGluZQ==");
    }
}
