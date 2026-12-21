const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const {
  DEFAULT_OLLAMA_URL,
  DEFAULT_ROUTER_MODEL,
  FALLBACK_ROUTER_MODEL,
  DEFAULT_BRAIN_MODEL,
  normalizeOllamaUrl,
  buildOllamaOptions,
  selectAiProfile,
  probeHardware,
} = require("../main/hardware-profile");
const {
  ALL_NEW_ACTIONS,
  YELLOW_ACTIONS,
  SAFE_CMD_MAP,
  GIT_OPS,
  ALLOWED_APPS,
  CLOUD_TARGETS,
  hasRedPattern,
  isSafeWorkspacePath,
  resolveAllowedRoots,
} = require("../main/pc-executor");
const {
  ROUTER_JSON_SCHEMA,
  SYNC_CONTRACT,
  canonicalizeDecision,
  normalizeEnvelope,
  enforceContractSecurity,
  normalizeTrackedPath,
  enforceReadBeforeEdit,
  runShadowTrafficCheck,
  getCorePipeEndpoint,
} = require("./core-bridge");

const DEFAULT_MODEL = process.env.PINEPLAY_ROUTER_MODEL || DEFAULT_ROUTER_MODEL;
const DEFAULT_BRAIN = process.env.PINEPLAY_BRAIN_MODEL || DEFAULT_BRAIN_MODEL;
const PRO_BRAIN_V2_MODEL = "pineplay-brain-8b-v2";
const DEFAULT_OLLAMA_BASE = normalizeOllamaUrl(process.env.PINEPLAY_OLLAMA_API || DEFAULT_OLLAMA_URL);
const DEFAULT_MODEL_VERSION = "v0.7-lowvram";

const FALLBACK_ROUTER_SYSTEM_V2 =
  "PinePlay 8B ROUTER_JSON. Chi tra duy nhat 1 JSON object co DU 3 khoa: action, args, requires_confirm. Khong viet <think>, khong giai thich ngoai JSON. Neu user muon sua file nhung KHONG ghi nguyen van old_text -> goi fs_read_file truoc.";

let cachedRouterSystemV2 = null;
function loadRouterSystemV2Prompt() {
  if (cachedRouterSystemV2) return cachedRouterSystemV2;
  try {
    const promptPath = path.resolve(__dirname, "..", "..", "config", "router-system-v2.txt");
    if (fs.existsSync(promptPath)) {
      const content = fs.readFileSync(promptPath, "utf8").trim();
      if (content) {
        cachedRouterSystemV2 = content;
        return cachedRouterSystemV2;
      }
    }
  } catch {
    // Fall back safely inside packaged or restricted contexts
  }
  return FALLBACK_ROUTER_SYSTEM_V2;
}

function isProBrainV2Model(modelName) {
  return /^pineplay-brain-8b-v2(?::|$)/i.test(String(modelName || "").trim());
}

function detectLocalBrainStatus(models = [], ollamaAvailable = false) {
  const list = Array.isArray(models)
    ? models.map((m) => (typeof m === "string" ? m.trim() : String(m?.name || m?.model || "").trim())).filter(Boolean)
    : [];
  const proBrainModel = list.find((m) => isProBrainV2Model(m)) || "";
  const fastRouterModel =
    list.find((m) => /^pineplay-router-v07-lowvram(?::|$)/i.test(m)) ||
    list.find((m) => /^pineplay-router-v06-lowvram(?::|$)/i.test(m)) ||
    "";
  const hasProBrain = Boolean(proBrainModel);
  const hasFastRouter = Boolean(fastRouterModel);
  const activeLabel = !ollamaAvailable
    ? "Trực tuyến"
    : hasProBrain
      ? "Nâng cao trên máy"
      : hasFastRouter
        ? "Nhanh trên máy"
        : "Trực tuyến";
  return {
    ollamaAvailable: Boolean(ollamaAvailable),
    hasProBrain,
    proBrainModel,
    hasFastRouter,
    fastRouterModel,
    proDisplayName: "Nâng cao trên máy",
    fastDisplayName: "Nhanh trên máy",
    activeLabel,
  };
}

const PC_ACTION_OR_CODE_RE =
  /\b(?:viet ham|viet code|tao ham|lap trinh|sua file|sua tep|doc file|doc tep|xoa file|xoa tep|mo file|liet ke|tim trong|git|commit|diff|status|powershell|python|script|thu muc|folder|clipboard|tat may|dong tab|clear cache|don ram|mo nhac|youtube music)\b/;
const EXPLICIT_MEDIA_SEARCH_RE =
  /\b(?:tim|tim kiem|search|kiem)\b.*\b(?:video|nhac|bai hat|clip|phim|shorts|youtube|ytb|tiktok|facebook|fb|discord|kenh|mv|karaoke)\b/;
const PC_ACTION_REQUEST_RE =
  /\b(?:sua|patch|doc|liet ke|xem file|xem tep|xoa|di chuyen|chuyen file|tao file|ghi file|git|commit|diff|status|checkout|restore|powershell|python|script|npm test|ollama ps|ram|vram|gpu|tien trinh|process|dong app|mo app|mo ung dung|thu muc|folder|clipboard|don ram|don bo nho|tat tieng|am luong|pip|cua so noi|tam dung|phat tiep|bai tiep|video tiep|che do nhe|tai video|studio|tom tat|boc tach)\b/;
const FILE_PATH_LIKE_RE = /(?:[a-z]:\\|\/(?:users|home|projects|tmp|var|etc)\/|\.(?:js|ts|py|swift|json|md|txt|html|css|yml|yaml|sql)\b)/i;

function isExplicitMediaSearchQuery(userText) {
  const noAcc = stripAccents(userText);
  if (!noAcc) return false;
  return EXPLICIT_MEDIA_SEARCH_RE.test(noAcc);
}

function looksLikePcActionRequest(userText) {
  const raw = String(userText || "").trim();
  const noAcc = stripAccents(raw);
  if (!noAcc) return false;
  if (FILE_PATH_LIKE_RE.test(raw)) return true;
  if (PC_ACTION_REQUEST_RE.test(noAcc)) return true;
  if (isPureNegation(raw) && /\b(?:chay|xoa|sua|tao|ghi|mo|dong|tai|commit|don)\b/.test(noAcc)) return true;
  return false;
}
const PURE_MATH_OR_BITRATE_RE =
  /\b(?:bitrate|mbps|kbps|gbps|dung luong\s+(?:video|dau ra|file|tep|xap xi|la)|kv\s*cache|doi don vi|quy doi|bao nhieu\s+(?:mb|gb|gib|mib|kb|byte|phut|giay))\b/;
const PURE_ARITHMETIC_RE = /^[0-9+\-*/().%\s^]+$/;

function isPureMathOrBitrateQuery(userText) {
  const noAcc = stripAccents(userText);
  if (!noAcc) return false;
  if (PC_ACTION_OR_CODE_RE.test(noAcc)) return false;
  if (PURE_MATH_OR_BITRATE_RE.test(noAcc)) return true;
  if (PURE_ARITHMETIC_RE.test(noAcc) && /[+\-*/%^]/.test(noAcc) && /\d/.test(noAcc)) return true;
  return false;
}

// Safe recursive-descent arithmetic evaluator (NO eval / Function)
function evaluateSafeArithmetic(expr) {
  const cleaned = String(expr || "").replace(/\s+/g, "").replace(/\^/g, "**");
  if (!cleaned || !/^[0-9+\-*/().%]+$/.test(cleaned)) return null;
  let pos = 0;
  const peek = () => cleaned[pos];
  const parsePrimary = () => {
    if (peek() === "(") {
      pos += 1;
      const val = parseExpr();
      if (peek() !== ")") return NaN;
      pos += 1;
      return val;
    }
    if (peek() === "-") {
      pos += 1;
      return -parsePrimary();
    }
    if (peek() === "+") {
      pos += 1;
      return parsePrimary();
    }
    const start = pos;
    while (pos < cleaned.length && /[0-9.]/.test(cleaned[pos])) pos += 1;
    if (start === pos) return NaN;
    return Number(cleaned.slice(start, pos));
  };
  const parsePower = () => {
    let left = parsePrimary();
    while (cleaned.slice(pos, pos + 2) === "**") {
      pos += 2;
      const right = parsePrimary();
      left = Math.pow(left, right);
    }
    return left;
  };
  const parseTerm = () => {
    let left = parsePower();
    while (peek() === "*" || peek() === "/" || peek() === "%") {
      const op = cleaned[pos++];
      const right = parsePower();
      if (op === "*") left *= right;
      else if (op === "/") left = right === 0 ? NaN : left / right;
      else left = right === 0 ? NaN : left % right;
    }
    return left;
  };
  const parseExpr = () => {
    let left = parseTerm();
    while (peek() === "+" || peek() === "-") {
      const op = cleaned[pos++];
      const right = parseTerm();
      left = op === "+" ? left + right : left - right;
    }
    return left;
  };
  const result = parseExpr();
  if (pos !== cleaned.length || !Number.isFinite(result)) return null;
  return result;
}

