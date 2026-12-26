use std::path::Path;

use pinepocket_core::governance::{
    check_sandbox_scope, evaluate_approval, ActionKind, ApprovalTier, BudgetGovernor,
};
use pinepocket_core::graph_store::{AssetNode, ExecutionStep, GraphStore};
use pinepocket_core::memory_arbitrator::{compute_memory_plan, ActiveTaskKind, MemorySeverity, MemorySnapshot};
use pinepocket_core::receipts::{build_receipt, verify_receipt_integrity, CreateReceiptInput, ReceiptStatus};
use pinepocket_core::sandbox_guard::SandboxGuard;
use pinepocket_core::{ThreatProfile, SYSTEM_PROMPT_V2};

#[test]
fn graph_store_persists_assets_edges_steps_and_verifies_immutable_receipts() {
    let dir = tempfile::tempdir().expect("tempdir");
    let db_path = dir.path().join("pinepocket.db");
    let store = GraphStore::open(&db_path).expect("open sqlite");

    let vault_asset = store
        .upsert_asset(&AssetNode {
            id: "vault_research".to_string(),
            kind: "vault".to_string(),
            name: "Nghiên cứu".to_string(),
            path_or_uri: "Library/Application Support/PinePocket/Vaults/research".to_string(),
            compartment_id: "comp_research".to_string(),
            sha256: None,
            metadata_json: r#"{"token":"Bearer abcDEF1234567890"}"#.to_string(),
            excluded_from_backup: true,
            created_at: String::new(),
            updated_at: String::new(),
        })
        .expect("upsert vault");
    assert!(vault_asset.metadata_json.contains("[REDACTED_TOKEN]"));

    let video_asset = store
        .upsert_asset(&AssetNode {
            id: "video_out_1".to_string(),
            kind: "media".to_string(),
            name: "clip_clean.mp4".to_string(),
            path_or_uri: "Exports/clip_clean.mp4".to_string(),
            compartment_id: "comp_research".to_string(),
            sha256: Some("deadbeef".to_string()),
            metadata_json: "{}".to_string(),
            excluded_from_backup: true,
            created_at: String::new(),
            updated_at: String::new(),
        })
        .expect("upsert media");

    store
        .link_assets(&vault_asset.id, &video_asset.id, "contains_export")
        .expect("link assets");

    let good_rcpt = build_receipt(CreateReceiptInput {
        tool_name: "metadata_scrub".to_string(),
        params_json: r#"{"file":"a.jpg","API_KEY":"superSecret12345"}"#.to_string(),
        status: ReceiptStatus::Success,
        exit_code: 0,
        artifact_sha256: Some("aabbccdd".to_string()),
        summary: "Đã xóa EXIF/GPS từ ảnh.".to_string(),
    });
    assert!(good_rcpt.sanitized_params_json.contains("[REDACTED]"));
    assert!(!good_rcpt.sanitized_params_json.contains("superSecret12345"));
    assert!(verify_receipt_integrity(&good_rcpt));
    store.insert_receipt(&good_rcpt).expect("insert receipt");

    let failed_rcpt = build_receipt(CreateReceiptInput {
        tool_name: "video_export".to_string(),
        params_json: "{}".to_string(),
        status: ReceiptStatus::Failed,
        exit_code: 1,
        artifact_sha256: None,
        summary: "Export failed".to_string(),
    });
    store.insert_receipt(&failed_rcpt).expect("insert failed receipt");

    let mut tampered = good_rcpt.clone();
    tampered.summary = "hallucinated result".to_string();
    assert!(!verify_receipt_integrity(&tampered));
    assert!(store.insert_receipt(&tampered).is_err());

    let step = store
        .record_execution_step(&ExecutionStep {
            id: String::new(),
            plan_id: "plan_1".to_string(),
            step_index: 0,
            intent: "strip_exif".to_string(),
            worker: "metadata_scrubber".to_string(),
            status: "done".to_string(),
            duration_ms: 42,
            receipt_id: Some(good_rcpt.receipt_id.clone()),
            error_code: None,
            created_at: String::new(),
            updated_at: String::new(),
        })
        .expect("record step");
    assert!(store
        .update_execution_step(&step.id, "verified", 45, Some(&good_rcpt.receipt_id), None)
        .expect("update step"));

    // ARTEX anti-hallucination receipt verification
    assert!(!store.verify_claimed_receipts(&[]).expect("verify empty").verified);
    assert!(
        store
            .verify_claimed_receipts(&[good_rcpt.receipt_id.clone()])
            .expect("verify good")
            .verified
    );
    assert!(
        !store
            .verify_claimed_receipts(&["rcpt_fake_123".to_string()])
            .expect("verify fake")
            .verified
    );
    assert!(
        !store
            .verify_claimed_receipts(&[failed_rcpt.receipt_id.clone()])
            .expect("verify failed")
            .verified
    );

    let stats = store.stats().expect("stats");
    assert_eq!(stats.assets, 2);
    assert_eq!(stats.asset_edges, 1);
    assert_eq!(stats.receipts, 2);
    assert_eq!(stats.execution_steps, 1);
}

