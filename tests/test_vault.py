#!/usr/bin/env python3
"""Automated unit & integration tests for PineVault 100 GB and 3-tab iOS app."""

from __future__ import annotations

import hashlib
import json
import os
import plistlib
import shutil
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import vault_dev_server  # noqa: E402


def scan_js_delimiters(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    pairs = {"}": "{", ")": "(", "]": "["}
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
            if not stack:
                raise AssertionError(f"Unexpected closing {ch!r} in {path} at index {i}")
            top = stack.pop()
            if top != pairs[ch]:
                raise AssertionError(f"Mismatched {top!r} vs {ch!r} in {path}")
            if ch == "}" and tpl_expr_depth and len(stack) == tpl_expr_depth[-1]:
                tpl_expr_depth.pop()
                state = "template"
            prev_sig = ch
            i += 1
        else:
            if not ch.isspace():
                prev_sig = ch
            i += 1

    if stack:
        raise AssertionError(f"Unclosed delimiters {stack} in {path}")


class VaultHTTPTestMixin:
    base_url: str

    def _req(
        self,
        method: str,
        path: str,
        *,
        data: bytes | None = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, dict[str, str], bytes]:
        req = urllib.request.Request(
            f"{self.base_url}{path}",
            data=data,
            method=method,
            headers=headers or {},
        )
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as err:
            with err:
                return err.code, dict(err.headers), err.read()


class VaultMultipartAndStreamingTests(unittest.TestCase, VaultHTTPTestMixin):
    def setUp(self) -> None:
        self.tmp_dir = Path(tempfile.mkdtemp(prefix="pinevault-test-"))
        self.quota_bytes = 2 * 1024 * 1024  # 2 MiB test quota
        self.chunk_size = 512 * 1024        # 512 KiB test chunk
        self.server = vault_dev_server.create_vault_server(
            host="127.0.0.1",
            port=0,
            storage_dir=self.tmp_dir,
            quota_bytes=self.quota_bytes,
            chunk_size_bytes=self.chunk_size,
            quiet=True,
        )
        self.base_url = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        shutil.rmtree(self.tmp_dir, ignore_errors=True)

    def test_ui_and_health(self) -> None:
        status, _, body = self._req("GET", "/")
        self.assertEqual(status, 200)
        html = body.decode("utf-8")
        self.assertIn("PineVault 100 GB", html)

        status, _, body = self._req("GET", "/api/health")
        self.assertEqual(status, 200)
        health = json.loads(body.decode("utf-8"))
        self.assertTrue(health["ok"])
        self.assertTrue(health["bucketBound"])

    def test_multipart_out_of_order_range_streaming_and_delete(self) -> None:
        payload = os.urandom(900 * 1024)  # 900 KiB across 2 parts
        expected_sha = hashlib.sha256(payload).hexdigest()
        part1 = payload[: self.chunk_size]
        part2 = payload[self.chunk_size :]

        init_body = json.dumps({
            "filename": "clip-test.mp4",
            "title": "Short Drama Tap 1",
            "contentType": "video/mp4",
            "size": len(payload),
        }).encode("utf-8")
        status, _, raw = self._req("POST", "/api/uploads/init", data=init_body, headers={"Content-Type": "application/json"})
        self.assertEqual(status, 200)
        init_res = json.loads(raw.decode("utf-8"))
        key = init_res["key"]
        upload_id = init_res["uploadId"]

        # Upload part 2 BEFORE part 1 to verify server-side ordering.
        q2 = urllib.parse.urlencode({"key": key, "uploadId": upload_id, "partNumber": 2})
        status, _, raw2 = self._req("PUT", f"/api/uploads/part?{q2}", data=part2)
        self.assertEqual(status, 200)
        res2 = json.loads(raw2.decode("utf-8"))

        q1 = urllib.parse.urlencode({"key": key, "uploadId": upload_id, "partNumber": 1})
        status, _, raw1 = self._req("PUT", f"/api/uploads/part?{q1}", data=part1)
        self.assertEqual(status, 200)
        res1 = json.loads(raw1.decode("utf-8"))

        complete_body = json.dumps({
            "key": key,
            "uploadId": upload_id,
            "parts": [res2, res1],
        }).encode("utf-8")
        status, _, raw_comp = self._req(
            "POST", "/api/uploads/complete", data=complete_body, headers={"Content-Type": "application/json"}
        )
        self.assertEqual(status, 200)
        comp = json.loads(raw_comp.decode("utf-8"))
        self.assertTrue(comp["ok"])
        self.assertEqual(comp["size"], len(payload))
        stream_path = comp["streamPath"]

        # HEAD check
        status, headers, _ = self._req("HEAD", stream_path)
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("Accept-Ranges"), "bytes")
        self.assertEqual(int(headers.get("Content-Length", "0")), len(payload))

        # Full GET SHA-256 verification
        status, _, full_bytes = self._req("GET", stream_path)
        self.assertEqual(status, 200)
        self.assertEqual(hashlib.sha256(full_bytes).hexdigest(), expected_sha)

        # Range 0-1023
        status, headers, r1 = self._req("GET", stream_path, headers={"Range": "bytes=0-1023"})
        self.assertEqual(status, 206)
        self.assertEqual(r1, payload[:1024])
        self.assertEqual(headers.get("Content-Range"), f"bytes 0-1023/{len(payload)}")

        # Middle Range 500-999
        status, headers, r2 = self._req("GET", stream_path, headers={"Range": "bytes=500-999"})
        self.assertEqual(status, 206)
        self.assertEqual(r2, payload[500:1000])
        self.assertEqual(headers.get("Content-Range"), f"bytes 500-999/{len(payload)}")

        # Invalid Range -> 416
        status, _, _ = self._req("GET", stream_path, headers={"Range": "bytes=9999999-"})
        self.assertEqual(status, 416)

        # List & Quota verification
        status, _, list_raw = self._req("GET", "/api/videos")
        self.assertEqual(status, 200)
        listed = json.loads(list_raw.decode("utf-8"))
        self.assertEqual(len(listed["videos"]), 1)
        self.assertEqual(listed["quota"]["usedBytes"], len(payload))

        # Delete & verify quota returns to 0
        status, _, _ = self._req("DELETE", f"/api/videos/{urllib.parse.quote(key, safe='')}")
        self.assertEqual(status, 200)
        status, _, q_raw = self._req("GET", "/api/quota")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(q_raw.decode("utf-8"))["usedBytes"], 0)

    def test_simple_upload_quota_abort_and_extension_validation(self) -> None:
        small_video = b"ftypmp42" + b"\x00" * 4096
        status, _, raw = self._req(
            "PUT",
            "/api/uploads/simple",
            data=small_video,
            headers={
                "Content-Type": "video/mp4",
                "X-Video-Filename": "mini.mp4",
                "X-Video-Title": "Mini Clip",
            },
        )
        self.assertEqual(status, 200)
        self.assertTrue(json.loads(raw.decode("utf-8"))["ok"])

        # Exceed remaining quota (2 MiB total -> 3 MiB rejected with 413)
        over_quota_init = json.dumps({
            "filename": "huge.mp4",
            "contentType": "video/mp4",
            "size": 3 * 1024 * 1024,
        }).encode("utf-8")
        status, _, _ = self._req(
            "POST", "/api/uploads/init", data=over_quota_init, headers={"Content-Type": "application/json"}
        )
        self.assertEqual(status, 413)

        # Disallowed file extension rejected
        bad_init = json.dumps({
            "filename": "malware.html",
            "contentType": "text/html",
            "size": 1024,
        }).encode("utf-8")
        status, _, _ = self._req(
            "POST", "/api/uploads/init", data=bad_init, headers={"Content-Type": "application/json"}
        )
        self.assertEqual(status, 400)

        # Multipart abort cleans staging directory
        ok_init = json.dumps({
            "filename": "abort-me.mov",
            "contentType": "video/quicktime",
            "size": 1024,
        }).encode("utf-8")
        status, _, raw_ok = self._req(
            "POST", "/api/uploads/init", data=ok_init, headers={"Content-Type": "application/json"}
        )
        self.assertEqual(status, 200)
        init_obj = json.loads(raw_ok.decode("utf-8"))
        q = urllib.parse.urlencode({"key": init_obj["key"], "uploadId": init_obj["uploadId"], "partNumber": 1})
        status, _, _ = self._req("PUT", f"/api/uploads/part?{q}", data=b"chunkdata")
        self.assertEqual(status, 200)
        self.assertTrue((self.tmp_dir / "staging" / init_obj["uploadId"]).is_dir())

        qa = urllib.parse.urlencode({"key": init_obj["key"], "uploadId": init_obj["uploadId"]})
        status, _, _ = self._req("DELETE", f"/api/uploads/abort?{qa}")
        self.assertEqual(status, 200)
        self.assertFalse((self.tmp_dir / "staging" / init_obj["uploadId"]).exists())


