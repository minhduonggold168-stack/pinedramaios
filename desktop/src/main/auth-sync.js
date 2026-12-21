const crypto = require("node:crypto");
const http = require("node:http");
const os = require("node:os");
const {
  BRIDGE_BASE_URL,
  isGoogleClientConfigured,
} = require("../config/app-config");

const DEFAULT_REMOTE_ICE_SERVERS = Object.freeze([
  Object.freeze({ urls: "stun:stun.cloudflare.com:3478" }),
  Object.freeze({ urls: "stun:stun.l.google.com:19302" }),
]);
const ICE_CACHE_SAFETY_MARGIN_MS = 60 * 1000;
const ICE_CACHE_MAX_TTL_MS = 50 * 60 * 1000;
const ICE_CACHE_FALLBACK_TTL_MS = 5 * 60 * 1000;

function cloneIceServers(list) {
  return (Array.isArray(list) ? list : []).map((entry) => {
    const out = {
      urls: Array.isArray(entry.urls) ? [...entry.urls] : entry.urls,
    };
    if (entry.username) out.username = entry.username;
    if (entry.credential) out.credential = entry.credential;
    return out;
  });
}

function normalizeRemoteIceServers(raw) {
  if (!Array.isArray(raw)) return null;
  const out = [];
  for (const entry of raw) {
    if (!entry || typeof entry !== "object") continue;
    const rawUrls = Array.isArray(entry.urls)
      ? entry.urls
      : typeof entry.urls === "string"
        ? [entry.urls]
        : [];
    const urls = rawUrls
      .map((u) => (typeof u === "string" ? u.trim() : ""))
      .filter(Boolean);
    if (urls.length === 0) continue;
    const normalized = {
      urls: Array.isArray(entry.urls) ? urls : urls[0],
    };
    if (typeof entry.username === "string" && entry.username.trim()) {
      normalized.username = entry.username.trim();
    }
    if (typeof entry.credential === "string" && entry.credential.trim()) {
      normalized.credential = entry.credential.trim();
    }
    out.push(normalized);
  }
  return out.length > 0 ? out : null;
}

function toBase64Url(buffer) {
  return Buffer.from(buffer)
    .toString("base64")
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
}

function createPkcePair() {
  const verifier = toBase64Url(crypto.randomBytes(32));
  const challenge = toBase64Url(crypto.createHash("sha256").update(verifier).digest());
  const state = toBase64Url(crypto.randomBytes(16));
  return { verifier, challenge, state };
}

function formatMaskedTokenError(source, secretLength, errCode, errDesc) {
  const code = String(errCode || "token_exchange_error");
  const desc = String(errDesc || "Google từ chối trao đổi mã xác thực.");
  return `[source=${source}, secretLength=${Number(secretLength) || 0}] ${code}: ${desc}`;
}

class AuthSyncService {
  constructor(accountStore, options = {}) {
    this.accountStore = accountStore;
    this._explicitBridgeUrl = options.bridgeUrl ? String(options.bridgeUrl).replace(/\/+$/, "") : "";
    this.bridgeUrl = this._explicitBridgeUrl || BRIDGE_BASE_URL;
    this.fetchImpl = options.fetchImpl || fetch;
    this.oauthPopupRunner = options.oauthPopupRunner || null;
    this.nowFn = options.nowFn || (() => Date.now());
    this._iceServersCache = null;
  }

  clearRemoteIceServersCache() {
    this._iceServersCache = null;
  }

