pub mod executor;
pub mod state;
pub mod webapps;

use std::process::Stdio;
use std::time::Duration;

use pine_ai::{
    AgentEvent, AgentOutcome, AgentRunner, CancelSignal, ChatMessage, LlmBackend,
    LlmRequestOptions, OllamaClient, OllamaHealth,
};
use pine_core::{
    assign_tokio_child_to_global_job, configure_background_tokio_command, evaluate_ollama_budget,
    paths::find_in_path, read_system_memory_snapshot, ChatMessageRecord, ChatSessionRecord,
    InlineMediaItem, OllamaBudgetDecision, PineRuntimePaths, ResourceProfile, ResourceSnapshot,
    SafetyPolicy, VramGuard,
};
use pine_creative::find_sculta_binary;
use pine_mcp::{
    shutdown_all_mcp, shutdown_idle_mcp_if_needed, windows_mcp_catalog, WebAgentMcpClient,
    WindowsMcpClient, WindowsMcpToolSpec, MCP_IDLE_SHUTDOWN_SECS,
};
use pine_nle::motion::is_fframes_on_path;
use pine_nle::{run_prompt_to_video, PromptToVideoRequest, PromptToVideoResult, TimelineProject, TrackKind};
use pine_remote::ProbeResult;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, State};
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::Command;

use crate::executor::PineToolExecutor;
use crate::state::{AppSettings, AppState, HealthCard, SystemHealthReport};
use crate::webapps::{
    activate_webapp_managed, evict_hidden_expired, hide_all_webapps_managed, navigate_webapp,
    set_webapp_bounds, sleep_all_webviews, sleep_hidden_webviews, webapp_catalog, WebAppSpec,
};

