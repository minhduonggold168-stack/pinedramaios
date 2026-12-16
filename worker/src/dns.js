import {
  ALLOWLIST,
  BLOCKLIST_STANDARD,
  BLOCKLIST_STRICT,
} from "./rules-generated.js";

const SOA_MNAME = [
  10, 112, 105, 110, 101, 115, 104, 105, 101, 108, 100, // "pineshield"
  5, 108, 111, 99, 97, 108, // "local"
  0,
];

const SOA_RNAME = [
  10, 104, 111, 115, 116, 109, 97, 115, 116, 101, 114, // "hostmaster"
  ...SOA_MNAME,
];

export function normalizeDomain(name) {
  if (typeof name !== "string") {
    return "";
  }
  return name.trim().toLowerCase().replace(/\.+$/, "");
}

export function matchDomain(domain, mode = "standard") {
  const normalized = normalizeDomain(domain);
  if (!normalized) {
    return { domain: "", action: "allow", matchedRule: null };
  }

  const strictEnabled = mode === "strict";
  const labels = normalized.split(".");

  for (let i = 0; i < labels.length; i += 1) {
    const suffix = labels.slice(i).join(".");
    if (!suffix) {
      continue;
    }
    if (ALLOWLIST.has(suffix)) {
      return { domain: normalized, action: "allow", matchedRule: suffix };
    }
    if (BLOCKLIST_STANDARD.has(suffix)) {
      return { domain: normalized, action: "block", matchedRule: suffix };
    }
    if (strictEnabled && BLOCKLIST_STRICT.has(suffix)) {
      return { domain: normalized, action: "block", matchedRule: suffix };
    }
  }

  return { domain: normalized, action: "allow", matchedRule: null };
}

export function decodeBase64Url(encoded) {
  if (typeof encoded !== "string" || !encoded.length) {
    return null;
  }
  if (!/^[A-Za-z0-9\-_]+=*$/.test(encoded)) {
    return null;
  }
  const base64 = encoded.replace(/-/g, "+").replace(/_/g, "/");
  const padLen = (4 - (base64.length % 4)) % 4;
  const padded = base64 + "=".repeat(padLen);
  try {
    const binary = atob(padded);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) {
      bytes[i] = binary.charCodeAt(i);
    }
    return bytes;
  } catch {
    return null;
  }
}

export function parseDnsQuery(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.length < 12) {
    return null;
  }

  const id = (bytes[0] << 8) | bytes[1];
  const flags = (bytes[2] << 8) | bytes[3];
  const qdcount = (bytes[4] << 8) | bytes[5];

  if (qdcount < 1) {
    return null;
  }

  let offset = 12;
  const labels = [];
  const decoder = new TextDecoder();

  while (offset < bytes.length) {
    const len = bytes[offset];
    offset += 1;
    if (len === 0) {
      break;
    }
    // Reject compression pointers or reserved label types in Question 1 QNAME.
    if ((len & 0xc0) !== 0 || len > 63 || offset + len > bytes.length) {
      return null;
    }
    const label = decoder.decode(bytes.subarray(offset, offset + len));
    labels.push(label);
    offset += len;
    if (labels.join(".").length > 253) {
      return null;
    }
  }

  if (offset + 4 > bytes.length) {
    return null;
  }

  const qtype = (bytes[offset] << 8) | bytes[offset + 1];
  const qclass = (bytes[offset + 2] << 8) | bytes[offset + 3];
  const questionEndOffset = offset + 4;

  return {
    id,
    flags,
    qdcount,
    qname: normalizeDomain(labels.join(".")),
    qtype,
    qclass,
    questionEndOffset,
  };
}

function writeUint16(buf, offset, val) {
  buf[offset] = (val >>> 8) & 0xff;
  buf[offset + 1] = val & 0xff;
}

function writeUint32(buf, offset, val) {
  buf[offset] = (val >>> 24) & 0xff;
  buf[offset + 1] = (val >>> 16) & 0xff;
  buf[offset + 2] = (val >>> 8) & 0xff;
  buf[offset + 3] = val & 0xff;
}

export function buildBlockedResponse(queryBytes, parsed) {
  const questionSlice = queryBytes.subarray(12, parsed.questionEndOffset);
  const isA = parsed.qtype === 1 && parsed.qclass === 1;
  const isAAAA = parsed.qtype === 28 && parsed.qclass === 1;

  let rdata;
  let recordType;
  let ancount = 0;
  let nscount = 0;

  if (isA) {
    ancount = 1;
    recordType = 1;
    rdata = new Uint8Array(4); // 0.0.0.0
  } else if (isAAAA) {
    ancount = 1;
    recordType = 28;
    rdata = new Uint8Array(16); // ::
  } else {
    // Clean NODATA with minimal SOA for HTTPS (65), SVCB (64), etc.
    nscount = 1;
    recordType = 6; // SOA
    const soaLen = SOA_MNAME.length + SOA_RNAME.length + 20;
    rdata = new Uint8Array(soaLen);
    rdata.set(SOA_MNAME, 0);
    rdata.set(SOA_RNAME, SOA_MNAME.length);
    let pos = SOA_MNAME.length + SOA_RNAME.length;
    for (let i = 0; i < 5; i += 1) {
      writeUint32(rdata, pos, 60);
      pos += 4;
    }
  }

  // Name pointer (2) + TYPE (2) + CLASS (2) + TTL (4) + RDLENGTH (2) + RDATA
  const rrLen = 12 + rdata.length;
  const out = new Uint8Array(12 + questionSlice.length + rrLen);

  // Header
  out[0] = queryBytes[0];
  out[1] = queryBytes[1];
  out[2] = 0x80 | (queryBytes[2] & 0x01); // QR=1, preserve RD
  out[3] = 0x80; // RA=1, RCODE=0 (NOERROR)
  writeUint16(out, 4, 1); // QDCOUNT
  writeUint16(out, 6, ancount);
  writeUint16(out, 8, nscount);
  writeUint16(out, 10, 0); // ARCOUNT

  // Question section verbatim
  out.set(questionSlice, 12);

  // Answer or Authority RR
  let cursor = 12 + questionSlice.length;
  out[cursor] = 0xc0;
  out[cursor + 1] = 0x0c; // Pointer to QNAME at offset 12
  cursor += 2;
  writeUint16(out, cursor, recordType);
  cursor += 2;
  writeUint16(out, cursor, 1); // CLASS IN
  cursor += 2;
  writeUint32(out, cursor, 60); // TTL 60s
  cursor += 4;
  writeUint16(out, cursor, rdata.length);
  cursor += 2;
  out.set(rdata, cursor);

  return out;
}
