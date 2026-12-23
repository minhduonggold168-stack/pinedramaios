use std::collections::HashMap;
use std::sync::Arc;

use pine_core::{ChatStore, PendingConfirmation, PineRuntimePaths, ToolRegistry};
use pine_ai::OllamaConfig;
use pine_mcp::McpHubConfig;
use pine_nle::TimelineProject;
use pine_remote::{BridgeConfig, RustDeskConfig};
use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppSettings {
    pub ollama: OllamaConfig,
    pub mcp_hub: McpHubConfig,
    pub rustdesk: RustDeskConfig,
    pub bridge: BridgeConfig,
    pub workspace_root: String,
    #[serde(default)]
    pub pexels_api_key: Option<String>,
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
        }
    }
}

pub struct AppState {
    pub runtime_paths: PineRuntimePaths,
    pub registry: Arc<ToolRegistry>,
    pub chat_store: Arc<ChatStore>,
    pub settings: Mutex<AppSettings>,
    pub pending_confirmations: Mutex<HashMap<String, PendingConfirmation>>,
    pub timeline: Arc<Mutex<TimelineProject>>,
    pub active_webapp: Mutex<Option<String>>,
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

        // Ensure at least one default session exists
        if chat_store.list_sessions(None).map(|s| s.is_empty()).unwrap_or(true) {
            let _ = chat_store.create_session("Phiên chính PineCore-9B");
        }

        let registry = Arc::new(Self::load_tool_registry());
        Self {
            runtime_paths,
            registry,
            chat_store: Arc::new(chat_store),
            settings: Mutex::new(AppSettings::default()),
            pending_confirmations: Mutex::new(HashMap::new()),
            timeline: Arc::new(Mutex::new(TimelineProject::new(
                "PinePlay v1.0.0 Studio",
                "1920x1080",
                30,
                "16:9",
            ))),
            active_webapp: Mutex::new(None),
        }
    }
}

impl Default for AppState {
    fn default() -> Self {
        Self::new()
    }
}
