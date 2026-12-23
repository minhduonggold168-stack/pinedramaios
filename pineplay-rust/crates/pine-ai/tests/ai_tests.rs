use std::collections::VecDeque;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use pine_ai::agent::{
    AgentEvent, AgentOutcome, AgentRunner, ExecFuture, ToolExecutionResult, ToolExecutor,
};
use pine_ai::ollama::{
    apply_sliding_window, is_vram_oom_error, BoxFuture, CancelSignal, ChatMessage, LlmBackend,
    LlmError, LlmRequestOptions, OllamaConfig, TokenCallback, DEFAULT_NUM_BATCH, DEFAULT_NUM_CTX,
};
use pine_ai::parser::{extract_media_search_call, parse_tool_calls};
use pine_core::{ToolCall, ToolRegistry};
use serde_json::{json, Value};

struct MockLlm {
    replies: Mutex<VecDeque<Result<String, LlmError>>>,
    seen_messages: Mutex<Vec<Vec<ChatMessage>>>,
    unload_calls: AtomicUsize,
}

impl MockLlm {
    fn new(replies: Vec<&str>) -> Self {
        Self {
            replies: Mutex::new(replies.into_iter().map(|s| Ok(s.to_string())).collect()),
            seen_messages: Mutex::new(Vec::new()),
            unload_calls: AtomicUsize::new(0),
        }
    }

    fn with_results(replies: Vec<Result<String, LlmError>>) -> Self {
        Self {
            replies: Mutex::new(replies.into_iter().collect()),
            seen_messages: Mutex::new(Vec::new()),
            unload_calls: AtomicUsize::new(0),
        }
    }

    fn captured_turns(&self) -> Vec<Vec<ChatMessage>> {
        self.seen_messages.lock().unwrap().clone()
    }

    fn unloads(&self) -> usize {
        self.unload_calls.load(Ordering::SeqCst)
    }
}

impl LlmBackend for MockLlm {
    fn chat<'a>(&'a self, messages: &'a [ChatMessage]) -> BoxFuture<'a, Result<String, LlmError>> {
        self.seen_messages.lock().unwrap().push(messages.to_vec());
        let reply = self
            .replies
            .lock()
            .unwrap()
            .pop_front()
            .unwrap_or_else(|| Ok("Xong.".to_string()));
        Box::pin(async move { reply })
    }

    fn unload_ram<'a>(&'a self) -> BoxFuture<'a, Result<(), LlmError>> {
        self.unload_calls.fetch_add(1, Ordering::SeqCst);
        Box::pin(async { Ok(()) })
    }
}

struct MockExecutor {
    handler: Arc<dyn Fn(&ToolCall, usize) -> ToolExecutionResult + Send + Sync>,
    calls: Mutex<Vec<ToolCall>>,
}

impl MockExecutor {
    fn new<F>(f: F) -> Self
    where
        F: Fn(&ToolCall, usize) -> ToolExecutionResult + Send + Sync + 'static,
    {
        Self {
            handler: Arc::new(f),
            calls: Mutex::new(Vec::new()),
        }
    }

    fn recorded_calls(&self) -> Vec<ToolCall> {
        self.calls.lock().unwrap().clone()
    }
}

impl ToolExecutor for MockExecutor {
    fn execute<'a>(&'a self, call: &'a ToolCall) -> ExecFuture<'a> {
        let mut guard = self.calls.lock().unwrap();
        let idx = guard.len();
        guard.push(call.clone());
        drop(guard);
        let res = (self.handler)(call, idx);
        Box::pin(async move { res })
    }
}

