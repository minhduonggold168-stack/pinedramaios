#!/usr/bin/env python3
"""Local pure-Python simulator of the PineVault 100 GB Workers + R2 REST API."""

from __future__ import annotations

import argparse
import datetime
import hashlib
import hmac
import json
import re
import secrets
import shutil
import tempfile
import threading
import time
import urllib.parse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
ALLOWED_EXTENSIONS = {".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m3u8"}
DEFAULT_QUOTA_BYTES = 100 * 1024 * 1024 * 1024
DEFAULT_CHUNK_SIZE_BYTES = 8 * 1024 * 1024


def _cors_headers() -> dict[str, str]:
    return {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, HEAD, OPTIONS",
        "Access-Control-Allow-Headers": "Content-Type, Range, X-Vault-Key, X-Video-Title, X-Video-Filename",
        "Access-Control-Expose-Headers": "Accept-Ranges, Content-Range, Content-Length, ETag",
    }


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


def validate_video_file(filename: str, content_type: str) -> tuple[bool, dict[str, str]]:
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

    key = f"videos/{int(time.time() * 1000)}-{secrets.token_hex(6)}{ext}"
    return True, {
        "key": key,
        "filename": safe_name,
        "contentType": _infer_content_type(ext, ct),
    }


def is_safe_video_key(key: str) -> bool:
    return (
        isinstance(key, str)
        and key.startswith("videos/")
        and ".." not in key
        and "\\" not in key
        and len(key) > len("videos/")
    )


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
    if not start_str and not end_str:
        return {"invalid": True}
    if total_size <= 0:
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


