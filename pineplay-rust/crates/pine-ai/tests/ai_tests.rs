use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

use pine_ai::agent::{AgentOutcome, AgentRunner, ExecFuture, ToolExecutionResult, ToolExecutor};
use pine_ai::ollama::{BoxFuture, ChatMessage, LlmBackend, LlmError, OllamaConfig};
use pine_ai::parser::{extract_media_search_call, parse_tool_calls};
use pine_core::{ToolCall, ToolRegistry};
use serde_json::{json, Value};

struct MockLlm {
    replies: Mutex<VecDeque<String>>,
    seen_messages: Mutex<Vec<Vec<ChatMessage>>>,
}

impl MockLlm {
    fn new(replies: Vec<&str>) -> Self {
        Self {
            replies: Mutex::new(replies.into_iter().map(String::from).collect()),
            seen_messages: Mutex::new(Vec::new()),
        }
    }

    fn captured_turns(&self) -> Vec<Vec<ChatMessage>> {
        self.seen_messages.lock().unwrap().clone()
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
            .unwrap_or_else(|| "Xong.".to_string());
        Box::pin(async move { Ok(reply) })
    }

    fn unload_ram<'a>(&'a self) -> BoxFuture<'a, Result<(), LlmError>> {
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
    assert_eq!(parsed.visible_text, "Đang dựng khối mặt bích thép xước...");
    let pipe = parsed.tool_calls[0].arguments["script_pipe"]
        .as_str()
        .unwrap();
    assert!(pipe.contains(r#"mat("brushed_steel""#));
    assert!(extract_media_search_call(&parsed).is_none());
}

#[test]
fn ollama_default_config_enforces_local_pinecore_9b_and_cold_timeout() {
    let cfg = OllamaConfig::default();
    assert_eq!(cfg.base_url, "http://127.0.0.1:11434");
    assert_eq!(cfg.model, "pinecore-9b-v2");
    assert!(!cfg.cloud_advisor_enabled);
    assert!(cfg.effective_timeout().as_secs() >= 60);

    let short = OllamaConfig {
        timeout_secs: 5,
        ..Default::default()
    };
    assert_eq!(short.effective_timeout().as_secs(), 60);
}

#[tokio::test]
async fn plain_hello_chat_never_triggers_media_search() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let llm = MockLlm::new(vec!["Xin chào! Tôi là PineCore-9B v2, sẵn sàng hỗ trợ bạn."]);
    let exec = MockExecutor::new(|_, _| ToolExecutionResult::ok(json!({})));

    let outcome = runner.run_turn(&llm, &exec, &[], "hello").await.unwrap();
    match outcome {
        AgentOutcome::Completed {
            reply,
            media_search,
            executed_tools,
            steps_used,
        } => {
            assert!(reply.contains("PineCore-9B"));
            assert!(media_search.is_none());
            assert!(executed_tools.is_empty());
            assert_eq!(steps_used, 1);
        }
        other => panic!("Expected Completed, got {other:?}"),
    }
    assert!(exec.recorded_calls().is_empty());
}

#[tokio::test]
async fn sculta_exit_code_3_triggers_critique_self_repair_loop() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "sculta_3d", "arguments": {"action": "eval_export", "script_pipe": "flange = box(4,2,0.4) | cut(cyl(1.5,1))", "output_path": "out/flange.glb", "export_format": "glb", "transparent_png": false}}</tool_call>"#,
        r#"<tool_call>{"name": "sculta_3d", "arguments": {"action": "eval_export", "script_pipe": "flange = box(4,2,0.4) | cut(cyl(0.5,1))", "output_path": "out/flange.glb", "export_format": "glb", "transparent_png": false}}</tool_call>"#,
        "Đã tự sửa bán kính lỗ từ 1.5 xuống 0.5 và xuất flange.glb đạt chuẩn watertight.",
    ]);

    let exec = MockExecutor::new(|_call, idx| {
        if idx == 0 {
            ToolExecutionResult::err(
                Some(3),
                json!({"status": "assert_failed", "issues": [{"code": "THIN_WALL", "min_thickness": 0.0}]}),
            )
        } else {
            ToolExecutionResult::ok(json!({"status": "ok", "watertight": true, "output_path": "out/flange.glb"}))
        }
    });

    let outcome = runner
        .run_turn(&llm, &exec, &[], "Tạo mặt bích có lỗ giữa")
        .await
        .unwrap();

    match outcome {
        AgentOutcome::Completed {
            executed_tools,
            steps_used,
            ..
        } => {
            assert_eq!(steps_used, 3);
            assert_eq!(executed_tools.len(), 2);
            assert_eq!(executed_tools[0].result.exit_code, Some(3));
            assert!(executed_tools[1].result.ok);
        }
        other => panic!("Expected Completed, got {other:?}"),
    }

    // Verify critique JSON was injected into the tool response message on turn 2
    let turns = llm.captured_turns();
    assert_eq!(turns.len(), 3);
    let tool_msg = turns[1].iter().find(|m| m.role == "tool").unwrap();
    let parsed: Value = serde_json::from_str(&tool_msg.content).unwrap();
    assert_eq!(parsed["exit_code"], 3);
    assert_eq!(parsed["self_repair_required"], true);
    assert_eq!(parsed["critique"]["issues"][0]["code"], "THIN_WALL");
}