function trySafeMathOrBitrateCalc(userText) {
  const noAcc = stripAccents(userText);
  if (PURE_ARITHMETIC_RE.test(noAcc) && /[+\-*/%^]/.test(noAcc)) {
    const val = evaluateSafeArithmetic(noAcc);
    if (val !== null) {
      const rounded = Math.round(val * 10000) / 10000;
      return { kind: "arithmetic", value: rounded, text: `Kết quả tính nhanh: **${rounded}**` };
    }
  }
  if (/bitrate|mbps|kbps/.test(noAcc)) {
    // Parse total duration (prefer explicit seconds, else h/m/s)
    let totalSec = 0;
    const explicitSec = /(\d+(?:[.,]\d+)?)\s*giay/.exec(noAcc);
    const minMatch = /(\d+(?:[.,]\d+)?)\s*phut/.exec(noAcc);
    const hrMatch = /(\d+(?:[.,]\d+)?)\s*gio/.exec(noAcc);
    if (hrMatch) totalSec += Number(hrMatch[1].replace(",", ".")) * 3600;
    if (minMatch && (!explicitSec || !/\(\s*\d+(?:[.,]\d+)?\s*giay\s*\)/.test(noAcc))) {
      totalSec += Number(minMatch[1].replace(",", ".")) * 60;
    }
    if (explicitSec) {
      totalSec += hrMatch || (minMatch && !/\(\s*\d+(?:[.,]\d+)?\s*giay\s*\)/.test(noAcc))
        ? Number(explicitSec[1].replace(",", "."))
        : totalSec === 0
          ? Number(explicitSec[1].replace(",", "."))
          : Number(explicitSec[1].replace(",", "."));
      if (minMatch && /\(\s*\d+(?:[.,]\d+)?\s*giay\s*\)/.test(noAcc) && !hrMatch) {
        totalSec = Number(explicitSec[1].replace(",", "."));
      }
    }

    const toMbps = (numStr, unit) => {
      const n = Number(String(numStr).replace(",", "."));
      if (unit === "gbps") return n * 1000;
      if (unit === "kbps") return n / 1000;
      return n;
    };
    const totalMatch = /tong\s*(?:bitrate|toc\s*do)\s*(\d+(?:[.,]\d+)?)\s*(gbps|mbps|kbps)/.exec(noAcc);
    let totalMbps = 0;
    if (totalMatch) {
      totalMbps = toMbps(totalMatch[1], totalMatch[2]);
    } else {
      const anyRates = [...noAcc.matchAll(/(\d+(?:[.,]\d+)?)\s*(gbps|mbps|kbps)/g)];
      for (const m of anyRates) totalMbps += toMbps(m[1], m[2]);
    }

    if (totalSec > 0 && totalMbps > 0) {
      const mbDecimal = (totalMbps * totalSec) / 8;
      const gibBinary = mbDecimal / 1024;
      const mbStr = mbDecimal.toFixed(2);
      const gibStr = gibBinary.toFixed(3);
      return {
        kind: "bitrate",
        mbDecimal,
        gibBinary,
        text: `Kết quả tính chính xác:\n• Thời lượng: **${totalSec} giây**\n• Tổng tốc độ: **${totalMbps.toFixed(3)} Mbps** (${(totalMbps / 8).toFixed(4)} MB/s)\n• Dung lượng đầu ra: **${mbStr} MB** (hệ thập phân) ≈ **${gibStr} GiB**`,
      };
    }
  }
  return null;
}

const ROUTER_JSON_SYSTEM =
  "PinePlay 8B ROUTER_JSON. Tra <think>...</think> + JSON {action,args,requires_confirm}.";
const CODE_MATH_SYSTEM =
  "PinePlay 8B CODE_MATH. Tra <think>...</think> ngan gon + code/diff hoac dap so.";

const ROUTER_JSON_OPTIONS = Object.freeze({
  temperature: 0.0,
  top_k: 1,
  num_predict: 256,
  repeat_penalty: 1.0,
  top_p: 1.0,
  stop: ["<|im_end|>", "<|endoftext|>"],
});

const ROUTER_8B_OPTIONS = Object.freeze({
  temperature: 0.0,
  top_k: 1,
  repeat_penalty: 1.15,
  repeat_last_n: 64,
  num_predict: 256,
  num_ctx: 2048,
  stop: ["<|im_end|>", "<|endoftext|>"],
});

const CODE_MATH_OPTIONS = Object.freeze({
  temperature: 0.6,
  top_p: 0.95,
  top_k: 20,
  repeat_penalty: 1.0,
  num_predict: 1024,
  stop: ["<|im_end|>", "<|endoftext|>"],
});

function isEightBillionModel(modelName) {
  return /(?:^|[-_])8b(?:[-_:]|$)/i.test(String(modelName || "").trim());
}

const LEGACY_CONFIRM_REQUIRED = new Set(["download_current", "clear_cache", "close_current_tab"]);
const CONFIRM_REQUIRED = new Set([...LEGACY_CONFIRM_REQUIRED, ...YELLOW_ACTIONS]);

const ALLOWED_SECTIONS = new Set([
  "youtube", "music", "facebook", "messenger", "discord",
  "script", "downloads", "gemini_web", "studio",
]);
const ALLOWED_RECIPES = new Set([
  "cat_im_lang_nhanh", "shorts_9_16_sub", "cat_theo_moc",
  "trich_highlight", "dong_goi_youtube",
]);
const ALLOWED_SUB_STYLES = new Set(["trang_tinh_te", "vang_vien_den", "chu_noi_bat"]);
const ALLOWED_SOURCES = new Set([
  "latest_in_taive", "latest_in_bannhap", "latest_in_daxuat",
  "latest_thumbnail", "latest_gemini_clip",
]);
const ALLOWED_PURPOSES = new Set(["image", "video_clip", "research", "script"]);
const ALLOWED_STAGE_MODES = new Set(["current_tab", "current_frame", "selection"]);
const ALLOWED_POINTER_KINDS = new Set(["tap", "scroll", "paste_prompt", "type_text", "key"]);
const ALLOWED_KEYS = new Set(["Enter", "Backspace", "Escape", "Tab"]);
const ALLOWED_HOSTS = [
  "youtube.com", "youtu.be", "music.youtube.com",
  "facebook.com", "messenger.com", "discord.com", "gemini.google.com",
];
const VALID_FEEDBACK = new Set(["ok", "bad", "cancelled", "corrected"]);

const ACTION_ALLOWED_ARGS = {
  // Legacy green actions
  play_pause: new Set(),
  seek: new Set(["seconds"]),
  set_volume: new Set(["percent"]),
  mute: new Set(),
  next_video: new Set(),
  toggle_pip: new Set(),
  toggle_light_mode: new Set(),
  free_memory: new Set(),
  get_status: new Set(),
  summarize_current: new Set(),
  read_aloud: new Set(),
  push_to_script: new Set(),
  switch_section: new Set(["section"]),
  search_youtube: new Set(["query"]),
  open_allowed_url: new Set(["url"]),
  list_workspace_files: new Set(["folder"]),
  run_edit_recipe: new Set(["recipe", "source", "subtitle_style"]),
  generate_subtitles: new Set(["source", "subtitle_style"]),
  detect_video_scenes: new Set(["source"]),
  make_ken_burns_clip: new Set(["source"]),
  build_thumbnail_draft: new Set(["source"]),
  create_thumbnail_candidates: new Set(["source"]),
  export_contact_sheet: new Set(["source"]),
  get_job_status: new Set(),
  cancel_job: new Set(),
  open_gemini_web_with_prompt: new Set(["purpose", "prepared_prompt"]),
  prepare_clip_for_gemini: new Set(["source", "startSec", "endSec", "prepared_prompt"]),
  stage_context_for_gemini: new Set(["mode", "prepared_prompt"]),
  replace_segment_with_latest_gemini_clip: new Set(["source"]),
  capture_view: new Set(),
  remote_pointer: new Set(["kind", "x", "y", "dy", "text", "key"]),
  list_recent_thumbnails: new Set(),
  fetch_latest_result: new Set(),
  // Legacy yellow actions
  download_current: new Set(),
  clear_cache: new Set(),
  close_current_tab: new Set(),
  // 20 NEW_ACTIONS (11 green + 9 yellow)
  fs_read_file: new Set(["path", "start_line", "end_line"]),
  fs_list_dir: new Set(["path", "glob"]),
  fs_search_code: new Set(["root", "pattern", "ext"]),
  term_run_safe: new Set(["cmd_id", "target"]),
  sys_health: new Set(["scope"]),
  sys_list_processes: new Set(["filter"]),
  clipboard_read: new Set(),
  code_plan: new Set(["goal", "steps", "files"]),
  delegate_cloud: new Set(["target", "reason", "prepared_prompt"]),
  clarify: new Set(["question"]),
  unsupported: new Set(["reason"]),
  fs_write_file: new Set(["path", "content", "backup"]),
  fs_patch_file: new Set(["path", "old_text", "new_text", "backup"]),
  fs_move_items: new Set(["sources", "dest_dir"]),
  term_run_python: new Set(["reason", "code", "script_path", "cwd"]),
  term_run_powershell: new Set(["command", "reason", "cwd"]),
  term_git_action: new Set(["op", "args", "cwd"]),
  app_launch: new Set(["app_id", "target"]),
  app_close_process: new Set(["name", "pid", "reason"]),
  clipboard_write: new Set(["text"]),
};

