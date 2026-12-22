use std::collections::HashMap;
use std::sync::Arc;

use pine_ai::{ChatMessage, OllamaConfig};
use pine_core::{PendingConfirmation, ToolRegistry};
use pine_creative::CraftMcpConfig;
use pine_nle::TimelineProject;
use pine_remote::{BridgeConfig, RustDeskConfig};
use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppSettings {
    pub ollama: OllamaConfig,
    pub craft_mcp: CraftMcpConfig,
    pub rustdesk: RustDeskConfig,
    pub bridge: BridgeConfig,
    pub workspace_root: String,
}

impl Default for AppSettings {
    fn default() -> Self {
        let workspace_root = std::env::current_dir()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|_| ".".into());
        Self {
            ollama: OllamaConfig::default(),
            craft_mcp: CraftMcpConfig::default(),
            rustdesk: RustDeskConfig::default(),
            bridge: BridgeConfig::default(),
            workspace_root,
        }
    }
}

pub struct AppState {
    pub registry: Arc<ToolRegistry>,
    pub settings: Mutex<AppSettings>,
    pub chat_history: Mutex<Vec<ChatMessage>>,
    pub pending_confirmations: Mutex<HashMap<String, PendingConfirmation>>,
    pub timeline: Mutex<TimelineProject>,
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
        ToolRegistry::load_embedded().expect("Embedded 14-tool schema must be valid")
    }

    pub fn new() -> Self {
        let registry = Arc::new(Self::load_tool_registry());
        Self {
            registry,
            settings: Mutex::new(AppSettings::default()),
            chat_history: Mutex::new(Vec::new()),
            pending_confirmations: Mutex::new(HashMap::new()),
            timeline: Mutex::new(TimelineProject::new(
                "PinePlay Project",
                "1920x1080",
                30,
                "16:9",
            )),
        }
    }
}

impl Default for AppState {
    fn default() -> Self {
        Self::new()
    }
}
