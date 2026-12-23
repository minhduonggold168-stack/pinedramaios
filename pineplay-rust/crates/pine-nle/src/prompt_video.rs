use std::process::Stdio;

use pine_core::{
    assign_tokio_child_to_global_job, configure_background_tokio_command, PineRuntimePaths,
};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::Command;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PromptToVideoRequest {
    pub mode: String, // "prompt" | "script" | "narrate_video"
    pub prompt: String,
    pub voice: String,
    pub aspect_ratio: String,
    pub output_path: String,
    #[serde(default)]
    pub script_text: Option<String>,
    #[serde(default)]
    pub source_video: Option<String>,
    #[serde(default)]
    pub rate: Option<String>,
    #[serde(default)]
    pub pitch: Option<String>,
    #[serde(default)]
    pub subtitle_style: Option<String>,
    #[serde(default)]
    pub broll_paths: Vec<String>,
    #[serde(default)]
    pub bgm_path: Option<String>,
    #[serde(default)]
    pub preset: Option<String>,
    #[serde(default)]
    pub ollama_url: Option<String>,
    #[serde(default)]
    pub ollama_model: Option<String>,
    #[serde(default)]
    pub ffmpeg_threads: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PromptToVideoProgress {
    pub step: String,
    pub percent: u32,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PromptToVideoResult {
    pub ok: bool,
    pub output_path: Option<String>,
    pub audio_path: Option<String>,
    pub srt_path: Option<String>,
    pub script: Option<String>,
    pub duration_sec: Option<f64>,
    pub encoder: Option<String>,
    #[serde(default)]
    pub tts_engine: Option<String>,
    #[serde(default)]
    pub fallback_warning: Option<String>,
    pub error: Option<String>,
}

pub fn parse_worker_line(line: &str) -> (Option<PromptToVideoProgress>, Option<PromptToVideoResult>) {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(line.trim()) else {
        return (None, None);
    };
    match val.get("type").and_then(|v| v.as_str()) {
        Some("progress") => {
            let p = PromptToVideoProgress {
                step: val.get("step").and_then(|v| v.as_str()).unwrap_or("").into(),
                percent: val.get("percent").and_then(|v| v.as_u64()).unwrap_or(0) as u32,
                message: val.get("message").and_then(|v| v.as_str()).unwrap_or("").into(),
            };
            (Some(p), None)
        }
        Some("result") => {
            let r = PromptToVideoResult {
                ok: val.get("ok").and_then(|v| v.as_bool()).unwrap_or(false),
                output_path: val.get("output_path").and_then(|v| v.as_str()).map(String::from),
                audio_path: val.get("audio_path").and_then(|v| v.as_str()).map(String::from),
                srt_path: val.get("srt_path").and_then(|v| v.as_str()).map(String::from),
                script: val.get("script").and_then(|v| v.as_str()).map(String::from),
                duration_sec: val.get("duration_sec").and_then(|v| v.as_f64()),
                encoder: val.get("encoder").and_then(|v| v.as_str()).map(String::from),
                tts_engine: val.get("tts_engine").and_then(|v| v.as_str()).map(String::from),
                fallback_warning: val.get("fallback_warning").and_then(|v| v.as_str()).map(String::from),
                error: val.get("error").and_then(|v| v.as_str()).map(String::from),
            };
            (None, Some(r))
        }
        _ => (None, None),
    }
}

pub async fn run_prompt_to_video<F>(
    req: &PromptToVideoRequest,
    paths: &PineRuntimePaths,
    mut on_progress: F,
) -> PromptToVideoResult
where
    F: FnMut(PromptToVideoProgress) + Send,
{
    let Some(python_bin) = paths.resolve_python_bin() else {
        return PromptToVideoResult {
            ok: false,
            output_path: None,
            audio_path: None,
            srt_path: None,
            script: None,
            duration_sec: None,
            encoder: None,
            tts_engine: None,
            fallback_warning: None,
            error: Some("Chưa cài Python worker tại %LOCALAPPDATA%\\PinePlay\\runtime\\.venv. Hãy chạy scripts/setup-v1-all.ps1.".into()),
        };
    };

    let worker_dir = paths.resolve_python_worker_dir();
    let nonce = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let job_file = std::env::temp_dir().join(format!(
        "pine_p2v_{}_{nonce}.json",
        std::process::id(),
    ));
    let job_json = match serde_json::to_vec_pretty(req) {
        Ok(b) => b,
        Err(e) => {
            return PromptToVideoResult {
                ok: false, output_path: None, audio_path: None, srt_path: None,
                script: None, duration_sec: None, encoder: None, tts_engine: None,
                fallback_warning: None, error: Some(e.to_string()),
            };
        }
    };
    if let Err(e) = tokio::fs::write(&job_file, job_json).await {
        return PromptToVideoResult {
            ok: false, output_path: None, audio_path: None, srt_path: None,
            script: None, duration_sec: None, encoder: None, tts_engine: None,
            fallback_warning: None, error: Some(e.to_string()),
        };
    }

    let mut cmd = Command::new(&python_bin);
    configure_background_tokio_command(&mut cmd, true);
    cmd.args(["-m", "pine_media_worker", "--job-json"])
        .arg(&job_file)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(dir) = &worker_dir {
        cmd.env("PYTHONPATH", dir);
    }

    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            let _ = tokio::fs::remove_file(&job_file).await;
            return PromptToVideoResult {
                ok: false, output_path: None, audio_path: None, srt_path: None,
                script: None, duration_sec: None, encoder: None, tts_engine: None,
                fallback_warning: None, error: Some(e.to_string()),
            };
        }
    };
    let _ = assign_tokio_child_to_global_job(&child);

    let mut final_result: Option<PromptToVideoResult> = None;
    if let Some(stdout) = child.stdout.take() {
        let mut lines = BufReader::new(stdout).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            let (prog, res) = parse_worker_line(&line);
            if let Some(p) = prog {
                on_progress(p);
            }
            if let Some(r) = res {
                final_result = Some(r);
            }
        }
    }

    let out = child.wait_with_output().await;
    let _ = tokio::fs::remove_file(&job_file).await;

    if let Some(r) = final_result {
        return r;
    }

    let stderr = out
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stderr).into_owned())
        .unwrap_or_default();
    PromptToVideoResult {
        ok: false,
        output_path: None,
        audio_path: None,
        srt_path: None,
        script: None,
        duration_sec: None,
        encoder: None,
        tts_engine: None,
        fallback_warning: None,
        error: Some(if stderr.trim().is_empty() {
            "pine-media-worker kết thúc không trả kết quả JSON.".into()
        } else {
            stderr
        }),
    }
}
