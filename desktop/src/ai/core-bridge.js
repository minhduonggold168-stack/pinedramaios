const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { GREEN_ACTIONS, YELLOW_ACTIONS, hasRedPattern } = require("../main/pc-executor");

const FALLBACK_CONTRACT = Object.freeze({
  schema_version: 2,
  source_devices: ["pc", "mobile"],
  envelope_fields: [
    "schema_version",
    "source_device",
    "action",
    "args",
    "requires_confirm",
    "risk_tier",
    "brain_mode",
    "hw_tier",
    "free_ram_mb",
    "model_version",
    "shadow_mismatch",
  ],
  music_route: {
    platform: "youtube",
    section: "music",
    url: "https://music.youtube.com",
  },
  legacy_remote_actions: [
    "capture_view",
    "remote_pointer",
    "list_recent_thumbnails",
    "fetch_latest_result",
  ],
  legacy_green_actions: [
    "play_pause",
    "seek",
    "set_volume",
    "mute",
    "next_video",
    "toggle_pip",
    "toggle_light_mode",
    "free_memory",
    "get_status",
    "summarize_current",
    "read_aloud",
    "push_to_script",
    "switch_section",
    "search_youtube",
    "open_allowed_url",
    "list_workspace_files",
    "run_edit_recipe",
    "generate_subtitles",
    "detect_video_scenes",
    "make_ken_burns_clip",
    "build_thumbnail_draft",
    "create_thumbnail_candidates",
    "export_contact_sheet",
    "get_job_status",
    "cancel_job",
    "open_gemini_web_with_prompt",
    "prepare_clip_for_gemini",
    "stage_context_for_gemini",
    "replace_segment_with_latest_gemini_clip",
    "capture_view",
    "remote_pointer",
    "list_recent_thumbnails",
    "fetch_latest_result",
  ],
  legacy_yellow_actions: [
    "clear_cache",
    "download_current",
    "close_current_tab",
  ],
  green_actions: [
    "fs_read_file",
    "fs_list_dir",
    "fs_search_code",
    "term_run_safe",
    "sys_health",
    "sys_list_processes",
    "clipboard_read",
    "code_plan",
    "delegate_cloud",
    "clarify",
    "unsupported",
  ],
  yellow_actions: [
    "fs_write_file",
    "fs_patch_file",
    "fs_move_items",
    "term_run_python",
    "term_run_powershell",
    "term_git_action",
    "app_launch",
    "app_close_process",
    "clipboard_write",
  ],
  safe_cmds: [
    "git_status",
    "git_diff",
    "npm_test",
    "ollama_ps",
    "gpu_status",
    "ram_status",
    "python_check",
  ],
  git_ops: [
    "add",
    "commit",
    "checkout",
    "restore",
  ],
  allowed_apps: [
    "vscode",
    "explorer",
    "terminal",
    "unity",
    "notepad",
  ],
  cloud_targets: [
    "gemini_web",
    "claude_code",
  ],
  red_pattern_sources: [
    "\\b(?:format|diskpart|regedit|bcdedit|sfc)\\b",
    "\\bsystem32\\b",
    "\\b(?:shut\\s?down|restart-computer)\\b",
    "\\b(?:invoke-expression|iex)\\s*\\(",
    "remove-item\\b[^\\n]*-recurse[^\\n]*(?:[a-z]:\\\\(?:\\s|$|\"|')|windows)",
    "\\brm\\s+-rf\\s+/(?:\\s|$|\\*)",
    "(?:^|[\\\\/\\s])\\.env\\b|\\bid_rsa\\b",
  ],
  security_policy: {
    require_auth_for_remote: true,
    block_red_on_cloud_and_pc: true,
    force_confirm_yellow_on_remote: true,
    auto_backup_suffix: ".bak_8b",
  },
});

const ROUTER_JSON_SCHEMA = Object.freeze({
  type: "object",
  required: ["action", "args", "requires_confirm"],
  additionalProperties: false,
  properties: {
    action: { type: "string" },
    args: { type: "object" },
    requires_confirm: { type: "boolean" },
  },
});

