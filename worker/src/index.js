import {
  buildBlockedResponse,
  decodeBase64Url,
  matchDomain,
  parseDnsQuery,
} from "./dns.js";
import { generateMobileConfig } from "./mobileconfig.js";
import {
  ALLOWLIST,
  BLOCKLIST_STANDARD,
  BLOCKLIST_STRICT,
  RULES_VERSION,
} from "./rules-generated.js";
import { renderInstallerHtml } from "./ui.js";

const DNS_CONTENT_TYPE = "application/dns-message";
const MOBILECONFIG_CONTENT_TYPE = "application/x-apple-aspen-config";

function jsonResponse(payload, status = 200) {
  return new Response(JSON.stringify(payload, null, 2), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Access-Control-Allow-Origin": "*",
      "Cache-Control": "no-store",
    },
  });
}

async function extractDnsQueryBytes(request, url) {
  if (request.method === "GET") {
    const dnsParam = url.searchParams.get("dns");
    if (!dnsParam) {
      return null;
    }
    return decodeBase64Url(dnsParam);
  }
  if (request.method === "POST") {
    const contentType = (request.headers.get("Content-Type") || "").toLowerCase();
    if (contentType && !contentType.includes(DNS_CONTENT_TYPE)) {
      return null;
    }
    const buf = await request.arrayBuffer();
    if (!buf || buf.byteLength < 12 || buf.byteLength > 4096) {
      return null;
    }
    return new Uint8Array(buf);
  }
  return null;
}

async function forwardUpstream(queryBytes, env) {
  const endpoints = [
    env.UPSTREAM_DOH || "https://1.1.1.1/dns-query",
    env.FALLBACK_DOH || "https://dns.google/dns-query",
  ];

  for (const endpoint of endpoints) {
    try {
      const upstreamRes = await fetch(endpoint, {
        method: "POST",
        headers: {
          "Content-Type": DNS_CONTENT_TYPE,
          Accept: DNS_CONTENT_TYPE,
        },
        body: queryBytes,
      });
      if (upstreamRes.ok) {
        const body = await upstreamRes.arrayBuffer();
        return new Response(body, {
          status: 200,
          headers: {
            "Content-Type": DNS_CONTENT_TYPE,
            "Cache-Control": "no-store",
            "X-PineShield-Action": "allow",
          },
        });
      }
    } catch {
      // Try next upstream resolver.
    }
  }

  return new Response("Upstream DoH resolver error", { status: 502 });
}

async function handleDoh(request, url, env, mode) {
  if (request.method !== "GET" && request.method !== "POST") {
    return new Response("Method Not Allowed", { status: 405 });
  }

  const queryBytes = await extractDnsQueryBytes(request, url);
  if (!queryBytes) {
    return new Response("Invalid DNS-over-HTTPS request", { status: 400 });
  }

  const parsed = parseDnsQuery(queryBytes);
  if (!parsed) {
    return new Response("Malformed DNS query packet", { status: 400 });
  }

  const decision = matchDomain(parsed.qname, mode);
  if (decision.action === "block") {
    const blocked = buildBlockedResponse(queryBytes, parsed);
    return new Response(blocked, {
      status: 200,
      headers: {
        "Content-Type": DNS_CONTENT_TYPE,
        "Cache-Control": "max-age=60",
        "X-PineShield-Action": "block",
        "X-PineShield-Rule": decision.matchedRule || "",
      },
    });
  }

  return forwardUpstream(queryBytes, env);
}

export default {
  async fetch(request, env = {}) {
    const url = new URL(request.url);
    const { pathname } = url;

    if (request.method === "OPTIONS") {
      return new Response(null, {
        status: 204,
        headers: {
          "Access-Control-Allow-Origin": "*",
          "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
          "Access-Control-Allow-Headers": "Content-Type, Accept",
        },
      });
    }

    const counts = {
      allowlist: ALLOWLIST.size,
      standard: BLOCKLIST_STANDARD.size,
      strict: BLOCKLIST_STRICT.size,
    };

    if (pathname === "/" && request.method === "GET") {
      const html = renderInstallerHtml({
        origin: url.origin,
        counts,
        version: RULES_VERSION,
      });
      return new Response(html, {
        status: 200,
        headers: { "Content-Type": "text/html; charset=utf-8" },
      });
    }

    if (
      (pathname === "/profile/standard.mobileconfig" ||
        pathname === "/profile/strict.mobileconfig") &&
      request.method === "GET"
    ) {
      const mode = pathname.includes("strict") ? "strict" : "standard";
      const xml = await generateMobileConfig({ origin: url.origin, mode });
      return new Response(xml, {
        status: 200,
        headers: {
          "Content-Type": MOBILECONFIG_CONTENT_TYPE,
          "Content-Disposition": `attachment; filename="pineshield-${mode}.mobileconfig"`,
          "Cache-Control": "no-store",
        },
      });
    }

    if (pathname === "/dns-query") {
      return handleDoh(request, url, env, "standard");
    }

    if (pathname === "/dns-query/strict") {
      return handleDoh(request, url, env, "strict");
    }

    if (pathname === "/api/check" && request.method === "GET") {
      const domain = url.searchParams.get("domain") || "";
      const mode = url.searchParams.get("mode") === "strict" ? "strict" : "standard";
      const result = matchDomain(domain, mode);
      return jsonResponse({
        domain: result.domain,
        mode,
        action: result.action,
        matchedRule: result.matchedRule,
        version: RULES_VERSION,
      });
    }

    if (pathname === "/api/health" && request.method === "GET") {
      return jsonResponse({
        ok: true,
        service: "pineshield-doh",
        version: RULES_VERSION,
        counts,
      });
    }

    return new Response("Not Found", { status: 404 });
  },
};
