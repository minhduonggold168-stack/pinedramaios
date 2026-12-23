pub mod executor;
pub mod state;
pub mod webapps;

use std::process::Stdio;

use pine_ai::{AgentOutcome, AgentRunner, ChatMessage, LlmBackend, OllamaClient};
use pine_core::{
    ChatMessageRecord, ChatSessionRecord, InlineMediaItem, PineRuntimePaths, SafetyPolicy,
    VramGuard,
};
use pine_creative::find_sculta_binary;
use pine_mcp::{windows_mcp_catalog, WebAgentMcpClient, WindowsMcpClient, WindowsMcpToolSpec};
use pine_nle::motion::is_fframes_installed;
use pine_nle::{run_prompt_to_video, PromptToVideoRequest, PromptToVideoResult, TimelineProject, TrackKind};
use pine_remote::ProbeResult;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, State};
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::Command;

use crate::executor::PineToolExecutor;
use crate::state::{AppSettings, AppState};
use crate::webapps::{
    activate_webapp, hide_all_webapps, navigate_webapp, set_webapp_bounds, webapp_catalog,
    WebAppSpec,
};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthCard {
    pub id: String,
    pub name: String,
    pub ok: bool,
    pub status: String,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SystemHealthReport {
    pub cards: Vec<HealthCard>,
    pub runtime_paths: PineRuntimePaths,
    pub ollama: pine_ai::OllamaHealth,
}

async fn cmd_available(bin: &str, arg: &str) -> bool {
    Command::new(bin)
        .arg(arg)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .await
        .is_ok()
}

#[tauri::command]
async fn get_runtime_paths(state: State<'_, AppState>) -> Result<PineRuntimePaths, String> {
    Ok(state.runtime_paths.clone())
}

#[tauri::command]
async fn list_webapps() -> Result<Vec<WebAppSpec>, String> {
    Ok(webapp_catalog())
}

#[tauri::command]
async fn list_windows_mcp_tools() -> Result<Vec<WindowsMcpToolSpec>, String> {
    Ok(windows_mcp_catalog())
}

// --- Native Child WebView commands (6 Web Apps, ZERO iframe) ---
#[tauri::command]
async fn webapp_show(
    app: AppHandle,
    state: State<'_, AppState>,
    app_id: String,
    url: Option<String>,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
) -> Result<String, String> {
    let resolved = activate_webapp(&app, &state.runtime_paths, &app_id, url.as_deref(), x, y, w, h)?;
    *state.active_webapp.lock().await = Some(app_id);
    Ok(resolved)
}

#[tauri::command]
async fn webapp_set_bounds(
    app: AppHandle,
    app_id: String,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
) -> Result<(), String> {
    set_webapp_bounds(&app, &app_id, x, y, w, h)
}

#[tauri::command]
async fn webapp_navigate(app: AppHandle, app_id: String, target: String) -> Result<String, String> {
    navigate_webapp(&app, &app_id, &target)
}

#[tauri::command]
async fn webapp_hide_all(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    hide_all_webapps(&app);
    *state.active_webapp.lock().await = None;
    Ok(())
}

// --- SQLite Multi-Session Chat commands ---
#[tauri::command]
async fn chat_list_sessions(
    state: State<'_, AppState>,
    query: Option<String>,
) -> Result<Vec<ChatSessionRecord>, String> {
    state
        .chat_store
        .list_sessions(query.as_deref())
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn chat_create_session(
    state: State<'_, AppState>,
    title: Option<String>,
) -> Result<ChatSessionRecord, String> {
    state
        .chat_store
        .create_session(title.as_deref().unwrap_or("Phiên mới"))
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn chat_rename_session(
    state: State<'_, AppState>,
    session_id: String,
    title: String,
) -> Result<(), String> {
    state
        .chat_store
        .rename_session(&session_id, &title)
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn chat_pin_session(
    state: State<'_, AppState>,
    session_id: String,
    pinned: bool,
) -> Result<(), String> {
    state
        .chat_store
        .set_pinned(&session_id, pinned)
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn chat_delete_session(
    state: State<'_, AppState>,
    session_id: String,
) -> Result<(), String> {
    state
        .chat_store
        .delete_session(&session_id)
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn chat_list_messages(
    state: State<'_, AppState>,
    session_id: String,
) -> Result<Vec<ChatMessageRecord>, String> {
    state
        .chat_store
        .list_messages(&session_id)
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn assistant_chat(
    session_id: String,
    user_text: String,
    attachments: Option<Vec<String>>,
    state: State<'_, AppState>,
) -> Result<AgentOutcome, String> {
    let settings = state.settings.lock().await.clone();
    let att = attachments.unwrap_or_default();

    let llm_user_text = if att.is_empty() {
        user_text.clone()
    } else {
        format!(
            "{}\n\n[Tệp đính kèm]\n{}",
            user_text,
            att.iter().map(|p| format!("- {p}")).collect::<Vec<_>>().join("\n")
        )
    };

    // Load last 8 messages from SQLite (sliding window protects RTX 3050 4GB VRAM)
    let recent_pairs = state
        .chat_store
        .recent_llm_messages(&session_id, 8)
        .map_err(|e| e.to_string())?;
    let history: Vec<ChatMessage> = recent_pairs
        .into_iter()
        .map(|(role, content)| ChatMessage { role, content })
        .collect();

    // Persist user message immediately into SQLite
    let _ = state.chat_store.append_message(&session_id, "user", &user_text, &att, &[]);
    let _ = state.chat_store.set_status(&session_id, "running");

    let llm = OllamaClient::new(settings.ollama.clone());
    let vram = VramGuard::new(&settings.ollama.base_url, &settings.ollama.model);
    let policy = SafetyPolicy {
        allow_windows_shell_registry: settings.mcp_hub.allow_windows_shell_registry,
    };
    let runner = AgentRunner::new(
        state.registry.clone(),
        Some(vram),
        settings.ollama.cloud_advisor_enabled,
    )
    .with_safety_policy(policy);
    let exec = PineToolExecutor::new(
        state.timeline.clone(),
        settings.mcp_hub,
        state.runtime_paths.clone(),
        settings.workspace_root,
        settings.ollama.base_url.clone(),
        settings.ollama.model.clone(),
    );

    let outcome = match runner.run_turn(&llm, &exec, &history, &llm_user_text).await {
        Ok(o) => o,
        Err(e) => {
            let _ = state.chat_store.set_status(&session_id, "error");
            return Err(e.to_string());
        }
    };

    let (reply_text, inline_media, status_str) = match &outcome {
        AgentOutcome::Completed { reply, inline_media, .. } => (reply.clone(), inline_media.clone(), "idle"),
        AgentOutcome::PendingConfirm { reply, inline_media, pending, .. } => {
            state
                .pending_confirmations
                .lock()
                .await
                .insert(pending.id.clone(), pending.clone());
            (reply.clone(), inline_media.clone(), "pending_confirm")
        }
        AgentOutcome::Blocked { reply, .. } => (reply.clone(), Vec::new(), "idle"),
        AgentOutcome::MaxStepsReached { reply, inline_media, .. } => (reply.clone(), inline_media.clone(), "idle"),
    };

    let _ = state
        .chat_store
        .append_message(&session_id, "assistant", &reply_text, &[], &inline_media);
    let _ = state.chat_store.set_status(&session_id, status_str);

    Ok(outcome)
}

#[tauri::command]
async fn resolve_pending_command(
    id: String,
    session_id: Option<String>,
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
        if let Some(sid) = &session_id {
            let _ = state.chat_store.set_status(sid, "idle");
            let _ = state.chat_store.append_message(
                sid,
                "assistant",
                &format!("🚫 Đã hủy lệnh `{}`.", pending.tool_name),
                &[],
                &[],
            );
        }
        return Ok(json!({"ok": true, "cancelled": true, "id": id}));
    }

    let settings = state.settings.lock().await.clone();
    let vram = VramGuard::new(&settings.ollama.base_url, &settings.ollama.model);
    let policy = SafetyPolicy {
        allow_windows_shell_registry: settings.mcp_hub.allow_windows_shell_registry,
    };
    let runner = AgentRunner::new(
        state.registry.clone(),
        Some(vram),
        settings.ollama.cloud_advisor_enabled,
    )
    .with_safety_policy(policy);
    let exec = PineToolExecutor::new(
        state.timeline.clone(),
        settings.mcp_hub,
        state.runtime_paths.clone(),
        settings.workspace_root,
        settings.ollama.base_url.clone(),
        settings.ollama.model.clone(),
    );

    let res = runner
        .execute_approved(&pending, &exec)
        .await
        .map_err(|e| e.to_string())?;

    if let Some(sid) = &session_id {
        let mut media = Vec::new();
        if res.ok {
            if let Some(p) = res.payload.get("output_path").and_then(|v| v.as_str()) {
                let lower = p.to_ascii_lowercase();
                let kind = if lower.ends_with(".mp4") { "video" } else if lower.ends_with(".glb") { "glb" } else { "image" };
                let label = std::path::Path::new(p).file_name().and_then(|s| s.to_str()).unwrap_or(p).to_string();
                media.push(InlineMediaItem {
                    kind: kind.into(),
                    path: p.to_string(),
                    label,
                    tool_name: pending.tool_name.clone(),
                });
            }
        }
        let _ = state.chat_store.set_status(sid, "idle");
        let _ = state.chat_store.append_message(
            sid,
            "assistant",
            &format!("✅ Đã thực thi `{}`.", pending.tool_name),
            &[],
            &media,
        );
    }

    Ok(json!({
        "ok": res.ok,
        "id": id,
        "tool_name": pending.tool_name,
        "result": res.payload
    }))
}

#[tauri::command]
async fn create_prompt_video(
    app: AppHandle,
    state: State<'_, AppState>,
    mut request: PromptToVideoRequest,
    session_id: Option<String>,
) -> Result<PromptToVideoResult, String> {
    let settings = state.settings.lock().await.clone();
    if request.output_path.trim().is_empty() {
        let ts = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        request.output_path = state
            .runtime_paths
            .outputs_dir
            .join(format!("pineplay_ai_{ts}.mp4"))
            .to_string_lossy()
            .into_owned();
    }
    request.ollama_url = Some(settings.ollama.base_url.clone());
    request.ollama_model = Some(settings.ollama.model.clone());

    let app_clone = app.clone();
    let res = run_prompt_to_video(&request, &state.runtime_paths, move |progress| {
        let _ = app_clone.emit("prompt-to-video-progress", progress);
    })
    .await;

    if res.ok {
        if let (Some(sid), Some(out_path)) = (&session_id, &res.output_path) {
            let mut media = vec![InlineMediaItem {
                kind: "video".into(),
                path: out_path.clone(),
                label: std::path::Path::new(out_path)
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("video.mp4")
                    .to_string(),
                tool_name: "prompt_to_video".into(),
            }];
            if let Some(aud) = &res.audio_path {
                media.push(InlineMediaItem {
                    kind: "audio".into(),
                    path: aud.clone(),
                    label: std::path::Path::new(aud)
                        .file_name()
                        .and_then(|s| s.to_str())
                        .unwrap_or("voice.mp3")
                        .to_string(),
                    tool_name: "prompt_to_video".into(),
                });
            }
            let summary = format!(
                "🎬 Đã tạo xong video AI (**{}**, {:.1}s, `{}`).",
                request.voice,
                res.duration_sec.unwrap_or(0.0),
                res.encoder.as_deref().unwrap_or("libx264")
            );
            let _ = state.chat_store.append_message(sid, "assistant", &summary, &[], &media);
        }
    }

    Ok(res)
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
    *state.settings.lock().await = new_settings.clone();
    Ok(new_settings)
}

#[tauri::command]
async fn check_system_health(state: State<'_, AppState>) -> Result<SystemHealthReport, String> {
    let settings = state.settings.lock().await.clone();
    let paths = state.runtime_paths.clone();
    let ollama = OllamaClient::new(settings.ollama.clone()).health_check().await;
    let ffmpeg_ok = cmd_available("ffmpeg", "-version").await;
    let ffprobe_ok = cmd_available("ffprobe", "-version").await;
    let sculta_path = find_sculta_binary();
    let py_bin = paths.resolve_python_bin();
    let win_mcp = WindowsMcpClient::new(paths.clone(), settings.mcp_hub.clone()).resolve_binary();
    let web_status = WebAgentMcpClient::new(paths.clone(), settings.mcp_hub.clone()).status().await;
    let fframes_ok = is_fframes_installed().await || paths.resolve_sidecar("fframes.exe").is_some();

    let cards = vec![
        HealthCard {
            id: "ollama".into(),
            name: format!("Ollama ({})", settings.ollama.model),
            ok: ollama.model_loaded,
            status: if ollama.model_loaded { "OK".into() } else { "Cảnh báo".into() },
            detail: format!("{} (num_ctx={}, num_batch={})", ollama.message, settings.ollama.num_ctx, settings.ollama.num_batch),
        },
        HealthCard {
            id: "ffmpeg".into(),
            name: "FFmpeg / FFprobe".into(),
            ok: ffmpeg_ok && ffprobe_ok,
            status: if ffmpeg_ok && ffprobe_ok { "OK".into() } else { "Thiếu".into() },
            detail: format!("ffmpeg={}, ffprobe={}", ffmpeg_ok, ffprobe_ok),
        },
        HealthCard {
            id: "sculta".into(),
            name: "Sculta 3D".into(),
            ok: sculta_path.is_some(),
            status: if sculta_path.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: sculta_path.map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|| "Chạy setup-v1-all.ps1".into()),
        },
        HealthCard {
            id: "python_worker".into(),
            name: "Python Worker (Prompt→Video + Edge-TTS)".into(),
            ok: py_bin.is_some(),
            status: if py_bin.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: py_bin.map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|| "%LOCALAPPDATA%\\PinePlay\\runtime\\.venv".into()),
        },
        HealthCard {
            id: "windows_mcp".into(),
            name: "Windows-MCP (21 tools)".into(),
            ok: win_mcp.is_some(),
            status: if win_mcp.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: format!(
                "{} | Shell/Registry: {}",
                win_mcp.map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|| "Thiếu binary".into()),
                if settings.mcp_hub.allow_windows_shell_registry { "MỞ (duyệt Vàng)" } else { "KHÓA ĐỎ" }
            ),
        },
        HealthCard {
            id: "stealth_browser".into(),
            name: "Stealth-Browser-MCP".into(),
            ok: web_status.stealth_browser_path.is_some(),
            status: if web_status.stealth_browser_path.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: web_status.stealth_browser_path.clone().unwrap_or_else(|| "Chưa cài trong runtime uv".into()),
        },
        HealthCard {
            id: "lightpanda".into(),
            name: "Lightpanda MCP (WSL/Docker)".into(),
            ok: web_status.lightpanda_available,
            status: if web_status.lightpanda_available { "OK".into() } else { "Tùy chọn".into() },
            detail: web_status.lightpanda_runner.unwrap_or_else(|| "Chưa bật WSL2/Docker (fallback stealth-browser)".into()),
        },
        HealthCard {
            id: "fframes".into(),
            name: "fframes Motion Graphics".into(),
            ok: fframes_ok,
            status: if fframes_ok { "OK".into() } else { "Fallback SVG".into() },
            detail: if fframes_ok { "CLI sẵn sàng".into() } else { "Đang dùng SVG + FFmpeg overlay".into() },
        },
        HealthCard {
            id: "craft_mcp".into(),
            name: "PhotoCraft / FilmCraft MCP".into(),
            ok: settings.mcp_hub.craft_mcp.enabled,
            status: if settings.mcp_hub.craft_mcp.enabled { "Bật".into() } else { "Tùy chọn".into() },
            detail: "Early Alpha — fallback image_compose/pine-nle".into(),
        },
        HealthCard {
            id: "bridge".into(),
            name: "PinePlay Bridge (iOS)".into(),
            ok: settings.bridge.enabled,
            status: if settings.bridge.enabled { "Bật".into() } else { "Tắt".into() },
            detail: settings.bridge.base_url.clone(),
        },
        HealthCard {
            id: "rustdesk".into(),
            name: "RustDesk 60 FPS".into(),
            ok: settings.rustdesk.enabled,
            status: if settings.rustdesk.enabled { "Bật".into() } else { "Tùy chọn".into() },
            detail: if settings.rustdesk.id_server.is_empty() { "Chưa nhập id_server".into() } else { settings.rustdesk.id_server.clone() },
        },
    ];

    Ok(SystemHealthReport {
        cards,
        runtime_paths: paths,
        ollama,
    })
}

#[tauri::command]
async fn run_setup_v1_all(app: AppHandle, state: State<'_, AppState>) -> Result<Value, String> {
    let script = state
        .runtime_paths
        .resolve_setup_script()
        .ok_or_else(|| "Không tìm thấy scripts/setup-v1-all.ps1.".to_string())?;
    let mut child = Command::new("powershell")
        .args(["-ExecutionPolicy", "Bypass", "-File"])
        .arg(&script)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("Không chạy được setup-v1-all.ps1: {e}"))?;

    if let Some(stdout) = child.stdout.take() {
        let mut lines = BufReader::new(stdout).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            let _ = app.emit("setup-log", line);
        }
    }
    let status = child.wait().await.map_err(|e| e.to_string())?;
    Ok(json!({
        "ok": status.success(),
        "exit_code": status.code(),
        "script": script.to_string_lossy()
    }))
}

#[tauri::command]
async fn test_rustdesk_connection(state: State<'_, AppState>) -> Result<ProbeResult, String> {
    Ok(state.settings.lock().await.rustdesk.probe_id_server(3000).await)
}

#[tauri::command]
async fn launch_rustdesk(state: State<'_, AppState>) -> Result<String, String> {
    state.settings.lock().await.rustdesk.launch_rustdesk()
}

#[tauri::command]
async fn get_timeline_state(state: State<'_, AppState>) -> Result<TimelineProject, String> {
    Ok(state.timeline.lock().await.clone())
}

#[tauri::command]
async fn timeline_add_clip_ui(
    state: State<'_, AppState>,
    track: String,
    source: String,
    in_sec: f64,
    out_sec: f64,
    at_sec: f64,
) -> Result<TimelineProject, String> {
    let tk = match track.as_str() {
        "audio" => TrackKind::Audio,
        "broll" => TrackKind::Broll,
        _ => TrackKind::Video,
    };
    let mut tl = state.timeline.lock().await;
    tl.add_clip(tk, source, in_sec, out_sec, at_sec);
    Ok(tl.clone())
}

#[tauri::command]
async fn timeline_remove_clip_ui(
    state: State<'_, AppState>,
    clip_id: String,
) -> Result<TimelineProject, String> {
    let mut tl = state.timeline.lock().await;
    tl.clips.retain(|c| c.clip_id != clip_id);
    Ok(tl.clone())
}

#[tauri::command]
async fn open_in_explorer(path: String) -> Result<(), String> {
    let p = std::path::Path::new(&path);
    #[cfg(windows)]
    {
        if p.is_file() {
            let _ = std::process::Command::new("explorer")
                .arg(format!("/select,{}", p.display()))
                .spawn();
        } else {
            let dir = p.parent().unwrap_or(p);
            let _ = std::process::Command::new("explorer").arg(dir).spawn();
        }
        Ok(())
    }
    #[cfg(not(windows))]
    {
        let _ = p;
        Ok(())
    }
}

#[tauri::command]
async fn check_app_update(app: AppHandle) -> Result<Value, String> {
    let pubkey = app
        .config()
        .plugins
        .0
        .get("updater")
        .and_then(|v| v.get("pubkey"))
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if pubkey.trim().is_empty() {
        return Ok(json!({
            "ok": true,
            "configured": false,
            "current_version": "1.0.0",
            "update_available": false,
            "message": "Bản build hiện chưa gắn khóa ký TAURI_SIGNING_PRIVATE_KEY. Hãy kiểm tra bản mới tại GitHub Releases."
        }));
    }
    use tauri_plugin_updater::UpdaterExt;
    match app.updater().map_err(|e| e.to_string())?.check().await {
        Ok(Some(update)) => Ok(json!({
            "ok": true,
            "configured": true,
            "current_version": "1.0.0",
            "update_available": true,
            "version": update.version,
            "body": update.body
        })),
        Ok(None) => Ok(json!({
            "ok": true,
            "configured": true,
            "current_version": "1.0.0",
            "update_available": false,
            "message": "Bạn đang dùng phiên bản mới nhất (v1.0.0)."
        })),
        Err(e) => Ok(json!({
            "ok": false,
            "configured": true,
            "current_version": "1.0.0",
            "message": format!("Không kiểm tra được cập nhật: {e}")
        })),
    }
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
        out.push(if chunk.len() > 1 { TABLE[((n >> 6) & 0x3f) as usize] as char } else { '=' });
        out.push(if chunk.len() > 2 { TABLE[(n & 0x3f) as usize] as char } else { '=' });
    }
    out
}

