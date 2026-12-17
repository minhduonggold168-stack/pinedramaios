import {
  buildSessionCookie,
  clearSessionCookie,
  constantTimeEqual,
  corsHeaders,
  generateSixDigitOtp,
  getAllowedEmailDomains,
  getAuthenticatedUser,
  isUserVideoKey,
  normalizeAndValidateEmail,
  randomHex,
  sendOtpEmail,
  sha256Hex,
  signJwt,
  validateVideoFile,
  verifyJwt,
  verifyStreamToken,
} from "./auth.js";
import {
  getChunkSizeBytes,
  getDefaultUserQuotaBytes,
  getGlobalQuotaBytes,
  getGlobalQuotaState,
  getMaxActiveUploads,
  getMaxFileSizeBytes,
  getReservationTtlMs,
  getUserQuotaState,
  listUserVideos,
} from "./quota.js";
import { handleVideoStream } from "./streaming.js";
import { renderVaultHtml } from "./ui.js";

function jsonResponse(request, payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload, null, 2), {
    status,
    headers: Object.assign(
      {
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "no-store",
      },
      corsHeaders(request),
      extraHeaders
    ),
  });
}

function safeDecodeURIComponent(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    return null;
  }
}

async function upsertGmailUser(db, { email, displayName, googleSub, defaultQuotaBytes }) {
  const nowIso = new Date().toISOString();
  let existing = null;
  if (googleSub) {
    existing = await db
      .prepare("SELECT * FROM users WHERE google_sub = ? OR email = ?")
      .bind(googleSub, email)
      .first();
  } else {
    existing = await db.prepare("SELECT * FROM users WHERE email = ?").bind(email).first();
  }

  if (existing) {
    const finalName = displayName ? displayName.trim().slice(0, 80) : existing.display_name;
    const finalSub = googleSub || existing.google_sub || null;
    await db
      .prepare(
        "UPDATE users SET display_name = ?, google_sub = ?, email_verified = 1, last_login_at = ? WHERE id = ?"
      )
      .bind(finalName, finalSub, nowIso, existing.id)
      .run();
    return db.prepare("SELECT * FROM users WHERE id = ?").bind(existing.id).first();
  }

  const userId = `u_${randomHex(12)}`;
  const cleanName = (displayName || email.split("@")[0]).trim().slice(0, 80) || "PineVault User";
  await db
    .prepare(
      "INSERT INTO users (id, email, display_name, google_sub, email_verified, plan, quota_bytes, created_at, last_login_at) VALUES (?, ?, ?, ?, 1, 'free', ?, ?, ?)"
    )
    .bind(userId, email, cleanName, googleSub || null, defaultQuotaBytes, nowIso, nowIso)
    .run();

  return db.prepare("SELECT * FROM users WHERE id = ?").bind(userId).first();
}