  async fetchRemoteIceServers({ forceRefresh = false } = {}) {
    const token = this.accountStore && typeof this.accountStore.getActiveSessionToken === "function"
      ? this.accountStore.getActiveSessionToken()
      : "";
    if (!token) {
      return {
        ok: false,
        iceServers: cloneIceServers(DEFAULT_REMOTE_ICE_SERVERS),
        turnConfigured: false,
        provider: "stun_fallback",
        cached: false,
        error: "not_signed_in",
      };
    }

    const nowMs = this.nowFn();
    if (
      !forceRefresh &&
      this._iceServersCache &&
      this._iceServersCache.token === token &&
      this._iceServersCache.expiresAtMs > nowMs
    ) {
      return {
        ok: true,
        iceServers: cloneIceServers(this._iceServersCache.iceServers),
        turnConfigured: this._iceServersCache.turnConfigured,
        provider: this._iceServersCache.provider,
        cached: true,
      };
    }

    try {
      const res = await this.fetchImpl(`${this.getBridgeUrl()}/api/remote/ice-servers`, {
        method: "GET",
        headers: { Authorization: `Bearer ${token}` },
      });
      if (!res || !res.ok) {
        return {
          ok: false,
          status: res ? res.status : 0,
          iceServers: cloneIceServers(DEFAULT_REMOTE_ICE_SERVERS),
          turnConfigured: false,
          provider: "stun_fallback",
          cached: false,
        };
      }
      const json = await res.json().catch(() => null);
      const iceServers = normalizeRemoteIceServers(json && json.iceServers);
      if (!iceServers) {
        return {
          ok: false,
          status: res.status,
          iceServers: cloneIceServers(DEFAULT_REMOTE_ICE_SERVERS),
          turnConfigured: false,
          provider: "stun_fallback",
          cached: false,
        };
      }

      const rawTtlSec = Number(json && json.ttl_sec);
      let cacheTtlMs = ICE_CACHE_FALLBACK_TTL_MS;
      if (Number.isFinite(rawTtlSec) && rawTtlSec > 0) {
        const rawMs = rawTtlSec * 1000;
        cacheTtlMs = rawMs > ICE_CACHE_SAFETY_MARGIN_MS * 2
          ? Math.min(ICE_CACHE_MAX_TTL_MS, rawMs - ICE_CACHE_SAFETY_MARGIN_MS)
          : Math.max(1000, Math.floor(rawMs * 0.8));
      }
      const turnConfigured = Boolean(json && json.turn_configured);
      const provider = typeof (json && json.provider) === "string" && json.provider.trim()
        ? json.provider.trim()
        : turnConfigured
          ? "turn"
          : "stun_only";

      this._iceServersCache = {
        token,
        iceServers: cloneIceServers(iceServers),
        turnConfigured,
        provider,
        expiresAtMs: nowMs + cacheTtlMs,
      };
      return {
        ok: true,
        iceServers: cloneIceServers(iceServers),
        turnConfigured,
        provider,
        ttlSec: Number.isFinite(rawTtlSec) && rawTtlSec > 0 ? rawTtlSec : Math.round(cacheTtlMs / 1000),
        cached: false,
      };
    } catch {
      return {
        ok: false,
        status: 0,
        iceServers: cloneIceServers(DEFAULT_REMOTE_ICE_SERVERS),
        turnConfigured: false,
        provider: "stun_fallback",
        cached: false,
      };
    }
  }

  getBridgeUrl() {
    if (this._explicitBridgeUrl) return this._explicitBridgeUrl;
    const settings = this.accountStore.getPublicSettings ? this.accountStore.getPublicSettings() : {};
    const custom = String(settings.cloudBridgeUrl || "").trim().replace(/\/+$/, "");
    return custom || BRIDGE_BASE_URL;
  }

  isCloudSyncOptIn() {
    const settings = this.accountStore.getPublicSettings ? this.accountStore.getPublicSettings() : {};
    return Boolean(settings.cloudSyncEnabled);
  }

  isMobilePairingOptIn() {
    const settings = this.accountStore.getPublicSettings ? this.accountStore.getPublicSettings() : {};
    return Boolean(settings.mobilePairingEnabled && settings.cloudSyncEnabled);
  }

  hasActiveSession() {
    return Boolean(this.accountStore && typeof this.accountStore.getActiveSessionToken === "function" && this.accountStore.getActiveSessionToken());
  }

