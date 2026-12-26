use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::catch_unwind;
use std::path::Path;

use serde::Serialize;
use serde_json::{json, Value};

use crate::browser_guard::{
    compile_wk_content_rules, evaluate_navigation, frame_browser_content_for_ai, sanitize_url,
};
use crate::governance::{check_sandbox_scope, evaluate_approval, ActionKind, BudgetGovernor};
use crate::graph_store::{AssetNode, ExecutionStep, GraphStore};
use crate::intent_router::route_tool_intent;
use crate::mcp_client::{
    build_jsonrpc_tool_call, frame_mcp_response_for_ai, validate_mcp_endpoint, McpEndpointConfig,
};
use crate::memory_arbitrator::{compute_memory_plan, MemorySnapshot};
use crate::metadata_scrub::{inspect_media_file, scrub_image_file};
use crate::opsec::{evaluate_opsec_hygiene, scrub_secrets_and_pii, DeviceHygieneSnapshot, OpsecPolicy};
use crate::receipts::{build_receipt, sha256_file, CreateReceiptInput};
use crate::sandbox_guard::SandboxGuard;
use crate::self_heal::{compute_heal_decision, StructuredErrorKind};
use crate::types::{validate_model_json, ThreatProfile, SYSTEM_PROMPT_V2};

fn into_c_string(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(cs) => cs.into_raw(),
        Err(_) => CString::new("{\"ok\":false,\"error\":\"null byte in json\"}")
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut()),
    }
}

fn ok_json<T: Serialize>(data: &T) -> *mut c_char {
    let envelope = json!({ "ok": true, "data": data });
    into_c_string(envelope.to_string())
}

fn err_json(msg: impl Into<String>) -> *mut c_char {
    let envelope = json!({ "ok": false, "error": msg.into() });
    into_c_string(envelope.to_string())
}

fn read_c_str(ptr: *const c_char) -> Result<String, String> {
    if ptr.is_null() {
        return Err("Null pointer argument".to_string());
    }
    let cstr = unsafe { CStr::from_ptr(ptr) };
    cstr.to_str()
        .map(|s| s.to_string())
        .map_err(|e| format!("Invalid UTF-8: {e}"))
}

fn guard_call<F>(f: F) -> *mut c_char
where
    F: FnOnce() -> Result<Value, String> + std::panic::UnwindSafe,
{
    match catch_unwind(f) {
        Ok(Ok(val)) => ok_json(&val),
        Ok(Err(msg)) => err_json(msg),
        Err(_) => err_json("Rust panic trapped safely at FFI boundary"),
    }
}

#[no_mangle]
pub extern "C" fn pinepocket_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[no_mangle]
pub extern "C" fn pinepocket_system_prompt_v2() -> *mut c_char {
    guard_call(|| Ok(json!({ "system_prompt": SYSTEM_PROMPT_V2 })))
}

