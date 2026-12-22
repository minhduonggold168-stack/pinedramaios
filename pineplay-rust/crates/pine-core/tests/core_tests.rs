use pine_core::{CoreError, RiskTier, SafetyGuard, ToolCall, ToolRegistry, VramGuard};
use serde_json::json;

fn sample_valid_calls() -> Vec<ToolCall> {
    vec![
        ToolCall {
            name: "media_search_play".into(),
            arguments: json!({"platform": "youtube", "query": "lofi chill", "auto_play": true}),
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
    ]
}

#[test]
fn registry_loads_and_validates_all_14_tools() {
    let registry = ToolRegistry::load_embedded().expect("embedded schema must load");
    assert_eq!(registry.len(), 14);
    assert!(ToolRegistry::default_system_prompt().contains("PineCore-9B"));

    let calls = sample_valid_calls();
    assert_eq!(calls.len(), 14);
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

    let bad_enum = ToolCall {
        name: "media_search_play".into(),
        arguments: json!({"platform": "vimeo", "query": "test", "auto_play": false}),
    };
    assert!(matches!(
        registry.validate_call(&bad_enum),
        Err(CoreError::ValidationFailed { .. })
    ));

    let missing_required = ToolCall {
        name: "timeline_render".into(),
        arguments: json!({"preset": "proxy_preview"}),
    };
    assert!(matches!(
        registry.validate_call(&missing_required),
        Err(CoreError::ValidationFailed { .. })
    ));
}

#[test]
fn safety_tiers_and_vram_guard_rules() {
    let registry = ToolRegistry::load_embedded().unwrap();
    let guard = SafetyGuard::new();

    // Green & no VRAM release
    for tool_name in ["sculta_3d", "motion_graphics_render", "image_compose", "media_search_play"] {
        let call = sample_valid_calls()
            .into_iter()
            .find(|c| c.name == tool_name)
            .unwrap();
        let def = registry.validate_call(&call).unwrap();
        let decision = guard.evaluate(&call, def);
        assert_eq!(decision.tier, RiskTier::Green, "{tool_name} must be Green");
        assert!(!decision.requires_confirm);
        assert!(!decision.blocked);
        assert!(!VramGuard::should_release(def), "{tool_name} must NOT release VRAM");
    }

    // VRAM release strictly true only for video_analyze and timeline_render
    let analyze_def = registry.get("video_analyze").unwrap();
    let render_def = registry.get("timeline_render").unwrap();
    assert!(VramGuard::should_release(analyze_def));
    assert!(VramGuard::should_release(render_def));
    let vram = VramGuard::default();
    assert_eq!(
        vram.build_release_payload(),
        json!({"model": "pinecore-9b-v2", "keep_alive": 0})
    );

    // craft_mcp_control dynamic tier
    let craft_edit = ToolCall {
        name: "craft_mcp_control".into(),
        arguments: json!({"app": "photocraft", "mcp_method": "canvas.add_layer", "args": {}}),
    };
    let craft_def = registry.validate_call(&craft_edit).unwrap();
    assert_eq!(guard.evaluate(&craft_edit, craft_def).tier, RiskTier::Green);
    assert!(!VramGuard::should_release(craft_def));

    for dangerous_method in ["project.export_png", "file.overwrite", "layer.delete"] {
        let call = ToolCall {
            name: "craft_mcp_control".into(),
            arguments: json!({"app": "filmcraft", "mcp_method": dangerous_method, "args": {}}),
        };
        let def = registry.validate_call(&call).unwrap();
        let decision = guard.evaluate(&call, def);
        assert_eq!(decision.tier, RiskTier::Yellow, "{dangerous_method} must be Yellow");
        assert!(decision.requires_confirm);
    }

    // Yellow tier: timeline_render and workspace_code(patch)
    let render_call = ToolCall {
        name: "timeline_render".into(),
        arguments: json!({"output_path": "D:/out/video.mp4", "preset": "proxy_preview"}),
    };
    let render_decision = guard.evaluate(&render_call, registry.validate_call(&render_call).unwrap());
    assert_eq!(render_decision.tier, RiskTier::Yellow);
    assert!(render_decision.requires_confirm);
    assert!(render_decision.requires_vram_release);

    let patch_call = ToolCall {
        name: "workspace_code".into(),
        arguments: json!({"action": "patch", "path": "crates/pine-core/src/lib.rs", "content": "// ok"}),
    };
    assert_eq!(
        guard
            .evaluate(&patch_call, registry.validate_call(&patch_call).unwrap())
            .tier,
        RiskTier::Yellow
    );

    // Reading src/main.rs must NOT false-positive on protected branch "main"
    let read_main_rs = ToolCall {
        name: "workspace_code".into(),
        arguments: json!({"action": "read", "path": "apps/pineplay-tauri/src-tauri/src/main.rs", "content": ""}),
    };
    assert_eq!(
        guard
            .evaluate(&read_main_rs, registry.validate_call(&read_main_rs).unwrap())
            .tier,
        RiskTier::Green
    );

    // Red tier hard blocks
    let red_cases = vec![
        ("System32", "C:\\Windows\\System32\\cmd.exe", ""),
        ("C:\\Windows", "C:\\Windows\\notepad.exe", ""),
        (".env", "D:/app/.env", ""),
        ("id_rsa", "/home/user/.ssh/id_rsa", ""),
        ("credentials", "D:/cfg/credentials.json", ""),
        ("force push", "repo", "git push --force origin feat/v08-rust-core"),
        ("protected brother branch", "repo", "git checkout gift/ios27-brother-icon"),
        ("protected main branch", "repo", "git push origin main"),
    ];
    for (label, path, content) in red_cases {
        let call = ToolCall {
            name: "workspace_code".into(),
            arguments: json!({"action": "read", "path": path, "content": content}),
        };
        let def = registry.validate_call(&call).unwrap();
        let decision = guard.evaluate(&call, def);
        assert_eq!(decision.tier, RiskTier::Red, "Expected Red for {label}");
        assert!(decision.blocked, "Expected blocked for {label}");
    }
}