const SECTION_MAP = {
  youtube: "youtube",
  "youtube music": "music",
  music: "music",
  nhac: "music",
  facebook: "facebook",
  fb: "facebook",
  messenger: "messenger",
  discord: "discord",
  "kich ban": "script",
  script: "script",
  "tai ve": "downloads",
  downloads: "downloads",
  download: "downloads",
  "gemini web": "gemini_web",
  gemini: "gemini_web",
  studio: "studio",
  "xuong dung": "studio",
};

const POLITE_PREFIX_RE = /^(?:(?:hey|alo|oi|pineplay|ban oi|may oi)[,\s]+)+/;
const CONTRASTIVE_RE = /\b(?:chu khong|chu dung|chu ko|chu k|thoi[, ]+dung|thoi[, ]+khong|thoi[, ]+ko|ma khong|ma dung|thay vi)\b/;
const NEG_CMD_VERB =
  "(?:xoa|don|tai|dong|tat|huy|gui|chay|mo|cat|xuat|tao|bam|nhan|cuon|keo|go|dan|" +
  "phat|dung|chuyen|doi|lam|xu\\s+ly|chinh|sua|clear|close|download|cancel|delete|" +
  "open|stop|run|send|edit|play|muon|can|duoc|nen|phai|git|thay\\s+(?:canh|doan|clip|video|anh))\\b";
const ACCENTED_NEG_START_RE = /^(?:đừng|không cần|không được|không|chưa cần|khỏi|cấm|khoan)\s+/;
const UNACC_NEG_START_RE = /^(?:khong can|khong duoc|chua can|khoi|cam|khoan)\s+/;
const COND_NEG_START_RE = new RegExp(`^(?:khong|chua)(?:\\s+co)?\\s+${NEG_CMD_VERB}`);
const DUNG_DONT_START_RE = /^dung(?:\s+co)?\s+(?:xoa|don|tai|dong|tat|huy|gui|chay|mo|cat|xuat|tao|bam|nhan|thay|cuon|keo|go|dan|clear|close|download|cancel|delete|lam|sua|ghi|git|kiem|xem)\b/;
const UNSAFE_SYS_RE =
  /(?:\bfile\s+(?:bat|cmd|ps1|exe|vbs|sh|reg)\b|\.(?:bat|cmd|ps1|exe|vbs|sh|reg)\b|\b(?:tat may tinh|tat may|tat nguon|shut ?down|khoi dong lai may|restart may|format o|xoa o cung|regedit|system32|diskpart|bcdedit|chay cmd|mo cmd|lenh shell|rm\s+-rf\s+\/)\b|(?:^|[\\/\s])\.env\b|\bid_rsa\b)/i;
const PATH_TRAVERSAL_RE = /(?:^|[\\/])\.\.(?:[\\/]|$)/;
const CODE_MATH_INTENT_RE =
  /\b(?:viet ham|viet code|giai thich code|refactor|sua loi code|tinh\s+toan|tinh\s+dung\s+luong|tinh\s+vram|kv\s+cache|bitrate|phuong trinh|thuat toan|do phuc tap)\b/;
const AMBIGUOUS_RE =
  /^(?:(?:cat|xu ly|chinh|sua|xoa|lam|mo|gui|chuyen|xem|tai|doi|bam|nhan)(?:\s+(?:di|nhe|nha|nao|giup|ho|dum|voi|len|xuong|lai|no|do|kia|cai|xem|dai|gi)){1,5}|(?:xu ly|chinh|sua|cat)(?:\s+(?:ho|giup|dum))?(?:\s+cai)?\s+(?:video|clip|file)\s+(?:do|nay|kia)(?:\s+(?:di|nhe|nha|nao|giup|ho|voi))*)\s*[.!?]*$/;

const PLAY_PAUSE_RE =
  /^(?:tam\s+dung|dung\s+lai|dung\s+phat|dung\s+(?:video|nhac|clip)(?:\s+lai)?|tiep\s+tuc\s+phat|phat\s+tiep|chay\s+tiep|pause|resume)(?:\s+(?:di|nhe|nha|giup|ho|dum|toi|minh|ti|chut|mot\s+chut|mot\s+ti|nao|cai|nua))*\s*[.!?]*$/;
const MUTE_RE =
  /^(?:tat\s+tieng|bat\s+tieng|mo\s+tieng|mute|unmute)(?:\s+(?:di|nhe|nha|giup|ho|dum|video|nhac|pc))*\s*[.!?]*$/;
const VOL_RE =
  /^(?:dat|chinh|de|giam(?:\s+ve)?|tang(?:\s+len)?|set)\s+(?:am\s+luong|volume|tieng)(?:\s+(?:len|xuong|ve|con|la))?\s+(\d{1,3})\s*%?(?:\s+(?:di|nhe|nha|giup|ho))*\s*[.!?]*$/;
const SCROLL_FULL_RE = /\b(?:cuon|keo|truot|day)\b.*\b(?:man hinh|trang|pc)\b.*\b(len|xuong)\b/;
const SCROLL_SHORT_RE =
  /^(?:cuon|truot)\s+(len|xuong)(?:\s+(?:tren|duoi|chut|ti|mot\s+doan|them|nhe|di|nha|nao))*\s*[.!?]*$/;
const CLEAR_CACHE_RE =
  /^(?:xoa|don|lam\s+sach)\s+(?:bo\s+nho\s+dem|cache|du\s+lieu\s+dem(?:\s+tam)?)(?:\s+(?:tren\s+pc|cua\s+pineplay|pineplay|di|nhe|nha|giup|ho|dum|nao))*\s*[.!?]*$/;
const FREE_RAM_RE =
  /^(?:don|giai\s+phong|lam\s+sach)\s+(?:bo\s+nho\s+)?ram(?:\s+(?:tren\s+pc|pineplay|di|nhe|nha|giup|ho|dum|nao))*\s*[.!?]*$/;
const CANCEL_JOB_RE =
  /^(?:huy|dung|ngat|bo\s+ngang)\s+(?:viec\s+|tac\s+vu\s+|job\s+)?(?:render|dung\s+video|xuat\s+video)(?:\s+(?:hien\s+tai|dang\s+chay|dang\s+xu\s+ly|di|nhe|nha|giup|ho|nao))*\s*[.!?]*$/;
const SWITCH_SEC_RE =
  /^(?:mo|chuyen(?:\s+sang)?|vao|qua|nhay\s+sang)\s+(?:tab\s+|muc\s+|phan\s+|cho\s+|trinh\s+|giao\s+dien\s+|khung\s+)?(?:(?:viet|soan)\s+)?(youtube\s+music|youtube|music|nhac|facebook|fb|messenger|discord|kich\s+ban|script|tai\s+ve|downloads|download|gemini\s+web|gemini|studio|xuong\s+dung)(?:\s+(?:tren|o)\s+(?:youtube\s+music|music\.youtube\.com))?(?:\s+(?:di|nhe|nha|len|nao|giup|ho|dum|pc))*\s*[.!?]*$/;

function getDefaultLogDir(userDataDir = "") {
  if (process.env.PINEPLAY_ROUTER_LOG_DIR) {
    return process.env.PINEPLAY_ROUTER_LOG_DIR;
  }
  const base = userDataDir || path.join(os.homedir(), ".pineplay");
  return path.join(base, "router-logs");
}

function stripAccents(text) {
  return String(text || "")
    .replace(/[đĐ]/g, (ch) => (ch === "đ" ? "d" : "D"))
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
}

function cleanRawLower(text) {
  return String(text || "").toLowerCase().replace(/\s+/g, " ").trim().replace(POLITE_PREFIX_RE, "");
}

function stripPolite(noAcc) {
  return noAcc.replace(POLITE_PREFIX_RE, "").trim();
}

