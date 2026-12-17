const ALLOWED_EXTENSIONS = new Set([".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m3u8"]);
const EMAIL_RE = /^[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}$/;
const SESSION_COOKIE_NAME = "pinevault_session";
const encoder = new TextEncoder();
const decoder = new TextDecoder();

export function corsHeaders(request) {
  const origin = request ? request.headers.get("Origin") : null;
  const headers = {
    "Access-Control-Allow-Origin": origin || "*",
    "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, HEAD, OPTIONS",
    "Access-Control-Allow-Headers":
      "Authorization, Content-Type, Range, X-Video-Title, X-Video-Filename",
    "Access-Control-Expose-Headers":
      "Accept-Ranges, Content-Range, Content-Length, ETag",
  };
  if (origin) {
    headers["Access-Control-Allow-Credentials"] = "true";
    headers["Vary"] = "Origin";
  }
  return headers;
}

export function getAllowedEmailDomains(env) {
  const raw = String((env && env.ALLOWED_EMAIL_DOMAINS) || "gmail.com,googlemail.com");
  return new Set(
    raw
      .split(",")
      .map((s) => s.trim().toLowerCase())
      .filter(Boolean)
  );
}

export function normalizeAndValidateEmail(raw, env) {
  const normalized = String(raw || "").trim().toLowerCase();
  if (!normalized || normalized.length > 254 || !EMAIL_RE.test(normalized)) {
    return { ok: false, error: "Địa chỉ email không hợp lệ." };
  }
  const atIdx = normalized.lastIndexOf("@");
  const domain = normalized.slice(atIdx + 1);
  const allowed = getAllowedEmailDomains(env);
  if (allowed.size > 0 && !allowed.has(domain)) {
    return {
      ok: false,
      error: "Hiện tại hệ thống chỉ hỗ trợ tài khoản Gmail (@gmail.com).",
    };
  }
  return { ok: true, email: normalized, domain };
}

export function constantTimeEqual(a, b) {
  const strA = String(a || "");
  const strB = String(b || "");
  const len = Math.max(strA.length, strB.length);
  let diff = strA.length ^ strB.length;
  for (let i = 0; i < len; i += 1) {
    const codeA = i < strA.length ? strA.charCodeAt(i) : 0;
    const codeB = i < strB.length ? strB.charCodeAt(i) : 0;
    diff |= codeA ^ codeB;
  }
  return diff === 0;
}

function bytesToBase64Url(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function base64UrlToBytes(b64u) {
  const base64 = String(b64u || "").replace(/-/g, "+").replace(/_/g, "/");
  const pad = (4 - (base64.length % 4)) % 4;
  const binary = atob(base64 + "=".repeat(pad));
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

async function importHmacKey(secret, usage) {
  if (!secret || typeof secret !== "string") {
    throw new Error("SESSION_SECRET is not configured");
  }
  return crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    [usage]
  );
}

export async function signJwt(payload, secret, ttlSeconds) {
  const nowSec = Math.floor(Date.now() / 1000);
  const fullPayload = Object.assign({}, payload, {
    iat: nowSec,
    exp: nowSec + Number(ttlSeconds || 3600),
  });
  const headerB64 = bytesToBase64Url(encoder.encode(JSON.stringify({ alg: "HS256", typ: "JWT" })));
  const bodyB64 = bytesToBase64Url(encoder.encode(JSON.stringify(fullPayload)));
  const signingInput = `${headerB64}.${bodyB64}`;
  const key = await importHmacKey(secret, "sign");
  const sig = await crypto.subtle.sign("HMAC", key, encoder.encode(signingInput));
  return `${signingInput}.${bytesToBase64Url(new Uint8Array(sig))}`;
}

export async function verifyJwt(token, secret) {
  if (!token || typeof token !== "string" || !secret) {
    return null;
  }
  const parts = token.split(".");
  if (parts.length !== 3) {
    return null;
  }
  try {
    const [headerB64, bodyB64, sigB64] = parts;
    const key = await importHmacKey(secret, "verify");
    const sigBytes = base64UrlToBytes(sigB64);
    const valid = await crypto.subtle.verify(
      "HMAC",
      key,
      sigBytes,
      encoder.encode(`${headerB64}.${bodyB64}`)
    );
    if (!valid) {
      return null;
    }
    const payload = JSON.parse(decoder.decode(base64UrlToBytes(bodyB64)));
    const nowSec = Math.floor(Date.now() / 1000);
    if (!payload || typeof payload.exp !== "number" || payload.exp <= nowSec) {
      return null;
    }
    return payload;
  } catch {
    return null;
  }
}

export async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(String(text)));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

