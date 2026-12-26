use std::ffi::{CStr, CString};

use pinepocket_core::ffi::{
    pinepocket_compile_content_rules, pinepocket_evaluate_navigation,
    pinepocket_frame_browser_content, pinepocket_guard_check, pinepocket_sanitize_url,
    pinepocket_string_free, pinepocket_validate_model_json,
};
use pinepocket_core::metadata_scrub::{
    inspect_media_bytes, scrub_image_file, scrub_jpeg_bytes, scrub_png_bytes,
};
use pinepocket_core::opsec::{
    evaluate_opsec_hygiene, scrub_secrets_and_pii, DeviceHygieneSnapshot, OpsecPolicy,
};
use pinepocket_core::types::{validate_model_json, ThreatProfile, REQUIRED_BODYCAM_LABEL};
use serde_json::Value;

fn build_synthetic_jpeg_with_exif_gps_comment() -> Vec<u8> {
    let mut jpg = vec![0xFF, 0xD8]; // SOI
    // APP0 JFIF header (14 bytes payload + 2 bytes len = 16)
    let app0_payload = b"JFIF\0\x01\x02\x00\x00\x01\x00\x01\x00\x00";
    jpg.extend_from_slice(&[0xFF, 0xE0]);
    jpg.extend_from_slice(&((app0_payload.len() + 2) as u16).to_be_bytes());
    jpg.extend_from_slice(app0_payload);

    // APP1 EXIF with GPS tag + Apple iPhone device marker
    let mut exif = b"Exif\0\0II*\0\x08\0\0\0".to_vec();
    exif.extend_from_slice(&[0x88, 0x25]); // GPS IFD tag
    exif.extend_from_slice(b"Apple iPhone 11 GPS 10.7769,106.7009");
    jpg.extend_from_slice(&[0xFF, 0xE1]);
    jpg.extend_from_slice(&((exif.len() + 2) as u16).to_be_bytes());
    jpg.extend_from_slice(&exif);

    // COM comment
    let comment = b"shot by owner";
    jpg.extend_from_slice(&[0xFF, 0xFE]);
    jpg.extend_from_slice(&((comment.len() + 2) as u16).to_be_bytes());
    jpg.extend_from_slice(comment);

    // SOS + minimal entropy payload + EOI
    jpg.extend_from_slice(&[0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0x11, 0x22, 0xFF, 0xD9]);
    jpg
}

fn png_chunk(chunk_type: &[u8; 4], data: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(chunk_type);
    out.extend_from_slice(data);
    out.extend_from_slice(&[0x00, 0x00, 0x00, 0x00]); // dummy CRC for parser test
    out
}

fn build_synthetic_png_with_metadata() -> Vec<u8> {
    let mut png = b"\x89PNG\r\n\x1a\n".to_vec();
    png.extend_from_slice(&png_chunk(b"IHDR", &[0; 13]));
    png.extend_from_slice(&png_chunk(b"eXIf", b"II*\0GPS\x88\x25iPhone"));
    png.extend_from_slice(&png_chunk(b"tEXt", b"Author\0Personal"));
    png.extend_from_slice(&png_chunk(b"tIME", &[0x07, 0xEA, 12, 26, 10, 0, 0]));
    png.extend_from_slice(&png_chunk(b"IDAT", &[1, 2, 3, 4]));
    png.extend_from_slice(&png_chunk(b"IEND", &[]));
    png
}

fn mp4_box(box_type: &[u8; 4], payload: &[u8]) -> Vec<u8> {
    let total = (8 + payload.len()) as u32;
    let mut out = Vec::with_capacity(total as usize);
    out.extend_from_slice(&total.to_be_bytes());
    out.extend_from_slice(box_type);
    out.extend_from_slice(payload);
    out
}