#[tauri::command]
async fn load_local_asset_base64(path: String) -> Result<Value, String> {
    let bytes = tokio::fs::read(&path)
        .await
        .map_err(|e| format!("Không đọc được tệp `{path}`: {e}"))?;
    if bytes.len() > 48 * 1024 * 1024 {
        return Err("Tệp xem trước vượt quá giới hạn 48 MB.".into());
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
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        _ => "application/octet-stream",
    };
    Ok(json!({ "mime": mime, "ext": ext, "base64": encode_base64(&bytes) }))
}

pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_process::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(AppState::new())
        .invoke_handler(tauri::generate_handler![
            get_runtime_paths,
            list_webapps,
            list_windows_mcp_tools,
            webapp_show,
            webapp_set_bounds,
            webapp_navigate,
            webapp_hide_all,
            chat_list_sessions,
            chat_create_session,
            chat_rename_session,
            chat_pin_session,
            chat_delete_session,
            chat_list_messages,
            assistant_chat,
            resolve_pending_command,
            create_prompt_video,
            unload_ollama_ram,
            get_settings,
            save_settings,
            check_system_health,
            run_setup_v1_all,
            test_rustdesk_connection,
            launch_rustdesk,
            get_timeline_state,
            timeline_add_clip_ui,
            timeline_remove_clip_ui,
            open_in_explorer,
            check_app_update,
            load_local_asset_base64
        ])
        .run(tauri::generate_context!())
        .expect("error while running PinePlay v1.0.0 Tauri application");
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::webapps::{build_search_url, profile_dir_for, webapp_catalog};
    use pine_core::ToolCall;
    use pine_mcp::McpHubConfig;
    use std::sync::Arc;
    use tokio::sync::Mutex;

    #[test]
    fn tauri_v1_config_and_6_native_webapps_valid() {
        let root = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        let conf_str = std::fs::read_to_string(root.join("tauri.conf.json"))
            .expect("tauri.conf.json must exist");
        let conf: Value = serde_json::from_str(&conf_str).expect("valid JSON");
        assert_eq!(conf["version"], "1.0.0");
        assert_eq!(conf["build"]["frontendDist"], "../dist");

        let apps = webapp_catalog();
        assert_eq!(apps.len(), 6);
        let ids: Vec<&str> = apps.iter().map(|a| a.id).collect();
        assert_eq!(ids, vec!["youtube", "tiktok", "facebook", "messenger", "discord", "github"]);
        assert!(build_search_url("youtube", "lofi chill").contains("search_query=lofi+chill"));
        assert!(build_search_url("github", "tauri").contains("github.com/search?q=tauri"));

        let paths = PineRuntimePaths::with_root("C:/FakeLocal/PinePlay");
        assert!(profile_dir_for(&paths, "discord").to_string_lossy().contains("webview-profiles"));
    }

    #[tokio::test]
    async fn executor_handles_17_tool_fallbacks() {
        let tl = Arc::new(Mutex::new(TimelineProject::new("Test", "1920x1080", 30, "16:9")));
        let exec = PineToolExecutor::new(
            tl,
            McpHubConfig::default(),
            PineRuntimePaths::with_root("Z:/nonexistent_pineplay"),
            ".",
            "http://127.0.0.1:11434".into(),
            "pinecore-9b-v2".into(),
        );
        let craft_call = ToolCall {
            name: "craft_mcp_control".into(),
            arguments: json!({"app": "photocraft", "mcp_method": "canvas.read", "args": {}}),
        };
        let res = exec.run_tool(&craft_call).await;
        assert_eq!(res.payload["error"], "craft_mcp_not_installed");
        assert_eq!(res.payload["fallback_hint"], "image_compose | pine-nle");

        let win_locked = ToolCall {
            name: "windows_mcp_action".into(),
            arguments: json!({"tool_name": "PowerShell", "args": {}}),
        };
        let res2 = exec.run_tool(&win_locked).await;
        assert!(!res2.ok);
        assert_eq!(res2.payload["error"], "windows_mcp_tool_locked");
    }
}