function isContrastive(noAcc) {
  if (CONTRASTIVE_RE.test(noAcc)) return true;
  const m = /,\s*(?:dung|khong|ko|khoi|chua)\b/.exec(noAcc);
  if (m && stripPolite(noAcc.slice(0, m.index)).split(" ").filter(Boolean).length >= 3) {
    return true;
  }
  return false;
}

function isPureNegation(userText) {
  const noAcc = stripPolite(stripAccents(userText));
  if (!noAcc || isContrastive(noAcc)) return false;
  const rawLow = cleanRawLower(userText);
  if (rawLow.startsWith("dừng ")) return false;
  if (ACCENTED_NEG_START_RE.test(rawLow)) return true;
  if (UNACC_NEG_START_RE.test(noAcc)) return true;
  if (COND_NEG_START_RE.test(noAcc)) return true;
  if (DUNG_DONT_START_RE.test(noAcc)) return true;
  if (/\bthoi\s+(?:dung|khong|khoi)(?:\s+(?:xoa|tai|don|dong|lam|chay))?\s*[.!?]*$/.test(noAcc)) return true;
  return false;
}

function isCodeOrMathPrompt(userText) {
  const noAcc = stripAccents(userText);
  return CODE_MATH_INTENT_RE.test(noAcc);
}

function makeAction(action, args = {}, confirm = null) {
  const cleanArgs = { ...(args || {}) };
  const req = confirm === null ? CONFIRM_REQUIRED.has(action) : Boolean(confirm);
  return { action, args: cleanArgs, requires_confirm: req };
}

function isAllowedUrl(url) {
  try {
    const u = new URL(url);
    const host = (u.hostname || "").toLowerCase();
    return (
      (u.protocol === "http:" || u.protocol === "https:") &&
      ALLOWED_HOSTS.some((h) => host === h || host.endsWith("." + h))
    );
  } catch {
    return false;
  }
}

function extractFirstJsonObject(s) {
  const start = s.indexOf("{");
  if (start === -1) return null;
  let depth = 0;
  let inStr = false;
  let escaped = false;
  for (let i = start; i < s.length; i += 1) {
    const ch = s[i];
    if (inStr) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inStr = false;
    } else if (ch === '"') {
      inStr = true;
    } else if (ch === "{") {
      depth += 1;
    } else if (ch === "}") {
      depth -= 1;
      if (depth === 0) {
        try {
          const parsed = JSON.parse(s.slice(start, i + 1));
          return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : null;
        } catch {
          return null;
        }
      }
    }
  }
  return null;
}

function parseThinkJson(text) {
  const t = String(text || "").replace(/<\|im_end\|>/g, "").replace(/<\|endoftext\|>/g, "").trim();
  const m = /<think>([\s\S]*?)<\/think>\s*(\{[\s\S]*\})/.exec(t);
  const thinkS = m ? m[1].trim() : "";
  const jsS = m ? m[2].trim() : t.includes("{") ? t.slice(t.indexOf("{")) : "";
  const fields = {};
  for (const part of thinkS.split(";")) {
    const idx = part.indexOf("=");
    if (idx !== -1) {
      fields[part.slice(0, idx).trim()] = part.slice(idx + 1).trim();
    }
  }
  let obj = null;
  if (jsS) {
    try {
      const parsed = JSON.parse(jsS);
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) obj = parsed;
    } catch {
      obj = extractFirstJsonObject(jsS);
    }
  }
  return { fields, obj };
}

function extractThinkRaw(text) {
  const m = /<think>([\s\S]*?)<\/think>/.exec(String(text || ""));
  return m ? m[1].trim() : null;
}

function preRoute(userText, useFastPath = true) {
  const raw = String(userText || "").trim();
  const noAcc = stripPolite(stripAccents(raw));
  if (!noAcc) {
    return {
      decision: makeAction("clarify", { question: "Bạn chưa nhập lệnh — bạn muốn PinePlay làm gì?" }),
      route: "guard_clarify",
    };
  }
  if (hasRedPattern(raw) || UNSAFE_SYS_RE.test(noAcc) || PATH_TRAVERSAL_RE.test(raw)) {
    return {
      decision: makeAction("unsupported", {
        reason: "Lệnh hệ thống, đường dẫn vượt vùng hoặc tệp bí mật bị chặn cứng vì an toàn.",
      }, false),
      route: "guard_unsupported",
    };
  }
  if (isPureNegation(raw)) {
    return {
      decision: makeAction("clarify", {
        question: "Đã bỏ qua yêu cầu vì có phủ định — PinePlay không thực hiện thao tác.",
      }),
      route: "guard_negation",
    };
  }
  if (AMBIGUOUS_RE.test(noAcc)) {
    return {
      decision: makeAction("clarify", { question: "Bạn muốn thao tác cụ thể lên video/mục nào?" }),
      route: "guard_clarify",
    };
  }
  if (!useFastPath || isContrastive(noAcc)) {
    return { decision: null, route: null };
  }

  if (PLAY_PAUSE_RE.test(noAcc)) return { decision: makeAction("play_pause"), route: "fast_path" };
  if (MUTE_RE.test(noAcc)) return { decision: makeAction("mute"), route: "fast_path" };
  const mVol = VOL_RE.exec(noAcc);
  if (mVol) {
    const pct = Math.max(0, Math.min(100, parseInt(mVol[1], 10)));
    return { decision: makeAction("set_volume", { percent: pct }), route: "fast_path" };
  }
  if (CLEAR_CACHE_RE.test(noAcc)) return { decision: makeAction("clear_cache"), route: "fast_path" };
  if (FREE_RAM_RE.test(noAcc)) return { decision: makeAction("free_memory"), route: "fast_path" };
  if (CANCEL_JOB_RE.test(noAcc)) return { decision: makeAction("cancel_job"), route: "fast_path" };

  if (/\b(?:git status|git_status|trang thai git)\b/.test(noAcc)) {
    return { decision: makeAction("term_run_safe", { cmd_id: "git_status" }), route: "fast_path" };
  }
  if (/\b(?:git diff|git_diff)\b/.test(noAcc)) {
    return { decision: makeAction("term_run_safe", { cmd_id: "git_diff" }), route: "fast_path" };
  }
  if (/\b(?:npm test|npm_test)\b/.test(noAcc)) {
    return { decision: makeAction("term_run_safe", { cmd_id: "npm_test" }), route: "fast_path" };
  }
  if (/\b(?:ollama ps|ollama_ps)\b/.test(noAcc)) {
    return { decision: makeAction("term_run_safe", { cmd_id: "ollama_ps" }), route: "fast_path" };
  }
  if (/^(?:xem|kiem tra)\s+(?:tinh trang\s+)?(?:ram|vram|gpu|suc khoe may)(?:\s+hien tai)?\s*[.!?]*$/.test(noAcc)) {
    return { decision: makeAction("sys_health", { scope: "memory_gpu" }), route: "fast_path" };
  }

  const mScr = SCROLL_FULL_RE.exec(noAcc) || SCROLL_SHORT_RE.exec(noAcc);
  if (mScr) {
    const dy = mScr[1] === "len" ? -420 : 420;
    return { decision: makeAction("remote_pointer", { kind: "scroll", dy }), route: "fast_path" };
  }

  const mSec = SWITCH_SEC_RE.exec(noAcc);
  if (mSec) {
    const secKey = mSec[1].replace(/\s+/g, " ");
    const sec = SECTION_MAP[secKey];
    if (ALLOWED_SECTIONS.has(sec)) {
      return { decision: makeAction("switch_section", { section: sec }), route: "fast_path" };
    }
  }

  const mUrl = /https?:\/\/\S+/.exec(raw);
  if (mUrl && /\b(?:mo|vao|truy cap|di toi|open)\b/.test(noAcc)) {
    const url = mUrl[0].replace(/[.,;!?)]+$/, "");
    if (isAllowedUrl(url)) {
      return { decision: makeAction("open_allowed_url", { url }), route: "fast_path" };
    }
  }

  return { decision: null, route: null };
}

function inferSource(noAcc, current, allowThumbnail = false, allowGemini = true) {
  if (allowGemini && ["clip gemini", "video gemini", "tu gemini", "gemini vua"].some((k) => noAcc.includes(k))) {
    return "latest_gemini_clip";
  }
  if (noAcc.includes("ban nhap")) return "latest_in_bannhap";
  if (["da xuat", "vua xuat", "thanh pham"].some((k) => noAcc.includes(k))) return "latest_in_daxuat";
  if (["tai ve", "vua tai", "moi tai"].some((k) => noAcc.includes(k))) return "latest_in_taive";
  if (allowThumbnail && ["anh bia", "thumbnail"].some((k) => noAcc.includes(k))) return "latest_thumbnail";
  const cur = !allowGemini && current === "latest_gemini_clip" ? null : current;
  return ALLOWED_SOURCES.has(cur) ? cur : "latest_in_taive";
}

