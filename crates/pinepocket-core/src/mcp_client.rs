use std::net::Ipv4Addr;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use url::Url;

use crate::browser_guard::frame_untrusted_tool_output;
use crate::error::PineError;
use crate::opsec::{scrub_secrets_and_pii, OpsecPolicy};
use crate::sandbox_guard::SandboxGuard;
use crate::types::ThreatProfile;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct McpEndpointConfig {
    pub enabled: bool,
    pub base_url: String,
    pub allow_docker_bridge: bool,
}

impl Default for McpEndpointConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            base_url: String::new(),
            allow_docker_bridge: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ValidatedMcpEndpoint {
    pub base_url: String,
    pub host_ip: String,
    pub network_class: String,
    pub port: u16,
}

fn classify_private_ipv4(ip: Ipv4Addr, allow_docker_bridge: bool) -> Option<&'static str> {
    let oct = ip.octets();
    // 192.168.0.0/16
    if oct[0] == 192 && oct[1] == 168 {
        return Some("lan_192_168");
    }
    // 10.0.0.0/8
    if oct[0] == 10 {
        return Some("lan_or_vpn_10");
    }
    // 100.64.0.0/10 (Carrier-Grade NAT / Tailscale / WireGuard overlay)
    if oct[0] == 100 && (64..=127).contains(&oct[1]) {
        return Some("wireguard_100_64");
    }
    // 172.16.0.0/12 (Docker Lab bridge)
    if allow_docker_bridge && oct[0] == 172 && (16..=31).contains(&oct[1]) {
        return Some("docker_lab_172_16");
    }
    None
}

/// Validates that Remote MCP LAN is explicitly enabled, allowed by OPSEC profile,
/// has a Keychain pre-shared token, and targets strictly a LAN/WireGuard/Docker private IPv4.
pub fn validate_mcp_endpoint(
    config: &McpEndpointConfig,
    profile: ThreatProfile,
    has_keychain_token: bool,
) -> Result<ValidatedMcpEndpoint, PineError> {
    let policy = OpsecPolicy::for_profile(profile);
    if !policy.allow_egress {
        return Err(PineError::AirGappedBlocked(
            "Chế độ Air-Gapped đang khóa cứng Remote MCP LAN.".to_string(),
        ));
    }
    if !config.enabled {
        return Err(PineError::BlockedByPolicy(
            "Remote MCP LAN đang TẮT mặc định — hãy bật thủ công trong Tab 5 khi cần.".to_string(),
        ));
    }
    if !has_keychain_token {
        return Err(PineError::BlockedByPolicy(
            "Thiếu pre-shared token trong iOS Keychain (kSecAttrAccessibleWhenUnlockedThisDeviceOnly)."
                .to_string(),
        ));
    }

    let trimmed = config.base_url.trim();
    let parsed = Url::parse(trimmed)?;
    let scheme = parsed.scheme().to_ascii_lowercase();
    if !matches!(scheme.as_str(), "http" | "https") {
        return Err(PineError::ScopeViolation(format!(
            "Chỉ chấp nhận http/https cho MCP LAN, nhận được: {scheme}"
        )));
    }
    let host = parsed
        .host_str()
        .ok_or_else(|| PineError::InvalidInput("MCP URL thiếu host IP.".to_string()))?;
    let ipv4: Ipv4Addr = host.parse().map_err(|_| {
        PineError::ScopeViolation(
            "MCP LAN chỉ chấp nhận địa chỉ IPv4 nội bộ (192.168.x.x, 10.x.x.x, 100.x.x.x, 172.16-31.x.x)."
                .to_string(),
        )
    })?;
    let network_class = classify_private_ipv4(ipv4, config.allow_docker_bridge).ok_or_else(|| {
        PineError::ScopeViolation(format!(
            "Chặn IP ngoài dải LAN/WireGuard cho phép: {ipv4}"
        ))
    })?;
    let port = parsed
        .port_or_known_default()
        .ok_or_else(|| PineError::InvalidInput("Không xác định được cổng MCP.".to_string()))?;

    Ok(ValidatedMcpEndpoint {
        base_url: parsed.to_string(),
        host_ip: ipv4.to_string(),
        network_class: network_class.to_string(),
        port,
    })
}

pub fn build_jsonrpc_tools_list(request_id: u64) -> String {
    json!({
        "jsonrpc": "2.0",
        "id": request_id,
        "method": "tools/list",
        "params": {}
    })
    .to_string()
}

/// Guards an MCP tool invocation against OPSEC, SandboxGuard, and HexStrike scope/sandbox rules
/// before producing a JSON-RPC 2.0 request body.
pub fn build_jsonrpc_tool_call(
    request_id: u64,
    tool_name: &str,
    arguments: &Value,
    guard: &SandboxGuard,
    profile: ThreatProfile,
    authorized_scope: bool,
    sandbox: &str,
) -> Result<String, PineError> {
    let policy = OpsecPolicy::for_profile(profile);
    if !policy.allow_egress {
        return Err(PineError::AirGappedBlocked(
            "Chế độ Air-Gapped cấm gọi công cụ MCP ra ngoài.".to_string(),
        ));
    }
    let clean_tool = tool_name.trim();
    if clean_tool.is_empty() {
        return Err(PineError::InvalidInput("tool_name không được rỗng.".to_string()));
    }

    let tool_lower = clean_tool.to_ascii_lowercase();
    let is_security_tool = tool_lower.contains("scan")
        || tool_lower.contains("nmap")
        || tool_lower.contains("nuclei")
        || tool_lower.contains("nikto")
        || tool_lower.contains("sqlmap")
        || tool_lower.contains("ffuf")
        || tool_lower.contains("pentest")
        || tool_lower.contains("sec_");

    let target_str = arguments
        .get("target")
        .and_then(Value::as_str)
        .unwrap_or("");
    if is_security_tool {
        let sec_dec = guard.evaluate_security_task(clean_tool, target_str, authorized_scope, sandbox);
        if sec_dec.blocked {
            return Err(PineError::BlockedByPolicy(sec_dec.reason));
        }
    }

    let name_dec = guard.check_text(clean_tool);
    if name_dec.blocked {
        return Err(PineError::BlockedByPolicy(name_dec.reason));
    }
    let arg_dec = guard.check_value(arguments);
    if arg_dec.blocked {
        return Err(PineError::BlockedByPolicy(arg_dec.reason));
    }

    Ok(json!({
        "jsonrpc": "2.0",
        "id": request_id,
        "method": "tools/call",
        "params": {
            "name": clean_tool,
            "arguments": arguments
        }
    })
    .to_string())
}

pub fn frame_mcp_response_for_ai(_tool_name: &str, raw_response: &str, max_chars: usize) -> String {
    let scrubbed = scrub_secrets_and_pii(raw_response);
    frame_untrusted_tool_output("mcp", &scrubbed, max_chars)
}
