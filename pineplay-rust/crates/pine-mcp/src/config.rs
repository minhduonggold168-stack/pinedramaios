use std::collections::HashMap;

use pine_creative::CraftMcpConfig;
use serde::{Deserialize, Serialize};

use crate::windows_mcp::WINDOWS_MCP_TOOLS;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct McpHubConfig {
    pub windows_mcp_enabled: bool,
    /// Locked FALSE by default: Shell/PowerShell/CMD/Registry remain Red until user enables + approves Yellow card.
    pub allow_windows_shell_registry: bool,
    pub windows_mcp_tools_enabled: HashMap<String, bool>,
    pub web_agent_enabled: bool,
    pub prefer_lightpanda: bool,
    pub stealth_browser_bin: Option<String>,
    pub craft_mcp: CraftMcpConfig,
}

impl Default for McpHubConfig {
    fn default() -> Self {
        let mut map = HashMap::new();
        for t in WINDOWS_MCP_TOOLS {
            map.insert(t.name.to_string(), t.default_enabled);
        }
        Self {
            windows_mcp_enabled: true,
            allow_windows_shell_registry: false,
            windows_mcp_tools_enabled: map,
            web_agent_enabled: true,
            prefer_lightpanda: true,
            stealth_browser_bin: None,
            craft_mcp: CraftMcpConfig::default(),
        }
    }
}

impl McpHubConfig {
    pub fn is_windows_tool_enabled(&self, name: &str) -> bool {
        if !self.windows_mcp_enabled {
            return false;
        }
        if let Some(spec) = WINDOWS_MCP_TOOLS
            .iter()
            .find(|t| t.name.eq_ignore_ascii_case(name))
        {
            if spec.is_shell_or_registry && !self.allow_windows_shell_registry {
                return false;
            }
            return *self
                .windows_mcp_tools_enabled
                .get(spec.name)
                .unwrap_or(&spec.default_enabled);
        }
        !pine_core::safety::is_windows_shell_or_registry_tool(name)
            || self.allow_windows_shell_registry
    }
}
