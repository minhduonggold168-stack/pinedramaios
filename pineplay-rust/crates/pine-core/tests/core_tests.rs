use pine_core::{
    ChatStore, CoreError, InlineMediaItem, PineRuntimePaths, RiskTier, SafetyGuard, SafetyPolicy,
    ToolCall, ToolRegistry, VramGuard,
};
use serde_json::json;

fn sample_valid_calls() -> Vec<ToolCall> {
    vec![
        ToolCall {
            name: "media_search_play".into(),
            arguments: json!({"platform": "github", "query": "rust tauri", "auto_play": true}),
        },
        ToolCall {
            name: "video_analyze".into(),
            arguments: json!({"path": "D:/clips/raw.mp4", "detect_scenes": true, "transcribe": true, "audio_peaks": true}),
        },
        ToolCall {
            name: "timeline_create".into(),
            arguments: json!({"project_name": "Demo", "resolution": "1920x1080", "fps": 30, "aspect_ratio": "16:9"}),
        },
        ToolCall {
            name: "timeline_add_clip".into(),
            arguments: json!({"track": "video", "source": "D:/clips/raw.mp4", "in_sec": 0.0, "out_sec": 5.5, "at_sec": 0.0}),
        },
        ToolCall {
            name: "timeline_apply_effect".into(),
            arguments: json!({"clip_id": "clip_1", "effect": "zoom_keyframe", "params": {"from": 1.0, "to": 1.15}}),
        },
        ToolCall {
            name: "timeline_add_captions".into(),
            arguments: json!({"style": "capcut_bold", "srt_path": "D:/clips/sub.srt", "highlight_keywords": true}),
        },
        ToolCall {
            name: "timeline_mix_audio".into(),
            arguments: json!({
                "bgm_path": "D:/audio/bgm.mp3",
                "ducking_db": -12.0,
                "target_lufs": -14.0,
                "sfx_events": [{"at_sec": 1.5, "sfx_name": "whoosh", "gain_db": -3.0}]
            }),
        },
        ToolCall {
            name: "timeline_render".into(),
            arguments: json!({"output_path": "D:/out/final.mp4", "preset": "master_nvenc_1080p"}),
        },
        ToolCall {
            name: "motion_graphics_render".into(),
            arguments: json!({
                "template": "tiktok_captions",
                "aspect_ratio": "9:16",
                "duration_sec": 12.0,
                "fps": 30,
                "params": {"title": "Xin chào"},
                "output_path": "D:/out/motion.mp4"
            }),
        },
        ToolCall {
            name: "image_compose".into(),
            arguments: json!({
                "canvas_size": "1280x720",
                "layers": [{"type": "solid", "color": "#111827"}],
                "output_path": "D:/out/thumb.png"
            }),
        },
        ToolCall {
            name: "sculta_3d".into(),
            arguments: json!({
                "action": "eval_export",
                "script_pipe": "flange = box(4, 2, 0.4) | mat(\"brushed_steel\")",
                "output_path": "D:/out/flange.glb",
                "export_format": "glb",
                "transparent_png": false
            }),
        },
        ToolCall {
            name: "craft_mcp_control".into(),
            arguments: json!({"app": "photocraft", "mcp_method": "canvas.add_layer", "args": {"name": "Layer 1"}}),
        },
        ToolCall {
            name: "workspace_code".into(),
            arguments: json!({"action": "read", "path": "pineplay-rust/Cargo.toml", "content": ""}),
        },
        ToolCall {
            name: "cloud_advisor".into(),
            arguments: json!({"task": "edit_critique", "prompt": "Check framing", "attachments": []}),
        },
        ToolCall {
            name: "prompt_to_video".into(),
            arguments: json!({
                "mode": "prompt",
                "prompt": "5 mẹo dựng video nhanh",
                "voice": "vi-VN-HoaiMyNeural",
                "aspect_ratio": "9:16",
                "output_path": "D:/out/ai_video.mp4",
                "preset": "proxy_preview"
            }),
        },
        ToolCall {
            name: "windows_mcp_action".into(),
            arguments: json!({"tool_name": "Snapshot", "args": {"use_vision": false}}),
        },
        ToolCall {
            name: "web_agent_mcp".into(),
            arguments: json!({"action": "fetch_markdown", "url": "https://github.com", "args": {}, "engine": "auto"}),
        },
    ]
}

