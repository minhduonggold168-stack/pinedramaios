import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const workerSource = fs.readFileSync(path.join(__dirname, "worker.js"), "utf8");
const workerModule = await import(
  `data:text/javascript;base64,${Buffer.from(workerSource, "utf8").toString("base64")}`
);
const { handleRequest, sha256Hex, _resetTestState } = workerModule;

class MockPreparedStatement {
  constructor(db, sql, bindings = []) {
    this.db = db;
    this.sql = sql.replace(/\s+/g, " ").trim();
    this.bindings = bindings;
  }

  bind(...args) {
    return new MockPreparedStatement(this.db, this.sql, args);
  }

  async first() {
    return this.db.execFirst(this.sql, this.bindings);
  }

  async all() {
    return { results: this.db.execAll(this.sql, this.bindings) };
  }

  async run() {
    this.db.execRun(this.sql, this.bindings);
    return { success: true };
  }
}

class MockD1Database {
  constructor() {
    this.users = new Map();
    this.sessions = new Map();
    this.syncItems = new Map();
    this.remoteCommands = new Map();
    this.webrtcSignals = new Map();
    this.batchCalls = 0;
  }

  prepare(sql) {
    return new MockPreparedStatement(this, sql);
  }

  async batch(statements) {
    this.batchCalls += 1;
    const results = [];
    for (const stmt of statements) {
      results.push(await stmt.run());
    }
    return results;
  }

  execFirst(sql, b) {
    if (sql.startsWith("SELECT id FROM users WHERE google_sub = ?1")) {
      for (const u of this.users.values()) {
        if (u.google_sub === b[0]) {
          return { id: u.id };
        }
      }
      return null;
    }
    if (sql.includes("FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token_hash = ?1")) {
      const sess = this.sessions.get(b[0]);
      if (!sess) return null;
      const user = this.users.get(sess.user_id);
      if (!user) return null;
      return {
        token_hash: sess.token_hash,
        user_id: sess.user_id,
        expires_at: sess.expires_at,
        email: user.email,
        name: user.name,
        picture: user.picture,
      };
    }
    if (sql.includes("FROM remote_device_commands WHERE command_id = ?1 AND user_id = ?2")) {
      const cmd = this.remoteCommands.get(b[0]);
      if (!cmd || cmd.user_id !== b[1]) return null;
      return { ...cmd };
    }
    throw new Error(`Unsupported execFirst SQL in test mock: ${sql}`);
  }

  execAll(sql, b) {
    if (sql.includes("SELECT collection, COUNT(*) AS cnt FROM user_sync_items WHERE user_id = ?1 AND deleted = 0 GROUP BY collection")) {
      const userId = b[0];
      const counts = new Map();
      for (const row of this.syncItems.values()) {
        if (row.user_id === userId && row.deleted === 0) {
          counts.set(row.collection, (counts.get(row.collection) || 0) + 1);
        }
      }
      return Array.from(counts.entries()).map(([collection, cnt]) => ({ collection, cnt }));
    }
    if (sql.startsWith("SELECT collection, item_id, payload_json, updated_at, deleted FROM user_sync_items WHERE user_id = ?1")) {
      const userId = b[0];
      let idx = 1;
      let collectionFilter = null;
      let sinceFilter = null;
      if (sql.includes("AND collection = ?")) {
        collectionFilter = b[idx];
        idx += 1;
      }
      if (sql.includes("AND updated_at > ?")) {
        sinceFilter = b[idx];
      }
      return Array.from(this.syncItems.values())
        .filter((row) => {
          if (row.user_id !== userId) return false;
          if (collectionFilter && row.collection !== collectionFilter) return false;
          if (sinceFilter && !(row.updated_at > sinceFilter)) return false;
          return true;
        })
        .sort((a, c) => a.updated_at.localeCompare(c.updated_at))
        .map((row) => ({ ...row }));
    }
    if (sql.includes("FROM remote_device_commands WHERE user_id = ?1")) {
      const userId = b[0];
      let rows = Array.from(this.remoteCommands.values()).filter((r) => r.user_id === userId);
      if (sql.includes("AND status = ?2")) {
        rows = rows.filter((r) => r.status === b[1]);
      } else if (sql.includes("AND status IN ('queued', 'confirmed')")) {
        rows = rows.filter((r) => r.status === "queued" || r.status === "confirmed");
      }
      if (sql.includes("ORDER BY created_at DESC")) {
        rows.sort((a, c) => c.created_at.localeCompare(a.created_at));
      } else {
        rows.sort((a, c) => a.created_at.localeCompare(c.created_at));
      }
      return rows.map((r) => ({ ...r }));
    }
    if (sql.includes("FROM remote_webrtc_signals WHERE user_id = ?1 AND target = ?2")) {
      const userId = b[0];
      const target = b[1];
      const hasSession = sql.includes("AND session_id = ?3");
      const sessionId = hasSession ? b[2] : null;
      const nowMs = hasSession ? b[3] : b[2];
      return Array.from(this.webrtcSignals.values())
        .filter((s) => s.user_id === userId && s.target === target && (!sessionId || s.session_id === sessionId) && s.expires_at > nowMs)
        .sort((a, c) => a.created_at.localeCompare(c.created_at))
        .map((s) => ({ ...s }));
    }
    throw new Error(`Unsupported execAll SQL in test mock: ${sql}`);
  }

