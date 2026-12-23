use std::path::{Path, PathBuf};
use std::process::Stdio;

use pine_core::{assign_tokio_child_to_global_job, configure_background_tokio_command};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::process::Command;

use crate::NleError;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MotionTemplate {
    TiktokCaptions,
    PodcastWaveform,
    LowerThird,
    TitleCard,
    LottieOverlay,
    CustomSvgScene,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MotionGraphicsRequest {
    pub template: MotionTemplate,
    pub aspect_ratio: String,
    pub duration_sec: f64,
    pub fps: u32,
    #[serde(default)]
    pub params: Value,
    pub output_path: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MotionGraphicsResult {
    pub ok: bool,
    pub engine: String,
    pub svg_path: String,
    pub output_path: String,
    pub fframes_installed: bool,
    pub message: String,
    pub install_hint: Option<String>,
}

fn dims_for_aspect(aspect_ratio: &str) -> (u32, u32) {
    match aspect_ratio {
        "9:16" => (1080, 1920),
        "1:1" => (1080, 1080),
        _ => (1920, 1080),
    }
}

fn escape_xml(raw: &str) -> String {
    raw.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

pub fn generate_svg_scene(req: &MotionGraphicsRequest) -> String {
    let (w, h) = dims_for_aspect(&req.aspect_ratio);
    let title = escape_xml(
        req.params
            .get("title")
            .or_else(|| req.params.get("text"))
            .and_then(|v| v.as_str())
            .unwrap_or("PinePlay Motion"),
    );
    let subtitle = escape_xml(
        req.params
            .get("subtitle")
            .and_then(|v| v.as_str())
            .unwrap_or("Thuần Rust • fframes SVG Engine"),
    );
    let accent = req
        .params
        .get("accent")
        .and_then(|v| v.as_str())
        .unwrap_or("#38bdf8");

    let body = match req.template {
        MotionTemplate::TiktokCaptions => {
            let cy = (h as f64 * 0.72) as u32;
            format!(
                r##"<rect x="{x}" y="{ry}" width="{rw}" height="180" rx="28" fill="#09090b" fill-opacity="0.82" stroke="{accent}" stroke-width="4"/>
  <text x="{cx}" y="{cy}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" font-size="68" font-weight="800" fill="#fde047">{title}</text>
  <text x="{cx}" y="{sy}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" font-size="36" fill="#f8fafc">{subtitle}</text>"##,
                x = w / 10,
                rw = w * 8 / 10,
                ry = cy.saturating_sub(95),
                cx = w / 2,
                cy = cy,
                sy = cy + 56,
            )
        }
        MotionTemplate::PodcastWaveform => {
            let mut bars = String::new();
            let bar_count = 16u32;
            let bar_w = (w * 6 / 10) / bar_count;
            let start_x = w * 2 / 10;
            let mid_y = h / 2;
            for i in 0..bar_count {
                let bh = 80 + ((i * 53 + 29) % 240);
                let bx = start_x + i * bar_w;
                let by = mid_y.saturating_sub(bh / 2);
                bars.push_str(&format!(
                    r##"  <rect x="{bx}" y="{by}" width="{bw}" height="{bh}" rx="8" fill="{accent}" fill-opacity="0.9"/>
"##,
                    bw = bar_w.saturating_sub(10).max(8)
                ));
            }
            format!(
                r##"<text x="{cx}" y="{ty}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" font-size="56" font-weight="700" fill="#f8fafc">{title}</text>
{bars}  <text x="{cx}" y="{sy}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" font-size="32" fill="#94a3b8">{subtitle}</text>"##,
                cx = w / 2,
                ty = h / 4,
                sy = h * 3 / 4
            )
        }
        MotionTemplate::LowerThird => {
            let ly = h.saturating_sub(240);
            format!(
                r##"<rect x="72" y="{ly}" width="{lw}" height="150" rx="18" fill="#0f172a" fill-opacity="0.92"/>
  <rect x="72" y="{ly}" width="12" height="150" rx="6" fill="{accent}"/>
  <text x="112" y="{ty}" font-family="Segoe UI, Arial, sans-serif" font-size="52" font-weight="700" fill="#ffffff">{title}</text>
  <text x="112" y="{sy}" font-family="Segoe UI, Arial, sans-serif" font-size="30" fill="#cbd5e1">{subtitle}</text>"##,
                lw = (w / 2).max(560).min(w.saturating_sub(144)),
                ty = ly + 68,
                sy = ly + 116
            )
        }
        MotionTemplate::TitleCard => format!(
            r##"<rect width="{w}" height="{h}" fill="#090d16"/>
  <circle cx="{cx}" cy="{cy}" r="{r}" fill="{accent}" fill-opacity="0.16"/>
  <text x="{cx}" y="{ty}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" font-size="84" font-weight="800" fill="#ffffff">{title}</text>
  <text x="{cx}" y="{sy}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" font-size="38" fill="#cbd5e1">{subtitle}</text>"##,
            cx = w / 2,
            cy = h / 2,
            r = (w.min(h) / 3),
            ty = h / 2,
            sy = h / 2 + 72
        ),
        MotionTemplate::LottieOverlay => {
            let lottie_ref = escape_xml(
                req.params
                    .get("lottie_path")
                    .and_then(|v| v.as_str())
                    .unwrap_or("overlay.json"),
            );
            format!(
                r##"<rect x="64" y="64" width="{rw}" height="120" rx="20" fill="#1e293b" fill-opacity="0.78" stroke="{accent}" stroke-width="3"/>
  <text x="96" y="138" font-family="Segoe UI, Arial, sans-serif" font-size="36" fill="#f8fafc">Lottie Overlay: {lottie_ref} — {title}</text>"##,
                rw = w.saturating_sub(128)
            )
        }
        MotionTemplate::CustomSvgScene => {
            if let Some(custom) = req.params.get("svg").and_then(|v| v.as_str()) {
                return custom.to_string();
            }
            format!(
                r##"<rect width="{w}" height="{h}" fill="#0b1120"/>
  <text x="{cx}" y="{cy}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" font-size="64" font-weight="700" fill="{accent}">{title}</text>"##,
                cx = w / 2,
                cy = h / 2
            )
        }
    };

    format!(
        r##"<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" data-template="{tpl:?}" data-fps="{fps}" data-duration="{dur:.2}">
  {body}
</svg>
"##,
        tpl = req.template,
        fps = req.fps,
        dur = req.duration_sec
    )
}

pub fn is_fframes_on_path() -> bool {
    pine_core::paths::find_in_path("fframes.exe").is_some()
        || pine_core::paths::find_in_path("fframes").is_some()
}

pub async fn is_fframes_installed() -> bool {
    is_fframes_on_path()
}

pub async fn render_motion_graphics(req: &MotionGraphicsRequest) -> Result<MotionGraphicsResult, NleError> {
    let out_path = PathBuf::from(&req.output_path);
    if let Some(parent) = out_path.parent() {
        if !parent.as_os_str().is_empty() {
            tokio::fs::create_dir_all(parent).await?;
        }
    }

    let svg_path = if out_path.extension().and_then(|e| e.to_str()) == Some("svg") {
        out_path.clone()
    } else {
        out_path.with_extension("svg")
    };

    let svg_content = generate_svg_scene(req);
    tokio::fs::write(&svg_path, svg_content.as_bytes()).await?;

    let fframes_ok = is_fframes_installed().await;
    if fframes_ok {
        let mut cmd = Command::new("fframes");
        configure_background_tokio_command(&mut cmd, true);
        cmd.args([
            "render",
            "--input",
            &svg_path.to_string_lossy(),
            "--output",
            &req.output_path,
            "--fps",
            &req.fps.to_string(),
            "--duration",
            &format!("{:.2}", req.duration_sec),
        ])
        .stdout(Stdio::null())
        .stderr(Stdio::null());
        if let Ok(mut child) = cmd.spawn() {
            let _ = assign_tokio_child_to_global_job(&child);
            if let Ok(st) = child.wait().await {
                if st.success() {
                    return Ok(MotionGraphicsResult {
                        ok: true,
                        engine: "fframes".into(),
                        svg_path: svg_path.to_string_lossy().into_owned(),
                        output_path: req.output_path.clone(),
                        fframes_installed: true,
                        message: format!("Đã render đồ họa chuyển động bằng fframes: {}", req.output_path),
                        install_hint: None,
                    });
                }
            }
        }
    }

    // Fallback: if output is an SVG keep it directly; if video requested try ffmpeg raster/loop fallback
    let ext = out_path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let install_hint = Some(
        "Chưa cài CLI `fframes` (MIT, https://github.com/dmtrKovalenko/fframes). Cài đặt qua `cargo install fframes-cli` hoặc sử dụng scene SVG/FFmpeg overlay mặc định."
            .to_string(),
    );

    if ext == "mp4" || ext == "webm" || ext == "mov" {
        let (w, h) = dims_for_aspect(&req.aspect_ratio);
        let dur_str = format!("{:.2}", req.duration_sec.clamp(1.0, 600.0));
        let mut fb_cmd = Command::new("ffmpeg");
        configure_background_tokio_command(&mut fb_cmd, true);
        fb_cmd
            .args([
                "-y",
                "-threads",
                "4",
                "-f",
                "lavfi",
                "-i",
                &format!("color=c=#0b1120:s={w}x{h}:r={}:d={dur_str}", req.fps),
                "-i",
                &svg_path.to_string_lossy(),
                "-filter_complex",
                "[0:v][1:v]overlay=0:0",
                "-c:v",
                "libx264",
                "-pix_fmt",
                "yuv420p",
                &req.output_path,
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::piped());

        if let Ok(child) = fb_cmd.spawn() {
            let _ = assign_tokio_child_to_global_job(&child);
            if let Ok(o) = child.wait_with_output().await {
                if o.status.success() {
                    return Ok(MotionGraphicsResult {
                        ok: true,
                        engine: "svg+ffmpeg_fallback".into(),
                        svg_path: svg_path.to_string_lossy().into_owned(),
                        output_path: req.output_path.clone(),
                        fframes_installed: false,
                        message: format!(
                            "Đã sinh SVG ({}) và fallback render clip bằng FFmpeg: {}",
                            Path::new(&svg_path).display(),
                            req.output_path
                        ),
                        install_hint,
                    });
                }
            }
        }
    }

    Ok(MotionGraphicsResult {
        ok: true,
        engine: "svg_scene_only".into(),
        svg_path: svg_path.to_string_lossy().into_owned(),
        output_path: svg_path.to_string_lossy().into_owned(),
        fframes_installed: false,
        message: format!(
            "Đã tạo scene đồ họa SVG sẵn sàng cho fframes / Timeline: {}",
            svg_path.display()
        ),
        install_hint,
    })
}
