import { corsHeaders, isAuthorized, validateVideoFile } from "./auth.js";
import {
  buildQuotaSummary,
  getChunkSizeBytes,
  getQuotaLimitBytes,
  listAllVideos,
} from "./quota.js";
import { handleVideoStream } from "./streaming.js";
import { renderVaultHtml } from "./ui.js";

function jsonResponse(payload, status = 200) {
  return new Response(JSON.stringify(payload, null, 2), {
    status,
    headers: Object.assign(
      {
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "no-store",
      },
      corsHeaders()
    ),
  });
}

function isSafeVideoKey(key) {
  return (
    typeof key === "string" &&
    key.startsWith("videos/") &&
    !key.includes("..") &&
    !key.includes("\\")
  );
}

function safeDecodeURIComponent(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    return null;
  }
}

export default {
  async fetch(request, env = {}) {
    const url = new URL(request.url);
    const { pathname } = url;

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders() });
    }

    const bucket = env.VIDEO_BUCKET;
    const quotaLimitBytes = getQuotaLimitBytes(env);
    const chunkSizeBytes = getChunkSizeBytes(env);
    const quotaGb = Math.round(quotaLimitBytes / (1024 * 1024 * 1024));
    const chunkSizeMb = Math.round(chunkSizeBytes / (1024 * 1024));

    if (pathname === "/" && request.method === "GET") {
      return new Response(
        renderVaultHtml({
          quotaGb,
          chunkSizeMb,
          requiresAuth: Boolean(env.VAULT_ACCESS_KEY),
        }),
        {
          status: 200,
          headers: { "Content-Type": "text/html; charset=utf-8" },
        }
      );
    }

    if (pathname === "/api/health" && request.method === "GET") {
      return jsonResponse({
        ok: true,
        service: "pinevault-100gb",
        quotaGb,
        chunkSizeMb,
        bucketBound: Boolean(bucket),
      });
    }

    if (!bucket) {
      return jsonResponse({ error: "R2 VIDEO_BUCKET binding is missing" }, 500);
    }

    if (pathname === "/api/quota" && request.method === "GET") {
      if (!isAuthorized(request, env, false)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      const { videos, usedBytes } = await listAllVideos(bucket);
      return jsonResponse(buildQuotaSummary(usedBytes, quotaLimitBytes, videos.length));
    }

    if (pathname === "/api/videos" && request.method === "GET") {
      if (!isAuthorized(request, env, false)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      const { videos, usedBytes } = await listAllVideos(bucket);
      return jsonResponse({
        videos,
        quota: buildQuotaSummary(usedBytes, quotaLimitBytes, videos.length),
      });
    }

    if (pathname.startsWith("/api/videos/") && request.method === "DELETE") {
      if (!isAuthorized(request, env, true)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      const key = safeDecodeURIComponent(pathname.slice("/api/videos/".length));
      if (!isSafeVideoKey(key)) {
        return jsonResponse({ error: "Invalid video key" }, 400);
      }
      await bucket.delete(key);
      return jsonResponse({ deleted: true, key });
    }

    if (pathname === "/api/uploads/init" && request.method === "POST") {
      if (!isAuthorized(request, env, true)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ error: "Invalid JSON body" }, 400);
      }

      const filename = String(body.filename || "video.mp4");
      const title = String(body.title || filename).trim().slice(0, 180) || filename;
      const contentType = String(body.contentType || "");
      const size = Number(body.size || 0);

      if (!Number.isFinite(size) || size <= 0) {
        return jsonResponse({ error: "Invalid declared file size" }, 400);
      }

      const validated = validateVideoFile(filename, contentType);
      if (!validated.ok) {
        return jsonResponse({ error: validated.error }, 400);
      }

      const { usedBytes } = await listAllVideos(bucket);
      if (usedBytes + size > quotaLimitBytes) {
        return jsonResponse(
          {
            error: "Vượt quá hạn mức lưu trữ 100 GB của kho video.",
            usedBytes,
            limitBytes: quotaLimitBytes,
            requestedBytes: size,
          },
          413
        );
      }

      const multipart = await bucket.createMultipartUpload(validated.key, {
        httpMetadata: { contentType: validated.contentType },
        customMetadata: {
          title,
          filename: validated.filename,
          uploadedAt: new Date().toISOString(),
        },
      });

      return jsonResponse({
        key: multipart.key,
        uploadId: multipart.uploadId,
        chunkSizeBytes,
      });
    }

    if (pathname === "/api/uploads/part" && request.method === "PUT") {
      if (!isAuthorized(request, env, true)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      const key = url.searchParams.get("key") || "";
      const uploadId = url.searchParams.get("uploadId") || "";
      const partNumber = Number(url.searchParams.get("partNumber") || "0");

      if (!isSafeVideoKey(key) || !uploadId || !Number.isInteger(partNumber) || partNumber < 1 || partNumber > 10000) {
        return jsonResponse({ error: "Invalid upload part parameters" }, 400);
      }
      if (!request.body) {
        return jsonResponse({ error: "Missing part body" }, 400);
      }

      const multipart = bucket.resumeMultipartUpload(key, uploadId);
      const uploadedPart = await multipart.uploadPart(partNumber, request.body);
      return jsonResponse({
        partNumber: uploadedPart.partNumber,
        etag: uploadedPart.etag,
      });
    }

    if (pathname === "/api/uploads/complete" && request.method === "POST") {
      if (!isAuthorized(request, env, true)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ error: "Invalid JSON body" }, 400);
      }

      const key = String(body.key || "");
      const uploadId = String(body.uploadId || "");
      const rawParts = Array.isArray(body.parts) ? body.parts : [];

      if (!isSafeVideoKey(key) || !uploadId || rawParts.length === 0) {
        return jsonResponse({ error: "Invalid complete payload" }, 400);
      }

      const sortedParts = rawParts
        .map((p) => ({ partNumber: Number(p.partNumber), etag: String(p.etag || "") }))
        .filter((p) => Number.isInteger(p.partNumber) && p.partNumber >= 1 && p.etag)
        .sort((a, b) => a.partNumber - b.partNumber);

      if (sortedParts.length !== rawParts.length) {
        return jsonResponse({ error: "Malformed parts metadata" }, 400);
      }

      const multipart = bucket.resumeMultipartUpload(key, uploadId);
      const obj = await multipart.complete(sortedParts);
      const streamPath = `/stream/${encodeURIComponent(key)}`;
      return jsonResponse({
        ok: true,
        key,
        etag: obj.etag,
        size: obj.size,
        streamPath,
        streamUrl: `${url.origin}${streamPath}`,
      });
    }

    if (pathname === "/api/uploads/abort" && request.method === "DELETE") {
      if (!isAuthorized(request, env, true)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      const key = url.searchParams.get("key") || "";
      const uploadId = url.searchParams.get("uploadId") || "";
      if (!isSafeVideoKey(key) || !uploadId) {
        return jsonResponse({ error: "Invalid abort parameters" }, 400);
      }
      const multipart = bucket.resumeMultipartUpload(key, uploadId);
      await multipart.abort();
      return jsonResponse({ aborted: true, key });
    }

    if (pathname === "/api/uploads/simple" && request.method === "PUT") {
      if (!isAuthorized(request, env, true)) {
        return jsonResponse({ error: "Unauthorized" }, 401);
      }
      const rawName = request.headers.get("X-Video-Filename") || "video.mp4";
      const rawTitle = request.headers.get("X-Video-Title") || rawName;
      let filename = rawName;
      let title = rawTitle;
      try { filename = decodeURIComponent(rawName); } catch {}
      try { title = decodeURIComponent(rawTitle); } catch {}

      const validated = validateVideoFile(filename, request.headers.get("Content-Type") || "");
      if (!validated.ok) {
        return jsonResponse({ error: validated.error }, 400);
      }

      const declaredLength = Number(request.headers.get("Content-Length") || "0");
      const { usedBytes } = await listAllVideos(bucket);
      if (declaredLength > 0 && usedBytes + declaredLength > quotaLimitBytes) {
        return jsonResponse({ error: "Vượt quá hạn mức lưu trữ 100 GB." }, 413);
      }
      if (!request.body) {
        return jsonResponse({ error: "Empty request body" }, 400);
      }

      const buf = await request.arrayBuffer();
      if (buf.byteLength === 0) {
        return jsonResponse({ error: "File trống" }, 400);
      }
      if (usedBytes + buf.byteLength > quotaLimitBytes) {
        return jsonResponse({ error: "Vượt quá hạn mức lưu trữ 100 GB." }, 413);
      }

      const obj = await bucket.put(validated.key, buf, {
        httpMetadata: { contentType: validated.contentType },
        customMetadata: {
          title: title.trim().slice(0, 180) || validated.filename,
          filename: validated.filename,
          uploadedAt: new Date().toISOString(),
        },
      });

      const streamPath = `/stream/${encodeURIComponent(validated.key)}`;
      return jsonResponse({
        ok: true,
        key: validated.key,
        size: obj.size,
        etag: obj.etag,
        streamPath,
        streamUrl: `${url.origin}${streamPath}`,
      });
    }

    if (pathname.startsWith("/stream/")) {
      if (!isAuthorized(request, env, false)) {
        return new Response("Unauthorized", { status: 401, headers: corsHeaders() });
      }
      const key = safeDecodeURIComponent(pathname.slice("/stream/".length));
      if (!key) {
        return new Response("Invalid video key", { status: 400, headers: corsHeaders() });
      }
      return handleVideoStream(request, bucket, key);
    }

    return jsonResponse({ error: "Not Found" }, 404);
  },
};