export default {
  async fetch(request, env = {}) {
    const url = new URL(request.url);
    const { pathname } = url;
    const isHttps = url.protocol === "https:";

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders(request) });
    }

    const db = env.DB;
    const bucket = env.VIDEO_BUCKET;
    const defaultUserQuotaBytes = getDefaultUserQuotaBytes(env);
    const globalQuotaBytes = getGlobalQuotaBytes(env);
    const maxFileSizeBytes = getMaxFileSizeBytes(env);
    const chunkSizeBytes = getChunkSizeBytes(env);
    const defaultUserQuotaGb = Math.round(defaultUserQuotaBytes / (1024 * 1024 * 1024));
    const globalQuotaGb = Math.round(globalQuotaBytes / (1024 * 1024 * 1024));
    const chunkSizeMb = Math.round(chunkSizeBytes / (1024 * 1024));
    const googleEnabled = Boolean(env.GOOGLE_CLIENT_ID && env.GOOGLE_CLIENT_SECRET);
    const otpEnabled = Boolean(env.RESEND_API_KEY) || String(env.ALLOW_DEV_OTP_PREVIEW || "") === "true";

    if (pathname === "/" && request.method === "GET") {
      return new Response(
        renderVaultHtml({
          defaultUserQuotaGb,
          globalQuotaGb,
          chunkSizeMb,
          googleEnabled,
        }),
        {
          status: 200,
          headers: { "Content-Type": "text/html; charset=utf-8" },
        }
      );
    }

    if (pathname === "/api/health" && request.method === "GET") {
      return jsonResponse(request, {
        ok: true,
        service: "pinevault-multiuser",
        defaultUserQuotaGb,
        globalQuotaGb,
        chunkSizeMb,
        dbBound: Boolean(db),
        bucketBound: Boolean(bucket),
      });
    }

    if (pathname === "/api/auth/config" && request.method === "GET") {
      return jsonResponse(request, {
        googleEnabled,
        otpEnabled,
        allowedDomains: Array.from(getAllowedEmailDomains(env)),
        defaultUserQuotaGb,
        globalQuotaGb,
        chunkSizeMb,
      });
    }

    if (!db || !bucket) {
      return jsonResponse(request, { error: "D1 DB hoặc R2 VIDEO_BUCKET chưa được cấu hình." }, 500);
    }

    if (!env.SESSION_SECRET) {
      return jsonResponse(request, { error: "SESSION_SECRET chưa được cấu hình trên Worker." }, 500);
    }

    if (pathname === "/api/auth/me" && request.method === "GET") {
      const user = await getAuthenticatedUser(request, env);
      if (!user) {
        return jsonResponse(request, { authenticated: false, user: null, quota: null });
      }
      const quota = await getUserQuotaState(db, user);
      return jsonResponse(request, {
        authenticated: true,
        user: {
          id: user.id,
          email: user.email,
          displayName: user.display_name,
          plan: user.plan,
          quotaBytes: Number(user.quota_bytes),
        },
        quota,
      });
    }

    if (pathname === "/api/auth/logout" && request.method === "POST") {
      return jsonResponse(
        request,
        { ok: true },
        200,
        { "Set-Cookie": clearSessionCookie(isHttps) }
      );
    }

    if (pathname === "/api/auth/otp/request" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse(request, { error: "JSON không hợp lệ." }, 400);
      }

      const checked = normalizeAndValidateEmail(body.email, env);
      if (!checked.ok) {
        return jsonResponse(request, { error: checked.error }, 400);
      }

      const nowMs = Date.now();
      const cooldownCutoff = new Date(nowMs - 60 * 1000).toISOString();
      const hourCutoff = new Date(nowMs - 3600 * 1000).toISOString();

      const recent = await db
        .prepare("SELECT created_at FROM otp_codes WHERE email = ? AND created_at > ? ORDER BY created_at DESC LIMIT 1")
        .bind(checked.email, cooldownCutoff)
        .first();
      if (recent) {
        return jsonResponse(request, { error: "Vui lòng chờ 60 giây trước khi yêu cầu mã mới." }, 429);
      }

      const hourRow = await db
        .prepare("SELECT COUNT(*) AS cnt FROM otp_codes WHERE email = ? AND created_at > ?")
        .bind(checked.email, hourCutoff)
        .first();
      if (Number((hourRow && hourRow.cnt) || 0) >= 5) {
        return jsonResponse(request, { error: "Bạn đã yêu cầu quá 5 mã trong 1 giờ. Vui lòng thử lại sau." }, 429);
      }

      const code = generateSixDigitOtp();
      const salt = randomHex(16);
      const codeHash = await sha256Hex(`${salt}:${code}`);
      const otpId = `otp_${randomHex(12)}`;
      const createdAt = new Date(nowMs).toISOString();
      const expiresAt = new Date(nowMs + 10 * 60 * 1000).toISOString();

      await db
        .prepare(
          "INSERT INTO otp_codes (id, email, code_hash, salt, attempts, expires_at, created_at) VALUES (?, ?, ?, ?, 0, ?, ?)"
        )
        .bind(otpId, checked.email, codeHash, salt, expiresAt, createdAt)
        .run();

      const devPreviewAllowed = String(env.ALLOW_DEV_OTP_PREVIEW || "") === "true";
      if (!env.RESEND_API_KEY && !devPreviewAllowed) {
        return jsonResponse(
          request,
          { error: "Máy chủ chưa cấu hình RESEND_API_KEY để gửi email OTP." },
          503
        );
      }

      if (env.RESEND_API_KEY) {
        const sent = await sendOtpEmail({ email: checked.email, code, env });
        if (!sent.sent) {
          return jsonResponse(
            request,
            { error: "Không gửi được email xác thực. Kiểm tra lại cấu hình Resend." },
            502
          );
        }
      }

      const responseBody = { ok: true, email: checked.email, expiresInSeconds: 600 };
      if (devPreviewAllowed && !env.RESEND_API_KEY) {
        responseBody.devOtpPreview = code;
      }
      return jsonResponse(request, responseBody);
    }

    if (pathname === "/api/auth/otp/verify" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse(request, { error: "JSON không hợp lệ." }, 400);
      }

      const checked = normalizeAndValidateEmail(body.email, env);
      if (!checked.ok) {
        return jsonResponse(request, { error: checked.error }, 400);
      }

      const code = String(body.code || "").trim();
      if (!/^\d{6}$/.test(code)) {
        return jsonResponse(request, { error: "Mã xác thực phải gồm đúng 6 chữ số." }, 400);
      }

      const otpRow = await db
        .prepare(
          "SELECT * FROM otp_codes WHERE email = ? AND used_at IS NULL ORDER BY created_at DESC LIMIT 1"
        )
        .bind(checked.email)
        .first();

      if (!otpRow) {
        return jsonResponse(request, { error: "Chưa có mã xác thực hợp lệ. Vui lòng gửi mã mới." }, 400);
      }
      if (otpRow.expires_at <= new Date().toISOString()) {
        return jsonResponse(request, { error: "Mã xác thực đã hết hạn. Vui lòng gửi mã mới." }, 400);
      }
      if (Number(otpRow.attempts || 0) >= 5) {
        return jsonResponse(request, { error: "Mã này đã bị khóa do nhập sai 5 lần. Hãy yêu cầu mã mới." }, 429);
      }

      const candidateHash = await sha256Hex(`${otpRow.salt}:${code}`);
      if (!constantTimeEqual(candidateHash, otpRow.code_hash)) {
        await db
          .prepare("UPDATE otp_codes SET attempts = attempts + 1 WHERE id = ?")
          .bind(otpRow.id)
          .run();
        return jsonResponse(request, { error: "Mã xác thực không chính xác." }, 401);
      }

      const nowIso = new Date().toISOString();
      await db.prepare("UPDATE otp_codes SET used_at = ? WHERE id = ?").bind(nowIso, otpRow.id).run();

      const user = await upsertGmailUser(db, {
        email: checked.email,
        displayName: typeof body.displayName === "string" ? body.displayName : "",
        googleSub: null,
        defaultQuotaBytes: defaultUserQuotaBytes,
      });

      const sessionToken = await signJwt(
        { typ: "session", uid: user.id, email: user.email },
        env.SESSION_SECRET,
        7 * 24 * 3600
      );
      const quota = await getUserQuotaState(db, user);

      return jsonResponse(
        request,
        {
          ok: true,
          token: sessionToken,
          user: {
            id: user.id,
            email: user.email,
            displayName: user.display_name,
            plan: user.plan,
            quotaBytes: Number(user.quota_bytes),
          },
          quota,
        },
        200,
        { "Set-Cookie": buildSessionCookie(sessionToken, isHttps) }
      );
    }

    if (pathname === "/api/auth/google/start" && request.method === "GET") {
      if (!googleEnabled) {
        return Response.redirect(`${url.origin}/?auth_error=google_not_configured`, 302);
      }
      const clientType = url.searchParams.get("client") === "ios" ? "ios" : "web";
      const stateToken = await signJwt(
        { typ: "oauth_state", client: clientType, nonce: randomHex(8) },
        env.SESSION_SECRET,
        600
      );
      const redirectUri = `${url.origin}/api/auth/google/callback`;
      const googleAuthUrl = new URL("https://accounts.google.com/o/oauth2/v2/auth");
      googleAuthUrl.searchParams.set("client_id", env.GOOGLE_CLIENT_ID);
      googleAuthUrl.searchParams.set("redirect_uri", redirectUri);
      googleAuthUrl.searchParams.set("response_type", "code");
      googleAuthUrl.searchParams.set("scope", "openid email profile");
      googleAuthUrl.searchParams.set("state", stateToken);
      googleAuthUrl.searchParams.set("prompt", "select_account");
      return Response.redirect(googleAuthUrl.href, 302);
    }

    if (pathname === "/api/auth/google/callback" && request.method === "GET") {
      if (!googleEnabled) {
        return Response.redirect(`${url.origin}/?auth_error=google_not_configured`, 302);
      }
      const code = url.searchParams.get("code") || "";
      const state = url.searchParams.get("state") || "";
      const statePayload = await verifyJwt(state, env.SESSION_SECRET);
      if (!statePayload || statePayload.typ !== "oauth_state" || !code) {
        return Response.redirect(`${url.origin}/?auth_error=invalid_oauth_state`, 302);
      }

      const tokenRes = await fetch("https://oauth2.googleapis.com/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          code,
          client_id: env.GOOGLE_CLIENT_ID,
          client_secret: env.GOOGLE_CLIENT_SECRET,
          redirect_uri: `${url.origin}/api/auth/google/callback`,
          grant_type: "authorization_code",
        }),
      });

      if (!tokenRes.ok) {
        return Response.redirect(`${url.origin}/?auth_error=token_exchange_failed`, 302);
      }
      const tokenData = await tokenRes.json();
      if (!tokenData.access_token) {
        return Response.redirect(`${url.origin}/?auth_error=missing_access_token`, 302);
      }

      const userRes = await fetch("https://openidconnect.googleapis.com/v1/userinfo", {
        headers: { Authorization: `Bearer ${tokenData.access_token}` },
      });
      if (!userRes.ok) {
        return Response.redirect(`${url.origin}/?auth_error=userinfo_failed`, 302);
      }
      const profile = await userRes.json();
      if (!profile.email_verified) {
        return Response.redirect(`${url.origin}/?auth_error=email_not_verified`, 302);
      }

      const checked = normalizeAndValidateEmail(profile.email, env);
      if (!checked.ok) {
        return Response.redirect(`${url.origin}/?auth_error=gmail_required`, 302);
      }

      const user = await upsertGmailUser(db, {
        email: checked.email,
        displayName: profile.name || "",
        googleSub: String(profile.sub || ""),
        defaultQuotaBytes: defaultUserQuotaBytes,
      });

      const sessionToken = await signJwt(
        { typ: "session", uid: user.id, email: user.email },
        env.SESSION_SECRET,
        7 * 24 * 3600
      );

      if (statePayload.client === "ios") {
        return Response.redirect(
          `pineshield://auth?token=${encodeURIComponent(sessionToken)}`,
          302
        );
      }

      return new Response(null, {
        status: 302,
        headers: {
          Location: `${url.origin}/`,
          "Set-Cookie": buildSessionCookie(sessionToken, isHttps),
        },
      });
    }

    if (pathname.startsWith("/stream/")) {
      const key = safeDecodeURIComponent(pathname.slice("/stream/".length));
      if (!key) {
        return new Response("Invalid video key", { status: 400, headers: corsHeaders(request) });
      }

      const st = url.searchParams.get("st") || "";
      let authorized = false;
      if (st) {
        const streamPayload = await verifyStreamToken(st, key, env.SESSION_SECRET);
        if (streamPayload) {
          authorized = true;
        }
      }
      if (!authorized) {
        const user = await getAuthenticatedUser(request, env);
        if (user && isUserVideoKey(key, user.id)) {
          authorized = true;
        }
      }
      if (!authorized) {
        return new Response("Unauthorized", { status: 401, headers: corsHeaders(request) });
      }

      return handleVideoStream(request, bucket, key);
    }

    // All endpoints below require a valid authenticated user session.
    const user = await getAuthenticatedUser(request, env);
    if (!user) {
      return jsonResponse(request, { error: "Vui lòng đăng nhập Gmail để tiếp tục." }, 401);
    }

    if (pathname === "/api/quota" && request.method === "GET") {
      const quota = await getUserQuotaState(db, user);
      return jsonResponse(request, quota);
    }

    if (pathname === "/api/videos" && request.method === "GET") {
      const [videos, quota] = await Promise.all([
        listUserVideos(db, user.id, env.SESSION_SECRET),
        getUserQuotaState(db, user),
      ]);
      return jsonResponse(request, { videos, quota });
    }

    if (pathname.startsWith("/api/videos/") && request.method === "DELETE") {
      const key = safeDecodeURIComponent(pathname.slice("/api/videos/".length));
      if (!isUserVideoKey(key, user.id)) {
        return jsonResponse(request, { error: "Bạn không có quyền xóa video này." }, 403);
      }
      const existing = await db
        .prepare("SELECT key FROM videos WHERE key = ? AND user_id = ?")
        .bind(key, user.id)
        .first();
      if (!existing) {
        return jsonResponse(request, { error: "Không tìm thấy video." }, 404);
      }
      await bucket.delete(key);
      await db.prepare("DELETE FROM videos WHERE key = ? AND user_id = ?").bind(key, user.id).run();
      return jsonResponse(request, { deleted: true, key });
    }

    if (pathname === "/api/uploads/init" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse(request, { error: "JSON không hợp lệ." }, 400);
      }

      const filename = String(body.filename || "video.mp4");
      const title = String(body.title || filename).trim().slice(0, 180) || filename;
      const contentType = String(body.contentType || "");
      const size = Number(body.size || 0);

      if (!Number.isFinite(size) || size <= 0) {
        return jsonResponse(request, { error: "Kích thước file không hợp lệ." }, 400);
      }
      if (size > maxFileSizeBytes) {
        return jsonResponse(
          request,
          { error: `Kích thước 1 file tối đa là ${Math.round(maxFileSizeBytes / (1024 * 1024 * 1024))} GB.` },
          413
        );
      }

      const validated = validateVideoFile(filename, contentType, user.id);
      if (!validated.ok) {
        return jsonResponse(request, { error: validated.error }, 400);
      }

      const [userQuota, globalQuota] = await Promise.all([
        getUserQuotaState(db, user),
        getGlobalQuotaState(db, globalQuotaBytes),
      ]);

      if (userQuota.activeUploads >= getMaxActiveUploads(env)) {
        return jsonResponse(
          request,
          { error: "Bạn đang có quá nhiều phiên tải lên cùng lúc. Hãy hoàn tất hoặc hủy bớt." },
          429
        );
      }
      if (size > userQuota.remainingBytes) {
        return jsonResponse(
          request,
          {
            error: "Vượt quá hạn mức 10 GB miễn phí của tài khoản.",
            quota: userQuota,
          },
          413
        );
      }
      if (size > globalQuota.remainingBytes) {
        return jsonResponse(
          request,
          { error: "Kho lưu trữ hệ thống tạm thời đạt giới hạn dung lượng tổng." },
          507
        );
      }

      const multipart = await bucket.createMultipartUpload(validated.key, {
        httpMetadata: { contentType: validated.contentType },
        customMetadata: {
          userId: user.id,
          title,
          filename: validated.filename,
        },
      });

      const nowMs = Date.now();
      const createdAt = new Date(nowMs).toISOString();
      const expiresAt = new Date(nowMs + getReservationTtlMs(env)).toISOString();

      await db
        .prepare(
          "INSERT INTO upload_reservations (upload_id, user_id, video_key, title, filename, content_type, reserved_bytes, status, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 'active', ?, ?)"
        )
        .bind(
          multipart.uploadId,
          user.id,
          multipart.key,
          title,
          validated.filename,
          validated.contentType,
          size,
          expiresAt,
          createdAt
        )
        .run();

      return jsonResponse(request, {
        key: multipart.key,
        uploadId: multipart.uploadId,
        chunkSizeBytes,
      });
    }

    if (pathname === "/api/uploads/part" && request.method === "PUT") {
      const key = url.searchParams.get("key") || "";
      const uploadId = url.searchParams.get("uploadId") || "";
      const partNumber = Number(url.searchParams.get("partNumber") || "0");

      if (!isUserVideoKey(key, user.id) || !uploadId || !Number.isInteger(partNumber) || partNumber < 1 || partNumber > 10000) {
        return jsonResponse(request, { error: "Tham số upload part không hợp lệ." }, 400);
      }
      if (!request.body) {
        return jsonResponse(request, { error: "Thiếu dữ liệu mảnh." }, 400);
      }

      const reservation = await db
        .prepare(
          "SELECT upload_id FROM upload_reservations WHERE upload_id = ? AND user_id = ? AND video_key = ? AND status = 'active' AND expires_at > ?"
        )
        .bind(uploadId, user.id, key, new Date().toISOString())
        .first();
      if (!reservation) {
        return jsonResponse(request, { error: "Phiên tải lên không tồn tại hoặc đã hết hạn." }, 404);
      }

      const multipart = bucket.resumeMultipartUpload(key, uploadId);
      const uploadedPart = await multipart.uploadPart(partNumber, request.body);
      return jsonResponse(request, {
        partNumber: uploadedPart.partNumber,
        etag: uploadedPart.etag,
      });
    }

    if (pathname === "/api/uploads/complete" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse(request, { error: "JSON không hợp lệ." }, 400);
      }

      const key = String(body.key || "");
      const uploadId = String(body.uploadId || "");
      const rawParts = Array.isArray(body.parts) ? body.parts : [];

      if (!isUserVideoKey(key, user.id) || !uploadId || rawParts.length === 0) {
        return jsonResponse(request, { error: "Dữ liệu hoàn tất upload không hợp lệ." }, 400);
      }

      const reservation = await db
        .prepare(
          "SELECT * FROM upload_reservations WHERE upload_id = ? AND user_id = ? AND video_key = ? AND status = 'active'"
        )
        .bind(uploadId, user.id, key)
        .first();
      if (!reservation) {
        return jsonResponse(request, { error: "Không tìm thấy phiên tải lên đang hoạt động." }, 404);
      }

      const sortedParts = rawParts
        .map((p) => ({ partNumber: Number(p.partNumber), etag: String(p.etag || "") }))
        .filter((p) => Number.isInteger(p.partNumber) && p.partNumber >= 1 && p.etag)
        .sort((a, b) => a.partNumber - b.partNumber);

      if (sortedParts.length !== rawParts.length) {
        return jsonResponse(request, { error: "Danh sách mảnh bị lỗi." }, 400);
      }

      const multipart = bucket.resumeMultipartUpload(key, uploadId);
      const obj = await multipart.complete(sortedParts);

      if (Number(obj.size) > Number(reservation.reserved_bytes)) {
        await bucket.delete(key);
        await db
          .prepare("UPDATE upload_reservations SET status = 'aborted' WHERE upload_id = ?")
          .bind(uploadId)
          .run();
        return jsonResponse(request, { error: "Kích thước thực tế vượt quá phần dung lượng đã giữ chỗ." }, 413);
      }

      const nowIso = new Date().toISOString();
      await db.batch([
        db
          .prepare(
            "INSERT INTO videos (key, user_id, title, filename, content_type, size_bytes, etag, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
          )
          .bind(
            key,
            user.id,
            reservation.title,
            reservation.filename,
            reservation.content_type,
            obj.size,
            obj.etag || "",
            nowIso
          ),
        db
          .prepare("UPDATE upload_reservations SET status = 'completed' WHERE upload_id = ?")
          .bind(uploadId),
      ]);

      const streamToken = await signJwt(
        { typ: "stream", uid: user.id, key },
        env.SESSION_SECRET,
        21600
      );
      const streamPath = `/stream/${encodeURIComponent(key)}?st=${encodeURIComponent(streamToken)}`;
      return jsonResponse(request, {
        ok: true,
        key,
        etag: obj.etag,
        size: obj.size,
        streamPath,
        streamUrl: `${url.origin}${streamPath}`,
      });
    }

    if (pathname === "/api/uploads/abort" && request.method === "DELETE") {
      const key = url.searchParams.get("key") || "";
      const uploadId = url.searchParams.get("uploadId") || "";
      if (!isUserVideoKey(key, user.id) || !uploadId) {
        return jsonResponse(request, { error: "Tham số hủy không hợp lệ." }, 400);
      }
      const reservation = await db
        .prepare(
          "SELECT upload_id FROM upload_reservations WHERE upload_id = ? AND user_id = ? AND video_key = ?"
        )
        .bind(uploadId, user.id, key)
        .first();
      if (!reservation) {
        return jsonResponse(request, { error: "Không tìm thấy phiên tải lên." }, 404);
      }
      const multipart = bucket.resumeMultipartUpload(key, uploadId);
      await multipart.abort().catch(() => {});
      await db
        .prepare("UPDATE upload_reservations SET status = 'aborted' WHERE upload_id = ?")
        .bind(uploadId)
        .run();
      return jsonResponse(request, { aborted: true, key });
    }

    if (pathname === "/api/uploads/simple" && request.method === "PUT") {
      const rawName = request.headers.get("X-Video-Filename") || "video.mp4";
      const rawTitle = request.headers.get("X-Video-Title") || rawName;
      const filename = safeDecodeURIComponent(rawName) || rawName;
      const title = (safeDecodeURIComponent(rawTitle) || rawTitle).trim().slice(0, 180) || filename;

      const validated = validateVideoFile(filename, request.headers.get("Content-Type") || "", user.id);
      if (!validated.ok) {
        return jsonResponse(request, { error: validated.error }, 400);
      }
      if (!request.body) {
        return jsonResponse(request, { error: "Thiếu dữ liệu file." }, 400);
      }

      const buf = await request.arrayBuffer();
      if (buf.byteLength === 0) {
        return jsonResponse(request, { error: "File trống." }, 400);
      }

      const [userQuota, globalQuota] = await Promise.all([
        getUserQuotaState(db, user),
        getGlobalQuotaState(db, globalQuotaBytes),
      ]);

      if (buf.byteLength > userQuota.remainingBytes) {
        return jsonResponse(request, { error: "Vượt quá hạn mức 10 GB miễn phí của tài khoản." }, 413);
      }
      if (buf.byteLength > globalQuota.remainingBytes) {
        return jsonResponse(request, { error: "Kho lưu trữ hệ thống tạm thời đạt giới hạn dung lượng tổng." }, 507);
      }

      const obj = await bucket.put(validated.key, buf, {
        httpMetadata: { contentType: validated.contentType },
        customMetadata: {
          userId: user.id,
          title,
          filename: validated.filename,
        },
      });

      const nowIso = new Date().toISOString();
      await db
        .prepare(
          "INSERT INTO videos (key, user_id, title, filename, content_type, size_bytes, etag, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
        )
        .bind(
          validated.key,
          user.id,
          title,
          validated.filename,
          validated.contentType,
          obj.size,
          obj.etag || "",
          nowIso
        )
        .run();

      const streamToken = await signJwt(
        { typ: "stream", uid: user.id, key: validated.key },
        env.SESSION_SECRET,
        21600
      );
      const streamPath = `/stream/${encodeURIComponent(validated.key)}?st=${encodeURIComponent(streamToken)}`;
      return jsonResponse(request, {
        ok: true,
        key: validated.key,
        size: obj.size,
        etag: obj.etag,
        streamPath,
        streamUrl: `${url.origin}${streamPath}`,
      });
    }

    return jsonResponse(request, { error: "Not Found" }, 404);
  },
};
