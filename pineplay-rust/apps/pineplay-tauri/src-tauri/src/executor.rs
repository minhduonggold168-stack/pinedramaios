use std::path::{Path, PathBuf};
use std::sync::Arc;

use pine_ai::agent::{ExecFuture, ToolExecutionResult, ToolExecutor};
use pine_core::{
    assign_tokio_child_to_global_job, configure_background_tokio_command, PineRuntimePaths,
    ToolCall,
};
use pine_creative::{
    compose_image, run_sculta, CraftApp, CraftMcpClient, CraftMcpRequest, ImageComposeRequest,
    ScultaAction, ScultaRequest,
};
use pine_mcp::{McpHubConfig, WebAgentMcpClient, WindowsMcpClient};
use pine_nle::{
    compile_timeline_with_threads, detect_nvenc, execute_render, render_motion_graphics,
    run_prompt_to_video, run_video_analyze, AudioMixConfig, CaptionStyle, CaptionTrack, EffectKind,
    MotionGraphicsRequest, MotionTemplate, PromptToVideoRequest, RenderPreset, SfxEvent,
    TimelineProject, TrackKind, VideoAnalyzeRequest,
};
use serde_json::{json, Value};
use tokio::process::Command;
use tokio::sync::Mutex;

use crate::webapps::build_search_url;

pub struct PineToolExecutor {
    timeline: Arc<Mutex<TimelineProject>>,
    mcp_hub: McpHubConfig,
    runtime_paths: PineRuntimePaths,
    workspace_root: PathBuf,
    ollama_url: String,
    ollama_model: String,
    ffmpeg_threads: u32,
}

impl PineToolExecutor {
    pub fn new(
        timeline: Arc<Mutex<TimelineProject>>,
        mcp_hub: McpHubConfig,
        runtime_paths: PineRuntimePaths,
        workspace_root: impl Into<PathBuf>,
        ollama_url: String,
        ollama_model: String,
    ) -> Self {
        Self::with_threads(
            timeline,
            mcp_hub,
            runtime_paths,
            workspace_root,
            ollama_url,
            ollama_model,
            4,
        )
    }

    pub fn with_threads(
        timeline: Arc<Mutex<TimelineProject>>,
        mcp_hub: McpHubConfig,
        runtime_paths: PineRuntimePaths,
        workspace_root: impl Into<PathBuf>,
        ollama_url: String,
        ollama_model: String,
        ffmpeg_threads: u32,
    ) -> Self {
        Self {
            timeline,
            mcp_hub,
            runtime_paths,
            workspace_root: workspace_root.into(),
            ollama_url,
            ollama_model,
            ffmpeg_threads: ffmpeg_threads.max(1),
        }
    }

    fn resolve_workspace_path(&self, raw: &str) -> Result<PathBuf, String> {
        let candidate = Path::new(raw);
        let full = if candidate.is_absolute() {
            candidate.to_path_buf()
        } else {
            self.workspace_root.join(candidate)
        };
        let norm_root = self
            .workspace_root
            .canonicalize()
            .unwrap_or_else(|_| self.workspace_root.clone());
        let check_target = if full.exists() {
            full.canonicalize().unwrap_or_else(|_| full.clone())
        } else if let Some(parent) = full.parent() {
            let p_norm = parent.canonicalize().unwrap_or_else(|_| parent.to_path_buf());
            p_norm.join(full.file_name().unwrap_or_default())
        } else {
            full.clone()
        };
        if raw.contains("..") && !check_target.starts_with(&norm_root) {
            return Err("Đường dẫn vượt ra ngoài thư mục workspace cho phép.".into());
        }
        Ok(full)
    }

