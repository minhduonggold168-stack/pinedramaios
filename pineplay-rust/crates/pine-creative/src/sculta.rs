use std::path::{Path, PathBuf};
use std::process::Stdio;

use pine_core::{assign_tokio_child_to_global_job, configure_background_tokio_command};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::io::AsyncWriteExt;
use tokio::process::Command;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScultaAction {
    EvalExport,
    Lint,
    Inspect,
    Spec,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScultaRequest {
    pub action: ScultaAction,
    pub script_pipe: String,
    pub output_path: String,
    pub export_format: String,
    pub transparent_png: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScultaResponse {
    pub ok: bool,
    pub exit_code: Option<i32>,
    pub binary_missing: bool,
    pub output_path: String,
    #[serde(default)]
    pub preview_png_path: Option<String>,
    #[serde(default)]
    pub structural_error: bool,
    #[serde(default)]
    pub structural_issues: Vec<String>,
    pub stdout: String,
    pub stderr: String,
    pub critique: Option<Value>,
    pub hint: Option<String>,
}

pub fn derive_preview_png_path(output_path: &str) -> String {
    let p = Path::new(output_path);
    let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("model");
    let parent = p.parent().unwrap_or_else(|| Path::new(""));
    parent
        .join(format!("{stem}_preview.png"))
        .to_string_lossy()
        .into_owned()
}

pub fn detect_structural_issues(stdout: &str, stderr: &str) -> Vec<String> {
    const TOKENS: &[&str] = &[
        "FLOATING_SHELL",
        "NON_MANIFOLD",
        "DISCONNECTED",
        "EMPTY_MESH",
    ];
    let mut issues = Vec::new();
    for line in stdout.lines().chain(stderr.lines()) {
        let upper = line.to_ascii_uppercase();
        if TOKENS.iter().any(|tok| upper.contains(tok)) {
            let trimmed = line.trim();
            if !trimmed.is_empty() && !issues.iter().any(|x| x == trimmed) {
                issues.push(trimmed.to_string());
            }
        }
    }
    issues
}

pub fn find_sculta_binary() -> Option<PathBuf> {
    if let Ok(custom) = std::env::var("PINEPLAY_SCULTA_BIN") {
        let p = PathBuf::from(custom);
        if p.exists() {
            return Some(p);
        }
    }

    pine_core::PineRuntimePaths::from_env().resolve_sidecar("sculta.exe")
}

pub fn parse_sculta_output(
    exit_code: i32,
    stdout: &str,
    stderr: &str,
    output_path: &str,
) -> ScultaResponse {
    parse_sculta_output_with_preview(exit_code, stdout, stderr, output_path, None)
}

pub fn parse_sculta_output_with_preview(
    exit_code: i32,
    stdout: &str,
    stderr: &str,
    output_path: &str,
    preview_png_path: Option<String>,
) -> ScultaResponse {
    let trimmed_out = stdout.trim();
    let trimmed_err = stderr.trim();

    let parse_json_candidate = |text: &str| -> Option<Value> {
        if let Ok(v) = serde_json::from_str::<Value>(text) {
            return Some(v);
        }
        // Sometimes sculta prints a diagnostic line before/after a JSON object
        let start = text.find('{')?;
        let end = text.rfind('}')?;
        if end >= start {
            serde_json::from_str::<Value>(&text[start..=end]).ok()
        } else {
            None
        }
    };

    let structural_issues = detect_structural_issues(trimmed_out, trimmed_err);
    let structural_error = !structural_issues.is_empty();

    let critique = if structural_error {
        let existing_json =
            parse_json_candidate(trimmed_out).or_else(|| parse_json_candidate(trimmed_err));
        let suggestion = "Các mảnh hình học bị rời nhau (FLOATING_SHELL) hoặc lỗi kết cấu. Hãy nối các khối bằng add()/union() với đế hoặc khung liên kết, hoặc thu nhỏ phần cut() để không cắt đứt khối, rồi gọi lại sculta_3d.";
        if let Some(mut v) = existing_json {
            if let Some(obj) = v.as_object_mut() {
                obj.entry("structural_warnings".to_string())
                    .or_insert_with(|| json!(structural_issues));
                obj.entry("suggestion".to_string())
                    .or_insert_with(|| json!(suggestion));
            }
            Some(v)
        } else {
            Some(json!({
                "status": "structural_warning",
                "exit_code": exit_code,
                "issues": structural_issues,
                "suggestion": suggestion
            }))
        }
    } else if exit_code == 3 {
        Some(
            parse_json_candidate(trimmed_out)
                .or_else(|| parse_json_candidate(trimmed_err))
                .unwrap_or_else(|| {
                    json!({
                        "status": "strict_check_failed",
                        "exit_code": 3,
                        "message": if !trimmed_err.is_empty() { trimmed_err } else { trimmed_out }
                    })
                }),
        )
    } else {
        parse_json_candidate(trimmed_out)
    };

    let ok = exit_code == 0 && !structural_error;
    let hint = if exit_code == 3 {
        Some("Sculta --strict trả exit code 3 kèm critique. Hãy chỉnh script_pipe theo phản hồi rồi gọi lại sculta_3d.".into())
    } else if structural_error {
        Some("Phát hiện cảnh báo kết cấu Sculta (FLOATING_SHELL/NON_MANIFOLD/DISCONNECTED/EMPTY_MESH). Hãy nối khối bằng add()/union() với đế/khung hoặc giảm cut() rồi chạy lại sculta_3d.".into())
    } else if !ok {
        Some("Kiểm tra cú pháp Sculta-Pipe hoặc chạy `sculta spec` để xem đặc tả.".into())
    } else {
        None
    };

    ScultaResponse {
        ok,
        exit_code: Some(exit_code),
        binary_missing: false,
        output_path: output_path.to_string(),
        preview_png_path: if ok { preview_png_path } else { None },
        structural_error,
        structural_issues,
        stdout: trimmed_out.to_string(),
        stderr: trimmed_err.to_string(),
        critique,
        hint,
    }
}

pub async fn run_sculta(req: &ScultaRequest) -> ScultaResponse {
    let Some(bin) = find_sculta_binary() else {
        return ScultaResponse {
            ok: false,
            exit_code: None,
            binary_missing: true,
            output_path: req.output_path.clone(),
            preview_png_path: None,
            structural_error: false,
            structural_issues: Vec::new(),
            stdout: String::new(),
            stderr: "Chưa tìm thấy sidecar binary `sculta.exe` trong `%LOCALAPPDATA%\\PinePlay\\bin\\`.".into(),
            critique: None,
            hint: Some(
                "Chạy `powershell -ExecutionPolicy Bypass -File pineplay-rust/scripts/setup-v1-all.ps1` để tải Sculta (GPL-3.0 sidecar độc lập) về `%LOCALAPPDATA%\\PinePlay\\bin\\sculta.exe`."
                    .into(),
            ),
        };
    };

    if let Some(parent) = Path::new(&req.output_path).parent() {
        if !parent.as_os_str().is_empty() {
            let _ = tokio::fs::create_dir_all(parent).await;
        }
    }

    let mut cmd = Command::new(&bin);
    configure_background_tokio_command(&mut cmd, true);
    let mut temp_script_path: Option<PathBuf> = None;
    let mut requested_preview_png: Option<String> = None;

    match req.action {
        ScultaAction::EvalExport => {
            cmd.args(["eval", "--strict", "--critique", "--scene"]);
            match req.export_format.to_ascii_lowercase().as_str() {
                "png" => {
                    cmd.args(["--render", &req.output_path]);
                }
                "svg" => {
                    cmd.args(["--draw", &req.output_path]);
                }
                _ => {
                    let preview_png = derive_preview_png_path(&req.output_path);
                    cmd.args([
                        "--out",
                        &req.output_path,
                        "--render",
                        &preview_png,
                        "--size",
                        "384",
                        "--view",
                        "iso",
                    ]);
                    requested_preview_png = Some(preview_png);
                }
            }
            cmd.stdin(Stdio::piped());
        }
        ScultaAction::Lint => {
            let tmp_file = std::env::temp_dir().join(format!("pine_sculta_{}.sculta", uuid::Uuid::new_v4().simple()));
            if let Err(e) = tokio::fs::write(&tmp_file, req.script_pipe.as_bytes()).await {
                return ScultaResponse {
                    ok: false,
                    exit_code: None,
                    binary_missing: false,
                    output_path: req.output_path.clone(),
                    preview_png_path: None,
                    structural_error: false,
                    structural_issues: Vec::new(),
                    stdout: String::new(),
                    stderr: format!("Không thể ghi script tạm cho lint: {e}"),
                    critique: None,
                    hint: None,
                };
            }
            cmd.args(["lint", "--json", &tmp_file.to_string_lossy()]);
            temp_script_path = Some(tmp_file);
        }
        ScultaAction::Inspect => {
            let target = if Path::new(&req.script_pipe).exists() {
                req.script_pipe.as_str()
            } else {
                req.output_path.as_str()
            };
            cmd.args(["inspect", target]);
        }
        ScultaAction::Spec => {
            cmd.arg("spec");
        }
    }

    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());

    let output_res = async {
        let mut child = cmd.spawn()?;
        let _ = assign_tokio_child_to_global_job(&child);
        if matches!(req.action, ScultaAction::EvalExport) {
            if let Some(mut stdin) = child.stdin.take() {
                stdin.write_all(req.script_pipe.as_bytes()).await?;
                stdin.shutdown().await?;
            }
        }
        child.wait_with_output().await
    }
    .await;

    if let Some(tmp) = temp_script_path {
        let _ = tokio::fs::remove_file(tmp).await;
    }

    match output_res {
        Ok(out) => {
            let code = out.status.code().unwrap_or(-1);
            let stdout = String::from_utf8_lossy(&out.stdout);
            let stderr = String::from_utf8_lossy(&out.stderr);
            let valid_preview = requested_preview_png.filter(|p| Path::new(p).is_file());
            parse_sculta_output_with_preview(code, &stdout, &stderr, &req.output_path, valid_preview)
        }
        Err(e) => ScultaResponse {
            ok: false,
            exit_code: None,
            binary_missing: false,
            output_path: req.output_path.clone(),
            preview_png_path: None,
            structural_error: false,
            structural_issues: Vec::new(),
            stdout: String::new(),
            stderr: format!("Lỗi khởi chạy sculta.exe: {e}"),
            critique: None,
            hint: Some("Kiểm tra quyền thực thi của `%LOCALAPPDATA%\\PinePlay\\bin\\sculta.exe`.".into()),
        },
    }
}