#[tokio::test]
async fn craft_mcp_not_installed_redirects_to_image_compose() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "craft_mcp_control", "arguments": {"app": "photocraft", "mcp_method": "canvas.add_layer", "args": {"name": "Title"}}}</tool_call>"#,
        r##"<tool_call>{"name": "image_compose", "arguments": {"canvas_size": "1280x720", "layers": [{"type": "solid", "color": "#0f172a"}], "output_path": "out/thumb.png"}}</tool_call>"##,
        "Chưa cài PhotoCraft nên đã tự chuyển sang image_compose và tạo xong out/thumb.png.",
    ]);

    let exec = MockExecutor::new(|call, _| {
        if call.name == "craft_mcp_control" {
            ToolExecutionResult::err(
                None,
                json!({"ok": false, "error": "craft_mcp_not_installed", "fallback_hint": "image_compose | pine-nle"}),
            )
        } else {
            ToolExecutionResult::ok(json!({"ok": true, "output_path": "out/thumb.png"}))
        }
    });

    let outcome = runner
        .run_turn(&llm, &exec, &[], "Thiết kế thumbnail")
        .await
        .unwrap();

    match outcome {
        AgentOutcome::Completed { executed_tools, .. } => {
            assert_eq!(executed_tools.len(), 2);
            assert_eq!(executed_tools[0].tool_name, "craft_mcp_control");
            assert_eq!(executed_tools[1].tool_name, "image_compose");
        }
        other => panic!("Expected Completed, got {other:?}"),
    }

    let turns = llm.captured_turns();
    let tool_msg = turns[1].iter().find(|m| m.role == "tool").unwrap();
    assert!(tool_msg.content.contains("craft_mcp_not_installed"));
    assert!(tool_msg.content.contains("fallback_hint"));
}

#[tokio::test]
async fn yellow_tier_pauses_and_red_tier_blocks_and_cloud_advisor_is_off() {
    let registry = Arc::new(ToolRegistry::load_embedded().unwrap());
    let runner = AgentRunner::new(registry, None, false);
    let exec = MockExecutor::new(|_, _| ToolExecutionResult::ok(json!({"rendered": true})));

    // Yellow pause
    let yellow_llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "timeline_render", "arguments": {"output_path": "out/final.mp4", "preset": "master_nvenc_1080p"}}</tool_call>"#,
    ]);
    let outcome = runner
        .run_turn(&yellow_llm, &exec, &[], "Xuất video")
        .await
        .unwrap();
    match outcome {
        AgentOutcome::PendingConfirm { pending, .. } => {
            assert_eq!(pending.tool_name, "timeline_render");
            assert!(exec.recorded_calls().is_empty());
            let approved = runner.execute_approved(&pending, &exec).await.unwrap();
            assert!(approved.ok);
            assert_eq!(exec.recorded_calls().len(), 1);
        }
        other => panic!("Expected PendingConfirm, got {other:?}"),
    }

    // Red block
    let red_llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "workspace_code", "arguments": {"action": "read", "path": "C:\\Windows\\System32\\config", "content": ""}}</tool_call>"#,
    ]);
    let red_outcome = runner
        .run_turn(&red_llm, &exec, &[], "Đọc System32")
        .await
        .unwrap();
    assert!(matches!(red_outcome, AgentOutcome::Blocked { .. }));

    // cloud_advisor off by default
    let cloud_llm = MockLlm::new(vec![
        r#"<tool_call>{"name": "cloud_advisor", "arguments": {"task": "deep_research", "prompt": "test", "attachments": []}}</tool_call>"#,
        "Chế độ 100% local đang tắt cloud_advisor.",
    ]);
    let cloud_outcome = runner
        .run_turn(&cloud_llm, &exec, &[], "Hỏi cloud")
        .await
        .unwrap();
    assert!(matches!(cloud_outcome, AgentOutcome::Completed { .. }));
    let turns = cloud_llm.captured_turns();
    let tool_msg = turns[1].iter().find(|m| m.role == "tool").unwrap();
    assert!(tool_msg.content.contains("cloud_advisor_disabled"));
}
