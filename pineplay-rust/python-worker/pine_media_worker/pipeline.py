from __future__ import annotations

import asyncio
import json
import os
import re
import subprocess
import urllib.request
from pathlib import Path
from typing import Any


def emit(payload: dict[str, Any]) -> None:
    print(json.dumps(payload, ensure_ascii=False), flush=True)


def emit_progress(step: str, percent: int, message: str) -> None:
    emit({"type": "progress", "step": step, "percent": percent, "message": message})


def dims_for_aspect(aspect_ratio: str, preset: str) -> tuple[int, int]:
    if preset == "proxy_preview":
        if aspect_ratio == "9:16":
            return (540, 960)
        if aspect_ratio == "1:1":
            return (640, 640)
        return (854, 480)
    if preset == "master_nvenc_4k":
        if aspect_ratio == "9:16":
            return (2160, 3840)
        if aspect_ratio == "1:1":
            return (2160, 2160)
        return (3840, 2160)
    if aspect_ratio == "9:16":
        return (1080, 1920)
    if aspect_ratio == "1:1":
        return (1080, 1080)
    return (1920, 1080)


def probe_duration(path: str) -> float:
    try:
        out = subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-show_entries",
                "format=duration",
                "-of",
                "default=noprint_wrappers=1:nokey=1",
                path,
            ],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        return max(1.0, float(out))
    except Exception:
        return 5.0


def generate_script_via_ollama(prompt: str, ollama_url: str, model: str, max_words: int = 85) -> str:
    url = f"{ollama_url.rstrip('/')}/api/chat"
    system_prompt = (
        "Bạn là biên kịch video ngắn tiếng Việt chuyên nghiệp. "
        f"Viết lời thuyết minh tự nhiên, ngắn gọn khoảng {max_words} từ, KHÔNG dùng markdown, KHÔNG tiêu đề."
    )
    body = json.dumps(
        {
            "model": model,
            "stream": False,
            "keep_alive": "90s",
            "options": {"temperature": 0.4, "num_ctx": 2048, "num_batch": 128},
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": prompt},
            ],
        }
    ).encode("utf-8")
    req = urllib.request.Request(url, data=body, headers={"Content-Type": "application/json"}, method="POST")
    with urllib.request.urlopen(req, timeout=45) as resp:
        data = json.loads(resp.read().decode("utf-8"))
        text = str(data.get("message", {}).get("content", "")).strip()
        text = re.sub(r"<tool_call>.*?</tool_call>", "", text, flags=re.S).strip()
        return text or prompt


def format_srt_ts(seconds: float) -> str:
    ms_total = max(0, int(round(seconds * 1000)))
    h, rem = divmod(ms_total, 3600_000)
    m, rem = divmod(rem, 60_000)
    s, ms = divmod(rem, 1000)
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


def build_fallback_srt(text: str, duration_sec: float) -> str:
    raw_parts = [p.strip() for p in re.split(r"(?<=[.!?;\n])\s+", text.strip()) if p.strip()]
    if not raw_parts:
        raw_parts = [text.strip() or "PinePlay v1.0.0"]
    total_chars = max(1, sum(len(p) for p in raw_parts))
    cur = 0.0
    lines: list[str] = []
    for idx, part in enumerate(raw_parts, start=1):
        seg = max(0.8, duration_sec * (len(part) / total_chars))
        end = min(duration_sec, cur + seg)
        if idx == len(raw_parts):
            end = duration_sec
        lines.append(f"{idx}\n{format_srt_ts(cur)} --> {format_srt_ts(end)}\n{part}\n")
        cur = end
    return "\n".join(lines)


