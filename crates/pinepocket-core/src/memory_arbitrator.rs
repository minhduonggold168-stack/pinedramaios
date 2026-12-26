use serde::{Deserialize, Serialize};

use crate::types::IPHONE11_RAM_CEILING_MIB;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActiveTaskKind {
    Idle,
    Browser,
    LocalAi,
    Studio3d,
    VideoExport,
    Vault,
    Models,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MemorySeverity {
    Normal,
    Elevated,
    Critical,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MemorySnapshot {
    pub current_rss_mib: u32,
    pub active_task: ActiveTaskKind,
    pub open_web_tabs: u32,
    pub model_loaded: bool,
    pub kv_cache_active: bool,
    pub received_memory_warning: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoryArbitrationPlan {
    pub severity: MemorySeverity,
    pub ceiling_mib: u32,
    pub suspend_background_web_tabs: bool,
    pub release_webview_snapshots: bool,
    pub flush_llm_kv_cache: bool,
    pub unload_llm_model: bool,
    pub recommended_video_resolution: String,
    pub recommended_3d_clay_mode: bool,
    pub reasons: Vec<String>,
}

/// Coordinates RAM between WKWebView tabs, Gemma 3 1B Q4_K_M, and 3D/Video to keep iPhone 11 peak <= 1.8–2.0 GiB.
pub fn compute_memory_plan(snapshot: &MemorySnapshot) -> MemoryArbitrationPlan {
    let mut suspend_background_web_tabs = false;
    let mut release_webview_snapshots = false;
    let mut flush_llm_kv_cache = false;
    let mut unload_llm_model = false;
    let mut recommended_video_resolution = "1080p".to_string();
    let mut recommended_3d_clay_mode = false;
    let mut severity = MemorySeverity::Normal;
    let mut reasons = Vec::new();

    if matches!(
        snapshot.active_task,
        ActiveTaskKind::LocalAi | ActiveTaskKind::Studio3d | ActiveTaskKind::VideoExport
    ) && snapshot.open_web_tabs > 0
    {
        suspend_background_web_tabs = true;
        release_webview_snapshots = true;
        reasons.push(
            "Tự ngủ tab trình duyệt nền và giải phóng snapshot khi mở AI / 3D / Video.".to_string(),
        );
    }

    if snapshot.active_task == ActiveTaskKind::Browser && snapshot.open_web_tabs >= 4 {
        severity = MemorySeverity::Elevated;
        if snapshot.kv_cache_active {
            flush_llm_kv_cache = true;
            reasons.push("Nhiều tab web nặng (>=4): tự xả KV-cache của Gemma 3 1B.".to_string());
        }
        if snapshot.open_web_tabs >= 5 && snapshot.model_loaded {
            unload_llm_model = true;
            reasons.push(
                "Quá nhiều tab web (>=5): tạm dỡ model Gemma 3 1B để nhường RAM.".to_string(),
            );
        }
    }

    if snapshot.current_rss_mib >= 1650 {
        severity = MemorySeverity::Elevated;
        suspend_background_web_tabs = true;
        release_webview_snapshots = true;
        if snapshot.kv_cache_active {
            flush_llm_kv_cache = true;
        }
        recommended_3d_clay_mode = true;
        reasons.push(format!(
            "RAM đạt {} MiB (>=1650 MiB): xả KV-cache, ngủ tab nền và gợi ý chế độ Clay nhẹ.",
            snapshot.current_rss_mib
        ));
    }

    if snapshot.current_rss_mib >= 1800 {
        severity = MemorySeverity::Critical;
        if snapshot.model_loaded {
            unload_llm_model = true;
        }
        flush_llm_kv_cache = true;
        recommended_video_resolution = "720p".to_string();
        recommended_3d_clay_mode = true;
        reasons.push(format!(
            "RAM sát trần {} MiB (>=1800 MiB): tạm dỡ model AI và hạ video xuống 720p.",
            snapshot.current_rss_mib
        ));
    }

    if snapshot.received_memory_warning {
        severity = MemorySeverity::Critical;
        suspend_background_web_tabs = true;
        release_webview_snapshots = true;
        flush_llm_kv_cache = true;
        unload_llm_model = true;
        recommended_video_resolution = "720p".to_string();
        recommended_3d_clay_mode = true;
        reasons.push(
            "Nhận didReceiveMemoryWarning: xả ngay KV-cache, dỡ Gemma 3 1B và ngủ toàn bộ tab nền."
                .to_string(),
        );
    }

    MemoryArbitrationPlan {
        severity,
        ceiling_mib: IPHONE11_RAM_CEILING_MIB,
        suspend_background_web_tabs,
        release_webview_snapshots,
        flush_llm_kv_cache,
        unload_llm_model,
        recommended_video_resolution,
        recommended_3d_clay_mode,
        reasons,
    }
}