#[test]
fn parses_escaped_sculta_tool_call_matching_pinecore_9b_output() {
    let raw = r#"Đang dựng khối mặt bích thép xước...
<tool_call>{"name": "sculta_3d", "arguments": {"action": "eval_export", "script_pipe": "flange = box(4, 2, 0.4) | mat(\"brushed_steel\", color=(0.55, 0.68, 0.85)) | cut(cyl(0.5, 1))", "output_path": "out/flange.glb", "export_format": "glb", "transparent_png": false}}</tool_call>"#;

    let parsed = parse_tool_calls(raw);
    assert!(parsed.parse_errors.is_empty(), "{:?}", parsed.parse_errors);
    assert_eq!(parsed.tool_calls.len(), 1);
    let pipe = parsed.tool_calls[0].arguments["script_pipe"].as_str().unwrap();
    assert!(pipe.contains(r#"mat("brushed_steel""#));
    assert!(extract_media_search_call(&parsed).is_none());
}

#[test]
fn ollama_payload_always_includes_num_ctx_3072_and_num_batch_128() {
    let cfg = OllamaConfig::default();
    assert_eq!(cfg.num_ctx, DEFAULT_NUM_CTX);
    assert_eq!(cfg.num_batch, DEFAULT_NUM_BATCH);
    assert_eq!(cfg.num_batch, 128);
    assert!(!cfg.cloud_advisor_enabled);
    assert!(cfg.effective_timeout().as_secs() >= 60);

    let payload = cfg.build_chat_payload(&[ChatMessage::user("hi")]);
    assert_eq!(payload["options"]["num_ctx"], 3072);
    assert_eq!(payload["options"]["num_batch"], 128);
}

#[test]
fn sliding_window_keeps_system_and_last_n_turns() {
    let mut msgs = vec![ChatMessage::system("SYS")];
    for i in 0..14 {
        msgs.push(ChatMessage::user(format!("u{i}")));
    }
    let w8 = apply_sliding_window(&msgs, 8);
    assert_eq!(w8.len(), 9); // 1 system + 8 turns
    assert_eq!(w8[0].role, "system");
    assert_eq!(w8[1].content, "u6");
    assert_eq!(w8[8].content, "u13");

    let w4 = apply_sliding_window(&msgs, 4);
    assert_eq!(w4.len(), 5);
    assert_eq!(w4[1].content, "u10");
}

#[tokio::test]
async fn auto_recovers_from_bad_alloc_with_unload_and_4_turn_retry() {
    let err = LlmError::Http {
        status: 500,
        body: "GGML_ASSERT(buffer) failed: std::bad_alloc".into(),
    };
    assert!(is_vram_oom_error(&err));

    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false).with_oom_retry_delay_ms(5);
    let llm = MockLlm::with_results(vec![
        Err(err),
        Ok("Đã tự phục hồi VRAM và phản hồi thành công.".into()),
    ]);
    let exec = MockExecutor::new(|_, _| ToolExecutionResult::ok(json!({})));

    let mut history = Vec::new();
    for i in 0..10 {
        history.push(ChatMessage::user(format!("turn {i}")));
    }

    let outcome = runner.run_turn(&llm, &exec, &history, "ping").await.unwrap();
    assert_eq!(llm.unloads(), 1);
    let turns = llm.captured_turns();
    assert_eq!(turns.len(), 2);
    // First attempt: 1 system + 8 turns
    assert_eq!(turns[0].len(), 9);
    // Retry after bad_alloc: 1 system + 4 turns
    assert_eq!(turns[1].len(), 5);
    assert!(matches!(outcome, AgentOutcome::Completed { .. }));
}

#[tokio::test]
async fn plain_hello_chat_never_triggers_media_search() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let llm = MockLlm::new(vec!["Xin chào! Tôi là PineCore-9B v2."]);
    let exec = MockExecutor::new(|_, _| ToolExecutionResult::ok(json!({})));

    let outcome = runner.run_turn(&llm, &exec, &[], "hello").await.unwrap();
    match outcome {
        AgentOutcome::Completed { media_search, executed_tools, .. } => {
            assert!(media_search.is_none());
            assert!(executed_tools.is_empty());
        }
        other => panic!("Expected Completed, got {other:?}"),
    }
}

