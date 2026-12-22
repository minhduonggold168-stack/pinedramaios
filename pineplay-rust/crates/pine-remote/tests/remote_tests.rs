use std::path::PathBuf;

use pine_remote::{
    BridgeClient, BridgeConfig, IceServersResponse, RemoteAckPayload, RemoteSignalPayload,
    RustDeskConfig, DEFAULT_BRIDGE_BASE_URL, DEFAULT_RUSTDESK_ID_PORT,
};
use serde_json::json;

#[test]
fn rustdesk_config_validation_and_launch_args() {
    let disabled = RustDeskConfig::default();
    assert!(disabled.validate().is_ok());

    let missing_key = RustDeskConfig {
        id_server: "100.64.0.10".into(),
        relay_server: None,
        public_key_ed25519: "".into(),
        enabled: true,
        binary_path: None,
    };
    assert!(missing_key.validate().is_err());

    let bad_private = RustDeskConfig {
        id_server: "100.64.0.10".into(),
        relay_server: None,
        public_key_ed25519: "-----BEGIN PRIVATE KEY-----abc".into(),
        enabled: true,
        binary_path: None,
    };
    assert!(bad_private.validate().is_err());

    let valid = RustDeskConfig {
        id_server: "rustdesk.local".into(),
        relay_server: Some("relay.local".into()),
        public_key_ed25519: "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789+abc=".into(),
        enabled: true,
        binary_path: None,
    };
    assert!(valid.validate().is_ok());
    assert_eq!(
        valid.effective_id_host_port(),
        ("rustdesk.local".into(), DEFAULT_RUSTDESK_ID_PORT)
    );
    let args = valid.launch_args();
    assert_eq!(args[0], "--config");
    assert!(args[1].contains("rendezvous_server=rustdesk.local"));
    assert!(args[1].contains("relay_server=relay.local"));
    assert!(args[1].contains("key=AbCdEfGhIjKlMnOpQrStUvWxYz0123456789+abc="));
}

#[test]
fn docker_compose_rustdesk_manifest_is_valid() {
    let compose_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../deploy/rustdesk/docker-compose.yml");
    let readme_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../deploy/rustdesk/README.md");

    let compose = std::fs::read_to_string(&compose_path)
        .expect("deploy/rustdesk/docker-compose.yml must exist");
    assert!(compose.contains("services:"));
    assert!(compose.contains("hbbs:"));
    assert!(compose.contains("hbbr:"));
    assert!(compose.contains("rustdesk/rustdesk-server"));
    assert!(compose.contains(r#"network_mode: "host""#));
    assert!(compose.contains("restart: unless-stopped"));
    assert!(compose.contains("./data:/root"));

    let readme = std::fs::read_to_string(&readme_path)
        .expect("deploy/rustdesk/README.md must exist");
    assert!(readme.contains("21116"));
    assert!(readme.contains("TCP/UDP"));
}

#[test]
fn bridge_client_preserves_g1_bearer_and_ios_protocol_serde() {
    let cfg = BridgeConfig::default();
    assert_eq!(cfg.base_url, DEFAULT_BRIDGE_BASE_URL);
    let client_no_tok = BridgeClient::new(cfg);
    assert!(client_no_tok.auth_header_value().is_err());

    let client = BridgeClient::new(BridgeConfig {
        base_url: "https://pineplay-bridge.minhduonggold168.workers.dev/".into(),
        bearer_token: Some("g1_session_token_example".into()),
        enabled: true,
    });
    assert_eq!(client.base_url(), DEFAULT_BRIDGE_BASE_URL);
    assert_eq!(
        client.auth_header_value().unwrap(),
        "Bearer g1_session_token_example"
    );

    let stun = IceServersResponse::default_stun();
    let stun_json = serde_json::to_string(&stun).unwrap();
    assert!(stun_json.contains("iceServers"));
    assert!(stun_json.contains("stun.cloudflare.com:3478"));

    let ack = RemoteAckPayload {
        command_id: "rcmd_123".into(),
        source_device: "pc".into(),
        approved: Some(true),
        status: None,
        risk_tier: Some("yellow".into()),
        requires_confirm: Some(true),
        result_text: Some("Đã xác nhận".into()),
        confirm_details: None,
        resolved_action: Some("timeline_render".into()),
    };
    let ack_val = serde_json::to_value(&ack).unwrap();
    assert_eq!(ack_val["command_id"], "rcmd_123");
    assert_eq!(ack_val["approved"], true);

    let sig = RemoteSignalPayload {
        session_id: "mob_1".into(),
        sender: "pc".into(),
        target: "mobile".into(),
        kind: "pc_ready".into(),
        payload: json!({"max_fps": 60}),
    };
    let sig_val = serde_json::to_value(&sig).unwrap();
    assert_eq!(sig_val["kind"], "pc_ready");
}
