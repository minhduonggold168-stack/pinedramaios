const ALLOWED_EXTENSIONS = new Set([".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m3u8"]);

export function corsHeaders(origin = "*") {
  return {
    "Access-Control-Allow-Origin": origin || "*",
    "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, HEAD, OPTIONS",
    "Access-Control-Allow-Headers":
      "Content-Type, Range, X-Vault-Key, X-Video-Title, X-Video-Filename",
    "Access-Control-Expose-Headers":
      "Accept-Ranges, Content-Range, Content-Length, ETag",
  };
}

function constantTimeEqual(a, b) {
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

export function isAuthorized(request, env, isWrite) {
  const expectedKey = (env && env.VAULT_ACCESS_KEY ? String(env.VAULT_ACCESS_KEY) : "").trim();
  if (!expectedKey) {
    return true;
  }

  const requireReadAuth =
    String((env && env.REQUIRE_AUTH_FOR_READ) || "false").toLowerCase() === "true";
  if (!isWrite && !requireReadAuth) {
    return true;
  }

  const headerKey = request.headers.get("X-Vault-Key");
  if (headerKey && constantTimeEqual(headerKey.trim(), expectedKey)) {
    return true;
  }

  const url = new URL(request.url);
  const queryKey = url.searchParams.get("key");
  if (queryKey && constantTimeEqual(queryKey.trim(), expectedKey)) {
    return true;
  }

  return false;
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

export function validateVideoFile(filename, contentType) {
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

  const bytes = new Uint8Array(6);
  crypto.getRandomValues(bytes);
  const randHex = Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
  const key = `videos/${Date.now()}-${randHex}${ext}`;

  return {
    ok: true,
    key,
    filename: safeName,
    contentType: inferContentType(ext, ct),
  };
}
