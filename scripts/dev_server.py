#!/usr/bin/env python3
"""Local pure-Python preview & RFC 8484 DoH test server for PineShield DNS."""

from __future__ import annotations

import argparse
import base64
import binascii
import json
import mimetypes
import struct
import sys
import urllib.error
import urllib.parse
import urllib.request
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT / "scripts") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "scripts"))

from build_assets import (  # noqa: E402
    build_mobileconfig_bytes,
    compute_rules_version,
    load_all_rules,
    normalize_domain,
)

DNS_CONTENT_TYPE = "application/dns-message"
MOBILECONFIG_CONTENT_TYPE = "application/x-apple-aspen-config"

_SOA_MNAME = b"\x0apineshield\x05local\x00"
_SOA_RNAME = b"\x0ahostmaster" + _SOA_MNAME


def build_rule_sets(rules: dict[str, list[str]] | None = None) -> dict[str, set[str]]:
    """Convert rule lists into O(1) lookup sets."""
    source = rules if rules is not None else load_all_rules()
    return {
        "allowlist": set(source["allowlist"]),
        "standard": set(source["standard"]),
        "strict": set(source["strict"]),
    }


def match_domain(
    domain: str,
    rule_sets: dict[str, set[str]],
    mode: str = "standard",
    custom_allowlist: set[str] | None = None,
) -> tuple[str, str | None]:
    """Match a domain against allowlist and blocklists from longest to shortest suffix."""
    normalized = normalize_domain(domain)
    if not normalized:
        return "allow", None

    strict_enabled = mode == "strict"
    labels = normalized.split(".")
    allowlist = rule_sets["allowlist"]
    standard = rule_sets["standard"]
    strict = rule_sets["strict"]

    for idx in range(len(labels)):
        suffix = ".".join(labels[idx:])
        if not suffix:
            continue
        if suffix in allowlist or (custom_allowlist and suffix in custom_allowlist):
            return "allow", suffix
        if suffix in standard:
            return "block", suffix
        if strict_enabled and suffix in strict:
            return "block", suffix

    return "allow", None


def decode_base64url(encoded: str) -> bytes | None:
    """Decode RFC 8484 base64url query parameter into raw DNS wire bytes."""
    if not encoded:
        return None
    padding = "=" * ((4 - len(encoded) % 4) % 4)
    try:
        return base64.urlsafe_b64decode(encoded + padding)
    except (ValueError, binascii.Error):
        return None


def parse_dns_query(data: bytes) -> dict[str, Any] | None:
    """Parse a DNS wire query packet and extract QNAME, QTYPE, QCLASS, and question end."""
    if not isinstance(data, (bytes, bytearray)) or len(data) < 12:
        return None

    tx_id, flags, qdcount, _ancount, _nscount, _arcount = struct.unpack("!HHHHHH", data[:12])
    if qdcount < 1:
        return None

    offset = 12
    labels: list[str] = []
    while offset < len(data):
        length = data[offset]
        offset += 1
        if length == 0:
            break
        # Reject compression pointers or oversized labels in Question 1 QNAME.
        if (length & 0xC0) != 0 or length > 63 or offset + length > len(data):
            return None
        try:
            labels.append(data[offset : offset + length].decode("ascii"))
        except UnicodeDecodeError:
            return None
        offset += length
        if sum(len(lbl) for lbl in labels) + max(0, len(labels) - 1) > 253:
            return None
    else:
        return None

    if offset + 4 > len(data):
        return None

    qtype, qclass = struct.unpack("!HH", data[offset : offset + 4])
    question_end = offset + 4
    return {
        "id": tx_id,
        "flags": flags,
        "qdcount": qdcount,
        "qname": normalize_domain(".".join(labels)),
        "qtype": qtype,
        "qclass": qclass,
        "question_end": question_end,
    }


