import { corsHeaders } from "./auth.js";

const SAFE_USER_KEY_RE = /^users\/[A-Za-z0-9_-]+\/[A-Za-z0-9._-]+$/;

export function parseByteRange(rangeHeader, totalSize) {
  if (!rangeHeader || typeof rangeHeader !== "string") {
    return null;
  }
  const trimmed = rangeHeader.trim();
  if (!trimmed.toLowerCase().startsWith("bytes=")) {
    return { invalid: true };
  }
  const spec = trimmed.slice(6).trim();
  if (!spec || spec.includes(",")) {
    return { invalid: true };
  }

  const match = /^(\d*)-(\d*)$/.exec(spec);
  if (!match) {
    return { invalid: true };
  }

  const [, startStr, endStr] = match;
  if (!startStr && !endStr) {
    return { invalid: true };
  }

  if (totalSize <= 0) {
    return { invalid: true };
  }

  let start;
  let end;

  if (!startStr) {
    const suffix = Number(endStr);
    if (!Number.isInteger(suffix) || suffix <= 0) {
      return { invalid: true };
    }
    start = Math.max(0, totalSize - suffix);
    end = totalSize - 1;
  } else {
    start = Number(startStr);
    end = endStr ? Number(endStr) : totalSize - 1;
    if (!Number.isInteger(start) || !Number.isInteger(end)) {
      return { invalid: true };
    }
    if (start < 0 || start >= totalSize || end < start) {
      return { invalid: true };
    }
    if (end >= totalSize) {
      end = totalSize - 1;
    }
  }

  return {
    invalid: false,
    offset: start,
    length: end - start + 1,
    start,
    end,
  };
}

export function isSafeUserVideoKey(key) {
  return (
    typeof key === "string" &&
    !key.includes("..") &&
    !key.includes("\\") &&
    SAFE_USER_KEY_RE.test(key)
  );
}

export async function handleVideoStream(request, bucket, key) {
  const baseCors = corsHeaders(request);
  if (!isSafeUserVideoKey(key)) {
    return new Response("Invalid video key", { status: 400, headers: baseCors });
  }

  if (request.method === "HEAD") {
    const head = await bucket.head(key);
    if (!head) {
      return new Response("Not Found", { status: 404, headers: baseCors });
    }
    const headers = new Headers(baseCors);
    headers.set("Accept-Ranges", "bytes");
    headers.set("Content-Length", String(head.size));
    headers.set("Content-Type", (head.httpMetadata && head.httpMetadata.contentType) || "video/mp4");
    if (head.httpEtag) headers.set("ETag", head.httpEtag);
    headers.set("Cache-Control", "private, max-age=3600");
    return new Response(null, { status: 200, headers });
  }

  if (request.method !== "GET") {
    return new Response("Method Not Allowed", { status: 405, headers: baseCors });
  }

  const rangeHeader = request.headers.get("Range");
  if (rangeHeader) {
    const head = await bucket.head(key);
    if (!head) {
      return new Response("Not Found", { status: 404, headers: baseCors });
    }
    const parsed = parseByteRange(rangeHeader, head.size);
    if (!parsed || parsed.invalid) {
      const headers = new Headers(baseCors);
      headers.set("Content-Range", `bytes */${head.size}`);
      return new Response("Range Not Satisfiable", { status: 416, headers });
    }

    const obj = await bucket.get(key, {
      range: { offset: parsed.offset, length: parsed.length },
    });
    if (!obj) {
      return new Response("Not Found", { status: 404, headers: baseCors });
    }

    const headers = new Headers(baseCors);
    headers.set("Accept-Ranges", "bytes");
    headers.set("Content-Range", `bytes ${parsed.start}-${parsed.end}/${head.size}`);
    headers.set("Content-Length", String(parsed.length));
    headers.set("Content-Type", (head.httpMetadata && head.httpMetadata.contentType) || "video/mp4");
    if (head.httpEtag) headers.set("ETag", head.httpEtag);
    headers.set("Cache-Control", "private, max-age=3600");
    return new Response(obj.body, { status: 206, headers });
  }

  const obj = await bucket.get(key);
  if (!obj) {
    return new Response("Not Found", { status: 404, headers: baseCors });
  }

  const headers = new Headers(baseCors);
  headers.set("Accept-Ranges", "bytes");
  headers.set("Content-Length", String(obj.size));
  headers.set("Content-Type", (obj.httpMetadata && obj.httpMetadata.contentType) || "video/mp4");
  if (obj.httpEtag) headers.set("ETag", obj.httpEtag);
  headers.set("Cache-Control", "private, max-age=3600");
  return new Response(obj.body, { status: 200, headers });
}
