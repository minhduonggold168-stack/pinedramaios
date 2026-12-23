use std::path::{Path, PathBuf};
use std::process::Stdio;

use pine_core::{assign_tokio_child_to_global_job, configure_background_tokio_command};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::process::Command;

use crate::NleError;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VideoAnalyzeRequest {
    pub path: String,
    pub detect_scenes: bool,
    pub transcribe: bool,
    pub audio_peaks: bool,
    #[serde(default)]
    pub output_dossier_path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SceneCut {
    pub index: usize,
    pub time_sec: f64,
    pub score: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AudioPeak {
    pub time_sec: Option<f64>,
    pub peak_db: f64,
    pub integrated_lufs: Option<f64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TranscriptSegment {
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VideoDossier {
    pub source_path: String,
    pub duration_sec: f64,
    pub width: u32,
    pub height: u32,
    pub fps: f64,
    pub video_codec: Option<String>,
    pub audio_codec: Option<String>,
    pub scenes: Vec<SceneCut>,
    pub audio_peaks: Vec<AudioPeak>,
    pub integrated_lufs: Option<f64>,
    pub transcript: Vec<TranscriptSegment>,
    pub warnings: Vec<String>,
}

fn parse_fraction_fps(raw: &str) -> f64 {
    if let Some((num, den)) = raw.split_once('/') {
        let n: f64 = num.trim().parse().unwrap_or(0.0);
        let d: f64 = den.trim().parse().unwrap_or(1.0);
        if d > 0.0 {
            return (n / d * 100.0).round() / 100.0;
        }
    }
    raw.trim().parse().unwrap_or(0.0)
}

pub fn parse_ffprobe_json(raw: &str) -> Result<(f64, u32, u32, f64, Option<String>, Option<String>), NleError> {
    let v: Value = serde_json::from_str(raw)?;
    let duration_sec = v
        .get("format")
        .and_then(|f| f.get("duration"))
        .and_then(|d| d.as_str().and_then(|s| s.parse::<f64>().ok()).or_else(|| d.as_f64()))
        .unwrap_or(0.0);

    let mut width = 0u32;
    let mut height = 0u32;
    let mut fps = 0.0f64;
    let mut video_codec = None;
    let mut audio_codec = None;

    if let Some(streams) = v.get("streams").and_then(|s| s.as_array()) {
        for s in streams {
            let codec_type = s.get("codec_type").and_then(|c| c.as_str()).unwrap_or("");
            if codec_type == "video" && video_codec.is_none() {
                width = s.get("width").and_then(|w| w.as_u64()).unwrap_or(0) as u32;
                height = s.get("height").and_then(|h| h.as_u64()).unwrap_or(0) as u32;
                let fps_str = s
                    .get("r_frame_rate")
                    .or_else(|| s.get("avg_frame_rate"))
                    .and_then(|f| f.as_str())
                    .unwrap_or("0/1");
                fps = parse_fraction_fps(fps_str);
                video_codec = s.get("codec_name").and_then(|c| c.as_str()).map(String::from);
            } else if codec_type == "audio" && audio_codec.is_none() {
                audio_codec = s.get("codec_name").and_then(|c| c.as_str()).map(String::from);
            }
        }
    }

    Ok((duration_sec, width, height, fps, video_codec, audio_codec))
}

pub fn parse_scdet_stderr(stderr: &str) -> Vec<SceneCut> {
    let re = Regex::new(r"lavfi\.scd\.score:\s*([0-9]+(?:\.[0-9]+)?)\s*,\s*lavfi\.scd\.time:\s*([0-9]+(?:\.[0-9]+)?)")
        .expect("valid scdet regex");
    re.captures_iter(stderr)
        .enumerate()
        .filter_map(|(idx, cap)| {
            let score = cap.get(1)?.as_str().parse::<f64>().ok()?;
            let time_sec = cap.get(2)?.as_str().parse::<f64>().ok()?;
            Some(SceneCut {
                index: idx + 1,
                time_sec,
                score,
            })
        })
        .collect()
}

pub fn parse_audio_stderr(stderr: &str) -> (Vec<AudioPeak>, Option<f64>) {
    let lufs_re = Regex::new(r"I:\s*(-?[0-9]+(?:\.[0-9]+)?)\s*LUFS").expect("valid lufs regex");
    let peak_re = Regex::new(r"Peak level dB:\s*(-?[0-9]+(?:\.[0-9]+)?|inf|-inf)")
        .expect("valid peak regex");
    let time_peak_re = Regex::new(r"t:\s*([0-9]+(?:\.[0-9]+)?).*?M:\s*(-?[0-9]+(?:\.[0-9]+)?)")
        .expect("valid ebur128 regex");

    let integrated_lufs = lufs_re
        .captures_iter(stderr)
        .last()
        .and_then(|c| c.get(1)?.as_str().parse::<f64>().ok());

    let mut peaks = Vec::new();
    for cap in time_peak_re.captures_iter(stderr) {
        if let (Some(t_m), Some(m_m)) = (cap.get(1), cap.get(2)) {
            if let (Ok(time_sec), Ok(momentary)) = (
                t_m.as_str().parse::<f64>(),
                m_m.as_str().parse::<f64>(),
            ) {
                if momentary > -12.0 {
                    peaks.push(AudioPeak {
                        time_sec: Some(time_sec),
                        peak_db: momentary,
                        integrated_lufs,
                    });
                }
            }
        }
    }

    if let Some(cap) = peak_re.captures_iter(stderr).last() {
        if let Some(val_str) = cap.get(1).map(|m| m.as_str()) {
            if let Ok(peak_db) = val_str.parse::<f64>() {
                if peak_db.is_finite() {
                    peaks.push(AudioPeak {
                        time_sec: None,
                        peak_db,
                        integrated_lufs,
                    });
                }
            }
        }
    }

    (peaks, integrated_lufs)
}

async fn check_whisper_cli() -> Option<PathBuf> {
    for candidate in ["whisper-cli", "whisper-cli.exe"] {
        if let Some(found) = pine_core::paths::find_in_path(candidate) {
            return Some(found);
        }
    }
    None
}

pub async fn run_video_analyze(req: &VideoAnalyzeRequest) -> Result<(VideoDossier, PathBuf), NleError> {
    let source = Path::new(&req.path);
    if !source.exists() {
        return Err(NleError::InvalidInput(format!(
            "Không tìm thấy tệp video: {}",
            req.path
        )));
    }

    let mut warnings = Vec::new();

    // 1. ffprobe metadata
    let mut probe_cmd = Command::new("ffprobe");
    configure_background_tokio_command(&mut probe_cmd, true);
    probe_cmd
        .args([
            "-v",
            "quiet",
            "-print_format",
            "json",
            "-show_format",
            "-show_streams",
            &req.path,
        ])
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let probe_child = probe_cmd.spawn().map_err(|e| NleError::CommandFailed {
        cmd: "ffprobe".into(),
        message: e.to_string(),
    })?;
    let _ = assign_tokio_child_to_global_job(&probe_child);
    let probe_out = probe_child
        .wait_with_output()
        .await
        .map_err(|e| NleError::CommandFailed {
            cmd: "ffprobe".into(),
            message: e.to_string(),
        })?;
    if !probe_out.status.success() {
        return Err(NleError::CommandFailed {
            cmd: "ffprobe".into(),
            message: String::from_utf8_lossy(&probe_out.stderr).into_owned(),
        });
    }
    let (duration_sec, width, height, fps, video_codec, audio_codec) =
        parse_ffprobe_json(&String::from_utf8_lossy(&probe_out.stdout))?;

    // 2. Scene detection via ffmpeg scdet
    let mut scenes = Vec::new();
    if req.detect_scenes {
        let mut sc_cmd = Command::new("ffmpeg");
        configure_background_tokio_command(&mut sc_cmd, true);
        sc_cmd
            .args([
                "-hide_banner",
                "-threads",
                "4",
                "-i",
                &req.path,
                "-vf",
                "scdet=threshold=10:sc_pass=1",
                "-an",
                "-f",
                "null",
                "-",
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        match sc_cmd.spawn() {
            Ok(child) => {
                let _ = assign_tokio_child_to_global_job(&child);
                match child.wait_with_output().await {
                    Ok(out) => {
                        scenes = parse_scdet_stderr(&String::from_utf8_lossy(&out.stderr));
                    }
                    Err(e) => warnings.push(format!("Bỏ qua dò chuyển cảnh (scdet): {e}")),
                }
            }
            Err(e) => warnings.push(format!("Bỏ qua dò chuyển cảnh (scdet): {e}")),
        }
    }

    // 3. Audio peaks & integrated LUFS via ebur128 + astats
    let mut audio_peaks = Vec::new();
    let mut integrated_lufs = None;
    if req.audio_peaks && audio_codec.is_some() {
        let mut aud_cmd = Command::new("ffmpeg");
        configure_background_tokio_command(&mut aud_cmd, true);
        aud_cmd
            .args([
                "-hide_banner",
                "-threads",
                "4",
                "-i",
                &req.path,
                "-af",
                "ebur128=framelog=verbose,astats=metadata=1:reset=0",
                "-vn",
                "-f",
                "null",
                "-",
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        match aud_cmd.spawn() {
            Ok(child) => {
                let _ = assign_tokio_child_to_global_job(&child);
                match child.wait_with_output().await {
                    Ok(out) => {
                        let (peaks, lufs) = parse_audio_stderr(&String::from_utf8_lossy(&out.stderr));
                        audio_peaks = peaks;
                        integrated_lufs = lufs;
                    }
                    Err(e) => warnings.push(format!("Bỏ qua phân tích âm thanh (ebur128/astats): {e}")),
                }
            }
            Err(e) => warnings.push(format!("Bỏ qua phân tích âm thanh (ebur128/astats): {e}")),
        }
    }

    // 4. Optional whisper-cli transcription adapter
    let transcript = Vec::new();
    if req.transcribe {
        match check_whisper_cli().await {
            Some(_bin) => {
                warnings.push(
                    "Đã tìm thấy whisper-cli nhưng chưa cấu hình model GGML; hãy chỉ định model whisper trước khi chép lời tự động."
                        .to_string(),
                );
            }
            None => {
                warnings.push(
                    "Chưa cài đặt `whisper-cli` (whisper.cpp): đã tự bỏ qua bước tạo phụ đề từng giây."
                        .to_string(),
                );
            }
        }
    }

    let dossier = VideoDossier {
        source_path: req.path.clone(),
        duration_sec,
        width,
        height,
        fps,
        video_codec,
        audio_codec,
        scenes,
        audio_peaks,
        integrated_lufs,
        transcript,
        warnings,
    };

    let out_path = match &req.output_dossier_path {
        Some(p) if !p.trim().is_empty() => PathBuf::from(p),
        _ => source
            .parent()
            .unwrap_or_else(|| Path::new("."))
            .join("video_dossier.json"),
    };
    if let Some(parent) = out_path.parent() {
        tokio::fs::create_dir_all(parent).await?;
    }
    let json_bytes = serde_json::to_vec_pretty(&dossier)?;
    tokio::fs::write(&out_path, json_bytes).await?;

    Ok((dossier, out_path))
}