#[tokio::test]
async fn sculta_exit_code_3_triggers_critique_self_repair_and_inline_media() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "sculta_3d", "arguments": {"action": "eval_export", "script_pipe": "flange = box(4,2,0.4) | cut(cyl(1.5,1))", "output_path": "out/flange.glb", "export_format": "glb", "transparent_png": false}}</tool_call>"#,
        r#"<tool_call>{"name": "sculta_3d", "arguments": {"action": "eval_export", "script_pipe": "flange = box(4,2,0.4) | cut(cyl(0.5,1))", "output_path": "out/flange.glb", "export_format": "glb", "transparent_png": false}}</tool_call>"#,
        "Đã tự sửa xong và xuất flange.glb.",
    ]);
    let exec = MockExecutor::new(|_, idx| {
        if idx == 0 {
            ToolExecutionResult::err(Some(3), json!({"issues": [{"code": "THIN_WALL"}]}))
        } else {
            ToolExecutionResult::ok(json!({"output_path": "out/flange.glb"}))
        }
    });

    let outcome = runner.run_turn(&llm, &exec, &[], "Tạo mặt bích").await.unwrap();
    match outcome {
        AgentOutcome::Completed { executed_tools, inline_media, steps_used, .. } => {
            assert_eq!(steps_used, 3);
            assert_eq!(executed_tools.len(), 2);
            assert_eq!(inline_media.len(), 1);
            assert_eq!(inline_media[0].kind, "glb");
        }
        other => panic!("Expected Completed, got {other:?}"),
    }
    let turns = llm.captured_turns();
    let tool_msg = turns[1].iter().find(|m| m.role == "tool").unwrap();
    let parsed: Value = serde_json::from_str(&tool_msg.content).unwrap();
    assert_eq!(parsed["exit_code"], 3);
    assert_eq!(parsed["self_repair_required"], true);
}

#[tokio::test]
async fn craft_mcp_not_installed_redirects_to_image_compose() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "craft_mcp_control", "arguments": {"app": "photocraft", "mcp_method": "canvas.add_layer", "args": {"name": "Title"}}}</tool_call>"#,
        r##"<tool_call>{"name": "image_compose", "arguments": {"canvas_size": "1280x720", "layers": [{"type": "solid", "color": "#0f172a"}], "output_path": "out/thumb.png"}}</tool_call>"##,
        "Đã chuyển sang image_compose.",
    ]);
    let exec = MockExecutor::new(|call, _| {
        if call.name == "craft_mcp_control" {
            ToolExecutionResult::err(None, json!({"ok": false, "error": "craft_mcp_not_installed", "fallback_hint": "image_compose | pine-nle"}))
        } else {
            ToolExecutionResult::ok(json!({"ok": true, "output_path": "out/thumb.png"}))
        }
    });

    let outcome = runner.run_turn(&llm, &exec, &[], "Thumbnail").await.unwrap();
    assert!(matches!(outcome, AgentOutcome::Completed { .. }));
    assert_eq!(exec.recorded_calls()[1].name, "image_compose");
}

struct StreamingMockLlm {
    chunks: Vec<String>,
    fail_once_oom: Mutex<Option<LlmError>>,
    seen_opts: Mutex<Vec<(u32, u32, usize)>>,
    unload_calls: AtomicUsize,
}

impl StreamingMockLlm {
    fn new(chunks: Vec<&str>, fail_once_oom: Option<LlmError>) -> Self {
        Self {
            chunks: chunks.into_iter().map(String::from).collect(),
            fail_once_oom: Mutex::new(fail_once_oom),
            seen_opts: Mutex::new(Vec::new()),
            unload_calls: AtomicUsize::new(0),
        }
    }
}

impl LlmBackend for StreamingMockLlm {
    fn chat<'a>(&'a self, _messages: &'a [ChatMessage]) -> BoxFuture<'a, Result<String, LlmError>> {
        Box::pin(async { Ok("unused".into()) })
    }

    fn chat_stream<'a>(
        &'a self,
        messages: &'a [ChatMessage],
        opts: &'a LlmRequestOptions,
        cancel: Option<CancelSignal>,
        mut on_token: TokenCallback<'a>,
    ) -> BoxFuture<'a, Result<String, LlmError>> {
        self.seen_opts.lock().unwrap().push((
            opts.num_ctx.unwrap_or(0),
            opts.num_batch.unwrap_or(0),
            messages.len(),
        ));
        let maybe_err = self.fail_once_oom.lock().unwrap().take();
        let chunks = self.chunks.clone();
        Box::pin(async move {
            if let Some(err) = maybe_err {
                return Err(err);
            }
            let mut full = String::new();
            for ch in chunks {
                if cancel.as_ref().is_some_and(|c| c.is_cancelled()) {
                    return Err(LlmError::Cancelled);
                }
                full.push_str(&ch);
                on_token(&ch);
            }
            Ok(full)
        })
    }

    fn unload_ram<'a>(&'a self) -> BoxFuture<'a, Result<(), LlmError>> {
        self.unload_calls.fetch_add(1, Ordering::SeqCst);
        Box::pin(async { Ok(()) })
    }
}

