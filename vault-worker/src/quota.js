import { signStreamToken } from "./auth.js";

const GIB = 1024 * 1024 * 1024;
const MIB = 1024 * 1024;

export function getDefaultUserQuotaBytes(env) {
  const rawGb = Number((env && env.DEFAULT_USER_QUOTA_GB) || 10);
  const gb = Number.isFinite(rawGb) && rawGb > 0 ? rawGb : 10;
  return Math.floor(gb * GIB);
}

export function getGlobalQuotaBytes(env) {
  const rawGb = Number((env && env.GLOBAL_QUOTA_GB) || 100);
  const gb = Number.isFinite(rawGb) && rawGb > 0 ? rawGb : 100;
  return Math.floor(gb * GIB);
}

export function getMaxFileSizeBytes(env) {
  const rawGb = Number((env && env.MAX_FILE_SIZE_GB) || 10);
  const gb = Number.isFinite(rawGb) && rawGb > 0 ? rawGb : 10;
  return Math.floor(gb * GIB);
}

export function getChunkSizeBytes(env) {
  const rawMb = Number((env && env.CHUNK_SIZE_MB) || 16);
  const mb = Number.isFinite(rawMb) && rawMb >= 5 && rawMb <= 90 ? rawMb : 16;
  return Math.floor(mb * MIB);
}

export function getMaxActiveUploads(env) {
  const raw = Number((env && env.MAX_ACTIVE_UPLOADS_PER_USER) || 2);
  return Number.isFinite(raw) && raw >= 1 ? Math.floor(raw) : 2;
}

export function getReservationTtlMs(env) {
  const rawHours = Number((env && env.RESERVATION_TTL_HOURS) || 6);
  const hours = Number.isFinite(rawHours) && rawHours > 0 ? rawHours : 6;
  return Math.floor(hours * 3600 * 1000);
}

export async function expireStaleReservations(db) {
  const nowIso = new Date().toISOString();
  await db
    .prepare(
      "UPDATE upload_reservations SET status = 'expired' WHERE status = 'active' AND expires_at <= ?"
    )
    .bind(nowIso)
    .run();
}

export async function getUserQuotaState(db, user) {
  await expireStaleReservations(db);
  const nowIso = new Date().toISOString();

  const vidRow = await db
    .prepare(
      "SELECT COALESCE(SUM(size_bytes), 0) AS used_bytes, COUNT(*) AS video_count FROM videos WHERE user_id = ?"
    )
    .bind(user.id)
    .first();

  const resRow = await db
    .prepare(
      "SELECT COALESCE(SUM(reserved_bytes), 0) AS reserved_bytes, COUNT(*) AS active_uploads FROM upload_reservations WHERE user_id = ? AND status = 'active' AND expires_at > ?"
    )
    .bind(user.id, nowIso)
    .first();

  const usedBytes = Number((vidRow && vidRow.used_bytes) || 0);
  const videoCount = Number((vidRow && vidRow.video_count) || 0);
  const reservedBytes = Number((resRow && resRow.reserved_bytes) || 0);
  const activeUploads = Number((resRow && resRow.active_uploads) || 0);
  const limitBytes = Math.max(1, Number(user.quota_bytes || 0));
  const committedBytes = usedBytes + reservedBytes;
  const remainingBytes = Math.max(0, limitBytes - committedBytes);
  const percentUsed = Math.min(100, Number(((committedBytes / limitBytes) * 100).toFixed(2)));

  return {
    usedBytes,
    reservedBytes,
    activeUploads,
    limitBytes,
    remainingBytes,
    videoCount,
    percentUsed,
  };
}

export async function getGlobalQuotaState(db, globalLimitBytes) {
  await expireStaleReservations(db);
  const nowIso = new Date().toISOString();

  const vidRow = await db
    .prepare("SELECT COALESCE(SUM(size_bytes), 0) AS used_bytes FROM videos")
    .first();
  const resRow = await db
    .prepare(
      "SELECT COALESCE(SUM(reserved_bytes), 0) AS reserved_bytes FROM upload_reservations WHERE status = 'active' AND expires_at > ?"
    )
    .bind(nowIso)
    .first();

  const usedBytes = Number((vidRow && vidRow.used_bytes) || 0);
  const reservedBytes = Number((resRow && resRow.reserved_bytes) || 0);
  const limitBytes = Math.max(1, Number(globalLimitBytes || 1));

  return {
    usedBytes,
    reservedBytes,
    limitBytes,
    remainingBytes: Math.max(0, limitBytes - (usedBytes + reservedBytes)),
  };
}

export async function listUserVideos(db, userId, secret) {
  const { results } = await db
    .prepare(
      "SELECT key, user_id, title, filename, content_type, size_bytes, etag, created_at FROM videos WHERE user_id = ? ORDER BY created_at DESC"
    )
    .bind(userId)
    .all();

  const videos = [];
  for (const row of results || []) {
    const streamToken = await signStreamToken({ userId, key: row.key }, secret);
    videos.push({
      key: row.key,
      title: row.title,
      filename: row.filename,
      contentType: row.content_type,
      size: Number(row.size_bytes),
      uploadedAt: row.created_at,
      etag: row.etag,
      streamPath: `/stream/${encodeURIComponent(row.key)}?st=${encodeURIComponent(streamToken)}`,
    });
  }
  return videos;
}