export function randomHex(byteCount = 16) {
  const bytes = new Uint8Array(byteCount);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

export function generateSixDigitOtp() {
  const buf = new Uint32Array(1);
  // Rejection sampling prevents modulo bias across 000000..999999.
  const limit = 4294000000;
  let value = limit;
  while (value >= limit) {
    crypto.getRandomValues(buf);
    value = buf[0];
  }
  return String(value % 1000000).padStart(6, "0");
}

export async function signStreamToken({ userId, key }, secret, ttlSeconds = 21600) {
  return signJwt({ typ: "stream", uid: userId, key }, secret, ttlSeconds);
}

export async function verifyStreamToken(token, expectedKey, secret) {
  const payload = await verifyJwt(token, secret);
  if (!payload || payload.typ !== "stream" || payload.key !== expectedKey) {
    return null;
  }
  return payload;
}

export function parseCookies(request) {
  const raw = request.headers.get("Cookie") || "";
  const out = {};
  for (const part of raw.split(";")) {
    const idx = part.indexOf("=");
    if (idx <= 0) continue;
    const name = part.slice(0, idx).trim();
    const val = part.slice(idx + 1).trim();
    if (name) {
      try {
        out[name] = decodeURIComponent(val);
      } catch {
        out[name] = val;
      }
    }
  }
  return out;
}

export function buildSessionCookie(token, isSecure) {
  const parts = [
    `${SESSION_COOKIE_NAME}=${encodeURIComponent(token)}`,
    "HttpOnly",
    "SameSite=Lax",
    "Path=/",
    "Max-Age=604800",
  ];
  if (isSecure) {
    parts.push("Secure");
  }
  return parts.join("; ");
}

export function clearSessionCookie(isSecure) {
  const parts = [
    `${SESSION_COOKIE_NAME}=`,
    "HttpOnly",
    "SameSite=Lax",
    "Path=/",
    "Max-Age=0",
  ];
  if (isSecure) {
    parts.push("Secure");
  }
  return parts.join("; ");
}

export function extractSessionToken(request) {
  const auth = request.headers.get("Authorization") || "";
  if (auth.toLowerCase().startsWith("bearer ")) {
    const token = auth.slice(7).trim();
    if (token) return token;
  }
  const cookies = parseCookies(request);
  return cookies[SESSION_COOKIE_NAME] || null;
}

export async function getAuthenticatedUser(request, env) {
  if (!env || !env.DB || !env.SESSION_SECRET) {
    return null;
  }
  const token = extractSessionToken(request);
  if (!token) {
    return null;
  }
  const payload = await verifyJwt(token, env.SESSION_SECRET);
  if (!payload || payload.typ !== "session" || !payload.uid) {
    return null;
  }
  const row = await env.DB.prepare(
    "SELECT id, email, display_name, google_sub, email_verified, plan, quota_bytes, created_at, last_login_at FROM users WHERE id = ?"
  )
    .bind(String(payload.uid))
    .first();
  return row || null;
}

export async function sendOtpEmail({ email, code, env }) {
  if (!env || !env.RESEND_API_KEY) {
    return { sent: false, reason: "missing_resend_key" };
  }
  const from = env.EMAIL_FROM || "PineVault <onboarding@resend.dev>";
  const res = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${env.RESEND_API_KEY}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      from,
      to: [email],
      subject: `Mã xác thực PineVault của bạn: ${code}`,
      html: `<div style="font-family:sans-serif;line-height:1.6">
        <h2>Mã xác thực đăng nhập PineVault</h2>
        <p>Sử dụng mã 6 chữ số bên dưới để đăng nhập vào kho video miễn phí 10 GB của bạn:</p>
        <p style="font-size:28px;font-weight:bold;letter-spacing:6px;color:#2563eb">${code}</p>
        <p>Mã có hiệu lực trong <strong>10 phút</strong>. Nếu bạn không yêu cầu mã này, hãy bỏ qua email.</p>
      </div>`,
      text: `Mã xác thực PineVault của bạn là ${code} (có hiệu lực trong 10 phút).`,
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => "");
    return { sent: false, reason: `resend_http_${res.status}`, detail: errText };
  }
  return { sent: true };
}

export function sanitizeFilename(raw) {
  const base = String(raw || "video.mp4")
    .split(/[/\\]/)
    .pop()
    .trim();
  const cleaned = base.replace(/[^A-Za-z0-9._-]+/g, "_").replace(/^_+/, "");
  return cleaned || "video.mp4";
}

function inferContentType(ext, rawContentType) {
  const ct = String(rawContentType || "").split(";")[0].trim().toLowerCase();
  if (ct && ct !== "application/octet-stream") {
    return ct;
  }
  switch (ext) {
    case ".mov":
      return "video/quicktime";
    case ".m4v":
      return "video/x-m4v";
    case ".webm":
      return "video/webm";
    case ".mkv":
      return "video/x-matroska";
    case ".m3u8":
      return "application/vnd.apple.mpegurl";
    default:
      return "video/mp4";
  }
}

export function isUserVideoKey(key, userId) {
  if (typeof key !== "string" || typeof userId !== "string" || !userId) {
    return false;
  }
  const prefix = `users/${userId}/`;
  if (!key.startsWith(prefix)) {
    return false;
  }
  const remainder = key.slice(prefix.length);
  return (
    Boolean(remainder) &&
    !remainder.includes("/") &&
    !remainder.includes("\\") &&
    !remainder.includes("..")
  );
}

export function validateVideoFile(filename, contentType, userId) {
  if (!userId || !/^[A-Za-z0-9_-]+$/.test(userId)) {
    return { ok: false, error: "User ID không hợp lệ." };
  }
  const safeName = sanitizeFilename(filename);
  const dotIdx = safeName.lastIndexOf(".");
  const ext = dotIdx >= 0 ? safeName.slice(dotIdx).toLowerCase() : "";

  if (!ALLOWED_EXTENSIONS.has(ext)) {
    return {
      ok: false,
      error: "Chỉ hỗ trợ định dạng video (.mp4, .mov, .m4v, .webm, .mkv, .m3u8).",
    };
  }

  const ct = String(contentType || "").split(";")[0].trim().toLowerCase();
  const isAllowedCt =
    !ct ||
    ct.startsWith("video/") ||
    ct === "application/octet-stream" ||
    ct === "application/vnd.apple.mpegurl" ||
    ct === "application/x-mpegurl";

  if (!isAllowedCt) {
    return {
      ok: false,
      error: "Loại nội dung tệp không hợp lệ cho kho video.",
    };
  }

  const key = `users/${userId}/${Date.now()}-${randomHex(6)}${ext}`;
  return {
    ok: true,
    key,
    filename: safeName,
    contentType: inferContentType(ext, ct),
  };
}