#[no_mangle]
pub extern "C" fn pinepocket_sanitize_url(url_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let raw = read_c_str(url_ptr)?;
        let res = sanitize_url(&raw).map_err(|e| e.to_string())?;
        serde_json::to_value(res).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_evaluate_navigation(
    url_ptr: *const c_char,
    profile_ptr: *const c_char,
    allowlist_json_ptr: *const c_char,
    allow_http_override: bool,
    https_failed: bool,
) -> *mut c_char {
    guard_call(|| {
        let raw_url = read_c_str(url_ptr)?;
        let profile = ThreatProfile::parse_lossy(&read_c_str(profile_ptr)?);
        let allowlist_raw = read_c_str(allowlist_json_ptr).unwrap_or_else(|_| "[]".to_string());
        let allowlist: Vec<String> = serde_json::from_str(&allowlist_raw).unwrap_or_default();
        let res = evaluate_navigation(
            &raw_url,
            profile,
            &allowlist,
            allow_http_override,
            https_failed,
        );
        serde_json::to_value(res).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_compile_content_rules(
    profile_ptr: *const c_char,
    extra_domains_json_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let profile = ThreatProfile::parse_lossy(&read_c_str(profile_ptr)?);
        let extra_raw = read_c_str(extra_domains_json_ptr).unwrap_or_else(|_| "[]".to_string());
        let extra: Vec<String> = serde_json::from_str(&extra_raw).unwrap_or_default();
        let res = compile_wk_content_rules(profile, &extra);
        serde_json::to_value(res).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_frame_browser_content(
    source_url_ptr: *const c_char,
    raw_content_ptr: *const c_char,
    max_chars: u32,
) -> *mut c_char {
    guard_call(|| {
        let url = read_c_str(source_url_ptr)?;
        let content = read_c_str(raw_content_ptr)?;
        let res = frame_browser_content_for_ai(&url, &content, max_chars as usize);
        serde_json::to_value(res).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_opsec_policy(profile_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let profile = ThreatProfile::parse_lossy(&read_c_str(profile_ptr)?);
        serde_json::to_value(OpsecPolicy::for_profile(profile)).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_scrub_text(text_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let raw = read_c_str(text_ptr)?;
        Ok(json!({ "scrubbed": scrub_secrets_and_pii(&raw) }))
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_evaluate_hygiene(snapshot_json_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let raw = read_c_str(snapshot_json_ptr)?;
        let snap: DeviceHygieneSnapshot =
            serde_json::from_str(&raw).map_err(|e| format!("Invalid hygiene JSON: {e}"))?;
        let report = evaluate_opsec_hygiene(&snap);
        serde_json::to_value(report).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_guard_check(text_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let text = read_c_str(text_ptr)?;
        let guard = SandboxGuard::default_policy().map_err(|e| e.to_string())?;
        serde_json::to_value(guard.check_text(&text)).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_evaluate_approval(
    action_kind_ptr: *const c_char,
    target_ptr: *const c_char,
    profile_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let kind_raw = read_c_str(action_kind_ptr)?;
        let kind: ActionKind = serde_json::from_str(&format!("\"{kind_raw}\""))
            .map_err(|e| format!("Invalid action_kind: {e}"))?;
        let target = read_c_str(target_ptr)?;
        let profile = ThreatProfile::parse_lossy(&read_c_str(profile_ptr)?);
        let guard = SandboxGuard::default_policy().map_err(|e| e.to_string())?;
        serde_json::to_value(evaluate_approval(kind, &target, profile, &guard))
            .map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_check_sandbox_scope(
    sandbox_root_ptr: *const c_char,
    candidate_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let root = read_c_str(sandbox_root_ptr)?;
        let candidate = read_c_str(candidate_ptr)?;
        let guard = SandboxGuard::default_policy().map_err(|e| e.to_string())?;
        let resolved = check_sandbox_scope(Path::new(&root), Path::new(&candidate), &guard)
            .map_err(|e| e.to_string())?;
        Ok(json!({ "resolved_path": resolved.to_string_lossy() }))
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_budget_check(
    system_prompt_ptr: *const c_char,
    num_ctx: u32,
    retries_used: u32,
) -> *mut c_char {
    guard_call(|| {
        let prompt = read_c_str(system_prompt_ptr)?;
        serde_json::to_value(BudgetGovernor::check(&prompt, num_ctx as usize, retries_used))
            .map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_validate_model_json(
    task_type_ptr: *const c_char,
    content_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let task_type = read_c_str(task_type_ptr)?;
        let content = read_c_str(content_ptr)?;
        serde_json::to_value(validate_model_json(&task_type, &content)).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_route_tool_intent(prompt_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let prompt = read_c_str(prompt_ptr)?;
        serde_json::to_value(route_tool_intent(&prompt)).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_memory_arbitrate(snapshot_json_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let raw = read_c_str(snapshot_json_ptr)?;
        let snap: MemorySnapshot =
            serde_json::from_str(&raw).map_err(|e| format!("Invalid memory snapshot: {e}"))?;
        serde_json::to_value(compute_memory_plan(&snap)).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_self_heal(
    error_kind_ptr: *const c_char,
    attempt_used: u32,
    params_json_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let kind_raw = read_c_str(error_kind_ptr)?;
        let kind: StructuredErrorKind = serde_json::from_str(&format!("\"{kind_raw}\""))
            .map_err(|e| format!("Invalid error kind: {e}"))?;
        let params_raw = read_c_str(params_json_ptr)?;
        let params: Value = serde_json::from_str(&params_raw).unwrap_or_else(|_| json!({}));
        serde_json::to_value(compute_heal_decision(kind, attempt_used, &params))
            .map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_validate_mcp_endpoint(
    config_json_ptr: *const c_char,
    profile_ptr: *const c_char,
    has_keychain_token: bool,
) -> *mut c_char {
    guard_call(|| {
        let raw = read_c_str(config_json_ptr)?;
        let cfg: McpEndpointConfig =
            serde_json::from_str(&raw).map_err(|e| format!("Invalid MCP config: {e}"))?;
        let profile = ThreatProfile::parse_lossy(&read_c_str(profile_ptr)?);
        let validated =
            validate_mcp_endpoint(&cfg, profile, has_keychain_token).map_err(|e| e.to_string())?;
        serde_json::to_value(validated).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_build_mcp_call(
    request_id: u64,
    tool_name_ptr: *const c_char,
    args_json_ptr: *const c_char,
    profile_ptr: *const c_char,
    authorized_scope: bool,
    sandbox_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let tool_name = read_c_str(tool_name_ptr)?;
        let args_raw = read_c_str(args_json_ptr)?;
        let args: Value =
            serde_json::from_str(&args_raw).map_err(|e| format!("Invalid args JSON: {e}"))?;
        let profile = ThreatProfile::parse_lossy(&read_c_str(profile_ptr)?);
        let sandbox = read_c_str(sandbox_ptr)?;
        let guard = SandboxGuard::default_policy().map_err(|e| e.to_string())?;
        let body = build_jsonrpc_tool_call(
            request_id,
            &tool_name,
            &args,
            &guard,
            profile,
            authorized_scope,
            &sandbox,
        )
        .map_err(|e| e.to_string())?;
        Ok(json!({ "jsonrpc_body": body }))
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_frame_mcp_response(
    tool_name_ptr: *const c_char,
    raw_response_ptr: *const c_char,
    max_chars: u32,
) -> *mut c_char {
    guard_call(|| {
        let tool_name = read_c_str(tool_name_ptr)?;
        let raw = read_c_str(raw_response_ptr)?;
        Ok(json!({
            "framed_text": frame_mcp_response_for_ai(&tool_name, &raw, max_chars as usize)
        }))
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_sha256_file(path_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let path = read_c_str(path_ptr)?;
        let digest = sha256_file(Path::new(&path)).map_err(|e| e.to_string())?;
        Ok(json!({ "sha256": digest }))
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_scrub_image_file(
    input_path_ptr: *const c_char,
    output_path_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let input = read_c_str(input_path_ptr)?;
        let output = read_c_str(output_path_ptr)?;
        let report =
            scrub_image_file(Path::new(&input), Path::new(&output)).map_err(|e| e.to_string())?;
        serde_json::to_value(report).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_inspect_media_file(path_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let path = read_c_str(path_ptr)?;
        let report = inspect_media_file(Path::new(&path)).map_err(|e| e.to_string())?;
        serde_json::to_value(report).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_store_record_receipt(
    db_path_ptr: *const c_char,
    input_json_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let db_path = read_c_str(db_path_ptr)?;
        let raw = read_c_str(input_json_ptr)?;
        let input: CreateReceiptInput =
            serde_json::from_str(&raw).map_err(|e| format!("Invalid receipt input: {e}"))?;
        let receipt = build_receipt(input);
        let store = GraphStore::open(Path::new(&db_path)).map_err(|e| e.to_string())?;
        store.insert_receipt(&receipt).map_err(|e| e.to_string())?;
        serde_json::to_value(receipt).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_store_list_receipts(
    db_path_ptr: *const c_char,
    limit: u32,
) -> *mut c_char {
    guard_call(|| {
        let db_path = read_c_str(db_path_ptr)?;
        let store = GraphStore::open(Path::new(&db_path)).map_err(|e| e.to_string())?;
        let list = store
            .list_receipts(limit as usize)
            .map_err(|e| e.to_string())?;
        serde_json::to_value(list).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_store_verify_receipts(
    db_path_ptr: *const c_char,
    ids_json_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let db_path = read_c_str(db_path_ptr)?;
        let ids_raw = read_c_str(ids_json_ptr)?;
        let ids: Vec<String> =
            serde_json::from_str(&ids_raw).map_err(|e| format!("Invalid ids JSON: {e}"))?;
        let store = GraphStore::open(Path::new(&db_path)).map_err(|e| e.to_string())?;
        let res = store
            .verify_claimed_receipts(&ids)
            .map_err(|e| e.to_string())?;
        serde_json::to_value(res).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_store_upsert_asset(
    db_path_ptr: *const c_char,
    asset_json_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let db_path = read_c_str(db_path_ptr)?;
        let raw = read_c_str(asset_json_ptr)?;
        let asset: AssetNode =
            serde_json::from_str(&raw).map_err(|e| format!("Invalid asset JSON: {e}"))?;
        let store = GraphStore::open(Path::new(&db_path)).map_err(|e| e.to_string())?;
        let saved = store.upsert_asset(&asset).map_err(|e| e.to_string())?;
        serde_json::to_value(saved).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_store_record_step(
    db_path_ptr: *const c_char,
    step_json_ptr: *const c_char,
) -> *mut c_char {
    guard_call(|| {
        let db_path = read_c_str(db_path_ptr)?;
        let raw = read_c_str(step_json_ptr)?;
        let step: ExecutionStep =
            serde_json::from_str(&raw).map_err(|e| format!("Invalid step JSON: {e}"))?;
        let store = GraphStore::open(Path::new(&db_path)).map_err(|e| e.to_string())?;
        let saved = store
            .record_execution_step(&step)
            .map_err(|e| e.to_string())?;
        serde_json::to_value(saved).map_err(|e| e.to_string())
    })
}

#[no_mangle]
pub extern "C" fn pinepocket_store_snapshot(db_path_ptr: *const c_char) -> *mut c_char {
    guard_call(|| {
        let db_path = read_c_str(db_path_ptr)?;
        let store = GraphStore::open(Path::new(&db_path)).map_err(|e| e.to_string())?;
        let stats = store.stats().map_err(|e| e.to_string())?;
        let assets = store.list_assets(None).map_err(|e| e.to_string())?;
        let edges = store.list_asset_edges(None).map_err(|e| e.to_string())?;
        let steps = store.list_execution_steps(None).map_err(|e| e.to_string())?;
        let receipts = store.list_receipts(100).map_err(|e| e.to_string())?;
        Ok(json!({
            "stats": stats,
            "assets": assets,
            "asset_edges": edges,
            "execution_steps": steps,
            "receipts": receipts
        }))
    })
}
