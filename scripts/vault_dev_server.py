#!/usr/bin/env python3
"""[DEPRECATED - Legacy PC Vault server] SQLite + disk server for Multi-User PineVault.

PinePlay PC now uses Cloud Google Sign-In and Cloudflare D1 sync directly via
bridge/worker.js without requiring a PC-hosted storage server. Kept for legacy
VPS compatibility and automated regression tests.
"""

from __future__ import annotations

import argparse
import base64
import datetime
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import signal
import sqlite3
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http import HTTPStatus
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable

REPO_ROOT = Path(__file__).resolve().parent.parent
MIGRATION_SQL_PATH = REPO_ROOT / "vault-worker" / "migrations" / "0001_init.sql"
ALLOWED_EXTENSIONS = {".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m3u8"}
EMAIL_RE = re.compile(r"^[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}$")
SAFE_USER_KEY_RE = re.compile(r"^users/[A-Za-z0-9_-]+/[A-Za-z0-9._-]+$")
DEFAULT_USER_QUOTA_BYTES = 10 * 1024 * 1024 * 1024
DEFAULT_GLOBAL_QUOTA_BYTES = 160 * 1024 * 1024 * 1024
DEFAULT_MAX_FILE_BYTES = 10 * 1024 * 1024 * 1024
DEFAULT_CHUNK_SIZE_BYTES = 16 * 1024 * 1024
DEFAULT_MAX_ACTIVE_UPLOADS = 2
DEFAULT_RESERVATION_TTL_SECONDS = 6 * 3600
STREAM_CHUNK_SIZE = 1024 * 1024  # 1 MiB bounded I/O buffer
SESSION_COOKIE_NAME = "pinevault_session"


def _now_iso(offset_seconds: float = 0.0) -> str:
    dt = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=offset_seconds)
    return dt.isoformat()


def _b64u_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _b64u_decode(text: str) -> bytes:
    pad = "=" * ((4 - len(text) % 4) % 4)
    return base64.urlsafe_b64decode(text + pad)


def sign_jwt(payload: dict[str, Any], secret: str, ttl_seconds: int = 3600) -> str:
    now = int(time.time())
    full = dict(payload)
    full["iat"] = now
    full["exp"] = now + ttl_seconds
    header = _b64u_encode(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode("utf-8"))
    body = _b64u_encode(json.dumps(full, separators=(",", ":")).encode("utf-8"))
    signing_input = f"{header}.{body}".encode("ascii")
    sig = hmac.new(secret.encode("utf-8"), signing_input, hashlib.sha256).digest()
    return f"{header}.{body}.{_b64u_encode(sig)}"


def verify_jwt(token: str, secret: str) -> dict[str, Any] | None:
    if not token or not secret:
        return None
    parts = token.split(".")
    if len(parts) != 3:
        return None
    try:
        header_b, body_b, sig_b = parts
        expected_sig = hmac.new(
            secret.encode("utf-8"), f"{header_b}.{body_b}".encode("ascii"), hashlib.sha256
        ).digest()
        got_sig = _b64u_decode(sig_b)
        if not hmac.compare_digest(expected_sig, got_sig):
            return None
        payload = json.loads(_b64u_decode(body_b).decode("utf-8"))
        if int(payload.get("exp", 0)) <= int(time.time()):
            return None
        return payload
    except Exception:
        return None


def normalize_and_validate_email(raw: str, allowed_domains: set[str]) -> tuple[bool, str]:
    norm = str(raw or "").strip().lower()
    if not norm or len(norm) > 254 or not EMAIL_RE.match(norm):
        return False, "Địa chỉ email không hợp lệ."
    domain = norm.rsplit("@", 1)[1]
    if allowed_domains and domain not in allowed_domains:
        return False, "Hiện tại hệ thống chỉ hỗ trợ tài khoản Gmail (@gmail.com)."
    return True, norm


def _sanitize_filename(raw: str) -> str:
    base = raw.replace("\\", "/").split("/")[-1].strip()
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "_", base).lstrip("_")
    return cleaned or "video.mp4"


def _infer_content_type(ext: str, raw_ct: str) -> str:
    ct = raw_ct.split(";")[0].strip().lower()
    if ct and ct != "application/octet-stream":
        return ct
    return {
        ".mov": "video/quicktime",
        ".m4v": "video/x-m4v",
        ".webm": "video/webm",
        ".mkv": "video/x-matroska",
        ".m3u8": "application/vnd.apple.mpegurl",
    }.get(ext, "video/mp4")


def validate_video_file(filename: str, content_type: str, user_id: str) -> tuple[bool, dict[str, str]]:
    if not user_id or not re.match(r"^[A-Za-z0-9_-]+$", user_id):
        return False, {"error": "User ID không hợp lệ."}
    safe_name = _sanitize_filename(filename or "video.mp4")
    dot_idx = safe_name.rfind(".")
    ext = safe_name[dot_idx:].lower() if dot_idx >= 0 else ""
    if ext not in ALLOWED_EXTENSIONS:
        return False, {"error": "Chỉ hỗ trợ định dạng video (.mp4, .mov, .m4v, .webm, .mkv, .m3u8)."}

    ct = (content_type or "").split(";")[0].strip().lower()
    allowed_ct = (
        not ct
        or ct.startswith("video/")
        or ct in {"application/octet-stream", "application/vnd.apple.mpegurl", "application/x-mpegurl"}
    )
    if not allowed_ct:
        return False, {"error": "Loại nội dung tệp không hợp lệ cho kho video."}

    key = f"users/{user_id}/{int(time.time() * 1000)}-{secrets.token_hex(6)}{ext}"
    return True, {
        "key": key,
        "filename": safe_name,
        "contentType": _infer_content_type(ext, ct),
    }


def is_user_video_key(key: str, user_id: str) -> bool:
    if not key or not user_id:
        return False
    prefix = f"users/{user_id}/"
    if not key.startswith(prefix):
        return False
    rem = key[len(prefix) :]
    return bool(rem) and "/" not in rem and "\\" not in rem and ".." not in rem


def parse_byte_range(range_header: str, total_size: int) -> dict[str, Any] | None:
    if not range_header:
        return None
    trimmed = range_header.strip()
    if not trimmed.lower().startswith("bytes="):
        return {"invalid": True}
    spec = trimmed[6:].strip()
    if not spec or "," in spec:
        return {"invalid": True}
    match = re.match(r"^(\d*)-(\d*)$", spec)
    if not match:
        return {"invalid": True}
    start_str, end_str = match.groups()
    if (not start_str and not end_str) or total_size <= 0:
        return {"invalid": True}

    if not start_str:
        suffix = int(end_str)
        if suffix <= 0:
            return {"invalid": True}
        start = max(0, total_size - suffix)
        end = total_size - 1
    else:
        start = int(start_str)
        end = int(end_str) if end_str else total_size - 1
        if start < 0 or start >= total_size or end < start:
            return {"invalid": True}
        if end >= total_size:
            end = total_size - 1

    return {"invalid": False, "offset": start, "length": end - start + 1, "start": start, "end": end}