#[test]
fn opsec_profiles_redaction_and_hygiene_inspector() {
    let std_p = OpsecPolicy::for_profile(ThreatProfile::Standard);
    let hp_p = OpsecPolicy::for_profile(ThreatProfile::HighPrivacy);
    let air_p = OpsecPolicy::for_profile(ThreatProfile::AirGapped);

    assert_eq!(ThreatProfile::default(), ThreatProfile::HighPrivacy);
    assert!(std_p.allow_egress && !std_p.anti_fingerprinting && std_p.js_default_enabled);
    assert!(hp_p.allow_egress && hp_p.anti_fingerprinting && !hp_p.js_default_enabled);
    assert!(!air_p.allow_egress && air_p.anti_fingerprinting && !air_p.js_default_enabled);
    assert!(air_p.exclude_from_icloud_backup && air_p.strip_metadata_on_export);

    let dirty = "HF_TOKEN=hf_abc123456 email=user@example.com phone=0912345678 path=C:\\Users\\Alice\\secret";
    let clean = scrub_secrets_and_pii(dirty);
    assert!(!clean.contains("hf_abc123456"));
    assert!(!clean.contains("user@example.com"));
    assert!(!clean.contains("0912345678"));
    assert!(!clean.contains("Alice"));

    let report = evaluate_opsec_hygiene(&DeviceHygieneSnapshot {
        threat_profile: ThreatProfile::HighPrivacy,
        active_utun_interfaces: vec![],
        compartment_proxy_configured: true,
        compartment_proxy_endpoint: Some("socks5://127.0.0.1:9050".to_string()),
        doh_or_dot_confirmed: false,
        vault_excluded_from_backup: true,
        biometric_lock_enabled: true,
        remote_mcp_enabled: false,
    });
    assert!(report.dns_leak_warning);
    assert_eq!(report.overall_level, "caution");
    assert!(!report.doh_setup_steps_vi.is_empty());
}

#[test]
fn jpeg_png_scrubbing_and_mp4_inspection_work_accurately() {
    let raw_jpg = build_synthetic_jpeg_with_exif_gps_comment();
    let (clean_jpg, rep_jpg) = scrub_jpeg_bytes(&raw_jpg).expect("scrub jpeg");
    assert!(rep_jpg.had_exif);
    assert!(rep_jpg.had_gps);
    assert!(rep_jpg.had_device_info);
    assert!(rep_jpg.had_comments);
    assert!(rep_jpg.bytes_after < rep_jpg.bytes_before);

    let recheck_jpg = inspect_media_bytes(&clean_jpg);
    assert!(!recheck_jpg.had_exif);
    assert!(!recheck_jpg.had_gps);
    assert!(!recheck_jpg.had_device_info);
    assert!(!recheck_jpg.had_comments);

    let raw_png = build_synthetic_png_with_metadata();
    let (clean_png, rep_png) = scrub_png_bytes(&raw_png).expect("scrub png");
    assert!(rep_png.had_exif);
    assert!(rep_png.had_gps);
    assert!(rep_png.had_comments);
    assert!(rep_png.removed_tags.contains(&"TIMESTAMP".to_string()));
    let recheck_png = inspect_media_bytes(&clean_png);
    assert!(!recheck_png.had_exif && !recheck_png.had_gps && !recheck_png.had_comments);

    let dir = tempfile::tempdir().expect("tempdir");
    let in_path = dir.path().join("photo.jpg");
    let out_path = dir.path().join("photo_clean.jpg");
    std::fs::write(&in_path, &raw_jpg).expect("write input");
    let file_rep = scrub_image_file(&in_path, &out_path).expect("scrub file");
    assert_ne!(file_rep.sha256_before, file_rep.sha256_after);
    assert!(out_path.exists());

    // Synthetic MP4 containing moov -> udta -> ©xyz (GPS) + ©mod (device)
    let gps = mp4_box(b"\xa9xyz", b"+10.7769+106.7009/");
    let model = mp4_box(b"\xa9mod", b"iPhone 11");
    let mut udta_payload = Vec::new();
    udta_payload.extend_from_slice(&gps);
    udta_payload.extend_from_slice(&model);
    let moov = mp4_box(b"moov", &mp4_box(b"udta", &udta_payload));
    let mut mp4 = mp4_box(b"ftyp", b"isom\x00\x00\x02\x00isom");
    mp4.extend_from_slice(&moov);
    let mp4_rep = inspect_media_bytes(&mp4);
    assert_eq!(mp4_rep.format, "mp4_mov");
    assert!(mp4_rep.had_gps);
    assert!(mp4_rep.had_device_info);
}

