use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use pine_core::PineRuntimePaths;
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, LogicalPosition, LogicalSize, Manager, Rect, WebviewUrl};
use tokio::sync::RwLock;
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

/// All 6 Web Apps share ONE WebView2 `UserDataFolder` so Browser/GPU processes are reused
/// instead of spawning 6x WebView2 process trees.
pub fn profile_dir_for(paths: &PineRuntimePaths, _app_id: &str) -> PathBuf {
    paths.shared_webview_profile_dir()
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

#[derive(Debug, Clone)]
pub struct HotWebviewEntry {
    pub last_used: Instant,
    pub last_url: String,
    pub visible: bool,
}

#[derive(Debug, Default)]
pub struct WebviewManager {
    pub hot: HashMap<String, HotWebviewEntry>,
    pub saved_urls: HashMap<String, String>,
    pub active_id: Option<String>,
}

impl WebviewManager {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn hot_count(&self) -> usize {
        self.hot.len()
    }

    pub fn last_saved_url(&self, app_id: &str) -> Option<String> {
        self.saved_urls.get(&app_id.to_ascii_lowercase()).cloned()
    }

    pub fn mark_active(&mut self, app_id: &str, url: &str, now: Instant) {
        let key = app_id.to_ascii_lowercase();
        for (k, entry) in self.hot.iter_mut() {
            if k != &key {
                entry.visible = false;
            }
        }
        self.saved_urls.insert(key.clone(), url.to_string());
        self.hot.insert(
            key.clone(),
            HotWebviewEntry {
                last_used: now,
                last_url: url.to_string(),
                visible: true,
            },
        );
        self.active_id = Some(key);
    }

    pub fn mark_all_hidden(&mut self, now: Instant) {
        for entry in self.hot.values_mut() {
            if entry.visible {
                entry.visible = false;
                entry.last_used = now;
            }
        }
        self.active_id = None;
    }

    /// Returns app IDs that should be closed to stay within `max_hot` and `hidden_timeout`.
    pub fn plan_evictions(
        &self,
        max_hot: usize,
        hidden_timeout: Duration,
        now: Instant,
        incoming_id: Option<&str>,
    ) -> Vec<String> {
        let incoming = incoming_id.map(|s| s.to_ascii_lowercase());
        let mut to_evict: Vec<String> = Vec::new();

        // 1. Evict hidden webviews past idle timeout
        for (id, entry) in &self.hot {
            if incoming.as_deref() == Some(id.as_str()) {
                continue;
            }
            if !entry.visible && now.saturating_duration_since(entry.last_used) >= hidden_timeout {
                to_evict.push(id.clone());
            }
        }

        // 2. Enforce max_hot (reserve 1 slot for `incoming` if not already hot)
        let incoming_is_new = incoming
            .as_deref()
            .is_some_and(|inc| !self.hot.contains_key(inc));
        let budget = if incoming_is_new {
            max_hot.saturating_sub(1)
        } else {
            max_hot
        };

        let mut remaining: Vec<(String, Instant)> = self
            .hot
            .iter()
            .filter(|(id, _)| {
                !to_evict.contains(id) && incoming.as_deref() != Some(id.as_str())
            })
            .map(|(id, e)| (id.clone(), e.last_used))
            .collect();
        remaining.sort_by_key(|(_, t)| *t);

        let keep_with_incoming = if incoming_is_new { 0 } else if incoming.is_some() { 1 } else { 0 };
        let allowed_others = budget.saturating_sub(keep_with_incoming);
        while remaining.len() > allowed_others {
            let (oldest, _) = remaining.remove(0);
            to_evict.push(oldest);
        }

        to_evict
    }

    pub fn plan_hidden_all(&self) -> Vec<String> {
        self.hot
            .iter()
            .filter(|(id, e)| !e.visible && self.active_id.as_deref() != Some(id.as_str()))
            .map(|(id, _)| id.clone())
            .collect()
    }

    pub fn plan_all(&self) -> Vec<String> {
        self.hot.keys().cloned().collect()
    }

    pub fn record_evicted(&mut self, app_id: &str, saved_url: Option<String>) {
        let key = app_id.to_ascii_lowercase();
        if let Some(entry) = self.hot.remove(&key) {
            self.saved_urls.insert(key.clone(), saved_url.unwrap_or(entry.last_url));
        } else if let Some(u) = saved_url {
            self.saved_urls.insert(key.clone(), u);
        }
        if self.active_id.as_deref() == Some(key.as_str()) {
            self.active_id = None;
        }
    }
}

fn close_webview_ids(app: &AppHandle, ids: &[String]) -> Vec<(String, Option<String>)> {
    let mut results = Vec::new();
    for id in ids {
        let label = webview_label(id);
        let mut last_url = None;
        if let Some(wv) = app.get_webview(&label) {
            last_url = wv.url().ok().map(|u| u.to_string());
            let _ = wv.close();
        }
        results.push((id.clone(), last_url));
    }
    results
}

pub async fn hide_all_webapps_managed(app: &AppHandle, manager: &Arc<RwLock<WebviewManager>>) {
    for spec in WEB_APPS {
        if let Some(wv) = app.get_webview(&webview_label(spec.id)) {
            let url = wv.url().ok().map(|u| u.to_string());
            let _ = wv.hide();
            if let Some(u) = url {
                let mut mgr = manager.write().await;
                mgr.saved_urls.insert(spec.id.to_string(), u.clone());
                if let Some(entry) = mgr.hot.get_mut(spec.id) {
                    entry.last_url = u;
                }
            }
        }
    }
    manager.write().await.mark_all_hidden(Instant::now());
}

pub async fn evict_hidden_expired(
    app: &AppHandle,
    manager: &Arc<RwLock<WebviewManager>>,
    hidden_timeout: Duration,
    max_hot: usize,
) -> usize {
    let ids = {
        let mgr = manager.read().await;
        mgr.plan_evictions(max_hot, hidden_timeout, Instant::now(), None)
    };
    if ids.is_empty() {
        return manager.read().await.hot_count();
    }
    let closed = close_webview_ids(app, &ids);
    let mut mgr = manager.write().await;
    for (id, saved) in closed {
        mgr.record_evicted(&id, saved);
    }
    mgr.hot_count()
}

pub async fn sleep_hidden_webviews(
    app: &AppHandle,
    manager: &Arc<RwLock<WebviewManager>>,
) -> usize {
    let ids = manager.read().await.plan_hidden_all();
    if ids.is_empty() {
        return manager.read().await.hot_count();
    }
    let closed = close_webview_ids(app, &ids);
    let mut mgr = manager.write().await;
    for (id, saved) in closed {
        mgr.record_evicted(&id, saved);
    }
    mgr.hot_count()
}

pub async fn sleep_all_webviews(
    app: &AppHandle,
    manager: &Arc<RwLock<WebviewManager>>,
) -> usize {
    let ids = manager.read().await.plan_all();
    let closed = close_webview_ids(app, &ids);
    // Also safety-close any stray webapp_* webview not tracked in map
    for spec in WEB_APPS {
        if let Some(wv) = app.get_webview(&webview_label(spec.id)) {
            let _ = wv.close();
        }
    }
    let mut mgr = manager.write().await;
    for (id, saved) in closed {
        mgr.record_evicted(&id, saved);
    }
    mgr.hot.clear();
    mgr.active_id = None;
    0
}

#[allow(clippy::too_many_arguments)]
pub async fn activate_webapp_managed(
    app: &AppHandle,
    paths: &PineRuntimePaths,
    manager: &Arc<RwLock<WebviewManager>>,
    max_hot: usize,
    hidden_timeout: Duration,
    app_id: &str,
    url_override: Option<&str>,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
) -> Result<(String, usize), String> {
    let spec = find_webapp(app_id)
        .ok_or_else(|| format!("Web app không hỗ trợ: `{app_id}`"))?;
    let label = webview_label(spec.id);

    let (evict_ids, fallback_saved) = {
        let mgr = manager.read().await;
        (
            mgr.plan_evictions(max_hot, hidden_timeout, Instant::now(), Some(spec.id)),
            mgr.last_saved_url(spec.id),
        )
    };

    let target_str = url_override
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from)
        .or(fallback_saved)
        .unwrap_or_else(|| spec.home_url.to_string());
    let target_url = Url::parse(&target_str)
        .map_err(|e| format!("URL không hợp lệ `{target_str}`: {e}"))?;

    // Evict excess/expired child webviews strictly OUTSIDE manager lock
    if !evict_ids.is_empty() {
        let closed = close_webview_ids(app, &evict_ids);
        let mut mgr = manager.write().await;
        for (id, saved) in closed {
            mgr.record_evicted(&id, saved);
        }
    }

    // Hide remaining other child webviews
    for other in WEB_APPS {
        if other.id != spec.id {
            if let Some(wv) = app.get_webview(&webview_label(other.id)) {
                let u = wv.url().ok().map(|v| v.to_string());
                let _ = wv.hide();
                if let Some(url_str) = u {
                    manager.write().await.saved_urls.insert(other.id.to_string(), url_str);
                }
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
        let hot_count = {
            let mut mgr = manager.write().await;
            mgr.mark_active(spec.id, target_url.as_str(), Instant::now());
            mgr.hot_count()
        };
        return Ok((target_url.to_string(), hot_count));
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

    let hot_count = {
        let mut mgr = manager.write().await;
        mgr.mark_active(spec.id, target_url.as_str(), Instant::now());
        mgr.hot_count()
    };
    Ok((target_url.to_string(), hot_count))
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