def send_otp_email_resend(*, email: str, code: str, api_key: str, email_from: str) -> tuple[bool, str]:
    payload = json.dumps(
        {
            "from": email_from,
            "to": [email],
            "subject": f"Mã xác thực PineVault của bạn: {code}",
            "html": (
                '<div style="font-family:sans-serif;line-height:1.6">'
                "<h2>Mã xác thực đăng nhập PineVault</h2>"
                "<p>Sử dụng mã 6 chữ số bên dưới để đăng nhập vào kho video miễn phí 10 GB của bạn:</p>"
                f'<p style="font-size:28px;font-weight:bold;letter-spacing:6px;color:#2563eb">{code}</p>'
                "<p>Mã có hiệu lực trong <strong>10 phút</strong>.</p>"
                "</div>"
            ),
            "text": f"Mã xác thực PineVault của bạn là {code} (có hiệu lực trong 10 phút).",
        }
    ).encode("utf-8")
    req = urllib.request.Request(
        "https://api.resend.com/emails",
        data=payload,
        method="POST",
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
            "User-Agent": "pinevault-server/1.0",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            if 200 <= resp.status < 300:
                return True, ""
            return False, f"resend_http_{resp.status}"
    except urllib.error.HTTPError as err:
        with err:
            return False, f"resend_http_{err.code}"
    except (urllib.error.URLError, TimeoutError) as exc:
        return False, str(exc)


def exchange_google_oauth_code(
    *, code: str, client_id: str, client_secret: str, redirect_uri: str
) -> dict[str, Any] | None:
    token_body = urllib.parse.urlencode(
        {
            "code": code,
            "client_id": client_id,
            "client_secret": client_secret,
            "redirect_uri": redirect_uri,
            "grant_type": "authorization_code",
        }
    ).encode("utf-8")
    token_req = urllib.request.Request(
        "https://oauth2.googleapis.com/token",
        data=token_body,
        method="POST",
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    try:
        with urllib.request.urlopen(token_req, timeout=10) as resp:
            token_data = json.loads(resp.read().decode("utf-8"))
        access_token = token_data.get("access_token")
        if not access_token:
            return None
        info_req = urllib.request.Request(
            "https://openidconnect.googleapis.com/v1/userinfo",
            headers={"Authorization": f"Bearer {access_token}"},
        )
        with urllib.request.urlopen(info_req, timeout=10) as info_resp:
            return json.loads(info_resp.read().decode("utf-8"))
    except Exception:
        return None


class MultiUserVaultStore:
    """Thread-safe SQLite (WAL) + streaming disk store matching D1 + R2 semantics."""

    def __init__(
        self,
        root_dir: Path,
        *,
        session_secret: str,
        default_user_quota_bytes: int = DEFAULT_USER_QUOTA_BYTES,
        global_quota_bytes: int = DEFAULT_GLOBAL_QUOTA_BYTES,
        max_file_bytes: int = DEFAULT_MAX_FILE_BYTES,
        chunk_size_bytes: int = DEFAULT_CHUNK_SIZE_BYTES,
        max_active_uploads: int = DEFAULT_MAX_ACTIVE_UPLOADS,
        reservation_ttl_seconds: int = DEFAULT_RESERVATION_TTL_SECONDS,
        allowed_domains: set[str] | None = None,
    ) -> None:
        self.root_dir = root_dir.resolve()
        self.objects_dir = self.root_dir / "objects"
        self.staging_dir = self.root_dir / "staging"
        self.objects_dir.mkdir(parents=True, exist_ok=True)
        self.staging_dir.mkdir(parents=True, exist_ok=True)
        self.db_path = self.root_dir / "pinevault.sqlite3"
        self.lock = threading.Lock()
        self.session_secret = session_secret
        self.default_user_quota_bytes = default_user_quota_bytes
        self.global_quota_bytes = global_quota_bytes
        self.max_file_bytes = max_file_bytes
        self.chunk_size_bytes = chunk_size_bytes
        self.max_active_uploads = max_active_uploads
        self.reservation_ttl_seconds = reservation_ttl_seconds
        self.allowed_domains = allowed_domains if allowed_domains is not None else {"gmail.com", "googlemail.com"}

        self.conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode=WAL;")
        self.conn.execute("PRAGMA synchronous=NORMAL;")
        self.conn.execute("PRAGMA busy_timeout=5000;")
        self.conn.execute("PRAGMA foreign_keys = ON;")
        self.conn.executescript(MIGRATION_SQL_PATH.read_text(encoding="utf-8"))
        self.conn.commit()

        with self.lock:
            self._expire_stale_locked()
            self._cleanup_orphan_staging_locked()

    def close(self) -> None:
        with self.lock:
            self.conn.close()

    def _object_path(self, key: str) -> Path:
        if not SAFE_USER_KEY_RE.match(key) or ".." in key:
            raise ValueError("Invalid video key")
        target = (self.objects_dir / key).resolve()
        if not str(target).startswith(str(self.objects_dir)):
            raise ValueError("Key escapes objects_dir")
        target.parent.mkdir(parents=True, exist_ok=True)
        return target

    def _staging_path(self, upload_id: str) -> Path:
        if not re.match(r"^[A-Za-z0-9_-]{8,64}$", upload_id):
            raise ValueError("Invalid uploadId")
        path = (self.staging_dir / upload_id).resolve()
        if not str(path).startswith(str(self.staging_dir)):
            raise ValueError("uploadId escapes staging_dir")
        return path

    def _expire_stale_locked(self) -> list[str]:
        now = _now_iso()
        rows = self.conn.execute(
            "SELECT upload_id FROM upload_reservations WHERE status = 'active' AND expires_at <= ?",
            (now,),
        ).fetchall()
        expired_ids = [r["upload_id"] for r in rows]
        if expired_ids:
            self.conn.execute(
                "UPDATE upload_reservations SET status = 'expired' WHERE status = 'active' AND expires_at <= ?",
                (now,),
            )
            self.conn.commit()
            for uid in expired_ids:
                shutil.rmtree(self.staging_dir / uid, ignore_errors=True)
        return expired_ids

    def _cleanup_orphan_staging_locked(self) -> None:
        active_ids = {
            r["upload_id"]
            for r in self.conn.execute(
                "SELECT upload_id FROM upload_reservations WHERE status = 'active'"
            ).fetchall()
        }
        for entry in self.staging_dir.iterdir():
            if entry.is_dir() and entry.name not in active_ids:
                shutil.rmtree(entry, ignore_errors=True)

    def cleanup_expired_staging(self) -> int:
        with self.lock:
            expired = self._expire_stale_locked()
            self._cleanup_orphan_staging_locked()
            return len(expired)

    def get_user(self, user_id: str) -> dict[str, Any] | None:
        with self.lock:
            row = self.conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
            return dict(row) if row else None

    def upsert_gmail_user(self, email: str, display_name: str = "", google_sub: str | None = None) -> dict[str, Any]:
        with self.lock:
            now = _now_iso()
            if google_sub:
                row = self.conn.execute(
                    "SELECT * FROM users WHERE google_sub = ? OR email = ?", (google_sub, email)
                ).fetchone()
            else:
                row = self.conn.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()

            if row:
                final_name = display_name.strip()[:80] if display_name.strip() else row["display_name"]
                final_sub = google_sub or row["google_sub"]
                self.conn.execute(
                    "UPDATE users SET display_name = ?, google_sub = ?, email_verified = 1, last_login_at = ? WHERE id = ?",
                    (final_name, final_sub, now, row["id"]),
                )
                self.conn.commit()
                updated = self.conn.execute("SELECT * FROM users WHERE id = ?", (row["id"],)).fetchone()
                return dict(updated)

            uid = f"u_{secrets.token_hex(12)}"
            clean_name = (display_name.strip()[:80] or email.split("@")[0]) or "PineVault User"
            self.conn.execute(
                "INSERT INTO users (id, email, display_name, google_sub, email_verified, plan, quota_bytes, created_at, last_login_at) "
                "VALUES (?, ?, ?, ?, 1, 'free', ?, ?, ?)",
                (uid, email, clean_name, google_sub, self.default_user_quota_bytes, now, now),
            )
            self.conn.commit()
            created = self.conn.execute("SELECT * FROM users WHERE id = ?", (uid,)).fetchone()
            return dict(created)

    def create_otp(self, email: str) -> tuple[int, dict[str, Any]]:
        with self.lock:
            cooldown = _now_iso(-60)
            hour_ago = _now_iso(-3600)
            recent = self.conn.execute(
                "SELECT created_at FROM otp_codes WHERE email = ? AND created_at > ? ORDER BY created_at DESC LIMIT 1",
                (email, cooldown),
            ).fetchone()
            if recent:
                return 429, {"error": "Vui lòng chờ 60 giây trước khi yêu cầu mã mới."}

            hour_cnt = self.conn.execute(
                "SELECT COUNT(*) AS cnt FROM otp_codes WHERE email = ? AND created_at > ?",
                (email, hour_ago),
            ).fetchone()["cnt"]
            if int(hour_cnt) >= 5:
                return 429, {"error": "Bạn đã yêu cầu quá 5 mã trong 1 giờ. Vui lòng thử lại sau."}

            code = f"{secrets.randbelow(1_000_000):06d}"
            salt = secrets.token_hex(16)
            code_hash = hashlib.sha256(f"{salt}:{code}".encode("utf-8")).hexdigest()
            otp_id = f"otp_{secrets.token_hex(12)}"
            self.conn.execute(
                "INSERT INTO otp_codes (id, email, code_hash, salt, attempts, expires_at, created_at) "
                "VALUES (?, ?, ?, ?, 0, ?, ?)",
                (otp_id, email, code_hash, salt, _now_iso(600), _now_iso()),
            )
            self.conn.commit()
            return 200, {"ok": True, "email": email, "expiresInSeconds": 600, "code": code}

    def verify_otp(self, email: str, code: str, display_name: str = "") -> tuple[int, dict[str, Any]]:
        with self.lock:
            row = self.conn.execute(
                "SELECT * FROM otp_codes WHERE email = ? AND used_at IS NULL ORDER BY created_at DESC LIMIT 1",
                (email,),
            ).fetchone()
            if not row:
                return 400, {"error": "Chưa có mã xác thực hợp lệ. Vui lòng gửi mã mới."}
            if row["expires_at"] <= _now_iso():
                return 400, {"error": "Mã xác thực đã hết hạn. Vui lòng gửi mã mới."}
            if int(row["attempts"]) >= 5:
                return 429, {"error": "Mã này đã bị khóa do nhập sai 5 lần. Hãy yêu cầu mã mới."}

            candidate = hashlib.sha256(f"{row['salt']}:{code}".encode("utf-8")).hexdigest()
            if not hmac.compare_digest(candidate, row["code_hash"]):
                self.conn.execute("UPDATE otp_codes SET attempts = attempts + 1 WHERE id = ?", (row["id"],))
                self.conn.commit()
                return 401, {"error": "Mã xác thực không chính xác."}

            self.conn.execute("UPDATE otp_codes SET used_at = ? WHERE id = ?", (_now_iso(), row["id"]))
            self.conn.commit()

        user = self.upsert_gmail_user(email, display_name=display_name)
        return 200, {"user": user}

    def get_user_quota(self, user: dict[str, Any]) -> dict[str, Any]:
        with self.lock:
            return self._get_user_quota_locked(user)

    def _get_user_quota_locked(self, user: dict[str, Any]) -> dict[str, Any]:
        self._expire_stale_locked()
        now = _now_iso()
        vid = self.conn.execute(
            "SELECT COALESCE(SUM(size_bytes), 0) AS used_bytes, COUNT(*) AS cnt FROM videos WHERE user_id = ?",
            (user["id"],),
        ).fetchone()
        res = self.conn.execute(
            "SELECT COALESCE(SUM(reserved_bytes), 0) AS reserved_bytes, COUNT(*) AS cnt FROM upload_reservations "
            "WHERE user_id = ? AND status = 'active' AND expires_at > ?",
            (user["id"], now),
        ).fetchone()
        used = int(vid["used_bytes"])
        reserved = int(res["reserved_bytes"])
        limit_bytes = max(1, int(user["quota_bytes"]))
        committed = used + reserved
        return {
            "usedBytes": used,
            "reservedBytes": reserved,
            "activeUploads": int(res["cnt"]),
            "limitBytes": limit_bytes,
            "remainingBytes": max(0, limit_bytes - committed),
            "videoCount": int(vid["cnt"]),
            "percentUsed": min(100.0, round((committed / limit_bytes) * 100.0, 2)),
        }

    def _get_global_remaining_locked(self) -> int:
        self._expire_stale_locked()
        now = _now_iso()
        used = int(self.conn.execute("SELECT COALESCE(SUM(size_bytes), 0) AS u FROM videos").fetchone()["u"])
        reserved = int(
            self.conn.execute(
                "SELECT COALESCE(SUM(reserved_bytes), 0) AS r FROM upload_reservations WHERE status = 'active' AND expires_at > ?",
                (now,),
            ).fetchone()["r"]
        )
        return max(0, self.global_quota_bytes - (used + reserved))

    def list_user_videos(self, user_id: str) -> list[dict[str, Any]]:
        with self.lock:
            rows = self.conn.execute(
                "SELECT key, title, filename, content_type, size_bytes, etag, created_at FROM videos WHERE user_id = ? ORDER BY created_at DESC",
                (user_id,),
            ).fetchall()
        out = []
        for row in rows:
            st = sign_jwt({"typ": "stream", "uid": user_id, "key": row["key"]}, self.session_secret, 21600)
            out.append(
                {
                    "key": row["key"],
                    "title": row["title"],
                    "filename": row["filename"],
                    "contentType": row["content_type"],
                    "size": int(row["size_bytes"]),
                    "uploadedAt": row["created_at"],
                    "etag": row["etag"],
                    "streamPath": f"/stream/{urllib.parse.quote(row['key'], safe='')}?st={urllib.parse.quote(st, safe='')}",
                }
            )
        return out

    def delete_video(self, user_id: str, key: str) -> int:
        with self.lock:
            row = self.conn.execute("SELECT key FROM videos WHERE key = ? AND user_id = ?", (key, user_id)).fetchone()
            if not row:
                return 404
            path = self._object_path(key)
            if path.exists():
                path.unlink()
            self.conn.execute("DELETE FROM videos WHERE key = ? AND user_id = ?", (key, user_id))
            self.conn.commit()
            return 200

    def init_multipart(
        self, user: dict[str, Any], key: str, title: str, filename: str, content_type: str, size: int
    ) -> tuple[int, dict[str, Any]]:
        with self.lock:
            if size > self.max_file_bytes:
                return 413, {"error": "Kích thước file vượt giới hạn."}
            uq = self._get_user_quota_locked(user)
            if uq["activeUploads"] >= self.max_active_uploads:
                return 429, {"error": "Quá nhiều phiên tải lên cùng lúc."}
            if size > uq["remainingBytes"]:
                return 413, {"error": "Vượt quá hạn mức 10 GB miễn phí của tài khoản.", "quota": uq}
            if size > self._get_global_remaining_locked():
                return 507, {"error": "Kho lưu trữ hệ thống tạm thời đạt giới hạn dung lượng tổng."}

            upload_id = secrets.token_hex(16)
            self._staging_path(upload_id).mkdir(parents=True, exist_ok=True)
            self.conn.execute(
                "INSERT INTO upload_reservations (upload_id, user_id, video_key, title, filename, content_type, reserved_bytes, status, expires_at, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, 'active', ?, ?)",
                (
                    upload_id,
                    user["id"],
                    key,
                    title,
                    filename,
                    content_type,
                    size,
                    _now_iso(self.reservation_ttl_seconds),
                    _now_iso(),
                ),
            )
            self.conn.commit()
            return 200, {"key": key, "uploadId": upload_id, "chunkSizeBytes": self.chunk_size_bytes}

    def check_active_reservation(self, user_id: str, key: str, upload_id: str) -> bool:
        with self.lock:
            res = self.conn.execute(
                "SELECT upload_id FROM upload_reservations WHERE upload_id = ? AND user_id = ? AND video_key = ? AND status = 'active' AND expires_at > ?",
                (upload_id, user_id, key, _now_iso()),
            ).fetchone()
            return res is not None

    def get_part_staging_path(self, upload_id: str, part_number: int) -> Path:
        return self._staging_path(upload_id) / f"part-{part_number:05d}"

    def complete_multipart(
        self, user_id: str, key: str, upload_id: str, parts: list[dict[str, Any]]
    ) -> tuple[int, dict[str, Any]]:
        with self.lock:
            res = self.conn.execute(
                "SELECT * FROM upload_reservations WHERE upload_id = ? AND user_id = ? AND video_key = ? AND status = 'active'",
                (upload_id, user_id, key),
            ).fetchone()
            if not res:
                return 404, {"error": "Không tìm thấy phiên tải lên đang hoạt động."}
            res_dict = dict(res)
            sdir = self._staging_path(upload_id)
            target = self._object_path(key)

        sorted_parts = sorted(parts, key=lambda p: int(p["partNumber"]))
        temp_target = target.with_name(f".{target.name}.{secrets.token_hex(6)}.tmp")
        hasher = hashlib.md5()
        total_written = 0

        try:
            with temp_target.open("wb") as out_fp:
                for p in sorted_parts:
                    pfile = sdir / f"part-{int(p['partNumber']):05d}"
                    if not pfile.is_file():
                        temp_target.unlink(missing_ok=True)
                        return 400, {"error": f"Missing part {p['partNumber']}"}
                    part_hasher = hashlib.md5()
                    with pfile.open("rb") as part_fp:
                        while True:
                            buf = part_fp.read(STREAM_CHUNK_SIZE)
                            if not buf:
                                break
                            part_hasher.update(buf)
                            hasher.update(buf)
                            out_fp.write(buf)
                            total_written += len(buf)
                    if part_hasher.hexdigest() != str(p["etag"]):
                        temp_target.unlink(missing_ok=True)
                        return 400, {"error": f"ETag mismatch for part {p['partNumber']}"}

            if total_written > int(res_dict["reserved_bytes"]):
                temp_target.unlink(missing_ok=True)
                with self.lock:
                    self.conn.execute(
                        "UPDATE upload_reservations SET status = 'aborted' WHERE upload_id = ?", (upload_id,)
                    )
                    self.conn.commit()
                shutil.rmtree(sdir, ignore_errors=True)
                return 413, {"error": "Kích thước thực tế vượt quá phần dung lượng đã giữ chỗ."}

            with self.lock:
                still_active = self.conn.execute(
                    "SELECT status FROM upload_reservations WHERE upload_id = ? AND status = 'active'",
                    (upload_id,),
                ).fetchone()
                if not still_active:
                    temp_target.unlink(missing_ok=True)
                    return 404, {"error": "Phiên tải lên không còn hiệu lực."}
                os.replace(temp_target, target)
                etag = hasher.hexdigest()
                now = _now_iso()
                self.conn.execute(
                    "INSERT INTO videos (key, user_id, title, filename, content_type, size_bytes, etag, created_at) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    (
                        key,
                        user_id,
                        res_dict["title"],
                        res_dict["filename"],
                        res_dict["content_type"],
                        total_written,
                        etag,
                        now,
                    ),
                )
                self.conn.execute(
                    "UPDATE upload_reservations SET status = 'completed' WHERE upload_id = ?", (upload_id,)
                )
                self.conn.commit()
        finally:
            temp_target.unlink(missing_ok=True)

        shutil.rmtree(sdir, ignore_errors=True)
        st = sign_jwt({"typ": "stream", "uid": user_id, "key": key}, self.session_secret, 21600)
        stream_path = f"/stream/{urllib.parse.quote(key, safe='')}?st={urllib.parse.quote(st, safe='')}"
        return 200, {"ok": True, "key": key, "etag": etag, "size": total_written, "streamPath": stream_path}

    def abort_multipart(self, user_id: str, key: str, upload_id: str) -> tuple[int, dict[str, Any]]:
        with self.lock:
            res = self.conn.execute(
                "SELECT upload_id FROM upload_reservations WHERE upload_id = ? AND user_id = ? AND video_key = ?",
                (upload_id, user_id, key),
            ).fetchone()
            if not res:
                return 404, {"error": "Không tìm thấy phiên tải lên."}
            self.conn.execute("UPDATE upload_reservations SET status = 'aborted' WHERE upload_id = ?", (upload_id,))
            self.conn.commit()
            shutil.rmtree(self._staging_path(upload_id), ignore_errors=True)
            return 200, {"aborted": True, "key": key}

    def check_simple_upload_quota(self, user: dict[str, Any], byte_length: int) -> tuple[int, dict[str, Any] | None]:
        with self.lock:
            uq = self._get_user_quota_locked(user)
            if byte_length > uq["remainingBytes"]:
                return 413, {"error": "Vượt quá hạn mức 10 GB miễn phí của tài khoản."}
            if byte_length > self._get_global_remaining_locked():
                return 507, {"error": "Kho lưu trữ hệ thống tạm thời đạt giới hạn dung lượng tổng."}
            return 200, None

    def commit_simple_upload(
        self, user: dict[str, Any], key: str, title: str, filename: str, content_type: str, temp_path: Path, size: int, etag: str
    ) -> tuple[int, dict[str, Any]]:
        with self.lock:
            uq = self._get_user_quota_locked(user)
            if size > uq["remainingBytes"]:
                temp_path.unlink(missing_ok=True)
                return 413, {"error": "Vượt quá hạn mức 10 GB miễn phí của tài khoản."}
            if size > self._get_global_remaining_locked():
                temp_path.unlink(missing_ok=True)
                return 507, {"error": "Kho lưu trữ hệ thống tạm thời đạt giới hạn dung lượng tổng."}
            target = self._object_path(key)
            os.replace(temp_path, target)
            now = _now_iso()
            self.conn.execute(
                "INSERT INTO videos (key, user_id, title, filename, content_type, size_bytes, etag, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (key, user["id"], title, filename, content_type, size, etag, now),
            )
            self.conn.commit()
        st = sign_jwt({"typ": "stream", "uid": user["id"], "key": key}, self.session_secret, 21600)
        stream_path = f"/stream/{urllib.parse.quote(key, safe='')}?st={urllib.parse.quote(st, safe='')}"
        return 200, {"ok": True, "key": key, "size": size, "etag": etag, "streamPath": stream_path}

    def head_video(self, key: str) -> dict[str, Any] | None:
        with self.lock:
            row = self.conn.execute("SELECT * FROM videos WHERE key = ?", (key,)).fetchone()
            if not row:
                return None
            path = self._object_path(key)
            if not path.is_file():
                return None
            return {
                "key": row["key"],
                "user_id": row["user_id"],
                "contentType": row["content_type"],
                "etag": row["etag"],
                "size": path.stat().st_size,
                "dataPath": path,
            }


class VaultHTTPServer(ThreadingHTTPServer):
    def __init__(
        self,
        server_address: tuple[str, int],
        handler_cls: type[BaseHTTPRequestHandler],
        *,
        store: MultiUserVaultStore,
        public_base_url: str = "",
        allow_dev_otp_preview: bool = True,
        resend_api_key: str = "",
        email_from: str = "PineVault <onboarding@resend.dev>",
        google_client_id: str = "",
        google_client_secret: str = "",
        google_enabled: bool | None = None,
        google_exchange_fn: Callable[[str], dict[str, Any] | None] | None = None,
        quiet: bool = False,
    ) -> None:
        self.store = store
        self.public_base_url = public_base_url.strip().rstrip("/")
        self.allow_dev_otp_preview = allow_dev_otp_preview
        self.resend_api_key = resend_api_key.strip()
        self.email_from = email_from.strip() or "PineVault <onboarding@resend.dev>"
        self.google_client_id = google_client_id.strip()
        self.google_client_secret = google_client_secret.strip()
        if google_enabled is None:
            self.google_enabled = Boolean_oauth(
                self.google_client_id, self.google_client_secret, google_exchange_fn
            )
        else:
            self.google_enabled = google_enabled
        self.google_exchange_fn = google_exchange_fn
        self.quiet = quiet
        super().__init__(server_address, handler_cls)


def Boolean_oauth(cid: str, csec: str, fn: Any) -> bool:
    return bool((cid and csec) or fn is not None)


class VaultHandler(BaseHTTPRequestHandler):
    server: VaultHTTPServer

    def log_message(self, format: str, *args: object) -> None:
        if self.server.quiet:
            return
        super().log_message(format, *args)

    def _origin(self) -> str:
        if self.server.public_base_url:
            return self.server.public_base_url
        proto = (self.headers.get("X-Forwarded-Proto") or "http").split(",")[0].strip().lower()
        host = (
            self.headers.get("X-Forwarded-Host")
            or self.headers.get("Host")
            or f"{self.server.server_address[0]}:{self.server.server_address[1]}"
        )
        host = host.split(",")[0].strip()
        return f"{proto}://{host}"

    def _is_https(self) -> bool:
        return self._origin().startswith("https://")

    def _session_cookie(self, value: str, max_age: int) -> str:
        parts = [
            f"{SESSION_COOKIE_NAME}={urllib.parse.quote(value, safe='')}",
            "HttpOnly",
            "SameSite=Lax",
            "Path=/",
            f"Max-Age={max_age}",
        ]
        if self._is_https():
            parts.append("Secure")
        return "; ".join(parts)

    def _cors(self) -> dict[str, str]:
        origin = self.headers.get("Origin")
        headers = {
            "Access-Control-Allow-Origin": origin or "*",
            "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, HEAD, OPTIONS",
            "Access-Control-Allow-Headers": "Authorization, Content-Type, Range, X-Video-Title, X-Video-Filename",
            "Access-Control-Expose-Headers": "Accept-Ranges, Content-Range, Content-Length, ETag",
        }
        if origin:
            headers["Access-Control-Allow-Credentials"] = "true"
            headers["Vary"] = "Origin"
        return headers

    def _extract_token(self) -> str | None:
        auth = self.headers.get("Authorization") or ""
        if auth.lower().startswith("bearer "):
            tok = auth[7:].strip()
            if tok:
                return tok
        cookie_hdr = self.headers.get("Cookie")
        if cookie_hdr:
            cookie: SimpleCookie[str] = SimpleCookie()
            cookie.load(cookie_hdr)
            if SESSION_COOKIE_NAME in cookie:
                return urllib.parse.unquote(cookie[SESSION_COOKIE_NAME].value)
        return None

    def _auth_user(self) -> dict[str, Any] | None:
        tok = self._extract_token()
        if not tok:
            return None
        payload = verify_jwt(tok, self.server.store.session_secret)
        if not payload or payload.get("typ") != "session" or not payload.get("uid"):
            return None
        return self.server.store.get_user(str(payload["uid"]))

    def _drain_body(self, max_bytes: int = 2 * 1024 * 1024) -> None:
        length = int(self.headers.get("Content-Length") or "0")
        remaining = min(length, max_bytes)
        while remaining > 0:
            chunk = self.rfile.read(min(65536, remaining))
            if not chunk:
                break
            remaining -= len(chunk)

    def _read_body(self) -> bytes:
        length = int(self.headers.get("Content-Length") or "0")
        return self.rfile.read(length) if length > 0 else b""

    def _stream_request_to_file(self, length: int, dest_path: Path) -> tuple[int, str]:
        hasher = hashlib.md5()
        written = 0
        temp_path = dest_path.with_name(f".{dest_path.name}.{secrets.token_hex(4)}.tmp")
        try:
            with temp_path.open("wb") as fp:
                remaining = length
                while remaining > 0:
                    buf = self.rfile.read(min(STREAM_CHUNK_SIZE, remaining))
                    if not buf:
                        break
                    fp.write(buf)
                    hasher.update(buf)
                    written += len(buf)
                    remaining -= len(buf)
            os.replace(temp_path, dest_path)
            return written, hasher.hexdigest()
        finally:
            temp_path.unlink(missing_ok=True)

    def _send_bytes(
        self,
        body: bytes,
        *,
        status: int = HTTPStatus.OK,
        content_type: str = "application/octet-stream",
        extra_headers: dict[str, str] | None = None,
        send_body: bool = True,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        for k, v in self._cors().items():
            self.send_header(k, v)
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        if send_body and body:
            self.wfile.write(body)

    def _send_json(
        self, payload: dict[str, Any], status: int = HTTPStatus.OK, extra_headers: dict[str, str] | None = None
    ) -> None:
        raw = (json.dumps(payload, indent=2) + "\n").encode("utf-8")
        self._send_bytes(raw, status=status, content_type="application/json; charset=utf-8", extra_headers=extra_headers)

    def _send_redirect(self, location: str, extra_headers: dict[str, str] | None = None) -> None:
        self.send_response(HTTPStatus.FOUND)
        self.send_header("Location", location)
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()

    def _render_ui_html(self) -> bytes:
        ui_js = (REPO_ROOT / "vault-worker" / "src" / "ui.js").read_text(encoding="utf-8")
        start = ui_js.find("return `")
        end = ui_js.rfind("`;\n}")
        if start == -1 or end == -1:
            return b"<h1>PineVault</h1>"
        html = ui_js[start + len("return `") : end]
        user_gb = max(1, round(self.server.store.default_user_quota_bytes / (1024**3)))
        global_gb = max(1, round(self.server.store.global_quota_bytes / (1024**3)))
        chunk_mb = max(1, round(self.server.store.chunk_size_bytes / (1024**2)))
        html = html.replace("${defaultUserQuotaGb}", str(user_gb))
        html = html.replace("${globalQuotaGb}", str(global_gb))
        html = html.replace("${chunkSizeMb}", str(chunk_mb))
        html = html.replace('${googleEnabled ? "" : "hidden"}', "" if self.server.google_enabled else "hidden")
        return html.encode("utf-8")

    def _handle_stream(self, path: str, params: dict[str, list[str]], head_only: bool) -> None:
        key = urllib.parse.unquote(path[len("/stream/") :])
        st = ((params.get("st") or [""])[0]).strip()
        authorized = False
        if st:
            payload = verify_jwt(st, self.server.store.session_secret)
            if payload and payload.get("typ") == "stream" and payload.get("key") == key:
                authorized = True
        if not authorized:
            user = self._auth_user()
            if user and is_user_video_key(key, user["id"]):
                authorized = True
        if not authorized:
            self._send_bytes(b"Unauthorized", status=HTTPStatus.UNAUTHORIZED, content_type="text/plain")
            return

        obj = self.server.store.head_video(key)
        if not obj:
            self._send_bytes(b"Not Found", status=HTTPStatus.NOT_FOUND, content_type="text/plain")
            return

        total_size = obj["size"]
        ctype = obj["contentType"]
        etag = obj["etag"]
        data_path: Path = obj["dataPath"]

        if head_only:
            self.send_response(HTTPStatus.OK)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(total_size))
            self.send_header("Content-Type", ctype)
            self.send_header("ETag", etag)
            for k, v in self._cors().items():
                self.send_header(k, v)
            self.end_headers()
            return

        range_header = self.headers.get("Range")
        offset = 0
        length = total_size
        status_code = HTTPStatus.OK
        extra_hdrs = {
            "Accept-Ranges": "bytes",
            "ETag": etag,
            "Cache-Control": "private, max-age=3600",
        }

        if range_header:
            parsed = parse_byte_range(range_header, total_size)
            if not parsed or parsed["invalid"]:
                self._send_bytes(
                    b"Range Not Satisfiable",
                    status=HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE,
                    content_type="text/plain",
                    extra_headers={"Content-Range": f"bytes */{total_size}"},
                )
                return
            offset = parsed["offset"]
            length = parsed["length"]
            status_code = HTTPStatus.PARTIAL_CONTENT
            extra_hdrs["Content-Range"] = f"bytes {parsed['start']}-{parsed['end']}/{total_size}"

        self.send_response(status_code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(length))
        for k, v in self._cors().items():
            self.send_header(k, v)
        for k, v in extra_hdrs.items():
            self.send_header(k, v)
        self.end_headers()

        try:
            with data_path.open("rb") as fp:
                fp.seek(offset)
                remaining = length
                while remaining > 0:
                    buf = fp.read(min(STREAM_CHUNK_SIZE, remaining))
                    if not buf:
                        break
                    self.wfile.write(buf)
                    remaining -= len(buf)
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            # Players frequently close Range connections when seeking.
            pass

    def do_OPTIONS(self) -> None:
        self.send_response(HTTPStatus.NO_CONTENT)
        for k, v in self._cors().items():
            self.send_header(k, v)
        self.end_headers()

    def do_HEAD(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        params = urllib.parse.parse_qs(parsed.query)
        if parsed.path.startswith("/stream/"):
            self._handle_stream(parsed.path, params, head_only=True)
            return
        self._send_bytes(b"", status=HTTPStatus.NOT_FOUND, send_body=False)

    def do_GET(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)

        if path == "/":
            self._send_bytes(self._render_ui_html(), status=HTTPStatus.OK, content_type="text/html; charset=utf-8")
            return
        if path == "/api/health":
            self._send_json(
                {
                    "ok": True,
                    "service": "pinevault-server",
                    "defaultUserQuotaGb": round(self.server.store.default_user_quota_bytes / (1024**3), 4),
                    "globalQuotaGb": round(self.server.store.global_quota_bytes / (1024**3), 4),
                    "chunkSizeMb": round(self.server.store.chunk_size_bytes / (1024**2), 4),
                    "dbBound": True,
                    "bucketBound": True,
                }
            )
            return
        if path == "/api/auth/config":
            self._send_json(
                {
                    "googleEnabled": self.server.google_enabled,
                    "otpEnabled": bool(self.server.resend_api_key) or self.server.allow_dev_otp_preview,
                    "allowedDomains": sorted(self.server.store.allowed_domains),
                    "defaultUserQuotaGb": round(self.server.store.default_user_quota_bytes / (1024**3), 4),
                    "globalQuotaGb": round(self.server.store.global_quota_bytes / (1024**3), 4),
                    "chunkSizeMb": round(self.server.store.chunk_size_bytes / (1024**2), 4),
                }
            )
            return
        if path == "/api/auth/me":
            user = self._auth_user()
            if not user:
                self._send_json({"authenticated": False, "user": None, "quota": None})
                return
            self._send_json(
                {
                    "authenticated": True,
                    "user": {
                        "id": user["id"],
                        "email": user["email"],
                        "displayName": user["display_name"],
                        "plan": user["plan"],
                        "quotaBytes": int(user["quota_bytes"]),
                    },
                    "quota": self.server.store.get_user_quota(user),
                }
            )
            return
        if path == "/api/auth/google/start":
            if not self.server.google_enabled:
                self._send_redirect(f"{self._origin()}/?auth_error=google_not_configured")
                return
            client_type = "ios" if (params.get("client") or ["web"])[0] == "ios" else "web"
            state_tok = sign_jwt(
                {"typ": "oauth_state", "client": client_type, "nonce": secrets.token_hex(8)},
                self.server.store.session_secret,
                600,
            )
            target = (
                "https://accounts.google.com/o/oauth2/v2/auth?"
                + urllib.parse.urlencode(
                    {
                        "client_id": self.server.google_client_id or "mock-client-id",
                        "redirect_uri": f"{self._origin()}/api/auth/google/callback",
                        "response_type": "code",
                        "scope": "openid email profile",
                        "state": state_tok,
                        "prompt": "select_account",
                    }
                )
            )
            self._send_redirect(target)
            return
        if path == "/api/auth/google/callback":
            code = (params.get("code") or [""])[0]
            state = (params.get("state") or [""])[0]
            state_payload = verify_jwt(state, self.server.store.session_secret)
            if not state_payload or state_payload.get("typ") != "oauth_state" or not code:
                self._send_redirect(f"{self._origin()}/?auth_error=invalid_oauth_state")
                return
            if self.server.google_exchange_fn:
                profile = self.server.google_exchange_fn(code)
            elif self.server.google_client_id and self.server.google_client_secret:
                profile = exchange_google_oauth_code(
                    code=code,
                    client_id=self.server.google_client_id,
                    client_secret=self.server.google_client_secret,
                    redirect_uri=f"{self._origin()}/api/auth/google/callback",
                )
            else:
                self._send_redirect(f"{self._origin()}/?auth_error=google_not_configured")
                return

            if not profile or not profile.get("email_verified"):
                self._send_redirect(f"{self._origin()}/?auth_error=email_not_verified")
                return
            ok, email_or_err = normalize_and_validate_email(profile.get("email", ""), self.server.store.allowed_domains)
            if not ok:
                self._send_redirect(f"{self._origin()}/?auth_error=gmail_required")
                return
            user = self.server.store.upsert_gmail_user(
                email_or_err, display_name=str(profile.get("name") or ""), google_sub=str(profile.get("sub") or "")
            )
            sess_tok = sign_jwt(
                {"typ": "session", "uid": user["id"], "email": user["email"]},
                self.server.store.session_secret,
                7 * 24 * 3600,
            )
            if state_payload.get("client") == "ios":
                self._send_redirect(f"pineshield://auth?token={urllib.parse.quote(sess_tok, safe='')}")
                return
            self._send_redirect(
                f"{self._origin()}/",
                extra_headers={"Set-Cookie": self._session_cookie(sess_tok, 604800)},
            )
            return
        if path.startswith("/stream/"):
            self._handle_stream(path, params, head_only=False)
            return

        user = self._auth_user()
        if not user:
            self._send_json({"error": "Vui lòng đăng nhập Gmail để tiếp tục."}, status=HTTPStatus.UNAUTHORIZED)
            return
        if path == "/api/quota":
            self._send_json(self.server.store.get_user_quota(user))
            return
        if path == "/api/videos":
            self._send_json(
                {
                    "videos": self.server.store.list_user_videos(user["id"]),
                    "quota": self.server.store.get_user_quota(user),
                }
            )
            return
        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        if path == "/api/auth/logout":
            self._drain_body()
            self._send_json(
                {"ok": True},
                extra_headers={"Set-Cookie": self._session_cookie("", 0)},
            )
            return

        if path in ("/api/auth/otp/request", "/api/auth/otp/verify"):
            try:
                body = json.loads(self._read_body().decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError):
                self._send_json({"error": "JSON không hợp lệ."}, status=HTTPStatus.BAD_REQUEST)
                return
            ok, email_or_err = normalize_and_validate_email(body.get("email", ""), self.server.store.allowed_domains)
            if not ok:
                self._send_json({"error": email_or_err}, status=HTTPStatus.BAD_REQUEST)
                return

            if path == "/api/auth/otp/request":
                if not self.server.resend_api_key and not self.server.allow_dev_otp_preview:
                    self._send_json(
                        {"error": "Máy chủ chưa cấu hình RESEND_API_KEY để gửi email OTP."},
                        status=HTTPStatus.SERVICE_UNAVAILABLE,
                    )
                    return

                code, res = self.server.store.create_otp(email_or_err)
                if code != 200:
                    self._send_json(res, status=code)
                    return

                if self.server.resend_api_key:
                    sent, reason = send_otp_email_resend(
                        email=email_or_err,
                        code=res["code"],
                        api_key=self.server.resend_api_key,
                        email_from=self.server.email_from,
                    )
                    if not sent:
                        self._send_json(
                            {"error": f"Không gửi được email xác thực ({reason})."},
                            status=HTTPStatus.BAD_GATEWAY,
                        )
                        return

                payload = {"ok": True, "email": email_or_err, "expiresInSeconds": 600}
                if self.server.allow_dev_otp_preview and not self.server.resend_api_key:
                    payload["devOtpPreview"] = res["code"]
                self._send_json(payload)
                return

            otp_code = str(body.get("code") or "").strip()
            if not re.match(r"^\d{6}$", otp_code):
                self._send_json({"error": "Mã xác thực phải gồm đúng 6 chữ số."}, status=HTTPStatus.BAD_REQUEST)
                return
            status, res = self.server.store.verify_otp(
                email_or_err, otp_code, display_name=str(body.get("displayName") or "")
            )
            if status != 200:
                self._send_json(res, status=status)
                return
            user = res["user"]
            sess_tok = sign_jwt(
                {"typ": "session", "uid": user["id"], "email": user["email"]},
                self.server.store.session_secret,
                7 * 24 * 3600,
            )
            self._send_json(
                {
                    "ok": True,
                    "token": sess_tok,
                    "user": {
                        "id": user["id"],
                        "email": user["email"],
                        "displayName": user["display_name"],
                        "plan": user["plan"],
                        "quotaBytes": int(user["quota_bytes"]),
                    },
                    "quota": self.server.store.get_user_quota(user),
                },
                extra_headers={"Set-Cookie": self._session_cookie(sess_tok, 604800)},
            )
            return

        user = self._auth_user()
        if not user:
            self._drain_body()
            self._send_json({"error": "Vui lòng đăng nhập Gmail để tiếp tục."}, status=HTTPStatus.UNAUTHORIZED)
            return

        try:
            body = json.loads(self._read_body().decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json({"error": "JSON không hợp lệ."}, status=HTTPStatus.BAD_REQUEST)
            return

        if path == "/api/uploads/init":
            filename = str(body.get("filename") or "video.mp4")
            title = str(body.get("title") or filename).strip()[:180] or filename
            content_type = str(body.get("contentType") or "")
            size = int(body.get("size") or 0)
            if size <= 0:
                self._send_json({"error": "Kích thước file không hợp lệ."}, status=HTTPStatus.BAD_REQUEST)
                return
            ok, info = validate_video_file(filename, content_type, user["id"])
            if not ok:
                self._send_json(info, status=HTTPStatus.BAD_REQUEST)
                return
            status, res = self.server.store.init_multipart(
                user, info["key"], title, info["filename"], info["contentType"], size
            )
            self._send_json(res, status=status)
            return

        if path == "/api/uploads/complete":
            key = str(body.get("key") or "")
            upload_id = str(body.get("uploadId") or "")
            parts = body.get("parts") or []
            if not is_user_video_key(key, user["id"]) or not upload_id or not parts:
                self._send_json({"error": "Dữ liệu hoàn tất upload không hợp lệ."}, status=HTTPStatus.BAD_REQUEST)
                return
            status, res = self.server.store.complete_multipart(user["id"], key, upload_id, parts)
            if status == 200:
                res["streamUrl"] = f"{self._origin()}{res['streamPath']}"
            self._send_json(res, status=status)
            return

        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)

    def do_PUT(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)

        user = self._auth_user()
        if not user:
            self._drain_body()
            self._send_json({"error": "Vui lòng đăng nhập Gmail để tiếp tục."}, status=HTTPStatus.UNAUTHORIZED)
            return

        if path == "/api/uploads/part":
            key = (params.get("key") or [""])[0]
            upload_id = (params.get("uploadId") or [""])[0]
            try:
                part_num = int((params.get("partNumber") or ["0"])[0])
            except ValueError:
                part_num = 0
            try:
                content_length = int(self.headers.get("Content-Length") or "0")
            except ValueError:
                content_length = 0

            if not is_user_video_key(key, user["id"]) or not upload_id or part_num < 1 or part_num > 10000:
                self._drain_body()
                self._send_json({"error": "Tham số upload part không hợp lệ."}, status=HTTPStatus.BAD_REQUEST)
                return
            if content_length <= 0:
                self._send_json({"error": "Thiếu dữ liệu mảnh."}, status=HTTPStatus.BAD_REQUEST)
                return
            if not self.server.store.check_active_reservation(user["id"], key, upload_id):
                self._drain_body()
                self._send_json({"error": "Phiên tải lên không tồn tại hoặc đã hết hạn."}, status=HTTPStatus.NOT_FOUND)
                return

            part_path = self.server.store.get_part_staging_path(upload_id, part_num)
            written, etag = self._stream_request_to_file(content_length, part_path)
            if written <= 0:
                part_path.unlink(missing_ok=True)
                self._send_json({"error": "Thiếu dữ liệu mảnh."}, status=HTTPStatus.BAD_REQUEST)
                return
            self._send_json({"partNumber": part_num, "etag": etag})
            return

        if path == "/api/uploads/simple":
            raw_name = urllib.parse.unquote(self.headers.get("X-Video-Filename") or "video.mp4")
            raw_title = urllib.parse.unquote(self.headers.get("X-Video-Title") or raw_name)
            ok, info = validate_video_file(raw_name, self.headers.get("Content-Type") or "", user["id"])
            if not ok:
                self._drain_body()
                self._send_json(info, status=HTTPStatus.BAD_REQUEST)
                return
            try:
                content_length = int(self.headers.get("Content-Length") or "0")
            except ValueError:
                content_length = 0
            if content_length <= 0:
                self._send_json({"error": "File trống."}, status=HTTPStatus.BAD_REQUEST)
                return

            q_status, q_err = self.server.store.check_simple_upload_quota(user, content_length)
            if q_status != 200 and q_err:
                self._drain_body()
                self._send_json(q_err, status=q_status)
                return

            tmp_dest = self.server.store.staging_dir / f"simple-{secrets.token_hex(8)}.tmp"
            written, etag = self._stream_request_to_file(content_length, tmp_dest)
            if written <= 0:
                tmp_dest.unlink(missing_ok=True)
                self._send_json({"error": "File trống."}, status=HTTPStatus.BAD_REQUEST)
                return

            status, res = self.server.store.commit_simple_upload(
                user,
                info["key"],
                raw_title.strip()[:180] or info["filename"],
                info["filename"],
                info["contentType"],
                tmp_dest,
                written,
                etag,
            )
            if status == 200:
                res["streamUrl"] = f"{self._origin()}{res['streamPath']}"
            self._send_json(res, status=status)
            return

        self._drain_body()
        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)

    def do_DELETE(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)

        user = self._auth_user()
        if not user:
            self._send_json({"error": "Vui lòng đăng nhập Gmail để tiếp tục."}, status=HTTPStatus.UNAUTHORIZED)
            return

        if path == "/api/uploads/abort":
            key = (params.get("key") or [""])[0]
            upload_id = (params.get("uploadId") or [""])[0]
            if not is_user_video_key(key, user["id"]) or not upload_id:
                self._send_json({"error": "Tham số hủy không hợp lệ."}, status=HTTPStatus.BAD_REQUEST)
                return
            status, res = self.server.store.abort_multipart(user["id"], key, upload_id)
            self._send_json(res, status=status)
            return

        if path.startswith("/api/videos/"):
            key = urllib.parse.unquote(path[len("/api/videos/") :])
            if not is_user_video_key(key, user["id"]):
                self._send_json({"error": "Bạn không có quyền xóa video này."}, status=HTTPStatus.FORBIDDEN)
                return
            status = self.server.store.delete_video(user["id"], key)
            if status == 404:
                self._send_json({"error": "Không tìm thấy video."}, status=HTTPStatus.NOT_FOUND)
                return
            self._send_json({"deleted": True, "key": key})
            return

        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)