class VaultAuthTests(unittest.TestCase, VaultHTTPTestMixin):
    def setUp(self) -> None:
        self.tmp_dir = Path(tempfile.mkdtemp(prefix="pinevault-auth-"))
        self.secret = "my-secret-key-123"
        self.server = vault_dev_server.create_vault_server(
            host="127.0.0.1",
            port=0,
            storage_dir=self.tmp_dir,
            access_key=self.secret,
            require_auth_for_read=True,
            quiet=True,
        )
        self.base_url = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        shutil.rmtree(self.tmp_dir, ignore_errors=True)

    def test_auth_required_for_write_and_read(self) -> None:
        status, _, _ = self._req("GET", "/api/videos")
        self.assertEqual(status, 401)

        status, _, _ = self._req(
            "PUT",
            "/api/uploads/simple",
            data=b"1234",
            headers={"Content-Type": "video/mp4", "X-Video-Filename": "a.mp4"},
        )
        self.assertEqual(status, 401)

        status, _, _ = self._req(
            "PUT",
            "/api/uploads/simple",
            data=b"1234",
            headers={
                "Content-Type": "video/mp4",
                "X-Video-Filename": "a.mp4",
                "X-Vault-Key": self.secret,
            },
        )
        self.assertEqual(status, 200)

        status, _, body = self._req("GET", "/api/videos", headers={"X-Vault-Key": self.secret})
        self.assertEqual(status, 200)
        stream_path = json.loads(body.decode("utf-8"))["videos"][0]["streamPath"]

        status, _, _ = self._req("GET", stream_path)
        self.assertEqual(status, 401)

        status, _, data = self._req("GET", f"{stream_path}?key={self.secret}")
        self.assertEqual(status, 200)
        self.assertEqual(data, b"1234")


