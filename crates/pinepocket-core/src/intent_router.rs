use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::json;

use crate::types::{validate_model_json, REQUIRED_BODYCAM_LABEL};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ToolIntentRoute {
    pub decision: String,     // "matched_json" | "suggest_chat" | "pass_to_llm"
    pub task_type: String,    // "3d_scene_json" | "video_edit_preset" | "opsec_config_json" | "chat" | "none"
    pub target_tab: String,   // "studio" | "vault" | "chat" | "none"
    pub payload_json: Option<String>,
    pub message: String,
    pub matched_rule: String,
}

/// Lowercases and folds Vietnamese diacritics to plain ASCII while collapsing whitespace.
pub fn fold_vietnamese_ascii(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut prev_space = true;

    for ch in input.chars().flat_map(char::to_lowercase) {
        let mapped = match ch {
            'à' | 'á' | 'ạ' | 'ả' | 'ã' | 'â' | 'ầ' | 'ấ' | 'ậ' | 'ẩ' | 'ẫ' | 'ă' | 'ằ' | 'ắ'
            | 'ặ' | 'ẳ' | 'ẵ' => 'a',
            'è' | 'é' | 'ẹ' | 'ẻ' | 'ẽ' | 'ê' | 'ề' | 'ế' | 'ệ' | 'ể' | 'ễ' => 'e',
            'ì' | 'í' | 'ị' | 'ỉ' | 'ĩ' => 'i',
            'ò' | 'ó' | 'ọ' | 'ỏ' | 'õ' | 'ô' | 'ồ' | 'ố' | 'ộ' | 'ổ' | 'ỗ' | 'ơ' | 'ờ' | 'ớ'
            | 'ợ' | 'ở' | 'ỡ' => 'o',
            'ù' | 'ú' | 'ụ' | 'ủ' | 'ũ' | 'ư' | 'ừ' | 'ứ' | 'ự' | 'ử' | 'ữ' => 'u',
            'ỳ' | 'ý' | 'ỵ' | 'ỷ' | 'ỹ' => 'y',
            'đ' => 'd',
            c if c.is_whitespace() => ' ',
            c => c,
        };

        if mapped == ' ' {
            if !prev_space {
                out.push(' ');
                prev_space = true;
            }
        } else {
            out.push(mapped);
            prev_space = false;
        }
    }

    if out.ends_with(' ') {
        out.pop();
    }
    out
}

fn contains_any(haystack: &str, needles: &[&str]) -> bool {
    needles.iter().any(|n| haystack.contains(n))
}

fn strip_punctuation_spaces(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut prev_space = true;
    for ch in input.chars() {
        let is_keep = ch.is_ascii_alphanumeric() || ch == '_';
        if is_keep {
            out.push(ch);
            prev_space = false;
        } else if !prev_space {
            out.push(' ');
            prev_space = true;
        }
    }
    if out.ends_with(' ') {
        out.pop();
    }
    out
}

fn has_word_or_phrase(padded_clean: &str, phrase: &str) -> bool {
    let target = format!(" {phrase} ");
    padded_clean.contains(&target)
}

fn extract_quoted_subtitle(raw: &str, folded: &str) -> Option<String> {
    if !contains_any(folded, &["phu de", "subtitle", "caption"]) {
        return None;
    }
    for quote in ['"', '\'', '“', '”'] {
        let close = if quote == '“' { '”' } else { quote };
        if let Some(start) = raw.find(quote) {
            let rest = &raw[start + quote.len_utf8()..];
            if let Some(end) = rest.find(close) {
                let candidate = rest[..end].trim();
                if !candidate.is_empty() {
                    let capped: String = candidate.chars().take(80).collect();
                    return Some(capped);
                }
            }
        }
    }
    None
}