#[derive(Debug, Clone, Serialize)]
pub struct SystemOverview {
    pub health: SystemHealthReport,
    pub settings: AppSettings,
    pub resource: ResourceSnapshot,
    pub windows_mcp_tools: Vec<WindowsMcpToolSpec>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct ChatEventEnvelope<T: Serialize> {
    session_id: String,
    #[serde(flatten)]
    payload: T,
}

fn default_ollama_health(settings: &AppSettings) -> OllamaHealth {
    OllamaHealth {
        reachable: false,
        model_loaded: false,
        target_model: settings.ollama.model.clone(),
        available_models: Vec::new(),
        flash_attention_env: std::env::var("OLLAMA_FLASH_ATTENTION").ok(),
        message: "Đang kiểm tra nền...".into(),
    }
}

/// Instant filesystem/PATH-only health check (< 5ms, zero process spawns).
pub fn build_fast_health_report(
    paths: &PineRuntimePaths,
    settings: &AppSettings,
    ollama_override: Option<OllamaHealth>,
) -> SystemHealthReport {
    let ollama = ollama_override.unwrap_or_else(|| default_ollama_health(settings));
    let ffmpeg_ok = find_in_path("ffmpeg.exe").is_some() || find_in_path("ffmpeg").is_some();
    let ffprobe_ok = find_in_path("ffprobe.exe").is_some() || find_in_path("ffprobe").is_some();
    let sculta_path = find_sculta_binary();
    let py_bin = paths.resolve_python_bin();
    let win_mcp = WindowsMcpClient::new(paths.clone(), settings.mcp_hub.clone()).resolve_binary();
    let web_fast = WebAgentMcpClient::new(paths.clone(), settings.mcp_hub.clone()).status_fast();
    let fframes_ok = is_fframes_on_path() || paths.resolve_sidecar("fframes.exe").is_some();

    let cards = build_health_cards(
        settings,
        &ollama,
        ffmpeg_ok,
        ffprobe_ok,
        sculta_path.map(|p| p.to_string_lossy().into_owned()),
        py_bin.map(|p| p.to_string_lossy().into_owned()),
        win_mcp.map(|p| p.to_string_lossy().into_owned()),
        web_fast.stealth_browser_path,
        false,
        None,
        fframes_ok,
    );

    SystemHealthReport {
        cards,
        runtime_paths: paths.clone(),
        ollama,
        cached: true,
    }
}

#[allow(clippy::too_many_arguments)]
fn build_health_cards(
    settings: &AppSettings,
    ollama: &OllamaHealth,
    ffmpeg_ok: bool,
    ffprobe_ok: bool,
    sculta_path: Option<String>,
    py_bin: Option<String>,
    win_mcp: Option<String>,
    stealth_path: Option<String>,
    lightpanda_ok: bool,
    lightpanda_runner: Option<String>,
    fframes_ok: bool,
) -> Vec<HealthCard> {
    vec![
        HealthCard {
            id: "ollama".into(),
            name: format!("Ollama ({})", settings.ollama.model),
            ok: ollama.model_loaded,
            status: if ollama.model_loaded { "OK".into() } else if ollama.reachable { "Cảnh báo".into() } else { "Chờ kiểm tra".into() },
            detail: format!(
                "{} (profile={}, num_ctx={}, num_batch={})",
                ollama.message,
                settings.resource_profile.label(),
                settings.resource_profile.base_num_ctx(),
                settings.resource_profile.base_num_batch()
            ),
        },
        HealthCard {
            id: "ffmpeg".into(),
            name: "FFmpeg / FFprobe".into(),
            ok: ffmpeg_ok && ffprobe_ok,
            status: if ffmpeg_ok && ffprobe_ok { "OK".into() } else { "Thiếu".into() },
            detail: format!(
                "ffmpeg={}, ffprobe={}, threads={}",
                ffmpeg_ok,
                ffprobe_ok,
                settings.resource_profile.ffmpeg_threads()
            ),
        },
        HealthCard {
            id: "sculta".into(),
            name: "Sculta 3D".into(),
            ok: sculta_path.is_some(),
            status: if sculta_path.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: sculta_path.unwrap_or_else(|| "Chạy setup-v1-all.ps1".into()),
        },
        HealthCard {
            id: "python_worker".into(),
            name: "Python Worker (Prompt→Video + Edge-TTS)".into(),
            ok: py_bin.is_some(),
            status: if py_bin.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: py_bin.unwrap_or_else(|| "%LOCALAPPDATA%\\PinePlay\\runtime\\.venv".into()),
        },
        HealthCard {
            id: "windows_mcp".into(),
            name: "Windows-MCP (21 tools)".into(),
            ok: win_mcp.is_some(),
            status: if win_mcp.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: format!(
                "{} | Shell/Registry: {}",
                win_mcp.unwrap_or_else(|| "Thiếu binary".into()),
                if settings.mcp_hub.allow_windows_shell_registry { "MỞ (duyệt Vàng)" } else { "KHÓA ĐỎ" }
            ),
        },
        HealthCard {
            id: "stealth_browser".into(),
            name: "Stealth-Browser-MCP".into(),
            ok: stealth_path.is_some(),
            status: if stealth_path.is_some() { "OK".into() } else { "Chưa cài".into() },
            detail: stealth_path.unwrap_or_else(|| "Chưa cài trong runtime uv".into()),
        },
        HealthCard {
            id: "lightpanda".into(),
            name: "Lightpanda MCP (WSL/Docker)".into(),
            ok: lightpanda_ok,
            status: if lightpanda_ok { "OK".into() } else { "Tùy chọn".into() },
            detail: lightpanda_runner.unwrap_or_else(|| "Chưa bật WSL2/Docker (fallback stealth-browser)".into()),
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
            detail: if settings.rustdesk.id_server.is_empty() {
                "Chưa nhập id_server".into()
            } else {
                settings.rustdesk.id_server.clone()
            },
        },
    ]
}

/// Parallel deep probe capped at 1500ms per external check; never blocks UI threads.
pub async fn refresh_health_deep(
    paths: &PineRuntimePaths,
    settings: &AppSettings,
) -> SystemHealthReport {
    let probe_timeout = Duration::from_millis(1500);
    let ollama_client = OllamaClient::new(settings.ollama.clone());
    let web_client = WebAgentMcpClient::new(paths.clone(), settings.mcp_hub.clone());

    let (ollama_res, web_res) = tokio::join!(
        tokio::time::timeout(probe_timeout, ollama_client.health_check_with_timeout(probe_timeout)),
        tokio::time::timeout(probe_timeout, web_client.status()),
    );

    let ollama = ollama_res.unwrap_or_else(|_| OllamaHealth {
        reachable: false,
        model_loaded: false,
        target_model: settings.ollama.model.clone(),
        available_models: Vec::new(),
        flash_attention_env: std::env::var("OLLAMA_FLASH_ATTENTION").ok(),
        message: "Ollama quá hạn kiểm tra (1500ms).".into(),
    });
    let web_status = web_res.unwrap_or_else(|_| web_client.status_fast());

    let ffmpeg_ok = find_in_path("ffmpeg.exe").is_some() || find_in_path("ffmpeg").is_some();
    let ffprobe_ok = find_in_path("ffprobe.exe").is_some() || find_in_path("ffprobe").is_some();
    let sculta_path = find_sculta_binary().map(|p| p.to_string_lossy().into_owned());
    let py_bin = paths.resolve_python_bin().map(|p| p.to_string_lossy().into_owned());
    let win_mcp = WindowsMcpClient::new(paths.clone(), settings.mcp_hub.clone())
        .resolve_binary()
        .map(|p| p.to_string_lossy().into_owned());
    let fframes_ok = is_fframes_on_path() || paths.resolve_sidecar("fframes.exe").is_some();

    let cards = build_health_cards(
        settings,
        &ollama,
        ffmpeg_ok,
        ffprobe_ok,
        sculta_path,
        py_bin,
        win_mcp,
        web_status.stealth_browser_path,
        web_status.lightpanda_available,
        web_status.lightpanda_runner,
        fframes_ok,
    );

    SystemHealthReport {
        cards,
        runtime_paths: paths.clone(),
        ollama,
        cached: false,
    }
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

#[tauri::command]
async fn get_resource_status(state: State<'_, AppState>) -> Result<ResourceSnapshot, String> {
    Ok(state.resource_governor.snapshot().await)
}

#[tauri::command]
async fn get_system_overview(state: State<'_, AppState>) -> Result<SystemOverview, String> {
    let health = state.health_cache.read().await.clone();
    let settings = state.settings.read().await.clone();
    let resource = state.resource_governor.snapshot().await;
    Ok(SystemOverview {
        health,
        settings,
        resource,
        windows_mcp_tools: windows_mcp_catalog(),
    })
}

#[tauri::command]
async fn set_resource_profile(
    app: AppHandle,
    state: State<'_, AppState>,
    profile: ResourceProfile,
    studio_only_mode: Option<bool>,
) -> Result<ResourceSnapshot, String> {
    let updated_settings = {
        let mut s = state.settings.write().await;
        s.resource_profile = profile;
        if let Some(so) = studio_only_mode {
            s.studio_only_mode = so;
        }
        s.clone()
    };
    let _ = updated_settings.save_to_disk(&state.runtime_paths);

    let hot_count = if updated_settings.studio_only_mode {
        sleep_all_webviews(&app, &state.webview_manager).await
    } else {
        evict_hidden_expired(
            &app,
            &state.webview_manager,
            Duration::from_secs(profile.hidden_webview_evict_secs()),
            profile.max_hot_webviews(),
        )
        .await
    };

    let snap = state
        .resource_governor
        .refresh_from_os(
            None,
            Some(hot_count),
            None,
            Some(profile),
            Some(updated_settings.studio_only_mode),
        )
        .await;
    let _ = app.emit("resource-status", &snap);
    Ok(snap)
}

#[tauri::command]
async fn webapp_sleep_all(
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<ResourceSnapshot, String> {
    let hot = sleep_all_webviews(&app, &state.webview_manager).await;
    let snap = state
        .resource_governor
        .refresh_from_os(None, Some(hot), None, None, None)
        .await;
    let _ = app.emit("resource-status", &snap);
    Ok(snap)
}

#[tauri::command]
async fn cleanup_ram_and_webviews(
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<Value, String> {
    let ollama_cfg = state.settings.read().await.ollama.clone();
    let unload_res = OllamaClient::new(ollama_cfg.clone()).unload_ram().await;
    let hot = sleep_all_webviews(&app, &state.webview_manager).await;
    let _ = shutdown_all_mcp();
    let snap = state
        .resource_governor
        .refresh_from_os(Some(false), Some(hot), None, None, None)
        .await;
    let _ = app.emit("resource-status", &snap);
    let msg = match unload_res {
        Ok(_) => format!(
            "Đã xả Ollama `{}` (keep_alive: 0), đóng toàn bộ WebView ẩn và dọn MCP. Commit trống: {:.1} GB.",
            ollama_cfg.model,
            snap.avail_pagefile_mb as f64 / 1024.0
        ),
        Err(_) => format!(
            "Đã đóng toàn bộ WebView & dọn MCP (Ollama hiện không nạp hoặc không phản hồi). Commit trống: {:.1} GB.",
            snap.avail_pagefile_mb as f64 / 1024.0
        ),
    };
    Ok(json!({ "ok": true, "message": msg, "resource": snap }))
}

// --- Native Child WebView commands (6 Web Apps, shared UserDataFolder, lazy + LRU eviction) ---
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
    let (profile, studio_only) = {
        let s = state.settings.read().await;
        (s.resource_profile, s.studio_only_mode)
    };
    if studio_only {
        return Err("Đang bật chế độ Studio thuần (tắt Web App nhúng). Hãy tắt công tắc để mở Web App.".into());
    }
    let (resolved, hot_count) = activate_webapp_managed(
        &app,
        &state.runtime_paths,
        &state.webview_manager,
        profile.max_hot_webviews(),
        Duration::from_secs(profile.hidden_webview_evict_secs()),
        &app_id,
        url.as_deref(),
        x,
        y,
        w,
        h,
    )
    .await?;
    let snap = state
        .resource_governor
        .refresh_from_os(None, Some(hot_count), None, None, None)
        .await;
    let _ = app.emit("resource-status", &snap);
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
async fn webapp_navigate(
    app: AppHandle,
    state: State<'_, AppState>,
    app_id: String,
    target: String,
) -> Result<String, String> {
    let url = navigate_webapp(&app, &app_id, &target)?;
    state
        .webview_manager
        .write()
        .await
        .saved_urls
        .insert(app_id.to_ascii_lowercase(), url.clone());
    Ok(url)
}

#[tauri::command]
async fn webapp_hide_all(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    hide_all_webapps_managed(&app, &state.webview_manager).await;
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
async fn assistant_stop(
    session_id: String,
    state: State<'_, AppState>,
) -> Result<bool, String> {
    let map = state.active_cancels.lock().await;
    if let Some(sig) = map.get(&session_id) {
        sig.cancel();
        return Ok(true);
    }
    Ok(false)
}

#[tauri::command]
async fn assistant_chat(
    app: AppHandle,
    session_id: String,
    user_text: String,
    attachments: Option<Vec<String>>,
    state: State<'_, AppState>,
) -> Result<AgentOutcome, String> {
    // Serialize calls per session_id so overlapping requests can NEVER swallow replies
    let session_guard = state.session_mutex(&session_id).await.lock_owned().await;
    let settings = state.settings.read().await.clone();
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

    // Load recent messages BEFORE persisting current user message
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

    // Pre-flight ResourceGovernor OOM check
    let mem0 = read_system_memory_snapshot();
    let mut budget = evaluate_ollama_budget(&mem0, settings.resource_profile, false);
    if matches!(budget, OllamaBudgetDecision::Allowed { needs_pre_evict: true, .. }) {
        let _ = app.emit(
            "chat:status",
            json!({
                "session_id": session_id,
                "phase": "reclaiming",
                "message": "Commit RAM thấp — đang tự ngủ WebView ẩn & MCP trước khi gọi AI..."
            }),
        );
        let hot = sleep_hidden_webviews(&app, &state.webview_manager).await;
        let _ = shutdown_all_mcp();
        let snap = state
            .resource_governor
            .refresh_from_os(None, Some(hot), None, None, None)
            .await;
        let _ = app.emit("resource-status", &snap);
        let mem1 = read_system_memory_snapshot();
        budget = evaluate_ollama_budget(&mem1, settings.resource_profile, true);
    }

    let (num_ctx, num_batch, window_turns, keep_alive, badge) = match budget {
        OllamaBudgetDecision::Allowed {
            num_ctx,
            num_batch,
            sliding_window_turns,
            keep_alive,
            ram_saver_badge,
            ..
        } => (num_ctx, num_batch, sliding_window_turns, keep_alive, ram_saver_badge),
        OllamaBudgetDecision::BlockedLowCommit { message, .. } => {
            let _ = state
                .chat_store
                .append_message(&session_id, "assistant", &format!("⚠ {message}"), &[], &[]);
            let _ = state.chat_store.set_status(&session_id, "error");
            let _ = app.emit(
                "chat:done",
                json!({ "session_id": session_id, "status": "blocked" }),
            );
            drop(session_guard);
            return Ok(AgentOutcome::Blocked {
                reply: format!("⚠ {message}"),
                reason: message,
                tool_name: "resource_governor".into(),
                steps_used: 0,
            });
        }
    };

    if let Some(b) = &badge {
        let _ = app.emit(
            "chat:status",
            json!({
                "session_id": session_id,
                "phase": "ram_saver",
                "message": b,
                "ram_saver_badge": b
            }),
        );
    }

    let cancel = CancelSignal::new();
    {
        state
            .active_cancels
            .lock()
            .await
            .insert(session_id.clone(), cancel.clone());
    }

    let llm = OllamaClient::new(settings.ollama.clone());
    let vram = VramGuard::new(&settings.ollama.base_url, &settings.ollama.model);
    let policy = SafetyPolicy {
        allow_windows_shell_registry: settings.mcp_hub.allow_windows_shell_registry,
    };
    let req_opts = LlmRequestOptions {
        num_ctx: Some(num_ctx),
        num_batch: Some(num_batch),
        keep_alive: Some(keep_alive),
    };
    let runner = AgentRunner::new(
        state.registry.clone(),
        Some(vram),
        settings.ollama.cloud_advisor_enabled,
    )
    .with_safety_policy(policy)
    .with_sliding_window(window_turns)
    .with_oom_retry_window(2)
    .with_request_options(req_opts);

    let exec = PineToolExecutor::with_threads(
        state.timeline.clone(),
        settings.mcp_hub,
        state.runtime_paths.clone(),
        settings.workspace_root,
        settings.ollama.base_url.clone(),
        settings.ollama.model.clone(),
        settings.resource_profile.ffmpeg_threads(),
    );

    let app_stream = app.clone();
    let sid_stream = session_id.clone();
    let result = runner
        .run_turn_streaming(&llm, &exec, &history, &llm_user_text, Some(cancel), move |ev| {
            let env = ChatEventEnvelope {
                session_id: sid_stream.clone(),
                payload: &ev,
            };
            let topic = match &ev {
                AgentEvent::Status { .. } => "chat:status",
                AgentEvent::Token { .. } => "chat:token",
                AgentEvent::ToolStep { .. } => "chat:tool_step",
                AgentEvent::Done { .. } => "chat:done",
            };
            let _ = app_stream.emit(topic, env);
        })
        .await;

    state.active_cancels.lock().await.remove(&session_id);

    let outcome = match result {
        Ok(o) => o,
        Err(e) => {
            let err_msg = format!("⛔ Lỗi gọi PineCore-9B: {e}");
            let _ = state
                .chat_store
                .append_message(&session_id, "assistant", &err_msg, &[], &[]);
            let _ = state.chat_store.set_status(&session_id, "error");
            let _ = app.emit(
                "chat:done",
                json!({ "session_id": session_id, "status": "error" }),
            );
            drop(session_guard);
            return Err(e.to_string());
        }
    };

    let (reply_text, inline_media, status_str) = match &outcome {
        AgentOutcome::Completed { reply, inline_media, .. } => {
            (reply.clone(), inline_media.clone(), "idle")
        }
        AgentOutcome::PendingConfirm { reply, inline_media, pending, .. } => {
            state
                .pending_confirmations
                .write()
                .await
                .insert(pending.id.clone(), pending.clone());
            (reply.clone(), inline_media.clone(), "pending_confirm")
        }
        AgentOutcome::Blocked { reply, .. } => (reply.clone(), Vec::new(), "idle"),
        AgentOutcome::MaxStepsReached { reply, inline_media, .. } => {
            (reply.clone(), inline_media.clone(), "idle")
        }
        AgentOutcome::Cancelled { reply, inline_media, .. } => {
            (reply.clone(), inline_media.clone(), "idle")
        }
    };

    let _ = state
        .chat_store
        .append_message(&session_id, "assistant", &reply_text, &[], &inline_media);
    let _ = state.chat_store.set_status(&session_id, status_str);

    let snap = state
        .resource_governor
        .refresh_from_os(Some(true), None, None, None, None)
        .await;
    let _ = app.emit("resource-status", &snap);

    drop(session_guard);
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
        .write()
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

    let settings = state.settings.read().await.clone();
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
    let exec = PineToolExecutor::with_threads(
        state.timeline.clone(),
        settings.mcp_hub,
        state.runtime_paths.clone(),
        settings.workspace_root,
        settings.ollama.base_url.clone(),
        settings.ollama.model.clone(),
        settings.resource_profile.ffmpeg_threads(),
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
                let kind = if lower.ends_with(".mp4") {
                    "video"
                } else if lower.ends_with(".glb") {
                    "glb"
                } else {
                    "image"
                };
                let label = std::path::Path::new(p)
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or(p)
                    .to_string();
                let preview_path = res
                    .payload
                    .get("preview_png_path")
                    .and_then(|v| v.as_str())
                    .map(String::from);
                media.push(InlineMediaItem {
                    kind: kind.into(),
                    path: p.to_string(),
                    label,
                    tool_name: pending.tool_name.clone(),
                    preview_path,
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
    let settings = state.settings.read().await.clone();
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
    request.ffmpeg_threads = Some(settings.resource_profile.ffmpeg_threads());

    let snap_start = state
        .resource_governor
        .refresh_from_os(None, None, Some(true), None, None)
        .await;
    let _ = app.emit("resource-status", &snap_start);

    let app_clone = app.clone();
    let res = run_prompt_to_video(&request, &state.runtime_paths, move |progress| {
        let _ = app_clone.emit("prompt-to-video-progress", progress);
    })
    .await;

    let snap_end = state
        .resource_governor
        .refresh_from_os(None, None, Some(false), None, None)
        .await;
    let _ = app.emit("resource-status", &snap_end);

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
                preview_path: None,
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
                    preview_path: None,
                });
            }
            let warn_suffix = res
                .fallback_warning
                .as_deref()
                .map(|w| format!("\n⚠ {w}"))
                .unwrap_or_default();
            let summary = format!(
                "🎬 Đã tạo xong video AI (**{}**, {:.1}s, `{}`).{warn_suffix}",
                res.tts_engine.as_deref().unwrap_or(&request.voice),
                res.duration_sec.unwrap_or(0.0),
                res.encoder.as_deref().unwrap_or("libx264")
            );
            let _ = state.chat_store.append_message(sid, "assistant", &summary, &[], &media);
        }
    }

    Ok(res)
}

#[tauri::command]
async fn unload_ollama_ram(app: AppHandle, state: State<'_, AppState>) -> Result<String, String> {
    let settings = state.settings.read().await.clone();
    let llm = OllamaClient::new(settings.ollama.clone());
    llm.unload_ram().await.map_err(|e| e.to_string())?;
    let snap = state
        .resource_governor
        .refresh_from_os(Some(false), None, None, None, None)
        .await;
    let _ = app.emit("resource-status", &snap);
    Ok(format!(
        "Đã gửi lệnh giải phóng VRAM/RAM (keep_alive: 0) cho `{}`.",
        settings.ollama.model
    ))
}

#[tauri::command]
async fn get_settings(state: State<'_, AppState>) -> Result<AppSettings, String> {
    Ok(state.settings.read().await.clone())
}

#[tauri::command]
async fn save_settings(
    app: AppHandle,
    new_settings: AppSettings,
    state: State<'_, AppState>,
) -> Result<AppSettings, String> {
    {
        *state.settings.write().await = new_settings.clone();
    }
    let _ = new_settings.save_to_disk(&state.runtime_paths);
    let hot_count = if new_settings.studio_only_mode {
        sleep_all_webviews(&app, &state.webview_manager).await
    } else {
        state.webview_manager.read().await.hot_count()
    };
    let snap = state
        .resource_governor
        .refresh_from_os(
            None,
            Some(hot_count),
            None,
            Some(new_settings.resource_profile),
            Some(new_settings.studio_only_mode),
        )
        .await;
    let _ = app.emit("resource-status", &snap);
    Ok(new_settings)
}

#[tauri::command]
async fn check_system_health(
    app: AppHandle,
    state: State<'_, AppState>,
    force_deep: Option<bool>,
) -> Result<SystemHealthReport, String> {
    if force_deep != Some(true) {
        return Ok(state.health_cache.read().await.clone());
    }
    let settings = state.settings.read().await.clone();
    let fresh = refresh_health_deep(&state.runtime_paths, &settings).await;
    *state.health_cache.write().await = fresh.clone();
    let _ = app.emit("health-updated", &fresh);
    Ok(fresh)
}

#[tauri::command]
async fn run_setup_v1_all(app: AppHandle, state: State<'_, AppState>) -> Result<Value, String> {
    let script = state
        .runtime_paths
        .resolve_setup_script()
        .ok_or_else(|| "Không tìm thấy scripts/setup-v1-all.ps1.".to_string())?;
    let mut cmd = Command::new("powershell");
    configure_background_tokio_command(&mut cmd, true);
    let mut child = cmd
        .args(["-ExecutionPolicy", "Bypass", "-File"])
        .arg(&script)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("Không chạy được setup-v1-all.ps1: {e}"))?;
    let _ = assign_tokio_child_to_global_job(&child);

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
    let rd = state.settings.read().await.rustdesk.clone();
    Ok(rd.probe_id_server(3000).await)
}

#[tauri::command]
async fn launch_rustdesk(state: State<'_, AppState>) -> Result<String, String> {
    let rd = state.settings.read().await.rustdesk.clone();
    rd.launch_rustdesk()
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
    let cur = env!("CARGO_PKG_VERSION");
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
            "current_version": cur,
            "update_available": false,
            "message": "Bản build hiện chưa gắn khóa ký TAURI_SIGNING_PRIVATE_KEY. Hãy kiểm tra bản mới tại GitHub Releases."
        }));
    }
    use tauri_plugin_updater::UpdaterExt;
    match app.updater().map_err(|e| e.to_string())?.check().await {
        Ok(Some(update)) => Ok(json!({
            "ok": true,
            "configured": true,
            "current_version": cur,
            "update_available": true,
            "version": update.version,
            "body": update.body
        })),
        Ok(None) => Ok(json!({
            "ok": true,
            "configured": true,
            "current_version": cur,
            "update_available": false,
            "message": format!("Bạn đang dùng phiên bản mới nhất (v{cur}).")
        })),
        Err(e) => Ok(json!({
            "ok": false,
            "configured": true,
            "current_version": cur,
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
    let app_state = AppState::new();
    let bg_paths = app_state.runtime_paths.clone();
    let bg_settings = app_state.settings.clone();
    let bg_health = app_state.health_cache.clone();
    let bg_gov = app_state.resource_governor.clone();
    let bg_wv = app_state.webview_manager.clone();

    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_process::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(app_state)
        .setup(move |app| {
            // 1. One-shot background deep health scan (never blocks startup or System tab)
            let handle_h = app.handle().clone();
            let p_h = bg_paths.clone();
            let s_h = bg_settings.clone();
            let hc_h = bg_health.clone();
            tauri::async_runtime::spawn(async move {
                let settings = s_h.read().await.clone();
                let fresh = refresh_health_deep(&p_h, &settings).await;
                *hc_h.write().await = fresh.clone();
                let _ = handle_h.emit("health-updated", &fresh);
            });

            // 2. Background 3-second ResourceGovernor loop
            let handle_r = app.handle().clone();
            let s_r = bg_settings.clone();
            let gov_r = bg_gov.clone();
            let wv_r = bg_wv.clone();
            tauri::async_runtime::spawn(async move {
                let mut tick: u64 = 0;
                loop {
                    tokio::time::sleep(Duration::from_secs(3)).await;
                    tick += 1;
                    let (profile, studio_only, ollama_cfg) = {
                        let s = s_r.read().await;
                        (s.resource_profile, s.studio_only_mode, s.ollama.clone())
                    };
                    let ollama_loaded = if tick % 3 == 0 {
                        Some(
                            OllamaClient::new(ollama_cfg)
                                .is_model_resident(Duration::from_millis(800))
                                .await,
                        )
                    } else {
                        None
                    };
                    let hot_count = evict_hidden_expired(
                        &handle_r,
                        &wv_r,
                        Duration::from_secs(profile.hidden_webview_evict_secs()),
                        profile.max_hot_webviews(),
                    )
                    .await;
                    let _ = shutdown_idle_mcp_if_needed(MCP_IDLE_SHUTDOWN_SECS);
                    let snap = gov_r
                        .refresh_from_os(
                            ollama_loaded,
                            Some(hot_count),
                            None,
                            Some(profile),
                            Some(studio_only),
                        )
                        .await;
                    let _ = handle_r.emit("resource-status", &snap);
                }
            });

            // 3. Optional smoke-test hook to measure 1 live child WebView2 RAM tree
            if let Ok(smoke_id) = std::env::var("PINEPLAY_SMOKE_WEBAPP") {
                let trimmed = smoke_id.trim().to_string();
                if !trimmed.is_empty() {
                    let handle_s = app.handle().clone();
                    let p_s = bg_paths.clone();
                    let wv_s = bg_wv.clone();
                    let gov_s = bg_gov.clone();
                    tauri::async_runtime::spawn(async move {
                        tokio::time::sleep(Duration::from_secs(2)).await;
                        if let Ok((_, hot)) = activate_webapp_managed(
                            &handle_s,
                            &p_s,
                            &wv_s,
                            1,
                            Duration::from_secs(60),
                            &trimmed,
                            None,
                            200.0,
                            40.0,
                            800.0,
                            600.0,
                        )
                        .await
                        {
                            let snap = gov_s
                                .refresh_from_os(None, Some(hot), None, None, None)
                                .await;
                            let _ = handle_s.emit("resource-status", &snap);
                        }
                    });
                }
            }

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_runtime_paths,
            list_webapps,
            list_windows_mcp_tools,
            get_resource_status,
            get_system_overview,
            set_resource_profile,
            webapp_sleep_all,
            cleanup_ram_and_webviews,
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
            assistant_stop,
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
        .expect("error while running PinePlay v1.0.1 Tauri application");
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::webapps::{build_search_url, profile_dir_for, webapp_catalog, WebviewManager};
    use pine_core::ToolCall;
    use pine_mcp::McpHubConfig;
    use std::sync::Arc;
    use std::time::Instant;
    use tokio::sync::Mutex;

    #[test]
    fn tauri_v1_config_and_6_native_webapps_valid() {
        let root = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        let conf_str = std::fs::read_to_string(root.join("tauri.conf.json"))
            .expect("tauri.conf.json must exist");
        let conf: Value = serde_json::from_str(&conf_str).expect("valid JSON");
        assert_eq!(conf["version"], "1.0.1");
        assert_eq!(conf["build"]["frontendDist"], "../dist");

        let apps = webapp_catalog();
        assert_eq!(apps.len(), 6);
        let ids: Vec<&str> = apps.iter().map(|a| a.id).collect();
        assert_eq!(ids, vec!["youtube", "tiktok", "facebook", "messenger", "discord", "github"]);
        assert!(build_search_url("youtube", "lofi chill").contains("search_query=lofi+chill"));
        assert!(build_search_url("github", "tauri").contains("github.com/search?q=tauri"));

        let paths = PineRuntimePaths::with_root("C:/FakeLocal/PinePlay");
        let yt_dir = profile_dir_for(&paths, "youtube");
        let dc_dir = profile_dir_for(&paths, "discord");
        assert_eq!(yt_dir, dc_dir, "All 6 WebApps must share one UserDataFolder");
        assert!(dc_dir.to_string_lossy().ends_with("shared"));
    }

    #[test]
    fn webview_manager_eco_evicts_to_1_and_saves_url_and_60s_timeout() {
        let mut mgr = WebviewManager::new();
        let t0 = Instant::now();
        mgr.mark_active("youtube", "https://www.youtube.com/watch?v=abc", t0);
        assert_eq!(mgr.hot_count(), 1);

        // Opening github while Eco max_hot=1 must evict youtube and retain URL
        let evict = mgr.plan_evictions(1, Duration::from_secs(60), t0 + Duration::from_secs(5), Some("github"));
        assert_eq!(evict, vec!["youtube".to_string()]);
        mgr.record_evicted("youtube", Some("https://www.youtube.com/watch?v=abc".into()));
        assert_eq!(
            mgr.last_saved_url("youtube").as_deref(),
            Some("https://www.youtube.com/watch?v=abc")
        );

        mgr.mark_active("github", "https://github.com/rust-lang", t0 + Duration::from_secs(5));
        mgr.mark_all_hidden(t0 + Duration::from_secs(10));
        // Before 60s -> keep
        assert!(mgr.plan_evictions(1, Duration::from_secs(60), t0 + Duration::from_secs(40), None).is_empty());
        // After 60s -> evict
        let expired = mgr.plan_evictions(1, Duration::from_secs(60), t0 + Duration::from_secs(75), None);
        assert_eq!(expired, vec!["github".to_string()]);
    }

    #[tokio::test]
    async fn health_cache_returns_under_50ms_during_slow_background_task() {
        let tmp = tempfile::tempdir().unwrap();
        let paths = PineRuntimePaths::with_root(tmp.path());
        let settings = AppSettings::default();
        let cache = Arc::new(tokio::sync::RwLock::new(build_fast_health_report(
            &paths, &settings, None,
        )));
        let slow_lock = Arc::new(Mutex::new(()));
        let slow_clone = slow_lock.clone();
        let bg = tokio::spawn(async move {
            let _guard = slow_clone.lock().await;
            tokio::time::sleep(Duration::from_millis(250)).await;
        });
        tokio::time::sleep(Duration::from_millis(10)).await;

        let t0 = Instant::now();
        let snap = cache.read().await.clone();
        let elapsed_ms = t0.elapsed().as_secs_f64() * 1000.0;
        assert!(snap.cards.len() >= 11);
        assert!(elapsed_ms < 50.0, "HealthCache took {elapsed_ms:.2}ms (expected <50ms)");
        bg.await.unwrap();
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
