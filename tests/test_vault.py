#!/usr/bin/env python3
"""Automated tests for Multi-User PineVault (Gmail OTP, Google OAuth, 10 GB quota, D1 reservations)."""

from __future__ import annotations

import hashlib
import http.cookiejar
import json
import os
import plistlib
import re
import shutil
import sqlite3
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


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class MultiUserVaultClient:
    def __init__(self, base_url: str) -> None:
        self.base_url = base_url
        self.cj = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(self.cj),
            NoRedirect(),
        )
        self.token: str | None = None

    def req(
        self,
        method: str,
        path: str,
        *,
        data: bytes | None = None,
        headers: dict[str, str] | None = None,
        use_bearer: bool = False,
    ) -> tuple[int, dict[str, str], bytes]:
        hdrs = dict(headers or {})
        if use_bearer and self.token:
            hdrs["Authorization"] = f"Bearer {self.token}"
        request = urllib.request.Request(f"{self.base_url}{path}", data=data, method=method, headers=hdrs)
        try:
            with self.opener.open(request, timeout=10) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as err:
            with err:
                return err.code, dict(err.headers), err.read()

    def login_otp(self, email: str, display_name: str = "") -> dict:
        status, _, raw = self.req(
            "POST",
            "/api/auth/otp/request",
            data=json.dumps({"email": email, "displayName": display_name}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        assert status == 200, (status, raw)
        otp = json.loads(raw.decode("utf-8"))["devOtpPreview"]
        status, _, vraw = self.req(
            "POST",
            "/api/auth/otp/verify",
            data=json.dumps({"email": email, "code": otp, "displayName": display_name}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        assert status == 200, (status, vraw)
        data = json.loads(vraw.decode("utf-8"))
        self.token = data["token"]
        return data


class MultiUserAuthAndQuotaTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp_dir = Path(tempfile.mkdtemp(prefix="pinevault-multi-"))
        self.google_profiles: dict[str, dict] = {
            "code-web-1": {
                "sub": "google-sub-101",
                "email": "nguoidung.oauth@gmail.com",
                "email_verified": True,
                "name": "Google OAuth User",
            }
        }
        self.server = vault_dev_server.create_vault_server(
            host="127.0.0.1",
            port=0,
            storage_dir=self.tmp_dir,
            default_user_quota_bytes=2 * 1024 * 1024,  # 2 MiB test quota for reservation checks
            global_quota_bytes=3 * 1024 * 1024,        # 3 MiB global cap across users
            chunk_size_bytes=512 * 1024,               # 512 KiB chunk size
            allow_dev_otp_preview=True,
            google_enabled=True,
            google_exchange_fn=lambda code: self.google_profiles.get(code),
            quiet=True,
        )
        self.base_url = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.store.close()
        self.server.server_close()
        shutil.rmtree(self.tmp_dir, ignore_errors=True)

    def test_migration_sql_executes_cleanly_and_default_user_quota_is_10gb(self) -> None:
        sql = (REPO_ROOT / "vault-worker" / "migrations" / "0001_init.sql").read_text(encoding="utf-8")
        mem = sqlite3.connect(":memory:")
        mem.executescript(sql)
        tables = {
            r[0] for r in mem.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
        }
        self.assertTrue({"users", "otp_codes", "videos", "upload_reservations"}.issubset(tables))
        mem.close()

        # Verify production default constant is exactly 10 GiB.
        self.assertEqual(vault_dev_server.DEFAULT_USER_QUOTA_BYTES, 10 * 1024 * 1024 * 1024)

    def test_gmail_domain_enforcement_and_otp_lockout(self) -> None:
        client = MultiUserVaultClient(self.base_url)

        # Unauthenticated video endpoints must return 401
        status, _, _ = client.req("GET", "/api/videos")
        self.assertEqual(status, 401)

        # Non-Gmail rejected
        status, _, raw = client.req(
            "POST",
            "/api/auth/otp/request",
            data=json.dumps({"email": "user@yahoo.com"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(status, 400)
        self.assertIn("Gmail", json.loads(raw.decode("utf-8"))["error"])

        # Gmail accepted
        status, _, raw = client.req(
            "POST",
            "/api/auth/otp/request",
            data=json.dumps({"email": "TestUser@Gmail.com", "displayName": "Test User"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(status, 200)
        valid_otp = json.loads(raw.decode("utf-8"))["devOtpPreview"]
        self.assertRegex(valid_otp, r"^\d{6}$")

        # Cooldown rate limit blocks immediate duplicate request
        status, _, _ = client.req(
            "POST",
            "/api/auth/otp/request",
            data=json.dumps({"email": "testuser@gmail.com"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(status, 429)

        # 5 wrong attempts lock out the OTP code
        wrong_otp = "000000" if valid_otp != "000000" else "999999"
        for _ in range(5):
            st, _, _ = client.req(
                "POST",
                "/api/auth/otp/verify",
                data=json.dumps({"email": "testuser@gmail.com", "code": wrong_otp}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(st, 401)

        # 6th attempt even with right OTP is locked (429)
        st, _, _ = client.req(
            "POST",
            "/api/auth/otp/verify",
            data=json.dumps({"email": "testuser@gmail.com", "code": valid_otp}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(st, 429)

    def test_google_oauth_web_and_ios_callbacks(self) -> None:
        client = MultiUserVaultClient(self.base_url)

        # Web OAuth start
        st, hdrs, _ = client.req("GET", "/api/auth/google/start?client=web")
        self.assertEqual(st, 302)
        loc = urllib.parse.urlparse(hdrs["Location"])
        state = urllib.parse.parse_qs(loc.query)["state"][0]

        # Callback with invalid state fails cleanly
        st, hdrs, _ = client.req("GET", "/api/auth/google/callback?code=code-web-1&state=tampered")
        self.assertEqual(st, 302)
        self.assertIn("auth_error=invalid_oauth_state", hdrs["Location"])

        # Callback with valid state sets HttpOnly session cookie and provisions Gmail user
        st, hdrs, _ = client.req("GET", f"/api/auth/google/callback?code=code-web-1&state={urllib.parse.quote(state)}")
        self.assertEqual(st, 302)
        self.assertTrue(hdrs["Location"].endswith("/"))

        st, _, me_raw = client.req("GET", "/api/auth/me")
        self.assertEqual(st, 200)
        me = json.loads(me_raw.decode("utf-8"))
        self.assertTrue(me["authenticated"])
        self.assertEqual(me["user"]["email"], "nguoidung.oauth@gmail.com")
        self.assertEqual(me["user"]["plan"], "free")

        # iOS OAuth start -> callback redirects to pineshield://auth?token=...
        st, hdrs, _ = client.req("GET", "/api/auth/google/start?client=ios")
        self.assertEqual(st, 302)
        ios_state = urllib.parse.parse_qs(urllib.parse.urlparse(hdrs["Location"]).query)["state"][0]
        st, hdrs, _ = client.req(
            "GET", f"/api/auth/google/callback?code=code-web-1&state={urllib.parse.quote(ios_state)}"
        )
        self.assertEqual(st, 302)
        self.assertTrue(hdrs["Location"].startswith("pineshield://auth?token="))

    def test_multi_user_isolation_reservations_streaming_and_global_cap(self) -> None:
        user_a = MultiUserVaultClient(self.base_url)
        user_b = MultiUserVaultClient(self.base_url)

        a_login = user_a.login_otp("usera@gmail.com", "User A")
        b_login = user_b.login_otp("userb@gmail.com", "User B")
        self.assertEqual(a_login["user"]["plan"], "free")
        self.assertEqual(b_login["user"]["plan"], "free")

        # User A performs a 900 KiB multipart upload (2 parts, uploaded out of order)
        payload = os.urandom(900 * 1024)
        expected_sha = hashlib.sha256(payload).hexdigest()
        part1 = payload[: 512 * 1024]
        part2 = payload[512 * 1024 :]

        st, _, raw = user_a.req(
            "POST",
            "/api/uploads/init",
            data=json.dumps({"filename": "drama.mp4", "title": "Tap 1", "contentType": "video/mp4", "size": len(payload)}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            use_bearer=True,
        )
        self.assertEqual(st, 200)
        init_res = json.loads(raw.decode("utf-8"))
        key = init_res["key"]
        upload_id = init_res["uploadId"]
        self.assertTrue(key.startswith(f"users/{a_login['user']['id']}/"))

        # Reservation immediately reduces remainingBytes before upload completes
        st, _, q_raw = user_a.req("GET", "/api/quota", use_bearer=True)
        q_mid = json.loads(q_raw.decode("utf-8"))
        self.assertEqual(q_mid["reservedBytes"], len(payload))
        self.assertEqual(q_mid["activeUploads"], 1)

        # User A tries reserving another 1.5 MiB while 900 KiB is reserved -> 413 (exceeds 2 MiB limit)
        st, _, _ = user_a.req(
            "POST",
            "/api/uploads/init",
            data=json.dumps({"filename": "big.mp4", "contentType": "video/mp4", "size": 1500 * 1024}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            use_bearer=True,
        )
        self.assertEqual(st, 413)

        # User B cannot upload a part into User A's upload session
        st, _, _ = user_b.req(
            "PUT",
            f"/api/uploads/part?{urllib.parse.urlencode({'key': key, 'uploadId': upload_id, 'partNumber': 1})}",
            data=part1,
            use_bearer=True,
        )
        self.assertIn(st, (400, 403, 404))

        # User A uploads part 2 then part 1 and completes
        st, _, r2 = user_a.req(
            "PUT",
            f"/api/uploads/part?{urllib.parse.urlencode({'key': key, 'uploadId': upload_id, 'partNumber': 2})}",
            data=part2,
            use_bearer=True,
        )
        self.assertEqual(st, 200)
        st, _, r1 = user_a.req(
            "PUT",
            f"/api/uploads/part?{urllib.parse.urlencode({'key': key, 'uploadId': upload_id, 'partNumber': 1})}",
            data=part1,
            use_bearer=True,
        )
        self.assertEqual(st, 200)

        st, _, comp_raw = user_a.req(
            "POST",
            "/api/uploads/complete",
            data=json.dumps({"key": key, "uploadId": upload_id, "parts": [json.loads(r2), json.loads(r1)]}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            use_bearer=True,
        )
        self.assertEqual(st, 200)
        comp = json.loads(comp_raw.decode("utf-8"))
        stream_path = comp["streamPath"]

        # Signed stream URL works without cookies (for AVPlayer!) + Range 206 + HEAD + 416
        anon = MultiUserVaultClient(self.base_url)
        st, hdrs, _ = anon.req("HEAD", stream_path)
        self.assertEqual(st, 200)
        self.assertEqual(hdrs.get("Accept-Ranges"), "bytes")

        st, _, full_data = anon.req("GET", stream_path)
        self.assertEqual(st, 200)
        self.assertEqual(hashlib.sha256(full_data).hexdigest(), expected_sha)

        st, hdrs, slice_data = anon.req("GET", stream_path, headers={"Range": "bytes=100-599"})
        self.assertEqual(st, 206)
        self.assertEqual(slice_data, payload[100:600])

        st, _, _ = anon.req("GET", stream_path, headers={"Range": "bytes=99999999-"})
        self.assertEqual(st, 416)

        # Unsigned stream access by User B is rejected (401)
        plain_stream = f"/stream/{urllib.parse.quote(key, safe='')}"
        st, _, _ = user_b.req("GET", plain_stream, use_bearer=True)
        self.assertEqual(st, 401)

        # User B's list is empty and User B cannot delete User A's video
        st, _, b_list_raw = user_b.req("GET", "/api/videos", use_bearer=True)
        self.assertEqual(st, 200)
        self.assertEqual(json.loads(b_list_raw.decode("utf-8"))["videos"], [])

        st, _, _ = user_b.req("DELETE", f"/api/videos/{urllib.parse.quote(key, safe='')}", use_bearer=True)
        self.assertEqual(st, 403)

        # Global cap enforcement: User A has 900 KiB used.
        # User B uploads 1.5 MiB -> succeeds (total 2.4 MiB <= 3 MiB global cap).
        st, _, _ = user_b.req(
            "PUT",
            "/api/uploads/simple",
            data=b"v" * (1500 * 1024),
            headers={"Content-Type": "video/mp4", "X-Video-Filename": "b1.mp4"},
            use_bearer=True,
        )
        self.assertEqual(st, 200)

        # Now only ~672 KiB remains globally -> User A reserving 900 KiB fails with 507 Insufficient Storage
        st, _, _ = user_a.req(
            "POST",
            "/api/uploads/init",
            data=json.dumps({"filename": "overglobal.mp4", "contentType": "video/mp4", "size": 900 * 1024}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            use_bearer=True,
        )
        self.assertEqual(st, 507)

        # User A deletes own video -> quota resets to 0
        st, _, _ = user_a.req("DELETE", f"/api/videos/{urllib.parse.quote(key, safe='')}", use_bearer=True)
        self.assertEqual(st, 200)
        st, _, q_after = user_a.req("GET", "/api/quota", use_bearer=True)
        self.assertEqual(json.loads(q_after.decode("utf-8"))["usedBytes"], 0)

        # User A initiates and aborts an upload -> reservation immediately returns to 0
        st, _, abort_init_raw = user_a.req(
            "POST",
            "/api/uploads/init",
            data=json.dumps({"filename": "cancel.mp4", "contentType": "video/mp4", "size": 500 * 1024}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            use_bearer=True,
        )
        self.assertEqual(st, 200)
        abort_init = json.loads(abort_init_raw.decode("utf-8"))
        st, _, q_res_raw = user_a.req("GET", "/api/quota", use_bearer=True)
        self.assertEqual(json.loads(q_res_raw.decode("utf-8"))["reservedBytes"], 500 * 1024)
        st, _, _ = user_a.req(
            "DELETE",
            f"/api/uploads/abort?{urllib.parse.urlencode({'key': abort_init['key'], 'uploadId': abort_init['uploadId']})}",
            use_bearer=True,
        )
        self.assertEqual(st, 200)
        st, _, q_aborted_raw = user_a.req("GET", "/api/quota", use_bearer=True)
        self.assertEqual(json.loads(q_aborted_raw.decode("utf-8"))["reservedBytes"], 0)

    def test_multimegabyte_streaming_and_expired_cleanup(self) -> None:
        tmp_dir = Path(tempfile.mkdtemp(prefix="pinevault-stream-"))
        srv = vault_dev_server.create_vault_server(
            host="127.0.0.1",
            port=0,
            storage_dir=tmp_dir,
            default_user_quota_bytes=10 * 1024 * 1024,
            global_quota_bytes=20 * 1024 * 1024,
            chunk_size_bytes=1024 * 1024,
            allow_dev_otp_preview=True,
            quiet=True,
        )
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"
            client = MultiUserVaultClient(base)
            client.login_otp("streamtest@gmail.com", "Stream Tester")

            # 2.3 MiB file across 3 parts -> exercises >1 MiB streaming loops in part, assembly, and HTTP Range.
            payload = os.urandom(2 * 1024 * 1024 + 321_000)
            expected_sha = hashlib.sha256(payload).hexdigest()
            st, _, init_raw = client.req(
                "POST",
                "/api/uploads/init",
                data=json.dumps({"filename": "stream.mp4", "contentType": "video/mp4", "size": len(payload)}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                use_bearer=True,
            )
            self.assertEqual(st, 200)
            init_obj = json.loads(init_raw.decode("utf-8"))

            parts = []
            part_size = 900 * 1024
            for idx, offset in enumerate(range(0, len(payload), part_size), start=1):
                chunk = payload[offset : offset + part_size]
                q = urllib.parse.urlencode({"key": init_obj["key"], "uploadId": init_obj["uploadId"], "partNumber": idx})
                pst, _, praw = client.req("PUT", f"/api/uploads/part?{q}", data=chunk, use_bearer=True)
                self.assertEqual(pst, 200)
                parts.append(json.loads(praw.decode("utf-8")))

            cst, _, craw = client.req(
                "POST",
                "/api/uploads/complete",
                data=json.dumps({"key": init_obj["key"], "uploadId": init_obj["uploadId"], "parts": parts}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                use_bearer=True,
            )
            self.assertEqual(cst, 200)
            stream_path = json.loads(craw.decode("utf-8"))["streamPath"]

            fst, _, full_bytes = client.req("GET", stream_path)
            self.assertEqual(fst, 200)
            self.assertEqual(hashlib.sha256(full_bytes).hexdigest(), expected_sha)

            rst, _, mid_slice = client.req("GET", stream_path, headers={"Range": "bytes=1048570-1548575"})
            self.assertEqual(rst, 206)
            self.assertEqual(mid_slice, payload[1048570:1548576])

            # Test expired reservation cleanup removes staging folders cleanly.
            st2, _, init2_raw = client.req(
                "POST",
                "/api/uploads/init",
                data=json.dumps({"filename": "stale.mp4", "contentType": "video/mp4", "size": 256 * 1024}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                use_bearer=True,
            )
            self.assertEqual(st2, 200)
            stale_id = json.loads(init2_raw.decode("utf-8"))["uploadId"]
            self.assertTrue((tmp_dir / "staging" / stale_id).is_dir())
            with srv.store.lock:
                srv.store.conn.execute(
                    "UPDATE upload_reservations SET expires_at = '2020-01-01T00:00:00+00:00' WHERE upload_id = ?",
                    (stale_id,),
                )
                srv.store.conn.commit()
            cleaned = srv.store.cleanup_expired_staging()
            self.assertEqual(cleaned, 1)
            self.assertFalse((tmp_dir / "staging" / stale_id).exists())
        finally:
            srv.shutdown()
            srv.store.close()
            srv.server_close()
            shutil.rmtree(tmp_dir, ignore_errors=True)

    def test_reverse_proxy_https_cookies_and_prod_otp_safety(self) -> None:
        tmp_dir = Path(tempfile.mkdtemp(prefix="pinevault-proxy-"))
        srv = vault_dev_server.create_vault_server(
            host="127.0.0.1",
            port=0,
            storage_dir=tmp_dir,
            allow_dev_otp_preview=False,
            resend_api_key="",
            google_enabled=True,
            google_exchange_fn=lambda code: {
                "sub": "sub-https-1",
                "email": "proxyuser@gmail.com",
                "email_verified": True,
                "name": "Proxy User",
            },
            quiet=True,
        )
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        try:
            base = f"http://127.0.0.1:{srv.server_address[1]}"
            client = MultiUserVaultClient(base)

            # In production mode without RESEND_API_KEY, OTP request returns 503 and never exposes devOtpPreview.
            st, _, raw = client.req(
                "POST",
                "/api/auth/otp/request",
                data=json.dumps({"email": "proxyuser@gmail.com"}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(st, 503)
            self.assertNotIn("devOtpPreview", raw.decode("utf-8"))

            # Behind Caddy HTTPS proxy headers, Google start & callback use https:// and Secure cookies.
            proxy_hdrs = {
                "X-Forwarded-Proto": "https",
                "X-Forwarded-Host": "vault.example.com",
            }
            st, hdrs, _ = client.req("GET", "/api/auth/google/start?client=web", headers=proxy_hdrs)
            self.assertEqual(st, 302)
            google_query = urllib.parse.parse_qs(urllib.parse.urlparse(hdrs["Location"]).query)
            self.assertEqual(google_query["redirect_uri"][0], "https://vault.example.com/api/auth/google/callback")
            state = google_query["state"][0]

            st, hdrs, _ = client.req(
                "GET",
                f"/api/auth/google/callback?code=ok&state={urllib.parse.quote(state)}",
                headers=proxy_hdrs,
            )
            self.assertEqual(st, 302)
            self.assertEqual(hdrs["Location"], "https://vault.example.com/")
            set_cookie = hdrs.get("Set-Cookie", "")
            self.assertIn("HttpOnly", set_cookie)
            self.assertIn("SameSite=Lax", set_cookie)
            self.assertIn("Secure", set_cookie)
        finally:
            srv.shutdown()
            srv.store.close()
            srv.server_close()
            shutil.rmtree(tmp_dir, ignore_errors=True)


class VaultStaticAndSwiftIntegrationTests(unittest.TestCase):
    def test_vault_worker_js_balanced_delimiters_and_prod_safety(self) -> None:
        js_files = list((REPO_ROOT / "vault-worker" / "src").glob("*.js"))
        self.assertEqual(len(js_files), 5)
        for path in js_files:
            scan_js_delimiters(path)

        wrangler = (REPO_ROOT / "vault-worker" / "wrangler.toml").read_text(encoding="utf-8")
        self.assertIn('DEFAULT_USER_QUOTA_GB = "10"', wrangler)
        self.assertIn("d1_databases", wrangler)
        self.assertNotIn("ALLOW_DEV_OTP_PREVIEW", wrangler)

    def test_upgraded_ios_files_and_workflows_exist(self) -> None:
        expected_ios = [
            "ios/PineShield/AppConfig.swift",
            "ios/PineShield/ContentView.swift",
            "ios/PineShield/DNSView.swift",
            "ios/PineShield/VaultService.swift",
            "ios/PineShield/VaultView.swift",
            "ios/PineShield/HardwareVideoPlayerView.swift",
            "ios/PineShield/OfflineVideoStore.swift",
            "ios/PineShield/VaultPlaybackManager.swift",
            "ios/PineShield/YouTubeService.swift",
            "ios/PineShield/YouTubeStreamExtractor.swift",
            "ios/PineShield/YouTubeEmbedPlayerView.swift",
            "ios/PineShield/YouTubeWebBrowserView.swift",
            "ios/PineShield/YouTubeWatchView.swift",
            "ios/PineShield/YouTubeLiteView.swift",
            "ios/PineShield/YouTubeSharedWebScripts.swift",
            "ios/PineShield/UnifiedAppView.swift",
            "ios/PineShield/UnifiedSettingsView.swift",
            "ios/PinePlayLite/PinePlayLiteApp.swift",
        ]
        for rel in expected_ios:
            path = REPO_ROOT / rel
            self.assertTrue(path.is_file(), msg=f"Missing Swift file: {rel}")

        # Every Swift file across ios/ must avoid invalid `\$` string escapes.
        swift_files = list((REPO_ROOT / "ios").rglob("*.swift"))
        self.assertGreaterEqual(len(swift_files), 21)
        for swift_path in swift_files:
            self.assertNotIn(r"\$", swift_path.read_text(encoding="utf-8"), msg=f"Invalid Swift escape in {swift_path}")

        app_cfg = (REPO_ROOT / "ios" / "PineShield" / "AppConfig.swift").read_text(encoding="utf-8")
        self.assertIn("DEFAULT_VAULT_SERVER_URL", app_cfg)
        self.assertIn("googlegmail://", app_cfg)
        self.assertIn("pineshield-adguard.mobileconfig", app_cfg)

        vault_svc = (REPO_ROOT / "ios" / "PineShield" / "VaultService.swift").read_text(encoding="utf-8")
        for sym in (
            "ASWebAuthenticationSession",
            "KeychainTokenStore",
            "CloudGoogleAccount",
            "syncWithCloud",
            "addGoogleAccount",
            "clearTransientError",
        ):
            self.assertIn(sym, vault_svc)

        vault_view = (REPO_ROOT / "ios" / "PineShield" / "VaultView.swift").read_text(encoding="utf-8")
        for sym in ("AccountSetupSheet", "PineAssistantSheet", "Đồng bộ ngay", "Xóa tài khoản & dữ liệu"):
            self.assertIn(sym, vault_view)

        playback_mgr = (REPO_ROOT / "ios" / "PineShield" / "VaultPlaybackManager.swift").read_text(encoding="utf-8")
        for sym in (
            "MPNowPlayingInfoCenter",
            "MPRemoteCommandCenter",
            "AVAudioSession",
            "playImmediately(atRate:",
            "activeYouTubeController",
            "activeYouTubeWebController",
        ):
            self.assertIn(sym, playback_mgr)

        yt_web = (REPO_ROOT / "ios" / "PineShield" / "YouTubeWebBrowserView.swift").read_text(encoding="utf-8")
        for sym in (
            "WKWebsiteDataStore.default()",
            "mobileSafariUserAgent",
            "UIRefreshControl",
            "reloadCurrentPage",
            "handleHomeTabRetapped",
            "/shorts",
            "allowsPictureInPictureMediaPlayback = true",
            "webkitSetPresentationMode",
            "createWebViewWith",
            "signOutYouTubeWeb",
            "__pineYTWebInstalled",
            "ytm-mealbar-promo-renderer",
            "YouTubeSharedWebScripts",
            "webViewWebContentProcessDidTerminate",
            "routeChangeNotification",
            "setPlaybackRate",
            "setSleepAtEndOfVideo",
            "resumeLastWatch",
            "preferVietnameseYouTube",
        ):
            self.assertIn(sym, yt_web)

        offline_store = (REPO_ROOT / "ios" / "PineShield" / "OfflineVideoStore.swift").read_text(encoding="utf-8")
        self.assertIn("OfflineVideos", offline_store)
        self.assertIn("SHA256", offline_store)

        yt_svc = (REPO_ROOT / "ios" / "PineShield" / "YouTubeService.swift").read_text(encoding="utf-8")
        for sym in (
            "YouTubePlaylist",
            "watchQueue",
            "YouTubeAtomFeedParser",
            "feeds/videos.xml",
            "YouTubeFeedCategory",
            "loadHomeFeed",
            "mostPopular",
            "subscribedChannels",
            "media:description",
            "fetchChannelAvatars",
            "recentSearches",
            "ytInitialData",
            "suggestedSearchKeywords",
        ):
            self.assertIn(sym, yt_svc)

        yt_extractor = (REPO_ROOT / "ios" / "PineShield" / "YouTubeStreamExtractor.swift").read_text(encoding="utf-8")
        for sym in ("youtubei/v1/player", "hlsManifestUrl", "YouTubeStreamExtractor", "pipedapi"):
            self.assertIn(sym, yt_extractor)

        yt_embed = (REPO_ROOT / "ios" / "PineShield" / "YouTubeEmbedPlayerView.swift").read_text(encoding="utf-8")
        for sym in (
            "AVPictureInPictureController",
            "canStartPictureInPictureAutomaticallyFromInline",
            "YouTubeNativeAVPlayerView",
            "YouTubePlayerSurface",
            "iframe_api",
            "iframePiPBridgeScript",
            "webkitSetPresentationMode",
            "pineYT:togglePiP",
            "WeakScriptMessageHandler",
            "controls: 0",
            "iv_load_policy: 3",
            "fs: 0",
            "disablekb: 1",
            "modestbranding: 1",
            "isCompilingRules",
            "onError",
            "MPNowPlayingInfoCenter",
            "YouTubeSharedWebScripts.backgroundAudioUnblockJS",
            "YouTubeSharedWebScripts.loadAdBlockRuleList",
            "let controller: YouTubePlayerController",
        ):
            self.assertIn(sym, yt_embed)

        shared_scripts = (REPO_ROOT / "ios" / "PineShield" / "YouTubeSharedWebScripts.swift").read_text(encoding="utf-8")
        for sym in (
            "visibilityState",
            "visibilitychange",
            "webkitvisibilitychange",
            "pagehide",
        ):
            self.assertIn(sym, shared_scripts)

        yt_watch = (REPO_ROOT / "ios" / "PineShield" / "YouTubeWatchView.swift").read_text(encoding="utf-8")
        for sym in (
            "YouTubeWatchOverlay",
            "YouTubePlayerSurface",
            "unifiedPlayerControls",
            "isDescriptionExpanded",
            "VideoDetailsSheet",
            "showControls",
            "reloadCurrentVideo",
            '"Thích"',
            '"Lưu"',
            '"Xem sau"',
            '"Hẹn tắt"',
            '"Tốc độ"',
        ):
            self.assertIn(sym, yt_watch)
        self.assertNotIn("Tắt màn hình YouTube sẽ tự tạm dừng", yt_watch)
        self.assertNotIn("youtube-nocookie.com", yt_watch)

        self.assertFalse((REPO_ROOT / "ios" / "PineShield" / "TikTokTabView.swift").exists())

        unified_view = (REPO_ROOT / "ios" / "PineShield" / "UnifiedAppView.swift").read_text(encoding="utf-8")
        for sym in (
            "UnifiedAppRootView",
            "UnifiedLibraryView",
            "YouTubeWatchOverlay",
            "preferredColorScheme(.dark)",
            "FloatingGlassDock",
            "PineTheme.youtubeSpring",
            "PineHaptics.light()",
            '"Trang chủ"',
            '"Shorts"',
            '"Thư viện"',
            '"Cài đặt"',
        ):
            self.assertIn(sym, unified_view)
        self.assertNotIn("Lướt dọc 0% Quảng Cáo", unified_view)
        self.assertNotIn("giải mã phần cứng AVPlayer", unified_view)

        settings_view = (REPO_ROOT / "ios" / "PineShield" / "UnifiedSettingsView.swift").read_text(encoding="utf-8")
        for sym in (
            "UnifiedSettingsView",
            "Chặn quảng cáo",
            "Bật chặn quảng cáo",
            "Dùng bộ lọc dự phòng (Mullvad)",
            "Dọn bộ nhớ đệm",
            "Kiểm tra cập nhật",
            "Tùy chọn nâng cao",
            "DisclosureGroup",
            "adguardDNSProfileURL",
            "githubReleasesPageURL",
        ):
            self.assertIn(sym, settings_view)
        for forbidden in (
            "Phạm vi chính thống",
            "Bật lọc DNS tích hợp",
            "permission denied",
            "Bộ rule v",
            "Nhật ký truy vấn DNS",
        ):
            self.assertNotIn(forbidden, settings_view)

        for plist_rel in ("ios/PineShield/Info.plist", "ios/PinePlayLite/Info.plist"):
            info_plist = plistlib.loads((REPO_ROOT / plist_rel).read_bytes())
            self.assertIn("UILaunchScreen", info_plist, msg=f"Missing UILaunchScreen in {plist_rel}")
            self.assertIn("audio", info_plist.get("UIBackgroundModes", []))
            self.assertIn("googlegmail", info_plist.get("LSApplicationQueriesSchemes", []))
            url_schemes = [
                scheme
                for entry in info_plist.get("CFBundleURLTypes", [])
                for scheme in entry.get("CFBundleURLSchemes", [])
            ]
            self.assertIn("pineshield", url_schemes)

        project_yml = (REPO_ROOT / "ios" / "project.yml").read_text(encoding="utf-8")
        self.assertIn("PinePlayLite:", project_yml)
        self.assertIn("com.pineshield.lite", project_yml)
        self.assertIn("PINESHIELD_TUNNEL", project_yml)
        self.assertIn("INFOPLIST_FILE:", project_yml)
        self.assertNotIn("\n    info:\n", project_yml)
        self.assertIn("excludes:", project_yml)

        ios_workflow = (REPO_ROOT / ".github" / "workflows" / "ios-build.yml").read_text(encoding="utf-8")
        self.assertIn("PinePlay-Lite-unsigned-BrotherIcon.ipa", ios_workflow)
        self.assertIn("ASC_KEY_ID", ios_workflow)
        self.assertIn("xcrun altool", ios_workflow)
        self.assertIn("Verify built IPA Info.plist payloads", ios_workflow)
        self.assertIn("googlegmail", ios_workflow)

        scan_js_delimiters(REPO_ROOT / "docs" / "app.js")

        deploy_vault = (REPO_ROOT / ".github" / "workflows" / "deploy-vault.yml").read_text(encoding="utf-8")
        self.assertIn("d1 migrations apply", deploy_vault)

    def test_vps_docker_deployment_bundle_exists(self) -> None:
        expected_files = [
            "Dockerfile",
            ".dockerignore",
            "deploy/vps/Caddyfile",
            "deploy/vps/docker-compose.yml",
            "deploy/vps/env.example",
            "deploy/vps/install.sh",
        ]
        for rel in expected_files:
            self.assertTrue((REPO_ROOT / rel).is_file(), msg=f"Missing VPS file: {rel}")

        dockerfile = (REPO_ROOT / "Dockerfile").read_text(encoding="utf-8")
        self.assertIn("ALLOW_DEV_OTP_PREVIEW=false", dockerfile)
        self.assertIn("scripts/vault_dev_server.py", dockerfile)

        caddyfile = (REPO_ROOT / "deploy" / "vps" / "Caddyfile").read_text(encoding="utf-8")
        self.assertIn("flush_interval -1", caddyfile)
        self.assertIn("reverse_proxy pinevault:8090", caddyfile)

        compose = (REPO_ROOT / "deploy" / "vps" / "docker-compose.yml").read_text(encoding="utf-8")
        self.assertIn("pinevault_data:/data", compose)
        self.assertIn("caddy:2-alpine", compose)

    def test_bridge_d1_only_architecture_and_schema(self) -> None:
        for rel in (
            "bridge/schema.sql",
            "bridge/worker.js",
            "bridge/wrangler.toml",
            "bridge/README.md",
        ):
            self.assertTrue((REPO_ROOT / rel).is_file(), msg=f"Missing bridge file: {rel}")

        # Verify schema executes and supports users, hashed sessions, D1 sync items, and legacy app_config.
        schema_sql = (REPO_ROOT / "bridge" / "schema.sql").read_text(encoding="utf-8")
        mem = sqlite3.connect(":memory:")
        mem.execute("PRAGMA foreign_keys = ON")
        mem.executescript(schema_sql)
        mem.execute(
            "INSERT INTO users (id, google_sub, email, name, picture, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
            ("u_1", "sub_1", "creator@gmail.com", "Creator", "", "2026-12-18T10:00:00Z", "2026-12-18T10:00:00Z"),
        )
        mem.execute(
            "INSERT INTO sessions (token_hash, user_id, device_name, created_at, expires_at, last_seen_at) VALUES (?, ?, ?, ?, ?, ?)",
            ("sha256_hash_only", "u_1", "Win11", "2026-12-18T10:00:00Z", "2027-03-18T10:00:00Z", "2026-12-18T10:00:00Z"),
        )
        mem.execute(
            "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) "
            "VALUES (?, ?, ?, ?, ?, ?) "
            "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET "
            "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted "
            "WHERE excluded.updated_at > user_sync_items.updated_at",
            ("u_1", "ideas", "idea-1", '{"note":"first"}', "2026-12-18T10:00:00Z", 0),
        )
        mem.execute(
            "INSERT INTO user_sync_items (user_id, collection, item_id, payload_json, updated_at, deleted) "
            "VALUES (?, ?, ?, ?, ?, ?) "
            "ON CONFLICT(user_id, collection, item_id) DO UPDATE SET "
            "payload_json = excluded.payload_json, updated_at = excluded.updated_at, deleted = excluded.deleted "
            "WHERE excluded.updated_at > user_sync_items.updated_at",
            ("u_1", "ideas", "idea-1", '{"note":"stale"}', "2026-12-18T09:59:00Z", 0),
        )
        row = mem.execute(
            "SELECT payload_json, updated_at FROM user_sync_items WHERE user_id = 'u_1' AND collection = 'ideas' AND item_id = 'idea-1'"
        ).fetchone()
        self.assertEqual(row, ('{"note":"first"}', "2026-12-18T10:00:00Z"))
        mem.close()

        worker_path = REPO_ROOT / "bridge" / "worker.js"
        scan_js_delimiters(worker_path)
        scan_js_delimiters(REPO_ROOT / "bridge" / "worker.test.mjs")
        worker_js = worker_path.read_text(encoding="utf-8")
        for sym in (
            "/health",
            "/config",
            "/auth/google",
            "/me",
            "/auth/logout",
            "/account",
            "/sync",
            "/ai/gemini",
            "cloud-google",
            "Cache-Control",
            "no-store",
            "OPTIONS",
            "GOOGLE_CLIENT_IDS",
            "GEMINI_API_KEY",
            "user_sync_items",
        ):
            self.assertIn(sym, worker_js)
        self.assertIn("/auth/google/exchange", worker_js)
        self.assertIn("GOOGLE_DESKTOP_CLIENT_SECRET", worker_js)
        self.assertIn("rate_limited", worker_js)
        self.assertNotIn("ADMIN_TOKEN", worker_js)

        wrangler = (REPO_ROOT / "bridge" / "wrangler.toml").read_text(encoding="utf-8")
        self.assertIn('name = "pineplay-bridge"', wrangler)
        self.assertIn('database_name = "pineplay-bridge-db"', wrangler)
        self.assertIn('database_id = "DAN_DATABASE_ID_VAO_DAY"', wrangler)
        self.assertNotIn("r2_buckets", wrangler)
        self.assertNotIn("account_id", wrangler)

        gitignore = (REPO_ROOT / ".gitignore").read_text(encoding="utf-8")
        for pat in ("bridge/.dev.vars", "scripts/pinevault.local.ps1", "*.local.ps1", ".env"):
            self.assertIn(pat, gitignore)

    def test_windows_launcher_and_ios_bridge_integration(self) -> None:
        ps1_path = REPO_ROOT / "scripts" / "start_pinevault.ps1"
        bat_path = REPO_ROOT / "scripts" / "start_pinevault.bat"
        self.assertTrue(ps1_path.is_file())
        self.assertTrue(bat_path.is_file())

        ps1 = ps1_path.read_text(encoding="utf-8")
        for sym in (
            "PINEPLAY_BRIDGE_URL",
            "PINEPLAY_ADMIN_TOKEN",
            "winget install --id Cloudflare.cloudflared",
            "vault_dev_server.py",
            r"https://(?!api\.)[a-z0-9-]+\.trycloudflare\.com",
            "try {",
            "finally {",
        ):
            self.assertIn(sym, ps1)

        bat = bat_path.read_text(encoding="utf-8")
        self.assertIn("start_pinevault.ps1", bat)

        app_cfg = (REPO_ROOT / "ios" / "PineShield" / "AppConfig.swift").read_text(encoding="utf-8")
        self.assertIn(
            'static let BRIDGE_CONFIG_URL = "https://pineplay-bridge.minhduonggold168.workers.dev/config"',
            app_cfg,
        )
        self.assertIn(
            'static let BRIDGE_BASE_URL = "https://pineplay-bridge.minhduonggold168.workers.dev"',
            app_cfg,
        )
        self.assertIn("bridgeConfigURL", app_cfg)

        proj_yml = (REPO_ROOT / "ios" / "project.yml").read_text(encoding="utf-8")
        self.assertIn('MARKETING_VERSION: "1.3.0"', proj_yml)
        self.assertIn('CURRENT_PROJECT_VERSION: "24"', proj_yml)

        lite_plist = (REPO_ROOT / "ios" / "PinePlayLite" / "Info.plist").read_text(encoding="utf-8")
        for key in ("UIApplicationSceneManifest", "UILaunchScreen", "UIImageRespectsSafeAreaInsets"):
            self.assertIn(key, lite_plist)

        vault_svc = (REPO_ROOT / "ios" / "PineShield" / "VaultService.swift").read_text(encoding="utf-8")
        for sym in (
            "CloudGoogleAccount",
            "KeychainTokenStore",
            "addGoogleAccount",
            "syncWithCloud",
            "checkForAppUpdate",
            "refreshBridgeConfig",
        ):
            self.assertIn(sym, vault_svc)

        vault_view = (REPO_ROOT / "ios" / "PineShield" / "VaultView.swift").read_text(encoding="utf-8")
        for sym in (
            "PineAssistantSheet",
            "Tài khoản Google",
            "Đồng bộ ngay",
            "Xóa tài khoản & dữ liệu",
        ):
            self.assertIn(sym, vault_view)

        settings_view = (REPO_ROOT / "ios" / "PineShield" / "UnifiedSettingsView.swift").read_text(encoding="utf-8")
        for sym in (
            "initialExpandAdvanced",
            "Tùy chọn nâng cao",
            "Dọn bộ nhớ đệm",
            "Kiểm tra cập nhật",
            "Tài khoản YouTube (xem trực tiếp)",
            "Đổi kênh / Đăng nhập lại",
            "Đăng xuất YouTube",
            "Ngôn ngữ YouTube",
            "PineCloudSyncSettingsView",
        ):
            self.assertIn(sym, settings_view)

        self.assertTrue((REPO_ROOT / "docs" / ".nojekyll").is_file())
        docs_html = (REPO_ROOT / "docs" / "index.html").read_text(encoding="utf-8")
        for sym in (
            "apple-mobile-web-app-capable",
            "apple-mobile-web-app-status-bar-style",
            "theme-color",
            "PinePlay-Lite-unsigned.ipa",
            "PinePlay-PC-Setup.exe",
            "PinePlay-PC-Portable.exe",
            "./profiles/pineshield-adguard.mobileconfig",
            "./profiles/pineshield-mullvad.mobileconfig",
            "vaultStatusCard",
        ):
            self.assertIn(sym, docs_html)

        docs_js = (REPO_ROOT / "docs" / "app.js").read_text(encoding="utf-8")
        self.assertIn(
            'const BRIDGE_CONFIG_URL = "https://pineplay-bridge.minhduonggold168.workers.dev/config";',
            docs_js,
        )
        self.assertIn("setupVaultStatusChecker", docs_js)

    def test_pineplay_pc_desktop_structure_syntax_and_zero_jargon(self) -> None:
        desktop_root = REPO_ROOT / "desktop"
        self.assertTrue((desktop_root / "package.json").is_file())
        self.assertTrue((desktop_root / "assets" / "icon.ico").is_file())
        self.assertTrue((desktop_root / "assets" / "icon.png").is_file())
        self.assertTrue((desktop_root / "tests" / "desktop.test.mjs").is_file())
        self.assertTrue((REPO_ROOT / ".github" / "workflows" / "build-windows.yml").is_file())

        js_files = (
            list((desktop_root / "src").rglob("*.js"))
            + list((desktop_root / "tests").rglob("*.mjs"))
            + [desktop_root / "scripts" / "run_smoke_test.mjs"]
        )
        self.assertGreaterEqual(len(js_files), 15)
        for js_file in js_files:
            scan_js_delimiters(js_file)

        pkg = json.loads((desktop_root / "package.json").read_text(encoding="utf-8"))
        self.assertEqual(pkg["version"], "1.0.4")
        self.assertTrue(pkg["build"]["nsis"]["oneClick"])
        self.assertFalse(pkg["build"]["nsis"]["perMachine"])
        self.assertFalse(pkg["build"]["nsis"]["allowToChangeInstallationDirectory"])
        self.assertFalse(pkg["build"]["nsis"]["deleteAppDataOnUninstall"])
        self.assertFalse(pkg["build"]["nsis"]["differentialPackage"])
        self.assertFalse(pkg["build"]["win"]["verifyUpdateCodeSignature"])
        self.assertIn("electron-updater", pkg["dependencies"])
        app_cfg_js = (desktop_root / "src" / "config" / "app-config.js").read_text(encoding="utf-8")
        self.assertIn("741435256696-0mjedr8usr00cfjrf97ee87t3le3llrs.apps.googleusercontent.com", app_cfg_js)

        forbidden_patterns = [
            re.compile(r"\belectron\b", re.IGNORECASE),
            re.compile(r"\bchromium\b", re.IGNORECASE),
            re.compile(r"\bwebcontentsview\b", re.IGNORECASE),
            re.compile(r"\bpartition\b", re.IGNORECASE),
            re.compile(r"\bcookies?\b", re.IGNORECASE),
            re.compile(r"\bhash\s*rule\b", re.IGNORECASE),
            re.compile(r"\bcloudflared\b", re.IGNORECASE),
            re.compile(r"\btrycloudflare\b", re.IGNORECASE),
            re.compile(r"\bnetworkextension\b", re.IGNORECASE),
            re.compile(r"\bpacket\s*tunnel\b", re.IGNORECASE),
            re.compile(r"\bapi\b", re.IGNORECASE),
            re.compile(r"\ballowlist\b", re.IGNORECASE),
            re.compile(r"\bsafestorage\b", re.IGNORECASE),
        ]
        renderer_files = list((desktop_root / "src" / "renderer").rglob("*"))
        self.assertGreaterEqual(len(renderer_files), 4)
        for ui_file in renderer_files:
            if not ui_file.is_file():
                continue
            text = ui_file.read_text(encoding="utf-8")
            for pat in forbidden_patterns:
                self.assertIsNone(
                    pat.search(text),
                    msg=f"Forbidden technical term ({pat.pattern}) found in {ui_file.name}",
                )


    def test_youtube_account_label_never_matches_subscribe_button(self) -> None:
        yt_web = (REPO_ROOT / "ios" / "PineShield" / "YouTubeWebBrowserView.swift").read_text(encoding="utf-8")
        self.assertNotIn('button[aria-label*="@"]', yt_web)
        self.assertNotIn('a[aria-label*="@"]', yt_web)
        self.assertNotIn('img[alt*="Avatar"]', yt_web)
        self.assertIn("activeAccountHeaderRenderer", yt_web)
        self.assertIn("ytm-active-account-header-renderer", yt_web)
        self.assertIn("ytm-subscribe-button-renderer", yt_web)
        self.assertIn("sanitizeAccountCandidate", yt_web)

        # Mirror the Swift/JS sanitizer rule to verify bad Subscribe/Đăng ký labels are rejected.
        def sanitize(raw: str) -> str:
            cleaned = raw.replace("\u00a0", " ").replace("\n", " ").strip()
            if not cleaned or len(cleaned) > 80:
                return ""
            low = cleaned.lower()
            bad_prefixes = (
                "subscribe", "unsubscribe", "subscribed",
                "đăng ký", "đã đăng ký", "hủy đăng ký",
                "theo dõi", "đang theo dõi", "bỏ theo dõi",
            )
            if any(low.startswith(p) for p in bad_prefixes):
                return ""
            if "subscribe to " in low or "đăng ký kênh " in low:
                return ""
            return cleaned

        for bad in ("Subscribe to @qlee019.", "Đăng ký @abc", "Theo dõi kênh", "Unsubscribe"):
            self.assertEqual(sanitize(bad), "", msg=f"Should reject {bad!r}")
        self.assertEqual(sanitize("Transcend"), "Transcend")
        self.assertEqual(sanitize("@Transcend168"), "@Transcend168")

    def test_ios_clear_cache_never_deletes_cookies(self) -> None:
        vault_svc = (REPO_ROOT / "ios" / "PineShield" / "VaultService.swift").read_text(encoding="utf-8")
        start = vault_svc.index("func clearCache(")
        end = vault_svc.index("\n    // MARK: - Internal Helpers", start)
        clear_fn = vault_svc[start:end]
        self.assertIn("WKWebsiteDataTypeDiskCache", clear_fn)
        self.assertIn("WKWebsiteDataTypeMemoryCache", clear_fn)
        self.assertIn("WKWebsiteDataTypeFetchCache", clear_fn)
        self.assertNotIn("WKWebsiteDataTypeCookies", clear_fn)
        self.assertNotIn("allWebsiteDataTypes", clear_fn)

    def test_shorts_url_matching_boundary_and_refresh_guard(self) -> None:
        yt_web = (REPO_ROOT / "ios" / "PineShield" / "YouTubeWebBrowserView.swift").read_text(encoding="utf-8")
        self.assertIn('path == "/shorts" || path.hasPrefix("/shorts/")', yt_web)
        self.assertIn("scrollView.bounces = false", yt_web)
        self.assertIn("scrollView.alwaysBounceVertical = false", yt_web)
        self.assertIn("fromPullToRefresh && Self.isShortsURL(liveURL)", yt_web)
        self.assertIn("endRefreshing()", yt_web)
        self.assertIn("8_000_000_000", yt_web)
        self.assertIn("didFinish", yt_web)
        self.assertIn("didFail", yt_web)
        self.assertIn("didFailProvisionalNavigation", yt_web)

        def is_shorts_path(path: str) -> bool:
            low = path.lower()
            return low == "/shorts" or low.startswith("/shorts/")

        self.assertTrue(is_shorts_path("/shorts"))
        self.assertTrue(is_shorts_path("/shorts/"))
        self.assertTrue(is_shorts_path("/shorts/abc123"))
        self.assertFalse(is_shorts_path("/shortstop"))
        self.assertFalse(is_shorts_path("/watch"))
        self.assertFalse(is_shorts_path("/"))

    def test_ios_skip_ad_selector_strict_and_ready_state_guard(self) -> None:
        yt_web = (REPO_ROOT / "ios" / "PineShield" / "YouTubeWebBrowserView.swift").read_text(encoding="utf-8")
        self.assertNotIn('button[class*="skip"]', yt_web)
        self.assertIn(".ytp-ad-skip-button", yt_web)
        self.assertIn(".ytp-ad-skip-button-modern", yt_web)
        self.assertIn(".ytp-skip-ad-button", yt_web)
        self.assertIn("v.readyState >= 2", yt_web)
        self.assertIn("v.currentTime = Math.max(0, v.duration - 0.12)", yt_web)

        shared = (REPO_ROOT / "ios" / "PineShield" / "YouTubeSharedWebScripts.swift").read_text(encoding="utf-8")
        embed = (REPO_ROOT / "ios" / "PineShield" / "YouTubeEmbedPlayerView.swift").read_text(encoding="utf-8")
        self.assertIn("enum YouTubeSharedWebScripts", shared)
        self.assertIn("adBlockContentRulesJSON", shared)
        self.assertIn("backgroundAudioUnblockJS", shared)
        self.assertIn("YouTubeSharedWebScripts.loadAdBlockRuleList", embed)
        self.assertIn("YouTubeSharedWebScripts.backgroundAudioUnblockJS", embed)
        self.assertNotIn("private enum YouTubeContentRules", embed)
        self.assertNotIn("private enum YouTubeWebContentRules", yt_web)

    def test_ios_app_icon_asset_catalog_valid(self) -> None:
        import struct

        xcassets = REPO_ROOT / "ios" / "PineShield" / "Assets.xcassets"
        root_contents = xcassets / "Contents.json"
        appicon_dir = xcassets / "AppIcon.appiconset"
        appicon_contents = appicon_dir / "Contents.json"

        self.assertTrue(root_contents.is_file(), msg="Missing Assets.xcassets/Contents.json")
        self.assertTrue(appicon_contents.is_file(), msg="Missing AppIcon.appiconset/Contents.json")

        root_json = json.loads(root_contents.read_text(encoding="utf-8"))
        self.assertEqual(root_json.get("info", {}).get("author"), "xcode")

        icon_json = json.loads(appicon_contents.read_text(encoding="utf-8"))
        images = icon_json.get("images", [])
        expected_files = {
            "AppIcon-1024.png",
            "AppIcon-1024-dark.png",
            "AppIcon-1024-tinted.png",
        }
        listed_files = {img.get("filename") for img in images}
        self.assertEqual(listed_files, expected_files)

        for fname in sorted(expected_files):
            png_path = appicon_dir / fname
            self.assertTrue(png_path.is_file(), msg=f"Missing icon PNG: {fname}")
            raw = png_path.read_bytes()
            self.assertTrue(raw.startswith(b"\x89PNG\r\n\x1a\n"), msg=f"Invalid PNG signature: {fname}")
            w, h, bit_depth, color_type = struct.unpack(">IIBB", raw[16:26])
            self.assertEqual((w, h), (1024, 1024), msg=f"Icon {fname} must be 1024x1024")
            self.assertEqual(bit_depth, 8, msg=f"Icon {fname} must be 8-bit")
            self.assertEqual(color_type, 2, msg=f"Icon {fname} must be opaque RGB (no alpha)")

        proj_yml = (REPO_ROOT / "ios" / "project.yml").read_text(encoding="utf-8")
        self.assertEqual(proj_yml.count("ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon"), 2)

if __name__ == "__main__":
    unittest.main()