fn parse_trim_and_duration(folded: &str) -> (f64, f64) {
    // 1. Range: "tu 2s den 12s" / "tu 2 den 12"
    if let Ok(re_vi) = Regex::new(r"\btu\s+(\d+(?:\.\d+)?)\s*(?:s|sec|giay)?\s+den\s+(\d+(?:\.\d+)?)\s*(?:s|sec|giay)?\b") {
        if let Some(caps) = re_vi.captures(folded) {
            if let (Some(a), Some(b)) = (
                caps.get(1).and_then(|m| m.as_str().parse::<f64>().ok()),
                caps.get(2).and_then(|m| m.as_str().parse::<f64>().ok()),
            ) {
                let start = a.clamp(0.0, 119.0);
                let end = b.clamp(start + 1.0, 120.0);
                return (round_one(start), round_one(end));
            }
        }
    }

    // 2. Range: "2-12s" or "0s - 10s"
    if let Ok(re_dash) = Regex::new(r"\b(\d+(?:\.\d+)?)\s*(?:s|sec|giay)?\s*-\s*(\d+(?:\.\d+)?)\s*(?:s|sec|giay)\b") {
        if let Some(caps) = re_dash.captures(folded) {
            if let (Some(a), Some(b)) = (
                caps.get(1).and_then(|m| m.as_str().parse::<f64>().ok()),
                caps.get(2).and_then(|m| m.as_str().parse::<f64>().ok()),
            ) {
                let start = a.clamp(0.0, 119.0);
                let end = b.clamp(start + 1.0, 120.0);
                return (round_one(start), round_one(end));
            }
        }
    }

    // 3. Single duration: "10s", "15 giay", "6 sec"
    if let Ok(re_single) = Regex::new(r"\b(\d+(?:\.\d+)?)\s*(?:s|sec|giay)\b") {
        if let Some(caps) = re_single.captures(folded) {
            if let Some(d) = caps.get(1).and_then(|m| m.as_str().parse::<f64>().ok()) {
                let clamped = d.clamp(1.0, 120.0);
                return (0.0, round_one(clamped));
            }
        }
    }

    (0.0, 10.0)
}

fn parse_target_lufs(folded: &str) -> f64 {
    if let Ok(re) = Regex::new(r"(-\d+(?:\.\d+)?)\s*lufs\b") {
        if let Some(caps) = re.captures(folded) {
            if let Some(v) = caps.get(1).and_then(|m| m.as_str().parse::<f64>().ok()) {
                return v.clamp(-24.0, -10.0).round();
            }
        }
    }
    -14.0
}

fn round_one(v: f64) -> f64 {
    (v * 10.0).round() / 10.0
}

fn parse_preset(folded: &str) -> &'static str {
    if contains_any(folded, &["bodycam_diagram_navy", "bodycam"]) {
        "bodycam_diagram_navy"
    } else if contains_any(
        folded,
        &[
            "voxel_dramatic_dusk",
            "hoang hon",
            "dusk",
            "sunset",
            "chieu ta",
        ],
    ) {
        "voxel_dramatic_dusk"
    } else if contains_any(folded, &["noir_clay", "noir", "clay", "den trang"]) {
        "noir_clay"
    } else if contains_any(folded, &["studio_clean", "studio sach", "nen sach"]) {
        "studio_clean"
    } else {
        "voxel_day"
    }
}

fn parse_aspect(folded: &str) -> &'static str {
    if contains_any(folded, &["16:9", "ngang", "youtube", "landscape"]) {
        "16:9"
    } else if contains_any(folded, &["1:1", "vuong", "square"]) {
        "1:1"
    } else {
        "9:16"
    }
}

fn parse_resolution(folded: &str) -> &'static str {
    if contains_any(folded, &["4k", "2160p"]) {
        "4k"
    } else if contains_any(folded, &["720p", " hd "]) || folded.ends_with(" hd") || folded == "hd" {
        "720p"
    } else {
        "1080p"
    }
}

fn parse_strip_metadata(folded: &str) -> bool {
    !contains_any(
        folded,
        &["khong xoa metadata", "giu metadata", "keep metadata", "khong xoa exif"],
    )
}