class LocalVaultStore:
    """Thread-safe disk store mimicking R2 bucket objects & multipart sessions."""

    def __init__(self, root_dir: Path, quota_bytes: int, chunk_size_bytes: int) -> None:
        self.root_dir = root_dir.resolve()
        self.objects_dir = self.root_dir / "objects"
        self.staging_dir = self.root_dir / "staging"
        self.objects_dir.mkdir(parents=True, exist_ok=True)
        self.staging_dir.mkdir(parents=True, exist_ok=True)
        self.quota_bytes = quota_bytes
        self.chunk_size_bytes = chunk_size_bytes
        self.lock = threading.Lock()

    def _object_paths(self, key: str) -> tuple[Path, Path]:
        name = key[len("videos/") :]
        if "/" in name or ".." in name:
            raise ValueError("Invalid video key")
        data_path = (self.objects_dir / name).resolve()
        meta_path = (self.objects_dir / f"{name}.meta.json").resolve()
        if not str(data_path).startswith(str(self.objects_dir)):
            raise ValueError("Path escapes objects_dir")
        return data_path, meta_path

    def _staging_path(self, upload_id: str) -> Path:
        if not re.match(r"^[A-Za-z0-9_-]{8,64}$", upload_id):
            raise ValueError("Invalid uploadId")
        path = (self.staging_dir / upload_id).resolve()
        if not str(path).startswith(str(self.staging_dir)):
            raise ValueError("Path escapes staging_dir")
        return path

    def list_videos(self) -> tuple[list[dict[str, Any]], int]:
        with self.lock:
            videos: list[dict[str, Any]] = []
            used_bytes = 0
            for meta_file in self.objects_dir.glob("*.meta.json"):
                try:
                    meta = json.loads(meta_file.read_text(encoding="utf-8"))
                except (OSError, json.JSONDecodeError):
                    continue
                data_path, _ = self._object_paths(meta["key"])
                if not data_path.is_file():
                    continue
                size = data_path.stat().st_size
                used_bytes += size
                meta["size"] = size
                meta["streamPath"] = f"/stream/{urllib.parse.quote(meta['key'], safe='')}"
                videos.append(meta)
            videos.sort(key=lambda item: item.get("uploadedAt", ""), reverse=True)
            return videos, used_bytes

    def quota_summary(self) -> dict[str, Any]:
        videos, used_bytes = self.list_videos()
        remaining = max(0, self.quota_bytes - used_bytes)
        pct = min(100.0, round((used_bytes / max(1, self.quota_bytes)) * 100.0, 2))
        return {
            "usedBytes": used_bytes,
            "limitBytes": self.quota_bytes,
            "remainingBytes": remaining,
            "videoCount": len(videos),
            "percentUsed": pct,
        }

    def delete_video(self, key: str) -> None:
        with self.lock:
            data_path, meta_path = self._object_paths(key)
            if data_path.exists():
                data_path.unlink()
            if meta_path.exists():
                meta_path.unlink()

    def put_simple(self, key: str, title: str, filename: str, content_type: str, data: bytes) -> dict[str, Any]:
        with self.lock:
            used_bytes = sum(p.stat().st_size for p in self.objects_dir.iterdir() if p.is_file() and not p.name.endswith(".meta.json"))
            if used_bytes + len(data) > self.quota_bytes:
                raise MemoryError("Quota exceeded")
            data_path, meta_path = self._object_paths(key)
            data_path.write_bytes(data)
            etag = hashlib.md5(data).hexdigest()
            meta = {
                "key": key,
                "title": title,
                "filename": filename,
                "contentType": content_type,
                "size": len(data),
                "uploadedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                "etag": etag,
            }
            meta_path.write_text(json.dumps(meta, indent=2), encoding="utf-8")
            return meta

    def init_multipart(self, key: str, title: str, filename: str, content_type: str, declared_size: int) -> str:
        with self.lock:
            used_bytes = sum(p.stat().st_size for p in self.objects_dir.iterdir() if p.is_file() and not p.name.endswith(".meta.json"))
            if used_bytes + declared_size > self.quota_bytes:
                raise MemoryError("Quota exceeded")
            upload_id = secrets.token_hex(16)
            session_dir = self._staging_path(upload_id)
            session_dir.mkdir(parents=True, exist_ok=True)
            session_meta = {
                "key": key,
                "title": title,
                "filename": filename,
                "contentType": content_type,
                "uploadedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            }
            (session_dir / "session.json").write_text(json.dumps(session_meta), encoding="utf-8")
            return upload_id

    def upload_part(self, key: str, upload_id: str, part_number: int, chunk: bytes) -> dict[str, Any]:
        session_dir = self._staging_path(upload_id)
        session_file = session_dir / "session.json"
        if not session_file.is_file():
            raise FileNotFoundError("Unknown upload session")
        session_meta = json.loads(session_file.read_text(encoding="utf-8"))
        if session_meta.get("key") != key:
            raise ValueError("Key mismatch for uploadId")
        part_path = session_dir / f"part-{part_number:05d}"
        part_path.write_bytes(chunk)
        etag = hashlib.md5(chunk).hexdigest()
        return {"partNumber": part_number, "etag": etag}

    def complete_multipart(self, key: str, upload_id: str, parts: list[dict[str, Any]]) -> dict[str, Any]:
        with self.lock:
            session_dir = self._staging_path(upload_id)
            session_file = session_dir / "session.json"
            if not session_file.is_file():
                raise FileNotFoundError("Unknown upload session")
            session_meta = json.loads(session_file.read_text(encoding="utf-8"))
            if session_meta.get("key") != key:
                raise ValueError("Key mismatch for uploadId")

            sorted_parts = sorted(parts, key=lambda p: int(p["partNumber"]))
            data_path, meta_path = self._object_paths(key)
            total_written = 0
            hasher = hashlib.md5()

            used_bytes = sum(p.stat().st_size for p in self.objects_dir.iterdir() if p.is_file() and not p.name.endswith(".meta.json"))
            staged_size = sum((session_dir / f"part-{int(p['partNumber']):05d}").stat().st_size for p in sorted_parts)
            if used_bytes + staged_size > self.quota_bytes:
                raise MemoryError("Quota exceeded")

            with data_path.open("wb") as out_fp:
                for p in sorted_parts:
                    part_file = session_dir / f"part-{int(p['partNumber']):05d}"
                    if not part_file.is_file():
                        raise FileNotFoundError(f"Missing part {p['partNumber']}")
                    raw = part_file.read_bytes()
                    if hashlib.md5(raw).hexdigest() != str(p["etag"]):
                        raise ValueError(f"ETag mismatch for part {p['partNumber']}")
                    out_fp.write(raw)
                    hasher.update(raw)
                    total_written += len(raw)

            etag = hasher.hexdigest()
            meta = {
                "key": key,
                "title": session_meta["title"],
                "filename": session_meta["filename"],
                "contentType": session_meta["contentType"],
                "size": total_written,
                "uploadedAt": session_meta["uploadedAt"],
                "etag": etag,
            }
            meta_path.write_text(json.dumps(meta, indent=2), encoding="utf-8")
            shutil.rmtree(session_dir, ignore_errors=True)
            return meta

    def abort_multipart(self, key: str, upload_id: str) -> None:
        session_dir = self._staging_path(upload_id)
        session_file = session_dir / "session.json"
        if session_file.is_file():
            session_meta = json.loads(session_file.read_text(encoding="utf-8"))
            if session_meta.get("key") != key:
                raise ValueError("Key mismatch")
        shutil.rmtree(session_dir, ignore_errors=True)

    def head_object(self, key: str) -> dict[str, Any] | None:
        data_path, meta_path = self._object_paths(key)
        if not data_path.is_file() or not meta_path.is_file():
            return None
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        meta["size"] = data_path.stat().st_size
        meta["dataPath"] = data_path
        return meta


class VaultHTTPServer(ThreadingHTTPServer):
    def __init__(
        self,
        server_address: tuple[str, int],
        handler_cls: type[BaseHTTPRequestHandler],
        *,
        store: LocalVaultStore,
        access_key: str = "",
        require_auth_for_read: bool = False,
        quiet: bool = False,
    ) -> None:
        self.store = store
        self.access_key = access_key.strip()
        self.require_auth_for_read = require_auth_for_read
        self.quiet = quiet
        super().__init__(server_address, handler_cls)


class VaultHandler(BaseHTTPRequestHandler):
    server: VaultHTTPServer

    def log_message(self, format: str, *args: object) -> None:
        if self.server.quiet:
            return
        super().log_message(format, *args)

    def _origin(self) -> str:
        host = self.headers.get("Host")
        if not host:
            addr, port = self.server.server_address[:2]
            host = f"{addr}:{port}"
        return f"http://{host}"

    def _authorized(self, is_write: bool, query_params: dict[str, list[str]]) -> bool:
        expected = self.server.access_key
        if not expected:
            return True
        if not is_write and not self.server.require_auth_for_read:
            return True
        hdr = (self.headers.get("X-Vault-Key") or "").strip()
        if hdr and hmac.compare_digest(hdr, expected):
            return True
        qry = ((query_params.get("key") or [""])[0]).strip()
        if qry and hmac.compare_digest(qry, expected):
            return True
        return False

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
        for k, v in _cors_headers().items():
            self.send_header(k, v)
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        if send_body and body:
            self.wfile.write(body)

    def _send_json(self, payload: dict[str, Any], status: int = HTTPStatus.OK) -> None:
        raw = (json.dumps(payload, indent=2) + "\n").encode("utf-8")
        self._send_bytes(raw, status=status, content_type="application/json; charset=utf-8")

    def _read_body(self) -> bytes:
        length = int(self.headers.get("Content-Length") or "0")
        if length <= 0:
            return b""
        return self.rfile.read(length)

    def _drain_body(self, max_bytes: int = 1024 * 1024) -> None:
        length = int(self.headers.get("Content-Length") or "0")
        if 0 < length <= max_bytes:
            self.rfile.read(length)

    def _render_ui_html(self) -> bytes:
        ui_js_path = REPO_ROOT / "vault-worker" / "src" / "ui.js"
        raw_js = ui_js_path.read_text(encoding="utf-8")
        start_marker = "return `"
        end_marker = "`;\n}"
        start = raw_js.find(start_marker)
        end = raw_js.rfind(end_marker)
        if start == -1 or end == -1:
            return b"<h1>PineVault 100 GB Simulator</h1>"
        html = raw_js[start + len(start_marker) : end]
        quota_gb = max(1, round(self.server.store.quota_bytes / (1024 * 1024 * 1024)))
        chunk_mb = max(1, round(self.server.store.chunk_size_bytes / (1024 * 1024)))
        auth_note = (
            "Đang bật mã bảo vệ Vault."
            if self.server.access_key
            else "Bạn có thể đặt Secret VAULT_ACCESS_KEY trên Cloudflare để khóa quyền tải lên."
        )
        html = html.replace("${quotaGb}", str(quota_gb))
        html = html.replace("${chunkSizeMb}", str(chunk_mb))
        html = re.sub(r'\$\{requiresAuth \? .*?\}', auth_note, html)
        return html.encode("utf-8")

    def _handle_stream(self, path: str, query_params: dict[str, list[str]], head_only: bool) -> None:
        if not self._authorized(False, query_params):
            self._send_bytes(b"Unauthorized", status=HTTPStatus.UNAUTHORIZED, content_type="text/plain")
            return
        key = urllib.parse.unquote(path[len("/stream/") :])
        if not is_safe_video_key(key):
            self._send_bytes(b"Invalid video key", status=HTTPStatus.BAD_REQUEST, content_type="text/plain")
            return

        obj = self.server.store.head_object(key)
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
            for k, v in _cors_headers().items():
                self.send_header(k, v)
            self.end_headers()
            return

        range_header = self.headers.get("Range")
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
            with data_path.open("rb") as fp:
                fp.seek(parsed["offset"])
                chunk = fp.read(parsed["length"])
            self._send_bytes(
                chunk,
                status=HTTPStatus.PARTIAL_CONTENT,
                content_type=ctype,
                extra_headers={
                    "Accept-Ranges": "bytes",
                    "Content-Range": f"bytes {parsed['start']}-{parsed['end']}/{total_size}",
                    "ETag": etag,
                },
            )
            return

        self._send_bytes(
            data_path.read_bytes(),
            status=HTTPStatus.OK,
            content_type=ctype,
            extra_headers={"Accept-Ranges": "bytes", "ETag": etag},
        )

    def do_OPTIONS(self) -> None:
        self.send_response(HTTPStatus.NO_CONTENT)
        for k, v in _cors_headers().items():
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
                    "service": "pinevault-100gb-simulator",
                    "quotaGb": round(self.server.store.quota_bytes / (1024 * 1024 * 1024), 4),
                    "chunkSizeMb": round(self.server.store.chunk_size_bytes / (1024 * 1024), 4),
                    "bucketBound": True,
                }
            )
            return
        if path == "/api/quota":
            if not self._authorized(False, params):
                self._send_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED)
                return
            self._send_json(self.server.store.quota_summary())
            return
        if path == "/api/videos":
            if not self._authorized(False, params):
                self._send_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED)
                return
            videos, _ = self.server.store.list_videos()
            self._send_json({"videos": videos, "quota": self.server.store.quota_summary()})
            return
        if path.startswith("/stream/"):
            self._handle_stream(path, params, head_only=False)
            return

        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)

        if not self._authorized(True, params):
            self._drain_body()
            self._send_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED)
            return

        try:
            body = json.loads(self._read_body().decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json({"error": "Invalid JSON body"}, status=HTTPStatus.BAD_REQUEST)
            return

        if path == "/api/uploads/init":
            filename = str(body.get("filename") or "video.mp4")
            title = str(body.get("title") or filename).strip()[:180] or filename
            content_type = str(body.get("contentType") or "")
            size = int(body.get("size") or 0)
            if size <= 0:
                self._send_json({"error": "Invalid declared file size"}, status=HTTPStatus.BAD_REQUEST)
                return
            ok, info = validate_video_file(filename, content_type)
            if not ok:
                self._send_json(info, status=HTTPStatus.BAD_REQUEST)
                return
            try:
                upload_id = self.server.store.init_multipart(
                    info["key"], title, info["filename"], info["contentType"], size
                )
            except MemoryError:
                self._send_json({"error": "Vượt quá hạn mức lưu trữ 100 GB."}, status=HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
                return
            self._send_json(
                {
                    "key": info["key"],
                    "uploadId": upload_id,
                    "chunkSizeBytes": self.server.store.chunk_size_bytes,
                }
            )
            return

        if path == "/api/uploads/complete":
            key = str(body.get("key") or "")
            upload_id = str(body.get("uploadId") or "")
            parts = body.get("parts") or []
            if not is_safe_video_key(key) or not upload_id or not parts:
                self._send_json({"error": "Invalid complete payload"}, status=HTTPStatus.BAD_REQUEST)
                return
            try:
                meta = self.server.store.complete_multipart(key, upload_id, parts)
            except MemoryError:
                self._send_json({"error": "Vượt quá hạn mức lưu trữ 100 GB."}, status=HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
                return
            except (FileNotFoundError, ValueError) as exc:
                self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
                return
            stream_path = f"/stream/{urllib.parse.quote(key, safe='')}"
            self._send_json(
                {
                    "ok": True,
                    "key": key,
                    "etag": meta["etag"],
                    "size": meta["size"],
                    "streamPath": stream_path,
                    "streamUrl": f"{self._origin()}{stream_path}",
                }
            )
            return

        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)

    def do_PUT(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)

        if not self._authorized(True, params):
            self._drain_body()
            self._send_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED)
            return

        if path == "/api/uploads/part":
            key = (params.get("key") or [""])[0]
            upload_id = (params.get("uploadId") or [""])[0]
            part_str = (params.get("partNumber") or ["0"])[0]
            try:
                part_num = int(part_str)
            except ValueError:
                part_num = 0
            if not is_safe_video_key(key) or not upload_id or part_num < 1 or part_num > 10000:
                self._drain_body()
                self._send_json({"error": "Invalid upload part parameters"}, status=HTTPStatus.BAD_REQUEST)
                return
            chunk = self._read_body()
            if not chunk:
                self._send_json({"error": "Missing part body"}, status=HTTPStatus.BAD_REQUEST)
                return
            try:
                res = self.server.store.upload_part(key, upload_id, part_num, chunk)
            except (FileNotFoundError, ValueError) as exc:
                self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
                return
            self._send_json(res)
            return

        if path == "/api/uploads/simple":
            raw_name = urllib.parse.unquote(self.headers.get("X-Video-Filename") or "video.mp4")
            raw_title = urllib.parse.unquote(self.headers.get("X-Video-Title") or raw_name)
            ok, info = validate_video_file(raw_name, self.headers.get("Content-Type") or "")
            if not ok:
                self._drain_body()
                self._send_json(info, status=HTTPStatus.BAD_REQUEST)
                return
            body = self._read_body()
            if not body:
                self._send_json({"error": "File trống"}, status=HTTPStatus.BAD_REQUEST)
                return
            try:
                meta = self.server.store.put_simple(
                    info["key"],
                    raw_title.strip()[:180] or info["filename"],
                    info["filename"],
                    info["contentType"],
                    body,
                )
            except MemoryError:
                self._send_json({"error": "Vượt quá hạn mức lưu trữ 100 GB."}, status=HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
                return
            stream_path = f"/stream/{urllib.parse.quote(info['key'], safe='')}"
            self._send_json(
                {
                    "ok": True,
                    "key": info["key"],
                    "size": meta["size"],
                    "etag": meta["etag"],
                    "streamPath": stream_path,
                    "streamUrl": f"{self._origin()}{stream_path}",
                }
            )
            return

        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)

    def do_DELETE(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        params = urllib.parse.parse_qs(parsed.query)

        if not self._authorized(True, params):
            self._send_json({"error": "Unauthorized"}, status=HTTPStatus.UNAUTHORIZED)
            return

        if path == "/api/uploads/abort":
            key = (params.get("key") or [""])[0]
            upload_id = (params.get("uploadId") or [""])[0]
            if not is_safe_video_key(key) or not upload_id:
                self._send_json({"error": "Invalid abort parameters"}, status=HTTPStatus.BAD_REQUEST)
                return
            try:
                self.server.store.abort_multipart(key, upload_id)
            except ValueError as exc:
                self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
                return
            self._send_json({"aborted": True, "key": key})
            return

        if path.startswith("/api/videos/"):
            key = urllib.parse.unquote(path[len("/api/videos/") :])
            if not is_safe_video_key(key):
                self._send_json({"error": "Invalid video key"}, status=HTTPStatus.BAD_REQUEST)
                return
            self.server.store.delete_video(key)
            self._send_json({"deleted": True, "key": key})
            return

        self._send_json({"error": "Not Found"}, status=HTTPStatus.NOT_FOUND)


def create_vault_server(
    host: str = "127.0.0.1",
    port: int = 8090,
    *,
    storage_dir: Path | None = None,
    quota_bytes: int = DEFAULT_QUOTA_BYTES,
    chunk_size_bytes: int = DEFAULT_CHUNK_SIZE_BYTES,
    access_key: str = "",
    require_auth_for_read: bool = False,
    quiet: bool = False,
) -> VaultHTTPServer:
    target_dir = storage_dir if storage_dir is not None else Path(tempfile.mkdtemp(prefix="pinevault-"))
    store = LocalVaultStore(target_dir, quota_bytes=quota_bytes, chunk_size_bytes=chunk_size_bytes)
    return VaultHTTPServer(
        (host, port),
        VaultHandler,
        store=store,
        access_key=access_key,
        require_auth_for_read=require_auth_for_read,
        quiet=quiet,
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run PineVault 100 GB local preview & test server.")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8090)
    parser.add_argument("--storage-dir", type=Path, default=REPO_ROOT / ".local_vault")
    parser.add_argument("--quota-gb", type=float, default=100.0)
    parser.add_argument("--access-key", default="")
    args = parser.parse_args(argv)

    server = create_vault_server(
        host=args.host,
        port=args.port,
        storage_dir=args.storage_dir,
        quota_bytes=int(args.quota_gb * 1024 * 1024 * 1024),
        access_key=args.access_key,
    )
    bind_host, bind_port = server.server_address[:2]
    print(f"PineVault local simulator listening on http://{bind_host}:{bind_port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down...")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
