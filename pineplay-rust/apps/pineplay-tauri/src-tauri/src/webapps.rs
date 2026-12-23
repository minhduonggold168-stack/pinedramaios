use std::path::PathBuf;

use pine_core::PineRuntimePaths;
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, LogicalPosition, LogicalSize, Manager, Rect, WebviewUrl};
use url::Url;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WebAppSpec {
    pub id: &'static str,
    pub label: &'static str,
    pub home_url: &'static str,
}

pub const WEB_APPS: &[WebAppSpec] = &[
    WebAppSpec {
        id: "youtube",
        label: "YouTube",
        home_url: "https://www.youtube.com",
    },
    WebAppSpec {
        id: "tiktok",
        label: "TikTok",
        home_url: "https://www.tiktok.com",
    },
    WebAppSpec {
        id: "facebook",
        label: "Facebook",
        home_url: "https://www.facebook.com",
    },
    WebAppSpec {
        id: "messenger",
        label: "Messenger",
        home_url: "https://www.messenger.com",
    },
    WebAppSpec {
        id: "discord",
        label: "Discord",
        home_url: "https://discord.com/app",
    },
    WebAppSpec {
        id: "github",
        label: "GitHub",
        home_url: "https://github.com",
    },
];

pub fn webapp_catalog() -> Vec<WebAppSpec> {
    WEB_APPS.to_vec()
}

pub fn find_webapp(id: &str) -> Option<&'static WebAppSpec> {
    WEB_APPS.iter().find(|w| w.id.eq_ignore_ascii_case(id))
}

pub fn webview_label(app_id: &str) -> String {
    format!("webapp_{}", app_id.to_ascii_lowercase())
}

pub fn profile_dir_for(paths: &PineRuntimePaths, app_id: &str) -> PathBuf {
    paths.webview_profile_dir(&app_id.to_ascii_lowercase())
}

pub fn build_search_url(platform: &str, query: &str) -> String {
    let q = url_encode(query.trim());
    match platform.to_ascii_lowercase().as_str() {
        "youtube" => {
            if q.is_empty() {
                "https://www.youtube.com".into()
            } else {
                format!("https://www.youtube.com/results?search_query={q}")
            }
        }
        "tiktok" => {
            if q.is_empty() {
                "https://www.tiktok.com".into()
            } else {
                format!("https://www.tiktok.com/search?q={q}")
            }
        }
        "facebook" => {
            if q.is_empty() {
                "https://www.facebook.com".into()
            } else {
                format!("https://www.facebook.com/search/top/?q={q}")
            }
        }
        "messenger" => "https://www.messenger.com".into(),
        "discord" => "https://discord.com/app".into(),
        "github" => {
            if q.is_empty() {
                "https://github.com".into()
            } else {
                format!("https://github.com/search?q={q}")
            }
        }
        _ => "https://www.youtube.com".into(),
    }
}

fn url_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len() * 2);
    for b in input.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else if b == b' ' {
            out.push('+');
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

pub fn hide_all_webapps(app: &AppHandle) {
    for spec in WEB_APPS {
        if let Some(wv) = app.get_webview(&webview_label(spec.id)) {
            let _ = wv.hide();
        }
    }
}

pub fn activate_webapp(
    app: &AppHandle,
    paths: &PineRuntimePaths,
    app_id: &str,
    url_override: Option<&str>,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
) -> Result<String, String> {
    let spec = find_webapp(app_id)
        .ok_or_else(|| format!("Web app không hỗ trợ: `{app_id}`"))?;
    let label = webview_label(spec.id);
    let target_str = url_override
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(spec.home_url);
    let target_url = Url::parse(target_str)
        .map_err(|e| format!("URL không hợp lệ `{target_str}`: {e}"))?;

    // Hide all other child webviews so only active web app occupies center stage
    for other in WEB_APPS {
        if other.id != spec.id {
            if let Some(wv) = app.get_webview(&webview_label(other.id)) {
                let _ = wv.hide();
            }
        }
    }

    let bounds_pos = LogicalPosition::new(x.max(0.0), y.max(0.0));
    let bounds_size = LogicalSize::new(w.max(120.0), h.max(120.0));

    if let Some(existing) = app.get_webview(&label) {
        let _ = existing.set_bounds(Rect {
            position: bounds_pos.into(),
            size: bounds_size.into(),
        });
        if url_override.is_some() {
            let _ = existing.navigate(target_url.clone());
        }
        existing.show().map_err(|e| e.to_string())?;
        return Ok(target_url.to_string());
    }

    let main_win = app
        .get_window("main")
        .ok_or_else(|| "Không tìm thấy cửa sổ chính `main`.".to_string())?;
    let profile_dir = profile_dir_for(paths, spec.id);
    let _ = std::fs::create_dir_all(&profile_dir);

    let builder = tauri::webview::WebviewBuilder::new(&label, WebviewUrl::External(target_url.clone()))
        .data_directory(profile_dir);

    main_win
        .add_child(builder, bounds_pos, bounds_size)
        .map_err(|e| format!("Không tạo được Native WebView cho `{}`: {e}", spec.label))?;

    Ok(target_url.to_string())
}

pub fn set_webapp_bounds(app: &AppHandle, app_id: &str, x: f64, y: f64, w: f64, h: f64) -> Result<(), String> {
    let label = webview_label(app_id);
    if let Some(wv) = app.get_webview(&label) {
        wv.set_bounds(Rect {
            position: LogicalPosition::new(x.max(0.0), y.max(0.0)).into(),
            size: LogicalSize::new(w.max(120.0), h.max(120.0)).into(),
        })
        .map_err(|e| e.to_string())?;
    }
    Ok(())
}

pub fn navigate_webapp(app: &AppHandle, app_id: &str, target: &str) -> Result<String, String> {
    let label = webview_label(app_id);
    let parsed = if target.starts_with("http://") || target.starts_with("https://") {
        target.to_string()
    } else {
        build_search_url(app_id, target)
    };
    let url = Url::parse(&parsed).map_err(|e| format!("URL lỗi: {e}"))?;
    if let Some(wv) = app.get_webview(&label) {
        wv.navigate(url.clone()).map_err(|e| e.to_string())?;
    }
    Ok(url.to_string())
}
