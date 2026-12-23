use std::sync::{Arc, Mutex as StdMutex};

use chrono::Utc;
use serde::{Deserialize, Serialize};
use tokio::sync::RwLock;

use crate::paths::PineRuntimePaths;

pub const COMMIT_NORMAL_MB: u64 = 5120;
pub const COMMIT_PRE_EVICT_MB: u64 = 2200;
pub const COMMIT_HARD_BLOCK_MB: u64 = 1800;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum ResourceProfile {
    #[default]
    Eco,
    Balanced,
    StudioFull,
}

impl ResourceProfile {
    pub fn max_hot_webviews(&self) -> usize {
        match self {
            Self::Eco => 1,
            Self::Balanced => 2,
            Self::StudioFull => 2,
        }
    }

    pub fn hidden_webview_evict_secs(&self) -> u64 {
        match self {
            Self::Eco => 60,
            Self::Balanced => 180,
            Self::StudioFull => 300,
        }
    }

    pub fn ollama_keep_alive(&self) -> &'static str {
        match self {
            Self::Eco => "90s",
            Self::Balanced => "180s",
            Self::StudioFull => "300s",
        }
    }

    pub fn base_num_ctx(&self) -> u32 {
        match self {
            Self::Eco => 2048,
            Self::Balanced => 2048,
            Self::StudioFull => 3072,
        }
    }

    pub fn base_num_batch(&self) -> u32 {
        128
    }

    pub fn base_window_turns(&self) -> usize {
        match self {
            Self::Eco => 6,
            Self::Balanced => 8,
            Self::StudioFull => 8,
        }
    }

    pub fn ffmpeg_threads(&self) -> u32 {
        match self {
            Self::Eco => 4,
            Self::Balanced => 6,
            Self::StudioFull => 8,
        }
    }

    pub fn label(&self) -> &'static str {
        match self {
            Self::Eco => "Eco",
            Self::Balanced => "Balanced",
            Self::StudioFull => "Full",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct MemorySnapshot {
    pub avail_phys_mb: u64,
    pub total_phys_mb: u64,
    pub avail_pagefile_mb: u64,
    pub total_pagefile_mb: u64,
    pub memory_load_pct: u32,
    pub external_ffmpeg_active: bool,
    pub external_ffmpeg_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ResourceSnapshot {
    pub profile: ResourceProfile,
    pub studio_only_mode: bool,
    pub avail_phys_mb: u64,
    pub total_phys_mb: u64,
    pub avail_pagefile_mb: u64,
    pub total_pagefile_mb: u64,
    pub memory_load_pct: u32,
    pub external_ffmpeg_active: bool,
    pub external_ffmpeg_count: usize,
    pub ollama_loaded: bool,
    pub hot_webviews: usize,
    pub max_hot_webviews: usize,
    pub active_render: bool,
    pub ram_saver_active: bool,
    pub updated_at: String,
}

impl ResourceSnapshot {
    pub fn initial(profile: ResourceProfile, studio_only_mode: bool) -> Self {
        let mem = read_system_memory_snapshot();
        let ram_saver_active =
            mem.avail_pagefile_mb < COMMIT_NORMAL_MB || mem.external_ffmpeg_active;
        Self {
            profile,
            studio_only_mode,
            avail_phys_mb: mem.avail_phys_mb,
            total_phys_mb: mem.total_phys_mb,
            avail_pagefile_mb: mem.avail_pagefile_mb,
            total_pagefile_mb: mem.total_pagefile_mb,
            memory_load_pct: mem.memory_load_pct,
            external_ffmpeg_active: mem.external_ffmpeg_active,
            external_ffmpeg_count: mem.external_ffmpeg_count,
            ollama_loaded: false,
            hot_webviews: 0,
            max_hot_webviews: profile.max_hot_webviews(),
            active_render: false,
            ram_saver_active,
            updated_at: Utc::now().to_rfc3339(),
        }
    }

    fn change_key(&self) -> String {
        // Bucket MB by 128MB steps to avoid unnecessary disk churn on tiny fluctuations
        format!(
            "{:?}|{}|{}|{}|{}|{}|{}|{}|{}",
            self.profile,
            self.studio_only_mode,
            self.avail_phys_mb / 128,
            self.avail_pagefile_mb / 128,
            self.ollama_loaded,
            self.hot_webviews,
            self.active_render,
            self.external_ffmpeg_active,
            self.ram_saver_active
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum OllamaBudgetDecision {
    Allowed {
        num_ctx: u32,
        num_batch: u32,
        sliding_window_turns: usize,
        keep_alive: String,
        ram_saver_badge: Option<String>,
        needs_pre_evict: bool,
    },
    BlockedLowCommit {
        avail_pagefile_mb: u64,
        avail_phys_mb: u64,
        message: String,
    },
}

pub fn evaluate_ollama_budget(
    mem: &MemorySnapshot,
    profile: ResourceProfile,
    after_evict: bool,
) -> OllamaBudgetDecision {
    let keep_alive = profile.ollama_keep_alive().to_string();

    if mem.avail_pagefile_mb >= COMMIT_NORMAL_MB {
        if mem.external_ffmpeg_active {
            OllamaBudgetDecision::Allowed {
                num_ctx: 1536,
                num_batch: 64,
                sliding_window_turns: 4,
                keep_alive,
                ram_saver_badge: Some(
                    "Phát hiện ffmpeg nặng — bật chế độ tiết kiệm RAM".to_string(),
                ),
                needs_pre_evict: false,
            }
        } else {
            OllamaBudgetDecision::Allowed {
                num_ctx: profile.base_num_ctx(),
                num_batch: profile.base_num_batch(),
                sliding_window_turns: profile.base_window_turns(),
                keep_alive,
                ram_saver_badge: None,
                needs_pre_evict: false,
            }
        }
    } else if mem.avail_pagefile_mb >= COMMIT_PRE_EVICT_MB {
        OllamaBudgetDecision::Allowed {
            num_ctx: 1536,
            num_batch: 64,
            sliding_window_turns: 4,
            keep_alive,
            ram_saver_badge: Some("Chế độ tiết kiệm RAM đang bật".to_string()),
            needs_pre_evict: false,
        }
    } else if !after_evict {
        OllamaBudgetDecision::Allowed {
            num_ctx: 1536,
            num_batch: 64,
            sliding_window_turns: 4,
            keep_alive,
            ram_saver_badge: Some("Commit thấp — đang tự ngủ WebView ẩn & MCP...".to_string()),
            needs_pre_evict: true,
        }
    } else if mem.avail_pagefile_mb >= COMMIT_HARD_BLOCK_MB {
        OllamaBudgetDecision::Allowed {
            num_ctx: 1536,
            num_batch: 64,
            sliding_window_turns: 4,
            keep_alive,
            ram_saver_badge: Some(
                "Chế độ tiết kiệm RAM đang bật (đã ngủ WebView ẩn)".to_string(),
            ),
            needs_pre_evict: false,
        }
    } else {
        OllamaBudgetDecision::BlockedLowCommit {
            avail_pagefile_mb: mem.avail_pagefile_mb,
            avail_phys_mb: mem.avail_phys_mb,
            message: format!(
                "Commit RAM hệ thống đang quá thấp ({} MB còn trống, RAM vật lý trống {} MB). Đã chặn gọi PineCore-9B để tránh lỗi HTTP 500 OOM. Hãy bấm [Dọn RAM & Ngủ WebView] hoặc đóng bớt tiến trình nặng.",
                mem.avail_pagefile_mb, mem.avail_phys_mb
            ),
        }
    }
}

#[cfg(windows)]
mod win32_mem {
    use std::ffi::c_void;

    pub const TH32CS_SNAPPROCESS: u32 = 0x0000_0002;
    pub const INVALID_HANDLE_VALUE: isize = -1;

    #[repr(C)]
    #[derive(Default)]
    pub struct MemoryStatusEx {
        pub dw_length: u32,
        pub dw_memory_load: u32,
        pub ull_total_phys: u64,
        pub ull_avail_phys: u64,
        pub ull_total_page_file: u64,
        pub ull_avail_page_file: u64,
        pub ull_total_virtual: u64,
        pub ull_avail_virtual: u64,
        pub ull_avail_extended_virtual: u64,
    }

    #[repr(C)]
    pub struct ProcessEntry32W {
        pub dw_size: u32,
        pub cnt_usage: u32,
        pub th32_process_id: u32,
        pub th32_default_heap_id: usize,
        pub th32_module_id: u32,
        pub cnt_threads: u32,
        pub th32_parent_process_id: u32,
        pub pc_pri_class_base: i32,
        pub dw_flags: u32,
        pub sz_exe_file: [u16; 260],
    }

    impl Default for ProcessEntry32W {
        fn default() -> Self {
            Self {
                dw_size: std::mem::size_of::<Self>() as u32,
                cnt_usage: 0,
                th32_process_id: 0,
                th32_default_heap_id: 0,
                th32_module_id: 0,
                cnt_threads: 0,
                th32_parent_process_id: 0,
                pc_pri_class_base: 0,
                dw_flags: 0,
                sz_exe_file: [0u16; 260],
            }
        }
    }

    #[link(name = "kernel32")]
    extern "system" {
        pub fn GlobalMemoryStatusEx(lp_buffer: *mut MemoryStatusEx) -> i32;
        pub fn CreateToolhelp32Snapshot(dw_flags: u32, th32_process_id: u32) -> *mut c_void;
        pub fn Process32FirstW(h_snapshot: *mut c_void, lppe: *mut ProcessEntry32W) -> i32;
        pub fn Process32NextW(h_snapshot: *mut c_void, lppe: *mut ProcessEntry32W) -> i32;
        pub fn CloseHandle(h_object: *mut c_void) -> i32;
    }
}

#[cfg(windows)]
pub fn win32_struct_sizes() -> (usize, usize) {
    (
        std::mem::size_of::<win32_mem::MemoryStatusEx>(),
        std::mem::size_of::<win32_mem::ProcessEntry32W>(),
    )
}

#[cfg(windows)]
fn count_external_ffmpeg() -> usize {
    let my_pid = std::process::id();
    let mut count = 0usize;
    unsafe {
        let snap = win32_mem::CreateToolhelp32Snapshot(win32_mem::TH32CS_SNAPPROCESS, 0);
        if snap.is_null() || (snap as isize) == win32_mem::INVALID_HANDLE_VALUE {
            return 0;
        }
        let mut entry = win32_mem::ProcessEntry32W::default();
        if win32_mem::Process32FirstW(snap, &mut entry) != 0 {
            loop {
                let end = entry
                    .sz_exe_file
                    .iter()
                    .position(|&c| c == 0)
                    .unwrap_or(entry.sz_exe_file.len());
                let name = String::from_utf16_lossy(&entry.sz_exe_file[..end]);
                if name.eq_ignore_ascii_case("ffmpeg.exe") && entry.th32_parent_process_id != my_pid
                {
                    count += 1;
                }
                if win32_mem::Process32NextW(snap, &mut entry) == 0 {
                    break;
                }
            }
        }
        win32_mem::CloseHandle(snap);
    }
    count
}

#[cfg(windows)]
pub fn read_system_memory_snapshot() -> MemorySnapshot {
    const MB: u64 = 1024 * 1024;
    let mut status = win32_mem::MemoryStatusEx {
        dw_length: std::mem::size_of::<win32_mem::MemoryStatusEx>() as u32,
        ..Default::default()
    };
    let ok = unsafe { win32_mem::GlobalMemoryStatusEx(&mut status) };
    let ffmpeg_count = count_external_ffmpeg();
    if ok == 0 {
        return MemorySnapshot {
            external_ffmpeg_active: ffmpeg_count > 0,
            external_ffmpeg_count: ffmpeg_count,
            ..Default::default()
        };
    }
    MemorySnapshot {
        avail_phys_mb: status.ull_avail_phys / MB,
        total_phys_mb: status.ull_total_phys / MB,
        avail_pagefile_mb: status.ull_avail_page_file / MB,
        total_pagefile_mb: status.ull_total_page_file / MB,
        memory_load_pct: status.dw_memory_load,
        external_ffmpeg_active: ffmpeg_count > 0,
        external_ffmpeg_count: ffmpeg_count,
    }
}

#[cfg(not(windows))]
pub fn read_system_memory_snapshot() -> MemorySnapshot {
    MemorySnapshot {
        avail_phys_mb: 8192,
        total_phys_mb: 16384,
        avail_pagefile_mb: 12288,
        total_pagefile_mb: 24576,
        memory_load_pct: 50,
        external_ffmpeg_active: false,
        external_ffmpeg_count: 0,
    }
}

pub struct ResourceGovernor {
    paths: PineRuntimePaths,
    snapshot: Arc<RwLock<ResourceSnapshot>>,
    last_written_key: StdMutex<String>,
}

impl ResourceGovernor {
    pub fn new(paths: PineRuntimePaths, profile: ResourceProfile, studio_only_mode: bool) -> Self {
        let initial = ResourceSnapshot::initial(profile, studio_only_mode);
        let gov = Self {
            paths,
            snapshot: Arc::new(RwLock::new(initial.clone())),
            last_written_key: StdMutex::new(String::new()),
        };
        let _ = gov.write_status_atomic(&initial);
        gov
    }

    pub async fn snapshot(&self) -> ResourceSnapshot {
        self.snapshot.read().await.clone()
    }

    pub async fn refresh_from_os(
        &self,
        ollama_loaded: Option<bool>,
        hot_webviews: Option<usize>,
        active_render: Option<bool>,
        profile: Option<ResourceProfile>,
        studio_only: Option<bool>,
    ) -> ResourceSnapshot {
        // Read OS memory outside any async lock
        let mem = read_system_memory_snapshot();
        let next = {
            let mut guard = self.snapshot.write().await;
            if let Some(p) = profile {
                guard.profile = p;
                guard.max_hot_webviews = p.max_hot_webviews();
            }
            if let Some(s) = studio_only {
                guard.studio_only_mode = s;
            }
            if let Some(ol) = ollama_loaded {
                guard.ollama_loaded = ol;
            }
            if let Some(hw) = hot_webviews {
                guard.hot_webviews = hw;
            }
            if let Some(ar) = active_render {
                guard.active_render = ar;
            }
            guard.avail_phys_mb = mem.avail_phys_mb;
            guard.total_phys_mb = mem.total_phys_mb;
            guard.avail_pagefile_mb = mem.avail_pagefile_mb;
            guard.total_pagefile_mb = mem.total_pagefile_mb;
            guard.memory_load_pct = mem.memory_load_pct;
            guard.external_ffmpeg_active = mem.external_ffmpeg_active;
            guard.external_ffmpeg_count = mem.external_ffmpeg_count;
            guard.ram_saver_active =
                mem.avail_pagefile_mb < COMMIT_NORMAL_MB || mem.external_ffmpeg_active;
            guard.updated_at = Utc::now().to_rfc3339();
            guard.clone()
        };
        // File IO strictly outside snapshot write lock
        let _ = self.write_status_atomic(&next);
        next
    }

    pub fn write_status_atomic(&self, snap: &ResourceSnapshot) -> std::io::Result<()> {
        let key = snap.change_key();
        if let Ok(last) = self.last_written_key.lock() {
            if *last == key && self.paths.resource_status_path().exists() {
                return Ok(());
            }
        }
        let target = self.paths.resource_status_path();
        if let Some(parent) = target.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let tmp = target.with_extension("json.tmp");
        let bytes = serde_json::to_vec_pretty(snap)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
        std::fs::write(&tmp, bytes)?;
        // Windows rename fails if destination exists unless removed or overwritten via replace
        if target.exists() {
            let _ = std::fs::remove_file(&target);
        }
        std::fs::rename(&tmp, &target)?;
        if let Ok(mut last) = self.last_written_key.lock() {
            *last = key;
        }
        Ok(())
    }
}