function loadSyncContract() {
  try {
    const p = path.resolve(__dirname, "..", "..", "..", "shared", "sync-contract.json");
    if (fs.existsSync(p)) {
      const parsed = JSON.parse(fs.readFileSync(p, "utf8"));
      if (parsed && typeof parsed === "object") return parsed;
    }
  } catch {
    // Fallback cleanly in packaged builds
  }
  return FALLBACK_CONTRACT;
}

const SYNC_CONTRACT = loadSyncContract();
const LEGACY_YELLOW_SET = new Set(SYNC_CONTRACT.legacy_yellow_actions || FALLBACK_CONTRACT.legacy_yellow_actions);
const CONTRACT_YELLOW_SET = new Set([...YELLOW_ACTIONS, ...LEGACY_YELLOW_SET]);

function sortRecursive(value) {
  if (Array.isArray(value)) {
    return value.map((item) => sortRecursive(item));
  }
  if (value && typeof value === "object") {
    const sorted = {};
    for (const key of Object.keys(value).sort()) {
      sorted[key] = sortRecursive(value[key]);
    }
    return sorted;
  }
  return value;
}

// Preserves raw UTF-8 characters (Vietnamese diacritics & emojis) without \uXXXX escaping
function canonicalizeDecision(obj) {
  const normalized = sortRecursive(obj || {});
  return JSON.stringify(normalized);
}

function sha256Utf8(text) {
  return crypto.createHash("sha256").update(Buffer.from(String(text || ""), "utf8")).digest("hex");
}

function classifyRiskTier(action) {
  if (CONTRACT_YELLOW_SET.has(action)) return "yellow";
  return "green";
}

function normalizeEnvelope(raw = {}, defaults = {}) {
  const action = String(raw.action || "clarify");
  const args = raw.args && typeof raw.args === "object" && !Array.isArray(raw.args) ? raw.args : {};
  const sourceDevice = raw.source_device === "mobile" || defaults.sourceDevice === "mobile" ? "mobile" : "pc";
  const schemaVersion = Number(raw.schema_version || defaults.schemaVersion || SYNC_CONTRACT.schema_version || 2);
  const riskTier = raw.risk_tier || defaults.riskTier || classifyRiskTier(action);
  const requiresConfirm =
    action === "unsupported"
      ? false
      : CONTRACT_YELLOW_SET.has(action)
        ? true
        : Boolean(raw.requires_confirm);

  return {
    schema_version: Number.isFinite(schemaVersion) && schemaVersion > 0 ? schemaVersion : 2,
    source_device: sourceDevice,
    action,
    args,
    requires_confirm: requiresConfirm,
    risk_tier: riskTier,
    brain_mode: raw.brain_mode || defaults.brainMode || "ROUTER_JSON",
    hw_tier: raw.hw_tier || defaults.hwTier || "cloud_only",
    free_ram_mb: raw.free_ram_mb ?? defaults.freeRamMb ?? null,
    model_version: raw.model_version || defaults.modelVersion || "none",
    shadow_mismatch: raw.shadow_mismatch ?? defaults.shadowMismatch ?? null,
  };
}

function serializeArgsForRedCheck(args) {
  if (!args || typeof args !== "object") return "";
  try {
    return JSON.stringify(args);
  } catch {
    return "";
  }
}

function enforceContractSecurity(envelope, { userText = "" } = {}) {
  const env = normalizeEnvelope(envelope);
  const argsBlob = serializeArgsForRedCheck(env.args);
  if (env.action === "unsupported" || hasRedPattern(argsBlob) || (hasRedPattern(userText) && env.action !== "clarify")) {
    return {
      ...env,
      action: "unsupported",
      args: {
        reason:
          env.action === "unsupported" && env.args?.reason
            ? env.args.reason
            : "Yêu cầu bị chặn cứng vì chạm tới đường dẫn bí mật hoặc lệnh hệ thống nguy hiểm.",
      },
      requires_confirm: false,
      risk_tier: "red",
    };
  }
  if (CONTRACT_YELLOW_SET.has(env.action)) {
    return {
      ...env,
      requires_confirm: true,
      risk_tier: "yellow",
    };
  }
  if (GREEN_ACTIONS.has(env.action) && env.risk_tier === "red") {
    return { ...env, requires_confirm: false, risk_tier: "green" };
  }
  return env;
}