def build_blocked_dns_response(query_bytes: bytes, parsed: dict[str, Any]) -> bytes:
    """Build a valid DNS wire blocked reply (0.0.0.0 / :: / NODATA+SOA)."""
    question_slice = query_bytes[12 : parsed["question_end"]]
    qtype = parsed["qtype"]
    qclass = parsed["qclass"]

    ancount = 0
    nscount = 0
    if qtype == 1 and qclass == 1:
        ancount = 1
        record_type = 1
        rdata = b"\x00\x00\x00\x00"
    elif qtype == 28 and qclass == 1:
        ancount = 1
        record_type = 28
        rdata = b"\x00" * 16
    else:
        nscount = 1
        record_type = 6  # SOA for clean NODATA (HTTPS TYPE65, SVCB, etc.)
        rdata = _SOA_MNAME + _SOA_RNAME + struct.pack("!IIIII", 60, 60, 60, 60, 60)

    resp_flag_hi = 0x80 | (query_bytes[2] & 0x01)
    resp_flag_lo = 0x80  # RA=1, RCODE=0 (NOERROR)
    header = bytes([query_bytes[0], query_bytes[1], resp_flag_hi, resp_flag_lo]) + struct.pack(
        "!HHHH", 1, ancount, nscount, 0
    )
    rr_header = struct.pack("!HHHIH", 0xC00C, record_type, 1, 60, len(rdata))
    return header + question_slice + rr_header + rdata


class PineShieldHTTPServer(ThreadingHTTPServer):
    """HTTP server holding rule state and DoH configuration."""

    def __init__(
        self,
        server_address: tuple[str, int],
        RequestHandlerClass: type[BaseHTTPRequestHandler],
        *,
        docs_dir: Path,
        rules_raw: dict[str, list[str]],
        allow_upstream: bool = True,
        upstream_doh: str = "https://1.1.1.1/dns-query",
    ) -> None:
        self.docs_dir = docs_dir.resolve()
        self.rules_raw = rules_raw
        self.rule_sets = build_rule_sets(rules_raw)
        self.rules_version = compute_rules_version(rules_raw)
        self.allow_upstream = allow_upstream
        self.upstream_doh = upstream_doh
        super().__init__(server_address, RequestHandlerClass)