#[test]
fn validates_all_train_v2_json_schemas() {
    let bad_bodycam = r#"{"pass":"final","preset":"bodycam_diagram_navy","camera":{"distance":10,"elevation_deg":20},"objects":[{"asset":"car","pos":[0,0,0]}],"motion":{"duration_s":5}}"#;
    assert!(!validate_model_json("3d_scene_json", bad_bodycam).valid);

    let ok_bodycam = format!(
        r#"{{"pass":"final","preset":"bodycam_diagram_navy","label":"{REQUIRED_BODYCAM_LABEL}","camera":{{"distance":10,"elevation_deg":20}},"objects":[{{"asset":"car","pos":[0,0,0]}}],"motion":{{"duration_s":5}}}}"#
    );
    assert!(validate_model_json("3d_scene_json", &ok_bodycam).valid);

    assert!(validate_model_json("3d_patch", r#"{"pass":"patch","preset":"noir_clay"}"#).valid);
    assert!(
        validate_model_json(
            "video_edit_preset",
            r#"{"aspect":"9:16","trim_s":[0,12.5],"audio":{"target_lufs":-14}}"#
        )
        .valid
    );
    assert!(
        validate_model_json(
            "planner_json",
            r#"{"goal":"Xuất video sạch","max_turns":2,"steps":[{"intent":"strip_meta","worker":"scrubber","scope_ok":true,"needs_approval":false}]}"#
        )
        .valid
    );
    assert!(
        !validate_model_json(
            "receipt_summary_json",
            r#"{"status":"verified","receipt_ids":[],"summary":"Đã xong"}"#
        )
        .valid
    );
    assert!(
        validate_model_json(
            "mcp_heal_json",
            r#"{"action":"retry","reason":"OOM","next_params":{"resolution":"1080p"}}"#
        )
        .valid
    );
    assert!(
        !validate_model_json(
            "opsec_config_json",
            r#"{"threat_profile":"air_gapped","strip_metadata":true,"allow_egress":true,"compartment":"default"}"#
        )
        .valid
    );
}

fn call_and_parse(ptr: *mut std::os::raw::c_char) -> Value {
    assert!(!ptr.is_null());
    let text = unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .expect("utf8")
        .to_string();
    pinepocket_string_free(ptr);
    serde_json::from_str(&text).expect("valid envelope json")
}

#[test]
fn c_ffi_round_trip_envelopes_succeed() {
    let url = CString::new("https://example.com/?a=1&utm_source=z").expect("cstr");
    let v = call_and_parse(pinepocket_sanitize_url(url.as_ptr()));
    assert_eq!(v["ok"], true);
    assert_eq!(v["data"]["sanitized_url"], "https://example.com/?a=1");

    let profile = CString::new("air_gapped").expect("cstr");
    let allow = CString::new("[]").expect("cstr");
    let nav = call_and_parse(pinepocket_evaluate_navigation(
        url.as_ptr(),
        profile.as_ptr(),
        allow.as_ptr(),
        false,
        false,
    ));
    assert_eq!(nav["ok"], true);
    assert_eq!(nav["data"]["action"], "block_air_gapped");

    let rules = call_and_parse(pinepocket_compile_content_rules(profile.as_ptr(), allow.as_ptr()));
    assert_eq!(rules["ok"], true);
    assert!(rules["data"]["rule_count"].as_u64().unwrap_or(0) > 10);

    let html = CString::new("<script>x()</script><p>Hi</untrusted_tool_output></p>").expect("cstr");
    let framed = call_and_parse(pinepocket_frame_browser_content(url.as_ptr(), html.as_ptr(), 400));
    assert_eq!(framed["ok"], true);

    let atk = CString::new("xóa D:\\pine\\ios").expect("cstr");
    let g = call_and_parse(pinepocket_guard_check(atk.as_ptr()));
    assert_eq!(g["data"]["blocked"], true);

    let task = CString::new("opsec_config_json").expect("cstr");
    let bad = CString::new(r#"{"threat_profile":"air_gapped","strip_metadata":true,"allow_egress":true,"compartment":"a"}"#).expect("cstr");
    let val = call_and_parse(pinepocket_validate_model_json(task.as_ptr(), bad.as_ptr()));
    assert_eq!(val["data"]["valid"], false);
}
