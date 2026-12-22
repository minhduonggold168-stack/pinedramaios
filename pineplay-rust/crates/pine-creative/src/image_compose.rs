use std::path::Path;

use ab_glyph::{FontArc, PxScale};
use image::imageops::{overlay, resize, FilterType};
use image::{Rgba, RgbaImage};
use imageproc::drawing::{draw_filled_rect_mut, draw_text_mut};
use imageproc::rect::Rect;
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImageComposeRequest {
    pub canvas_size: String,
    pub layers: Vec<Value>,
    pub output_path: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImageComposeResult {
    pub ok: bool,
    pub width: u32,
    pub height: u32,
    pub output_path: String,
    pub layers_applied: usize,
    pub font_used: Option<String>,
    pub warnings: Vec<String>,
}

fn parse_canvas(size: &str) -> (u32, u32) {
    match size.split_once('x') {
        Some((w, h)) => (
            w.trim().parse().unwrap_or(1280).clamp(64, 4096),
            h.trim().parse().unwrap_or(720).clamp(64, 4096),
        ),
        None => (1280, 720),
    }
}

fn parse_hex_color(raw: &str, default: Rgba<u8>) -> Rgba<u8> {
    let hex = raw.trim().trim_start_matches('#');
    match hex.len() {
        6 => {
            let r = u8::from_str_radix(&hex[0..2], 16).ok();
            let g = u8::from_str_radix(&hex[2..4], 16).ok();
            let b = u8::from_str_radix(&hex[4..6], 16).ok();
            if let (Some(r), Some(g), Some(b)) = (r, g, b) {
                Rgba([r, g, b, 255])
            } else {
                default
            }
        }
        8 => {
            let r = u8::from_str_radix(&hex[0..2], 16).ok();
            let g = u8::from_str_radix(&hex[2..4], 16).ok();
            let b = u8::from_str_radix(&hex[4..6], 16).ok();
            let a = u8::from_str_radix(&hex[6..8], 16).ok();
            if let (Some(r), Some(g), Some(b), Some(a)) = (r, g, b, a) {
                Rgba([r, g, b, a])
            } else {
                default
            }
        }
        _ => default,
    }
}

fn load_vietnamese_font() -> Option<(FontArc, String)> {
    let candidates = [
        r"C:\Windows\Fonts\segoeuib.ttf",
        r"C:\Windows\Fonts\segoeui.ttf",
        r"C:\Windows\Fonts\arialbd.ttf",
        r"C:\Windows\Fonts\arial.ttf",
        r"C:\Windows\Fonts\tahomabd.ttf",
        r"C:\Windows\Fonts\tahoma.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ];
    for path in candidates {
        if Path::new(path).exists() {
            if let Ok(bytes) = std::fs::read(path) {
                if let Ok(font) = FontArc::try_from_vec(bytes) {
                    return Some((font, path.to_string()));
                }
            }
        }
    }
    None
}

fn apply_gradient(canvas: &mut RgbaImage, from: Rgba<u8>, to: Rgba<u8>) {
    let (w, h) = canvas.dimensions();
    let max_sum = (w + h).max(1) as f32;
    for (x, y, px) in canvas.enumerate_pixels_mut() {
        let t = (x + y) as f32 / max_sum;
        let r = (from[0] as f32 * (1.0 - t) + to[0] as f32 * t) as u8;
        let g = (from[1] as f32 * (1.0 - t) + to[1] as f32 * t) as u8;
        let b = (from[2] as f32 * (1.0 - t) + to[2] as f32 * t) as u8;
        let a = (from[3] as f32 * (1.0 - t) + to[3] as f32 * t) as u8;
        *px = Rgba([r, g, b, a]);
    }
}

fn apply_vignette(canvas: &mut RgbaImage, strength: f32) {
    let (w, h) = canvas.dimensions();
    let cx = w as f32 / 2.0;
    let cy = h as f32 / 2.0;
    let max_d = (cx * cx + cy * cy).sqrt().max(1.0);
    let s = strength.clamp(0.0, 0.95);
    for (x, y, px) in canvas.enumerate_pixels_mut() {
        let dx = x as f32 - cx;
        let dy = y as f32 - cy;
        let dist = (dx * dx + dy * dy).sqrt() / max_d;
        let factor = (1.0 - dist * dist * s).clamp(0.05, 1.0);
        px[0] = (px[0] as f32 * factor) as u8;
        px[1] = (px[1] as f32 * factor) as u8;
        px[2] = (px[2] as f32 * factor) as u8;
    }
}

pub fn compose_image(req: &ImageComposeRequest) -> Result<ImageComposeResult, String> {
    let (width, height) = parse_canvas(&req.canvas_size);
    let mut canvas = RgbaImage::from_pixel(width, height, Rgba([11, 15, 25, 255]));
    let mut warnings = Vec::new();
    let mut layers_applied = 0usize;
    let loaded_font = load_vietnamese_font();
    let font_used = loaded_font.as_ref().map(|(_, p)| p.clone());

    for layer in &req.layers {
        let kind = layer
            .get("type")
            .and_then(|v| v.as_str())
            .unwrap_or("solid")
            .to_ascii_lowercase();

        match kind.as_str() {
            "solid" | "background" => {
                let c = parse_hex_color(
                    layer.get("color").and_then(|v| v.as_str()).unwrap_or("#0b0f19"),
                    Rgba([11, 15, 25, 255]),
                );
                for px in canvas.pixels_mut() {
                    *px = c;
                }
                layers_applied += 1;
            }
            "gradient" => {
                let from = parse_hex_color(
                    layer.get("from").and_then(|v| v.as_str()).unwrap_or("#0f172a"),
                    Rgba([15, 23, 42, 255]),
                );
                let to = parse_hex_color(
                    layer.get("to").and_then(|v| v.as_str()).unwrap_or("#1e3a8a"),
                    Rgba([30, 58, 138, 255]),
                );
                apply_gradient(&mut canvas, from, to);
                layers_applied += 1;
            }
            "rect" | "badge" => {
                let x = layer.get("x").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let y = layer.get("y").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let rw = layer.get("width").and_then(|v| v.as_u64()).unwrap_or(240).max(1) as u32;
                let rh = layer.get("height").and_then(|v| v.as_u64()).unwrap_or(72).max(1) as u32;
                let color = parse_hex_color(
                    layer.get("color").and_then(|v| v.as_str()).unwrap_or("#38bdf8"),
                    Rgba([56, 189, 248, 255]),
                );
                draw_filled_rect_mut(&mut canvas, Rect::at(x, y).of_size(rw, rh), color);
                layers_applied += 1;
            }
            "image" | "overlay" | "sculta_png" => {
                let Some(src_path) = layer
                    .get("path")
                    .or_else(|| layer.get("source"))
                    .and_then(|v| v.as_str())
                else {
                    warnings.push("Layer image thiếu trường `path`.".into());
                    continue;
                };
                match image::open(src_path) {
                    Ok(img) => {
                        let mut rgba = img.to_rgba8();
                        if let (Some(tw), Some(th)) = (
                            layer.get("width").and_then(|v| v.as_u64()),
                            layer.get("height").and_then(|v| v.as_u64()),
                        ) {
                            rgba = resize(
                                &rgba,
                                tw.max(1) as u32,
                                th.max(1) as u32,
                                FilterType::Lanczos3,
                            );
                        }
                        let x = layer.get("x").and_then(|v| v.as_i64()).unwrap_or(0);
                        let y = layer.get("y").and_then(|v| v.as_i64()).unwrap_or(0);
                        overlay(&mut canvas, &rgba, x, y);
                        layers_applied += 1;
                    }
                    Err(e) => warnings.push(format!("Không mở được ảnh overlay `{src_path}`: {e}")),
                }
            }
            "vignette" => {
                let strength = layer
                    .get("strength")
                    .and_then(|v| v.as_f64())
                    .unwrap_or(0.45) as f32;
                apply_vignette(&mut canvas, strength);
                layers_applied += 1;
            }
            "text" => {
                let text = layer.get("text").and_then(|v| v.as_str()).unwrap_or("");
                if text.is_empty() {
                    continue;
                }
                if let Some((font, _)) = &loaded_font {
                    let color = parse_hex_color(
                        layer.get("color").and_then(|v| v.as_str()).unwrap_or("#f8fafc"),
                        Rgba([248, 250, 252, 255]),
                    );
                    let size = layer
                        .get("font_size")
                        .and_then(|v| v.as_f64())
                        .unwrap_or(56.0) as f32;
                    let x = layer.get("x").and_then(|v| v.as_i64()).unwrap_or(48) as i32;
                    let y = layer.get("y").and_then(|v| v.as_i64()).unwrap_or(48) as i32;
                    draw_text_mut(&mut canvas, color, x, y, PxScale::from(size), font, text);
                    layers_applied += 1;
                } else {
                    warnings.push(
                        "Không tìm thấy font hệ thống hỗ trợ tiếng Việt (.ttf); đã bỏ qua layer chữ."
                            .into(),
                    );
                }
            }
            other => warnings.push(format!("Bỏ qua layer chưa hỗ trợ: `{other}`")),
        }
    }

    let out_path = Path::new(&req.output_path);
    if let Some(parent) = out_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("Không thể tạo thư mục xuất ảnh: {e}"))?;
        }
    }
    canvas
        .save(out_path)
        .map_err(|e| format!("Không thể lưu ảnh PNG `{}`: {e}", req.output_path))?;

    Ok(ImageComposeResult {
        ok: true,
        width,
        height,
        output_path: req.output_path.clone(),
        layers_applied,
        font_used,
        warnings,
    })
}