  execRun(sql, b) {
    if (sql.startsWith("INSERT INTO users")) {
      const [id, google_sub, email, name, picture, created_at, updated_at] = b;
      let existing = null;
      for (const u of this.users.values()) {
        if (u.google_sub === google_sub) {
          existing = u;
          break;
        }
      }
      if (existing) {
        existing.email = email;
        existing.name = name;
        existing.picture = picture;
        existing.updated_at = updated_at;
      } else {
        this.users.set(id, { id, google_sub, email, name, picture, created_at, updated_at });
      }
      return;
    }
    if (sql.startsWith("INSERT INTO sessions")) {
      const [token_hash, user_id, device_name, created_at, expires_at, last_seen_at] = b;
      this.sessions.set(token_hash, { token_hash, user_id, device_name, created_at, expires_at, last_seen_at });
      return;
    }
    if (sql.startsWith("DELETE FROM sessions WHERE token_hash = ?1")) {
      this.sessions.delete(b[0]);
      return;
    }
    if (sql.startsWith("DELETE FROM sessions WHERE user_id = ?1")) {
      for (const [k, v] of this.sessions.entries()) {
        if (v.user_id === b[0]) this.sessions.delete(k);
      }
      return;
    }
    if (sql.startsWith("DELETE FROM user_sync_items WHERE user_id = ?1")) {
      for (const [k, v] of this.syncItems.entries()) {
        if (v.user_id === b[0]) this.syncItems.delete(k);
      }
      return;
    }
    if (sql.startsWith("DELETE FROM users WHERE id = ?1")) {
      this.users.delete(b[0]);
      return;
    }
    if (sql.startsWith("INSERT INTO user_sync_items")) {
      const [user_id, collection, item_id, payload_json, updated_at, deleted] = b;
      const key = `${user_id}::${collection}::${item_id}`;
      const existing = this.syncItems.get(key);
      if (!existing) {
        this.syncItems.set(key, { user_id, collection, item_id, payload_json, updated_at, deleted });
        return;
      }
      if (
        updated_at > existing.updated_at ||
        (updated_at === existing.updated_at && deleted >= existing.deleted)
      ) {
        this.syncItems.set(key, { user_id, collection, item_id, payload_json, updated_at, deleted });
      }
      return;
    }
    if (sql.startsWith("INSERT INTO remote_device_commands")) {
      const [
        command_id,
        user_id,
        schema_version,
        source_device,
        action,
        args_json,
        risk_tier,
        requires_confirm,
        status,
        result_text,
        created_at,
        updated_at,
      ] = b;
      const existing = this.remoteCommands.get(command_id);
      if (existing && existing.user_id !== user_id) return;
      this.remoteCommands.set(command_id, {
        command_id,
        user_id,
        schema_version,
        source_device,
        action,
        args_json,
        risk_tier,
        requires_confirm,
        status,
        result_text,
        created_at: existing ? existing.created_at : created_at,
        updated_at,
      });
      return;
    }
    if (sql.startsWith("UPDATE remote_device_commands SET")) {
      const [action, args_json, risk_tier, requires_confirm, status, result_text, updated_at, command_id, user_id] = b;
      const existing = this.remoteCommands.get(command_id);
      if (!existing || existing.user_id !== user_id) return;
      this.remoteCommands.set(command_id, {
        ...existing,
        action,
        args_json,
        risk_tier,
        requires_confirm,
        status,
        result_text,
        updated_at,
      });
      return;
    }
    if (sql.startsWith("DELETE FROM remote_device_commands WHERE user_id = ?1")) {
      for (const [k, v] of this.remoteCommands.entries()) {
        if (v.user_id === b[0]) this.remoteCommands.delete(k);
      }
      return;
    }
    if (sql.startsWith("DELETE FROM remote_webrtc_signals WHERE expires_at <= ?1")) {
      for (const [k, v] of this.webrtcSignals.entries()) {
        if (v.expires_at <= b[0]) this.webrtcSignals.delete(k);
      }
      return;
    }
    if (sql.startsWith("DELETE FROM remote_webrtc_signals WHERE user_id = ?1 AND session_id = ?2")) {
      for (const [k, v] of this.webrtcSignals.entries()) {
        if (v.user_id === b[0] && v.session_id === b[1]) this.webrtcSignals.delete(k);
      }
      return;
    }
    if (sql.startsWith("DELETE FROM remote_webrtc_signals WHERE signal_id = ?1 AND user_id = ?2")) {
      const sig = this.webrtcSignals.get(b[0]);
      if (sig && sig.user_id === b[1]) this.webrtcSignals.delete(b[0]);
      return;
    }
    if (sql.startsWith("DELETE FROM remote_webrtc_signals WHERE user_id = ?1")) {
      for (const [k, v] of this.webrtcSignals.entries()) {
        if (v.user_id === b[0]) this.webrtcSignals.delete(k);
      }
      return;
    }
    if (sql.startsWith("INSERT INTO remote_webrtc_signals")) {
      const [signal_id, user_id, session_id, sender, target, kind, payload_json, expires_at, created_at] = b;
      this.webrtcSignals.set(signal_id, {
        signal_id,
        user_id,
        session_id,
        sender,
        target,
        kind,
        payload_json,
        expires_at,
        created_at,
      });
      return;
    }
    throw new Error(`Unsupported execRun SQL in test mock: ${sql}`);
  }
}

function toBase64Url(input) {
  const buf = typeof input === "string" ? Buffer.from(input, "utf8") : Buffer.from(input);
  return buf.toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

async function createTestRsaIdentity(kid = "test-kid-1") {
  const keyPair = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"]
  );
  const publicJwk = await crypto.subtle.exportKey("jwk", keyPair.publicKey);
  publicJwk.kid = kid;
  publicJwk.use = "sig";
  publicJwk.alg = "RS256";
  return { keyPair, publicJwk, kid };
}

async function signJwt(privateKey, header, claims) {
  const h = toBase64Url(JSON.stringify(header));
  const p = toBase64Url(JSON.stringify(claims));
  const signingInput = new TextEncoder().encode(`${h}.${p}`);
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", privateKey, signingInput);
  return `${h}.${p}.${toBase64Url(sig)}`;
}

function createEnvAndFetch(jwksKeys, extraEnv = {}, geminiResponder = null) {
  const db = new MockD1Database();
  const env = {
    DB: db,
    GOOGLE_CLIENT_IDS: "desktop-client-id.apps.googleusercontent.com",
    GEMINI_API_KEY: "test-gemini-secret-value",
    ...extraEnv,
  };
  let jwksFetchCount = 0;
  let geminiFetchCount = 0;

  const fetchImpl = async (url, init) => {
    const target = String(url);
    if (target.includes("oauth2/v3/certs")) {
      jwksFetchCount += 1;
      return new Response(JSON.stringify({ keys: jwksKeys }), {
        status: 200,
        headers: {
          "Content-Type": "application/json",
          "Cache-Control": "public, max-age=300",
        },
      });
    }
    if (target.includes("generativelanguage.googleapis.com")) {
      geminiFetchCount += 1;
      if (geminiResponder) {
        return geminiResponder(url, init);
      }
      const sse = 'data: {"candidates":[{"content":{"parts":[{"text":"Xin chao"}]}}]}\n\n';
      return new Response(sse, {
        status: 200,
        headers: { "Content-Type": "text/event-stream; charset=utf-8" },
      });
    }
    throw new Error(`Unexpected external fetch in test: ${target}`);
  };

  return {
    db,
    env,
    fetchImpl,
    getJwksFetchCount: () => jwksFetchCount,
    getGeminiFetchCount: () => geminiFetchCount,
  };
}

test("health and read-only config endpoints + CORS safety", async () => {
  _resetTestState();
  const { env } = createEnvAndFetch([]);

  const healthRes = await handleRequest(
    new Request("https://pineplay-bridge.minhduonggold168.workers.dev/health", {
      headers: { Origin: "https://minhduonggold168-stack.github.io" },
    }),
    env
  );
  assert.equal(healthRes.status, 200);
  assert.equal(
    healthRes.headers.get("Access-Control-Allow-Origin"),
    "https://minhduonggold168-stack.github.io"
  );
  assert.deepEqual(await healthRes.json(), { ok: true, auth_mode: "cloud-google" });

  const cfgRes = await handleRequest(
    new Request("https://pineplay-bridge.minhduonggold168.workers.dev/config", {
      headers: { Origin: "https://evil.example" },
    }),
    env
  );
  assert.equal(cfgRes.status, 200);
  assert.equal(cfgRes.headers.get("Access-Control-Allow-Origin"), null);
  assert.equal(cfgRes.headers.get("Cache-Control"), "no-store");
  const cfgJson = await cfgRes.json();
  assert.equal(cfgJson.auth_mode, "cloud-google");
  assert.equal(cfgJson.cloud_sync, true);
  assert.equal(cfgJson.vault_url, "");

  const postCfgRes = await handleRequest(
    new Request("https://pineplay-bridge.minhduonggold168.workers.dev/config", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ vault_url: "https://bad.trycloudflare.com" }),
    }),
    env
  );
  assert.equal(postCfgRes.status, 405);
});