class VaultStaticAndSwiftIntegrationTests(unittest.TestCase):
    def test_vault_worker_js_balanced_delimiters(self) -> None:
        js_files = list((REPO_ROOT / "vault-worker" / "src").glob("*.js"))
        self.assertEqual(len(js_files), 5)
        for path in js_files:
            scan_js_delimiters(path)

    def test_upgraded_ios_files_and_workflows_exist(self) -> None:
        expected_ios = [
            "ios/PineShield/ContentView.swift",
            "ios/PineShield/DNSView.swift",
            "ios/PineShield/VaultService.swift",
            "ios/PineShield/VaultView.swift",
            "ios/PineShield/HardwareVideoPlayerView.swift",
            "ios/PineShield/YouTubeService.swift",
            "ios/PineShield/YouTubeEmbedPlayerView.swift",
            "ios/PineShield/YouTubeLiteView.swift",
        ]
        for rel in expected_ios:
            self.assertTrue((REPO_ROOT / rel).is_file(), msg=f"Missing Swift file: {rel}")

        # Verify no Swift invalid escape \$ accidentally exists
        for rel in expected_ios:
            content = (REPO_ROOT / rel).read_text(encoding="utf-8")
            self.assertNotIn(r"\$", content, msg=f"Invalid Swift escape \\$ found in {rel}")

        info_plist = plistlib.loads((REPO_ROOT / "ios" / "PineShield" / "Info.plist").read_bytes())
        self.assertIn("audio", info_plist.get("UIBackgroundModes", []))

        deploy_vault = REPO_ROOT / ".github" / "workflows" / "deploy-vault.yml"
        self.assertTrue(deploy_vault.is_file())
        self.assertIn("wrangler", deploy_vault.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