#[tokio::test]
async fn streaming_emits_tokens_hides_tool_call_xml_and_supports_cancel() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry.clone(), None, false);
    let llm = StreamingMockLlm::new(vec!["Xin ", "chào ", "PinePlay!"], None);
    let exec = MockExecutor::new(|_, _| ToolExecutionResult::ok(json!({})));
    let mut streamed = String::new();
    let outcome = runner
        .run_turn_streaming(&llm, &exec, &[], "hello", Some(CancelSignal::new()), |ev| {
            if let AgentEvent::Token { delta } = ev {
                streamed.push_str(&delta);
            }
        })
        .await
        .unwrap();
    assert_eq!(streamed, "Xin chào PinePlay!");
    assert!(matches!(outcome, AgentOutcome::Completed { .. }));

    // Test cancellation
    let cancel = CancelSignal::new();
    cancel.cancel();
    let llm_c = StreamingMockLlm::new(vec!["never"], None);
    let out_c = runner
        .run_turn_streaming(&llm_c, &exec, &[], "stop me", Some(cancel), |_| {})
        .await
        .unwrap();
    assert!(matches!(out_c, AgentOutcome::Cancelled { .. }));
}

#[tokio::test]
async fn failed_to_allocate_cpu_buffer_retries_with_1536_64_and_2_turns() {
    let err = LlmError::Http {
        status: 500,
        body: "failed to allocate CPU buffer for KV cache".into(),
    };
    assert!(is_vram_oom_error(&err));
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false)
        .with_oom_retry_delay_ms(5)
        .with_oom_retry_window(2)
        .with_request_options(LlmRequestOptions {
            num_ctx: Some(2048),
            num_batch: Some(128),
            keep_alive: Some("90s".into()),
        });
    let llm = StreamingMockLlm::new(vec!["Đã khôi phục"], Some(err));
    let exec = MockExecutor::new(|_, _| ToolExecutionResult::ok(json!({})));
    let mut history = Vec::new();
    for i in 0..8 {
        history.push(ChatMessage::user(format!("m{i}")));
    }
    let out = runner
        .run_turn_streaming(&llm, &exec, &history, "ping", None, |_| {})
        .await
        .unwrap();
    assert!(matches!(out, AgentOutcome::Completed { .. }));
    assert_eq!(llm.unload_calls.load(Ordering::SeqCst), 1);
    let opts = llm.seen_opts.lock().unwrap().clone();
    assert_eq!(opts.len(), 2);
    assert_eq!(opts[0].0, 2048);
    assert_eq!(opts[0].1, 128);
    assert_eq!(opts[1], (1536, 64, 3)); // 1 system + 2 recent turns
}

#[tokio::test]
async fn sculta_floating_shell_exit_0_triggers_self_repair_and_propagates_preview() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "sculta_3d", "arguments": {"action": "eval_export", "script_pipe": "logo = box(2,2,2) | cut(box(1,3,3))", "output_path": "out/logo.glb", "export_format": "glb", "transparent_png": false}}</tool_call>"#,
        r#"<tool_call>{"name": "sculta_3d", "arguments": {"action": "eval_export", "script_pipe": "logo = box(2,2,2) | cut(box(0.5,3,3)) | add(box(2,2,0.3))", "output_path": "out/logo.glb", "export_format": "glb", "transparent_png": false}}</tool_call>"#,
        "Đã nối đế để hết FLOATING_SHELL.",
    ]);
    let exec = MockExecutor::new(|_, idx| {
        if idx == 0 {
            ToolExecutionResult {
                ok: false,
                exit_code: Some(0),
                payload: json!({
                    "structural_error": true,
                    "critique": {"issues": ["lint[WARN|FLOATING_SHELL]: main: 2 disconnected shells"]}
                }),
            }
        } else {
            ToolExecutionResult::ok(json!({
                "output_path": "out/logo.glb",
                "preview_png_path": "out/logo_preview.png"
            }))
        }
    });
    let outcome = runner.run_turn(&llm, &exec, &[], "Dựng logo 3D").await.unwrap();
    match outcome {
        AgentOutcome::Completed { inline_media, executed_tools, .. } => {
            assert_eq!(executed_tools.len(), 2);
            assert_eq!(inline_media.len(), 1);
            assert_eq!(inline_media[0].kind, "glb");
            assert_eq!(inline_media[0].preview_path.as_deref(), Some("out/logo_preview.png"));
        }
        other => panic!("Expected Completed, got {other:?}"),
    }
}