// 1-LLM-call Shadow Traffic: deterministically re-validates raw output without a 2nd LLM call
function runShadowTrafficCheck(primaryDecision, userText = "", { sourceDevice = "pc" } = {}) {
  const raw = primaryDecision && typeof primaryDecision === "object" ? primaryDecision : {};
  const rawAction = String(raw.action || "clarify");
  const rawArgs = raw.args && typeof raw.args === "object" && !Array.isArray(raw.args) ? raw.args : {};
  const rawConfirm = Boolean(raw.requires_confirm);
  const shadowEnv = enforceContractSecurity(normalizeEnvelope(raw, { sourceDevice }), { userText });
  const primaryCanonical = canonicalizeDecision({
    action: rawAction,
    args: rawArgs,
    requires_confirm: rawConfirm,
  });
  const shadowCanonical = canonicalizeDecision({
    action: shadowEnv.action,
    args: shadowEnv.args,
    requires_confirm: shadowEnv.requires_confirm,
  });
  if (primaryCanonical === shadowCanonical) {
    return null;
  }
  let reason = "canonical_mismatch";
  if (rawAction !== shadowEnv.action) reason = `action_override:${shadowEnv.action}`;
  else if (rawConfirm !== shadowEnv.requires_confirm) reason = "confirm_flag_enforced";
  return {
    reason,
    primary_hash: sha256Utf8(primaryCanonical).slice(0, 16),
    shadow_hash: sha256Utf8(shadowCanonical).slice(0, 16),
  };
}

function normalizeTrackedPath(rawPath, platform = process.platform) {
  const s = String(rawPath || "").trim();
  if (!s) return "";
  if (platform === "win32") {
    return path.win32.resolve(s.replace(/\//g, "\\")).toLowerCase();
  }
  return path.posix.resolve(s.replace(/\\/g, "/"));
}

// Guardrail 1 (read_before_edit): downgrade hallucinated fs_patch_file to fs_read_file
// unless old_text literally appears in userText OR path was already read in current session.
function enforceReadBeforeEdit(decision, userText = "", readFiles = null, platform = process.platform) {
  if (!decision || typeof decision !== "object" || decision.action !== "fs_patch_file") {
    return { decision, downgraded: false, reason: null };
  }
  const args = decision.args && typeof decision.args === "object" ? decision.args : {};
  const targetPath = String(args.path || "").trim();
  const oldText = String(args.old_text || "").trim();
  const promptText = String(userText || "");
  if (!targetPath) {
    return { decision, downgraded: false, reason: null };
  }

  const oldTextInPrompt = oldText.length > 0 && promptText.includes(oldText);
  const normTarget = normalizeTrackedPath(targetPath, platform);
  let alreadyRead = false;
  if (readFiles instanceof Set) {
    alreadyRead = readFiles.has(normTarget);
  } else if (Array.isArray(readFiles)) {
    alreadyRead = readFiles.some((p) => normalizeTrackedPath(p, platform) === normTarget);
  }

  if (oldTextInPrompt || alreadyRead) {
    return { decision, downgraded: false, reason: null };
  }
  return {
    decision: {
      action: "fs_read_file",
      args: { path: targetPath },
      requires_confirm: false,
    },
    downgraded: true,
    reason: "read_before_edit",
  };
}

function getCorePipeEndpoint(env = process.env) {
  return String(env.PINEPLAY_CORE_PIPE || "").trim();
}

module.exports = {
  FALLBACK_CONTRACT,
  ROUTER_JSON_SCHEMA,
  SYNC_CONTRACT,
  CONTRACT_YELLOW_SET,
  loadSyncContract,
  canonicalizeDecision,
  sha256Utf8,
  classifyRiskTier,
  normalizeEnvelope,
  enforceContractSecurity,
  normalizeTrackedPath,
  enforceReadBeforeEdit,
  runShadowTrafficCheck,
  getCorePipeEndpoint,
};