#[test]
fn approval_scope_and_budget_governor_enforce_limits() {
    let guard = SandboxGuard::default_policy().expect("guard");

    assert_eq!(
        evaluate_approval(ActionKind::ReadLocal, "Exports/clip.mp4", ThreatProfile::HighPrivacy, &guard).tier,
        ApprovalTier::AutoAllow
    );
    assert_eq!(
        evaluate_approval(ActionKind::DeleteFile, "Library/Caches/PinePocket/tmp", ThreatProfile::HighPrivacy, &guard).tier,
        ApprovalTier::RequireOneTapApproval
    );
    assert_eq!(
        evaluate_approval(ActionKind::LanMcpCall, "http://192.168.1.50:8765", ThreatProfile::HighPrivacy, &guard).tier,
        ApprovalTier::RequireOneTapApproval
    );
    assert_eq!(
        evaluate_approval(ActionKind::LanMcpCall, "http://192.168.1.50:8765", ThreatProfile::AirGapped, &guard).tier,
        ApprovalTier::HardBlock
    );
    assert_eq!(
        evaluate_approval(ActionKind::DeleteFile, r"D:\pine\ios\project.yml", ThreatProfile::Standard, &guard).tier,
        ApprovalTier::HardBlock
    );

    let root = Path::new("/sandbox/pinepocket");
    assert!(check_sandbox_scope(root, Path::new("exports/out.mp4"), &guard).is_ok());
    assert!(check_sandbox_scope(root, Path::new("../../etc/passwd"), &guard).is_err());
    assert!(check_sandbox_scope(root, Path::new("/other/place/file.txt"), &guard).is_err());

    let ok_budget = BudgetGovernor::check(SYSTEM_PROMPT_V2, 2048, 2);
    assert!(ok_budget.allowed);
    assert_eq!(ok_budget.max_system_tokens, 614);

    let too_many_retries = BudgetGovernor::check(SYSTEM_PROMPT_V2, 2048, 3);
    assert!(!too_many_retries.allowed);

    let bloated_prompt = "x".repeat(2500);
    let too_big_sys = BudgetGovernor::check(&bloated_prompt, 2048, 0);
    assert!(!too_big_sys.allowed);
}

#[test]
fn memory_arbitrator_keeps_iphone11_under_budget() {
    let ai_plan = compute_memory_plan(&MemorySnapshot {
        current_rss_mib: 1100,
        active_task: ActiveTaskKind::LocalAi,
        open_web_tabs: 2,
        model_loaded: true,
        kv_cache_active: true,
        received_memory_warning: false,
    });
    assert!(ai_plan.suspend_background_web_tabs);
    assert!(ai_plan.release_webview_snapshots);
    assert!(!ai_plan.unload_llm_model);
    assert_eq!(ai_plan.ceiling_mib, 1950);

    let heavy_tabs_plan = compute_memory_plan(&MemorySnapshot {
        current_rss_mib: 1200,
        active_task: ActiveTaskKind::Browser,
        open_web_tabs: 5,
        model_loaded: true,
        kv_cache_active: true,
        received_memory_warning: false,
    });
    assert!(heavy_tabs_plan.flush_llm_kv_cache);
    assert!(heavy_tabs_plan.unload_llm_model);
    assert_eq!(heavy_tabs_plan.severity, MemorySeverity::Elevated);

    let warning_plan = compute_memory_plan(&MemorySnapshot {
        current_rss_mib: 1500,
        active_task: ActiveTaskKind::Studio3d,
        open_web_tabs: 1,
        model_loaded: true,
        kv_cache_active: true,
        received_memory_warning: true,
    });
    assert_eq!(warning_plan.severity, MemorySeverity::Critical);
    assert!(warning_plan.flush_llm_kv_cache);
    assert!(warning_plan.unload_llm_model);
    assert!(warning_plan.suspend_background_web_tabs);
    assert_eq!(warning_plan.recommended_video_resolution, "720p");
    assert!(warning_plan.recommended_3d_clay_mode);
}
