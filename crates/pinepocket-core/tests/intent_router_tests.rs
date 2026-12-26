use std::ffi::{CStr, CString};

use pinepocket_core::ffi::{pinepocket_route_tool_intent, pinepocket_string_free};
use pinepocket_core::intent_router::{fold_vietnamese_ascii, route_tool_intent};
use pinepocket_core::types::{validate_model_json, REQUIRED_BODYCAM_LABEL};
use serde_json::Value;

#[test]
fn fold_vietnamese_ascii_strips_accents_and_normalizes_whitespace() {
    assert_eq!(
        fold_vietnamese_ascii("  Tạo   video  Steve  đi   mine  ĐẬP block vàng  "),
        "tao video steve di mine dap block vang"
    );
}

#[test]
fn routes_minecraft_and_generic_video_prompts_deterministically() {
    let r1 = route_tool_intent("Tạo video steve cầm cúp kim cương đập block vàng");
    assert_eq!(r1.decision, "matched_json");
    assert_eq!(r1.task_type, "3d_scene_json");
    assert_eq!(r1.target_tab, "studio");
    let p1 = r1.payload_json.expect("payload json");
    assert!(validate_model_json("3d_scene_json", &p1).valid, "{p1}");
    let v1: Value = serde_json::from_str(&p1).expect("valid json");
    assert_eq!(v1["preset"], "voxel_day");
    assert_eq!(v1["aspect"], "9:16");
    assert_eq!(v1["resolution"], "1080p");
    assert_eq!(v1["strip_metadata"], true);
    let obj_assets: Vec<&str> = v1["objects"]
        .as_array()
        .expect("objects array")
        .iter()
        .filter_map(|o| o["asset"].as_str())
        .collect();
    assert!(obj_assets.contains(&"steve_miner"));
    assert!(obj_assets.contains(&"diamond_pickaxe"));
    assert!(obj_assets.contains(&"gold_block"));

    let r2 = route_tool_intent("Tạo cho tôi video steve đi mine 10s");
    assert_eq!(r2.decision, "matched_json");
    assert_eq!(r2.task_type, "3d_scene_json");
    let p2 = r2.payload_json.expect("payload json");
    assert!(validate_model_json("3d_scene_json", &p2).valid, "{p2}");
    let v2: Value = serde_json::from_str(&p2).expect("valid json");
    assert_eq!(v2["motion"]["duration_s"], 10.0);
    assert_eq!(v2["trim_s"], serde_json::json!([0.0, 10.0]));

    let r3 = route_tool_intent("Tạo cho tôi 1 video bất kỳ");
    assert_eq!(r3.decision, "matched_json");
    assert_eq!(r3.task_type, "3d_scene_json");
    let p3 = r3.payload_json.expect("payload json");
    assert!(validate_model_json("3d_scene_json", &p3).valid, "{p3}");
    let v3: Value = serde_json::from_str(&p3).expect("valid json");
    assert_eq!(v3["preset"], "voxel_day");
    assert_eq!(v3["motion"]["duration_s"], 10.0);
}

#[test]
fn routes_diacritic_free_dusk_bodycam_video_edit_and_opsec() {
    let dusk = route_tool_intent("Tao video hoang hon 16:9 720p 15s xoa metadata");
    assert_eq!(dusk.decision, "matched_json");
    assert_eq!(dusk.task_type, "3d_scene_json");
    let dv: Value = serde_json::from_str(dusk.payload_json.as_deref().expect("json")).expect("parse");
    assert_eq!(dv["preset"], "voxel_dramatic_dusk");
    assert_eq!(dv["aspect"], "16:9");
    assert_eq!(dv["resolution"], "720p");
    assert_eq!(dv["trim_s"], serde_json::json!([0.0, 15.0]));
    assert_eq!(dv["strip_metadata"], true);

    let bodycam = route_tool_intent("Tạo sơ đồ bodycam 6s");
    assert_eq!(bodycam.decision, "matched_json");
    let bp = bodycam.payload_json.expect("bodycam json");
    assert!(validate_model_json("3d_scene_json", &bp).valid, "{bp}");
    let bv: Value = serde_json::from_str(&bp).expect("parse");
    assert_eq!(bv["preset"], "bodycam_diagram_navy");
    assert_eq!(bv["label"], REQUIRED_BODYCAM_LABEL);
    assert_eq!(bv["motion"]["duration_s"], 6.0);

    let edit = route_tool_intent("Cắt video 16:9 4k từ 2s đến 12s -16 lufs phụ đề \"Demo\"");
    assert_eq!(edit.decision, "matched_json");
    assert_eq!(edit.task_type, "video_edit_preset");
    let ep = edit.payload_json.expect("edit json");
    assert!(validate_model_json("video_edit_preset", &ep).valid, "{ep}");
    let ev: Value = serde_json::from_str(&ep).expect("parse");
    assert_eq!(ev["aspect"], "16:9");
    assert_eq!(ev["resolution"], "4k");
    assert_eq!(ev["trim_s"], serde_json::json!([2.0, 12.0]));
    assert_eq!(ev["audio"]["target_lufs"], -16.0);
    assert_eq!(ev["subtitle"], "Demo");

    let opsec = route_tool_intent("Bật OPSEC air_gapped xóa metadata");
    assert_eq!(opsec.decision, "matched_json");
    assert_eq!(opsec.task_type, "opsec_config_json");
    assert_eq!(opsec.target_tab, "vault");
    let op = opsec.payload_json.expect("opsec json");
    assert!(validate_model_json("opsec_config_json", &op).valid, "{op}");
    let ov: Value = serde_json::from_str(&op).expect("parse");
    assert_eq!(ov["threat_profile"], "air_gapped");
    assert_eq!(ov["allow_egress"], false);
    assert_eq!(ov["strip_metadata"], true);
}

#[test]
fn routes_casual_chat_to_suggest_chat_without_json() {
    for prompt in ["Hello", "Yêu t k", "Yêu em không", "Xin chào bạn", "Hôm nay ăn gì?"] {
        let route = route_tool_intent(prompt);
        assert_eq!(route.decision, "suggest_chat", "prompt={prompt}");
        assert_eq!(route.task_type, "chat", "prompt={prompt}");
        assert_eq!(route.target_tab, "chat", "prompt={prompt}");
        assert!(route.payload_json.is_none(), "prompt={prompt}");
        assert!(route.message.contains("Chat thường"), "prompt={prompt}");
    }
}

#[test]
fn ffi_route_tool_intent_returns_ok_envelope() {
    let input = CString::new("Tạo video steve đi mine 10s").expect("cstr");
    let ptr = pinepocket_route_tool_intent(input.as_ptr());
    assert!(!ptr.is_null());
    let raw = unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .expect("utf8")
        .to_string();
    pinepocket_string_free(ptr);
    let parsed: Value = serde_json::from_str(&raw).expect("valid json");
    assert_eq!(parsed["ok"], true);
    assert_eq!(parsed["data"]["decision"], "matched_json");
    assert_eq!(parsed["data"]["task_type"], "3d_scene_json");
}