#[test]
fn registry_loads_and_validates_all_17_tools_and_6_webapps() {
    let registry = ToolRegistry::load_embedded().expect("embedded schema must load");
    assert_eq!(registry.len(), 17);
    assert!(ToolRegistry::default_system_prompt().contains("PinePlay v1.0.1"));

    for platform in ["youtube", "tiktok", "facebook", "messenger", "discord", "github"] {
        let call = ToolCall {
            name: "media_search_play".into(),
            arguments: json!({"platform": platform, "query": "test", "auto_play": true}),
        };
        registry
            .validate_call(&call)
            .unwrap_or_else(|e| panic!("platform `{platform}` must validate: {e}"));
    }

    let calls = sample_valid_calls();
    assert_eq!(calls.len(), 17);
    for call in calls {
        registry
            .validate_call(&call)
            .unwrap_or_else(|e| panic!("Expected `{}` to validate: {e}", call.name));
    }
}

#[test]
fn registry_rejects_unknown_tool_and_invalid_params() {
    let registry = ToolRegistry::load_embedded().unwrap();

    let unknown = ToolCall {
        name: "blender_render_scene".into(),
        arguments: json!({}),
    };
    assert!(matches!(
        registry.validate_call(&unknown),
        Err(CoreError::UnknownTool(_))
    ));

    let extra_field = ToolCall {
        name: "media_search_play".into(),
        arguments: json!({"platform": "youtube", "query": "test", "auto_play": true, "extra": 1}),
    };
    assert!(matches!(
        registry.validate_call(&extra_field),
        Err(CoreError::ValidationFailed { .. })
    ));
}

#[test]
fn safety_tiers_windows_mcp_lock_and_prompt_to_video_rules() {
    let registry = ToolRegistry::load_embedded().unwrap();
    let guard = SafetyGuard::new();

    // VRAM release true for video_analyze, timeline_render, prompt_to_video; false for sculta_3d, windows_mcp_action, web_agent_mcp
    assert!(VramGuard::should_release(registry.get("video_analyze").unwrap()));
    assert!(VramGuard::should_release(registry.get("timeline_render").unwrap()));
    assert!(VramGuard::should_release(registry.get("prompt_to_video").unwrap()));
    assert!(!VramGuard::should_release(registry.get("sculta_3d").unwrap()));
    assert!(!VramGuard::should_release(registry.get("windows_mcp_action").unwrap()));
    assert!(!VramGuard::should_release(registry.get("web_agent_mcp").unwrap()));

    // windows_mcp_action Shell/Registry locked Red by default, Yellow when explicitly unlocked
    for locked_tool in ["PowerShell", "Shell", "CMD", "RegistryTool"] {
        let call = ToolCall {
            name: "windows_mcp_action".into(),
            arguments: json!({"tool_name": locked_tool, "args": {"command": "dir"}}),
        };
        let def = registry.validate_call(&call).unwrap();
        let locked_decision = guard.evaluate_with_policy(&call, def, &SafetyPolicy { allow_windows_shell_registry: false });
        assert_eq!(locked_decision.tier, RiskTier::Red, "{locked_tool} must be Red by default");
        assert!(locked_decision.blocked);

        let unlocked_decision = guard.evaluate_with_policy(&call, def, &SafetyPolicy { allow_windows_shell_registry: true });
        assert_eq!(unlocked_decision.tier, RiskTier::Yellow, "{locked_tool} must require Yellow confirm when unlocked");
        assert!(unlocked_decision.requires_confirm);
    }

    // Non-shell Windows-MCP tool is Green
    let snap = ToolCall {
        name: "windows_mcp_action".into(),
        arguments: json!({"tool_name": "Snapshot", "args": {}}),
    };
    assert_eq!(guard.evaluate(&snap, registry.validate_call(&snap).unwrap()).tier, RiskTier::Green);

    // prompt_to_video: proxy_preview is Green, master_nvenc_1080p is Yellow
    let p2v_proxy = ToolCall {
        name: "prompt_to_video".into(),
        arguments: json!({
            "mode": "prompt", "prompt": "demo", "voice": "vi-VN-HoaiMyNeural",
            "aspect_ratio": "9:16", "output_path": "out/p.mp4", "preset": "proxy_preview"
        }),
    };
    assert_eq!(guard.evaluate(&p2v_proxy, registry.validate_call(&p2v_proxy).unwrap()).tier, RiskTier::Green);

    let p2v_master = ToolCall {
        name: "prompt_to_video".into(),
        arguments: json!({
            "mode": "prompt", "prompt": "demo", "voice": "vi-VN-HoaiMyNeural",
            "aspect_ratio": "9:16", "output_path": "out/m.mp4", "preset": "master_nvenc_1080p"
        }),
    };
    assert_eq!(guard.evaluate(&p2v_master, registry.validate_call(&p2v_master).unwrap()).tier, RiskTier::Yellow);

    // Protected branches and system dirs still Red
    let bad = ToolCall {
        name: "workspace_code".into(),
        arguments: json!({"action": "read", "path": "C:\\Windows\\System32\\cmd.exe", "content": ""}),
    };
    assert_eq!(guard.evaluate(&bad, registry.validate_call(&bad).unwrap()).tier, RiskTier::Red);
}