def srt_to_ass(srt_text: str, width: int, height: int, style: str) -> str:
    if style == "documentary":
        font_size, bold, colour, outline, margin_v = max(24, width // 26), 0, "&H00FFFFFF", 2, max(36, height // 14)
    elif style == "minimal":
        font_size, bold, colour, outline, margin_v = max(22, width // 28), 0, "&H00F2F2F2", 1, max(32, height // 16)
    else:
        font_size, bold, colour, outline, margin_v = max(30, width // 18), -1, "&H0000F5FF", 3, max(48, height // 8)

    header = (
        "[Script Info]\n"
        "ScriptType: v4.00+\n"
        f"PlayResX: {width}\n"
        f"PlayResY: {height}\n\n"
        "[V4+ Styles]\n"
        "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n"
        f"Style: Default,Segoe UI,{font_size},{colour},&H00FFFFFF,&H00000000,&H80000000,{bold},0,0,0,100,100,0,0,1,{outline},1,2,32,32,{margin_v},1\n\n"
        "[Events]\n"
        "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
    )

    def ts_to_ass(ts: str) -> str:
        t = ts.strip().replace(",", ".")
        p = t.split(":")
        if len(p) != 3:
            return "0:00:00.00"
        sec, _, frac = p[2].partition(".")
        return f"{int(p[0])}:{int(p[1]):02d}:{int(sec):02d}.{(frac + '00')[:2]}"

    rows: list[str] = []
    for block in srt_text.replace("\r\n", "\n").split("\n\n"):
        lines = [ln.strip() for ln in block.splitlines() if ln.strip()]
        if len(lines) < 2:
            continue
        ts_idx = 0 if "-->" in lines[0] else 1
        if ts_idx >= len(lines) or "-->" not in lines[ts_idx]:
            continue
        s_raw, e_raw = lines[ts_idx].split("-->", 1)
        txt = r"\N".join(lines[ts_idx + 1 :])
        rows.append(f"Dialogue: 0,{ts_to_ass(s_raw)},{ts_to_ass(e_raw)},Default,,0,0,0,,{txt}")
    return header + "\n".join(rows) + "\n"


async def synthesize_edge_tts(
    text: str,
    voice: str,
    rate: str,
    pitch: str,
    audio_path: Path,
) -> tuple[str, str, str | None]:
    import edge_tts

    is_vi = voice.lower().startswith("vi-")
    vi_candidates: list[str] = []
    if is_vi:
        vi_candidates.append(voice)
        for fb_vi in ("vi-VN-HoaiMyNeural", "vi-VN-NamMinhNeural"):
            if fb_vi not in vi_candidates:
                vi_candidates.append(fb_vi)
        attempts_plan: list[tuple[str, int, bool]] = [(v, 3, False) for v in vi_candidates]
        attempts_plan.append(("en-US-AriaNeural", 2, True))
    else:
        attempts_plan = [(voice, 3, False), ("en-US-AriaNeural", 2, False)]

    last_err: Exception | None = None
    vi_failures = 0
    for v, max_tries, is_en_fallback in attempts_plan:
        for attempt in range(1, max_tries + 1):
            try:
                communicate = edge_tts.Communicate(
                    text=text, voice=v, rate=rate or "+0%", pitch=pitch or "+0Hz"
                )
                submaker = edge_tts.SubMaker()
                chunks_audio = 0
                with open(audio_path, "wb") as f:
                    async for chunk in communicate.stream():
                        ctype = chunk.get("type")
                        if ctype == "audio":
                            f.write(chunk["data"])
                            chunks_audio += len(chunk["data"])
                        elif ctype in ("WordBoundary", "SentenceBoundary"):
                            try:
                                submaker.feed(chunk)
                            except Exception:
                                pass
                if chunks_audio == 0:
                    raise RuntimeError(f"edge-tts returned 0 audio bytes for {v}")
                srt_text = ""
                if hasattr(submaker, "get_srt"):
                    try:
                        srt_text = submaker.get_srt() or ""
                    except Exception:
                        srt_text = ""
                warning: str | None = None
                if is_vi and is_en_fallback:
                    warning = (
                        f"Cảnh báo: Giọng tiếng Việt ({voice}) tạm lỗi kết nối Edge-TTS sau "
                        f"{vi_failures} lần thử; đã tạm dùng {v}. Hãy kiểm tra mạng hoặc thử lại."
                    )
                return srt_text, f"edge-tts ({v})", warning
            except Exception as exc:
                last_err = exc
                if is_vi and not is_en_fallback:
                    vi_failures += 1
                await asyncio.sleep(0.8)

    raise RuntimeError(str(last_err) if last_err else "edge-tts failed")


def escape_ffmpeg_path(p: Path) -> str:
    return str(p).replace("\\", "/").replace(":", r"\:").replace("'", r"\'")


def has_nvenc() -> bool:
    try:
        out = subprocess.check_output(["ffmpeg", "-hide_banner", "-encoders"], stderr=subprocess.DEVNULL, text=True)
        return "h264_nvenc" in out
    except Exception:
        return False


def run_pipeline(job: dict[str, Any]) -> dict[str, Any]:
    mode = str(job.get("mode", "prompt"))
    prompt = str(job.get("prompt", "")).strip()
    script_text = str(job.get("script_text") or "").strip()
    source_video = str(job.get("source_video") or "").strip()
    voice = str(job.get("voice") or "vi-VN-HoaiMyNeural").strip()
    rate = str(job.get("rate") or "+0%").strip()
    pitch = str(job.get("pitch") or "+0Hz").strip()
    aspect_ratio = str(job.get("aspect_ratio") or "9:16").strip()
    subtitle_style = str(job.get("subtitle_style") or "tiktok").strip()
    preset = str(job.get("preset") or "proxy_preview").strip()
    broll_paths = [str(p) for p in (job.get("broll_paths") or []) if p and Path(str(p)).exists()]
    bgm_path = str(job.get("bgm_path") or "").strip()
    ollama_url = str(job.get("ollama_url") or "http://127.0.0.1:11434")
    ollama_model = str(job.get("ollama_model") or "pinecore-9b-v2")
    allow_ollama = bool(job.get("allow_ollama", True))

    out_path = Path(str(job.get("output_path") or "output.mp4")).resolve()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    audio_path = out_path.with_suffix(".mp3")
    srt_path = out_path.with_suffix(".srt")
    ass_path = out_path.with_suffix(".ass")

    try:
        # 1. Script
        emit_progress("script", 12, "Đang chuẩn bị kịch bản...")
        if mode == "script" and script_text:
            if Path(script_text).is_file():
                final_script = Path(script_text).read_text(encoding="utf-8").strip()
            else:
                final_script = script_text
        elif mode == "narrate_video" and source_video and Path(source_video).exists():
            src_dur = probe_duration(source_video)
            target_words = max(15, min(140, int(src_dur * 2.3)))
            if allow_ollama:
                try:
                    final_script = generate_script_via_ollama(prompt or "Thuyết minh video này", ollama_url, ollama_model, target_words)
                except Exception:
                    final_script = script_text or prompt or "Thuyết minh video tạo bởi PinePlay."
            else:
                final_script = script_text or prompt
        else:
            if allow_ollama and prompt:
                try:
                    final_script = generate_script_via_ollama(prompt, ollama_url, ollama_model, 70)
                except Exception:
                    final_script = script_text or prompt
            else:
                final_script = script_text or prompt or "PinePlay v1.0.0"

        # 2. TTS
        emit_progress("tts", 35, f"Đang tạo giọng nói AI ({voice})...")
        srt_raw, tts_engine, fallback_warning = asyncio.run(
            synthesize_edge_tts(final_script, voice, rate, pitch, audio_path)
        )
        if fallback_warning:
            emit_progress("tts", 48, fallback_warning)
        duration_sec = probe_duration(str(audio_path))

        # 3. Subtitles
        emit_progress("subtitles", 58, "Đang tạo phụ đề SRT & ASS...")
        if not srt_raw.strip():
            srt_raw = build_fallback_srt(final_script, duration_sec)
        srt_path.write_text(srt_raw, encoding="utf-8")
        width, height = dims_for_aspect(aspect_ratio, preset)
        ass_text = srt_to_ass(srt_raw, width, height, subtitle_style)
        ass_path.write_text(ass_text, encoding="utf-8")

        # 4. B-roll / Base visual
        emit_progress("broll", 74, "Đang ghép hình nền / B-roll...")
        esc_ass = escape_ffmpeg_path(ass_path)
        inputs: list[str] = []
        filter_parts: list[str] = []

        if mode == "narrate_video" and source_video and Path(source_video).exists():
            inputs.extend(["-stream_loop", "-1", "-t", f"{duration_sec:.2f}", "-i", source_video])
            filter_parts.append(
                f"[0:v]scale={width}:{height}:force_original_aspect_ratio=increase,crop={width}:{height},setsar=1,ass='{esc_ass}'[v_out]"
            )
        elif broll_paths:
            first = broll_paths[0]
            if Path(first).suffix.lower() in (".png", ".jpg", ".jpeg", ".webp"):
                inputs.extend(["-loop", "1", "-t", f"{duration_sec:.2f}", "-i", first])
            else:
                inputs.extend(["-stream_loop", "-1", "-t", f"{duration_sec:.2f}", "-i", first])
            filter_parts.append(
                f"[0:v]scale={width}:{height}:force_original_aspect_ratio=increase,crop={width}:{height},setsar=1,ass='{esc_ass}'[v_out]"
            )
        else:
            # Smooth dark motion gradient background using FFmpeg lavfi
            inputs.extend(
                [
                    "-f",
                    "lavfi",
                    "-i",
                    f"gradients=s={width}x{height}:c0=0x0b1224:c1=0x172554:c2=0x0f172a:d={duration_sec:.2f}:r=30:speed=0.04",
                ]
            )
            filter_parts.append(f"[0:v]ass='{esc_ass}'[v_out]")

        # Audio input (voiceover + optional ducked BGM)
        inputs.extend(["-i", str(audio_path)])
        if bgm_path and Path(bgm_path).exists():
            inputs.extend(["-stream_loop", "-1", "-t", f"{duration_sec:.2f}", "-i", bgm_path])
            filter_parts.append(
                "[1:a]volume=1.0[voice];[2:a]volume=-14dB[bgm];[voice][bgm]amix=inputs=2:duration=first,loudnorm=I=-14:TP=-1.5:LRA=11[a_out]"
            )
        else:
            filter_parts.append("[1:a]loudnorm=I=-14:TP=-1.5:LRA=11[a_out]")

        filter_complex = ";".join(filter_parts)

        # 5. Render
        emit_progress("render", 88, f"Đang xuất video ({preset})...")
        use_nvenc = preset in ("master_nvenc_1080p", "master_nvenc_4k") and has_nvenc()
        ffmpeg_threads = max(1, int(job.get("ffmpeg_threads") or 4))
        win_flags = 0x08004000 if os.name == "nt" else 0  # CREATE_NO_WINDOW | BELOW_NORMAL_PRIORITY_CLASS

        def run_ffmpeg(nvenc: bool) -> subprocess.CompletedProcess[str]:
            cmd = [
                "ffmpeg", "-y", "-threads", str(ffmpeg_threads), "-hide_banner", "-loglevel", "error",
                *inputs, "-filter_complex", filter_complex, "-map", "[v_out]", "-map", "[a_out]",
            ]
            if nvenc:
                cmd.extend(["-c:v", "h264_nvenc", "-preset", "p5", "-b:v", "28M" if preset == "master_nvenc_4k" else "10M"])
            else:
                cmd.extend(["-c:v", "libx264", "-preset", "ultrafast" if preset == "proxy_preview" else "medium", "-crf", "26" if preset == "proxy_preview" else "20"])
            cmd.extend(["-c:a", "aac", "-b:a", "192k", "-pix_fmt", "yuv420p", "-shortest", "-movflags", "+faststart", str(out_path)])
            return subprocess.run(cmd, capture_output=True, text=True, creationflags=win_flags)

        proc = run_ffmpeg(use_nvenc)
        used_encoder = "h264_nvenc" if use_nvenc else "libx264"
        if proc.returncode != 0 and use_nvenc:
            proc = run_ffmpeg(False)
            used_encoder = "libx264_fallback"
        if proc.returncode != 0:
            # Fallback if lavfi gradients filter unavailable in older builds
            if not broll_paths and mode != "narrate_video":
                inputs[3] = f"color=c=#0b1224:s={width}x{height}:d={duration_sec:.2f}:r=30"
                proc = run_ffmpeg(False)
                used_encoder = "libx264_solid"
        if proc.returncode != 0:
            err = {"ok": False, "type": "result", "error": proc.stderr.strip() or "FFmpeg render failed"}
            emit(err)
            return err

        emit_progress("render", 100, "Hoàn tất xuất video AI!")
        res = {
            "ok": True,
            "type": "result",
            "output_path": str(out_path),
            "audio_path": str(audio_path),
            "srt_path": str(srt_path),
            "script": final_script,
            "duration_sec": round(duration_sec, 2),
            "voice": voice,
            "tts_engine": tts_engine,
            "fallback_warning": fallback_warning,
            "encoder": used_encoder,
            "width": width,
            "height": height,
        }
        emit(res)
        return res
    except Exception as exc:
        err = {"ok": False, "type": "result", "error": str(exc)}
        emit(err)
        return err
