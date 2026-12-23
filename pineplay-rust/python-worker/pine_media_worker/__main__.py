from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
from pathlib import Path

from .pipeline import run_pipeline
from .server import serve_http


def _default_output_dir() -> Path:
    local = os.environ.get("LOCALAPPDATA")
    if local:
        p = Path(local) / "PinePlay" / "outputs"
    else:
        p = Path(tempfile.gettempdir()) / "PinePlay" / "outputs"
    p.mkdir(parents=True, exist_ok=True)
    return p


def main() -> int:
    parser = argparse.ArgumentParser(description="PinePlay Media Worker v1.0.0")
    parser.add_argument("--job-json", type=str, help="Path to JSON job spec")
    parser.add_argument("--self-test", action="store_true", help="Run Edge-TTS + FFmpeg self-test")
    parser.add_argument("--output-dir", type=str, help="Override output directory for self-test")
    parser.add_argument("--serve", action="store_true", help="Start local HTTP JSON server on dynamic port")
    args = parser.parse_args()

    if args.serve:
        serve_http()
        return 0

    if args.self_test:
        out_dir = Path(args.output_dir) if args.output_dir else _default_output_dir()
        out_dir.mkdir(parents=True, exist_ok=True)
        job = {
            "mode": "script",
            "prompt": "Self-test PinePlay v1.0.0",
            "script_text": "Xin chào! PinePlay phiên bản một chấm không đã sẵn sàng tạo video tự động.",
            "voice": "vi-VN-HoaiMyNeural",
            "rate": "+0%",
            "pitch": "+0Hz",
            "aspect_ratio": "9:16",
            "subtitle_style": "tiktok",
            "preset": "proxy_preview",
            "output_path": str(out_dir / "selftest_v1.mp4"),
            "allow_ollama": False,
        }
        result = run_pipeline(job)
        return 0 if result.get("ok") else 1

    if not args.job_json:
        print(json.dumps({"ok": False, "type": "error", "error": "Missing --job-json or --self-test"}, ensure_ascii=False), flush=True)
        return 2

    job_path = Path(args.job_json)
    job = json.loads(job_path.read_text(encoding="utf-8"))
    result = run_pipeline(job)
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