  async fetchPendingRemoteCommandsV2() {
    const token = this.accountStore.getActiveSessionToken();
    if (!token) return [];
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/api/remote/pending`, {
      method: "GET",
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!res || !res.ok) return [];
    const json = await res.json().catch(() => null);
    return Array.isArray(json?.commands) ? json.commands : [];
  }

  async ackRemoteCommand(payload = {}) {
    const token = this.accountStore.getActiveSessionToken();
    if (!token || !payload.command_id) return { ok: false, skipped: true };
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/api/remote/ack`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify(payload),
    });
    const json = await res.json().catch(() => null);
    return { ok: Boolean(res && res.ok), status: res ? res.status : 0, command: json ? json.command : null };
  }

  async postRemoteSignal(payload = {}) {
    const token = this.accountStore.getActiveSessionToken();
    if (!token || !payload.kind || !payload.session_id) return { ok: false, skipped: true };
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/api/remote/signal`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify(payload),
    });
    const json = await res.json().catch(() => null);
    return { ok: Boolean(res && res.ok), status: res ? res.status : 0, data: json };
  }

  async pollRemoteSignals({ target = "pc", sessionId = "", consume = true } = {}) {
    const token = this.accountStore.getActiveSessionToken();
    if (!token) return [];
    const qs = new URLSearchParams({ target, consume: consume ? "1" : "0" });
    if (sessionId) qs.set("session_id", sessionId);
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/api/remote/signal?${qs.toString()}`, {
      method: "GET",
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!res || !res.ok) return [];
    const json = await res.json().catch(() => null);
    return Array.isArray(json?.signals) ? json.signals : [];
  }

  async publishDeviceStatus(profile = {}) {
    if (!this.isCloudSyncOptIn()) return { ok: false, skipped: true, reason: "cloud_sync_disabled" };
    const token = this.accountStore.getActiveSessionToken();
    if (!token) return { ok: false, skipped: true, reason: "not_signed_in" };
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/device/status`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({
        schema_version: 2,
        source_device: "pc",
        hw_tier: profile.tier || "cloud_only",
        model_version: profile.modelVersion || "none",
        status_label: profile.statusLabel || "Đang dùng gợi ý web",
        free_ram_mb: profile.freeRamMb ?? null,
        total_ram_mb: profile.totalRamMb ?? null,
        vram_total_mb: profile.vramTotalMb || 0,
        has_router_model: Boolean(profile.hasRouterModel),
      }),
    });
    return { ok: Boolean(res && res.ok) };
  }

  async fetchPendingRemoteCommands() {
    if (!this.isMobilePairingOptIn()) return [];
    const token = this.accountStore.getActiveSessionToken();
    if (!token) return [];
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/remote/commands?status=pending_confirm`, {
      method: "GET",
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!res || !res.ok) return [];
    const json = await res.json().catch(() => null);
    return Array.isArray(json?.commands) ? json.commands : [];
  }

  async confirmRemoteCommand(commandId, approved) {
    if (!this.isCloudSyncOptIn()) return { ok: false, skipped: true };
    const token = this.accountStore.getActiveSessionToken();
    if (!token || !commandId) return { ok: false, skipped: true };
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/remote/confirm`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({ command_id: commandId, approved: Boolean(approved), source_device: "pc" }),
    });
    return { ok: Boolean(res && res.ok) };
  }

  async submitRemoteFeedback(payload = {}) {
    if (!this.isCloudSyncOptIn()) return { ok: false, skipped: true };
    const token = this.accountStore.getActiveSessionToken();
    if (!token) return { ok: false, skipped: true };
    const res = await this.fetchImpl(`${this.getBridgeUrl()}/router/feedback`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({
        log_id: payload.logId,
        feedback: payload.feedback,
        note: payload.note || null,
        source_device: payload.sourceDevice || "pc",
        schema_version: 2,
      }),
    });
    return { ok: Boolean(res && res.ok) };
  }

  async startGoogleSignIn(parentWindow = null) {
    const clientId = this.accountStore.getEffectiveGoogleClientId();
    if (!isGoogleClientConfigured(clientId)) {
      throw new Error(
        "Chưa điền mã ứng dụng Google. Hãy mở Cài đặt → Tùy chọn nâng cao để nhập mã ứng dụng."
      );
    }
    const isCustomClient =
      typeof this.accountStore.hasCustomGoogleClientId === "function"
        ? this.accountStore.hasCustomGoogleClientId()
        : false;
    const localSecret = this.accountStore.getEffectiveGoogleClientSecret();

    // Fail fast BEFORE opening Google OAuth window if user entered a custom local Client ID without a secret
    if (isCustomClient && !localSecret) {
      throw new Error(
        "Bạn đang dùng mã ứng dụng Google riêng nhưng chưa lưu Mã phụ trợ Google. Hãy nhập Mã phụ trợ trong Cài đặt → Tùy chọn nâng cao rồi thử lại."
      );
    }

    const { verifier, challenge, state } = createPkcePair();

    const callbackData = this.oauthPopupRunner
      ? await this.oauthPopupRunner({ clientId, challenge, state, parentWindow })
      : await this.runLoopbackOAuthPopup({
          clientId,
          challenge,
          state,
          parentWindow,
        });

    const deviceName = os.hostname() || "PinePlay PC";
    let bridgeJson = null;

    // Default flow (built-in public Client ID): strictly exchange via Cloudflare Worker /auth/google/exchange
    if (!isCustomClient) {
      const exchRes = await this.fetchImpl(`${this.bridgeUrl}/auth/google/exchange`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          code: callbackData.code,
          code_verifier: verifier,
          redirect_uri: callbackData.redirectUri,
          client_id: clientId,
          device_name: deviceName,
        }),
      });
      if (!exchRes.ok) {
        const errJson = await exchRes.json().catch(() => ({}));
        const src = errJson.source || "cloudflare";
        const len =
          typeof errJson.secretLength === "number" ? errJson.secretLength : 0;
        if (errJson.error && String(errJson.error).includes("source=")) {
          throw new Error(String(errJson.error));
        }
        throw new Error(
          formatMaskedTokenError(
            src,
            len,
            errJson.google_error || errJson.code || `HTTP_${exchRes.status}`,
            errJson.google_error_description ||
              errJson.error ||
              `Không thể đăng nhập Google qua máy chủ (mã ${exchRes.status}).`
          )
        );
      }
      bridgeJson = await exchRes.json();
    } else {
      // Custom user-configured Google Client ID uses encrypted local secret directly
      const tokenParams = new URLSearchParams({
        code: callbackData.code,
        client_id: clientId,
        code_verifier: verifier,
        redirect_uri: callbackData.redirectUri,
        grant_type: "authorization_code",
      });
      if (localSecret) {
        tokenParams.set("client_secret", localSecret);
      }

      const googleTokenRes = await this.fetchImpl("https://oauth2.googleapis.com/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: tokenParams.toString(),
      });
      const googleTokenJson = await googleTokenRes.json().catch(() => ({}));
      if (!googleTokenRes.ok || !googleTokenJson.id_token) {
        throw new Error(
          formatMaskedTokenError(
            "local",
            localSecret.length,
            googleTokenJson.error || `HTTP_${googleTokenRes.status}`,
            googleTokenJson.error_description || "Google từ chối mã phụ trợ cục bộ."
          )
        );
      }

      const bridgeRes = await this.fetchImpl(`${this.bridgeUrl}/auth/google`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          id_token: googleTokenJson.id_token,
          device_name: deviceName,
        }),
      });
      bridgeJson = await bridgeRes.json();
      if (!bridgeRes.ok || !bridgeJson.session_token || !bridgeJson.user) {
        throw new Error(bridgeJson.error || `Không thể kết nối máy chủ đồng bộ (mã ${bridgeRes.status})`);
      }
    }

    if (!bridgeJson || !bridgeJson.session_token || !bridgeJson.user) {
      throw new Error("Không nhận được phiên đăng nhập hợp lệ.");
    }

    const account = this.accountStore.upsertAccount({
      user: bridgeJson.user,
      sessionToken: bridgeJson.session_token,
      expiresAt: bridgeJson.expires_at,
    });

    await this.syncNow().catch(() => null);
    return account;
  }

  runLoopbackOAuthPopup({ clientId, challenge, state, parentWindow }) {
    return new Promise((resolve, reject) => {
      let settled = false;
      let authWindow = null;

      const server = http.createServer((req, res) => {
        try {
          const address = server.address();
          const port = typeof address === "object" && address ? address.port : 0;
          const reqUrl = new URL(req.url || "/", `http://127.0.0.1:${port}`);
          if (reqUrl.pathname !== "/callback") {
            res.writeHead(404);
            res.end();
            return;
          }
          const returnedState = reqUrl.searchParams.get("state") || "";
          const errorParam = reqUrl.searchParams.get("error") || "";
          const codeParam = reqUrl.searchParams.get("code") || "";

          res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
          res.end(
            "<!doctype html><html><body style='background:#000;color:#fff;font-family:sans-serif;display:flex;align-items:center;justify-content:center;height:100vh'><h3>Đăng nhập hoàn tất. Cửa sổ sẽ tự đóng...</h3></body></html>"
          );

          if (settled) return;
          settled = true;
          clearTimeout(timeoutTimer);
          server.close();
          if (authWindow && !authWindow.isDestroyed()) {
            authWindow.close();
          }

          if (errorParam) {
            reject(new Error(`Google từ chối đăng nhập: ${errorParam}`));
            return;
          }
          if (!codeParam || returnedState !== state) {
            reject(new Error("Phiên xác thực Google không hợp lệ."));
            return;
          }
          resolve({
            code: codeParam,
            redirectUri: `http://127.0.0.1:${port}/callback`,
          });
        } catch (err) {
          if (!settled) {
            settled = true;
            reject(err);
          }
        }
      });

      const timeoutTimer = setTimeout(() => {
        if (settled) return;
        settled = true;
        try {
          server.close();
        } catch {
          // ignore
        }
        if (authWindow && !authWindow.isDestroyed()) {
          authWindow.close();
        }
        reject(new Error("Quá thời gian chờ đăng nhập Google."));
      }, 3 * 60 * 1000);

      server.on("error", (err) => {
        if (settled) return;
        settled = true;
        clearTimeout(timeoutTimer);
        reject(err);
      });

      server.listen(0, "127.0.0.1", () => {
        const { BrowserWindow } = require("electron");
        const address = server.address();
        const port = typeof address === "object" && address ? address.port : 0;
        const redirectUri = `http://127.0.0.1:${port}/callback`;
        const authUrl = new URL("https://accounts.google.com/o/oauth2/v2/auth");
        authUrl.searchParams.set("client_id", clientId);
        authUrl.searchParams.set("redirect_uri", redirectUri);
        authUrl.searchParams.set("response_type", "code");
        authUrl.searchParams.set("scope", "openid email profile");
        authUrl.searchParams.set("code_challenge", challenge);
        authUrl.searchParams.set("code_challenge_method", "S256");
        authUrl.searchParams.set("state", state);
        authUrl.searchParams.set("prompt", "select_account");

        authWindow = new BrowserWindow({
          width: 480,
          height: 660,
          parent: parentWindow || undefined,
          modal: Boolean(parentWindow),
          backgroundColor: "#000000",
          title: "Đăng nhập tài khoản Google",
          autoHideMenuBar: true,
          webPreferences: {
            contextIsolation: true,
            nodeIntegration: false,
            partition: "persist:oauth_temp",
          },
        });

        authWindow.on("closed", () => {
          if (settled) return;
          settled = true;
          clearTimeout(timeoutTimer);
          try {
            server.close();
          } catch {
            // ignore
          }
          reject(new Error("Đã đóng cửa sổ đăng nhập Google."));
        });

        authWindow.loadURL(authUrl.toString());
      });
    });
  }

  async syncNow() {
    const token = this.accountStore.getActiveSessionToken();
    const active = this.accountStore.getActiveAccount();
    if (!token || !active) {
      return { ok: false, skipped: true, reason: "Chưa đăng nhập tài khoản Google" };
    }
    const bucket = this.accountStore.ensureBucket(active.id);
    const outbox = [...bucket.pendingOutbox];
    for (let i = 0; i < outbox.length; i += 50) {
      const chunk = outbox.slice(i, i + 50);
      const pushRes = await this.fetchImpl(`${this.bridgeUrl}/sync`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${token}`,
        },
        body: JSON.stringify({ items: chunk }),
      });
      if (!pushRes.ok) {
        const errJson = await pushRes.json().catch(() => ({}));
        throw new Error(errJson.error || `Không thể đẩy đồng bộ (mã ${pushRes.status})`);
      }
      this.accountStore.clearPendingOutbox(chunk, active.id);
    }

    const pullUrl = bucket.lastSyncAt
      ? `${this.bridgeUrl}/sync?since=${encodeURIComponent(bucket.lastSyncAt)}`
      : `${this.bridgeUrl}/sync`;
    const pullRes = await this.fetchImpl(pullUrl, {
      method: "GET",
      headers: { Authorization: `Bearer ${token}` },
    });
    const pullJson = await pullRes.json();
    if (!pullRes.ok) {
      throw new Error(pullJson.error || `Không thể tải đồng bộ (mã ${pullRes.status})`);
    }
    const applied = this.accountStore.applyRemoteSyncItems(
      pullJson.items || [],
      pullJson.server_time || new Date().toISOString(),
      active.id
    );
    return {
      ok: true,
      pushed: outbox.length,
      applied,
      server_time: pullJson.server_time,
    };
  }

  async logoutActiveAccount() {
    this.clearRemoteIceServersCache();
    const token = this.accountStore.getActiveSessionToken();
    const active = this.accountStore.getActiveAccount();
    if (!active) {
      return null;
    }
    if (token) {
      await this.fetchImpl(`${this.bridgeUrl}/auth/logout`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}` },
      }).catch(() => null);
    }
    return this.accountStore.removeAccount(active.id);
  }

  async deleteActiveAccount() {
    this.clearRemoteIceServersCache();
    const token = this.accountStore.getActiveSessionToken();
    const active = this.accountStore.getActiveAccount();
    if (!active || !token) {
      throw new Error("Không có tài khoản Google đang đăng nhập.");
    }
    const res = await this.fetchImpl(`${this.bridgeUrl}/account`, {
      method: "DELETE",
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!res.ok && res.status !== 401) {
      const errJson = await res.json().catch(() => ({}));
      throw new Error(errJson.error || `Không thể xóa tài khoản (mã ${res.status})`);
    }
    return this.accountStore.removeAccount(active.id);
  }
}

module.exports = {
  AuthSyncService,
  createPkcePair,
  formatMaskedTokenError,
  DEFAULT_REMOTE_ICE_SERVERS,
};
