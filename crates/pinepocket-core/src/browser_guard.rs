use std::collections::HashSet;
use std::sync::OnceLock;

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use url::Url;

use crate::error::PineError;
use crate::receipts::sha256_bytes;
use crate::types::ThreatProfile;

const TRACKING_EXACT_PARAMS: &[&str] = &[
    "fbclid",
    "gclid",
    "dclid",
    "gbraid",
    "wbraid",
    "yclid",
    "ysclid",
    "mc_cid",
    "mc_eid",
    "igshid",
    "igsh",
    "si",
    "ttclid",
    "spm",
    "ref_src",
    "ref_url",
    "msclkid",
    "twclid",
    "li_fat_id",
    "vero_id",
    "_hsenc",
    "_hsmi",
    "mkt_tok",
    "oly_enc_id",
    "oly_anon_id",
    "rb_clickid",
    "s_cid",
    "icid",
    "scid",
    "s_kwcid",
    "zanpid",
    "epik",
    "ndclid",
    "ck_subscriber_id",
    "cmpid",
    "guccounter",
    "guce_referrer",
    "guce_referrer_sig",
    "ocid",
    "cvid",
    "srsltid",
];

const TRACKING_PREFIX_PARAMS: &[&str] = &["utm_", "mtm_", "pk_", "hsa_"];

const DEFAULT_TRACKER_DOMAINS: &[&str] = &[
    "doubleclick.net",
    "googlesyndication.com",
    "googleadservices.com",
    "google-analytics.com",
    "googletagmanager.com",
    "adservice.google.com",
    "app-measurement.com",
    "connect.facebook.net",
    "pixel.facebook.com",
    "ads.tiktok.com",
    "analytics.tiktok.com",
    "business-api.tiktok.com",
    "pangle-global.io",
    "pangolin-sdk-toutiao.com",
    "ads-twitter.com",
    "bat.bing.com",
    "clarity.ms",
    "hotjar.com",
    "mixpanel.com",
    "segment.io",
    "amplitude.com",
    "appsflyer.com",
    "adjust.com",
    "branch.io",
    "taboola.com",
    "outbrain.com",
    "criteo.com",
    "criteo.net",
    "scorecardresearch.com",
    "quantserve.com",
    "adnxs.com",
    "rubiconproject.com",
    "pubmatic.com",
    "openx.net",
    "amazon-adsystem.com",
    "sentry.io",
    "fullstory.com",
];