    async fn handle_workspace_code(&self, args: &Value) -> ToolExecutionResult {
        let action = args.get("action").and_then(|v| v.as_str()).unwrap_or("read");
        let path_str = args.get("path").and_then(|v| v.as_str()).unwrap_or(".");
        let content = args.get("content").and_then(|v| v.as_str()).unwrap_or("");

        match action {
            "read" => {
                let target = match self.resolve_workspace_path(path_str) {
                    Ok(p) => p,
                    Err(e) => return ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e})),
                };
                match tokio::fs::read_to_string(&target).await {
                    Ok(text) => ToolExecutionResult::ok(json!({
                        "ok": true,
                        "action": "read",
                        "path": target.to_string_lossy(),
                        "content": text.chars().take(12_000).collect::<String>()
                    })),
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                }
            }
            "patch" => {
                let target = match self.resolve_workspace_path(path_str) {
                    Ok(p) => p,
                    Err(e) => return ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e})),
                };
                if let Some(parent) = target.parent() {
                    let _ = tokio::fs::create_dir_all(parent).await;
                }
                match tokio::fs::write(&target, content.as_bytes()).await {
                    Ok(_) => ToolExecutionResult::ok(json!({
                        "ok": true,
                        "action": "patch",
                        "path": target.to_string_lossy(),
                        "bytes_written": content.len()
                    })),
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                }
            }
            "git_status" => {
                let mut cmd = Command::new("git");
                configure_background_tokio_command(&mut cmd, true);
                cmd.args(["--no-pager", "status", "--short", "--branch"])
                    .current_dir(&self.workspace_root)
                    .stdout(std::process::Stdio::piped())
                    .stderr(std::process::Stdio::piped());
                let out = match cmd.spawn() {
                    Ok(child) => {
                        let _ = assign_tokio_child_to_global_job(&child);
                        child.wait_with_output().await
                    }
                    Err(e) => Err(e),
                };
                match out {
                    Ok(o) => ToolExecutionResult::ok(json!({
                        "ok": o.status.success(),
                        "stdout": String::from_utf8_lossy(&o.stdout),
                        "stderr": String::from_utf8_lossy(&o.stderr)
                    })),
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                }
            }
            "run_test" => {
                let mut cmd = Command::new("cargo");
                configure_background_tokio_command(&mut cmd, true);
                cmd.args(["test", "--workspace"])
                    .current_dir(&self.workspace_root)
                    .stdout(std::process::Stdio::piped())
                    .stderr(std::process::Stdio::piped());
                let out = match cmd.spawn() {
                    Ok(child) => {
                        let _ = assign_tokio_child_to_global_job(&child);
                        child.wait_with_output().await
                    }
                    Err(e) => Err(e),
                };
                match out {
                    Ok(o) => ToolExecutionResult {
                        ok: o.status.success(),
                        exit_code: o.status.code(),
                        payload: json!({
                            "ok": o.status.success(),
                            "stdout": String::from_utf8_lossy(&o.stdout).chars().take(8000).collect::<String>(),
                            "stderr": String::from_utf8_lossy(&o.stderr).chars().take(4000).collect::<String>()
                        }),
                    },
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                }
            }
            other => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": format!("Action chưa hỗ trợ: {other}")})),
        }
    }

    pub async fn run_tool(&self, call: &ToolCall) -> ToolExecutionResult {
        let args = &call.arguments;
        match call.name.as_str() {
            "media_search_play" => {
                let platform = args.get("platform").and_then(|v| v.as_str()).unwrap_or("youtube");
                let query = args.get("query").and_then(|v| v.as_str()).unwrap_or("");
                let target_url = build_search_url(platform, query);
                ToolExecutionResult::ok(json!({
                    "ok": true,
                    "platform": platform,
                    "query": query,
                    "url": target_url,
                    "auto_play": args.get("auto_play").and_then(|v| v.as_bool()).unwrap_or(true),
                    "message": format!("Đã điều hướng Native WebView `{platform}` tới `{target_url}`.")
                }))
            }
            "video_analyze" => {
                let req = VideoAnalyzeRequest {
                    path: args.get("path").and_then(|v| v.as_str()).unwrap_or("").into(),
                    detect_scenes: args.get("detect_scenes").and_then(|v| v.as_bool()).unwrap_or(true),
                    transcribe: args.get("transcribe").and_then(|v| v.as_bool()).unwrap_or(false),
                    audio_peaks: args.get("audio_peaks").and_then(|v| v.as_bool()).unwrap_or(true),
                    output_dossier_path: None,
                };
                match run_video_analyze(&req).await {
                    Ok((dossier, path)) => ToolExecutionResult::ok(json!({
                        "ok": true,
                        "dossier_path": path.to_string_lossy(),
                        "dossier": dossier
                    })),
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                }
            }
            "timeline_create" => {
                let name = args.get("project_name").and_then(|v| v.as_str()).unwrap_or("Untitled");
                let res = args.get("resolution").and_then(|v| v.as_str()).unwrap_or("1920x1080");
                let fps = args.get("fps").and_then(|v| v.as_u64()).unwrap_or(30) as u32;
                let ar = args.get("aspect_ratio").and_then(|v| v.as_str()).unwrap_or("16:9");
                let mut tl = self.timeline.lock().await;
                *tl = TimelineProject::new(name, res, fps, ar);
                ToolExecutionResult::ok(json!({"ok": true, "timeline": *tl}))
            }
            "timeline_add_clip" => {
                let track = match args.get("track").and_then(|v| v.as_str()).unwrap_or("video") {
                    "audio" => TrackKind::Audio,
                    "broll" => TrackKind::Broll,
                    _ => TrackKind::Video,
                };
                let source = args.get("source").and_then(|v| v.as_str()).unwrap_or("");
                let in_sec = args.get("in_sec").and_then(|v| v.as_f64()).unwrap_or(0.0);
                let out_sec = args.get("out_sec").and_then(|v| v.as_f64()).unwrap_or(5.0);
                let at_sec = args.get("at_sec").and_then(|v| v.as_f64()).unwrap_or(0.0);
                let mut tl = self.timeline.lock().await;
                let clip_id = tl.add_clip(track, source, in_sec, out_sec, at_sec);
                ToolExecutionResult::ok(json!({"ok": true, "clip_id": clip_id, "timeline": *tl}))
            }
            "timeline_apply_effect" => {
                let clip_id = args.get("clip_id").and_then(|v| v.as_str()).unwrap_or("");
                let effect_str = args.get("effect").and_then(|v| v.as_str()).unwrap_or("transition_fade");
                let effect: EffectKind = serde_json::from_value(Value::String(effect_str.into()))
                    .unwrap_or(EffectKind::TransitionFade);
                let params = args.get("params").cloned().unwrap_or_else(|| json!({}));
                let mut tl = self.timeline.lock().await;
                if tl.apply_effect(clip_id, effect, params) {
                    ToolExecutionResult::ok(json!({"ok": true, "clip_id": clip_id, "effect": effect_str}))
                } else {
                    ToolExecutionResult::err(Some(1), json!({"ok": false, "error": format!("Không tìm thấy clip `{clip_id}`")}))
                }
            }
            "timeline_add_captions" => {
                let style_str = args.get("style").and_then(|v| v.as_str()).unwrap_or("capcut_bold");
                let style: CaptionStyle = serde_json::from_value(Value::String(style_str.into()))
                    .unwrap_or(CaptionStyle::CapcutBold);
                let srt_path = args.get("srt_path").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let highlight_keywords = args.get("highlight_keywords").and_then(|v| v.as_bool()).unwrap_or(true);
                let mut tl = self.timeline.lock().await;
                tl.captions = Some(CaptionTrack {
                    style,
                    srt_path: srt_path.clone(),
                    highlight_keywords,
                });
                ToolExecutionResult::ok(json!({"ok": true, "srt_path": srt_path, "style": style_str}))
            }
            "timeline_mix_audio" => {
                let bgm_path = args.get("bgm_path").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let ducking_db = args.get("ducking_db").and_then(|v| v.as_f64()).unwrap_or(-12.0);
                let target_lufs = args.get("target_lufs").and_then(|v| v.as_f64()).unwrap_or(-14.0);
                let sfx_events: Vec<SfxEvent> = args
                    .get("sfx_events")
                    .cloned()
                    .and_then(|v| serde_json::from_value(v).ok())
                    .unwrap_or_default();
                let mut tl = self.timeline.lock().await;
                tl.audio_mix = Some(AudioMixConfig {
                    bgm_path,
                    ducking_db,
                    target_lufs,
                    sfx_events,
                });
                ToolExecutionResult::ok(json!({"ok": true, "target_lufs": target_lufs}))
            }
            "timeline_render" => {
                let output_path = args
                    .get("output_path")
                    .and_then(|v| v.as_str())
                    .map(String::from)
                    .unwrap_or_else(|| self.runtime_paths.outputs_dir.join("render.mp4").to_string_lossy().into_owned());
                let preset_str = args.get("preset").and_then(|v| v.as_str()).unwrap_or("proxy_preview");
                let preset = RenderPreset::from_str_name(preset_str).unwrap_or(RenderPreset::ProxyPreview);
                let nvenc = detect_nvenc().await;
                let tl_snapshot = self.timeline.lock().await.clone();
                match compile_timeline_with_threads(
                    &tl_snapshot,
                    &output_path,
                    preset,
                    nvenc,
                    Some(self.ffmpeg_threads),
                ) {
                    Ok(spec) => match execute_render(&spec).await {
                        Ok(msg) => ToolExecutionResult::ok(json!({
                            "ok": true,
                            "output_path": output_path,
                            "uses_nvenc": spec.uses_nvenc,
                            "message": msg
                        })),
                        Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                    },
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                }
            }
            "prompt_to_video" => {
                let output_path = args
                    .get("output_path")
                    .and_then(|v| v.as_str())
                    .map(String::from)
                    .unwrap_or_else(|| {
                        self.runtime_paths
                            .outputs_dir
                            .join("ai_video.mp4")
                            .to_string_lossy()
                            .into_owned()
                    });
                let req = PromptToVideoRequest {
                    mode: args.get("mode").and_then(|v| v.as_str()).unwrap_or("prompt").into(),
                    prompt: args.get("prompt").and_then(|v| v.as_str()).unwrap_or("").into(),
                    voice: args.get("voice").and_then(|v| v.as_str()).unwrap_or("vi-VN-HoaiMyNeural").into(),
                    aspect_ratio: args.get("aspect_ratio").and_then(|v| v.as_str()).unwrap_or("9:16").into(),
                    output_path,
                    script_text: args.get("script_text").and_then(|v| v.as_str()).map(String::from),
                    source_video: args.get("source_video").and_then(|v| v.as_str()).map(String::from),
                    rate: args.get("rate").and_then(|v| v.as_str()).map(String::from),
                    pitch: args.get("pitch").and_then(|v| v.as_str()).map(String::from),
                    subtitle_style: args.get("subtitle_style").and_then(|v| v.as_str()).map(String::from),
                    broll_paths: args
                        .get("broll_paths")
                        .and_then(|v| v.as_array())
                        .map(|arr| arr.iter().filter_map(|x| x.as_str().map(String::from)).collect())
                        .unwrap_or_default(),
                    bgm_path: args.get("bgm_path").and_then(|v| v.as_str()).map(String::from),
                    preset: args.get("preset").and_then(|v| v.as_str()).map(String::from),
                    ollama_url: Some(self.ollama_url.clone()),
                    ollama_model: Some(self.ollama_model.clone()),
                    ffmpeg_threads: Some(self.ffmpeg_threads),
                };
                let res = run_prompt_to_video(&req, &self.runtime_paths, |_| {}).await;
                ToolExecutionResult {
                    ok: res.ok,
                    exit_code: if res.ok { Some(0) } else { Some(1) },
                    payload: serde_json::to_value(res).unwrap_or_default(),
                }
            }
            "motion_graphics_render" => {
                let tpl_str = args.get("template").and_then(|v| v.as_str()).unwrap_or("title_card");
                let template: MotionTemplate = serde_json::from_value(Value::String(tpl_str.into()))
                    .unwrap_or(MotionTemplate::TitleCard);
                let req = MotionGraphicsRequest {
                    template,
                    aspect_ratio: args.get("aspect_ratio").and_then(|v| v.as_str()).unwrap_or("16:9").into(),
                    duration_sec: args.get("duration_sec").and_then(|v| v.as_f64()).unwrap_or(5.0),
                    fps: args.get("fps").and_then(|v| v.as_u64()).unwrap_or(30) as u32,
                    params: args.get("params").cloned().unwrap_or_else(|| json!({})),
                    output_path: args.get("output_path").and_then(|v| v.as_str()).unwrap_or("out/motion.svg").into(),
                };
                match render_motion_graphics(&req).await {
                    Ok(res) => ToolExecutionResult::ok(serde_json::to_value(res).unwrap_or_default()),
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e.to_string()})),
                }
            }
            "image_compose" => {
                let req = ImageComposeRequest {
                    canvas_size: args.get("canvas_size").and_then(|v| v.as_str()).unwrap_or("1280x720").into(),
                    layers: args.get("layers").and_then(|v| v.as_array()).cloned().unwrap_or_default(),
                    output_path: args.get("output_path").and_then(|v| v.as_str()).unwrap_or("out/thumb.png").into(),
                };
                match compose_image(&req) {
                    Ok(res) => ToolExecutionResult::ok(serde_json::to_value(res).unwrap_or_default()),
                    Err(e) => ToolExecutionResult::err(Some(1), json!({"ok": false, "error": e})),
                }
            }
            "sculta_3d" => {
                let action_str = args.get("action").and_then(|v| v.as_str()).unwrap_or("eval_export");
                let action: ScultaAction = serde_json::from_value(Value::String(action_str.into()))
                    .unwrap_or(ScultaAction::EvalExport);
                let req = ScultaRequest {
                    action,
                    script_pipe: args.get("script_pipe").and_then(|v| v.as_str()).unwrap_or("").into(),
                    output_path: args.get("output_path").and_then(|v| v.as_str()).unwrap_or("out/model.glb").into(),
                    export_format: args.get("export_format").and_then(|v| v.as_str()).unwrap_or("glb").into(),
                    transparent_png: args.get("transparent_png").and_then(|v| v.as_bool()).unwrap_or(false),
                };
                let resp = run_sculta(&req).await;
                ToolExecutionResult {
                    ok: resp.ok,
                    exit_code: resp.exit_code,
                    payload: serde_json::to_value(resp).unwrap_or_default(),
                }
            }
            "craft_mcp_control" => {
                let app = if args.get("app").and_then(|v| v.as_str()) == Some("filmcraft") {
                    CraftApp::Filmcraft
                } else {
                    CraftApp::Photocraft
                };
                let req = CraftMcpRequest {
                    app,
                    mcp_method: args.get("mcp_method").and_then(|v| v.as_str()).unwrap_or("").into(),
                    args: args.get("args").cloned().unwrap_or_else(|| json!({})),
                };
                let client = CraftMcpClient::new(self.mcp_hub.craft_mcp.clone());
                let payload = client.call(&req).await;
                let ok = payload.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
                ToolExecutionResult {
                    ok,
                    exit_code: if ok { Some(0) } else { None },
                    payload,
                }
            }
            "windows_mcp_action" => {
                let tool_name = args.get("tool_name").and_then(|v| v.as_str()).unwrap_or("");
                let wargs = args.get("args").cloned().unwrap_or_else(|| json!({}));
                let client = WindowsMcpClient::new(self.runtime_paths.clone(), self.mcp_hub.clone());
                let payload = client.call_tool(tool_name, &wargs).await;
                let ok = !payload.get("error").is_some()
                    && payload.get("ok").and_then(|v| v.as_bool()).unwrap_or(true);
                ToolExecutionResult {
                    ok,
                    exit_code: if ok { Some(0) } else { Some(1) },
                    payload,
                }
            }
            "web_agent_mcp" => {
                let action = args.get("action").and_then(|v| v.as_str()).unwrap_or("fetch_markdown");
                let url = args.get("url").and_then(|v| v.as_str()).unwrap_or("");
                let engine = args.get("engine").and_then(|v| v.as_str()).unwrap_or("auto");
                let wargs = args.get("args").cloned().unwrap_or_else(|| json!({}));
                let client = WebAgentMcpClient::new(self.runtime_paths.clone(), self.mcp_hub.clone());
                let payload = client.execute(action, url, &wargs, engine).await;
                let ok = payload.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
                ToolExecutionResult {
                    ok,
                    exit_code: if ok { Some(0) } else { Some(1) },
                    payload,
                }
            }
            "workspace_code" => self.handle_workspace_code(args).await,
            "cloud_advisor" => ToolExecutionResult::err(
                None,
                json!({
                    "ok": false,
                    "error": "cloud_advisor_not_configured",
                    "message": "Chưa cấu hình khóa API dự phòng cho cloud_advisor; PinePlay hoạt động 100% cục bộ."
                }),
            ),
            unknown => ToolExecutionResult::err(
                Some(1),
                json!({"ok": false, "error": format!("Công cụ không hỗ trợ: {unknown}")}),
            ),
        }
    }
}

impl ToolExecutor for PineToolExecutor {
    fn execute<'a>(&'a self, call: &'a ToolCall) -> ExecFuture<'a> {
        Box::pin(async move { self.run_tool(call).await })
    }
}
