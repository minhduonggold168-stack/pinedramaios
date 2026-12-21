const GOOGLE_JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs";
const GOOGLE_ISSUERS = new Set(["https://accounts.google.com", "accounts.google.com"]);
const ALLOWED_COLLECTIONS = [
  "liked",
  "history",
  "subscriptions",
  "search_history",
  "preferences",
  "ideas",
  "projects",
  "snippets",
  "calendar",
  "remote_commands",
  "device_status",
  "router_feedback",
];
const ALLOWED_COLLECTION_SET = new Set(ALLOWED_COLLECTIONS);

const CONTRACT_SCHEMA_VERSION = 2;
const REMOTE_YELLOW_ACTIONS = new Set([
  "fs_write_file",
  "fs_patch_file",
  "fs_move_items",
  "term_run_python",
  "term_run_powershell",
  "term_git_action",
  "app_launch",
  "app_close_process",
  "clipboard_write",
  "clear_cache",
  "download_current",
  "close_current_tab",
]);
const REMOTE_RED_PATTERNS = [
  /\b(?:format|diskpart|regedit|bcdedit|sfc)\b/i,
  /\bsystem32\b/i,
  /\b(?:shut\s?down|restart-computer)\b/i,
  /\b(?:invoke-expression|iex)\s*\(/i,
  /remove-item\b[^\n]*-recurse[^\n]*(?:[a-z]:\\(?:\s|$|"|')|windows)/i,
  /\brm\s+-rf\s+\/(?:\s|$|\*)/i,
  /(?:^|[\\/\s])\.env\b|\bid_rsa\b/i,
];

function hasRemoteRedPattern(text) {
  const s = String(text || "");
  if (!s) return false;
  return REMOTE_RED_PATTERNS.some((re) => re.test(s));
}

function normalizeRemoteCommandEnvelope(body = {}, nowIso = new Date().toISOString()) {
  const action = String(body.action || "").trim();
  const args = body.args && typeof body.args === "object" && !Array.isArray(body.args) ? body.args : {};
  const sourceDevice = body.source_device === "pc" ? "pc" : "mobile";
  const schemaVersion = Number(body.schema_version || CONTRACT_SCHEMA_VERSION);
  const serializedArgs = JSON.stringify(args);
  const isRed = action === "unsupported" || hasRemoteRedPattern(serializedArgs) || hasRemoteRedPattern(String(body.user_text || ""));
  if (isRed) {
    return {
      blocked: true,
      envelope: {
        schema_version: Number.isFinite(schemaVersion) && schemaVersion > 0 ? schemaVersion : CONTRACT_SCHEMA_VERSION,
        source_device: sourceDevice,
        action: "unsupported",
        args: { reason: "Lệnh chạm tới đường dẫn bí mật hoặc thao tác hệ thống nguy hiểm bị chặn cứng." },
        risk_tier: "red",
        requires_confirm: false,
        status: "blocked",
        created_at: nowIso,
        updated_at: nowIso,
      },
    };
  }
  const isYellow = REMOTE_YELLOW_ACTIONS.has(action);
  return {
    blocked: false,
    envelope: {
      schema_version: Number.isFinite(schemaVersion) && schemaVersion > 0 ? schemaVersion : CONTRACT_SCHEMA_VERSION,
      source_device: sourceDevice,
      action,
      args,
      risk_tier: isYellow ? "yellow" : "green",
      // Security policy: remote yellow-tier actions ALWAYS require explicit confirmation
      requires_confirm: isYellow ? true : Boolean(body.requires_confirm),
      status: isYellow ? "pending_confirm" : "queued",
      hw_tier: body.hw_tier ? String(body.hw_tier) : null,
      brain_mode: body.brain_mode ? String(body.brain_mode) : null,
      free_ram_mb: Number.isFinite(Number(body.free_ram_mb)) ? Number(body.free_ram_mb) : null,
      model_version: body.model_version ? String(body.model_version) : null,
      shadow_mismatch: body.shadow_mismatch ?? null,
      user_text: body.user_text ? String(body.user_text).slice(0, 600) : "",
      created_at: nowIso,
      updated_at: nowIso,
    },
  };
}

const SESSION_TTL_DAYS = 90;
const CLOCK_SKEW_MS = 30 * 1000;
const JWKS_DEFAULT_TTL_MS = 10 * 60 * 1000;
const SYNC_MAX_BODY_BYTES = 512 * 1024;
const SYNC_MAX_ITEMS = 100;
const SYNC_MAX_ITEM_BYTES = 32 * 1024;
const AI_MAX_BODY_BYTES = 4 * 1024 * 1024;
const AI_RATE_LIMIT_MAX = 30;
const AI_RATE_LIMIT_WINDOW_MS = 60 * 1000;
const SIGNAL_TTL_MS = 60 * 1000;
const SIGNAL_MAX_BODY_BYTES = 16 * 1024;
const SIGNAL_FALLBACK_COLLECTION = "_webrtc_signal";
const ICE_CREDENTIAL_TTL_SEC = 3600;
const ALLOWED_SIGNAL_KINDS = new Set(["offer", "answer", "ice", "request_offer", "hangup", "pc_ready"]);
const ALLOWED_SIGNAL_ENDPOINTS = new Set(["pc", "mobile"]);
const ALLOWED_ACK_STATUSES = new Set(["done", "pending_confirm", "blocked", "cancelled", "error"]);
const MEDIA_FRAME_FORBIDDEN_RE = /data:(?:image|video)\//i;

function getDefaultStunIceServers() {
  return [
    { urls: "stun:stun.cloudflare.com:3478" },
    { urls: "stun:stun.l.google.com:19302" },
  ];
}

function normalizeIceServerEntry(entry) {
  if (!entry || typeof entry !== "object") return null;
  const rawUrls = Array.isArray(entry.urls)
    ? entry.urls
    : typeof entry.urls === "string"
      ? [entry.urls]
      : [];
  const urls = rawUrls
    .map((u) => (typeof u === "string" ? u.trim() : ""))
    .filter(Boolean);
  if (urls.length === 0) return null;
  const normalized = {
    urls: Array.isArray(entry.urls) ? urls : urls[0],
  };
  if (typeof entry.username === "string" && entry.username.trim()) {
    normalized.username = entry.username.trim();
  }
  if (typeof entry.credential === "string" && entry.credential.trim()) {
    normalized.credential = entry.credential.trim();
  }
  return normalized;
}

function normalizeIceServersList(raw) {
  if (Array.isArray(raw)) {
    return raw.map(normalizeIceServerEntry).filter(Boolean);
  }
  if (raw && typeof raw === "object") {
    const single = normalizeIceServerEntry(raw);
    return single ? [single] : [];
  }
  return [];
}

function hasIceProtocol(servers, regex) {
  for (const server of Array.isArray(servers) ? servers : []) {
    const list = Array.isArray(server?.urls)
      ? server.urls
      : typeof server?.urls === "string"
        ? [server.urls]
        : [];
    if (list.some((u) => regex.test(String(u || "").trim()))) {
      return true;
    }
  }
  return false;
}

function buildStaticTurnIceServers(env) {
  if (!env || typeof env !== "object") return null;
  const rawUrl = sanitizeSecretString(env.TURN_URL);
  const username = sanitizeSecretString(env.TURN_USERNAME);
  const credential = sanitizeSecretString(env.TURN_CREDENTIAL);
  if (!rawUrl || !username || !credential) return null;
  const urls = rawUrl
    .split(/[\s,;]+/)
    .map((u) => u.trim())
    .filter(Boolean);
  if (urls.length === 0) return null;
  return [
    ...getDefaultStunIceServers(),
    {
      urls: urls.length === 1 ? urls[0] : urls,
      username,
      credential,
    },
  ];
}

function isNoSuchTableError(err) {
  return /no such table/i.test(String((err && err.message) || err || ""));
}

function parseJsonSafe(raw, fallback = {}) {
  try {
    const parsed = JSON.parse(raw || "{}");
    return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : fallback;
  } catch {
    return fallback;
  }
}

function serializeRemoteCommandArgs(baseArgs, meta = {}) {
  const cleanArgs = baseArgs && typeof baseArgs === "object" && !Array.isArray(baseArgs) ? { ...baseArgs } : {};
  const envelope = {
    args: cleanArgs,
    _meta: {
      user_text: meta.user_text ? String(meta.user_text).slice(0, 600) : "",
      chat_brain_mode: meta.chat_brain_mode ? String(meta.chat_brain_mode) : "auto",
      resolved_action: meta.resolved_action ? String(meta.resolved_action) : "",
      pending_action: meta.pending_action && typeof meta.pending_action === "object" ? meta.pending_action : null,
      confirm_details: meta.confirm_details ? String(meta.confirm_details).slice(0, 4000) : "",
      source_label: meta.source_label ? String(meta.source_label).slice(0, 80) : "",
      downgraded_reason: meta.downgraded_reason ? String(meta.downgraded_reason).slice(0, 80) : null,
      approved_by: meta.approved_by ? String(meta.approved_by).slice(0, 32) : null,
    },
  };
  return JSON.stringify(envelope);
}

function formatRemoteCommandRow(row) {
  if (!row) return null;
  const parsed = parseJsonSafe(row.args_json, {});
  const hasWrapped = Object.prototype.hasOwnProperty.call(parsed, "_meta") && Object.prototype.hasOwnProperty.call(parsed, "args");
  const args = hasWrapped && parsed.args && typeof parsed.args === "object" && !Array.isArray(parsed.args) ? parsed.args : parsed;
  const meta = hasWrapped && parsed._meta && typeof parsed._meta === "object" ? parsed._meta : {};
  return {
    command_id: row.command_id,
    user_id: row.user_id,
    schema_version: Number(row.schema_version || CONTRACT_SCHEMA_VERSION),
    source_device: row.source_device || "mobile",
    action: row.action,
    args,
    risk_tier: row.risk_tier || "green",
    requires_confirm: Boolean(row.requires_confirm),
    status: row.status || "queued",
    result_text: row.result_text ?? null,
    user_text: meta.user_text || "",
    chat_brain_mode: meta.chat_brain_mode || "auto",
    resolved_action: meta.resolved_action || "",
    pending_action: meta.pending_action || null,
    confirm_details: meta.confirm_details || "",
    source_label: meta.source_label || "",
    downgraded_reason: meta.downgraded_reason || null,
    approved_by: meta.approved_by || null,
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

async function purgeExpiredSignals(env, nowMs) {
  try {
    await env.DB.prepare("DELETE FROM remote_webrtc_signals WHERE expires_at <= ?1").bind(nowMs).run();
    return "table";
  } catch (err) {
    if (!isNoSuchTableError(err)) throw err;
    return "fallback";
  }
}

async function deleteSessionSignals(env, userId, sessionId, storeMode) {
  if (storeMode === "table") {
    await env.DB.prepare("DELETE FROM remote_webrtc_signals WHERE user_id = ?1 AND session_id = ?2")
      .bind(userId, sessionId)
      .run();
    return;
  }
  const existing = await env.DB.prepare(
    "SELECT collection, item_id, payload_json, updated_at, deleted FROM user_sync_items WHERE user_id = ?1 AND collection = ?2 ORDER BY updated_at ASC LIMIT 500"
  )
    .bind(userId, SIGNAL_FALLBACK_COLLECTION)
    .all();
  for (const row of (existing && existing.results) || []) {
    if (row.deleted) continue;
    const p = parseJsonSafe(row.payload_json, {});
    if (p.session_id === sessionId) {
      await env.DB.prepare(
        "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
          "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
          "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
          "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted"
      )
        .bind(userId, SIGNAL_FALLBACK_COLLECTION, row.item_id, "{}", new Date().toISOString(), 1)
        .run();
    }
  }
}

async function insertSignalRecord(env, rec, storeMode) {
  if (storeMode === "table") {
    await env.DB.prepare(
      "INSERT INTO remote_webrtc_signals (signal_id, user_id, session_id, sender, target, kind, payload_json, expires_at, created_at) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)"
    )
      .bind(
        rec.signal_id,
        rec.user_id,
        rec.session_id,
        rec.sender,
        rec.target,
        rec.kind,
        rec.payload_json,
        rec.expires_at,
        rec.created_at
      )
      .run();
    return;
  }
  await env.DB.prepare(
    "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
      "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
      "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
      "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted"
  )
    .bind(
      rec.user_id,
      SIGNAL_FALLBACK_COLLECTION,
      rec.signal_id,
      JSON.stringify({
        signal_id: rec.signal_id,
        session_id: rec.session_id,
        sender: rec.sender,
        target: rec.target,
        kind: rec.kind,
        payload: parseJsonSafe(rec.payload_json, {}),
        expires_at: rec.expires_at,
        created_at: rec.created_at,
      }),
      rec.created_at,
      0
    )
    .run();
}

async function fetchSignalRecords(env, { userId, target, sessionId, nowMs, consume, storeMode }) {
  if (storeMode === "table") {
    const queryRes = sessionId
      ? await env.DB.prepare(
          "SELECT signal_id, user_id, session_id, sender, target, kind, payload_json, expires_at, created_at " +
            "FROM remote_webrtc_signals WHERE user_id = ?1 AND target = ?2 AND session_id = ?3 AND expires_at > ?4 " +
            "ORDER BY created_at ASC LIMIT 50"
        )
          .bind(userId, target, sessionId, nowMs)
          .all()
      : await env.DB.prepare(
          "SELECT signal_id, user_id, session_id, sender, target, kind, payload_json, expires_at, created_at " +
            "FROM remote_webrtc_signals WHERE user_id = ?1 AND target = ?2 AND expires_at > ?3 " +
            "ORDER BY created_at ASC LIMIT 50"
        )
          .bind(userId, target, nowMs)
          .all();
    const rows = (queryRes && queryRes.results) || [];
    if (consume && rows.length > 0) {
      for (const row of rows) {
        await env.DB.prepare("DELETE FROM remote_webrtc_signals WHERE signal_id = ?1 AND user_id = ?2")
          .bind(row.signal_id, userId)
          .run();
      }
    }
    return rows.map((row) => ({
      signal_id: row.signal_id,
      session_id: row.session_id,
      sender: row.sender,
      target: row.target,
      kind: row.kind,
      payload: parseJsonSafe(row.payload_json, {}),
      expires_at: Number(row.expires_at),
      created_at: row.created_at,
    }));
  }

  const listRes = await env.DB.prepare(
    "SELECT collection, item_id, payload_json, updated_at, deleted FROM user_sync_items WHERE user_id = ?1 AND collection = ?2 ORDER BY updated_at ASC LIMIT 500"
  )
    .bind(userId, SIGNAL_FALLBACK_COLLECTION)
    .all();
  const out = [];
  for (const row of (listRes && listRes.results) || []) {
    if (row.deleted) continue;
    const item = parseJsonSafe(row.payload_json, {});
    if (!Number.isFinite(Number(item.expires_at)) || Number(item.expires_at) <= nowMs) {
      await env.DB.prepare(
        "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
          "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
          "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
          "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted"
      )
        .bind(userId, SIGNAL_FALLBACK_COLLECTION, row.item_id, "{}", new Date(nowMs).toISOString(), 1)
        .run();
      continue;
    }
    if (item.target !== target) continue;
    if (sessionId && item.session_id !== sessionId) continue;
    out.push({
      signal_id: item.signal_id || row.item_id,
      session_id: item.session_id || "",
      sender: item.sender || "",
      target: item.target || target,
      kind: item.kind || "",
      payload: item.payload && typeof item.payload === "object" ? item.payload : {},
      expires_at: Number(item.expires_at),
      created_at: item.created_at || row.updated_at,
    });
    if (consume) {
      await env.DB.prepare(
        "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
          "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
          "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
          "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted"
      )
        .bind(userId, SIGNAL_FALLBACK_COLLECTION, row.item_id, "{}", new Date(nowMs).toISOString(), 1)
        .run();
    }
    if (out.length >= 50) break;
  }
  return out;
}

let jwksCache = { keys: [], expiresAt: 0 };
const aiRateLimitState = new Map();

export function _resetTestState() {
  jwksCache = { keys: [], expiresAt: 0 };
  aiRateLimitState.clear();
}

function isAllowedOrigin(origin) {
  if (!origin) {
    return false;
  }
  if (
    origin === "https://minhduonggold168-stack.github.io" ||
    origin === "app://pineplay" ||
    origin === "https://pineplay-bridge.minhduonggold168.workers.dev"
  ) {
    return true;
  }
  return /^http:\/\/(localhost|127\.0\.0\.1)(:\d{1,5})?$/i.test(origin);
}

function buildCorsHeaders(request) {
  const headers = {
    "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type, Authorization",
    "Access-Control-Max-Age": "86400",
    Vary: "Origin",
  };
  const origin = request ? request.headers.get("Origin") || "" : "";
  if (isAllowedOrigin(origin)) {
    headers["Access-Control-Allow-Origin"] = origin;
  }
  return headers;
}

function jsonResponse(request, payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...buildCorsHeaders(request),
      ...extraHeaders,
    },
  });
}

function base64UrlToUint8Array(segment) {
  const padded = String(segment || "")
    .replace(/-/g, "+")
    .replace(/_/g, "/")
    .padEnd(Math.ceil(String(segment || "").length / 4) * 4, "=");
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function decodeBase64UrlJson(segment) {
  const bytes = base64UrlToUint8Array(segment);
  const text = new TextDecoder().decode(bytes);
  return JSON.parse(text);
}

export function bytesToHex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

export async function sha256Hex(value) {
  const encoded = new TextEncoder().encode(String(value || ""));
  const digest = await crypto.subtle.digest("SHA-256", encoded);
  return bytesToHex(new Uint8Array(digest));
}

function generateRandomTokenHex(byteLength = 32) {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return bytesToHex(bytes);
}

function sanitizeSecretString(raw) {
  if (typeof raw !== "string") return "";
  let clean = raw.replace(/[\r\n\u200B-\u200D\uFEFF]/g, "").trim();
  if (
    (clean.startsWith('"') && clean.endsWith('"') && clean.length >= 2) ||
    (clean.startsWith("'") && clean.endsWith("'") && clean.length >= 2)
  ) {
    clean = clean.slice(1, -1).trim();
  }
  return clean;
}

function resolveIosGoogleClientId(env) {
  if (!env || typeof env !== "object") return "";
  return sanitizeSecretString(env.GOOGLE_IOS_CLIENT_ID || "");
}

function parseAllowedClientIds(env) {
  const raw = env && typeof env.GOOGLE_CLIENT_IDS === "string" ? env.GOOGLE_CLIENT_IDS : "";
  const list = raw
    .split(/[\s,;]+/)
    .map((item) => item.trim())
    .filter(Boolean);
  const iosId = resolveIosGoogleClientId(env);
  if (iosId && !list.includes(iosId)) {
    list.push(iosId);
  }
  return Array.from(new Set(list));
}

function resolveDesktopClientSecret(env) {
  if (!env || typeof env !== "object") return "";
  const primary = sanitizeSecretString(env.GOOGLE_DESKTOP_CLIENT_SECRET);
  if (primary) return primary;
  return sanitizeSecretString(env.GOOGLE_CLIENT_SECRET);
}

function formatMaskedGoogleTokenError(source, secretLength, googleJson) {
  const errCode = String((googleJson && googleJson.error) || "token_exchange_error");
  const errDesc = String(
    (googleJson && googleJson.error_description) || "Google token endpoint rejected request"
  );
  return `[source=${source}, secretLength=${secretLength}] ${errCode}: ${errDesc}`;
}

function parseCacheMaxAgeMs(cacheControlHeader) {
  if (!cacheControlHeader) {
    return JWKS_DEFAULT_TTL_MS;
  }
  const match = String(cacheControlHeader).match(/max-age=(\d+)/i);
  if (!match) {
    return JWKS_DEFAULT_TTL_MS;
  }
  const seconds = Number(match[1]);
  if (!Number.isFinite(seconds) || seconds <= 0) {
    return JWKS_DEFAULT_TTL_MS;
  }
  return Math.min(seconds * 1000, 60 * 60 * 1000);
}

async function fetchGoogleJwks(env, fetchImpl, forceRefresh = false) {
  const now = Date.now();
  if (!forceRefresh && jwksCache.keys.length > 0 && jwksCache.expiresAt > now) {
    return jwksCache.keys;
  }
  const jwksUrl =
    env && typeof env.GOOGLE_JWKS_URL === "string" && env.GOOGLE_JWKS_URL.trim()
      ? env.GOOGLE_JWKS_URL.trim()
      : GOOGLE_JWKS_URL;

  const response = await fetchImpl(jwksUrl, {
    method: "GET",
    headers: { Accept: "application/json" },
  });
  if (!response || !response.ok) {
    throw new Error(`Failed to fetch Google JWKS (HTTP ${response ? response.status : "unknown"})`);
  }
  const data = await response.json();
  const keys = data && Array.isArray(data.keys) ? data.keys : [];
  const ttlMs = parseCacheMaxAgeMs(response.headers ? response.headers.get("Cache-Control") : "");
  jwksCache = { keys, expiresAt: now + ttlMs };
  return keys;
}

export async function verifyGoogleIdToken(idToken, env, options = {}) {
  const fetchImpl = options.fetchImpl || fetch;
  const nowMs = typeof options.nowMs === "number" ? options.nowMs : Date.now();

  if (typeof idToken !== "string" || !idToken.trim()) {
    throw new Error("Missing id_token");
  }
  const parts = idToken.trim().split(".");
  if (parts.length !== 3 || !parts[0] || !parts[1] || !parts[2]) {
    throw new Error("Malformed Google ID token");
  }

  let header;
  let payload;
  try {
    header = decodeBase64UrlJson(parts[0]);
    payload = decodeBase64UrlJson(parts[1]);
  } catch {
    throw new Error("Unreadable Google ID token payload");
  }

  if (!header || header.alg !== "RS256" || typeof header.kid !== "string" || !header.kid) {
    throw new Error("Unsupported Google ID token algorithm or missing kid");
  }

  const allowedClientIds = parseAllowedClientIds(env);
  if (allowedClientIds.length === 0) {
    const configErr = new Error("GOOGLE_CLIENT_IDS is not configured on Worker");
    configErr.status = 500;
    throw configErr;
  }

  if (!payload || typeof payload !== "object") {
    throw new Error("Invalid token claims");
  }
  if (!GOOGLE_ISSUERS.has(String(payload.iss || ""))) {
    throw new Error("Invalid Google token issuer");
  }
  const audMatches = Array.isArray(payload.aud)
    ? payload.aud.some((item) => allowedClientIds.includes(String(item)))
    : allowedClientIds.includes(String(payload.aud || ""));
  if (!audMatches) {
    throw new Error("Google token audience mismatch");
  }
  if (typeof payload.exp !== "number" || !Number.isFinite(payload.exp)) {
    throw new Error("Missing Google token expiration");
  }
  if (payload.exp * 1000 <= nowMs - CLOCK_SKEW_MS) {
    throw new Error("Google token has expired");
  }
  if (typeof payload.nbf === "number" && payload.nbf * 1000 > nowMs + CLOCK_SKEW_MS) {
    throw new Error("Google token not active yet");
  }
  if (payload.email_verified !== true) {
    throw new Error("Google account email is not verified");
  }
  if (typeof payload.sub !== "string" || !payload.sub.trim()) {
    throw new Error("Missing Google subject identifier");
  }
  if (typeof payload.email !== "string" || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(payload.email.trim())) {
    throw new Error("Invalid Google account email");
  }

  let keys = await fetchGoogleJwks(env, fetchImpl, false);
  let jwk = keys.find((item) => item && item.kid === header.kid && item.kty === "RSA");
  if (!jwk) {
    keys = await fetchGoogleJwks(env, fetchImpl, true);
    jwk = keys.find((item) => item && item.kid === header.kid && item.kty === "RSA");
  }
  if (!jwk) {
    throw new Error("No matching Google signing key");
  }

  const cryptoKey = await crypto.subtle.importKey(
    "jwk",
    jwk,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"]
  );
  const signingInput = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
  const signature = base64UrlToUint8Array(parts[2]);
  const valid = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", cryptoKey, signature, signingInput);
  if (!valid) {
    throw new Error("Invalid Google ID token signature");
  }

  return {
    sub: payload.sub.trim(),
    email: payload.email.trim().toLowerCase(),
    name: typeof payload.name === "string" ? payload.name.trim().slice(0, 120) : "",
    picture: typeof payload.picture === "string" ? payload.picture.trim().slice(0, 512) : "",
  };
}

function validateLoopbackRedirectUri(rawUri) {
  if (typeof rawUri !== "string" || !rawUri.trim()) {
    return "";
  }
  let parsed;
  try {
    parsed = new URL(rawUri.trim());
  } catch {
    return "";
  }
  if (parsed.protocol !== "http:") {
    return "";
  }
  if (parsed.username || parsed.password) {
    return "";
  }
  const host = parsed.hostname.toLowerCase();
  if (host !== "127.0.0.1" && host !== "localhost") {
    return "";
  }
  return parsed.toString();
}

async function issueSessionForGoogleUser(request, env, googleUser, deviceName, nowMs) {
  const nowIso = new Date(nowMs).toISOString();
  const cleanDevice =
    typeof deviceName === "string" && deviceName.trim() ? deviceName.trim().slice(0, 80) : "PinePlay PC";

  try {
    const existing = await env.DB.prepare("SELECT id FROM users WHERE google_sub = ?1")
      .bind(googleUser.sub)
      .first();
    const subHash = await sha256Hex(googleUser.sub);
    const userId = existing && existing.id ? existing.id : `u_${subHash.slice(0, 24)}`;

    await env.DB.prepare(
      "INSERT INTO users (id, google_sub, email, name, picture, created_at, updated_at) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7) " +
        "ON CONFLICT(google_sub) DO UPDATE SET " +
        "email = excluded.email, name = excluded.name, picture = excluded.picture, updated_at = excluded.updated_at"
    )
      .bind(userId, googleUser.sub, googleUser.email, googleUser.name, googleUser.picture, nowIso, nowIso)
      .run();

    const rawSessionToken = generateRandomTokenHex(32);
    const tokenHash = await sha256Hex(rawSessionToken);
    const expiresAt = new Date(nowMs + SESSION_TTL_DAYS * 24 * 60 * 60 * 1000).toISOString();

    await env.DB.prepare(
      "INSERT INTO sessions (token_hash, user_id, device_name, created_at, expires_at, last_seen_at) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6)"
    )
      .bind(tokenHash, userId, cleanDevice, nowIso, expiresAt, nowIso)
      .run();

    return jsonResponse(
      request,
      {
        session_token: rawSessionToken,
        expires_at: expiresAt,
        user: {
          id: userId,
          email: googleUser.email,
          name: googleUser.name,
          picture: googleUser.picture,
        },
      },
      200
    );
  } catch (err) {
    return jsonResponse(request, { error: "Failed to persist Google session", detail: String(err) }, 500);
  }
}

async function readJsonWithLimit(request, maxBytes) {
  const raw = await request.text();
  const byteLength = new TextEncoder().encode(raw).length;
  if (byteLength > maxBytes) {
    const err = new Error(`Payload too large (max ${maxBytes} bytes)`);
    err.status = 413;
    throw err;
  }
  try {
    return raw ? JSON.parse(raw) : {};
  } catch {
    const err = new Error("Invalid JSON body");
    err.status = 400;
    throw err;
  }
}

async function requireAuthenticatedSession(request, env, nowMs = Date.now()) {
  if (!env || !env.DB) {
    const err = new Error("Database binding DB is not configured");
    err.status = 500;
    throw err;
  }
  const authHeader = request.headers.get("Authorization") || "";
  const match = authHeader.match(/^Bearer\s+(.+)$/i);
  const token = match ? match[1].trim() : "";
  if (!token || token.length < 16) {
    return null;
  }
  const tokenHash = await sha256Hex(token);
  const row = await env.DB.prepare(
    "SELECT s.token_hash, s.user_id, s.expires_at, u.email, u.name, u.picture " +
      "FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token_hash = ?1"
  )
    .bind(tokenHash)
    .first();

  if (!row) {
    return null;
  }
  const expiresMs = Date.parse(row.expires_at);
  if (!Number.isFinite(expiresMs) || expiresMs <= nowMs) {
    await env.DB.prepare("DELETE FROM sessions WHERE token_hash = ?1").bind(tokenHash).run();
    return null;
  }

  return {
    tokenHash,
    userId: row.user_id,
    expiresAt: row.expires_at,
    user: {
      id: row.user_id,
      email: row.email,
      name: row.name || "",
      picture: row.picture || "",
    },
  };
}

function normalizeIsoTimestamp(value) {
  if (typeof value !== "string" || !value.trim()) {
    return null;
  }
  const parsed = Date.parse(value);
  if (!Number.isFinite(parsed)) {
    return null;
  }
  return new Date(parsed).toISOString();
}

function consumeAiRateLimit(userId, nowMs = Date.now()) {
  const existing = aiRateLimitState.get(userId) || [];
  const cutoff = nowMs - AI_RATE_LIMIT_WINDOW_MS;
  const fresh = existing.filter((ts) => ts > cutoff);
  if (fresh.length >= AI_RATE_LIMIT_MAX) {
    const oldest = fresh[0];
    const retryAfterSec = Math.max(1, Math.ceil((oldest + AI_RATE_LIMIT_WINDOW_MS - nowMs) / 1000));
    aiRateLimitState.set(userId, fresh);
    return { allowed: false, retryAfterSec };
  }
  fresh.push(nowMs);
  aiRateLimitState.set(userId, fresh);
  return { allowed: true, retryAfterSec: 0 };
}

function buildGeminiPayload(body) {
  const parts = [];
  if (Array.isArray(body.contents) && body.contents.length > 0) {
    const payload = { contents: body.contents };
    if (body.systemInstruction) {
      payload.systemInstruction =
        typeof body.systemInstruction === "string"
          ? { parts: [{ text: body.systemInstruction }] }
          : body.systemInstruction;
    }
    if (Array.isArray(body.tools) && body.tools.length > 0) {
      payload.tools = body.tools;
    }
    return payload;
  }

  const promptText =
    typeof body.prompt === "string"
      ? body.prompt
      : typeof body.text === "string"
        ? body.text
        : "";
  if (promptText.trim()) {
    parts.push({ text: promptText.trim() });
  }

  if (Array.isArray(body.images)) {
    for (const img of body.images.slice(0, 4)) {
      if (img && typeof img.data === "string" && img.data) {
        parts.push({
          inlineData: {
            mimeType: typeof img.mimeType === "string" && img.mimeType ? img.mimeType : "image/png",
            data: img.data,
          },
        });
      }
    }
  }

  if (body.audio && typeof body.audio.data === "string" && body.audio.data) {
    parts.push({
      inlineData: {
        mimeType:
          typeof body.audio.mimeType === "string" && body.audio.mimeType
            ? body.audio.mimeType
            : "audio/webm",
        data: body.audio.data,
      },
    });
  }

  if (parts.length === 0) {
    const err = new Error("Missing prompt, audio, or image input");
    err.status = 400;
    throw err;
  }

  const payload = {
    contents: [{ role: "user", parts }],
  };
  if (typeof body.systemInstruction === "string" && body.systemInstruction.trim()) {
    payload.systemInstruction = {
      parts: [{ text: body.systemInstruction.trim() }],
    };
  }
  if (Array.isArray(body.tools) && body.tools.length > 0) {
    payload.tools = body.tools;
  }
  return payload;
}

export async function handleRequest(request, env = {}, options = {}) {
  const fetchImpl = options.fetchImpl || fetch;
  const nowMs = typeof options.nowMs === "number" ? options.nowMs : Date.now();
  const method = request.method.toUpperCase();

  if (method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: {
        ...buildCorsHeaders(request),
        "Cache-Control": "no-store",
      },
    });
  }

  const url = new URL(request.url);
  const pathname = url.pathname.replace(/\/+$/, "") || "/";

  if (pathname === "/health") {
    if (method !== "GET") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    return jsonResponse(request, { ok: true, auth_mode: "cloud-google" }, 200);
  }

  if (pathname === "/config") {
    if (method !== "GET") {
      return jsonResponse(
        request,
        { error: "Read-only endpoint. PC server bridge config has been deprecated." },
        405
      );
    }
    const desktopSecret = resolveDesktopClientSecret(env);
    return jsonResponse(
      request,
      {
        ok: true,
        auth_mode: "cloud-google",
        cloud_sync: true,
        vault_url: "",
        updated_at: null,
        oauth_exchange_ready: Boolean(desktopSecret),
        desktop_secret_length: desktopSecret.length,
        google_client_ids_count: parseAllowedClientIds(env).length,
        ios_google_client_id: resolveIosGoogleClientId(env),
        collections: ALLOWED_COLLECTIONS,
      },
      200
    );
  }

  if (pathname === "/auth/google/exchange") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    if (!env || !env.DB) {
      return jsonResponse(request, { error: "Database binding DB is not configured" }, 500);
    }
    let body;
    try {
      body = await readJsonWithLimit(request, 32 * 1024);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }

    const code = typeof body.code === "string" ? body.code.trim() : "";
    const codeVerifier = typeof body.code_verifier === "string" ? body.code_verifier.trim() : "";
    const safeRedirectUri = validateLoopbackRedirectUri(body.redirect_uri);

    if (!code || !codeVerifier) {
      return jsonResponse(request, { error: "Missing code or code_verifier" }, 400);
    }
    if (!safeRedirectUri) {
      return jsonResponse(
        request,
        { error: "redirect_uri must be a valid loopback URL (http://127.0.0.1 or http://localhost)" },
        400
      );
    }

    const allowedClientIds = parseAllowedClientIds(env);
    if (allowedClientIds.length === 0) {
      return jsonResponse(request, { error: "GOOGLE_CLIENT_IDS is not configured on Worker" }, 500);
    }

    const requestedClientId = typeof body.client_id === "string" ? body.client_id.trim() : "";
    const effectiveClientId = requestedClientId || allowedClientIds[0];
    if (!allowedClientIds.includes(effectiveClientId)) {
      return jsonResponse(request, { error: "Google OAuth client_id is not allowed" }, 400);
    }

    const tokenParams = new URLSearchParams({
      code,
      client_id: effectiveClientId,
      code_verifier: codeVerifier,
      redirect_uri: safeRedirectUri,
      grant_type: "authorization_code",
    });
    const clientSecret = resolveDesktopClientSecret(env);
    if (clientSecret) {
      tokenParams.set("client_secret", clientSecret);
    }

    let googleTokenRes;
    try {
      googleTokenRes = await fetchImpl("https://oauth2.googleapis.com/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: tokenParams.toString(),
      });
    } catch (err) {
      return jsonResponse(request, { error: "Failed to contact Google token endpoint", detail: String(err) }, 502);
    }

    const googleTokenJson = await googleTokenRes.json().catch(() => ({}));
    if (!googleTokenRes.ok || !googleTokenJson.id_token) {
      if (!clientSecret) {
        return jsonResponse(
          request,
          {
            error:
              "Máy chủ Cloudflare thiếu Secret GOOGLE_DESKTOP_CLIENT_SECRET (source=cloudflare, secretLength=0). Hãy kiểm tra tên Secret và bấm Deploy lại Worker.",
            code: "worker_client_secret_missing",
            source: "cloudflare",
            secretLength: 0,
            google_error: String(googleTokenJson.error || ""),
            google_error_description: String(googleTokenJson.error_description || ""),
          },
          500
        );
      }
      const maskedMsg = formatMaskedGoogleTokenError("cloudflare", clientSecret.length, googleTokenJson);
      return jsonResponse(
        request,
        {
          error: maskedMsg,
          source: "cloudflare",
          secretLength: clientSecret.length,
          google_error: String(googleTokenJson.error || ""),
          google_error_description: String(googleTokenJson.error_description || ""),
        },
        401
      );
    }

    let googleUser;
    try {
      googleUser = await verifyGoogleIdToken(googleTokenJson.id_token, env, { fetchImpl, nowMs });
    } catch (err) {
      return jsonResponse(request, { error: err.message || "Unauthorized" }, err.status || 401);
    }

    return issueSessionForGoogleUser(request, env, googleUser, body.device_name, nowMs);
  }

  if (pathname === "/auth/google") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    if (!env || !env.DB) {
      return jsonResponse(request, { error: "Database binding DB is not configured" }, 500);
    }
    let body;
    try {
      body = await readJsonWithLimit(request, 64 * 1024);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }

    let googleUser;
    try {
      googleUser = await verifyGoogleIdToken(body.id_token, env, { fetchImpl, nowMs });
    } catch (err) {
      return jsonResponse(request, { error: err.message || "Unauthorized" }, err.status || 401);
    }

    return issueSessionForGoogleUser(request, env, googleUser, body.device_name, nowMs);
  }

  if (pathname === "/me") {
    if (method !== "GET") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }

    const result = await env.DB.prepare(
      "SELECT collection, COUNT(*) AS cnt FROM user_sync_items WHERE user_id = ?1 AND deleted = 0 GROUP BY collection"
    )
      .bind(session.userId)
      .all();

    const counts = {};
    for (const col of ALLOWED_COLLECTIONS) {
      counts[col] = 0;
    }
    let totalItems = 0;
    for (const row of (result && result.results) || []) {
      const col = String(row.collection || "");
      const countVal = Number(row.cnt || 0);
      if (ALLOWED_COLLECTION_SET.has(col)) {
        counts[col] = countVal;
        totalItems += countVal;
      }
    }

    return jsonResponse(
      request,
      {
        user: session.user,
        counts,
        total_items: totalItems,
        collections: ALLOWED_COLLECTIONS,
      },
      200
    );
  }

  if (pathname === "/auth/logout") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    await env.DB.prepare("DELETE FROM sessions WHERE token_hash = ?1").bind(session.tokenHash).run();
    return jsonResponse(request, { ok: true }, 200);
  }

  if (pathname === "/account") {
    if (method !== "DELETE") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }

    // Never trust user_id/email supplied by client: strictly delete authenticated session.userId
    await env.DB.batch([
      env.DB.prepare("DELETE FROM sessions WHERE user_id = ?1").bind(session.userId),
      env.DB.prepare("DELETE FROM user_sync_items WHERE user_id = ?1").bind(session.userId),
      env.DB.prepare("DELETE FROM users WHERE id = ?1").bind(session.userId),
    ]);
    try {
      await env.DB.prepare("DELETE FROM remote_device_commands WHERE user_id = ?1").bind(session.userId).run();
    } catch {
      // Ignore if optional table is absent in legacy test mocks
    }
    try {
      await env.DB.prepare("DELETE FROM remote_webrtc_signals WHERE user_id = ?1").bind(session.userId).run();
    } catch {
      // Ignore if optional table is absent before migration 0003
    }

    return jsonResponse(request, { ok: true, deleted_user_id: session.userId }, 200);
  }

  if (pathname === "/sync") {
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }

    if (method === "GET") {
      const collection = url.searchParams.get("collection") || "";
      const sinceRaw = url.searchParams.get("since") || "";
      if (collection && !ALLOWED_COLLECTION_SET.has(collection)) {
        return jsonResponse(request, { error: "Unsupported sync collection" }, 400);
      }
      const sinceIso = sinceRaw ? normalizeIsoTimestamp(sinceRaw) : "";
      if (sinceRaw && !sinceIso) {
        return jsonResponse(request, { error: "Invalid since timestamp" }, 400);
      }

      let sql =
        "SELECT collection, item_id, payload_json, updated_at, deleted FROM user_sync_items WHERE user_id = ?1";
      const bindings = [session.userId];
      if (collection) {
        bindings.push(collection);
        sql += ` AND collection = ?${bindings.length}`;
      }
      if (sinceIso) {
        bindings.push(sinceIso);
        sql += ` AND updated_at > ?${bindings.length}`;
      }
      sql += " ORDER BY updated_at ASC LIMIT 500";

      const queryRes = await env.DB.prepare(sql).bind(...bindings).all();
      const items = ((queryRes && queryRes.results) || []).map((row) => {
        let payload = {};
        try {
          payload = JSON.parse(row.payload_json || "{}");
        } catch {
          payload = {};
        }
        return {
          collection: row.collection,
          item_id: row.item_id,
          payload,
          updated_at: row.updated_at,
          deleted: Boolean(row.deleted),
        };
      });

      return jsonResponse(
        request,
        {
          server_time: new Date(nowMs).toISOString(),
          items,
        },
        200
      );
    }

    if (method === "POST") {
      let body;
      try {
        body = await readJsonWithLimit(request, SYNC_MAX_BODY_BYTES);
      } catch (err) {
        return jsonResponse(request, { error: err.message }, err.status || 400);
      }

      const rawItems = Array.isArray(body.items) ? body.items : null;
      if (!rawItems) {
        return jsonResponse(request, { error: "Missing items array" }, 400);
      }
      if (rawItems.length > SYNC_MAX_ITEMS) {
        return jsonResponse(
          request,
          { error: `Too many sync items in one batch (max ${SYNC_MAX_ITEMS})` },
          400
        );
      }

      const normalized = [];
      for (const item of rawItems) {
        if (!item || typeof item !== "object") {
          return jsonResponse(request, { error: "Invalid sync item entry" }, 400);
        }
        const collection = String(item.collection || "").trim();
        const itemId = String(item.item_id || "").trim();
        const updatedAt = normalizeIsoTimestamp(item.updated_at) || new Date(nowMs).toISOString();
        const deletedFlag = item.deleted ? 1 : 0;

        if (!ALLOWED_COLLECTION_SET.has(collection)) {
          return jsonResponse(request, { error: `Unsupported collection: ${collection}` }, 400);
        }
        if (!itemId || itemId.length > 128) {
          return jsonResponse(request, { error: "Invalid item_id" }, 400);
        }

        let payloadObj = deletedFlag ? {} : item.payload || {};
        if (!deletedFlag && collection === "remote_commands") {
          const check = normalizeRemoteCommandEnvelope(payloadObj, updatedAt);
          if (check.blocked) {
            return jsonResponse(
              request,
              {
                ok: false,
                blocked: true,
                action: "unsupported",
                risk_tier: "red",
                error: check.envelope.args.reason,
              },
              403
            );
          }
          payloadObj = check.envelope;
        }
        const payloadJson = JSON.stringify(payloadObj);
        if (new TextEncoder().encode(payloadJson).length > SYNC_MAX_ITEM_BYTES) {
          return jsonResponse(
            request,
            { error: `Sync item ${collection}/${itemId} exceeds ${SYNC_MAX_ITEM_BYTES} bytes` },
            413
          );
        }

        normalized.push({ collection, itemId, payloadJson, updatedAt, deletedFlag });
      }

      if (normalized.length > 0) {
        const statements = normalized.map((entry) =>
          env.DB.prepare(
            "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
              "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
              "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
              "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted " +
              "WHERE excluded.updated_at > user_sync_items.updated_at " +
              "OR (excluded.updated_at = user_sync_items.updated_at AND excluded.deleted >= user_sync_items.deleted)"
          ).bind(
            session.userId,
            entry.collection,
            entry.itemId,
            entry.payloadJson,
            entry.updatedAt,
            entry.deletedFlag
          )
        );
        await env.DB.batch(statements);
      }

      return jsonResponse(
        request,
        {
          ok: true,
          server_time: new Date(nowMs).toISOString(),
          received: normalized.length,
        },
        200
      );
    }

    return jsonResponse(request, { error: "Method Not Allowed" }, 405);
  }

  if (pathname === "/ai/gemini") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }

    const rate = consumeAiRateLimit(session.userId, nowMs);
    if (!rate.allowed) {
      return jsonResponse(
        request,
        {
          error: "Rate limit exceeded. Please wait before sending another AI request.",
          code: "rate_limited",
          retry_after_sec: rate.retryAfterSec,
        },
        429,
        { "Retry-After": String(rate.retryAfterSec) }
      );
    }

    const geminiApiKey = env && typeof env.GEMINI_API_KEY === "string" ? env.GEMINI_API_KEY.trim() : "";
    if (!geminiApiKey) {
      return jsonResponse(
        request,
        {
          error: "GEMINI_API_KEY secret is not configured on Worker",
          code: "ai_unconfigured",
        },
        503
      );
    }

    let body;
    try {
      body = await readJsonWithLimit(request, AI_MAX_BODY_BYTES);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }

    let geminiPayload;
    try {
      geminiPayload = buildGeminiPayload(body);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }

    const mode = body.mode === "deep" ? "deep" : "fast";
    const preferredModel =
      mode === "deep"
        ? (env.GEMINI_MODEL_DEEP || "gemini-pro-latest").trim()
        : (env.GEMINI_MODEL_FAST || "gemini-flash-latest").trim();
    const fallbackModels =
      mode === "deep"
        ? ["gemini-pro-latest", "gemini-flash-latest", "gemini-2.5-flash-lite"]
        : ["gemini-flash-latest", "gemini-2.5-flash-lite", "gemini-2.0-flash"];
    const candidateModels = [preferredModel, ...fallbackModels].filter(
      (m, idx, arr) => Boolean(m) && arr.indexOf(m) === idx
    );

    let upstream = null;
    let errorText = "";
    for (const model of candidateModels) {
      const geminiEndpoint =
        `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:streamGenerateContent?alt=sse`;
      upstream = await fetchImpl(geminiEndpoint, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": geminiApiKey,
        },
        body: JSON.stringify(geminiPayload),
      });
      if (upstream && upstream.ok) break;
      errorText = upstream ? await upstream.text().catch(() => "") : "";
      if (!upstream || upstream.status !== 404) break;
    }

    if (!upstream || !upstream.ok) {
      const status = upstream ? upstream.status : 502;
      return jsonResponse(
        request,
        {
          error: "Gemini upstream request failed",
          status,
          detail: errorText.slice(0, 500),
        },
        status >= 400 && status < 600 ? status : 502
      );
    }

    return new Response(upstream.body, {
      status: 200,
      headers: {
        "Content-Type": upstream.headers.get("Content-Type") || "text/event-stream; charset=utf-8",
        "Cache-Control": "no-store",
        ...buildCorsHeaders(request),
      },
    });
  }

  if (pathname === "/youtube/search") {
    if (method !== "GET") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    const query = (url.searchParams.get("q") || "").trim().slice(0, 200);
    if (!query) {
      return jsonResponse(request, { error: "Missing search query" }, 400);
    }

    try {
      const searchRes = await fetchImpl("https://www.youtube.com/youtubei/v1/search?prettyPrint=false", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Accept-Language": "vi-VN,vi;q=0.9,en;q=0.8",
          "User-Agent":
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15",
        },
        body: JSON.stringify({
          context: {
            client: {
              clientName: "WEB",
              clientVersion: "2.20241120.01.00",
              hl: "vi",
              gl: "VN",
            },
          },
          query,
        }),
      });
      if (!searchRes || !searchRes.ok) {
        return jsonResponse(
          request,
          { ok: false, error: `Search upstream HTTP ${searchRes ? searchRes.status : 502}`, items: [] },
          502
        );
      }
      const data = await searchRes.json().catch(() => null);
      const items = [];
      const seen = new Set();

      const readText = (obj) => {
        if (!obj || typeof obj !== "object") return "";
        if (typeof obj.simpleText === "string") return obj.simpleText;
        if (Array.isArray(obj.runs)) {
          return obj.runs.map((r) => (r && typeof r.text === "string" ? r.text : "")).join("");
        }
        return "";
      };

      const visit = (node) => {
        if (!node || items.length >= 20) return;
        if (Array.isArray(node)) {
          for (const el of node) visit(el);
          return;
        }
        if (typeof node === "object") {
          if (node.videoRenderer && typeof node.videoRenderer === "object") {
            const vr = node.videoRenderer;
            const id = typeof vr.videoId === "string" ? vr.videoId.trim() : "";
            const title = readText(vr.title);
            if (/^[A-Za-z0-9_-]{11}$/.test(id) && title && !seen.has(id)) {
              seen.add(id);
              const ownerObj = vr.ownerText || vr.longBylineText;
              const channelTitle = readText(ownerObj) || "YouTube";
              let channelId = null;
              if (ownerObj && Array.isArray(ownerObj.runs)) {
                for (const r of ownerObj.runs) {
                  const bid = r && r.navigationEndpoint && r.navigationEndpoint.browseEndpoint && r.navigationEndpoint.browseEndpoint.browseId;
                  if (typeof bid === "string" && bid) {
                    channelId = bid;
                    break;
                  }
                }
              }
              const thumbs = vr.thumbnail && Array.isArray(vr.thumbnail.thumbnails) ? vr.thumbnail.thumbnails : [];
              const rawThumb = thumbs.length ? String(thumbs[thumbs.length - 1].url || "") : "";
              const thumbUrl = rawThumb.startsWith("//")
                ? `https:${rawThumb}`
                : rawThumb || `https://i.ytimg.com/vi/${id}/hqdefault.jpg`;
              const avatarThumbs =
                vr.channelThumbnailSupportedRenderers &&
                vr.channelThumbnailSupportedRenderers.channelThumbnailWithLinkRenderer &&
                vr.channelThumbnailSupportedRenderers.channelThumbnailWithLinkRenderer.thumbnail &&
                vr.channelThumbnailSupportedRenderers.channelThumbnailWithLinkRenderer.thumbnail.thumbnails;
              const rawAvatar =
                Array.isArray(avatarThumbs) && avatarThumbs.length
                  ? String(avatarThumbs[avatarThumbs.length - 1].url || "")
                  : "";
              const avatarUrl = rawAvatar ? (rawAvatar.startsWith("//") ? `https:${rawAvatar}` : rawAvatar) : null;

              items.push({
                id,
                title,
                channelTitle,
                thumbnailURL: thumbUrl,
                publishedAt: readText(vr.publishedTimeText),
                channelId,
                viewCountText: readText(vr.shortViewCountText) || readText(vr.viewCountText) || null,
                durationText: readText(vr.lengthText) || null,
                channelAvatarURL: avatarUrl,
              });
            }
          }
          for (const val of Object.values(node)) {
            if (items.length >= 20) break;
            if (val && typeof val === "object") visit(val);
          }
        }
      };

      visit(data);
      return jsonResponse(request, { ok: true, items }, 200);
    } catch (err) {
      return jsonResponse(request, { ok: false, error: String(err), items: [] }, 502);
    }
  }

  if (pathname === "/remote/command") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    let body;
    try {
      body = await readJsonWithLimit(request, 64 * 1024);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }
    if (!body || !String(body.action || "").trim()) {
      return jsonResponse(request, { error: "Missing action" }, 400);
    }
    const nowIso = new Date(nowMs).toISOString();
    const check = normalizeRemoteCommandEnvelope(body, nowIso);
    if (check.blocked) {
      return jsonResponse(
        request,
        { ok: false, blocked: true, action: "unsupported", risk_tier: "red", error: check.envelope.args.reason },
        403
      );
    }
    const commandId = String(body.command_id || `cmd_${crypto.randomUUID()}`).slice(0, 128);
    const payload = { ...check.envelope, command_id: commandId };
    await env.DB.prepare(
      "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
        "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
        "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted " +
        "WHERE excluded.updated_at >= user_sync_items.updated_at"
    )
      .bind(session.userId, "remote_commands", commandId, JSON.stringify(payload), nowIso, 0)
      .run();
    return jsonResponse(request, { ok: true, command_id: commandId, command: payload }, 200);
  }

  if (pathname === "/remote/commands") {
    if (method !== "GET") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    const statusFilter = (url.searchParams.get("status") || "").trim();
    const queryRes = await env.DB.prepare(
      "SELECT collection, item_id, payload_json, updated_at, deleted FROM user_sync_items WHERE user_id = ?1 AND collection = ?2 ORDER BY updated_at ASC LIMIT 500"
    )
      .bind(session.userId, "remote_commands")
      .all();
    const commands = ((queryRes && queryRes.results) || [])
      .filter((row) => !row.deleted)
      .map((row) => {
        try {
          return { command_id: row.item_id, ...JSON.parse(row.payload_json || "{}") };
        } catch {
          return { command_id: row.item_id };
        }
      })
      .filter((cmd) => !statusFilter || cmd.status === statusFilter);
    return jsonResponse(request, { ok: true, commands }, 200);
  }

  if (pathname === "/remote/confirm") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    let body;
    try {
      body = await readJsonWithLimit(request, 16 * 1024);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }
    const commandId = String(body?.command_id || "").trim();
    const approved = Boolean(body?.approved);
    if (!commandId) {
      return jsonResponse(request, { error: "Missing command_id" }, 400);
    }
    const nowIso = new Date(nowMs).toISOString();
    const listRes = await env.DB.prepare(
      "SELECT collection, item_id, payload_json, updated_at, deleted FROM user_sync_items WHERE user_id = ?1 AND collection = ?2 ORDER BY updated_at ASC LIMIT 500"
    )
      .bind(session.userId, "remote_commands")
      .all();
    const row = ((listRes && listRes.results) || []).find((r) => r.item_id === commandId && !r.deleted);
    if (!row) {
      return jsonResponse(request, { error: "Command not found" }, 404);
    }
    let prev = {};
    try {
      prev = JSON.parse(row.payload_json || "{}");
    } catch {
      prev = {};
    }
    const nextPayload = {
      ...prev,
      status: approved ? "confirmed" : "cancelled",
      confirmed_by: body?.source_device === "pc" ? "pc" : "mobile",
      updated_at: nowIso,
    };
    await env.DB.prepare(
      "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
        "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
        "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted " +
        "WHERE excluded.updated_at >= user_sync_items.updated_at"
    )
      .bind(session.userId, "remote_commands", commandId, JSON.stringify(nextPayload), nowIso, 0)
      .run();
    return jsonResponse(request, { ok: true, command: nextPayload }, 200);
  }

  if (pathname === "/router/feedback") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    let body;
    try {
      body = await readJsonWithLimit(request, 32 * 1024);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }
    const feedback = String(body?.feedback || "").trim();
    const logId = String(body?.log_id || "").trim();
    if (!logId || !["ok", "bad", "cancelled", "corrected"].includes(feedback)) {
      return jsonResponse(request, { error: "Invalid log_id or feedback" }, 400);
    }
    const nowIso = new Date(nowMs).toISOString();
    const fbId = `fb_${crypto.randomUUID()}`;
    const payload = {
      feedback_id: fbId,
      log_id: logId,
      feedback,
      note: body?.note ? String(body.note).slice(0, 600) : null,
      source_device: body?.source_device === "pc" ? "pc" : "mobile",
      schema_version: Number(body?.schema_version || CONTRACT_SCHEMA_VERSION),
      extra: body?.extra && typeof body.extra === "object" ? body.extra : null,
      created_at: nowIso,
    };
    await env.DB.prepare(
      "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
        "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
        "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted " +
        "WHERE excluded.updated_at >= user_sync_items.updated_at"
    )
      .bind(session.userId, "router_feedback", fbId, JSON.stringify(payload), nowIso, 0)
      .run();
    return jsonResponse(request, { ok: true, feedback_id: fbId, record: payload }, 200);
  }

  if (pathname === "/device/status") {
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    if (method === "GET") {
      const listRes = await env.DB.prepare(
        "SELECT collection, item_id, payload_json, updated_at, deleted FROM user_sync_items WHERE user_id = ?1 AND collection = ?2 ORDER BY updated_at ASC LIMIT 500"
      )
        .bind(session.userId, "device_status")
        .all();
      const rows = ((listRes && listRes.results) || []).filter((r) => !r.deleted);
      const latest = rows.length > 0 ? rows[rows.length - 1] : null;
      let status = null;
      if (latest) {
        try {
          status = JSON.parse(latest.payload_json || "{}");
        } catch {
          status = null;
        }
      }
      return jsonResponse(request, { ok: true, status }, 200);
    }
    if (method === "POST") {
      let body;
      try {
        body = await readJsonWithLimit(request, 16 * 1024);
      } catch (err) {
        return jsonResponse(request, { error: err.message }, err.status || 400);
      }
      const nowIso = new Date(nowMs).toISOString();
      const payload = {
        schema_version: Number(body?.schema_version || CONTRACT_SCHEMA_VERSION),
        source_device: body?.source_device === "mobile" ? "mobile" : "pc",
        hw_tier: String(body?.hw_tier || "cloud_only"),
        model_version: String(body?.model_version || "none"),
        status_label: String(body?.status_label || "Đang dùng gợi ý web"),
        free_ram_mb: Number.isFinite(Number(body?.free_ram_mb)) ? Number(body.free_ram_mb) : null,
        total_ram_mb: Number.isFinite(Number(body?.total_ram_mb)) ? Number(body.total_ram_mb) : null,
        vram_total_mb: Number.isFinite(Number(body?.vram_total_mb)) ? Number(body.vram_total_mb) : 0,
        has_router_model: Boolean(body?.has_router_model),
        updated_at: nowIso,
      };
      await env.DB.prepare(
        "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) " +
          "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " +
          "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET " +
          "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted " +
          "WHERE excluded.updated_at >= user_sync_items.updated_at"
      )
        .bind(session.userId, "device_status", "pc_primary", JSON.stringify(payload), nowIso, 0)
        .run();
      return jsonResponse(request, { ok: true, status: payload }, 200);
    }
    return jsonResponse(request, { error: "Method Not Allowed" }, 405);
  }

  // --- Remote PC Screen Signaling & Command Queue (/api/remote/*) ---
  if (pathname === "/api/remote/command") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    let body;
    try {
      body = await readJsonWithLimit(request, 64 * 1024);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }

    const userText = String(body?.text || body?.user_text || "").trim().slice(0, 600);
    const rawAction = String(body?.action || "").trim();
    const action = rawAction || (userText ? "chat_command" : "");
    if (!action) {
      return jsonResponse(request, { error: "Missing text or action" }, 400);
    }

    const args = body?.args && typeof body.args === "object" && !Array.isArray(body.args) ? body.args : {};
    const sourceDevice = body?.source_device === "pc" ? "pc" : "mobile";
    const chatBrainMode = ["auto", "local_fast", "local_pro", "cloud"].includes(body?.chat_brain_mode)
      ? body.chat_brain_mode
      : "auto";
    const nowIso = new Date(nowMs).toISOString();
    const commandId = String(body?.command_id || `rcmd_${crypto.randomUUID()}`).slice(0, 128);

    // Hard red-tier protection before storing anything in D1
    const isRed =
      action === "unsupported" ||
      hasRemoteRedPattern(JSON.stringify(args)) ||
      hasRemoteRedPattern(userText);
    if (isRed) {
      const blockedReason = "Lệnh chạm tới đường dẫn bí mật hoặc thao tác hệ thống nguy hiểm bị chặn cứng.";
      return jsonResponse(
        request,
        {
          ok: false,
          blocked: true,
          command_id: commandId,
          action: "unsupported",
          risk_tier: "red",
          requires_confirm: false,
          status: "blocked",
          error: blockedReason,
        },
        403
      );
    }

    const isYellow = REMOTE_YELLOW_ACTIONS.has(action);
    const riskTier = isYellow ? "yellow" : "green";
    const requiresConfirm = isYellow ? 1 : 0;
    const status = isYellow ? "pending_confirm" : "queued";
    const argsJson = serializeRemoteCommandArgs(args, {
      user_text: userText,
      chat_brain_mode: chatBrainMode,
      resolved_action: action === "chat_command" ? "" : action,
    });

    await env.DB.prepare(
      "INSERT INTO remote_device_commands (command_id, user_id, schema_version, source_device, action, args_json, risk_tier, requires_confirm, status, result_text, created_at, updated_at) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12) " +
        "ON CONFLICT(command_id) DO UPDATE SET " +
        "action = excluded.action, args_json = excluded.args_json, risk_tier = excluded.risk_tier, " +
        "requires_confirm = excluded.requires_confirm, status = excluded.status, result_text = excluded.result_text, updated_at = excluded.updated_at " +
        "WHERE remote_device_commands.user_id = excluded.user_id"
    )
      .bind(
        commandId,
        session.userId,
        CONTRACT_SCHEMA_VERSION,
        sourceDevice,
        action,
        argsJson,
        riskTier,
        requiresConfirm,
        status,
        null,
        nowIso,
        nowIso
      )
      .run();

    const row = formatRemoteCommandRow({
      command_id: commandId,
      user_id: session.userId,
      schema_version: CONTRACT_SCHEMA_VERSION,
      source_device: sourceDevice,
      action,
      args_json: argsJson,
      risk_tier: riskTier,
      requires_confirm: requiresConfirm,
      status,
      result_text: null,
      created_at: nowIso,
      updated_at: nowIso,
    });
    return jsonResponse(request, { ok: true, command_id: commandId, command: row }, 200);
  }

  const singleCmdMatch = pathname.match(/^\/api\/remote\/command\/([^/]+)$/);
  if (singleCmdMatch) {
    if (method !== "GET") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    const commandId = decodeURIComponent(singleCmdMatch[1] || "").trim();
    if (!commandId) {
      return jsonResponse(request, { error: "Missing command_id" }, 400);
    }
    const row = await env.DB.prepare(
      "SELECT command_id, user_id, schema_version, source_device, action, args_json, risk_tier, requires_confirm, status, result_text, created_at, updated_at " +
        "FROM remote_device_commands WHERE command_id = ?1 AND user_id = ?2"
    )
      .bind(commandId, session.userId)
      .first();
    if (!row) {
      return jsonResponse(request, { error: "Command not found" }, 404);
    }
    return jsonResponse(request, { ok: true, command: formatRemoteCommandRow(row) }, 200);
  }

  if (pathname === "/api/remote/pending") {
    if (method !== "GET") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    const wantAll = url.searchParams.get("all") === "1";
    const statusFilter = (url.searchParams.get("status") || "").trim();
    let res;
    if (wantAll) {
      res = await env.DB.prepare(
        "SELECT command_id, user_id, schema_version, source_device, action, args_json, risk_tier, requires_confirm, status, result_text, created_at, updated_at " +
          "FROM remote_device_commands WHERE user_id = ?1 ORDER BY created_at DESC LIMIT 40"
      )
        .bind(session.userId)
        .all();
      const rows = ((res && res.results) || []).map(formatRemoteCommandRow).reverse();
      return jsonResponse(request, { ok: true, commands: rows }, 200);
    }
    if (statusFilter) {
      res = await env.DB.prepare(
        "SELECT command_id, user_id, schema_version, source_device, action, args_json, risk_tier, requires_confirm, status, result_text, created_at, updated_at " +
          "FROM remote_device_commands WHERE user_id = ?1 AND status = ?2 ORDER BY created_at ASC LIMIT 30"
      )
        .bind(session.userId, statusFilter)
        .all();
    } else {
      res = await env.DB.prepare(
        "SELECT command_id, user_id, schema_version, source_device, action, args_json, risk_tier, requires_confirm, status, result_text, created_at, updated_at " +
          "FROM remote_device_commands WHERE user_id = ?1 AND status IN ('queued', 'confirmed') ORDER BY created_at ASC LIMIT 30"
      )
        .bind(session.userId)
        .all();
    }
    const commands = ((res && res.results) || []).map(formatRemoteCommandRow);
    return jsonResponse(request, { ok: true, commands }, 200);
  }

  if (pathname === "/api/remote/ack") {
    if (method !== "POST") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }
    let body;
    try {
      body = await readJsonWithLimit(request, 32 * 1024);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 400);
    }
    const commandId = String(body?.command_id || "").trim();
    if (!commandId) {
      return jsonResponse(request, { error: "Missing command_id" }, 400);
    }
    const existingRow = await env.DB.prepare(
      "SELECT command_id, user_id, schema_version, source_device, action, args_json, risk_tier, requires_confirm, status, result_text, created_at, updated_at " +
        "FROM remote_device_commands WHERE command_id = ?1 AND user_id = ?2"
    )
      .bind(commandId, session.userId)
      .first();
    if (!existingRow) {
      return jsonResponse(request, { error: "Command not found" }, 404);
    }

    const prev = formatRemoteCommandRow(existingRow);
    const nowIso = new Date(nowMs).toISOString();
    const actor = body?.source_device === "pc" ? "pc" : "mobile";

    let nextStatus = prev.status;
    let nextRiskTier = prev.risk_tier;
    let nextRequiresConfirm = prev.requires_confirm ? 1 : 0;
    let nextResultText = prev.result_text;
    let nextAction = prev.action;
    let nextArgs = prev.args;
    const nextMeta = {
      user_text: prev.user_text,
      chat_brain_mode: prev.chat_brain_mode,
      resolved_action: prev.resolved_action,
      pending_action: prev.pending_action,
      confirm_details: prev.confirm_details,
      source_label: prev.source_label,
      downgraded_reason: prev.downgraded_reason,
      approved_by: prev.approved_by,
    };

    if (typeof body?.approved === "boolean") {
      if (prev.risk_tier === "red" || prev.status === "blocked") {
        return jsonResponse(
          request,
          { ok: false, blocked: true, error: "Lệnh Đỏ đã bị chặn cứng, không thể phê duyệt." },
          403
        );
      }
      if (body.approved) {
        nextStatus = "confirmed";
        nextMeta.approved_by = actor;
      } else {
        nextStatus = "cancelled";
        nextResultText = body?.result_text ? String(body.result_text).slice(0, 4000) : "Đã hủy thao tác.";
        nextMeta.approved_by = actor;
      }
    } else {
      const requestedStatus = String(body?.status || "").trim();
      if (!ALLOWED_ACK_STATUSES.has(requestedStatus)) {
        return jsonResponse(request, { error: "Invalid ack status" }, 400);
      }
      nextStatus = requestedStatus;
      if (nextStatus === "pending_confirm") {
        nextRiskTier = "yellow";
        nextRequiresConfirm = 1;
      } else if (nextStatus === "blocked") {
        nextRiskTier = "red";
        nextRequiresConfirm = 0;
      } else {
        if (body?.risk_tier === "yellow" || body?.risk_tier === "red" || body?.risk_tier === "green") {
          nextRiskTier = body.risk_tier;
        }
        nextRequiresConfirm = body?.requires_confirm ? 1 : 0;
      }
      if (typeof body?.result_text === "string") {
        nextResultText = body.result_text.slice(0, 6000);
      }
      if (typeof body?.resolved_action === "string" && body.resolved_action.trim()) {
        nextMeta.resolved_action = body.resolved_action.trim().slice(0, 80);
      }
      if (body?.pending_action && typeof body.pending_action === "object" && !Array.isArray(body.pending_action)) {
        nextMeta.pending_action = body.pending_action;
        if (typeof body.pending_action.action === "string" && body.pending_action.action.trim()) {
          nextAction = body.pending_action.action.trim();
        }
        if (body.pending_action.args && typeof body.pending_action.args === "object") {
          nextArgs = body.pending_action.args;
        }
      }
      if (typeof body?.confirm_details === "string") {
        nextMeta.confirm_details = body.confirm_details.slice(0, 4000);
      }
      if (typeof body?.source_label === "string") {
        nextMeta.source_label = body.source_label.slice(0, 80);
      }
      if (typeof body?.downgraded_reason === "string" || body?.downgraded_reason === null) {
        nextMeta.downgraded_reason = body.downgraded_reason;
      }
    }

    const nextArgsJson = serializeRemoteCommandArgs(nextArgs, nextMeta);
    await env.DB.prepare(
      "UPDATE remote_device_commands SET action = ?1, args_json = ?2, risk_tier = ?3, requires_confirm = ?4, status = ?5, result_text = ?6, updated_at = ?7 " +
        "WHERE command_id = ?8 AND user_id = ?9"
    )
      .bind(
        nextAction,
        nextArgsJson,
        nextRiskTier,
        nextRequiresConfirm,
        nextStatus,
        nextResultText,
        nowIso,
        commandId,
        session.userId
      )
      .run();

    const updated = formatRemoteCommandRow({
      ...existingRow,
      action: nextAction,
      args_json: nextArgsJson,
      risk_tier: nextRiskTier,
      requires_confirm: nextRequiresConfirm,
      status: nextStatus,
      result_text: nextResultText,
      updated_at: nowIso,
    });
    return jsonResponse(request, { ok: true, command: updated }, 200);
  }

  if (pathname === "/api/remote/signal") {
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }

    const storeMode = await purgeExpiredSignals(env, nowMs);

    if (method === "POST") {
      let body;
      try {
        body = await readJsonWithLimit(request, SIGNAL_MAX_BODY_BYTES);
      } catch (err) {
        return jsonResponse(request, { error: err.message }, err.status || 400);
      }
      const kind = String(body?.kind || "").trim();
      const sender = body?.sender === "pc" ? "pc" : "mobile";
      const target = ALLOWED_SIGNAL_ENDPOINTS.has(body?.target)
        ? body.target
        : sender === "pc"
          ? "mobile"
          : "pc";
      const sessionId = String(body?.session_id || "").trim().slice(0, 80);
      if (!ALLOWED_SIGNAL_KINDS.has(kind)) {
        return jsonResponse(request, { error: "Invalid signal kind" }, 400);
      }
      if (!sessionId) {
        return jsonResponse(request, { error: "Missing session_id" }, 400);
      }
      const payload = body?.payload && typeof body.payload === "object" && !Array.isArray(body.payload)
        ? body.payload
        : {};
      const payloadJson = JSON.stringify(payload);
      if (MEDIA_FRAME_FORBIDDEN_RE.test(payloadJson)) {
        return jsonResponse(
          request,
          { error: "Video frames or screenshots are forbidden in signaling storage." },
          400
        );
      }
      if (kind === "hangup") {
        await deleteSessionSignals(env, session.userId, sessionId, storeMode);
      }
      const signalId = `sig_${crypto.randomUUID()}`;
      const expiresAt = nowMs + SIGNAL_TTL_MS;
      const createdAt = new Date(nowMs).toISOString();
      await insertSignalRecord(
        env,
        {
          signal_id: signalId,
          user_id: session.userId,
          session_id: sessionId,
          sender,
          target,
          kind,
          payload_json: payloadJson,
          expires_at: expiresAt,
          created_at: createdAt,
        },
        storeMode
      );
      return jsonResponse(
        request,
        { ok: true, signal_id: signalId, expires_at: expiresAt, ttl_sec: 60 },
        200
      );
    }

    if (method === "GET") {
      const target = String(url.searchParams.get("target") || "").trim();
      if (!ALLOWED_SIGNAL_ENDPOINTS.has(target)) {
        return jsonResponse(request, { error: "Invalid target (expected pc or mobile)" }, 400);
      }
      const sessionId = (url.searchParams.get("session_id") || "").trim().slice(0, 80);
      const consume = url.searchParams.get("consume") !== "0";
      const signals = await fetchSignalRecords(env, {
        userId: session.userId,
        target,
        sessionId,
        nowMs,
        consume,
        storeMode,
      });
      return jsonResponse(
        request,
        { ok: true, signals, server_time: new Date(nowMs).toISOString(), ttl_sec: 60 },
        200
      );
    }

    return jsonResponse(request, { error: "Method Not Allowed" }, 405);
  }

  if (pathname === "/api/remote/ice-servers") {
    if (method !== "GET") {
      return jsonResponse(request, { error: "Method Not Allowed" }, 405);
    }
    let session;
    try {
      session = await requireAuthenticatedSession(request, env, nowMs);
    } catch (err) {
      return jsonResponse(request, { error: err.message }, err.status || 500);
    }
    if (!session) {
      return jsonResponse(request, { error: "Unauthorized" }, 401);
    }

    const turnTokenId = sanitizeSecretString(env && env.TURN_TOKEN_ID);
    const turnApiToken = sanitizeSecretString(env && env.TURN_API_TOKEN);
    const expiresAtIso = new Date(nowMs + ICE_CREDENTIAL_TTL_SEC * 1000).toISOString();
    let upstreamWarning = false;

    if (turnTokenId && turnApiToken) {
      try {
        const cfEndpoint =
          `https://rtc.live.cloudflare.com/v1/turn/keys/${encodeURIComponent(turnTokenId)}/credentials/generate-ice-servers`;
        const cfRes = await fetchImpl(cfEndpoint, {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${turnApiToken}`,
          },
          body: JSON.stringify({ ttl: ICE_CREDENTIAL_TTL_SEC }),
        });
        if (cfRes && cfRes.ok) {
          const cfJson = await cfRes.json().catch(() => null);
          let iceServers = normalizeIceServersList(cfJson && cfJson.iceServers);
          if (iceServers.length > 0) {
            if (!hasIceProtocol(iceServers, /^stuns?:/i)) {
              iceServers = [...getDefaultStunIceServers(), ...iceServers];
            }
            return jsonResponse(
              request,
              {
                ok: true,
                iceServers,
                turn_configured: hasIceProtocol(iceServers, /^turns?:/i),
                provider: "cloudflare_calls",
                ttl_sec: ICE_CREDENTIAL_TTL_SEC,
                expires_at: expiresAtIso,
              },
              200
            );
          }
        }
        upstreamWarning = true;
      } catch {
        upstreamWarning = true;
      }
    }

    const staticServers = buildStaticTurnIceServers(env);
    if (staticServers) {
      return jsonResponse(
        request,
        {
          ok: true,
          iceServers: staticServers,
          turn_configured: true,
          provider: "static_turn",
          ttl_sec: ICE_CREDENTIAL_TTL_SEC,
          expires_at: expiresAtIso,
        },
        200
      );
    }

    const fallbackPayload = {
      ok: true,
      iceServers: getDefaultStunIceServers(),
      turn_configured: false,
      provider: "stun_only",
      ttl_sec: ICE_CREDENTIAL_TTL_SEC,
      expires_at: expiresAtIso,
    };
    if (upstreamWarning) {
      fallbackPayload.warning = "turn_upstream_unavailable";
    }
    return jsonResponse(request, fallbackPayload, 200);
  }

  return jsonResponse(request, { error: "Not Found" }, 404);
}

export default {
  async fetch(request, env) {
    return handleRequest(request, env);
  },
};
