use image::{Rgba, RgbaImage};
use pine_creative::{
    compose_image, parse_sculta_output, run_sculta, CraftApp, CraftMcpClient, CraftMcpConfig,
    CraftMcpRequest, ImageComposeRequest, ScultaAction, ScultaRequest,
};
use serde_json::json;

#[test]
fn parses_sculta_exit_code_3_critique_json() {
    let stdout = r#"{"status":"rollback","issues":[{"code":"NON_MANIFOLD","message":"hole too close to rim"}]}"#;
    let resp = parse_sculta_output(3, stdout, "assert failed", "out/flange.glb");
    assert!(!resp.ok);
    assert_eq!(resp.exit_code, Some(3));
    assert!(!resp.binary_missing);
    let critique = resp.critique.expect("critique JSON must be present");
    assert_eq!(critique["issues"][0]["code"], "NON_MANIFOLD");
    assert!(resp.hint.as_deref().unwrap_or("").contains("exit code 3"));
}

#[tokio::test]
async fn sculta_missing_binary_returns_setup_hint_without_panic() {
    // Force an invalid custom path so the test is deterministic even after setup-tools.ps1 downloads sculta.exe
    std::env::set_var("PINEPLAY_SCULTA_BIN", "Z:/does_not_exist/sculta.exe");
    let req = ScultaRequest {
        action: ScultaAction::Spec,
        script_pipe: String::new(),
        output_path: "out/test.glb".into(),
        export_format: "glb".into(),
        transparent_png: false,
    };
    let resp = run_sculta(&req).await;
    std::env::remove_var("PINEPLAY_SCULTA_BIN");
    // Depending on whether workspace bin/sculta.exe exists locally, either missing hint or valid execution is fine
    if resp.binary_missing {
        assert!(resp.hint.unwrap_or_default().contains("setup-v1-all.ps1"));
    } else {
        assert!(resp.exit_code.is_some());
    }
}

#[tokio::test]
async fn craft_mcp_returns_not_installed_and_fallback_hint_by_default() {
    let client = CraftMcpClient::new(CraftMcpConfig::default());
    let req = CraftMcpRequest {
        app: CraftApp::Photocraft,
        mcp_method: "canvas.add_layer".into(),
        args: json!({"name": "Hero"}),
    };
    let resp = client.call(&req).await;
    assert_eq!(resp["ok"], false);
    assert_eq!(resp["error"], "craft_mcp_not_installed");
    assert_eq!(resp["fallback_hint"], "image_compose | pine-nle");
}

#[test]
fn image_compose_writes_valid_png_with_overlay_vignette_and_vietnamese_text() {
    let tmp = tempfile::tempdir().unwrap();
    let overlay_path = tmp.path().join("sculta_overlay.png");
    let out_png = tmp.path().join("thumbnail.png");

    // Create a small transparent RGBA overlay PNG to simulate Sculta output
    let mut ov = RgbaImage::from_pixel(160, 160, Rgba([0, 0, 0, 0]));
    for y in 20..140 {
        for x in 20..140 {
            ov.put_pixel(x, y, Rgba([56, 189, 248, 220]));
        }
    }
    ov.save(&overlay_path).unwrap();

    let req = ImageComposeRequest {
        canvas_size: "1280x720".into(),
        layers: vec![
            json!({"type": "gradient", "from": "#0b1120", "to": "#1e3a8a"}),
            json!({"type": "sculta_png", "path": overlay_path.to_string_lossy(), "x": 1000, "y": 240}),
            json!({"type": "badge", "x": 64, "y": 80, "width": 260, "height": 54, "color": "#f59e0b"}),
            json!({"type": "vignette", "strength": 0.35}),
            json!({"type": "text", "text": "PinePlay v0.8.2 — Thuần Rust", "x": 64, "y": 220, "font_size": 52, "color": "#f8fafc"}),
        ],
        output_path: out_png.to_string_lossy().into_owned(),
    };

    let res = compose_image(&req).expect("compose_image must succeed");
    assert!(res.ok);
    assert_eq!((res.width, res.height), (1280, 720));
    assert!(out_png.exists());

    let loaded = image::open(&out_png).expect("generated PNG must decode cleanly");
    assert_eq!(loaded.width(), 1280);
    assert_eq!(loaded.height(), 720);
}

#[test]
fn parses_floating_shell_warning_even_when_exit_code_is_zero() {
    let stdout = "OK [0.40ms] parts=1\nlint[WARN|FLOATING_SHELL]: main: 2 disconnected shells in one part";
    let resp = pine_creative::parse_sculta_output_with_preview(
        0,
        stdout,
        "",
        "out/logo.glb",
        Some("out/logo_preview.png".into()),
    );
    assert!(!resp.ok, "FLOATING_SHELL must fail strict structural gate even with exit_code=0");
    assert!(resp.structural_error);
    assert_eq!(resp.exit_code, Some(0));
    assert!(resp.preview_png_path.is_none());
    assert!(resp.critique.unwrap()["suggestion"]
        .as_str()
        .unwrap()
        .contains("FLOATING_SHELL"));
}

#[tokio::test]
async fn real_sculta_generates_preview_png_when_installed() {
    if pine_creative::find_sculta_binary().is_none() {
        return;
    }
    let tmp = tempfile::tempdir().unwrap();
    let glb = tmp.path().join("cube_ok.glb");
    let req = ScultaRequest {
        action: ScultaAction::EvalExport,
        script_pipe: "main = box(2,2,2)".into(),
        output_path: glb.to_string_lossy().into_owned(),
        export_format: "glb".into(),
        transparent_png: false,
    };
    let resp = run_sculta(&req).await;
    assert!(resp.ok, "sculta failed: {} {}", resp.stdout, resp.stderr);
    assert!(!resp.structural_error);
    let preview = resp.preview_png_path.expect("preview_png_path must be returned for glb");
    assert!(std::path::Path::new(&preview).is_file());
}
