use pine_core::ToolCall;
use regex::Regex;
use serde_json::Value;

#[derive(Debug, Clone, Default)]
pub struct ParsedAssistantTurn {
    pub visible_text: String,
    pub tool_calls: Vec<ToolCall>,
    pub parse_errors: Vec<String>,
}

fn strip_markdown_fence(raw: &str) -> &str {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("```json") {
        if let Some(inner) = rest.trim_start().strip_suffix("```") {
            return inner.trim();
        }
    } else if let Some(rest) = trimmed.strip_prefix("```") {
        if let Some(inner) = rest.trim_start().strip_suffix("```") {
            return inner.trim();
        }
    }
    trimmed
}

/// Escape literal newlines/tabs that an LLM occasionally emits inside JSON string quotes.
fn escape_raw_control_chars_in_strings(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 16);
    let mut in_string = false;
    let mut escaped = false;
    for ch in input.chars() {
        if in_string {
            if escaped {
                out.push(ch);
                escaped = false;
            } else {
                match ch {
                    '\\' => {
                        out.push(ch);
                        escaped = true;
                    }
                    '"' => {
                        out.push(ch);
                        in_string = false;
                    }
                    '\n' => out.push_str("\\n"),
                    '\r' => out.push_str("\\r"),
                    '\t' => out.push_str("\\t"),
                    _ => out.push(ch),
                }
            }
        } else {
            out.push(ch);
            if ch == '"' {
                in_string = true;
            }
        }
    }
    out
}

fn parse_single_tool_call(raw: &str) -> Result<ToolCall, String> {
    let cleaned = strip_markdown_fence(raw);
    if let Ok(call) = serde_json::from_str::<ToolCall>(cleaned) {
        return Ok(call);
    }
    let repaired = escape_raw_control_chars_in_strings(cleaned);
    serde_json::from_str::<ToolCall>(&repaired).map_err(|e| format!("JSON tool_call lỗi: {e}"))
}

pub fn parse_tool_calls(content: &str) -> ParsedAssistantTurn {
    let re = Regex::new(r"(?s)<tool_call>\s*(.*?)\s*</tool_call>").expect("valid tool_call regex");
    let mut tool_calls = Vec::new();
    let mut parse_errors = Vec::new();

    for caps in re.captures_iter(content) {
        let raw_json = caps.get(1).map(|m| m.as_str()).unwrap_or("");
        match parse_single_tool_call(raw_json) {
            Ok(call) => tool_calls.push(call),
            Err(err) => parse_errors.push(err),
        }
    }

    let visible_text = re.replace_all(content, "").trim().to_string();
    ParsedAssistantTurn {
        visible_text,
        tool_calls,
        parse_errors,
    }
}

/// Returns media search arguments ONLY when a valid `media_search_play` `<tool_call>` was emitted.
/// Normal conversational assistant replies always return `None`.
pub fn extract_media_search_call(turn: &ParsedAssistantTurn) -> Option<Value> {
    turn.tool_calls
        .iter()
        .find(|c| c.name == "media_search_play")
        .map(|c| c.arguments.clone())
}
