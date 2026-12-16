#!/usr/bin/env python3
"""Automated unit, DNS wire codec, HTTP DoH integration, and consistency tests."""

from __future__ import annotations

import base64
import json
import plistlib
import struct
import subprocess
import sys
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import build_assets  # noqa: E402
import dev_server  # noqa: E402


def build_dns_query_packet(qname: str, qtype: int = 1, qclass: int = 1, tx_id: int = 0x1234) -> bytes:
    """Construct a valid RFC 1035 binary DNS query packet."""
    header = struct.pack("!HHHHHH", tx_id, 0x0100, 1, 0, 0, 0)
    encoded_labels = bytearray()
    for label in qname.strip(".").split("."):
        raw = label.encode("ascii")
        encoded_labels.append(len(raw))
        encoded_labels.extend(raw)
    encoded_labels.append(0)
    question_tail = struct.pack("!HH", qtype, qclass)
    return header + bytes(encoded_labels) + question_tail


def assert_valid_mobileconfig(test_case: unittest.TestCase, raw_xml: bytes, expected_server_url: str | None = None) -> None:
    """Validate Apple Encrypted DNS .mobileconfig plist structure."""
    data = plistlib.loads(raw_xml)
    test_case.assertEqual(data.get("PayloadType"), "Configuration")
    test_case.assertEqual(data.get("PayloadVersion"), 1)
    test_case.assertIs(data.get("PayloadRemovalDisallowed"), False)
    outer_uuid = uuid.UUID(str(data.get("PayloadUUID")))

    content = data.get("PayloadContent")
    test_case.assertIsInstance(content, list)
    test_case.assertEqual(len(content), 1)
    inner = content[0]
    test_case.assertEqual(inner.get("PayloadType"), "com.apple.dnsSettings.managed")
    test_case.assertEqual(inner.get("PayloadVersion"), 1)
    inner_uuid = uuid.UUID(str(inner.get("PayloadUUID")))
    test_case.assertNotEqual(outer_uuid, inner_uuid)

    dns = inner.get("DNSSettings", {})
    test_case.assertEqual(dns.get("DNSProtocol"), "HTTPS")
    test_case.assertIs(dns.get("AllowFailover"), True)
    server_url = str(dns.get("ServerURL", ""))
    test_case.assertTrue(server_url.startswith("https://") or server_url.startswith("http://127.0.0.1"))
    if expected_server_url is not None:
        test_case.assertEqual(server_url, expected_server_url)


class AssetSyncAndMobileConfigTests(unittest.TestCase):
    def test_build_assets_check_passes(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(REPO_ROOT / "scripts" / "build_assets.py"), "--check"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stdout + proc.stderr)

    def test_generated_static_mobileconfigs_are_valid(self) -> None:
        adguard_path = REPO_ROOT / "docs" / "profiles" / "pineshield-adguard.mobileconfig"
        mullvad_path = REPO_ROOT / "docs" / "profiles" / "pineshield-mullvad.mobileconfig"
        assert_valid_mobileconfig(
            self, adguard_path.read_bytes(), "https://dns.adguard-dns.com/dns-query"
        )
        assert_valid_mobileconfig(
            self, mullvad_path.read_bytes(), "https://adblock.dns.mullvad.net/dns-query"
        )


class DomainMatcherTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.rule_sets = dev_server.build_rule_sets(build_assets.load_all_rules())

    def test_core_video_and_apple_domains_always_allowed(self) -> None:
        safe_domains = [
            "pinedrama.com",
            "www.pinedrama.com",
            "api16.tiktokv.com",
            "v16.tiktokcdn.com",
            "p16.ibyteimg.com",
            "sf16.byteoversea.com",
            "itunes.apple.com",
        ]
        for domain in safe_domains:
            for mode in ("standard", "strict"):
                action, _ = dev_server.match_domain(domain, self.rule_sets, mode=mode)
                self.assertEqual(action, "allow", msg=f"{domain} should be allowed in {mode}")

    def test_standard_mode_blocks_ad_networks_and_subdomains(self) -> None:
        ad_domains = [
            "ads.tiktok.com",
            "sub.ads.tiktok.com",
            "ADS.TIKTOK.COM.",
            "ad.byteoversea.com",
            "googleads.g.doubleclick.net",
            "rt.applovin.com",
            "ads.api.vungle.com",
            "pangolin16.sgsnssdk.com",
        ]
        for domain in ad_domains:
            action, matched = dev_server.match_domain(domain, self.rule_sets, mode="standard")
            self.assertEqual(action, "block", msg=f"{domain} should be blocked in standard mode")
            self.assertIsNotNone(matched)

    def test_strict_mode_blocks_extra_telemetry(self) -> None:
        telemetry_domains = [
            "log-va.tiktokv.com",
            "app.adjust.com",
            "events.appsflyersdk.com",
        ]
        for domain in telemetry_domains:
            std_action, _ = dev_server.match_domain(domain, self.rule_sets, mode="standard")
            strict_action, matched = dev_server.match_domain(domain, self.rule_sets, mode="strict")
            self.assertEqual(std_action, "allow", msg=f"{domain} should pass in standard mode")
            self.assertEqual(strict_action, "block", msg=f"{domain} should block in strict mode")
            self.assertIsNotNone(matched)

    def test_custom_allowlist_overrides_blocklist(self) -> None:
        action, matched = dev_server.match_domain(
            "sub.ads.tiktok.com",
            self.rule_sets,
            mode="standard",
            custom_allowlist={"ads.tiktok.com"},
        )
        self.assertEqual(action, "allow")
        self.assertEqual(matched, "ads.tiktok.com")


class DNSWireCodecTests(unittest.TestCase):
    def test_blocked_a_record_response(self) -> None:
        query = build_dns_query_packet("ads.tiktok.com", qtype=1, tx_id=0xABCD)
        parsed = dev_server.parse_dns_query(query)
        self.assertIsNotNone(parsed)
        assert parsed is not None
        self.assertEqual(parsed["qname"], "ads.tiktok.com")

        resp = dev_server.build_blocked_dns_response(query, parsed)
        tx_id, flags, qdcount, ancount, nscount, arcount = struct.unpack("!HHHHHH", resp[:12])
        self.assertEqual(tx_id, 0xABCD)
        self.assertEqual(flags & 0x800F, 0x8000)  # QR=1, RCODE=0
        self.assertNotEqual(flags & 0x0080, 0)  # RA=1
        self.assertEqual((qdcount, ancount, nscount, arcount), (1, 1, 0, 0))
        self.assertEqual(resp[-4:], b"\x00\x00\x00\x00")

    def test_blocked_aaaa_record_response(self) -> None:
        query = build_dns_query_packet("doubleclick.net", qtype=28, tx_id=0x0042)
        parsed = dev_server.parse_dns_query(query)
        assert parsed is not None
        resp = dev_server.build_blocked_dns_response(query, parsed)
        _, _, qdcount, ancount, nscount, _ = struct.unpack("!HHHHHH", resp[:12])
        self.assertEqual((qdcount, ancount, nscount), (1, 1, 0))
        self.assertEqual(resp[-16:], b"\x00" * 16)

    def test_blocked_https_type65_nodata_soa_response(self) -> None:
        query = build_dns_query_packet("ads.tiktok.com", qtype=65, tx_id=0x7777)
        parsed = dev_server.parse_dns_query(query)
        assert parsed is not None
        resp = dev_server.build_blocked_dns_response(query, parsed)
        _, flags, qdcount, ancount, nscount, _ = struct.unpack("!HHHHHH", resp[:12])
        self.assertEqual(flags & 0x000F, 0)  # NOERROR
        self.assertEqual((qdcount, ancount, nscount), (1, 0, 1))
        # Authority RR type at question_end + 2 (pointer) -> 2 bytes TYPE=6 (SOA)
        rr_type = struct.unpack("!H", resp[parsed["question_end"] + 2 : parsed["question_end"] + 4])[0]
        self.assertEqual(rr_type, 6)

    def test_malformed_queries_rejected_safely(self) -> None:
        bad_packets = [
            b"",
            b"\x00" * 11,
            struct.pack("!HHHHHH", 1, 0, 0, 0, 0, 0),  # qdcount=0
            struct.pack("!HHHHHH", 1, 0, 1, 0, 0, 0) + b"\x03ads",  # truncated label
            struct.pack("!HHHHHH", 1, 0, 1, 0, 0, 0) + b"\xc0\x0c\x00\x01\x00\x01",  # compression pointer
            struct.pack("!HHHHHH", 1, 0, 1, 0, 0, 0) + b"\x03ads\x00\x00\x01",  # missing qclass
        ]
        for pkt in bad_packets:
            self.assertIsNone(dev_server.parse_dns_query(pkt))


class LiveDevServerIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.server = dev_server.create_server(
            host="127.0.0.1",
            port=0,
            allow_upstream=False,
            quiet=True,
        )
        cls.port = cls.server.server_address[1]
        cls.base_url = f"http://127.0.0.1:{cls.port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()

    def _get(self, path: str) -> tuple[int, dict[str, str], bytes]:
        req = urllib.request.Request(f"{self.base_url}{path}", method="GET")
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as err:
            with err:
                return err.code, dict(err.headers), err.read()

    def _post_doh(self, path: str, payload: bytes) -> tuple[int, dict[str, str], bytes]:
        req = urllib.request.Request(
            f"{self.base_url}{path}",
            data=payload,
            method="POST",
            headers={
                "Content-Type": "application/dns-message",
                "Accept": "application/dns-message",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as err:
            with err:
                return err.code, dict(err.headers), err.read()

    def test_index_and_static_mobileconfig(self) -> None:
        status, headers, body = self._get("/")
        self.assertEqual(status, 200)
        html = body.decode("utf-8")
        self.assertIn("PineShield DNS", html)
        self.assertIn("Safari", html)
        self.assertIn("ipaDownloadLink", html)
        self.assertIn("releases/latest", html)

        status, headers, mc = self._get("/profiles/pineshield-adguard.mobileconfig")
        self.assertEqual(status, 200)
        self.assertIn("application/x-apple-aspen-config", headers.get("Content-Type", ""))
        assert_valid_mobileconfig(self, mc, "https://dns.adguard-dns.com/dns-query")

    def test_dynamic_worker_style_mobileconfig_matches_origin(self) -> None:
        for mode, suffix in (("standard", "/dns-query"), ("strict", "/dns-query/strict")):
            status, headers, body = self._get(f"/profile/{mode}.mobileconfig")
            self.assertEqual(status, 200)
            self.assertIn("application/x-apple-aspen-config", headers.get("Content-Type", ""))
            assert_valid_mobileconfig(self, body, f"{self.base_url}{suffix}")

    def test_doh_post_and_get_blocking(self) -> None:
        query_a = build_dns_query_packet("ads.tiktok.com", qtype=1, tx_id=0x3344)
        status, headers, resp = self._post_doh("/dns-query", query_a)
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("Content-Type"), "application/dns-message")
        self.assertEqual(headers.get("X-PineShield-Action"), "block")
        self.assertEqual(resp[-4:], b"\x00\x00\x00\x00")

        b64_query = base64.urlsafe_b64encode(query_a).decode("ascii").rstrip("=")
        status, headers, resp_get = self._get(f"/dns-query?dns={b64_query}")
        self.assertEqual(status, 200)
        self.assertEqual(resp_get, resp)

        query_strict_only = build_dns_query_packet("log-va.tiktokv.com", qtype=65, tx_id=0x5566)
        status_std, headers_std, _ = self._post_doh("/dns-query", query_strict_only)
        self.assertEqual(status_std, 502)  # Allowed in standard, upstream disabled offline
        self.assertEqual(headers_std.get("X-PineShield-Action"), "allow")

        status_strict, headers_strict, resp_strict = self._post_doh("/dns-query/strict", query_strict_only)
        self.assertEqual(status_strict, 200)
        self.assertEqual(headers_strict.get("X-PineShield-Action"), "block")
        _, _, _, ancount, nscount, _ = struct.unpack("!HHHHHH", resp_strict[:12])
        self.assertEqual((ancount, nscount), (0, 1))

    def test_api_check_and_health(self) -> None:
        status, _, body = self._get("/api/check?domain=ads.tiktok.com&mode=standard")
        self.assertEqual(status, 200)
        data = json.loads(body.decode("utf-8"))
        self.assertEqual(data["action"], "block")
        self.assertEqual(data["matchedRule"], "ads.tiktok.com")

        status, _, body = self._get("/api/check?domain=pinedrama.com&mode=strict")
        self.assertEqual(status, 200)
        data = json.loads(body.decode("utf-8"))
        self.assertEqual(data["action"], "allow")

        status, _, body = self._get("/api/health")
        self.assertEqual(status, 200)
        health = json.loads(body.decode("utf-8"))
        self.assertTrue(health["ok"])

        status, _, _ = self._get("/../rules/allowlist.txt")
        self.assertIn(status, (403, 404))


class RepositoryConsistencyTests(unittest.TestCase):
    def test_generated_rules_counts_match_across_targets(self) -> None:
        rules = build_assets.load_all_rules()
        docs_json = json.loads((REPO_ROOT / "docs" / "rules.json").read_text(encoding="utf-8"))
        self.assertEqual(docs_json["counts"]["allowlist"], len(rules["allowlist"]))
        self.assertEqual(docs_json["counts"]["standard"], len(rules["standard"]))
        self.assertEqual(docs_json["counts"]["strict"], len(rules["strict"]))

        swift_src = (REPO_ROOT / "ios" / "Shared" / "GeneratedRules.swift").read_text(encoding="utf-8")
        worker_src = (REPO_ROOT / "worker" / "src" / "rules-generated.js").read_text(encoding="utf-8")
        for domain in rules["allowlist"] + rules["standard"] + rules["strict"]:
            self.assertIn(f'"{domain}"', swift_src)
            self.assertIn(f'"{domain}"', worker_src)

    def test_ios_project_paths_and_ota_template_exist(self) -> None:
        expected_files = [
            "ios/project.yml",
            "ios/Shared/GeneratedRules.swift",
            "ios/Shared/SharedConfig.swift",
            "ios/Shared/DomainMatcher.swift",
            "ios/PineShield/Info.plist",
            "ios/PineShield/PineShield.entitlements",
            "ios/PineShield/PineShieldApp.swift",
            "ios/PineShield/ContentView.swift",
            "ios/PineShield/TunnelController.swift",
            "ios/PineShieldTunnel/Info.plist",
            "ios/PineShieldTunnel/PineShieldTunnel.entitlements",
            "ios/PineShieldTunnel/DNSWireCodec.swift",
            "ios/PineShieldTunnel/PacketTunnelProvider.swift",
        ]
        for rel in expected_files:
            self.assertTrue((REPO_ROOT / rel).is_file(), msg=f"Missing iOS file: {rel}")

        template_bytes = (REPO_ROOT / "docs" / "ota" / "manifest.template.plist").read_bytes()
        parsed_tpl = plistlib.loads(template_bytes)
        self.assertEqual(parsed_tpl["items"][0]["metadata"]["bundle-identifier"], "__BUNDLE_ID__")

    def test_workflows_exist(self) -> None:
        for name in ("ci.yml", "deploy-pages.yml", "deploy-worker.yml", "ios-build.yml"):
            wf = REPO_ROOT / ".github" / "workflows" / name
            self.assertTrue(wf.is_file(), msg=f"Missing workflow: {name}")
            self.assertIn("jobs:", wf.read_text(encoding="utf-8"))

        ios_wf = (REPO_ROOT / ".github" / "workflows" / "ios-build.yml").read_text(encoding="utf-8")
        self.assertIn("contents: write", ios_wf)
        self.assertIn("gh release", ios_wf)

        app_js = (REPO_ROOT / "docs" / "app.js").read_text(encoding="utf-8")
        self.assertIn("releases/latest", app_js)
        self.assertIn("ipaDownloadLink", app_js)

    def test_js_files_have_balanced_delimiters(self) -> None:
        js_files = list((REPO_ROOT / "worker" / "src").glob("*.js")) + [REPO_ROOT / "docs" / "app.js"]
        pairs = {"}": "{", ")": "(", "]": "["}

        for path in js_files:
            text = path.read_text(encoding="utf-8")
            stack: list[str] = []
            i = 0
            n = len(text)
            state = "code"
            tpl_expr_depth: list[int] = []
            prev_sig = ""
            in_regex_class = False

            while i < n:
                ch = text[i]
                nxt = text[i + 1] if i + 1 < n else ""

                if state == "line_comment":
                    if ch == "\n":
                        state = "code"
                    i += 1
                    continue
                if state == "block_comment":
                    if ch == "*" and nxt == "/":
                        state = "code"
                        i += 2
                    else:
                        i += 1
                    continue
                if state == "regex":
                    if ch == "\\":
                        i += 2
                        continue
                    if ch == "[":
                        in_regex_class = True
                    elif ch == "]":
                        in_regex_class = False
                    elif ch == "/" and not in_regex_class:
                        state = "code"
                        prev_sig = "/"
                    i += 1
                    continue
                if state in ("squote", "dquote"):
                    quote = "'" if state == "squote" else '"'
                    if ch == "\\":
                        i += 2
                        continue
                    if ch == quote:
                        state = "code"
                        prev_sig = quote
                    i += 1
                    continue
                if state == "template":
                    if ch == "\\":
                        i += 2
                        continue
                    if ch == "`":
                        state = "code"
                        prev_sig = "`"
                        i += 1
                        continue
                    if ch == "$" and nxt == "{":
                        tpl_expr_depth.append(len(stack))
                        stack.append("{")
                        state = "code"
                        prev_sig = "{"
                        i += 2
                        continue
                    i += 1
                    continue

                # state == "code"
                if ch == "/" and nxt == "/":
                    state = "line_comment"
                    i += 2
                elif ch == "/" and nxt == "*":
                    state = "block_comment"
                    i += 2
                elif ch == "/" and prev_sig in ("", "(", "=", ",", ":", "[", "!", "&", "|", "?", "{", "}", ";"):
                    state = "regex"
                    in_regex_class = False
                    i += 1
                elif ch == "'":
                    state = "squote"
                    i += 1
                elif ch == '"':
                    state = "dquote"
                    i += 1
                elif ch == "`":
                    state = "template"
                    i += 1
                elif ch in "{([":
                    stack.append(ch)
                    prev_sig = ch
                    i += 1
                elif ch in "})]":
                    self.assertTrue(stack, msg=f"Unexpected closing {ch!r} in {path} at index {i}")
                    top = stack.pop()
                    self.assertEqual(top, pairs[ch], msg=f"Mismatched {top!r} vs {ch!r} in {path}")
                    if ch == "}" and tpl_expr_depth and len(stack) == tpl_expr_depth[-1]:
                        tpl_expr_depth.pop()
                        state = "template"
                    prev_sig = ch
                    i += 1
                else:
                    if not ch.isspace():
                        prev_sig = ch
                    i += 1

            self.assertEqual(stack, [], msg=f"Unclosed delimiters {stack} in {path}")


if __name__ == "__main__":
    unittest.main()