def create_vault_server(
    host: str = "127.0.0.1",
    port: int = 8090,
    *,
    storage_dir: Path | None = None,
    session_secret: str = "dev-local-pinevault-secret",
    public_base_url: str = "",
    default_user_quota_bytes: int = DEFAULT_USER_QUOTA_BYTES,
    global_quota_bytes: int = DEFAULT_GLOBAL_QUOTA_BYTES,
    max_file_bytes: int = DEFAULT_MAX_FILE_BYTES,
    chunk_size_bytes: int = DEFAULT_CHUNK_SIZE_BYTES,
    max_active_uploads: int = DEFAULT_MAX_ACTIVE_UPLOADS,
    reservation_ttl_seconds: int = DEFAULT_RESERVATION_TTL_SECONDS,
    allow_dev_otp_preview: bool = True,
    resend_api_key: str = "",
    email_from: str = "PineVault <onboarding@resend.dev>",
    google_client_id: str = "",
    google_client_secret: str = "",
    google_enabled: bool | None = None,
    google_exchange_fn: Callable[[str], dict[str, Any] | None] | None = None,
    quiet: bool = False,
) -> VaultHTTPServer:
    target_dir = storage_dir if storage_dir is not None else Path(tempfile.mkdtemp(prefix="pinevault-"))
    store = MultiUserVaultStore(
        target_dir,
        session_secret=session_secret,
        default_user_quota_bytes=default_user_quota_bytes,
        global_quota_bytes=global_quota_bytes,
        max_file_bytes=max_file_bytes,
        chunk_size_bytes=chunk_size_bytes,
        max_active_uploads=max_active_uploads,
        reservation_ttl_seconds=reservation_ttl_seconds,
    )
    return VaultHTTPServer(
        (host, port),
        VaultHandler,
        store=store,
        public_base_url=public_base_url,
        allow_dev_otp_preview=allow_dev_otp_preview,
        resend_api_key=resend_api_key,
        email_from=email_from,
        google_client_id=google_client_id,
        google_client_secret=google_client_secret,
        google_enabled=google_enabled,
        google_exchange_fn=google_exchange_fn,
        quiet=quiet,
    )