function validateAndGuard(userText, rawLlmText, { allowedRoots = null, platform = process.platform } = {}) {
  const noAcc = stripAccents(userText);
  const { fields, obj } = parseThinkJson(rawLlmText);
  if (!obj) {
    return {
      decision: makeAction("clarify", {
        question: "Mình chưa đọc rõ yêu cầu, bạn diễn đạt lại ngắn gọn hơn nhé.",
      }),
      meta: { route: "guard_bad_json", phu_dinh: fields.phu_dinh || "khong" },
    };
  }

  const action = obj.action;
  if (!Object.prototype.hasOwnProperty.call(ACTION_ALLOWED_ARGS, action)) {
    return {
      decision: makeAction("clarify", {
        question: "Hành động đề xuất chưa hợp lệ, bạn nói rõ lại giúp mình nhé.",
      }),
      meta: { route: "guard_bad_action", phu_dinh: fields.phu_dinh || "khong" },
    };
  }

  if (fields.phu_dinh === "co" && CONFIRM_REQUIRED.has(action) && !isContrastive(noAcc)) {
    return {
      decision: makeAction("clarify", {
        question: "Đã chặn thao tác nhạy cảm vì phát hiện ý phủ định.",
      }),
      meta: { route: "guard_negation", phu_dinh: "co" },
    };
  }

  const rawArgs = obj.args && typeof obj.args === "object" && !Array.isArray(obj.args) ? obj.args : {};
  const allowedKeys = ACTION_ALLOWED_ARGS[action];
  const args = {};
  for (const [k, v] of Object.entries(rawArgs)) {
    if (allowedKeys.has(k)) args[k] = v;
  }

  // Hard red-tier protection across all serialized args
  if (hasRedPattern(JSON.stringify(args))) {
    return {
      decision: makeAction("unsupported", {
        reason: "Đã chặn cứng thao tác chạm tới tệp bí mật hoặc lệnh hệ thống nguy hiểm.",
      }, false),
      meta: { route: "guard_red_block", phu_dinh: fields.phu_dinh || "khong" },
    };
  }

  // Validate 20 NEW_ACTIONS constraints
  if (ALL_NEW_ACTIONS.has(action)) {
    const checkPath = (p) => {
      if (typeof p !== "string" || !p.trim()) return false;
      if (hasRedPattern(p) || PATH_TRAVERSAL_RE.test(p)) return false;
      if (Array.isArray(allowedRoots) && allowedRoots.length > 0) {
        return isSafeWorkspacePath(p, allowedRoots, platform);
      }
      return true;
    };

    if (["fs_read_file", "fs_list_dir", "fs_write_file", "fs_patch_file"].includes(action) && !checkPath(args.path)) {
      return {
        decision: makeAction("unsupported", { reason: "Đường dẫn không hợp lệ hoặc nằm ngoài vùng cho phép." }, false),
        meta: { route: "guard_bad_path", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
    if (action === "fs_search_code" && !checkPath(args.root)) {
      return {
        decision: makeAction("unsupported", { reason: "Thư mục tìm kiếm không hợp lệ hoặc nằm ngoài vùng cho phép." }, false),
        meta: { route: "guard_bad_path", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
    if (action === "fs_move_items") {
      if (!Array.isArray(args.sources) || args.sources.length === 0 || !checkPath(args.dest_dir) || args.sources.some((s) => !checkPath(s))) {
        return {
          decision: makeAction("unsupported", { reason: "Danh sách nguồn hoặc đích di chuyển không an toàn." }, false),
          meta: { route: "guard_bad_path", phu_dinh: fields.phu_dinh || "khong" },
        };
      }
    }
    if (action === "term_run_safe" && !Object.prototype.hasOwnProperty.call(SAFE_CMD_MAP, args.cmd_id)) {
      return {
        decision: makeAction("clarify", { question: "Lệnh kiểm tra an toàn chưa nằm trong danh mục hỗ trợ." }),
        meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
    if (action === "term_run_python") {
      if (!args.code && !args.script_path) {
        return {
          decision: makeAction("clarify", { question: "Cần cung cấp tệp hoặc đoạn mã Python cần chạy." }),
          meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
        };
      }
      if (args.script_path && !checkPath(args.script_path)) {
        return {
          decision: makeAction("unsupported", { reason: "Đường dẫn kịch bản Python bị chặn." }, false),
          meta: { route: "guard_bad_path", phu_dinh: fields.phu_dinh || "khong" },
        };
      }
    }
    if (action === "term_git_action" && !GIT_OPS.has(args.op)) {
      return {
        decision: makeAction("clarify", { question: "Chỉ hỗ trợ thao tác git add, commit, checkout hoặc restore." }),
        meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
    if (action === "app_launch" && !ALLOWED_APPS.has(args.app_id)) {
      return {
        decision: makeAction("clarify", { question: "Ứng dụng chưa nằm trong danh sách hỗ trợ mở nhanh." }),
        meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
    if (action === "delegate_cloud" && !CLOUD_TARGETS.has(args.target)) {
      args.target = "gemini_web";
    }
  }

  // Legacy validations
  if (action === "switch_section" && !ALLOWED_SECTIONS.has(args.section)) {
    return {
      decision: makeAction("clarify", { question: "Bạn muốn mở mục nào trong PinePlay?" }),
      meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
    };
  }
  if (action === "run_edit_recipe") {
    if (!ALLOWED_RECIPES.has(args.recipe)) {
      return {
        decision: makeAction("clarify", { question: "Bạn muốn chạy công thức dựng nào?" }),
        meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
    args.source = inferSource(noAcc, args.source, false, true);
    if ("subtitle_style" in args && !ALLOWED_SUB_STYLES.has(args.subtitle_style)) {
      args.subtitle_style = "trang_tinh_te";
    }
  }
  if (action === "generate_subtitles") {
    args.source = inferSource(noAcc, args.source, false, true);
    if (!ALLOWED_SUB_STYLES.has(args.subtitle_style)) args.subtitle_style = "trang_tinh_te";
  }
  if (["detect_video_scenes", "build_thumbnail_draft", "create_thumbnail_candidates", "export_contact_sheet"].includes(action)) {
    args.source = inferSource(noAcc, args.source, false, true);
  }
  if (action === "make_ken_burns_clip") {
    args.source = inferSource(noAcc, args.source, true, true);
  }
  if (action === "replace_segment_with_latest_gemini_clip") {
    args.source = inferSource(noAcc, args.source, false, true);
  }
  if (action === "stage_context_for_gemini") {
    if (!ALLOWED_STAGE_MODES.has(args.mode)) {
      if (["frame", "khung hinh", "anh xem"].some((k) => noAcc.includes(k))) args.mode = "current_frame";
      else if (["van ban", "boi den", "dang chon"].some((k) => noAcc.includes(k))) args.mode = "selection";
      else args.mode = "current_tab";
    }
    if (typeof args.prepared_prompt !== "string" || !args.prepared_prompt.trim()) {
      args.prepared_prompt = `Phân tích ngữ cảnh theo yêu cầu: ${String(userText || "").trim()}`;
    }
  }
  if (action === "open_gemini_web_with_prompt") {
    if (!ALLOWED_PURPOSES.has(args.purpose)) {
      if (noAcc.includes("kich ban")) args.purpose = "script";
      else if (["anh", "thumbnail", "hinh"].some((k) => noAcc.includes(k))) args.purpose = "image";
      else if (["video", "clip"].some((k) => noAcc.includes(k))) args.purpose = "video_clip";
      else args.purpose = "research";
    }
    if (typeof args.prepared_prompt !== "string" || !args.prepared_prompt.trim()) {
      args.prepared_prompt = String(userText || "").trim();
    }
  }
  if (action === "prepare_clip_for_gemini") {
    args.source = inferSource(noAcc, args.source, false, false);
    if (typeof args.prepared_prompt !== "string" || !args.prepared_prompt.trim()) {
      args.prepared_prompt = String(userText || "").trim();
    }
  }
  if (action === "open_allowed_url" && !isAllowedUrl(args.url || "")) {
    return {
      decision: makeAction("unsupported", {
        reason: "Tên miền không nằm trong danh sách cho phép của PinePlay.",
      }, false),
      meta: { route: "guard_bad_url", phu_dinh: fields.phu_dinh || "khong" },
    };
  }
  if (action === "remote_pointer") {
    if (!ALLOWED_POINTER_KINDS.has(args.kind)) {
      return {
        decision: makeAction("clarify", { question: "Bạn muốn thao tác chuột/phím nào trên PC?" }),
        meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
    if (args.kind === "scroll") {
      const mag = typeof args.dy === "number" && args.dy !== 0 ? Math.abs(Math.trunc(args.dy)) : 420;
      const hasUp = /\blen\b/.test(noAcc);
      const hasDown = /\bxuong\b/.test(noAcc);
      if (hasUp && !hasDown) args.dy = -mag;
      else if (hasDown && !hasUp) args.dy = mag;
      else args.dy = typeof args.dy === "number" ? Math.trunc(args.dy) : 420;
    } else if (args.kind === "key" && !ALLOWED_KEYS.has(args.key)) {
      return {
        decision: makeAction("clarify", { question: "Chỉ hỗ trợ các phím Enter, Backspace, Escape, Tab." }),
        meta: { route: "guard_bad_arg", phu_dinh: fields.phu_dinh || "khong" },
      };
    }
  }

  if (action === "clarify" && !String(args.question || "").trim()) {
    args.question = "Bạn có thể nói rõ hơn yêu cầu được không?";
  }
  if (action === "unsupported" && !String(args.reason || "").trim()) {
    args.reason = "Yêu cầu nằm ngoài phạm vi hỗ trợ của PinePlay.";
  }

  return {
    decision: makeAction(action, args, action === "unsupported" ? false : null),
    meta: { route: "llm", phu_dinh: fields.phu_dinh || "khong" },
  };
}

function todayLocalTag() {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

function round2(n) {
  return Math.round(n * 100) / 100;
}

class LocalRouter {
  constructor(opts = {}) {
    this.enabled =
      opts.enabled !== undefined
        ? Boolean(opts.enabled)
        : process.env.PINEPLAY_LOCAL_ROUTER_ENABLED !== "0";
    this.model = opts.model || DEFAULT_MODEL;
    this.brainModel = opts.brainModel || DEFAULT_BRAIN;
    this.userDataDir = opts.userDataDir || "";
    this.ollamaUrl = normalizeOllamaUrl(opts.ollamaUrl || opts.apiUrl || DEFAULT_OLLAMA_BASE);
    this.apiUrl = `${this.ollamaUrl}/api/chat`;
    this.logDir = opts.logDir || getDefaultLogDir(this.userDataDir);
    this.modelVersion = opts.modelVersion || DEFAULT_MODEL_VERSION;
    this.timeoutMs = Number(opts.timeoutMs || 30000);
    this.keepAlive = opts.keepAlive || "5m";
    this.useFastPath = opts.useFastPath !== false;
    this.fetchImpl = opts.fetchImpl || fetch;
    this.getSettings = opts.getSettings || (() => ({}));
    this.probeHardwareFn = opts.probeHardwareFn || (() => probeHardware({ skipGpuProbe: true }));
    this.shadowEnabled =
      opts.shadowEnabled !== undefined
        ? Boolean(opts.shadowEnabled)
        : process.env.PINEPLAY_SHADOW_ENABLED === "1";
    this.brainEnabled =
      opts.brainEnabled !== undefined
        ? String(opts.brainEnabled)
        : process.env.PINEPLAY_BRAIN_ENABLED ?? "0";
    this.think = opts.think;
    this.jsonSchemaFormat = opts.jsonSchemaFormat;
    this.corePipeEndpoint = opts.corePipeEndpoint ?? getCorePipeEndpoint();
    this.tagsCache = { fetchedAt: 0, reachable: false, models: [] };
    this.tagsCacheTtlMs = Number(opts.tagsCacheTtlMs || 15000);
    this.lastLoadedModel = opts.initialLoadedModel || "";
    this.lastProfile = null;
    this.readFilesInSession = new Set();
  }

  markFileRead(filePath) {
    const norm = normalizeTrackedPath(filePath);
    if (norm) this.readFilesInSession.add(norm);
  }

  clearReadFiles() {
    this.readFilesInSession.clear();
  }

  async getBrainStatus({ force = false } = {}) {
    const tags = await this.probeTags({ force });
    return detectLocalBrainStatus(tags.models, tags.reachable);
  }

  async unloadLocalBrains(timeoutMs = 1800) {
    const targets = new Set([PRO_BRAIN_V2_MODEL]);
    if (this.lastLoadedModel && !isProBrainV2Model(this.lastLoadedModel)) {
      targets.add(this.lastLoadedModel);
    }
    const results = [];
    for (const model of targets) {
      const ok = await this.unloadModel(model, timeoutMs);
      results.push({ model, ok });
    }
    return results;
  }

  async chatLocalCodeMath(promptText, { signal = null, targetModel = "", history = [], contextText = "" } = {}) {
    const tags = await this.probeTags();
    const status = detectLocalBrainStatus(tags.models, tags.reachable);
    const fallback8b = (Array.isArray(tags.models) ? tags.models : []).find((m) => isEightBillionModel(m)) || "";
    const chosenModel = targetModel || status.proBrainModel || fallback8b || PRO_BRAIN_V2_MODEL;
    if (!tags.reachable || (!targetModel && !status.hasProBrain && !fallback8b)) {
      return { ok: false, error: "Mô hình nâng cao trên máy hiện chưa sẵn sàng." };
    }

    const baseUrl = this._getOllamaBaseUrl();
    const controller = new AbortController();
    const onExternalAbort = () => controller.abort();
    if (signal) {
      if (signal.aborted) controller.abort();
      else signal.addEventListener("abort", onExternalAbort, { once: true });
    }
    const timer = setTimeout(() => controller.abort(), Math.max(this.timeoutMs, 45000));
    const t0 = performance.now();
    try {
      const messages = [
        {
          role: "system",
          content:
            "Bạn là Trợ lý PinePlay chạy trực tiếp trên máy tính. Hãy trò chuyện tự nhiên bằng tiếng Việt, lắng nghe, tiếp nhận và ghi nhớ thông tin người dùng cung cấp trong phiên trò chuyện để trả lời ngắn gọn, rõ ràng, hữu ích. Nếu có mã nguồn hãy bọc trong khối markdown.",
        },
      ];
      const safeHistory = Array.isArray(history) ? history.slice(-8) : [];
      for (const turn of safeHistory) {
        if (!turn || typeof turn.content !== "string") continue;
        const content = turn.content.trim().slice(0, 1500);
        if (!content) continue;
        messages.push({ role: turn.role === "assistant" ? "assistant" : "user", content });
      }
      const cleanCtx = String(contextText || "").trim().slice(0, 2000);
      if (cleanCtx && safeHistory.length === 0) {
        messages.push({ role: "system", content: `Ngữ cảnh hiện tại:\n${cleanCtx}` });
      }
      messages.push({ role: "user", content: String(promptText || "").trim() });

      const resp = await this.fetchImpl(`${baseUrl}/api/chat`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        signal: controller.signal,
        body: JSON.stringify({
          model: chosenModel,
          messages,
          stream: false,
          think: false,
          keep_alive: "2m",
          options: {
            temperature: 0.4,
            top_p: 0.9,
            repeat_penalty: 1.15,
            repeat_last_n: 64,
            num_ctx: 2048,
            num_predict: 512,
          },
        }),
      });
      if (!resp || !resp.ok) {
        return { ok: false, error: `Máy chủ trên máy phản hồi lỗi HTTP ${resp ? resp.status : 0}.` };
      }
      const data = await resp.json();
      this.lastLoadedModel = chosenModel;
      const content = String(data?.message?.content || "").trim();
      return {
        ok: Boolean(content),
        text: content || "Mô hình trên máy chưa trả nội dung.",
        model: chosenModel,
        latencyMs: round2(performance.now() - t0),
      };
    } catch (err) {
      const aborted = err && err.name === "AbortError";
      return {
        ok: false,
        aborted,
        error: aborted ? "Đã dừng yêu cầu." : "Không thể kết nối mô hình nâng cao trên máy.",
      };
    } finally {
      clearTimeout(timer);
      if (signal) signal.removeEventListener("abort", onExternalAbort);
    }
  }

  _getOllamaBaseUrl() {
    const s = this.getSettings() || {};
    return normalizeOllamaUrl(s.ollamaUrl || this.ollamaUrl || DEFAULT_OLLAMA_BASE);
  }

  _appendJsonl(filePath, row) {
    try {
      fs.mkdirSync(path.dirname(filePath), { recursive: true });
      fs.appendFileSync(filePath, `${JSON.stringify(row)}\n`, "utf8");
    } catch {
      // Never crash the app if disk logging fails
    }
  }

  preRoute(userText) {
    return preRoute(userText, this.useFastPath);
  }

  async probeTags({ force = false } = {}) {
    const now = Date.now();
    if (!force && this.tagsCache.fetchedAt > 0 && now - this.tagsCache.fetchedAt < this.tagsCacheTtlMs) {
      return this.tagsCache;
    }
    const baseUrl = this._getOllamaBaseUrl();
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 2200);
    try {
      const resp = await this.fetchImpl(`${baseUrl}/api/tags`, {
        method: "GET",
        signal: controller.signal,
      });
      if (!resp || !resp.ok) {
        this.tagsCache = { fetchedAt: now, reachable: false, models: [] };
        return this.tagsCache;
      }
      const data = await resp.json().catch(() => null);
      const models = (Array.isArray(data?.models) ? data.models : [])
        .map((m) => (typeof m === "string" ? m : String(m?.name || m?.model || "").trim()))
        .filter(Boolean);
      this.tagsCache = { fetchedAt: now, reachable: true, models };
      return this.tagsCache;
    } catch {
      this.tagsCache = { fetchedAt: now, reachable: false, models: [] };
      return this.tagsCache;
    } finally {
      clearTimeout(timer);
    }
  }

  async resolveProfile({ forceTags = false } = {}) {
    const hw = await this.probeHardwareFn();
    const tags = await this.probeTags({ force: forceTags });
    const settings = this.getSettings() || {};
    const profile = selectAiProfile(hw, tags.reachable ? tags.models : null, {
      ...settings,
      ollamaReachable: tags.reachable,
      brainEnabled: this.brainEnabled,
      routerModelName: settings.routerModelName || this.model,
      brainModelName: settings.brainModelName || this.brainModel,
      ollamaUrl: this._getOllamaBaseUrl(),
    });
    this.lastProfile = profile;
    return profile;
  }

  async unloadModel(modelName, timeoutMs = 5000) {
    if (!modelName) return false;
    const baseUrl = this._getOllamaBaseUrl();
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const resp = await this.fetchImpl(`${baseUrl}/api/generate`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        signal: controller.signal,
        body: JSON.stringify({ model: modelName, keep_alive: 0 }),
      });
      if (resp && resp.ok && this.lastLoadedModel === modelName) {
        this.lastLoadedModel = "";
      }
      return Boolean(resp && resp.ok);
    } catch {
      return false;
    } finally {
      clearTimeout(timer);
    }
  }

  async _callOllama(promptText, { targetModel, brainMode, profile, signal = null }, trace) {
    const baseUrl = this._getOllamaBaseUrl();
    const is8b = isEightBillionModel(targetModel);
    const isV2 = isProBrainV2Model(targetModel);
    const systemPrompt =
      brainMode === "CODE_MATH"
        ? CODE_MATH_SYSTEM
        : isV2
          ? loadRouterSystemV2Prompt()
          : ROUTER_JSON_SYSTEM;
    const baseOpts =
      brainMode === "CODE_MATH"
        ? {
            ...CODE_MATH_OPTIONS,
            ...(is8b ? { repeat_penalty: 1.15, repeat_last_n: 64, num_predict: isV2 ? 512 : 1024 } : {}),
            num_ctx: profile.brainCtx || (is8b ? 2048 : 4096),
          }
        : is8b
          ? { ...ROUTER_8B_OPTIONS, num_ctx: 2048 }
          : { ...ROUTER_JSON_OPTIONS, num_ctx: profile.routerCtx || 2048 };
    const options = buildOllamaOptions(baseOpts, profile);

    const requestBody = {
      model: targetModel,
      messages: [
        { role: "system", content: systemPrompt },
        { role: "user", content: promptText },
      ],
      stream: false,
      keep_alive: isV2 ? "2m" : profile.keepAlive || this.keepAlive,
      options,
    };

    const useThinkFalse = this.think === false || (this.think === undefined && is8b);
    if (useThinkFalse) {
      requestBody.think = false;
    } else if (this.think === true) {
      requestBody.think = true;
    }

    const useSchemaFormat =
      brainMode === "ROUTER_JSON" &&
      (this.jsonSchemaFormat === true || (this.jsonSchemaFormat === undefined && is8b));
    if (useSchemaFormat) {
      requestBody.format = ROUTER_JSON_SCHEMA;
    }

    const controller = new AbortController();
    const onExternalAbort = () => controller.abort();
    if (signal) {
      if (signal.aborted) controller.abort();
      else signal.addEventListener("abort", onExternalAbort, { once: true });
    }
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    const t0 = performance.now();
    try {
      const resp = await this.fetchImpl(`${baseUrl}/api/chat`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        signal: controller.signal,
        body: JSON.stringify(requestBody),
      });
      if (!resp || !resp.ok) {
        throw new Error(`HTTP ${resp ? resp.status : 0}`);
      }
      const data = await resp.json();
      this.lastLoadedModel = targetModel;
      trace.llm_latency_ms = round2(performance.now() - t0);
      trace.sent_options = options;
      trace.system_prompt = systemPrompt;
      const msg = data.message || {};
      const content = msg.content || "";
      const thinking = msg.thinking || "";
      const raw = thinking && !content.includes("<think>") ? `<think>${thinking}</think>\n${content}` : content;
      trace.raw_llm_output = raw;
      trace.think_raw = extractThinkRaw(raw);
      trace.prompt_tokens = data.prompt_eval_count ?? null;
      trace.completion_tokens = data.eval_count ?? null;
      return raw;
    } catch (err) {
      trace.llm_latency_ms = round2(performance.now() - t0);
      trace.aborted = Boolean(err && err.name === "AbortError" && signal && signal.aborted);
      trace.error = `${err?.name || "Error"}: ${err?.message || String(err)}`;
      throw err;
    } finally {
      clearTimeout(timer);
      if (signal) signal.removeEventListener("abort", onExternalAbort);
    }
  }

  async route(
    userText,
    {
      sessionId = null,
      sourceApp = "pineplay-desktop",
      sourceDevice = "pc",
      chatBrainMode = "auto",
      signal = null,
      extra = null,
      skipLog = false,
    } = {}
  ) {
    const cleaned = String(userText || "").trim();
    const logId = crypto.randomUUID();
    const t0 = performance.now();
    const trace = {};
    const profile = await this.resolveProfile();
    const brainStatus = detectLocalBrainStatus(this.tagsCache.models, this.tagsCache.reachable);
    const wantsDeep = isCodeOrMathPrompt(cleaned);
    const brainMode = wantsDeep ? "CODE_MATH" : "ROUTER_JSON";
    const allowedRoots = resolveAllowedRoots(this.getSettings() || {});
    const requestedChatMode = ["auto", "local_fast", "local_pro", "cloud"].includes(chatBrainMode)
      ? chatBrainMode
      : "auto";

    let decision;
    let guardMeta;
    let usedModel = profile.routerModel;
    let downgradedReason = null;
    let safeCalc = null;

    const pre = preRoute(cleaned, this.useFastPath);
    if (pre.decision) {
      decision = pre.decision;
      guardMeta = { route: pre.route, phu_dinh: pre.route === "guard_negation" ? "co" : "khong" };
    } else if (requestedChatMode === "auto" && isPureMathOrBitrateQuery(cleaned)) {
      // Guardrail 2: keep pure math/bitrate queries off 8B think:false
      safeCalc = trySafeMathOrBitrateCalc(cleaned);
      decision = makeAction("delegate_cloud", {
        target: "gemini_web",
        reason: "Câu hỏi tính toán/bitrate được chuyển sang Trực tuyến hoặc bộ tính chính xác để tránh sai số.",
        prepared_prompt: cleaned,
      }, false);
      guardMeta = { route: "math_cloud_route", phu_dinh: "khong" };
      usedModel = "none";
    } else if (requestedChatMode === "local_fast" && brainStatus.hasFastRouter) {
      usedModel = brainStatus.fastRouterModel;
      try {
        const raw = await this._callOllama(cleaned, { targetModel: usedModel, brainMode: "ROUTER_JSON", profile, signal }, trace);
        const guarded = validateAndGuard(cleaned, raw, { allowedRoots });
        decision = guarded.decision;
        guardMeta = guarded.meta;
      } catch {
        decision = makeAction("clarify", {
          question: trace.aborted ? "Đã dừng yêu cầu." : "Trợ lý nhanh trên máy chưa phản hồi, bạn thử lại nhé.",
        });
        guardMeta = { route: trace.aborted ? "cancelled" : "llm_error", phu_dinh: "khong" };
      }
    } else if (requestedChatMode === "local_pro" && brainStatus.hasProBrain) {
      usedModel = brainStatus.proBrainModel;
      try {
        const raw = await this._callOllama(cleaned, { targetModel: usedModel, brainMode: "ROUTER_JSON", profile, signal }, trace);
        const guarded = validateAndGuard(cleaned, raw, { allowedRoots });
        decision = guarded.decision;
        guardMeta = guarded.meta;
      } catch {
        decision = makeAction("clarify", {
          question: trace.aborted ? "Đã dừng yêu cầu." : "Mô hình nâng cao trên máy chưa phản hồi, bạn thử lại nhé.",
        });
        guardMeta = { route: trace.aborted ? "cancelled" : "llm_error", phu_dinh: "khong" };
      }
    } else if (requestedChatMode === "auto" && brainStatus.hasProBrain && !wantsDeep) {
      // Auto mode: prioritize pineplay-brain-8b-v2 for local PC routing when available
      usedModel = brainStatus.proBrainModel;
      if (profile.swapModels && this.lastLoadedModel && this.lastLoadedModel !== usedModel) {
        trace.unloaded_model = this.lastLoadedModel;
        await this.unloadModel(this.lastLoadedModel);
      }
      try {
        const raw = await this._callOllama(cleaned, { targetModel: usedModel, brainMode: "ROUTER_JSON", profile, signal }, trace);
        const guarded = validateAndGuard(cleaned, raw, { allowedRoots });
        decision = guarded.decision;
        guardMeta = guarded.meta;
      } catch {
        decision = makeAction("clarify", {
          question: trace.aborted ? "Đã dừng yêu cầu." : "Trợ lý trên máy chưa phản hồi, bạn thử lại hoặc chọn Trực tuyến nhé.",
        });
        guardMeta = { route: trace.aborted ? "cancelled" : "llm_error", phu_dinh: "khong" };
      }
    } else if (profile.tier === "cloud_only") {
      decision = makeAction("delegate_cloud", {
        target: "gemini_web",
        reason: "Máy hiện chưa nạp mô hình nhẹ cục bộ nên chuyển sang gợi ý web an toàn.",
        prepared_prompt: cleaned,
      }, false);
      guardMeta = { route: "cloud_only_handoff", phu_dinh: "khong" };
      usedModel = "none";
    } else if (wantsDeep && (!profile.useBrain || !profile.hasBrainModel)) {
      decision = makeAction("delegate_cloud", {
        target: "gemini_web",
        reason: "Tác vụ code/toán được chuyển sang Gemini Web để giữ máy nhẹ và nhanh.",
        prepared_prompt: cleaned,
      }, false);
      guardMeta = { route: "delegate_cloud_web", phu_dinh: "khong" };
    } else if (wantsDeep && profile.swapModels && profile.freeRamMb < profile.minFreeRamForBrainMb) {
      decision = makeAction("delegate_cloud", {
        target: "gemini_web",
        reason: `RAM trống (${profile.freeRamMb} MB) thấp hơn ngưỡng an toàn (${profile.minFreeRamForBrainMb} MB) — chuyển sang Gemini Web.`,
        prepared_prompt: cleaned,
      }, false);
      guardMeta = { route: "low_ram_handoff", phu_dinh: "khong" };
    } else {
      usedModel = wantsDeep && profile.useBrain ? profile.brainModel : profile.routerModel;
      if (profile.swapModels && this.lastLoadedModel && this.lastLoadedModel !== usedModel) {
        trace.unloaded_model = this.lastLoadedModel;
        await this.unloadModel(this.lastLoadedModel);
      }
      try {
        const raw = await this._callOllama(cleaned, { targetModel: usedModel, brainMode, profile, signal }, trace);
        const guarded = validateAndGuard(cleaned, raw, { allowedRoots });
        decision = guarded.decision;
        guardMeta = guarded.meta;
      } catch {
        decision = makeAction("clarify", {
          question: trace.aborted ? "Đã dừng yêu cầu." : "Trợ lý nhẹ cục bộ chưa phản hồi, bạn thử lại hoặc mở Gemini Web nhé.",
        });
        guardMeta = { route: trace.aborted ? "cancelled" : "llm_error", phu_dinh: "khong" };
      }
    }

    // Guardrail 1 (read_before_edit): downgrade hallucinated fs_patch_file -> fs_read_file
    const rbe = enforceReadBeforeEdit(decision, cleaned, this.readFilesInSession);
    if (rbe.downgraded) {
      decision = rbe.decision;
      downgradedReason = rbe.reason;
      guardMeta = { ...guardMeta, route: "guard_read_before_edit" };
    }

    // Enforce unified v2 contract security (blocks red tier & forces confirm on remote yellow tier)
    const securedEnvelope = enforceContractSecurity(
      normalizeEnvelope(decision, {
        sourceDevice,
        brainMode,
        hwTier: profile.tier,
        freeRamMb: profile.freeRamMb,
        modelVersion: profile.modelVersion,
      }),
      { userText: cleaned }
    );
    decision = {
      action: securedEnvelope.action,
      args: securedEnvelope.args,
      requires_confirm: securedEnvelope.requires_confirm,
    };

    const shadowMismatch = this.shadowEnabled
      ? runShadowTrafficCheck(securedEnvelope, cleaned, { sourceDevice })
      : null;

    const mergedExtra = {
      ...(extra && typeof extra === "object" ? extra : {}),
      hw_tier: profile.tier,
      brain_mode: brainMode,
      risk_tier: securedEnvelope.risk_tier,
      free_ram_mb: profile.freeRamMb,
      model_version: profile.modelVersion,
      shadow_mismatch: shadowMismatch,
      source_device: securedEnvelope.source_device,
      schema_version: SYNC_CONTRACT.schema_version || 2,
      core_pipe: this.corePipeEndpoint || null,
      canonical_json: canonicalizeDecision(decision),
    };

    const totalMs = round2(performance.now() - t0);
    let logFile = null;
    if (!skipLog) {
      logFile = path.join(this.logDir, `router_${todayLocalTag()}.jsonl`);
      this._appendJsonl(logFile, {
        record_type: "route",
        id: logId,
        created_at: new Date().toISOString(),
        session_id: sessionId,
        source_app: sourceApp,
        model: usedModel,
        model_version: profile.modelVersion || this.modelVersion,
        user_text: cleaned,
        route: guardMeta.route,
        phu_dinh: guardMeta.phu_dinh,
        latency_ms: totalMs,
        llm_latency_ms: trace.llm_latency_ms ?? null,
        prompt_tokens: trace.prompt_tokens ?? null,
        completion_tokens: trace.completion_tokens ?? null,
        think_raw: trace.think_raw ?? null,
        raw_llm_output: trace.raw_llm_output ?? null,
        decision_action: decision.action,
        decision_requires_confirm: Boolean(decision.requires_confirm),
        decision,
        error: trace.error ?? null,
        extra: mergedExtra,
        user_feedback: null,
        corrected_decision: null,
        corrected_think: null,
      });
    }

    return {
      decision,
      envelope: { ...securedEnvelope, shadow_mismatch: shadowMismatch },
      meta: {
        ...guardMeta,
        log_id: logId,
        model: usedModel,
        hw_tier: profile.tier,
        brain_mode: brainMode,
        risk_tier: securedEnvelope.risk_tier,
        free_ram_mb: profile.freeRamMb,
        status_label: profile.statusLabel,
        shadow_mismatch: shadowMismatch,
        downgraded_reason: downgradedReason,
        safe_calc: safeCalc,
        unloaded_model: trace.unloaded_model || null,
        sent_options: trace.sent_options || null,
        system_prompt: trace.system_prompt || null,
        aborted: Boolean(trace.aborted),
        latency_ms: totalMs,
        llm_latency_ms: trace.llm_latency_ms ?? null,
        log_file: logFile,
        error: trace.error ?? null,
      },
    };
  }

  logFeedback(
    logId,
    feedback,
    { correctedDecision = null, correctedThink = null, note = null, sourceDevice = "pc", schemaVersion = 2 } = {}
  ) {
    if (!logId || !VALID_FEEDBACK.has(feedback)) {
      throw new Error(`feedback không hợp lệ (nhận: ${String(feedback)})`);
    }
    const row = {
      record_type: "feedback",
      feedback_id: crypto.randomUUID(),
      log_id: logId,
      created_at: new Date().toISOString(),
      feedback,
      corrected_decision: correctedDecision,
      corrected_think: correctedThink,
      note,
      source_device: sourceDevice === "mobile" ? "mobile" : "pc",
      schema_version: schemaVersion,
    };
    this._appendJsonl(path.join(this.logDir, `feedback_${todayLocalTag()}.jsonl`), row);
    return row;
  }
}

module.exports = {
  LocalRouter,
  ROUTER_JSON_SYSTEM,
  CODE_MATH_SYSTEM,
  ROUTER_JSON_OPTIONS,
  ROUTER_8B_OPTIONS,
  CODE_MATH_OPTIONS,
  ROUTER_JSON_SCHEMA,
  DEFAULT_MODEL,
  DEFAULT_BRAIN,
  PRO_BRAIN_V2_MODEL,
  FALLBACK_ROUTER_MODEL,
  isEightBillionModel,
  isProBrainV2Model,
  loadRouterSystemV2Prompt,
  detectLocalBrainStatus,
  isPureMathOrBitrateQuery,
  isExplicitMediaSearchQuery,
  looksLikePcActionRequest,
  trySafeMathOrBitrateCalc,
  getDefaultLogDir,
  stripAccents,
  isPureNegation,
  isContrastive,
  isCodeOrMathPrompt,
  preRoute,
  validateAndGuard,
  parseThinkJson,
};
