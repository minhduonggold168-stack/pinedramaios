const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization",
  "Access-Control-Max-Age": "86400",
};

function jsonResponse(payload, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      ...CORS_HEADERS,
      ...extraHeaders,
    },
  });
}

function timingSafeEqualString(a, b) {
  if (typeof a !== "string" || typeof b !== "string") {
    return false;
  }
  const encoder = new TextEncoder();
  const aBytes = encoder.encode(a);
  const bBytes = encoder.encode(b);
  const maxLen = Math.max(aBytes.length, bBytes.length);
  let diff = aBytes.length ^ bBytes.length;
  for (let i = 0; i < maxLen; i += 1) {
    const ab = i < aBytes.length ? aBytes[i] : 0;
    const bb = i < bBytes.length ? bBytes[i] : 0;
    diff |= ab ^ bb;
  }
  return diff === 0;
}

export default {
  async fetch(request, env) {
    const method = request.method.toUpperCase();
    if (method === "OPTIONS") {
      return new Response(null, {
        status: 204,
        headers: {
          ...CORS_HEADERS,
          "Cache-Control": "no-store",
        },
      });
    }

    const url = new URL(request.url);
    const pathname = url.pathname.replace(/\/+$/, "") || "/";

    if (pathname === "/health") {
      if (method !== "GET") {
        return jsonResponse({ error: "Method Not Allowed" }, 405);
      }
      return jsonResponse({ ok: true }, 200);
    }

    if (pathname === "/config") {
      if (method === "GET") {
        if (!env || !env.DB) {
          return jsonResponse({ error: "Database binding DB is not configured" }, 500);
        }
        try {
          const row = await env.DB.prepare(
            "SELECT value, updated_at FROM app_config WHERE key = ?1"
          )
            .bind("vault_url")
            .first();
          return jsonResponse(
            {
              vault_url: row && typeof row.value === "string" ? row.value : "",
              updated_at: row && typeof row.updated_at === "string" ? row.updated_at : null,
            },
            200
          );
        } catch (err) {
          return jsonResponse(
            { error: "Failed to read config from D1", detail: String(err) },
            500
          );
        }
      }

      if (method === "POST") {
        const expectedToken = env && typeof env.ADMIN_TOKEN === "string" ? env.ADMIN_TOKEN : "";
        const authHeader = request.headers.get("Authorization") || "";
        const match = authHeader.match(/^Bearer\s+(.+)$/i);
        const providedToken = match ? match[1].trim() : "";

        if (!expectedToken || !providedToken || !timingSafeEqualString(providedToken, expectedToken)) {
          return jsonResponse({ error: "Unauthorized" }, 401);
        }

        let body;
        try {
          body = await request.json();
        } catch {
          return jsonResponse({ error: "Invalid JSON body" }, 400);
        }

        if (!body || typeof body.vault_url !== "string" || !body.vault_url.trim()) {
          return jsonResponse({ error: "Missing vault_url string" }, 400);
        }

        let parsed;
        try {
          parsed = new URL(body.vault_url.trim());
        } catch {
          return jsonResponse({ error: "Invalid vault_url format" }, 400);
        }

        if (
          parsed.protocol !== "https:" ||
          !parsed.hostname ||
          parsed.username ||
          parsed.password
        ) {
          return jsonResponse(
            { error: "vault_url must be a clean https:// URL without credentials" },
            400
          );
        }

        const normalizedUrl = parsed.toString().replace(/\/+$/, "");

        if (!env || !env.DB) {
          return jsonResponse({ error: "Database binding DB is not configured" }, 500);
        }

        const updatedAt = new Date().toISOString();
        try {
          await env.DB.prepare(
            "INSERT INTO app_config (key, value, updated_at) VALUES (?1, ?2, ?3) " +
              "ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at"
          )
            .bind("vault_url", normalizedUrl, updatedAt)
            .run();
        } catch (err) {
          return jsonResponse(
            { error: "Failed to save config to D1", detail: String(err) },
            500
          );
        }

        return jsonResponse(
          {
            ok: true,
            vault_url: normalizedUrl,
            updated_at: updatedAt,
          },
          200
        );
      }

      return jsonResponse({ error: "Method Not Allowed" }, 405);
    }

    return jsonResponse({ error: "Not Found" }, 404);
  },
};
