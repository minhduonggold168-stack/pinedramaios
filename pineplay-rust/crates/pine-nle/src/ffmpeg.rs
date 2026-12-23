use std::process::Stdio;

use pine_core::{assign_tokio_child_to_global_job, configure_background_tokio_command};
use serde::{Deserialize, Serialize};
use tokio::process::Command;

use crate::timeline::{EffectKind, TimelineClip, TimelineProject, TrackKind};
use crate::NleError;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RenderPreset {
    ProxyPreview,
    MasterNvenc1080p,
    MasterNvenc4k,
}

impl RenderPreset {
    pub fn from_str_name(s: &str) -> Option<Self> {
        match s {
            "proxy_preview" => Some(Self::ProxyPreview),
            "master_nvenc_1080p" => Some(Self::MasterNvenc1080p),
            "master_nvenc_4k" => Some(Self::MasterNvenc4k),
            _ => None,
        }
    }

    pub fn target_size(&self, project: &TimelineProject) -> (u32, u32) {
        match self {
            Self::ProxyPreview => (854, 480),
            Self::MasterNvenc1080p => {
                if project.height > project.width {
                    (1080, 1920)
                } else if project.width == project.height {
                    (1080, 1080)
                } else {
                    (1920, 1080)
                }
            }
            Self::MasterNvenc4k => {
                if project.height > project.width {
                    (2160, 3840)
                } else if project.width == project.height {
                    (2160, 2160)
                } else {
                    (3840, 2160)
                }
            }
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FfmpegCommandSpec {
    pub program: String,
    pub args: Vec<String>,
    pub fallback_args: Vec<String>,
    pub uses_nvenc: bool,
    pub filter_complex: String,
    pub output_path: String,
}

fn escape_filter_path(path: &str) -> String {
    path.replace('\\', "/").replace(':', r"\:").replace('\'', r"\'")
}

fn clip_video_filters(clip: &TimelineClip, width: u32, height: u32, fps: u32) -> Vec<String> {
    let mut filters = vec![format!(
        "scale={width}:{height}:force_original_aspect_ratio=decrease,pad={width}:{height}:(ow-iw)/2:(oh-ih)/2,setsar=1"
    )];

    for eff in &clip.effects {
        match eff.effect {
            EffectKind::ZoomKeyframe => {
                let to_zoom = eff.params.get("to").and_then(|v| v.as_f64()).unwrap_or(1.12).clamp(1.0, 2.5);
                let frames = (clip.duration_sec() * fps as f64).max(1.0) as u32;
                let step = (to_zoom - 1.0) / frames as f64;
                filters.push(format!(
                    "zoompan=z='min(zoom+{step:.5},{to_zoom:.2})':d=1:s={width}x{height}:fps={fps}"
                ));
            }
            EffectKind::BlurMask => {
                let radius = eff.params.get("radius").and_then(|v| v.as_u64()).unwrap_or(10).clamp(1, 50);
                filters.push(format!("boxblur={radius}:1"));
            }
            EffectKind::LutGrade => {
                if let Some(lut_path) = eff.params.get("lut_path").and_then(|v| v.as_str()) {
                    filters.push(format!("lut3d='{}'", escape_filter_path(lut_path)));
                } else {
                    let contrast = eff.params.get("contrast").and_then(|v| v.as_f64()).unwrap_or(1.06);
                    let saturation = eff.params.get("saturation").and_then(|v| v.as_f64()).unwrap_or(1.12);
                    filters.push(format!("eq=contrast={contrast:.2}:saturation={saturation:.2}"));
                }
            }
            EffectKind::SpeedRamp => {
                let factor = eff.params.get("factor").and_then(|v| v.as_f64()).unwrap_or(1.25).clamp(0.25, 4.0);
                filters.push(format!("setpts={}*PTS", 1.0 / factor));
            }
            EffectKind::TransitionFade => {
                let dur = eff.params.get("duration_sec").and_then(|v| v.as_f64()).unwrap_or(0.4).clamp(0.05, 5.0);
                let fade_out_start = (clip.duration_sec() - dur).max(0.0);
                filters.push(format!("fade=t=in:st=0:d={dur:.2},fade=t=out:st={fade_out_start:.2}:d={dur:.2}"));
            }
            EffectKind::JCut | EffectKind::LCut => {}
        }
    }
    filters
}

fn clip_audio_timing_offset_ms(clip: &TimelineClip) -> i64 {
    let mut offset_ms: f64 = clip.at_sec * 1000.0;
    for eff in &clip.effects {
        match eff.effect {
            EffectKind::JCut => {
                let lead = eff.params.get("lead_sec").and_then(|v| v.as_f64()).unwrap_or(0.35);
                offset_ms -= lead * 1000.0;
            }
            EffectKind::LCut => {
                let lag = eff.params.get("lag_sec").and_then(|v| v.as_f64()).unwrap_or(0.35);
                offset_ms += lag * 1000.0;
            }
            _ => {}
        }
    }
    offset_ms.max(0.0).round() as i64
}

pub fn compile_timeline(
    project: &TimelineProject,
    output_path: &str,
    preset: RenderPreset,
    nvenc_available: bool,
) -> Result<FfmpegCommandSpec, NleError> {
    compile_timeline_with_threads(project, output_path, preset, nvenc_available, Some(4))
}

pub fn compile_timeline_with_threads(
    project: &TimelineProject,
    output_path: &str,
    preset: RenderPreset,
    nvenc_available: bool,
    max_threads: Option<u32>,
) -> Result<FfmpegCommandSpec, NleError> {
    if project.clips.is_empty() {
        return Err(NleError::InvalidInput(
            "Timeline chưa có clip nào để xuất video.".into(),
        ));
    }

    let (width, height) = preset.target_size(project);
    let fps = project.fps.max(24);

    let mut inputs: Vec<String> = Vec::new();
    let mut filter_parts: Vec<String> = Vec::new();
    let mut video_indices: Vec<(usize, &TimelineClip)> = Vec::new();
    let mut broll_indices: Vec<(usize, &TimelineClip)> = Vec::new();
    let mut audio_indices: Vec<(usize, &TimelineClip)> = Vec::new();

    for clip in &project.clips {
        let idx = video_indices.len() + broll_indices.len() + audio_indices.len();
        if clip.is_still_image() {
            inputs.push("-loop".into());
            inputs.push("1".into());
            inputs.push("-t".into());
            inputs.push(format!("{:.3}", clip.duration_sec()));
            inputs.push("-i".into());
            inputs.push(clip.source.clone());
        } else {
            if clip.in_sec > 0.0 {
                inputs.push("-ss".into());
                inputs.push(format!("{:.3}", clip.in_sec));
            }
            inputs.push("-t".into());
            inputs.push(format!("{:.3}", clip.duration_sec()));
            inputs.push("-i".into());
            inputs.push(clip.source.clone());
        }

        match clip.track {
            TrackKind::Video => video_indices.push((idx, clip)),
            TrackKind::Broll => broll_indices.push((idx, clip)),
            TrackKind::Audio => audio_indices.push((idx, clip)),
        }
    }

    let mut next_input_idx = project.clips.len();
    let bgm_input_idx = if let Some(mix) = &project.audio_mix {
        let idx = next_input_idx;
        next_input_idx += 1;
        inputs.push("-i".into());
        inputs.push(mix.bgm_path.clone());
        Some(idx)
    } else {
        None
    };

    let mut sfx_inputs: Vec<(usize, i64, f64)> = Vec::new();
    if let Some(mix) = &project.audio_mix {
        for sfx in &mix.sfx_events {
            if std::path::Path::new(&sfx.sfx_name).exists() {
                let idx = next_input_idx;
                next_input_idx += 1;
                inputs.push("-i".into());
                inputs.push(sfx.sfx_name.clone());
                let delay_ms = (sfx.at_sec.max(0.0) * 1000.0).round() as i64;
                sfx_inputs.push((idx, delay_ms, sfx.gain_db.clamp(-40.0, 12.0)));
            }
        }
    }

    // Base video chain
    let mut current_v_label = "v_base".to_string();
    if video_indices.is_empty() {
        let total = project.total_duration_sec();
        filter_parts.push(format!(
            "color=c=black:s={width}x{height}:r={fps}:d={total:.3}[v_base]"
        ));
    } else if video_indices.len() == 1 {
        let (idx, clip) = video_indices[0];
        let vfs = clip_video_filters(clip, width, height, fps).join(",");
        filter_parts.push(format!("[{idx}:v]{vfs}[v_base]"));
    } else {
        let mut concat_labels = Vec::new();
        for (i, (idx, clip)) in video_indices.iter().enumerate() {
            let lbl = format!("v_seg_{i}");
            let vfs = clip_video_filters(clip, width, height, fps).join(",");
            filter_parts.push(format!("[{idx}:v]{vfs}[{lbl}]"));
            concat_labels.push(format!("[{lbl}]"));
        }
        filter_parts.push(format!(
            "{}concat=n={}:v=1:a=0[v_base]",
            concat_labels.join(""),
            video_indices.len()
        ));
    }

    // B-roll / Sculta transparent PNG / fframes motion clip overlays
    for (i, (idx, clip)) in broll_indices.iter().enumerate() {
        let b_lbl = format!("broll_{i}");
        let out_lbl = format!("v_ov_{i}");
        let start = clip.at_sec;
        let end = clip.at_sec + clip.duration_sec();
        let x = clip
            .effects
            .iter()
            .find_map(|e| e.params.get("x").and_then(|v| v.as_str()))
            .unwrap_or("(W-w)/2");
        let y = clip
            .effects
            .iter()
            .find_map(|e| e.params.get("y").and_then(|v| v.as_str()))
            .unwrap_or("(H-h)/2");
        filter_parts.push(format!(
            "[{idx}:v]scale='min({width},iw)':'min({height},ih)':force_original_aspect_ratio=decrease,format=rgba[{b_lbl}]"
        ));
        filter_parts.push(format!(
            "[{current_v_label}][{b_lbl}]overlay=x={x}:y={y}:enable='between(t,{start:.3},{end:.3})'[{out_lbl}]"
        ));
        current_v_label = out_lbl;
    }

    // Captions burn-in
    if let Some(cap) = &project.captions {
        let escaped = escape_filter_path(&cap.srt_path);
        let out_lbl = "v_sub".to_string();
        if cap.srt_path.to_ascii_lowercase().ends_with(".ass") {
            filter_parts.push(format!("[{current_v_label}]ass='{escaped}'[{out_lbl}]"));
        } else {
            filter_parts.push(format!("[{current_v_label}]subtitles='{escaped}'[{out_lbl}]"));
        }
        current_v_label = out_lbl;
    }

    // Audio mix + ducking + SFX markers + loudnorm=-14 LUFS
    let mut audio_labels: Vec<String> = Vec::new();
    for (i, (idx, clip)) in audio_indices.iter().enumerate() {
        let delay = clip_audio_timing_offset_ms(clip);
        let lbl = format!("a_clip_{i}");
        filter_parts.push(format!("[{idx}:a]adelay={delay}|{delay}[{lbl}]"));
        audio_labels.push(format!("[{lbl}]"));
    }

    if let (Some(bgm_idx), Some(mix)) = (bgm_input_idx, &project.audio_mix) {
        let bgm_gain = mix.ducking_db.clamp(-40.0, 0.0);
        let lbl = "a_bgm".to_string();
        filter_parts.push(format!("[{bgm_idx}:a]volume={bgm_gain:.1}dB[{lbl}]"));
        audio_labels.push(format!("[{lbl}]"));
    }

    for (i, (sfx_idx, delay_ms, gain_db)) in sfx_inputs.iter().enumerate() {
        let lbl = format!("a_sfx_{i}");
        filter_parts.push(format!(
            "[{sfx_idx}:a]adelay={delay_ms}|{delay_ms},volume={gain_db:.1}dB[{lbl}]"
        ));
        audio_labels.push(format!("[{lbl}]"));
    }

    let target_lufs = project
        .audio_mix
        .as_ref()
        .map(|m| m.target_lufs)
        .unwrap_or(-14.0);
    let has_audio_out = !audio_labels.is_empty();
    let final_audio_label = if audio_labels.len() == 1 {
        let single = audio_labels[0].clone();
        filter_parts.push(format!(
            "{single}loudnorm=I={target_lufs:.0}:TP=-1.5:LRA=11[a_out]"
        ));
        Some("[a_out]".to_string())
    } else if audio_labels.len() > 1 {
        let n = audio_labels.len();
        filter_parts.push(format!(
            "{}amix=inputs={n}:duration=longest:dropout_transition=2,loudnorm=I={target_lufs:.0}:TP=-1.5:LRA=11[a_out]",
            audio_labels.join("")
        ));
        Some("[a_out]".to_string())
    } else {
        None
    };

    let filter_complex = filter_parts.join(";");

    let build_args = |use_nvenc: bool| -> Vec<String> {
        let mut args = vec!["-y".to_string()];
        if let Some(t) = max_threads.filter(|&v| v > 0) {
            args.push("-threads".into());
            args.push(t.to_string());
        }
        args.extend(inputs.iter().cloned());
        args.push("-filter_complex".into());
        args.push(filter_complex.clone());
        args.push("-map".into());
        args.push(format!("[{current_v_label}]"));
        if let Some(a_lbl) = &final_audio_label {
            args.push("-map".into());
            args.push(a_lbl.clone());
            args.push("-c:a".into());
            args.push("aac".into());
            args.push("-b:a".into());
            args.push("192k".into());
        } else if has_audio_out {
            args.push("-an".into());
        }
        match preset {
            RenderPreset::ProxyPreview => {
                args.extend([
                    "-c:v".into(),
                    "libx264".into(),
                    "-preset".into(),
                    "ultrafast".into(),
                    "-crf".into(),
                    "28".into(),
                ]);
            }
            RenderPreset::MasterNvenc1080p | RenderPreset::MasterNvenc4k => {
                if use_nvenc {
                    let bitrate = if matches!(preset, RenderPreset::MasterNvenc4k) {
                        "35M"
                    } else {
                        "12M"
                    };
                    args.extend([
                        "-c:v".into(),
                        "h264_nvenc".into(),
                        "-preset".into(),
                        "p5".into(),
                        "-b:v".into(),
                        bitrate.into(),
                    ]);
                } else {
                    let crf = if matches!(preset, RenderPreset::MasterNvenc4k) {
                        "18"
                    } else {
                        "20"
                    };
                    args.extend([
                        "-c:v".into(),
                        "libx264".into(),
                        "-preset".into(),
                        "medium".into(),
                        "-crf".into(),
                        crf.into(),
                    ]);
                }
            }
        }
        args.extend([
            "-pix_fmt".into(),
            "yuv420p".into(),
            "-movflags".into(),
            "+faststart".into(),
            output_path.to_string(),
        ]);
        args
    };

    let uses_nvenc = nvenc_available && !matches!(preset, RenderPreset::ProxyPreview);
    Ok(FfmpegCommandSpec {
        program: "ffmpeg".into(),
        args: build_args(uses_nvenc),
        fallback_args: build_args(false),
        uses_nvenc,
        filter_complex,
        output_path: output_path.to_string(),
    })
}

pub async fn detect_nvenc() -> bool {
    let mut cmd = Command::new("ffmpeg");
    configure_background_tokio_command(&mut cmd, true);
    cmd.args(["-hide_banner", "-encoders"])
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    let Ok(child) = cmd.spawn() else {
        return false;
    };
    let _ = assign_tokio_child_to_global_job(&child);
    match child.wait_with_output().await {
        Ok(o) => String::from_utf8_lossy(&o.stdout).contains("h264_nvenc"),
        Err(_) => false,
    }
}

pub async fn execute_render(spec: &FfmpegCommandSpec) -> Result<String, NleError> {
    let mut cmd = Command::new(&spec.program);
    configure_background_tokio_command(&mut cmd, true);
    cmd.args(&spec.args)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let child = cmd.spawn().map_err(|e| NleError::CommandFailed {
        cmd: spec.program.clone(),
        message: e.to_string(),
    })?;
    let _ = assign_tokio_child_to_global_job(&child);
    let out = child
        .wait_with_output()
        .await
        .map_err(|e| NleError::CommandFailed {
            cmd: spec.program.clone(),
            message: e.to_string(),
        })?;
    if out.status.success() {
        return Ok(format!(
            "Đã xuất video thành công: {} (encoder: {})",
            spec.output_path,
            if spec.uses_nvenc { "h264_nvenc" } else { "libx264" }
        ));
    }
    if spec.uses_nvenc {
        let mut fb_cmd = Command::new(&spec.program);
        configure_background_tokio_command(&mut fb_cmd, true);
        fb_cmd
            .args(&spec.fallback_args)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let fb_child = fb_cmd.spawn().map_err(|e| NleError::CommandFailed {
            cmd: spec.program.clone(),
            message: e.to_string(),
        })?;
        let _ = assign_tokio_child_to_global_job(&fb_child);
        let fb = fb_child
            .wait_with_output()
            .await
            .map_err(|e| NleError::CommandFailed {
                cmd: spec.program.clone(),
                message: e.to_string(),
            })?;
        if fb.status.success() {
            return Ok(format!(
                "h264_nvenc không khả dụng, đã tự fallback sang libx264 và xuất xong: {}",
                spec.output_path
            ));
        }
        return Err(NleError::CommandFailed {
            cmd: spec.program.clone(),
            message: String::from_utf8_lossy(&fb.stderr).into_owned(),
        });
    }
    Err(NleError::CommandFailed {
        cmd: spec.program.clone(),
        message: String::from_utf8_lossy(&out.stderr).into_owned(),
    })
}
