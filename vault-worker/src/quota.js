export function getQuotaLimitBytes(env) {
  const rawGb = Number((env && env.QUOTA_GB) || 100);
  const gb = Number.isFinite(rawGb) && rawGb > 0 ? rawGb : 100;
  return Math.floor(gb * 1024 * 1024 * 1024);
}

export function getChunkSizeBytes(env) {
  const rawMb = Number((env && env.CHUNK_SIZE_MB) || 8);
  const mb = Number.isFinite(rawMb) && rawMb >= 5 ? rawMb : 8;
  return Math.floor(mb * 1024 * 1024);
}

export async function listAllVideos(bucket) {
  const videos = [];
  let usedBytes = 0;
  let cursor;
  let truncated = true;

  while (truncated) {
    const page = await bucket.list({
      prefix: "videos/",
      include: ["httpMetadata", "customMetadata"],
      cursor,
    });

    for (const obj of page.objects || []) {
      const size = Number(obj.size || 0);
      usedBytes += size;
      const custom = obj.customMetadata || {};
      const httpMeta = obj.httpMetadata || {};
      const fallbackName = obj.key.replace(/^videos\//, "");

      videos.push({
        key: obj.key,
        title: custom.title || custom.filename || fallbackName,
        filename: custom.filename || fallbackName,
        contentType: httpMeta.contentType || "video/mp4",
        size,
        uploadedAt: custom.uploadedAt || (obj.uploaded ? new Date(obj.uploaded).toISOString() : new Date().toISOString()),
        etag: obj.etag || "",
        streamPath: `/stream/${encodeURIComponent(obj.key)}`,
      });
    }

    truncated = Boolean(page.truncated);
    cursor = page.cursor;
  }

  videos.sort((a, b) => String(b.uploadedAt).localeCompare(String(a.uploadedAt)));
  return { videos, usedBytes };
}

export function buildQuotaSummary(usedBytes, limitBytes, videoCount) {
  const safeUsed = Math.max(0, Number(usedBytes || 0));
  const safeLimit = Math.max(1, Number(limitBytes || 1));
  const remainingBytes = Math.max(0, safeLimit - safeUsed);
  const percentUsed = Math.min(100, Number(((safeUsed / safeLimit) * 100).toFixed(2)));
  return {
    usedBytes: safeUsed,
    limitBytes: safeLimit,
    remainingBytes,
    videoCount: Number(videoCount || 0),
    percentUsed,
  };
}