class PineShieldHandler(BaseHTTPRequestHandler):
    """Handles static GitHub Pages docs, dynamic .mobileconfig, DoH, and API routes."""

    server: PineShieldHTTPServer

    def log_message(self, format: str, *args: object) -> None:
        # Keep unit test output clean while still allowing CLI visibility via flag if needed.
        if getattr(self.server, "quiet", False):
            return
        super().log_message(format, *args)

    def _origin(self) -> str:
        proto = self.headers.get("X-Forwarded-Proto") or "http"
        host = self.headers.get("Host")
        if not host:
            addr, port = self.server.server_address[:2]
            host = f"{addr}:{port}"
        return f"{proto}://{host}"

    def _send_bytes(
        self,
        body: bytes,
        *,
        status: int = HTTPStatus.OK,
        content_type: str = "application/octet-stream",
        extra_headers: dict[str, str] | None = None,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if extra_headers:
            for key, val in extra_headers.items():
                self.send_header(key, val)
        self.end_headers()
        self.wfile.write(body)

    def _send_json(self, payload: dict[str, Any], status: int = HTTPStatus.OK) -> None:
        raw = (json.dumps(payload, indent=2) + "\n").encode("utf-8")
        self._send_bytes(
            raw,
            status=status,
            content_type="application/json; charset=utf-8",
            extra_headers={
                "Access-Control-Allow-Origin": "*",
                "Cache-Control": "no-store",
            },
        )

    def _handle_profile(self, mode: str) -> None:
        origin = self._origin()
        is_strict = mode == "strict"
        server_url = f"{origin}/dns-query/strict" if is_strict else f"{origin}/dns-query"
        mode_label = "Nghiêm ngặt" if is_strict else "Tiêu chuẩn"
        xml_bytes = build_mobileconfig_bytes(
            server_url=server_url,
            profile_identifier=f"com.pineshield.dns.dev.{mode}",
            display_name=f"PineShield Local DoH ({mode_label})",
            description=f"Cấu hình DoH cục bộ ({mode_label}) trỏ về {server_url}",
            payload_identifier=f"com.pineshield.dns.dev.managed.{mode}",
            payload_display_name=f"PineShield Local DoH ({mode_label})",
            payload_description=f"Lọc DNS qua {server_url}",
            allow_failover=True,
            allow_local_http=True,
        )
        self._send_bytes(
            xml_bytes,
            status=HTTPStatus.OK,
            content_type=MOBILECONFIG_CONTENT_TYPE,
            extra_headers={
                "Content-Disposition": f'attachment; filename="pineshield-{mode}.mobileconfig"',
                "Cache-Control": "no-store",
            },
        )

    def _handle_doh(self, query_bytes: bytes | None, mode: str) -> None:
        if not query_bytes:
            self._send_bytes(b"Invalid DoH payload", status=HTTPStatus.BAD_REQUEST, content_type="text/plain")
            return
        parsed = parse_dns_query(query_bytes)
        if not parsed:
            self._send_bytes(b"Malformed DNS packet", status=HTTPStatus.BAD_REQUEST, content_type="text/plain")
            return

        action, matched_rule = match_domain(parsed["qname"], self.server.rule_sets, mode=mode)
        if action == "block":
            reply = build_blocked_dns_response(query_bytes, parsed)
            self._send_bytes(
                reply,
                status=HTTPStatus.OK,
                content_type=DNS_CONTENT_TYPE,
                extra_headers={
                    "X-PineShield-Action": "block",
                    "X-PineShield-Rule": matched_rule or "",
                    "Cache-Control": "max-age=60",
                },
            )
            return

        if not self.server.allow_upstream:
            self._send_bytes(
                b"Upstream forwarding disabled in offline test mode",
                status=HTTPStatus.BAD_GATEWAY,
                content_type="text/plain",
                extra_headers={"X-PineShield-Action": "allow"},
            )
            return

        req = urllib.request.Request(
            self.server.upstream_doh,
            data=query_bytes,
            method="POST",
            headers={
                "Content-Type": DNS_CONTENT_TYPE,
                "Accept": DNS_CONTENT_TYPE,
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                body = resp.read()
            self._send_bytes(
                body,
                status=HTTPStatus.OK,
                content_type=DNS_CONTENT_TYPE,
                extra_headers={"X-PineShield-Action": "allow", "Cache-Control": "no-store"},
            )
        except (urllib.error.URLError, TimeoutError) as exc:
            self._send_bytes(
                f"Upstream error: {exc}".encode("utf-8"),
                status=HTTPStatus.BAD_GATEWAY,
                content_type="text/plain",
            )

    def _serve_static(self, rel_path: str) -> None:
        cleaned = rel_path.lstrip("/") or "index.html"
        target = (self.server.docs_dir / cleaned).resolve()
        if not str(target).startswith(str(self.server.docs_dir)):
            self._send_bytes(b"Forbidden", status=HTTPStatus.FORBIDDEN, content_type="text/plain")
            return
        if target.is_dir():
            target = target / "index.html"
        if not target.is_file():
            self._send_bytes(b"Not Found", status=HTTPStatus.NOT_FOUND, content_type="text/plain")
            return

        if target.suffix == ".mobileconfig":
            ctype = MOBILECONFIG_CONTENT_TYPE
        else:
            ctype, _ = mimetypes.guess_type(str(target))
            if not ctype:
                ctype = "application/octet-stream"
            elif ctype.startswith("text/") or ctype == "application/javascript":
                ctype = f"{ctype}; charset=utf-8"

        self._send_bytes(target.read_bytes(), status=HTTPStatus.OK, content_type=ctype)

    def do_OPTIONS(self) -> None:
        self.send_response(HTTPStatus.NO_CONTENT)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Accept")
        self.end_headers()

    def do_GET(self) -> None:
        parsed_url = urllib.parse.urlparse(self.path)
        path = parsed_url.path
        params = urllib.parse.parse_qs(parsed_url.query)

        if path == "/profile/standard.mobileconfig":
            self._handle_profile("standard")
            return
        if path == "/profile/strict.mobileconfig":
            self._handle_profile("strict")
            return
        if path in ("/dns-query", "/dns-query/strict"):
            mode = "strict" if path.endswith("/strict") else "standard"
            dns_val = (params.get("dns") or [""])[0]
            self._handle_doh(decode_base64url(dns_val), mode)
            return
        if path == "/api/check":
            domain = (params.get("domain") or [""])[0]
            mode = "strict" if (params.get("mode") or ["standard"])[0] == "strict" else "standard"
            action, matched = match_domain(domain, self.server.rule_sets, mode=mode)
            self._send_json(
                {
                    "domain": normalize_domain(domain),
                    "mode": mode,
                    "action": action,
                    "matchedRule": matched,
                    "version": self.server.rules_version,
                }
            )
            return
        if path == "/api/health":
            self._send_json(
                {
                    "ok": True,
                    "service": "pineshield-dev-server",
                    "version": self.server.rules_version,
                    "counts": {
                        "allowlist": len(self.server.rules_raw["allowlist"]),
                        "standard": len(self.server.rules_raw["standard"]),
                        "strict": len(self.server.rules_raw["strict"]),
                    },
                }
            )
            return

        self._serve_static(path)

    def do_POST(self) -> None:
        parsed_url = urllib.parse.urlparse(self.path)
        path = parsed_url.path
        if path not in ("/dns-query", "/dns-query/strict"):
            self._send_bytes(b"Not Found", status=HTTPStatus.NOT_FOUND, content_type="text/plain")
            return

        length_header = self.headers.get("Content-Length")
        try:
            content_length = int(length_header or "0")
        except ValueError:
            self._send_bytes(b"Invalid Content-Length", status=HTTPStatus.BAD_REQUEST, content_type="text/plain")
            return

        if content_length < 12 or content_length > 4096:
            self._send_bytes(b"Invalid DNS payload size", status=HTTPStatus.BAD_REQUEST, content_type="text/plain")
            return

        ctype = (self.headers.get("Content-Type") or "").lower()
        if ctype and DNS_CONTENT_TYPE not in ctype:
            self._send_bytes(b"Unsupported Media Type", status=HTTPStatus.UNSUPPORTED_MEDIA_TYPE, content_type="text/plain")
            return

        body = self.rfile.read(content_length)
        mode = "strict" if path.endswith("/strict") else "standard"
        self._handle_doh(body, mode)


def create_server(
    host: str = "127.0.0.1",
    port: int = 8080,
    *,
    allow_upstream: bool = True,
    upstream_doh: str = "https://1.1.1.1/dns-query",
    quiet: bool = False,
) -> PineShieldHTTPServer:
    """Create a configured PineShieldHTTPServer instance."""
    rules_raw = load_all_rules(REPO_ROOT / "rules")
    srv = PineShieldHTTPServer(
        (host, port),
        PineShieldHandler,
        docs_dir=REPO_ROOT / "docs",
        rules_raw=rules_raw,
        allow_upstream=allow_upstream,
        upstream_doh=upstream_doh,
    )
    srv.quiet = quiet
    return srv


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run PineShield local preview & DoH test server.")
    parser.add_argument("--host", default="127.0.0.1", help="Bind host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8080, help="Bind port (default: 8080)")
    parser.add_argument("--no-upstream", action="store_true", help="Disable upstream DoH forwarding (offline mode)")
    args = parser.parse_args(argv)

    server = create_server(args.host, args.port, allow_upstream=not args.no_upstream)
    bind_host, bind_port = server.server_address[:2]
    print(f"PineShield local preview server listening on http://{bind_host}:{bind_port}")
    print(f"  Web UI:         http://{bind_host}:{bind_port}/")
    print(f"  Standard DoH:   http://{bind_host}:{bind_port}/dns-query")
    print(f"  Strict DoH:     http://{bind_host}:{bind_port}/dns-query/strict")
    print("Press Ctrl+C to stop.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down...")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