#[test]
fn runtime_paths_resolve_localappdata_bin_first() {
    let dir = std::env::temp_dir().join(format!("pine_paths_test_{}", uuid::Uuid::new_v4().simple()));
    let paths = PineRuntimePaths::with_root(&dir);
    paths.ensure_dirs().unwrap();
    let fake_sculta = paths.bin_dir.join("sculta.exe");
    std::fs::write(&fake_sculta, b"fake").unwrap();

    let resolved = paths.resolve_sidecar("sculta.exe").expect("must resolve sidecar");
    assert_eq!(resolved, fake_sculta);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn sqlite_chat_store_supports_multi_session_pin_search_and_sliding_window() {
    let store = ChatStore::open_in_memory().unwrap();
    let s1 = store.create_session("Dự án TikTok").unwrap();
    let s2 = store.create_session("Kịch bản YouTube").unwrap();
    store.rename_session(&s1.id, "TikTok Review 2026").unwrap();
    store.set_pinned(&s2.id, true).unwrap();
    store.set_status(&s1.id, "pending_confirm").unwrap();

    let pinned_first = store.list_sessions(None).unwrap();
    assert_eq!(pinned_first.len(), 2);
    assert_eq!(pinned_first[0].id, s2.id);
    assert!(pinned_first[0].pinned);

    let filtered = store.list_sessions(Some("tiktok")).unwrap();
    assert_eq!(filtered.len(), 1);
    assert_eq!(filtered[0].title, "TikTok Review 2026");
    assert_eq!(filtered[0].status, "pending_confirm");

    for i in 0..12 {
        store
            .append_message(
                &s1.id,
                if i % 2 == 0 { "user" } else { "assistant" },
                &format!("msg {i}"),
                &[],
                &[InlineMediaItem {
                    kind: "video".into(),
                    path: "out/a.mp4".into(),
                    label: "a.mp4".into(),
                    tool_name: "prompt_to_video".into(),
                    preview_path: None,
                }],
            )
            .unwrap();
    }
    assert_eq!(store.list_messages(&s1.id).unwrap().len(), 12);
    let window = store.recent_llm_messages(&s1.id, 8).unwrap();
    assert_eq!(window.len(), 8);
    assert_eq!(window[0].1, "msg 4");
    assert_eq!(window[7].1, "msg 11");

    store.delete_session(&s2.id).unwrap();
    assert_eq!(store.list_sessions(None).unwrap().len(), 1);
}

#[test]
fn resource_governor_budget_rules_and_win32_structs() {
    use pine_core::{
        evaluate_ollama_budget, read_system_memory_snapshot, MemorySnapshot, OllamaBudgetDecision,
        ProcessJobGuard, ResourceProfile,
    };

    #[cfg(windows)]
    {
        let (mem_sz, proc_sz) = pine_core::resource::win32_struct_sizes();
        let job_sz = pine_core::job::extended_limit_info_size();
        assert_eq!(mem_sz, 64, "MEMORYSTATUSEX size must be 64 bytes on Windows");
        assert_eq!(proc_sz, 568, "PROCESSENTRY32W size must be 568 bytes on x64 Windows");
        assert_eq!(job_sz, 144, "JOBOBJECT_EXTENDED_LIMIT_INFORMATION must be 144 bytes on x64");
        let job = ProcessJobGuard::new_scoped().expect("Windows Job Object must initialize");
        assert!(job.is_valid());
    }

    let os_mem = read_system_memory_snapshot();
    assert!(os_mem.total_phys_mb > 0, "GlobalMemoryStatusEx must return total RAM > 0");
    assert!(os_mem.total_pagefile_mb > 0, "GlobalMemoryStatusEx must return commit limit > 0");

    // 1. Plenty of commit (>= 5120 MB) -> Eco base num_ctx=2048, num_batch=128
    let ok_mem = MemorySnapshot {
        avail_phys_mb: 6000,
        total_phys_mb: 16384,
        avail_pagefile_mb: 6400,
        total_pagefile_mb: 24576,
        memory_load_pct: 60,
        external_ffmpeg_active: false,
        external_ffmpeg_count: 0,
    };
    match evaluate_ollama_budget(&ok_mem, ResourceProfile::Eco, false) {
        OllamaBudgetDecision::Allowed { num_ctx, num_batch, needs_pre_evict, ram_saver_badge, .. } => {
            assert_eq!(num_ctx, 2048);
            assert_eq!(num_batch, 128);
            assert!(!needs_pre_evict);
            assert!(ram_saver_badge.is_none());
        }
        other => panic!("Expected Allowed, got {other:?}"),
    }

    // 2. Low commit (2200..5120 MB) -> downshift to num_ctx=1536, num_batch=64, window=4
    let low_mem = MemorySnapshot {
        avail_pagefile_mb: 3200,
        ..ok_mem.clone()
    };
    match evaluate_ollama_budget(&low_mem, ResourceProfile::Eco, false) {
        OllamaBudgetDecision::Allowed { num_ctx, num_batch, sliding_window_turns, ram_saver_badge, .. } => {
            assert_eq!(num_ctx, 1536);
            assert_eq!(num_batch, 64);
            assert_eq!(sliding_window_turns, 4);
            assert!(ram_saver_badge.unwrap().contains("tiết kiệm RAM"));
        }
        other => panic!("Expected Allowed RAM saver, got {other:?}"),
    }

    // 3. Very low commit (< 2200 MB) -> first triggers pre-evict, then blocks if < 1800 MB
    let crit_mem = MemorySnapshot {
        avail_pagefile_mb: 1500,
        avail_phys_mb: 900,
        ..ok_mem
    };
    match evaluate_ollama_budget(&crit_mem, ResourceProfile::Eco, false) {
        OllamaBudgetDecision::Allowed { needs_pre_evict, .. } => assert!(needs_pre_evict),
        other => panic!("Expected pre-evict Allowed, got {other:?}"),
    }
    match evaluate_ollama_budget(&crit_mem, ResourceProfile::Eco, true) {
        OllamaBudgetDecision::BlockedLowCommit { avail_pagefile_mb, message, .. } => {
            assert_eq!(avail_pagefile_mb, 1500);
            assert!(message.contains("1500 MB"));
            assert!(message.contains("Dọn RAM & Ngủ WebView"));
        }
        other => panic!("Expected BlockedLowCommit, got {other:?}"),
    }
}

#[tokio::test]
async fn resource_governor_writes_atomic_status_json() {
    let tmp = tempfile::tempdir().unwrap();
    let paths = PineRuntimePaths::with_root(tmp.path());
    paths.ensure_dirs().unwrap();
    let gov = pine_core::ResourceGovernor::new(paths.clone(), pine_core::ResourceProfile::Eco, false);
    let snap = gov.refresh_from_os(Some(false), Some(0), Some(false), None, None).await;
    assert_eq!(snap.max_hot_webviews, 1);

    let status_file = paths.resource_status_path();
    assert!(status_file.exists(), "resource_status.json must be written atomically");
    let raw = std::fs::read_to_string(&status_file).unwrap();
    let parsed: serde_json::Value = serde_json::from_str(&raw).unwrap();
    assert_eq!(parsed["profile"], "eco");
    assert_eq!(parsed["max_hot_webviews"], 1);
    assert!(!status_file.with_extension("json.tmp").exists());
}