const TRACKER_URL_PATH_REGEXES: &[&str] = &[
    r"/pixel\.gif",
    r"/__utm\.gif",
    r"/beacon",
    r"/fbevents\.js",
    r"/gtag/js",
    r"/analytics\.js",
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SanitizedUrlResult {
    pub original_url: String,
    pub sanitized_url: String,
    pub removed_params: Vec<String>,
    pub unwrapped_redirects: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum NavigationAction {
    Allow {
        url: String,
        upgraded_to_https: bool,
        removed_params: Vec<String>,
        unwrapped_redirects: Vec<String>,
    },
    ConfirmPlainHttp {
        http_url: String,
        host: String,
        reason: String,
    },
    BlockAirGapped {
        url: String,
        host: String,
        reason: String,
    },
    BlockInvalid {
        url: String,
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompiledContentRules {
    pub profile: ThreatProfile,
    pub rules_json: String,
    pub rules_sha256: String,
    pub rule_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FramedBrowserContent {
    pub source_url: String,
    pub framed_text: String,
    pub cleaned_char_count: usize,
    pub truncated: bool,
    pub escaped_spoofed_tags: usize,
}

struct FramingRegexes {
    comments: Regex,
    dangerous_blocks: Vec<Regex>,
    hidden_open_tag: Regex,
    all_tags: Regex,
    zero_width: Regex,
    whitespace: Regex,
    spoof_open: Regex,
    spoof_close: Regex,
    gemma_start: Regex,
    gemma_end: Regex,
}

static FRAMING_REGEXES: OnceLock<Option<FramingRegexes>> = OnceLock::new();

fn framing_regexes() -> Option<&'static FramingRegexes> {
    FRAMING_REGEXES
        .get_or_init(|| {
            let dangerous_tags = [
                "script", "style", "noscript", "template", "svg", "iframe", "object", "embed",
            ];
            let mut dangerous_blocks = Vec::with_capacity(dangerous_tags.len());
            for tag in dangerous_tags {
                let pat = format!(r"(?is)<{tag}\b[^>]*>.*?</{tag}\s*>");
                dangerous_blocks.push(Regex::new(&pat).ok()?);
            }
            Some(FramingRegexes {
                comments: Regex::new(r"(?s)<!--.*?-->").ok()?,
                dangerous_blocks,
                hidden_open_tag: Regex::new(
                    r#"(?is)<([a-z][a-z0-9\-]*)\b[^>]*(?:style\s*=\s*["'][^"']*(?:display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0(?:\.0+)?\s*(?:;|$|["']))[^"']*["']|aria-hidden\s*=\s*["']true["']|\bhidden\b(?:\s*=\s*["']?[^"'\s>]*["']?)?)[^>]*>"#,
                )
                .ok()?,
                all_tags: Regex::new(r"(?s)<[^>]+>").ok()?,
                zero_width: Regex::new(
                    r"[\u{200B}-\u{200F}\u{202A}-\u{202E}\u{2060}-\u{206F}\u{FEFF}]",
                )
                .ok()?,
                whitespace: Regex::new(r"[ \t\r\f\v]+").ok()?,
                spoof_open: Regex::new(r"(?i)<\s*untrusted_tool_output").ok()?,
                spoof_close: Regex::new(r"(?i)<\s*/\s*untrusted_tool_output\s*>").ok()?,
                gemma_start: Regex::new(r"(?i)<\s*start_of_turn\s*>").ok()?,
                gemma_end: Regex::new(r"(?i)<\s*end_of_turn\s*>").ok()?,
            })
        })
        .as_ref()
}

/// Removes HTML elements marked hidden (`display:none`, `visibility:hidden`, `opacity:0`, `aria-hidden="true"`, `hidden`)
/// without relying on regex backreferences.
fn strip_hidden_html_elements(input: &str, open_rx: &Regex) -> String {
    let mut current = input.to_string();
    for _ in 0..8 {
        let Some(mat) = open_rx.find(&current) else {
            break;
        };
        let Some(caps) = open_rx.captures(&current[mat.start()..mat.end()]) else {
            break;
        };
        let tag_name = caps.get(1).map(|m| m.as_str()).unwrap_or("");
        if tag_name.is_empty() {
            break;
        }
        let close_pat = format!(r"(?is)</{}\s*>", regex::escape(tag_name));
        let rest = &current[mat.end()..];
        let cut_end = if let Ok(close_rx) = Regex::new(&close_pat) {
            if let Some(close_m) = close_rx.find(rest) {
                mat.end() + close_m.end()
            } else {
                mat.end()
            }
        } else {
            mat.end()
        };
        let mut next = String::with_capacity(current.len());
        next.push_str(&current[..mat.start()]);
        next.push(' ');
        next.push_str(&current[cut_end..]);
        current = next;
    }
    current
}

fn is_tracking_param(key: &str) -> bool {
    let lower = key.to_ascii_lowercase();
    if TRACKING_EXACT_PARAMS.contains(&lower.as_str()) {
        return true;
    }
    TRACKING_PREFIX_PARAMS
        .iter()
        .any(|prefix| lower.starts_with(prefix))
}

fn is_loopback_host(host: &str) -> bool {
    let h = host.trim_start_matches('[').trim_end_matches(']').to_ascii_lowercase();
    h == "localhost" || h == "127.0.0.1" || h == "::1"
}

fn is_safe_redirect_target(candidate: &str) -> Option<Url> {
    let parsed = Url::parse(candidate.trim()).ok()?;
    match parsed.scheme() {
        "http" | "https" => {
            if parsed.host_str().map(|h| !h.is_empty()).unwrap_or(false) {
                Some(parsed)
            } else {
                None
            }
        }
        _ => None,
    }
}

fn extract_redirect_wrapper(url: &Url) -> Option<Url> {
    let host = url.host_str()?.to_ascii_lowercase();
    let path = url.path();
    let keys: &[&str] = match (host.as_str(), path) {
        ("l.facebook.com" | "lm.facebook.com", "/l.php") => &["u"],
        ("l.instagram.com", "/" | "/l.php") => &["u"],
        ("www.google.com" | "google.com", "/url") => &["q", "url"],
        ("out.reddit.com", _) => &["url"],
        (h, _) if h.ends_with("safelinks.protection.outlook.com") => &["url"],
        _ => return None,
    };

    for (k, v) in url.query_pairs() {
        let k_low = k.to_ascii_lowercase();
        if keys.contains(&k_low.as_str()) {
            if let Some(target) = is_safe_redirect_target(&v) {
                return Some(target);
            }
        }
    }
    None
}

/// Unwraps safe redirect wrappers (max depth 3) and removes tracking query parameters.
pub fn sanitize_url(raw_url: &str) -> Result<SanitizedUrlResult, PineError> {
    let original = raw_url.trim();
    if original.is_empty() {
        return Err(PineError::InvalidInput("URL không được rỗng".to_string()));
    }
    let mut current = Url::parse(original)?;
    let scheme = current.scheme().to_ascii_lowercase();
    if matches!(scheme.as_str(), "javascript" | "vbscript") {
        return Err(PineError::BlockedByPolicy(format!(
            "Chặn scheme nguy hiểm: {scheme}:"
        )));
    }

    let mut unwrapped_redirects = Vec::new();
    for _ in 0..3 {
        if let Some(next) = extract_redirect_wrapper(&current) {
            unwrapped_redirects.push(current.host_str().unwrap_or("redirect").to_string());
            current = next;
        } else {
            break;
        }
    }

    let mut removed_params = Vec::new();
    let mut kept_pairs: Vec<(String, String)> = Vec::new();
    if matches!(current.scheme(), "http" | "https") {
        for (k, v) in current.query_pairs() {
            if is_tracking_param(&k) {
                removed_params.push(k.into_owned());
            } else {
                kept_pairs.push((k.into_owned(), v.into_owned()));
            }
        }
        if !removed_params.is_empty() {
            if kept_pairs.is_empty() {
                current.set_query(None);
            } else {
                let mut pairs = current.query_pairs_mut();
                pairs.clear();
                for (k, v) in kept_pairs {
                    pairs.append_pair(&k, &v);
                }
            }
        }
    }

    Ok(SanitizedUrlResult {
        original_url: original.to_string(),
        sanitized_url: current.to_string(),
        removed_params,
        unwrapped_redirects,
    })
}

fn host_matches_allowlist(host: &str, allowlist_hosts: &[String]) -> bool {
    let h = host.to_ascii_lowercase();
    allowlist_hosts.iter().any(|entry| {
        let e = entry.trim().to_ascii_lowercase().trim_start_matches('.').to_string();
        !e.is_empty() && (h == e || h.ends_with(&format!(".{e}")))
    })
}

/// Evaluates browser navigation according to HTTPS-Only, Air-Gapped egress lock, and URL sanitization.
pub fn evaluate_navigation(
    raw_url: &str,
    profile: ThreatProfile,
    allowlist_hosts: &[String],
    allow_http_override: bool,
    https_failed: bool,
) -> NavigationAction {
    let trimmed = raw_url.trim();
    if trimmed.is_empty() {
        return NavigationAction::BlockInvalid {
            url: String::new(),
            reason: "URL trống.".to_string(),
        };
    }

    let lower = trimmed.to_ascii_lowercase();
    if lower.starts_with("javascript:")
        || lower.starts_with("vbscript:")
        || lower.starts_with("data:text/html")
    {
        return NavigationAction::BlockInvalid {
            url: trimmed.to_string(),
            reason: "Chặn scheme thực thi mã không an toàn.".to_string(),
        };
    }

    if lower == "about:blank"
        || lower.starts_with("file://")
        || lower.starts_with("pinepocket-local://")
    {
        return NavigationAction::Allow {
            url: trimmed.to_string(),
            upgraded_to_https: false,
            removed_params: Vec::new(),
            unwrapped_redirects: Vec::new(),
        };
    }

    let sanitized = match sanitize_url(trimmed) {
        Ok(res) => res,
        Err(err) => {
            return NavigationAction::BlockInvalid {
                url: trimmed.to_string(),
                reason: err.to_string(),
            };
        }
    };

    let mut url = match Url::parse(&sanitized.sanitized_url) {
        Ok(u) => u,
        Err(err) => {
            return NavigationAction::BlockInvalid {
                url: sanitized.sanitized_url,
                reason: err.to_string(),
            };
        }
    };

    let scheme = url.scheme().to_ascii_lowercase();
    if !matches!(scheme.as_str(), "http" | "https") {
        return NavigationAction::BlockInvalid {
            url: url.to_string(),
            reason: format!("Scheme không được hỗ trợ: {scheme}"),
        };
    }

    let host = url.host_str().unwrap_or("").to_ascii_lowercase();
    if host.is_empty() {
        return NavigationAction::BlockInvalid {
            url: url.to_string(),
            reason: "URL thiếu tên miền.".to_string(),
        };
    }

    if profile == ThreatProfile::AirGapped && !host_matches_allowlist(&host, allowlist_hosts) {
        return NavigationAction::BlockAirGapped {
            url: url.to_string(),
            host,
            reason: "Chế độ Air-Gapped đang bật — chỉ cho phép tệp/HTML cục bộ hoặc miền trong allowlist."
                .to_string(),
        };
    }

    let loopback = is_loopback_host(&host);
    if scheme == "http" && !loopback {
        if https_failed {
            if allow_http_override {
                return NavigationAction::Allow {
                    url: url.to_string(),
                    upgraded_to_https: false,
                    removed_params: sanitized.removed_params,
                    unwrapped_redirects: sanitized.unwrapped_redirects,
                };
            }
            return NavigationAction::ConfirmPlainHttp {
                http_url: url.to_string(),
                host,
                reason: "Máy chủ chỉ hỗ trợ HTTP không mã hóa. Xác nhận trước khi tiếp tục."
                    .to_string(),
            };
        }
        let _ = url.set_scheme("https");
        return NavigationAction::Allow {
            url: url.to_string(),
            upgraded_to_https: true,
            removed_params: sanitized.removed_params,
            unwrapped_redirects: sanitized.unwrapped_redirects,
        };
    }

    NavigationAction::Allow {
        url: url.to_string(),
        upgraded_to_https: false,
        removed_params: sanitized.removed_params,
        unwrapped_redirects: sanitized.unwrapped_redirects,
    }
}

fn sanitize_domain(raw: &str) -> Option<String> {
    let cleaned = raw
        .trim()
        .to_ascii_lowercase()
        .trim_start_matches('.')
        .trim_end_matches('.')
        .to_string();
    if cleaned.is_empty() || !cleaned.contains('.') {
        return None;
    }
    if cleaned
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-')
    {
        Some(cleaned)
    } else {
        None
    }
}

fn escape_regex_literal(domain: &str) -> String {
    domain.replace('.', r"\.")
}

/// Compiles Apple WKContentRuleList JSON for trackers, ads, 1x1 beacons, third-party cookies, HTTPS-Only, and Air-Gapped lock.
pub fn compile_wk_content_rules(
    profile: ThreatProfile,
    extra_block_domains: &[String],
) -> CompiledContentRules {
    let mut rules: Vec<Value> = Vec::new();
    let mut seen_domains: HashSet<String> = HashSet::new();

    for domain in DEFAULT_TRACKER_DOMAINS
        .iter()
        .map(|d| (*d).to_string())
        .chain(extra_block_domains.iter().filter_map(|d| sanitize_domain(d)))
    {
        if !seen_domains.insert(domain.clone()) {
            continue;
        }
        let escaped = escape_regex_literal(&domain);
        rules.push(json!({
            "trigger": {
                "url-filter": format!(r"^https?://([a-z0-9\-]+\.)*{escaped}([/:?#]|$)"),
                "load-type": ["third-party"]
            },
            "action": {
                "type": "block"
            }
        }));
    }

    for pattern in TRACKER_URL_PATH_REGEXES {
        rules.push(json!({
            "trigger": {
                "url-filter": pattern,
                "resource-type": ["image", "script", "raw", "other"],
                "load-type": ["third-party"]
            },
            "action": {
                "type": "block"
            }
        }));
    }

    // Block third-party cookies globally across compartments.
    rules.push(json!({
        "trigger": {
            "url-filter": ".*",
            "load-type": ["third-party"]
        },
        "action": {
            "type": "block-cookies"
        }
    }));

    // HTTPS-Only upgrade rule (skipping localhost/127.0.0.1).
    rules.push(json!({
        "trigger": {
            "url-filter": r"^http://(?!localhost([:/]|$)|127\.0\.0\.1([:/]|$))",
            "resource-type": ["document", "script", "image", "style-sheet", "raw", "media", "font", "other"]
        },
        "action": {
            "type": "make-https"
        }
    }));

    // Extra strict fingerprinting/telemetry script blocking in HighPrivacy/AirGapped.
    if matches!(profile, ThreatProfile::HighPrivacy | ThreatProfile::AirGapped) {
        rules.push(json!({
            "trigger": {
                "url-filter": r"(fingerprintjs|fpjs|collect\?|/telemetry|/metrics)",
                "resource-type": ["script", "raw", "other"],
                "load-type": ["third-party"]
            },
            "action": {
                "type": "block"
            }
        }));
    }

    // Air-Gapped hard lock blocks all external http/https web loads inside WKWebView.
    if profile == ThreatProfile::AirGapped {
        rules.push(json!({
            "trigger": {
                "url-filter": r"^https?://"
            },
            "action": {
                "type": "block"
            }
        }));
    }

    let rules_json = serde_json::to_string(&rules).unwrap_or_else(|_| "[]".to_string());
    let rules_sha256 = sha256_bytes(rules_json.as_bytes());
    CompiledContentRules {
        profile,
        rules_json,
        rules_sha256,
        rule_count: rules.len(),
    }
}

fn decode_basic_entities(input: &str) -> String {
    input
        .replace("&nbsp;", " ")
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&#x27;", "'")
}

fn truncate_chars(input: &str, max_chars: usize) -> (String, bool) {
    if max_chars == 0 {
        return (String::new(), !input.is_empty());
    }
    let mut count = 0usize;
    for (idx, _) in input.char_indices() {
        if count == max_chars {
            return (input[..idx].to_string(), true);
        }
        count += 1;
    }
    (input.to_string(), false)
}

fn neutralize_spoofed_delimiters(input: &str) -> (String, usize) {
    let mut escaped = 0usize;
    let mut out = input.to_string();
    if let Some(rx) = framing_regexes() {
        let open_count = rx.spoof_open.find_iter(&out).count();
        if open_count > 0 {
            escaped += open_count;
            out = rx
                .spoof_open
                .replace_all(&out, "&lt;untrusted_tool_output")
                .into_owned();
        }
        let close_count = rx.spoof_close.find_iter(&out).count();
        if close_count > 0 {
            escaped += close_count;
            out = rx
                .spoof_close
                .replace_all(&out, "&lt;/untrusted_tool_output&gt;")
                .into_owned();
        }
        let start_count = rx.gemma_start.find_iter(&out).count();
        if start_count > 0 {
            escaped += start_count;
            out = rx
                .gemma_start
                .replace_all(&out, "[escaped_start_of_turn]")
                .into_owned();
        }
        let end_count = rx.gemma_end.find_iter(&out).count();
        if end_count > 0 {
            escaped += end_count;
            out = rx
                .gemma_end
                .replace_all(&out, "[escaped_end_of_turn]")
                .into_owned();
        }
    }
    (out, escaped)
}

/// Sanitizes untrusted HTML/text and frames it inside `<untrusted_tool_output source="browser">`.
pub fn frame_browser_content_for_ai(
    source_url: &str,
    raw_html_or_text: &str,
    max_chars: usize,
) -> FramedBrowserContent {
    let clean_url = sanitize_url(source_url)
        .map(|u| u.sanitized_url)
        .unwrap_or_else(|_| source_url.trim().to_string());
    let mut working = raw_html_or_text.to_string();

    if let Some(rx) = framing_regexes() {
        working = rx.comments.replace_all(&working, " ").into_owned();
        for block_rx in &rx.dangerous_blocks {
            working = block_rx.replace_all(&working, " ").into_owned();
        }
        working = strip_hidden_html_elements(&working, &rx.hidden_open_tag);
        working = rx.zero_width.replace_all(&working, "").into_owned();
    }

    // Neutralize spoofed delimiters before stripping generic tags so closing tags cannot hide or escape.
    let (pre_escaped, count_pre) = neutralize_spoofed_delimiters(&working);
    working = pre_escaped;

    if let Some(rx) = framing_regexes() {
        working = rx.all_tags.replace_all(&working, "\n").into_owned();
    }

    working = decode_basic_entities(&working);
    // Run neutralization again after entity decoding in case `&lt;/untrusted_tool_output&gt;` decoded to real tags.
    let (post_escaped, count_post) = neutralize_spoofed_delimiters(&working);
    working = post_escaped;

    if let Some(rx) = framing_regexes() {
        working = rx.whitespace.replace_all(&working, " ").into_owned();
    }

    let normalized_lines: Vec<&str> = working
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    let cleaned = normalized_lines.join("\n");
    let (bounded, truncated) = truncate_chars(&cleaned, max_chars);
    let safe_url_attr = clean_url.replace('"', "%22").replace('<', "").replace('>', "");
    let framed_text = format!(
        "<untrusted_tool_output source=\"browser\" url=\"{safe_url_attr}\">\n{bounded}\n</untrusted_tool_output>"
    );

    FramedBrowserContent {
        source_url: clean_url,
        framed_text,
        cleaned_char_count: bounded.chars().count(),
        truncated,
        escaped_spoofed_tags: count_pre + count_post,
    }
}

/// Frames arbitrary untrusted tool output (e.g., MCP responses, SRT subtitles, logs).
pub fn frame_untrusted_tool_output(source: &str, raw_text: &str, max_chars: usize) -> String {
    let safe_source: String = source
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
        .collect();
    let src = if safe_source.is_empty() {
        "tool"
    } else {
        safe_source.as_str()
    };
    let mut cleaned = raw_text.to_string();
    if let Some(rx) = framing_regexes() {
        cleaned = rx.zero_width.replace_all(&cleaned, "").into_owned();
    }
    let (escaped, _) = neutralize_spoofed_delimiters(&cleaned);
    let (bounded, _) = truncate_chars(escaped.trim(), max_chars);
    format!("<untrusted_tool_output source=\"{src}\">\n{bounded}\n</untrusted_tool_output>")
}
