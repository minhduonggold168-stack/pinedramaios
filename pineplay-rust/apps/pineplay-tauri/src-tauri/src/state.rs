use std::collections::HashMap;
use std::sync::Arc;

use pine_ai::{CancelSignal, OllamaConfig, OllamaHealth};
use pine_core::{
    ChatStore, PendingConfirmation, PineRuntimePaths, ResourceGovernor, ResourceProfile,
    ToolRegistry,
};
use pine_mcp::McpHubConfig;
use pine_nle::TimelineProject;
use pine_remote::{BridgeConfig, RustDeskConfig};
use serde::{Deserialize, Serialize};
use tokio::sync::{Mutex, RwLock};

use crate::webapps::WebviewManager;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthCard {
    pub id: String,
    pub name: String,
    pub ok: bool,
    pub status: String,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SystemHealthReport {
    pub cards: Vec<HealthCard>,
    pub runtime_paths: PineRuntimePaths,
    pub ollama: OllamaHealth,
    #[serde(default)]
    pub cached: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppSettings {
    pub ollama: OllamaConfig,
    pub mcp_hub: McpHubConfig,
    pub rustdesk: RustDeskConfig,
    pub bridge: BridgeConfig,
    pub workspace_root: String,
    #[serde(default)]
    pub pexels_api_key: Option<String>,
    #[serde(default)]
    pub resource_profile: ResourceProfile,
    #[serde(default)]
    pub studio_only_mode: bool,
}

impl Default for AppSettings {
    fn default() -> Self {
        let workspace_root = std::env::current_dir()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|_| ".".into());
        Self {
            ollama: OllamaConfig::default(),
            mcp_hub: McpHubConfig::default(),
            rustdesk: RustDeskConfig::default(),
            bridge: BridgeConfig::default(),
            workspace_root,
            pexels_api_key: None,
            resource_profile: ResourceProfile::Eco,
            studio_only_mode: false,
        }
    }
}

impl AppSettings {
    pub fn load_from_disk(paths: &PineRuntimePaths) -> Self {
        let p = paths.settings_path();
        if let Ok(raw) = std::fs::read_to_string(&p) {
            if let Ok(cfg) = serde_json::from_str::<AppSettings>(&raw) {
                return cfg;
            }
        }
        Self::default()
    }

    pub fn save_to_disk(&self, paths: &PineRuntimePaths) -> std::io::Result<()> {
        let target = paths.settings_path();
        if let Some(parent) = target.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let tmp = target.with_extension("json.tmp");
        let bytes = serde_json::to_vec_pretty(self)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
        std::fs::write(&tmp, bytes)?;
        if target.exists() {
            let _ = std::fs::remove_file(&target);
        }
        std::fs::rename(&tmp, &target)?;
        Ok(())
    }
}

/// Lock-separated AppState: NO lock is ever held across network, Python, sidecar, or WebView2 awaits.
pub struct AppState {
    pub runtime_paths: PineRuntimePaths,
    pub registry: Arc<ToolRegistry>,
    pub chat_store: Arc<ChatStore>,
    pub settings: Arc<RwLock<AppSettings>>,
    pub health_cache: Arc<RwLock<SystemHealthReport>>,
    pub resource_governor: Arc<ResourceGovernor>,
    pub webview_manager: Arc<RwLock<WebviewManager>>,
    pub pending_confirmations: Arc<RwLock<HashMap<String, PendingConfirmation>>>,
    pub timeline: Arc<Mutex<TimelineProject>>,
    pub session_locks: Arc<Mutex<HashMap<String, Arc<Mutex<()>>>>>,
    pub active_cancels: Arc<Mutex<HashMap<String, CancelSignal>>>,
}

impl AppState {
    fn load_tool_registry() -> ToolRegistry {
        if let Ok(exe_path) = std::env::current_exe() {
            if let Some(exe_dir) = exe_path.parent() {
                let candidates = [
                    exe_dir.join("schemas").join("tools_schema.json"),
                    exe_dir.join("resources").join("schemas").join("tools_schema.json"),
                ];
                for candidate in candidates {
                    if candidate.exists() {
                        if let Ok(reg) = ToolRegistry::from_file(&candidate) {
                            return reg;
                        }
                    }
                }
            }
        }
        ToolRegistry::load_embedded().expect("Embedded 17-tool schema must be valid")
    }

    pub fn new() -> Self {
        let runtime_paths = PineRuntimePaths::from_env();
        let _ = runtime_paths.ensure_dirs();
        let chat_store = ChatStore::open(&runtime_paths.db_path)
            .or_else(|_| ChatStore::open_in_memory())
            .expect("ChatStore SQLite must initialize");

        if chat_store
            .list_sessions(None)
            .map(|s| s.is_empty())
            .unwrap_or(true)
        {
            let _ = chat_store.create_session("Phiên chính PineCore-9B");
        }

        let settings = AppSettings::load_from_disk(&runtime_paths);
        let initial_health = crate::build_fast_health_report(&runtime_paths, &settings, None);
        let resource_governor = Arc::new(ResourceGovernor::new(
            runtime_paths.clone(),
            settings.resource_profile,
            settings.studio_only_mode,
        ));

        let registry = Arc::new(Self::load_tool_registry());
        Self {
            runtime_paths,
            registry,
            chat_store: Arc::new(chat_store),
            settings: Arc::new(RwLock::new(settings)),
            health_cache: Arc::new(RwLock::new(initial_health)),
            resource_governor,
            webview_manager: Arc::new(RwLock::new(WebviewManager::new())),
            pending_confirmations: Arc::new(RwLock::new(HashMap::new())),
            timeline: Arc::new(Mutex::new(TimelineProject::new(
                "PinePlay v1.0.1 Studio",
                "1920x1080",
                30,
                "16:9",
            ))),
            session_locks: Arc::new(Mutex::new(HashMap::new())),
            active_cancels: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    /// Returns a per-session lock so concurrent sends within the same session never drop replies.
    pub async fn session_mutex(&self, session_id: &str) -> Arc<Mutex<()>> {
        let mut map = self.session_locks.lock().await;
        map.entry(session_id.to_string())
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }
}

impl Default for AppState {
    fn default() -> Self {
        Self::new()
    }
}
