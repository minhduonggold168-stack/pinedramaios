use pine_mcp::{select_web_engine, windows_mcp_catalog, McpHubConfig, WebAgentEngine};

#[test]
fn windows_mcp_catalog_has_21_tools_and_locks_shell_registry_by_default() {
    let catalog = windows_mcp_catalog();
    assert_eq!(catalog.len(), 21);

    let cfg = McpHubConfig::default();
    assert!(!cfg.allow_windows_shell_registry);
    assert!(cfg.is_windows_tool_enabled("Snapshot"));
    assert!(cfg.is_windows_tool_enabled("Click"));
    assert!(!cfg.is_windows_tool_enabled("PowerShell"));
    assert!(!cfg.is_windows_tool_enabled("Shell"));
    assert!(!cfg.is_windows_tool_enabled("Registry"));

    let mut unlocked = cfg.clone();
    unlocked.allow_windows_shell_registry = true;
    unlocked.windows_mcp_tools_enabled.insert("PowerShell".into(), true);
    assert!(unlocked.is_windows_tool_enabled("PowerShell"));
}

#[test]
fn web_agent_falls_back_from_lightpanda_to_stealth_browser() {
    assert_eq!(
        select_web_engine("auto", true, true, true),
        WebAgentEngine::Lightpanda
    );
    assert_eq!(
        select_web_engine("auto", false, true, true),
        WebAgentEngine::StealthBrowser
    );
    assert_eq!(
        select_web_engine("lightpanda", false, true, true),
        WebAgentEngine::StealthBrowser
    );
    assert_eq!(
        select_web_engine("auto", false, false, true),
        WebAgentEngine::Unavailable
    );
}