test("POST /auth/google rejects invalid signature, wrong aud, expired exp, unverified email", async () => {
  _resetTestState();
  const idA = await createTestRsaIdentity("kid-main");
  const idOther = await createTestRsaIdentity("kid-main");
  const { env, fetchImpl } = createEnvAndFetch([idA.publicJwk]);
  const nowSec = Math.floor(Date.now() / 1000);

  const baseClaims = {
    iss: "https://accounts.google.com",
    aud: "desktop-client-id.apps.googleusercontent.com",
    sub: "google-sub-123",
    email: "creator@gmail.com",
    email_verified: true,
    name: "Creator",
    exp: nowSec + 3600,
  };

  // 1. Wrong key signature
  const wrongSigToken = await signJwt(idOther.keyPair.privateKey, { alg: "RS256", kid: "kid-main" }, baseClaims);
  const resWrongSig = await handleRequest(
    new Request("https://bridge.example/auth/google", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id_token: wrongSigToken }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(resWrongSig.status, 401);

  // 2. Wrong audience
  const wrongAudToken = await signJwt(
    idA.keyPair.privateKey,
    { alg: "RS256", kid: "kid-main" },
    { ...baseClaims, aud: "wrong-client.apps.googleusercontent.com" }
  );
  const resWrongAud = await handleRequest(
    new Request("https://bridge.example/auth/google", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id_token: wrongAudToken }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(resWrongAud.status, 401);

  // 3. Expired token
  const expiredToken = await signJwt(
    idA.keyPair.privateKey,
    { alg: "RS256", kid: "kid-main" },
    { ...baseClaims, exp: nowSec - 120 }
  );
  const resExpired = await handleRequest(
    new Request("https://bridge.example/auth/google", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id_token: expiredToken }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(resExpired.status, 401);

  // 4. email_verified: false
  const unverifiedToken = await signJwt(
    idA.keyPair.privateKey,
    { alg: "RS256", kid: "kid-main" },
    { ...baseClaims, email_verified: false }
  );
  const resUnverified = await handleRequest(
    new Request("https://bridge.example/auth/google", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id_token: unverifiedToken }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(resUnverified.status, 401);
});

test("POST /auth/google hashes session token and supports multi-account LWW /sync + DELETE /account", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-valid");
  const { db, env, fetchImpl, getJwksFetchCount } = createEnvAndFetch([rsa.publicJwk]);
  const nowSec = Math.floor(Date.now() / 1000);

  const tokenUser1 = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-valid" },
    {
      iss: "https://accounts.google.com",
      aud: "desktop-client-id.apps.googleusercontent.com",
      sub: "sub-user-1",
      email: "User1@Gmail.com",
      email_verified: true,
      name: "KenH 1",
      exp: nowSec + 3600,
    }
  );
  const tokenUser2 = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-valid" },
    {
      iss: "accounts.google.com",
      aud: "desktop-client-id.apps.googleusercontent.com",
      sub: "sub-user-2",
      email: "user2@gmail.com",
      email_verified: true,
      name: "Kenh 2",
      exp: nowSec + 3600,
    }
  );

  const authRes1 = await handleRequest(
    new Request("https://bridge.example/auth/google", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id_token: tokenUser1, device_name: "Win11-PC" }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(authRes1.status, 200);
  const auth1 = await authRes1.json();
  assert.ok(auth1.session_token && auth1.session_token.length === 64);
  assert.equal(auth1.user.email, "user1@gmail.com");

  // Verify raw token is NEVER stored in DB, only SHA-256 hash
  assert.equal(db.sessions.has(auth1.session_token), false);
  const expectedHash1 = await sha256Hex(auth1.session_token);
  assert.equal(db.sessions.has(expectedHash1), true);

  // Second login should reuse cached JWKS
  const authRes2 = await handleRequest(
    new Request("https://bridge.example/auth/google", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id_token: tokenUser2 }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(authRes2.status, 200);
  const auth2 = await authRes2.json();
  assert.equal(getJwksFetchCount(), 1);

  // Sync LWW merge: initial write at T10
  const postSync1 = await handleRequest(
    new Request("https://bridge.example/sync", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${auth1.session_token}`,
      },
      body: JSON.stringify({
        items: [
          {
            collection: "ideas",
            item_id: "idea-1",
            updated_at: "2026-12-18T10:00:00.000Z",
            payload: { note: "Initial idea" },
          },
          {
            collection: "liked",
            item_id: "yt-abc",
            updated_at: "2026-12-18T10:01:00.000Z",
            payload: { title: "Video hay" },
          },
        ],
      }),
    }),
    env
  );
  assert.equal(postSync1.status, 200);

  // Overwrite idea-1 with NEWER timestamp T15
  await handleRequest(
    new Request("https://bridge.example/sync", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${auth1.session_token}`,
      },
      body: JSON.stringify({
        items: [
          {
            collection: "ideas",
            item_id: "idea-1",
            updated_at: "2026-12-18T10:15:00.000Z",
            payload: { note: "Updated idea v2" },
          },
        ],
      }),
    }),
    env
  );

  // Attempt STALE write at T12 -> must NOT overwrite T15
  await handleRequest(
    new Request("https://bridge.example/sync", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${auth1.session_token}`,
      },
      body: JSON.stringify({
        items: [
          {
            collection: "ideas",
            item_id: "idea-1",
            updated_at: "2026-12-18T10:12:00.000Z",
            payload: { note: "Stale overwrite attempt" },
          },
        ],
      }),
    }),
    env
  );

  const getSync1 = await handleRequest(
    new Request("https://bridge.example/sync?collection=ideas", {
      headers: { Authorization: `Bearer ${auth1.session_token}` },
    }),
    env
  );
  assert.equal(getSync1.status, 200);
  const sync1Data = await getSync1.json();
  assert.equal(sync1Data.items.length, 1);
  assert.equal(sync1Data.items[0].payload.note, "Updated idea v2");

  // Account 2 cannot see Account 1's items
  const getSync2 = await handleRequest(
    new Request("https://bridge.example/sync", {
      headers: { Authorization: `Bearer ${auth2.session_token}` },
    }),
    env
  );
  assert.equal((await getSync2.json()).items.length, 0);

  // Check /me counts
  const meRes = await handleRequest(
    new Request("https://bridge.example/me", {
      headers: { Authorization: `Bearer ${auth1.session_token}` },
    }),
    env
  );
  assert.equal(meRes.status, 200);
  const meJson = await meRes.json();
  assert.equal(meJson.counts.ideas, 1);
  assert.equal(meJson.counts.liked, 1);
  assert.equal(meJson.total_items, 2);

  // Delete tombstone at T20
  await handleRequest(
    new Request("https://bridge.example/sync", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${auth1.session_token}`,
      },
      body: JSON.stringify({
        items: [
          {
            collection: "liked",
            item_id: "yt-abc",
            updated_at: "2026-12-18T10:20:00.000Z",
            deleted: true,
          },
        ],
      }),
    }),
    env
  );
  const meAfterDel = await (
    await handleRequest(
      new Request("https://bridge.example/me", {
        headers: { Authorization: `Bearer ${auth1.session_token}` },
      }),
      env
    )
  ).json();
  assert.equal(meAfterDel.counts.liked, 0);

  // DELETE /account deletes user 1 only (even if client passes fake user_id of user 2)
  const delAcc1 = await handleRequest(
    new Request(`https://bridge.example/account?user_id=${encodeURIComponent(auth2.user.id)}`, {
      method: "DELETE",
      headers: {
        Authorization: `Bearer ${auth1.session_token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ user_id: auth2.user.id, email: auth2.user.email }),
    }),
    env
  );
  assert.equal(delAcc1.status, 200);
  assert.ok(db.batchCalls >= 1);
  assert.equal(db.users.has(auth1.user.id), false);
  assert.equal(db.users.has(auth2.user.id), true);

  // Deleted user token immediately fails
  const meAfterDelete = await handleRequest(
    new Request("https://bridge.example/me", {
      headers: { Authorization: `Bearer ${auth1.session_token}` },
    }),
    env
  );
  assert.equal(meAfterDelete.status, 401);

  // Logout deletes session 2
  const logoutRes = await handleRequest(
    new Request("https://bridge.example/auth/logout", {
      method: "POST",
      headers: { Authorization: `Bearer ${auth2.session_token}` },
    }),
    env
  );
  assert.equal(logoutRes.status, 200);
  const meAfterLogout = await handleRequest(
    new Request("https://bridge.example/me", {
      headers: { Authorization: `Bearer ${auth2.session_token}` },
    }),
    env
  );
  assert.equal(meAfterLogout.status, 401);
});

test("POST /ai/gemini enforces auth and streams response when authenticated", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-ai");
  let seenApiKeyHeader = "";
  const { env, fetchImpl, getGeminiFetchCount } = createEnvAndFetch([rsa.publicJwk], {}, (_url, init) => {
    seenApiKeyHeader = init.headers["x-goog-api-key"];
    return new Response('data: {"candidates":[{"content":{"parts":[{"text":"Tom tat xong"}]}}]}\n\n', {
      status: 200,
      headers: { "Content-Type": "text/event-stream; charset=utf-8" },
    });
  });

  // Unauthenticated blocked
  const unauthRes = await handleRequest(
    new Request("https://bridge.example/ai/gemini", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ prompt: "Tom tat", mode: "fast" }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(unauthRes.status, 401);
  assert.equal(getGeminiFetchCount(), 0);

  // Sign in cleanly
  const nowSec = Math.floor(Date.now() / 1000);
  const idToken = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-ai" },
    {
      iss: "https://accounts.google.com",
      aud: "desktop-client-id.apps.googleusercontent.com",
      sub: "sub-ai-user",
      email: "aiuser@gmail.com",
      email_verified: true,
      exp: nowSec + 3600,
    }
  );
  const authJson = await (
    await handleRequest(
      new Request("https://bridge.example/auth/google", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id_token: idToken }),
      }),
      env,
      { fetchImpl }
    )
  ).json();

  const aiRes = await handleRequest(
    new Request("https://bridge.example/ai/gemini", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${authJson.session_token}`,
      },
      body: JSON.stringify({ prompt: "Tom tat noi dung", mode: "deep" }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(aiRes.status, 200);
  assert.equal(seenApiKeyHeader, "test-gemini-secret-value");
  const streamText = await aiRes.text();
  assert.match(streamText, /Tom tat xong/);

  // Per-user rate limit enforcement (30 req/min)
  let hit429 = false;
  for (let i = 0; i < 31; i += 1) {
    const r = await handleRequest(
      new Request("https://bridge.example/ai/gemini", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${authJson.session_token}`,
        },
        body: JSON.stringify({ prompt: "Ping", mode: "fast" }),
      }),
      env,
      { fetchImpl }
    );
    if (r.status === 429) {
      hit429 = true;
      const errBody = await r.json();
      assert.equal(errBody.code, "rate_limited");
      assert.ok(Number(errBody.retry_after_sec) >= 1);
      break;
    }
  }
  assert.equal(hit429, true);
});

test("POST /auth/google/exchange verifies loopback redirect_uri, injects Cloudflare secret safely, and hashes session token", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-exch");
  const nowSec = Math.floor(Date.now() / 1000);
  const signedIdToken = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-exch" },
    {
      iss: "https://accounts.google.com",
      aud: "desktop-client-id.apps.googleusercontent.com",
      sub: "sub-exch-user",
      email: "exchuser@gmail.com",
      email_verified: true,
      name: "One Click User",
      exp: nowSec + 3600,
    }
  );

  let seenSecretInGooglePost = "";
  const db = new MockD1Database();
  const env = {
    DB: db,
    GOOGLE_CLIENT_IDS: "desktop-client-id.apps.googleusercontent.com",
    GOOGLE_DESKTOP_CLIENT_SECRET: "cloudflare-only-desktop-secret",
  };
  const fetchImpl = async (url, init) => {
    const target = String(url);
    if (target.includes("oauth2/v3/certs")) {
      return new Response(JSON.stringify({ keys: [rsa.publicJwk] }), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      });
    }
    if (target === "https://oauth2.googleapis.com/token") {
      const form = new URLSearchParams(String(init.body || ""));
      seenSecretInGooglePost = form.get("client_secret") || "";
      assert.equal(form.get("code"), "auth-code-123");
      assert.equal(form.get("code_verifier"), "verifier-xyz");
      return new Response(JSON.stringify({ id_token: signedIdToken }), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      });
    }
    throw new Error(`Unexpected fetch: ${target}`);
  };

  // Reject non-loopback redirect_uri
  for (const badRedirect of [
    "https://evil.example/callback",
    "http://192.168.1.5:8080/callback",
    "http://user:pass@127.0.0.1:9000/callback",
  ]) {
    const badRes = await handleRequest(
      new Request("https://bridge.example/auth/google/exchange", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          code: "auth-code-123",
          code_verifier: "verifier-xyz",
          redirect_uri: badRedirect,
        }),
      }),
      env,
      { fetchImpl }
    );
    assert.equal(badRes.status, 400);
  }

  // Reject missing code_verifier
  const missingVerifierRes = await handleRequest(
    new Request("https://bridge.example/auth/google/exchange", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        code: "auth-code-123",
        redirect_uri: "http://127.0.0.1:43210/callback",
      }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(missingVerifierRes.status, 400);

  // Valid loopback exchange
  const okRes = await handleRequest(
    new Request("https://bridge.example/auth/google/exchange", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        code: "auth-code-123",
        code_verifier: "verifier-xyz",
        redirect_uri: "http://127.0.0.1:43210/callback",
        client_id: "desktop-client-id.apps.googleusercontent.com",
        device_name: "Win11-Share",
      }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(okRes.status, 200);
  assert.equal(seenSecretInGooglePost, "cloudflare-only-desktop-secret");

  const rawRespText = await okRes.text();
  assert.equal(rawRespText.includes("cloudflare-only-desktop-secret"), false);
  const okJson = JSON.parse(rawRespText);
  assert.equal(okJson.user.email, "exchuser@gmail.com");
  assert.equal(db.sessions.has(okJson.session_token), false);
  assert.equal(db.sessions.has(await sha256Hex(okJson.session_token)), true);

  // Check /config readiness diagnostic & GOOGLE_CLIENT_SECRET alias
  const cfgReady = await (
    await handleRequest(new Request("https://bridge.example/config"), env, { fetchImpl })
  ).json();
  assert.equal(cfgReady.oauth_exchange_ready, true);
  assert.equal(cfgReady.google_client_ids_count, 1);

  const aliasEnv = {
    DB: new MockD1Database(),
    GOOGLE_CLIENT_IDS: "desktop-client-id.apps.googleusercontent.com",
    GOOGLE_CLIENT_SECRET: "alias-desktop-secret",
  };
  const aliasRes = await handleRequest(
    new Request("https://bridge.example/auth/google/exchange", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        code: "auth-code-123",
        code_verifier: "verifier-xyz",
        redirect_uri: "http://127.0.0.1:43210/callback",
      }),
    }),
    aliasEnv,
    { fetchImpl }
  );
  assert.equal(aliasRes.status, 200);
  assert.equal(seenSecretInGooglePost, "alias-desktop-secret");

  // Clear message when both secrets missing on Worker
  const noSecretEnv = {
    DB: new MockD1Database(),
    GOOGLE_CLIENT_IDS: "desktop-client-id.apps.googleusercontent.com",
  };
  const noSecretFetch = async (url) => {
    if (String(url).includes("oauth2/v3/certs")) {
      return new Response(JSON.stringify({ keys: [rsa.publicJwk] }), { status: 200 });
    }
    return new Response(JSON.stringify({ error: "invalid_request", error_description: "client_secret is missing." }), {
      status: 400,
    });
  };
  const missingSecRes = await handleRequest(
    new Request("https://bridge.example/auth/google/exchange", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        code: "auth-code-123",
        code_verifier: "verifier-xyz",
        redirect_uri: "http://127.0.0.1:43210/callback",
      }),
    }),
    noSecretEnv,
    { fetchImpl: noSecretFetch }
  );
  assert.equal(missingSecRes.status, 500);
  const missingJson = await missingSecRes.json();
  assert.equal(missingJson.code, "worker_client_secret_missing");
  assert.equal(missingJson.source, "cloudflare");
  assert.equal(missingJson.secretLength, 0);
});

test("Worker sanitizes quoted secret, supports multiple GOOGLE_CLIENT_IDS + iOS client ID, masks token errors, and serves /youtube/search", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-multi");
  const nowSec = Math.floor(Date.now() / 1000);
  const iosJwt = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-multi" },
    {
      iss: "https://accounts.google.com",
      aud: "ios-client-id.apps.googleusercontent.com",
      sub: "sub-ios-1",
      email: "iosuser@gmail.com",
      email_verified: true,
      name: "iOS User",
      exp: nowSec + 3600,
    }
  );

  let seenFormSecret = "";
  let seenContentType = "";
  const rawSecretWithNoise = '  "quoted-desktop-secret-value" \r\n';
  const db = new MockD1Database();
  const env = {
    DB: db,
    GOOGLE_CLIENT_IDS: "pc-client-id.apps.googleusercontent.com, ios-client-id.apps.googleusercontent.com",
    GOOGLE_IOS_CLIENT_ID: "ios-client-id.apps.googleusercontent.com",
    GOOGLE_DESKTOP_CLIENT_SECRET: rawSecretWithNoise,
  };

  const fetchImpl = async (url, init) => {
    const target = String(url);
    if (target.includes("oauth2/v3/certs")) {
      return new Response(JSON.stringify({ keys: [rsa.publicJwk] }), { status: 200 });
    }
    if (target === "https://oauth2.googleapis.com/token") {
      seenContentType = init.headers["Content-Type"] || "";
      const form = new URLSearchParams(String(init.body || ""));
      seenFormSecret = form.get("client_secret") || "";
      return new Response(
        JSON.stringify({
          error: "invalid_client",
          error_description: "The OAuth client was not found.",
        }),
        { status: 401, headers: { "Content-Type": "application/json" } }
      );
    }
    if (target.includes("youtube.com/youtubei/v1/search")) {
      return new Response(
        JSON.stringify({
          contents: {
            a: {
              videoRenderer: {
                videoId: "dQw4w9WgXcQ",
                title: { runs: [{ text: "Nhac Acoustic Test" }] },
                ownerText: { runs: [{ text: "Pine Channel", navigationEndpoint: { browseEndpoint: { browseId: "UC123" } } }] },
                lengthText: { simpleText: "3:45" },
                shortViewCountText: { simpleText: "10 N lượt xem" },
              },
            },
          },
        }),
        { status: 200, headers: { "Content-Type": "application/json" } }
      );
    }
    throw new Error(`Unexpected fetch: ${target}`);
  };

  // Multi Client IDs + /config exposes ios_google_client_id + desktop_secret_length
  const cfg = await (await handleRequest(new Request("https://bridge.example/config"), env, { fetchImpl })).json();
  assert.equal(cfg.google_client_ids_count, 2);
  assert.equal(cfg.ios_google_client_id, "ios-client-id.apps.googleusercontent.com");
  assert.equal(cfg.desktop_secret_length, "quoted-desktop-secret-value".length);

  // iOS ID token is accepted by /auth/google when listed in GOOGLE_CLIENT_IDS
  const iosAuthRes = await handleRequest(
    new Request("https://bridge.example/auth/google", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id_token: iosJwt, device_name: "iPhone" }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(iosAuthRes.status, 200);

  // Worker trims surrounding quotes + whitespace and masks secret on error
  const failExchRes = await handleRequest(
    new Request("https://bridge.example/auth/google/exchange", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        code: "bad-code",
        code_verifier: "verifier-1",
        redirect_uri: "http://127.0.0.1:4567/callback",
        client_id: "pc-client-id.apps.googleusercontent.com",
      }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(failExchRes.status, 401);
  assert.equal(seenContentType, "application/x-www-form-urlencoded");
  assert.equal(seenFormSecret, "quoted-desktop-secret-value");
  const failText = await failExchRes.text();
  assert.equal(failText.includes("quoted-desktop-secret-value"), false);
  const failJson = JSON.parse(failText);
  assert.equal(failJson.source, "cloudflare");
  assert.equal(failJson.secretLength, "quoted-desktop-secret-value".length);
  assert.equal(failJson.google_error, "invalid_client");

  // /youtube/search returns parsed results without API key
  const ytRes = await handleRequest(
    new Request("https://bridge.example/youtube/search?q=nhac%20acoustic"),
    env,
    { fetchImpl }
  );
  assert.equal(ytRes.status, 200);
  const ytJson = await ytRes.json();
  assert.equal(ytJson.ok, true);
  assert.equal(ytJson.items.length, 1);
  assert.equal(ytJson.items[0].id, "dQw4w9WgXcQ");
});

test("remote commands, router feedback, and device status enforce auth, red-tier block, forced yellow confirm, and backward compatibility", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-remote");
  const { env, fetchImpl } = createEnvAndFetch([rsa.publicJwk]);
  const nowSec = Math.floor(Date.now() / 1000);

  // 1. Unauthenticated requests MUST fail with 401
  for (const [method, pathUrl, body] of [
    ["POST", "https://bridge.example/remote/command", { action: "sys_health" }],
    ["GET", "https://bridge.example/remote/commands", null],
    ["POST", "https://bridge.example/router/feedback", { log_id: "l1", feedback: "ok" }],
    ["GET", "https://bridge.example/device/status", null],
    ["POST", "https://bridge.example/device/status", { hw_tier: "light" }],
  ]) {
    const res = await handleRequest(
      new Request(pathUrl, {
        method,
        headers: body ? { "Content-Type": "application/json" } : {},
        body: body ? JSON.stringify(body) : undefined,
      }),
      env,
      { fetchImpl }
    );
    assert.equal(res.status, 401, `${method} ${pathUrl} should require auth`);
  }

  // Sign in user
  const idToken = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-remote" },
    {
      iss: "https://accounts.google.com",
      aud: "desktop-client-id.apps.googleusercontent.com",
      sub: "sub-remote-1",
      email: "remote@gmail.com",
      email_verified: true,
      exp: nowSec + 3600,
    }
  );
  const auth = await (
    await handleRequest(
      new Request("https://bridge.example/auth/google", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id_token: idToken, device_name: "iPhone" }),
      }),
      env,
      { fetchImpl }
    )
  ).json();
  const headers = {
    "Content-Type": "application/json",
    Authorization: `Bearer ${auth.session_token}`,
  };

  // 2. Red-tier commands blocked with 403 on BOTH /remote/command and /sync
  const redRes = await handleRequest(
    new Request("https://bridge.example/remote/command", {
      method: "POST",
      headers,
      body: JSON.stringify({ action: "fs_read_file", args: { path: "D:\\Projects\\.env" } }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(redRes.status, 403);
  const redJson = await redRes.json();
  assert.equal(redJson.blocked, true);
  assert.equal(redJson.risk_tier, "red");

  const redSyncRes = await handleRequest(
    new Request("https://bridge.example/sync", {
      method: "POST",
      headers,
      body: JSON.stringify({
        items: [
          {
            collection: "remote_commands",
            item_id: "bad-cmd",
            payload: { action: "term_run_powershell", args: { command: "format D:" } },
          },
        ],
      }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(redSyncRes.status, 403);

  // 3. Yellow-tier command forces requires_confirm: true even if client sends false & omits schema_version/source_device
  const yellowRes = await handleRequest(
    new Request("https://bridge.example/remote/command", {
      method: "POST",
      headers,
      body: JSON.stringify({
        action: "fs_patch_file",
        args: { path: "D:\\Projects\\demo.js", old_text: "a", new_text: "b" },
        requires_confirm: false,
      }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(yellowRes.status, 200);
  const yellowJson = await yellowRes.json();
  assert.equal(yellowJson.command.requires_confirm, true);
  assert.equal(yellowJson.command.risk_tier, "yellow");
  assert.equal(yellowJson.command.status, "pending_confirm");
  assert.equal(yellowJson.command.schema_version, 2);
  assert.equal(yellowJson.command.source_device, "mobile");

  // Confirm pending command explicitly
  const confirmRes = await handleRequest(
    new Request("https://bridge.example/remote/confirm", {
      method: "POST",
      headers,
      body: JSON.stringify({ command_id: yellowJson.command_id, approved: true, source_device: "mobile" }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(confirmRes.status, 200);
  assert.equal((await confirmRes.json()).command.status, "confirmed");

  // 4. Device status + mobile feedback round-trip
  const statusPost = await handleRequest(
    new Request("https://bridge.example/device/status", {
      method: "POST",
      headers,
      body: JSON.stringify({
        hw_tier: "balanced_swap",
        model_version: "v0.7",
        status_label: "Trợ lý nhẹ trên máy",
        free_ram_mb: 6400,
        total_ram_mb: 16384,
        has_router_model: true,
      }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(statusPost.status, 200);

  const statusGet = await (
    await handleRequest(new Request("https://bridge.example/device/status", { headers }), env, { fetchImpl })
  ).json();
  assert.equal(statusGet.status.hw_tier, "balanced_swap");
  assert.equal(statusGet.status.model_version, "v0.7");

  const fbRes = await handleRequest(
    new Request("https://bridge.example/router/feedback", {
      method: "POST",
      headers,
      body: JSON.stringify({ log_id: "log-123", feedback: "ok", source_device: "mobile" }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(fbRes.status, 200);
  const fbJson = await fbRes.json();
  assert.equal(fbJson.record.source_device, "mobile");
  assert.equal(fbJson.record.schema_version, 2);
});

test("/api/remote/* enforces G1 auth, user isolation, Xanh/Vang/Do command lifecycle, and WebRTC signaling TTL 60s without media frames", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-api-remote");
  const { db, env, fetchImpl } = createEnvAndFetch([rsa.publicJwk]);
  const baseNow = Date.now();
  const nowSec = Math.floor(baseNow / 1000);

  // 1. All /api/remote/* endpoints MUST reject unauthenticated calls with 401
  for (const [method, urlStr, body] of [
    ["POST", "https://bridge.example/api/remote/command", { text: "kiểm tra ram" }],
    ["GET", "https://bridge.example/api/remote/command/cmd_1", null],
    ["GET", "https://bridge.example/api/remote/pending", null],
    ["POST", "https://bridge.example/api/remote/ack", { command_id: "cmd_1", status: "done" }],
    ["POST", "https://bridge.example/api/remote/signal", { session_id: "s1", kind: "request_offer" }],
    ["GET", "https://bridge.example/api/remote/signal?target=pc", null],
  ]) {
    const res = await handleRequest(
      new Request(urlStr, {
        method,
        headers: body ? { "Content-Type": "application/json" } : {},
        body: body ? JSON.stringify(body) : undefined,
      }),
      env,
      { fetchImpl, nowMs: baseNow }
    );
    assert.equal(res.status, 401, `${method} ${urlStr} should require auth`);
  }

  const signIn = async (sub, email) => {
    const idToken = await signJwt(
      rsa.keyPair.privateKey,
      { alg: "RS256", kid: "kid-api-remote" },
      {
        iss: "https://accounts.google.com",
        aud: "desktop-client-id.apps.googleusercontent.com",
        sub,
        email,
        email_verified: true,
        exp: nowSec + 3600,
      }
    );
    const data = await (
      await handleRequest(
        new Request("https://bridge.example/auth/google", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ id_token: idToken }),
        }),
        env,
        { fetchImpl, nowMs: baseNow }
      )
    ).json();
    return {
      "Content-Type": "application/json",
      Authorization: `Bearer ${data.session_token}`,
    };
  };

  const headersA = await signIn("sub-g1", "g1@gmail.com");
  const headersB = await signIn("sub-g2", "g2@gmail.com");

  // 2. Red-tier blocked immediately (403)
  const redRes = await handleRequest(
    new Request("https://bridge.example/api/remote/command", {
      method: "POST",
      headers: headersA,
      body: JSON.stringify({ text: "xóa C:\\Windows\\System32\\drivers" }),
    }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(redRes.status, 403);
  assert.equal((await redRes.json()).risk_tier, "red");

  // 3. Green-tier command lifecycle + user isolation
  const greenCreate = await (
    await handleRequest(
      new Request("https://bridge.example/api/remote/command", {
        method: "POST",
        headers: headersA,
        body: JSON.stringify({ text: "kiểm tra ram máy tính", chat_brain_mode: "auto" }),
      }),
      env,
      { fetchImpl, nowMs: baseNow }
    )
  ).json();
  assert.equal(greenCreate.ok, true);
  assert.equal(greenCreate.command.status, "queued");

  // User B cannot see User A's command
  const otherGet = await handleRequest(
    new Request(`https://bridge.example/api/remote/command/${greenCreate.command_id}`, { headers: headersB }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(otherGet.status, 404);
  const otherPending = await (
    await handleRequest(new Request("https://bridge.example/api/remote/pending", { headers: headersB }), env, {
      fetchImpl,
      nowMs: baseNow,
    })
  ).json();
  assert.equal(otherPending.commands.length, 0);

  // PC polls and ACKs done
  const pcPoll1 = await (
    await handleRequest(new Request("https://bridge.example/api/remote/pending", { headers: headersA }), env, {
      fetchImpl,
      nowMs: baseNow + 1000,
    })
  ).json();
  assert.equal(pcPoll1.commands.length, 1);
  assert.equal(pcPoll1.commands[0].command_id, greenCreate.command_id);

  const greenAck = await (
    await handleRequest(
      new Request("https://bridge.example/api/remote/ack", {
        method: "POST",
        headers: headersA,
        body: JSON.stringify({
          command_id: greenCreate.command_id,
          status: "done",
          result_text: "RAM trống 8120 MB",
          source_label: "Trên máy",
        }),
      }),
      env,
      { fetchImpl, nowMs: baseNow + 2000 }
    )
  ).json();
  assert.equal(greenAck.command.status, "done");
  assert.equal(greenAck.command.result_text, "RAM trống 8120 MB");

  // 4. Yellow-tier command waits for iPhone approval before PC executes
  const yellowCreate = await (
    await handleRequest(
      new Request("https://bridge.example/api/remote/command", {
        method: "POST",
        headers: headersA,
        body: JSON.stringify({ text: "git commit feat: test" }),
      }),
      env,
      { fetchImpl, nowMs: baseNow + 3000 }
    )
  ).json();
  const yellowPendingAck = await (
    await handleRequest(
      new Request("https://bridge.example/api/remote/ack", {
        method: "POST",
        headers: headersA,
        body: JSON.stringify({
          command_id: yellowCreate.command_id,
          status: "pending_confirm",
          pending_action: { action: "term_git_action", args: { op: "commit", args: ["-m", "feat: test"] } },
          confirm_details: "[Từ điện thoại] git commit -m feat: test",
        }),
      }),
      env,
      { fetchImpl, nowMs: baseNow + 3500 }
    )
  ).json();
  assert.equal(yellowPendingAck.command.status, "pending_confirm");
  assert.equal(yellowPendingAck.command.risk_tier, "yellow");
  assert.equal(yellowPendingAck.command.requires_confirm, true);

  // User B cannot approve User A's command
  const crossApprove = await handleRequest(
    new Request("https://bridge.example/api/remote/ack", {
      method: "POST",
      headers: headersB,
      body: JSON.stringify({ command_id: yellowCreate.command_id, approved: true }),
    }),
    env,
    { fetchImpl, nowMs: baseNow + 4000 }
  );
  assert.equal(crossApprove.status, 404);

  // User A approves on iPhone -> PC receives confirmed
  const iosApprove = await (
    await handleRequest(
      new Request("https://bridge.example/api/remote/ack", {
        method: "POST",
        headers: headersA,
        body: JSON.stringify({ command_id: yellowCreate.command_id, approved: true, source_device: "mobile" }),
      }),
      env,
      { fetchImpl, nowMs: baseNow + 4500 }
    )
  ).json();
  assert.equal(iosApprove.command.status, "confirmed");
  const pcPoll2 = await (
    await handleRequest(new Request("https://bridge.example/api/remote/pending", { headers: headersA }), env, {
      fetchImpl,
      nowMs: baseNow + 5000,
    })
  ).json();
  assert.equal(pcPoll2.commands.some((c) => c.command_id === yellowCreate.command_id && c.status === "confirmed"), true);

  // Blocked command can NEVER be approved
  const blockedId = "rcmd_blocked_test";
  await handleRequest(
    new Request("https://bridge.example/api/remote/ack", {
      method: "POST",
      headers: headersA,
      body: JSON.stringify({ command_id: yellowCreate.command_id, status: "blocked", result_text: "Blocked" }),
    }),
    env,
    { fetchImpl, nowMs: baseNow + 5200 }
  );
  const reApproveBlocked = await handleRequest(
    new Request("https://bridge.example/api/remote/ack", {
      method: "POST",
      headers: headersA,
      body: JSON.stringify({ command_id: yellowCreate.command_id, approved: true }),
    }),
    env,
    { fetchImpl, nowMs: baseNow + 5300 }
  );
  assert.equal(reApproveBlocked.status, 403);
  assert.ok(blockedId);

  // 5. WebRTC signaling rejects image/video data URLs, consumes once, isolates users, and expires after 60s
  const frameReject = await handleRequest(
    new Request("https://bridge.example/api/remote/signal", {
      method: "POST",
      headers: headersA,
      body: JSON.stringify({
        session_id: "sess_1",
        sender: "pc",
        target: "mobile",
        kind: "offer",
        payload: { frame: "data:image/jpeg;base64,/9j/4AAQ" },
      }),
    }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(frameReject.status, 400);

  const reqOffer = await handleRequest(
    new Request("https://bridge.example/api/remote/signal", {
      method: "POST",
      headers: headersA,
      body: JSON.stringify({
        session_id: "sess_1",
        sender: "mobile",
        target: "pc",
        kind: "request_offer",
        payload: {},
      }),
    }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(reqOffer.status, 200);
  assert.equal((await reqOffer.json()).ttl_sec, 60);

  // User B receives nothing
  const bSignals = await (
    await handleRequest(new Request("https://bridge.example/api/remote/signal?target=pc", { headers: headersB }), env, {
      fetchImpl,
      nowMs: baseNow + 1000,
    })
  ).json();
  assert.equal(bSignals.signals.length, 0);

  // PC consumes once -> second poll returns empty
  const pcSig1 = await (
    await handleRequest(new Request("https://bridge.example/api/remote/signal?target=pc&consume=1", { headers: headersA }), env, {
      fetchImpl,
      nowMs: baseNow + 1000,
    })
  ).json();
  assert.equal(pcSig1.signals.length, 1);
  assert.equal(pcSig1.signals[0].kind, "request_offer");
  const pcSig2 = await (
    await handleRequest(new Request("https://bridge.example/api/remote/signal?target=pc&consume=1", { headers: headersA }), env, {
      fetchImpl,
      nowMs: baseNow + 1200,
    })
  ).json();
  assert.equal(pcSig2.signals.length, 0);

  // Expired signal (> 60s) is purged automatically
  await handleRequest(
    new Request("https://bridge.example/api/remote/signal", {
      method: "POST",
      headers: headersA,
      body: JSON.stringify({
        session_id: "sess_exp",
        sender: "pc",
        target: "mobile",
        kind: "offer",
        payload: { type: "offer", sdp: "v=0\r\n" },
      }),
    }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(db.webrtcSignals.size, 1);
  const expiredPoll = await (
    await handleRequest(
      new Request("https://bridge.example/api/remote/signal?target=mobile&session_id=sess_exp", { headers: headersA }),
      env,
      { fetchImpl, nowMs: baseNow + 61_000 }
    )
  ).json();
  assert.equal(expiredPoll.signals.length, 0);
  assert.equal(db.webrtcSignals.size, 0);
});

test("GET /api/remote/ice-servers enforces auth, returns STUN fallback, static TURN, Cloudflare Calls TURN, and handles upstream failure", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-ice");
  const baseNow = Date.now();
  const nowSec = Math.floor(baseNow / 1000);
  const { env, fetchImpl } = createEnvAndFetch([rsa.publicJwk]);

  // 1. Reject missing token and invalid token with 401; reject POST with 405
  const noAuthRes = await handleRequest(
    new Request("https://bridge.example/api/remote/ice-servers"),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(noAuthRes.status, 401);

  const badAuthRes = await handleRequest(
    new Request("https://bridge.example/api/remote/ice-servers", {
      headers: { Authorization: "Bearer invalid_session_token_value_12345" },
    }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(badAuthRes.status, 401);

  const postMethodRes = await handleRequest(
    new Request("https://bridge.example/api/remote/ice-servers", { method: "POST" }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(postMethodRes.status, 405);

  // Sign in G1 user
  const idToken = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-ice" },
    {
      iss: "https://accounts.google.com",
      aud: "desktop-client-id.apps.googleusercontent.com",
      sub: "sub-ice-g1",
      email: "ice-g1@gmail.com",
      email_verified: true,
      exp: nowSec + 3600,
    }
  );
  const auth = await (
    await handleRequest(
      new Request("https://bridge.example/auth/google", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id_token: idToken }),
      }),
      env,
      { fetchImpl, nowMs: baseNow }
    )
  ).json();
  const authHeaders = { Authorization: `Bearer ${auth.session_token}` };

  // 2. Missing TURN secrets -> 200 STUN fallback + turn_configured: false
  const stunRes = await handleRequest(
    new Request("https://bridge.example/api/remote/ice-servers", { headers: authHeaders }),
    env,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(stunRes.status, 200);
  assert.equal(stunRes.headers.get("Cache-Control"), "no-store");
  const stunJson = await stunRes.json();
  assert.equal(stunJson.ok, true);
  assert.equal(stunJson.turn_configured, false);
  assert.equal(stunJson.provider, "stun_only");
  assert.equal(stunJson.ttl_sec, 3600);
  assert.equal(Array.isArray(stunJson.iceServers), true);
  const stunUrls = stunJson.iceServers.flatMap((s) => (Array.isArray(s.urls) ? s.urls : [s.urls]));
  assert.equal(stunUrls.includes("stun:stun.cloudflare.com:3478"), true);
  assert.equal(stunUrls.includes("stun:stun.l.google.com:19302"), true);

  // 3. Static TURN env fallback -> 200 STUN + TURN + turn_configured: true
  const staticEnv = {
    ...env,
    TURN_URL: "turn:turn.example.invalid:3478?transport=udp, turns:turn.example.invalid:5349?transport=tcp",
    TURN_USERNAME: "demo_turn_user",
    TURN_CREDENTIAL: "demo_turn_cred",
  };
  const staticRes = await handleRequest(
    new Request("https://bridge.example/api/remote/ice-servers", { headers: authHeaders }),
    staticEnv,
    { fetchImpl, nowMs: baseNow }
  );
  assert.equal(staticRes.status, 200);
  const staticJson = await staticRes.json();
  assert.equal(staticJson.turn_configured, true);
  assert.equal(staticJson.provider, "static_turn");
  const staticTurnEntry = staticJson.iceServers.find((s) => s.username === "demo_turn_user");
  assert.ok(staticTurnEntry);
  assert.equal(staticTurnEntry.credential, "demo_turn_cred");
  assert.equal(Array.isArray(staticTurnEntry.urls), true);
  assert.equal(staticTurnEntry.urls.length, 2);

  // 4. Cloudflare Calls TURN mock -> POST generate-ice-servers with Bearer token & ttl 3600
  let seenCfUrl = "";
  let seenCfMethod = "";
  let seenCfAuth = "";
  let seenCfBody = null;
  const cfEnv = {
    ...env,
    TURN_TOKEN_ID: "cf-turn-key-id-demo",
    TURN_API_TOKEN: "cf-turn-secret-token-must-never-leak",
  };
  const cfFetch = async (url, init) => {
    const target = String(url);
    if (target.includes("rtc.live.cloudflare.com")) {
      seenCfUrl = target;
      seenCfMethod = init.method;
      seenCfAuth = init.headers.Authorization;
      seenCfBody = JSON.parse(String(init.body || "{}"));
      return new Response(
        JSON.stringify({
          iceServers: {
            urls: [
              "stun:stun.cloudflare.com:3478",
              "turn:turn.cloudflare.com:3478?transport=udp",
              "turns:turn.cloudflare.com:5349?transport=tcp",
            ],
            username: "ephemeral_user_abc",
            credential: "ephemeral_cred_xyz",
          },
        }),
        { status: 200, headers: { "Content-Type": "application/json" } }
      );
    }
    return fetchImpl(url, init);
  };
  const cfRes = await handleRequest(
    new Request("https://bridge.example/api/remote/ice-servers", { headers: authHeaders }),
    cfEnv,
    { fetchImpl: cfFetch, nowMs: baseNow }
  );
  assert.equal(cfRes.status, 200);
  assert.equal(
    seenCfUrl,
    "https://rtc.live.cloudflare.com/v1/turn/keys/cf-turn-key-id-demo/credentials/generate-ice-servers"
  );
  assert.equal(seenCfMethod, "POST");
  assert.equal(seenCfAuth, "Bearer cf-turn-secret-token-must-never-leak");
  assert.deepEqual(seenCfBody, { ttl: 3600 });
  const cfRawText = await cfRes.text();
  assert.equal(cfRawText.includes("cf-turn-secret-token-must-never-leak"), false);
  const cfJson = JSON.parse(cfRawText);
  assert.equal(cfJson.ok, true);
  assert.equal(cfJson.turn_configured, true);
  assert.equal(cfJson.provider, "cloudflare_calls");
  assert.equal(Array.isArray(cfJson.iceServers), true);
  assert.equal(cfJson.iceServers[0].username, "ephemeral_user_abc");

  // 5. Cloudflare Calls upstream error -> graceful 200 STUN fallback without leaking secrets
  const failCfFetch = async (url, init) => {
    if (String(url).includes("rtc.live.cloudflare.com")) {
      return new Response("upstream error cf-turn-secret-token-must-never-leak", { status: 502 });
    }
    return fetchImpl(url, init);
  };
  const failCfRes = await handleRequest(
    new Request("https://bridge.example/api/remote/ice-servers", { headers: authHeaders }),
    cfEnv,
    { fetchImpl: failCfFetch, nowMs: baseNow }
  );
  assert.equal(failCfRes.status, 200);
  const failRawText = await failCfRes.text();
  assert.equal(failRawText.includes("cf-turn-secret-token-must-never-leak"), false);
  const failCfJson = JSON.parse(failRawText);
  assert.equal(failCfJson.ok, true);
  assert.equal(failCfJson.turn_configured, false);
  assert.equal(failCfJson.provider, "stun_only");
  assert.equal(failCfJson.warning, "turn_upstream_unavailable");
});

test("POST /ai/gemini auto-falls back when primary model returns 404", async () => {
  _resetTestState();
  const rsa = await createTestRsaIdentity("kid-ai-fb");
  const seenModels = [];
  const { env, fetchImpl } = createEnvAndFetch([rsa.publicJwk], {}, async (url) => {
    const m = String(url).match(/\/models\/([^/:]+):streamGenerateContent/);
    if (m) seenModels.push(m[1]);
    if (seenModels.length === 1) {
      return new Response(JSON.stringify({ error: { code: 404, message: "model not found" } }), { status: 404 });
    }
    return new Response('data: {"candidates":[{"content":{"parts":[{"text":"OK fallback"}]}}]}\n\n', {
      status: 200,
      headers: { "Content-Type": "text/event-stream; charset=utf-8" },
    });
  });
  const nowSec = Math.floor(Date.now() / 1000);
  const idToken = await signJwt(
    rsa.keyPair.privateKey,
    { alg: "RS256", kid: "kid-ai-fb" },
    {
      iss: "https://accounts.google.com",
      aud: "desktop-client-id.apps.googleusercontent.com",
      sub: "sub-ai-fb",
      email: "aifb@gmail.com",
      email_verified: true,
      exp: nowSec + 3600,
    }
  );
  const auth = await (
    await handleRequest(
      new Request("https://bridge.example/auth/google", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id_token: idToken }),
      }),
      env,
      { fetchImpl }
    )
  ).json();
  const res = await handleRequest(
    new Request("https://bridge.example/ai/gemini", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${auth.session_token}`,
      },
      body: JSON.stringify({ mode: "fast", prompt: "xin chao" }),
    }),
    env,
    { fetchImpl }
  );
  assert.equal(res.status, 200);
  assert.equal(seenModels.length, 2);
  assert.equal(seenModels[0], "gemini-flash-latest");
  assert.match(await res.text(), /OK fallback/);
});
