pub mod config;
pub mod manager;
pub mod web_agent;
pub mod windows_mcp;

pub use config::McpHubConfig;
pub use manager::{
    shutdown_all_mcp, shutdown_idle_mcp_if_needed, McpProcessManager, MCP_IDLE_SHUTDOWN_SECS,
};
pub use web_agent::{select_web_engine, WebAgentEngine, WebAgentMcpClient, WebAgentStatus};
pub use windows_mcp::{
    windows_mcp_catalog, WindowsMcpClient, WindowsMcpToolSpec, WINDOWS_MCP_TOOLS,
};
