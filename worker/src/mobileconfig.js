function escapeXml(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

async function deterministicUuidV5(seed) {
  const data = new TextEncoder().encode(`pineshield:${seed}`);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-1", data));
  digest[6] = (digest[6] & 0x0f) | 0x50;
  digest[8] = (digest[8] & 0x3f) | 0x80;
  const hex = Array.from(digest.slice(0, 16), (b) =>
    b.toString(16).padStart(2, "0").toUpperCase()
  ).join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20, 32)}`;
}

export async function generateMobileConfig({ origin, mode = "standard" }) {
  const isStrict = mode === "strict";
  const cleanOrigin = origin.replace(/\/+$/, "");
  const serverUrl = isStrict
    ? `${cleanOrigin}/dns-query/strict`
    : `${cleanOrigin}/dns-query`;

  const modeLabel = isStrict ? "Nghiêm ngặt" : "Tiêu chuẩn";
  const profileIdentifier = `com.pineshield.dns.worker.${isStrict ? "strict" : "standard"}`;
  const payloadIdentifier = `com.pineshield.dns.worker.managed.${isStrict ? "strict" : "standard"}`;

  const outerUuid = await deterministicUuidV5(`outer:${cleanOrigin}:${mode}`);
  const innerUuid = await deterministicUuidV5(`inner:${cleanOrigin}:${mode}`);

  const displayName = `PineShield Worker DNS (${modeLabel})`;
  const description = isStrict
    ? "Bộ lọc DNS-over-HTTPS tự vận hành (chế độ Nghiêm ngặt: chặn mạng quảng cáo và telemetry) cho iOS 18–27."
    : "Bộ lọc DNS-over-HTTPS tự vận hành (chế độ Tiêu chuẩn: an toàn cho PineDrama) cho iOS 18–27.";

  const innerDisplayName = `PineShield Worker DoH (${modeLabel})`;
  const innerDescription = `Lọc quảng cáo & tracker qua ${serverUrl}`;

  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>PayloadContent</key>
\t<array>
\t\t<dict>
\t\t\t<key>DNSSettings</key>
\t\t\t<dict>
\t\t\t\t<key>AllowFailover</key>
\t\t\t\t<true/>
\t\t\t\t<key>DNSProtocol</key>
\t\t\t\t<string>HTTPS</string>
\t\t\t\t<key>ServerURL</key>
\t\t\t\t<string>${escapeXml(serverUrl)}</string>
\t\t\t</dict>
\t\t\t<key>PayloadDescription</key>
\t\t\t<string>${escapeXml(innerDescription)}</string>
\t\t\t<key>PayloadDisplayName</key>
\t\t\t<string>${escapeXml(innerDisplayName)}</string>
\t\t\t<key>PayloadIdentifier</key>
\t\t\t<string>${escapeXml(payloadIdentifier)}</string>
\t\t\t<key>PayloadType</key>
\t\t\t<string>com.apple.dnsSettings.managed</string>
\t\t\t<key>PayloadUUID</key>
\t\t\t<string>${innerUuid}</string>
\t\t\t<key>PayloadVersion</key>
\t\t\t<integer>1</integer>
\t\t</dict>
\t</array>
\t<key>PayloadDescription</key>
\t<string>${escapeXml(description)}</string>
\t<key>PayloadDisplayName</key>
\t<string>${escapeXml(displayName)}</string>
\t<key>PayloadIdentifier</key>
\t<string>${escapeXml(profileIdentifier)}</string>
\t<key>PayloadOrganization</key>
\t<string>PineShield DNS</string>
\t<key>PayloadRemovalDisallowed</key>
\t<false/>
\t<key>PayloadType</key>
\t<string>Configuration</string>
\t<key>PayloadUUID</key>
\t<string>${outerUuid}</string>
\t<key>PayloadVersion</key>
\t<integer>1</integer>
</dict>
</plist>
`;
}