def _resolve_session_secret(storage_dir: Path) -> str:
    env_secret = (os.environ.get("SESSION_SECRET") or "").strip()
    if env_secret:
        return env_secret
    storage_dir.mkdir(parents=True, exist_ok=True)
    secret_file = storage_dir / ".session_secret"
    if secret_file.is_file():
        stored = secret_file.read_text(encoding="utf-8").strip()
        if stored:
            return stored
    generated = secrets.token_hex(32)
    secret_file.write_text(generated, encoding="utf-8")
    try:
        os.chmod(secret_file, 0o600)
    except OSError:
        pass
    return generated


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run Multi-User PineVault server (local or Docker VPS).")
    parser.add_argument("--host", default=os.environ.get("HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(os.environ.get("PORT", "8090")))
    parser.add_argument(
        "--storage-dir",
        type=Path,
        default=Path(os.environ.get("STORAGE_DIR", str(REPO_ROOT / ".local_vault"))),
    )
    args = parser.parse_args(argv)

    gib = 1024 * 1024 * 1024
    mib = 1024 * 1024
    default_user_gb = float(os.environ.get("DEFAULT_USER_QUOTA_GB", "10"))
    global_gb = float(os.environ.get("GLOBAL_QUOTA_GB", "160"))
    max_file_gb = float(os.environ.get("MAX_FILE_SIZE_GB", "10"))
    chunk_mb = int(os.environ.get("CHUNK_SIZE_MB", "16"))
    max_active = int(os.environ.get("MAX_ACTIVE_UPLOADS_PER_USER", "2"))
    ttl_hours = float(os.environ.get("RESERVATION_TTL_HOURS", "6"))
    allow_dev_preview = os.environ.get("ALLOW_DEV_OTP_PREVIEW", "true").lower() == "true"

    server = create_vault_server(
        host=args.host,
        port=args.port,
        storage_dir=args.storage_dir,
        session_secret=_resolve_session_secret(args.storage_dir),
        public_base_url=os.environ.get("PUBLIC_BASE_URL", ""),
        default_user_quota_bytes=int(default_user_gb * gib),
        global_quota_bytes=int(global_gb * gib),
        max_file_bytes=int(max_file_gb * gib),
        chunk_size_bytes=max(5, chunk_mb) * mib,
        max_active_uploads=max(1, max_active),
        reservation_ttl_seconds=max(60, int(ttl_hours * 3600)),
        allow_dev_otp_preview=allow_dev_preview,
        resend_api_key=os.environ.get("RESEND_API_KEY", ""),
        email_from=os.environ.get("EMAIL_FROM", "PineVault <onboarding@resend.dev>"),
        google_client_id=os.environ.get("GOOGLE_CLIENT_ID", ""),
        google_client_secret=os.environ.get("GOOGLE_CLIENT_SECRET", ""),
    )

    def _on_sigterm(_signum: int, _frame: Any) -> None:
        threading.Thread(target=server.shutdown, daemon=True).start()

    try:
        signal.signal(signal.SIGTERM, _on_sigterm)
    except (ValueError, OSError):
        pass

    bind_host, bind_port = server.server_address[:2]
    print(f"PineVault Multi-User server listening on http://{bind_host}:{bind_port} (global={global_gb}GB, user={default_user_gb}GB)")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down...")
    finally:
        server.store.close()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