fn build_scene_objects(folded: &str, preset: &str) -> serde_json::Value {
    let mut objs = Vec::new();
    let is_minecraft = contains_any(
        folded,
        &[
            "steve",
            "minecraft",
            "di mine",
            "dao mo",
            "dao kim cuong",
            "cup kim cuong",
            "cup sat",
            "dap block",
            "block vang",
            "khoi vang",
            "creeper",
            "hang dong",
            "nether",
            "diamond pickaxe",
            "gold block",
        ],
    );

    if is_minecraft {
        objs.push(json!({"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}));
        if contains_any(folded, &["cup kim cuong", "diamond pickaxe", "kim cuong"]) {
            objs.push(json!({"asset": "diamond_pickaxe", "pos": [0.55, 1.0, 0.2]}));
        } else if contains_any(folded, &["cup sat", "iron pickaxe"]) {
            objs.push(json!({"asset": "iron_pickaxe", "pos": [0.55, 1.0, 0.2]}));
        }
        if contains_any(folded, &["block vang", "khoi vang", "gold block", "vang"]) {
            objs.push(json!({"asset": "gold_block", "pos": [1.5, 0.5, 0.0]}));
        } else if contains_any(folded, &["dao kim cuong", "diamond"]) {
            objs.push(json!({"asset": "diamond_ore_block", "pos": [1.5, 0.5, 0.0]}));
        } else {
            objs.push(json!({"asset": "cave_stone_cluster", "pos": [1.6, 0.5, -0.4]}));
        }
    } else if preset == "bodycam_diagram_navy" {
        objs.push(json!({"asset": "diagram_subject", "pos": [0.0, 0.0, 0.0]}));
        objs.push(json!({"asset": "camera_cone_marker", "pos": [-1.8, 1.2, 1.0]}));
    } else {
        objs.push(json!({"asset": "voxel_hero_block", "pos": [0.0, 0.0, 0.0]}));
        objs.push(json!({"asset": "scene_prop_pillar", "pos": [-1.8, 0.0, -0.6]}));
    }

    serde_json::Value::Array(objs)
}

fn default_subtitle(folded: &str, preset: &str, duration_s: f64) -> String {
    let dur_label = if (duration_s - duration_s.round()).abs() < 0.05 {
        format!("{}s", duration_s.round() as i64)
    } else {
        format!("{duration_s:.1}s")
    };

    if contains_any(folded, &["steve"]) && contains_any(folded, &["cup kim cuong", "diamond pickaxe"])
        && contains_any(folded, &["block vang", "khoi vang", "gold block"])
    {
        return "Steve cầm cúp kim cương đập block vàng".to_string();
    }
    if contains_any(folded, &["steve"]) && contains_any(folded, &["di mine", "dao mo", "hang dong"]) {
        return format!("Steve đi mine {dur_label}");
    }
    if contains_any(folded, &["steve"]) {
        return format!("Steve voxel {dur_label}");
    }
    match preset {
        "bodycam_diagram_navy" => format!("Sơ đồ Bodycam {dur_label}"),
        "voxel_dramatic_dusk" => format!("Voxel hoàng hôn {dur_label}"),
        "noir_clay" => format!("Noir Clay {dur_label}"),
        "studio_clean" => format!("Studio sạch {dur_label}"),
        _ => format!("PinePocket Studio {dur_label}"),
    }
}

/// Deterministic router invoked before the local LLM in `Tool (JSON)` mode.
/// Handles Vietnamese accented, diacritic-free, and gaming slang commands cleanly,
/// routes casual chat back to Chat mode, and prevents Gemma 1B/2B hallucinations.
pub fn route_tool_intent(prompt: &str) -> ToolIntentRoute {
    let raw = prompt.trim();
    if raw.is_empty() {
        return ToolIntentRoute {
            decision: "pass_to_llm".to_string(),
            task_type: "none".to_string(),
            target_tab: "none".to_string(),
            payload_json: None,
            message: String::new(),
            matched_rule: "router:empty".to_string(),
        };
    }

    let folded = fold_vietnamese_ascii(raw);
    let clean = strip_punctuation_spaces(&folded);
    let padded = format!(" {clean} ");

    let studio_keywords = [
        "tao video",
        "lam video",
        "dung video",
        "xuat video",
        "cat video",
        "chinh video",
        "video bat ky",
        "1 video",
        "mot video",
        "tao canh",
        "dung canh",
        "canh 3d",
        "scene 3d",
        "mo hinh 3d",
        "diorama",
        "render",
        "steve",
        "minecraft",
        "di mine",
        "dao mo",
        "dao kim cuong",
        "cup kim cuong",
        "cup sat",
        "dap block",
        "block vang",
        "khoi vang",
        "voxel",
        "creeper",
        "hang dong",
        "nether",
        "diamond pickaxe",
        "gold block",
        "voxel_day",
        "voxel_dramatic_dusk",
        "bodycam_diagram_navy",
        "noir_clay",
        "studio_clean",
        "hoang hon",
        "dusk",
        "sunset",
        "noir",
        "bodycam",
        "clay",
        "studio sach",
        "9:16",
        "16:9",
        "1:1",
        "lufs",
        "720p",
        "1080p",
        "4k",
        "phu de",
        "subtitle",
        "tiktok",
        "shorts",
        "reels",
    ];

    let opsec_keywords = [
        "opsec",
        "xoa metadata",
        "xoa exif",
        "xoa gps",
        "exif",
        "air_gapped",
        "air gapped",
        "airgap",
        "ngoai tuyen hoan toan",
        "ngat mang",
        "chan mang",
        "rieng tu cao",
        "high_privacy",
        "high privacy",
        "vault",
        "che do chuan",
        "standard profile",
    ];

    let has_studio = contains_any(&folded, &studio_keywords);
    let has_opsec = contains_any(&folded, &opsec_keywords);

    // Priority 1: Casual chat / greetings when no Studio or OPSEC command is present.
    if !has_studio && !has_opsec {
        let exact_greetings = [
            "hello",
            "hi",
            "hey",
            "alo",
            "xin chao",
            "chao",
            "chao ban",
            "good morning",
            "good afternoon",
            "good evening",
            "helo",
            "yo",
        ];
        let smalltalk_phrases = [
            "yeu t k",
            "yeu tao",
            "yeu em",
            "yeu anh",
            "yeu minh",
            "co yeu",
            "thuong t k",
            "hom nay an gi",
            "ban la ai",
            "ten ban la gi",
            "khoe khong",
            "khoe k",
            "tam su",
            "ke chuyen",
            "noi chuyen",
            "buon qua",
            "chan qua",
        ];

        let is_greeting = exact_greetings
            .iter()
            .any(|g| clean == *g || has_word_or_phrase(&padded, g));
        let is_smalltalk = smalltalk_phrases
            .iter()
            .any(|p| has_word_or_phrase(&padded, p));

        if is_greeting || is_smalltalk {
            return ToolIntentRoute {
                decision: "suggest_chat".to_string(),
                task_type: "chat".to_string(),
                target_tab: "chat".to_string(),
                payload_json: None,
                message: "Đây là câu trò chuyện thông thường, không phải lệnh Tool. Hãy chuyển sang chế độ \"Chat thường\" trên thanh đầu để trò chuyện tự nhiên nhé!".to_string(),
                matched_rule: "router:chat_smalltalk".to_string(),
            };
        }
    }

    // Priority 2: Pure OPSEC / Vault command.
    if has_opsec && !has_studio {
        let profile = if contains_any(
            &folded,
            &[
                "air_gapped",
                "air gapped",
                "airgap",
                "ngoai tuyen hoan toan",
                "ngat mang",
                "chan mang",
            ],
        ) {
            "air_gapped"
        } else if contains_any(&folded, &["standard", "che do chuan", "muc chuan"]) {
            "standard"
        } else {
            "high_privacy"
        };

        let strip_metadata = parse_strip_metadata(&folded);
        let allow_egress = profile != "air_gapped";
        let compartment = if contains_any(&folded, &["vault", "kho"]) {
            "vault_private"
        } else if profile == "air_gapped" {
            "airgap_offline"
        } else {
            "default"
        };

        let payload = json!({
            "threat_profile": profile,
            "strip_metadata": strip_metadata,
            "allow_egress": allow_egress,
            "compartment": compartment
        });
        let json_str = payload.to_string();
        if validate_model_json("opsec_config_json", &json_str).valid {
            return ToolIntentRoute {
                decision: "matched_json".to_string(),
                task_type: "opsec_config_json".to_string(),
                target_tab: "vault".to_string(),
                payload_json: Some(json_str),
                message: format!("Đã dựng cấu hình OPSEC '{profile}'."),
                matched_rule: "router:opsec_config".to_string(),
            };
        }
    }

    // Priority 3: Studio 3D / Video / Minecraft / Preset command.
    if has_studio {
        let preset = parse_preset(&folded);
        let aspect = parse_aspect(&folded);
        let resolution = parse_resolution(&folded);
        let (trim_start, trim_end) = parse_trim_and_duration(&folded);
        let duration_s = round_one((trim_end - trim_start).max(1.0));
        let target_lufs = parse_target_lufs(&folded);
        let strip_metadata = parse_strip_metadata(&folded);
        let subtitle = extract_quoted_subtitle(raw, &folded)
            .unwrap_or_else(|| default_subtitle(&folded, preset, duration_s));

        let is_video_edit_only = contains_any(
            &folded,
            &[
                "cat video",
                "chinh video",
                "xuat video",
                "lufs",
                "720p",
                "1080p",
                "4k",
                "16:9",
                "1:1",
            ],
        ) && !contains_any(
            &folded,
            &[
                "tao video",
                "lam video",
                "dung video",
                "video bat ky",
                "1 video",
                "mot video",
                "tao canh",
                "dung canh",
                "canh 3d",
                "scene 3d",
                "mo hinh 3d",
                "diorama",
                "render",
                "steve",
                "minecraft",
                "di mine",
                "dao mo",
                "dao kim cuong",
                "cup kim cuong",
                "cup sat",
                "dap block",
                "block vang",
                "khoi vang",
                "voxel",
                "creeper",
                "hang dong",
                "nether",
                "hoang hon",
                "dusk",
                "sunset",
                "noir",
                "bodycam",
                "clay",
                "studio sach",
                "voxel_day",
                "voxel_dramatic_dusk",
                "bodycam_diagram_navy",
                "noir_clay",
                "studio_clean",
            ],
        );

        if is_video_edit_only {
            let payload = json!({
                "aspect": aspect,
                "resolution": resolution,
                "trim_s": [trim_start, trim_end],
                "audio": { "target_lufs": target_lufs },
                "subtitle": subtitle,
                "strip_metadata": strip_metadata
            });
            let json_str = payload.to_string();
            if validate_model_json("video_edit_preset", &json_str).valid {
                return ToolIntentRoute {
                    decision: "matched_json".to_string(),
                    task_type: "video_edit_preset".to_string(),
                    target_tab: "studio".to_string(),
                    payload_json: Some(json_str),
                    message: format!("Đã tạo preset xuất video {aspect} ({resolution})."),
                    matched_rule: "router:video_edit_preset".to_string(),
                };
            }
        } else {
            let objects = build_scene_objects(&folded, preset);
            let mut payload = json!({
                "pass": "final",
                "preset": preset,
                "camera": { "distance": 7.5, "elevation_deg": 24 },
                "objects": objects,
                "motion": { "duration_s": duration_s },
                "aspect": aspect,
                "resolution": resolution,
                "trim_s": [trim_start, trim_end],
                "audio": { "target_lufs": target_lufs },
                "subtitle": subtitle,
                "strip_metadata": strip_metadata
            });
            if preset == "bodycam_diagram_navy" {
                if let Some(map) = payload.as_object_mut() {
                    map.insert(
                        "label".to_string(),
                        serde_json::Value::String(REQUIRED_BODYCAM_LABEL.to_string()),
                    );
                }
            }
            let json_str = payload.to_string();
            if validate_model_json("3d_scene_json", &json_str).valid {
                return ToolIntentRoute {
                    decision: "matched_json".to_string(),
                    task_type: "3d_scene_json".to_string(),
                    target_tab: "studio".to_string(),
                    payload_json: Some(json_str),
                    message: format!("Đã dựng cảnh 3D '{preset}' ({duration_s}s, {aspect}, {resolution})."),
                    matched_rule: "router:studio_3d_scene".to_string(),
                };
            }
        }
    }

    // Priority 4: Fallback to local LLM.
    ToolIntentRoute {
        decision: "pass_to_llm".to_string(),
        task_type: "none".to_string(),
        target_tab: "none".to_string(),
        payload_json: None,
        message: String::new(),
        matched_rule: "router:llm_fallback".to_string(),
    }
}
