from __future__ import annotations

import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .pipeline import run_pipeline


class WorkerHandler(BaseHTTPRequestHandler):
    def _send_json(self, code: int, body: dict) -> None:
        raw = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:
        if self.path == "/health":
            self._send_json(200, {"ok": True, "service": "pine-media-worker", "version": "1.0.0"})
            return
        self._send_json(404, {"ok": False, "error": "not_found"})

    def do_POST(self) -> None:
        if self.path != "/run":
            self._send_json(404, {"ok": False, "error": "not_found"})
            return
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            job = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            self._send_json(400, {"ok": False, "error": str(exc)})
            return
        result = run_pipeline(job)
        self._send_json(200 if result.get("ok") else 500, result)

    def log_message(self, format: str, *args) -> None:
        return


def serve_http() -> None:
    server = ThreadingHTTPServer(("127.0.0.1", 0), WorkerHandler)
    port = server.server_address[1]
    print(json.dumps({"type": "ready", "host": "127.0.0.1", "port": port}), flush=True)
    server.serve_forever()
