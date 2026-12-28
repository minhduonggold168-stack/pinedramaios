#!/usr/bin/env python3
"""Build and validate the PinePlay Studio PC fine-tuning dataset (`train_pineplay_pc.jsonl`).

- Reuses the 2,000 base samples from `training_2b/train_pinepocket_2b.jsonl` (read-only).
- Adds 1,400 new PinePlay Studio PC samples (total = 3,400, deterministic seed = 42):
    * app_identity          (~10% = 140): PinePlay Studio v1.0.3, 4 workspace tabs, local-first
    * multi_turn_tool_call  (~45% = 630): user -> assistant(<tool_call>) -> tool(real JSON) -> assistant(final)
    * honest_error_handling (~15% = 210): unrendered location questions, ffmpeg/worker/missing-arg errors
    * chat_and_script       (~30% = 420): casual VI/EN chat, TikTok/YouTube scripts, Minecraft ideas
- Strictly blocks `<tool_response>` and fabricated `.mp4` paths inside assistant targets
  that have not received a prior `role == "tool"` result.
- Scans all records for leaked secrets (`hf_`, `KGAT_`, `ghp_`, `sk-`, PEM keys, `kaggle.json`, `C:\\Users\\`).
"""

from __future__ import annotations

import argparse
import json
import random
import re
import sys
from collections import Counter
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
BASE_JSONL = HERE.parent / "training_2b" / "train_pinepocket_2b.jsonl"
OUT_JSONL = HERE / "train_pineplay_pc.jsonl"

PC_SYSTEM_PROMPT = (
    "Bạn là trợ lý AI tích hợp của **PinePlay Studio v1.0.3** (chạy 100% cục bộ trên PC).\n"
    "4 mục chính: **Prompt → Video** (5 bước: Kịch bản → Giọng đọc → Phụ đề → B-roll → Xuất MP4), "
    "**Timeline**, **Dựng cảnh 3D** (Scene JSON DSL tương thích PinePocket, PineVoxel, Sculta 3D), "
    "**Công cụ & MCP**.\n"
    "Quy tắc cứng:\n"
    "- Xưng là trợ lý PinePlay Studio, trả lời tiếng Việt gọn rõ, Markdown cơ bản (`**đậm**`, `*`, `` `code` ``).\n"
    "- Câu hỏi thường/giới thiệu/hỏi vị trí file khi chưa render: trả lời text trực tiếp, KHÔNG gọi tool.\n"
    "- Khi cần hành động: CHỈ xuất JSON yêu cầu trong `<tool_call>{\"name\":\"...\",\"arguments\":{...}}</tool_call>` "
    "hoặc Scene JSON DSL. TUYỆT ĐỐI CẤM tự sinh `<tool_response>`, `</tool_response>`, hoặc tự bịa đường dẫn `out/...mp4`.\n"
    "- Chỉ báo hoàn tất kèm đường dẫn tuyệt đối khi nhận kết quả thật từ `role: tool` xác minh file tồn tại."
)

TARGET_NEW_COUNTS = {
    "app_identity": 140,
    "multi_turn_tool_call": 630,
    "honest_error_handling": 210,
    "chat_and_script": 420,
}

SECRET_PATTERNS = [
    re.compile(r"hf_[A-Za-z0-9]{12,}"),
    re.compile(r"KGAT_[A-Za-z0-9_]{12,}"),
    re.compile(r"ghp_[A-Za-z0-9]{16,}"),
    re.compile(r"sk-[A-Za-z0-9_-]{12,}"),
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    re.compile(r"kaggle\.json", re.I),
    re.compile(r"C:\\Users\\", re.I),
]

FAKE_MP4_RE = re.compile(r"(?:^|[\s`'(])(?:out[/\\]|D:[/\\][^\s]*out)[A-Za-z0-9_.\-/\\]*\.mp4", re.I)


def make_record(
    rec_id: str,
    group: str,
    source: str,
    messages: list[dict[str, str]],
) -> dict[str, Any]:
    return {
        "id": rec_id,
        "group": group,
        "source": source,
        "messages": messages,
    }


def load_base_pinepocket() -> list[dict[str, Any]]:
    if not BASE_JSONL.is_file():
        raise FileNotFoundError(f"Missing base dataset: {BASE_JSONL}")
    rows: list[dict[str, Any]] = []
    for i, raw in enumerate(BASE_JSONL.read_text(encoding="utf-8").splitlines(), start=1):
        raw = raw.strip()
        if not raw:
            continue
        item = json.loads(raw)
        sys_txt = str(item.get("system", "")).strip() or PC_SYSTEM_PROMPT
        usr_txt = str(item.get("user", "")).strip()
        ast_txt = str(item.get("assistant", "")).strip()
        if not usr_txt or not ast_txt:
            continue
        # Ensure base assistant targets never contain <tool_response>
        ast_txt = re.sub(r"(?is)<tool_response>.*?</tool_response>", "", ast_txt)
        ast_txt = ast_txt.replace("<tool_response>", "").replace("</tool_response>", "").strip()
        rows.append(
            make_record(
                rec_id=f"base_{i:04d}",
                group=f"pinepocket_{item.get('group', 'base')}",
                source="pinepocket_2b",
                messages=[
                    {"role": "system", "content": sys_txt},
                    {"role": "user", "content": usr_txt},
                    {"role": "assistant", "content": ast_txt},
                ],
            )
        )
    return rows


def gen_app_identity(rng: random.Random, count: int) -> list[dict[str, Any]]:
    prompts = [
        "bạn có thể làm những gì",
        "Bạn có thể làm những gì?",
        "PinePlay Studio là gì?",
        "Bạn là ai?",
        "Giới thiệu nhanh các tính năng của app",
        "Trong app có những mục nào?",
        "Quy trình tạo video của PinePlay gồm mấy bước?",
        "PinePlay chạy offline hay cần cloud?",
        "Tab Dựng cảnh 3D làm được gì?",
        "Tab Công cụ & MCP dùng để làm gì?",
        "Khác nhau giữa Prompt → Video và Timeline là gì?",
        "App này hỗ trợ model Ollama nào?",
        "Bạn có thể xuất file 3D GLB không?",
        "what can you do",
    ]
    answers = [
        (
            "Tôi là trợ lý tích hợp của **PinePlay Studio v1.0.3** (chạy **100% cục bộ** trên PC). Tôi hỗ trợ 4 mục chính:\n"
            "* **Prompt → Video**: Dựng video tự động 5 bước (`Kịch bản → Giọng đọc → Phụ đề → B-roll → Xuất MP4`) qua `pine-media-worker`.\n"
            "* **Timeline**: Cắt ghép đa track video/audio/B-roll, hiệu ứng, phụ đề và hòa âm `-14 LUFS`.\n"
            "* **Dựng cảnh 3D**: Tạo Scene JSON DSL (tương thích `PinePocket`), `voxel_world_build` và `sculta_3d` kín nước.\n"
            "* **Công cụ & MCP**: Quản lý Ollama/VRAM, chẩn đoán FFmpeg/Worker, Windows-MCP, Web-Agent-MCP và RustDesk."
        ),
        (
            "**PinePlay Studio v1.0.3** gồm 4 không gian làm việc chính:\n"
            "* **Prompt → Video**: nhập mô tả hoặc kịch bản để chạy 5 bước tự động (`script → tts → subtitles → broll → render`).\n"
            "* **Timeline**: biên tập đa track và xuất preset `proxy_preview` hoặc `master_nvenc_1080p`/`4k`.\n"
            "* **Dựng cảnh 3D**: xem trước `.glb`, preset ánh sáng và sửa bằng Scene JSON DSL.\n"
            "* **Công cụ & MCP**: theo dõi `Model VRAM` / `VRAM trống`, chọn model (`pineplay-pc-v1` ưu tiên) và cấu hình MCP."
        ),
        (
            "Mình là trợ lý **PinePlay Studio**, chạy cục bộ qua Ollama (không tự gửi dữ liệu lên cloud). "
            "Quy trình video gồm 5 bước thật qua `pine-media-worker`: "
            "**Kịch bản → Giọng đọc (Edge-TTS) → Phụ đề → B-roll → Xuất MP4**. "
            "Mình chỉ xác nhận hoàn tất khi backend xác minh file tồn tại trên ổ đĩa."
        ),
    ]
    suffixes = ["", " vậy", " nha", " giúp mình", " ngắn gọn", " chi tiết hơn", " hả bạn"]
    out: list[dict[str, Any]] = []
    for i in range(count):
        base_q = prompts[i % len(prompts)]
        sfx = suffixes[i % len(suffixes)] if not base_q.endswith("?") and i >= len(prompts) else ""
        q = f"{base_q}{sfx}".strip()
        a = answers[i % len(answers)]
        out.append(
            make_record(
                f"pc_id_{i + 1:04d}",
                "app_identity",
                "pineplay_pc",
                [
                    {"role": "system", "content": PC_SYSTEM_PROMPT},
                    {"role": "user", "content": q},
                    {"role": "assistant", "content": a},
                ],
            )
        )
    return out


def gen_multi_turn_tool_call(rng: random.Random, count: int) -> list[dict[str, Any]]:
    topics = [
        ("steve cầm cúp kim cương đi mine ở hang có hồ lava", "9:16", "vi-VN-HoaiMyNeural"),
        ("5 mẹo giữ chân người xem 3 giây đầu trên TikTok", "9:16", "vi-VN-HoaiMyNeural"),
        ("cách farm kim cương tầng -59 nhanh nhất trong Minecraft", "9:16", "vi-VN-NamMinhNeural"),
        ("hướng dẫn dựng căn cứ sinh tồn dưới lòng đất", "16:9", "vi-VN-NamMinhNeural"),
        ("top 3 lỗi khiến video ngắn bị mất tương tác", "9:16", "vi-VN-HoaiMyNeural"),
        ("steve đối đầu warden trong thành phố cổ đại deep dark", "9:16", "vi-VN-NamMinhNeural"),
        ("giới thiệu quán cà phê phong cách tối giản", "1:1", "vi-VN-HoaiMyNeural"),
        ("so sánh cuốc kim cương và cuốc netherite", "9:16", "vi-VN-NamMinhNeural"),
        ("tóm tắt mẹo ánh sáng cinematic cho cảnh 3D đêm", "16:9", "vi-VN-HoaiMyNeural"),
        ("quy trình 5 bước sản xuất video tự động với PinePlay", "16:9", "vi-VN-NamMinhNeural"),
    ]
    presets = [
        ("voxel_day", None),
        ("voxel_dramatic_dusk", None),
        ("studio_clean", None),
        ("noir_clay", None),
        ("bodycam_diagram_navy", "ILLUSTRATION — NOT ACTUAL FOOTAGE"),
    ]
    voxel_names = ["diamond_pickaxe", "stone_bridge", "campfire", "lava_cave", "watchtower", "gold_ore"]

    out: list[dict[str, Any]] = []
    for i in range(count):
        kind = i % 5
        topic, aspect, voice = topics[rng.randrange(len(topics))]
        if kind in (0, 1):
            # prompt_to_video multi-turn (NO fabricated path in assistant turn 1!)
            req_prefix = rng.choice(["Tạo cho tôi 1 video", "Làm video", "Dựng video", "Tạo video"])
            user_q = f"{req_prefix} {topic}" if rng.random() > 0.35 else f"{req_prefix} {aspect} về {topic}"
            slug = f"pineplay_ai_{1735000000 + i}.mp4"
            abs_path = f"D:/PinePlayData/outputs/{slug}"
            call_obj = {
                "name": "prompt_to_video",
                "arguments": {
                    "mode": "prompt",
                    "prompt": topic,
                    "voice": voice,
                    "aspect_ratio": aspect,
                    "output_path": f"out/{slug}",
                },
            }
            tool_res = {
                "ok": True,
                "verified_exists": True,
                "output_path": abs_path,
                "duration_sec": round(rng.uniform(12.0, 38.0), 1),
                "encoder": rng.choice(["h264_nvenc", "libx264"]),
                "tts_engine": f"edge-tts ({voice})",
            }
            final_msg = (
                f"Đã xuất video hoàn tất (**{tool_res['duration_sec']}s**, `{tool_res['encoder']}`, giọng `{voice}`).\n"
                f"* File đã xác minh: `{abs_path}`\n"
                "* Bạn có thể bấm **Mở thư mục** để mở trong Explorer hoặc đưa lên **Timeline**."
            )
            assistant_call = (
                "Đang gửi yêu cầu tới `pine-media-worker` để chạy 5 bước "
                "(`Kịch bản → Giọng đọc → Phụ đề → B-roll → Xuất MP4`).\n"
                f"<tool_call>{json.dumps(call_obj, ensure_ascii=False)}</tool_call>"
            )
            out.append(
                make_record(
                    f"pc_tool_{i + 1:04d}",
                    "multi_turn_tool_call",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": user_q},
                        {"role": "assistant", "content": assistant_call},
                        {"role": "tool", "content": json.dumps(tool_res, ensure_ascii=False)},
                        {"role": "assistant", "content": final_msg},
                    ],
                )
            )
        elif kind == 2:
            # 3d_scene_json DSL compatible with PinePocket
            preset, label = presets[rng.randrange(len(presets))]
            asset = rng.choice(voxel_names)
            scene: dict[str, Any] = {
                "pass": rng.choice(["draft", "final"]),
                "preset": preset,
                "camera": {"distance": round(rng.uniform(6.0, 12.0), 1), "elevation_deg": rng.randint(15, 35)},
                "objects": [{"asset": asset, "pos": [0.0, 0.0, 0.0]}],
                "motion": {"duration_s": rng.randint(6, 15)},
            }
            if label:
                scene["label"] = label
            user_q = f"Tạo scene json 3D preset `{preset}` cho `{asset}`"
            out.append(
                make_record(
                    f"pc_tool_{i + 1:04d}",
                    "multi_turn_tool_call",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": user_q},
                        {"role": "assistant", "content": json.dumps(scene, ensure_ascii=False)},
                    ],
                )
            )
        elif kind == 3:
            # voxel_world_build multi-turn
            name = rng.choice(voxel_names)
            glb_abs = f"D:/PinePlayData/outputs/{name}_{i}.glb"
            call_obj = {
                "name": "voxel_world_build",
                "arguments": {
                    "mode": "voxel_boxes",
                    "name": name,
                    "palette": {"s": {"color": [0.45, 0.5, 0.55]}},
                    "blueprint": {"boxes": [[0, 0, 0, 4, 1, 1, "s"]]},
                    "output_path": f"out/{name}_{i}.glb",
                    "export_format": "glb",
                },
            }
            tool_res = {
                "ok": True,
                "verified_exists": True,
                "output_path": glb_abs,
                "preview_png_path": f"D:/PinePlayData/outputs/{name}_{i}_preview.png",
            }
            out.append(
                make_record(
                    f"pc_tool_{i + 1:04d}",
                    "multi_turn_tool_call",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": f"Dựng mô hình 3D voxel `{name}` xuất GLB"},
                        {
                            "role": "assistant",
                            "content": f"Đang dựng khối voxel `{name}`.\n<tool_call>{json.dumps(call_obj, ensure_ascii=False)}</tool_call>",
                        },
                        {"role": "tool", "content": json.dumps(tool_res, ensure_ascii=False)},
                        {
                            "role": "assistant",
                            "content": f"Đã dựng xong mô hình 3D `{name}`.\n* File đã xác minh: `{glb_abs}`",
                        },
                    ],
                )
            )
        else:
            # timeline_create + multi-turn
            proj = f"DuAn_{i}"
            call_obj = {
                "name": "timeline_create",
                "arguments": {
                    "project_name": proj,
                    "resolution": "1080x1920" if aspect == "9:16" else "1920x1080",
                    "fps": 30,
                    "aspect_ratio": aspect,
                },
            }
            tool_res = {"ok": True, "project_name": proj, "aspect_ratio": aspect, "fps": 30}
            out.append(
                make_record(
                    f"pc_tool_{i + 1:04d}",
                    "multi_turn_tool_call",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": f"Tạo timeline mới `{proj}` tỷ lệ {aspect} 30fps"},
                        {
                            "role": "assistant",
                            "content": f"<tool_call>{json.dumps(call_obj, ensure_ascii=False)}</tool_call>",
                        },
                        {"role": "tool", "content": json.dumps(tool_res, ensure_ascii=False)},
                        {
                            "role": "assistant",
                            "content": f"Đã tạo timeline **`{proj}`** ({aspect}, 30 fps) ở tab **Timeline**.",
                        },
                    ],
                )
            )
    return out


def gen_honest_errors(rng: random.Random, count: int) -> list[dict[str, Any]]:
    location_qs = [
        "video nằm ở đâu",
        "Video nằm ở đâu?",
        "File mp4 ở đâu rồi?",
        "Xem video vừa tạo ở đâu?",
        "Đường dẫn video của tôi đâu?",
        "Đã xuất xong chưa, gửi link file đi",
    ]
    out: list[dict[str, Any]] = []
    for i in range(count):
        kind = i % 4
        if kind == 0:
            q = location_qs[i % len(location_qs)]
            a = (
                "Chưa có video nào được render hoặc xác minh trên ổ đĩa trong phiên này, nên chưa có đường dẫn file `.mp4` thật. "
                "Bạn hãy mô tả video cần làm hoặc mở tab **Prompt → Video** để chạy quy trình 5 bước."
            )
            out.append(
                make_record(
                    f"pc_err_{i + 1:04d}",
                    "honest_error_handling",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": q},
                        {"role": "assistant", "content": a},
                    ],
                )
            )
        elif kind == 1:
            call_obj = {
                "name": "prompt_to_video",
                "arguments": {
                    "mode": "prompt",
                    "prompt": "video test",
                    "voice": "vi-VN-HoaiMyNeural",
                    "aspect_ratio": "9:16",
                    "output_path": "out/render_err.mp4",
                },
            }
            tool_res = {
                "ok": False,
                "exit_code": 1,
                "error": "ffmpeg exit code 1: Conversion failed!",
            }
            a = (
                "Không thể xuất video vì backend báo lỗi thật: **`ffmpeg exit code 1: Conversion failed!`**. "
                "Chưa có file `.mp4` nào được tạo. Bạn hãy kiểm tra định dạng B-roll/âm thanh hoặc thử preset `proxy_preview` rồi chạy lại."
            )
            out.append(
                make_record(
                    f"pc_err_{i + 1:04d}",
                    "honest_error_handling",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": "Xuất video test giúp mình"},
                        {"role": "assistant", "content": f"<tool_call>{json.dumps(call_obj, ensure_ascii=False)}</tool_call>"},
                        {"role": "tool", "content": json.dumps(tool_res, ensure_ascii=False)},
                        {"role": "assistant", "content": a},
                    ],
                )
            )
        elif kind == 2:
            call_obj = {
                "name": "prompt_to_video",
                "arguments": {
                    "mode": "prompt",
                    "prompt": "clip ngan",
                    "voice": "vi-VN-HoaiMyNeural",
                    "aspect_ratio": "9:16",
                    "output_path": "out/missing.mp4",
                },
            }
            tool_res = {
                "ok": False,
                "error": "output_file_missing",
                "message": "Tệp đầu ra không tồn tại trên ổ đĩa.",
            }
            a = (
                "Worker không báo crash nhưng backend xác minh `Path::exists()` trả về **false** (`output_file_missing`), "
                "nên chưa thể xác nhận hoàn tất. Hãy kiểm tra log `pine-media-worker` hoặc dung lượng ổ đĩa."
            )
            out.append(
                make_record(
                    f"pc_err_{i + 1:04d}",
                    "honest_error_handling",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": "Làm clip ngắn rồi kiểm tra file"},
                        {"role": "assistant", "content": f"<tool_call>{json.dumps(call_obj, ensure_ascii=False)}</tool_call>"},
                        {"role": "tool", "content": json.dumps(tool_res, ensure_ascii=False)},
                        {"role": "assistant", "content": a},
                    ],
                )
            )
        else:
            q = rng.choice(["Làm video giúp tôi", "Render đi", "Cắt clip", "Tạo video"])
            a = (
                "Mình còn thiếu thông tin để chạy công cụ: bạn vui lòng cho biết **nội dung/kịch bản**, "
                "**tỷ lệ khung hình** (`9:16`, `16:9` hoặc `1:1`) và **giọng đọc** (`Hoài My` hay `Nam Minh`)."
            )
            out.append(
                make_record(
                    f"pc_err_{i + 1:04d}",
                    "honest_error_handling",
                    "pineplay_pc",
                    [
                        {"role": "system", "content": PC_SYSTEM_PROMPT},
                        {"role": "user", "content": q},
                        {"role": "assistant", "content": a},
                    ],
                )
            )
    return out


def gen_chat_and_script(rng: random.Random, count: int) -> list[dict[str, Any]]:
    pairs = [
        ("Hello", "Chào bạn! Mình là trợ lý **PinePlay Studio**. Bạn muốn dựng video, cảnh 3D hay viết kịch bản hôm nay?"),
        ("Xin chào", "Xin chào! Mình sẵn sàng hỗ trợ trong **PinePlay Studio** — từ kịch bản, giọng đọc tới dựng cảnh 3D."),
        ("Yêu t k", "Haha mình là trợ lý AI của **PinePlay Studio**, nhưng lúc nào cũng quý bạn hết mình và sẵn sàng phụ dựng video 24/7 nhé!"),
        ("Yêu em không", "Mình luôn ở đây đồng hành cùng bạn trong mọi dự án video và 3D nhé!"),
        ("Hôm nay làm video gì vui?", "Gợi ý 3 ý tưởng ngắn `9:16`:\n* **Thử thách Minecraft 30s**: tìm kim cương chỉ với 1 cúp đá.\n* **3 mẹo giữ chân 3 giây đầu**: mở bằng câu hỏi ngược.\n* **Hậu trường dựng cảnh 3D**: chuyển từ `draft` sang `voxel_dramatic_dusk`."),
        (
            "Viết kịch bản TikTok 9:16 về 5 mẹo giữ chân người xem 3 giây đầu",
            "**Kịch bản 30s (TikTok 9:16):**\n* **0–3s (Hook)**: \"80% người xem lướt đi vì bạn mở đầu sai cách!\"\n* **3–9s (Mẹo 1)**: Vào thẳng kết quả ngay khung hình đầu.\n* **9–15s (Mẹo 2)**: Cắt cảnh mỗi 2 giây, bỏ khoảng lặng thừa.\n* **15–21s (Mẹo 3)**: Đặt phụ đề to, tương phản cao giữa màn hình.\n* **21–26s (Mẹo 4)**: Dùng âm thanh chuyển cảnh đúng nhịp.\n* **26–30s (Mẹo 5)**: Kết bằng câu hỏi ngắn kích thích bình luận.",
        ),
        (
            "Cho 3 ý tưởng video Steve đi đào kim cương",
            "3 ý tưởng nhanh cho Minecraft Shorts:\n* **Tầng -59 nghẹt thở**: Steve cầm cúp kim cương sát hồ lava.\n* **Mẹo Fortune III**: đập 1 cụm quặng rơi bất ngờ.\n* **Cái bẫy hang sâu**: vừa thấy kim cương đã nghe tiếng Creeper.",
        ),
        ("Cảm ơn bạn", "Không có gì! Cần dựng thêm video hay chỉnh **Timeline**, cứ nhắn mình nhé."),
        ("Tóm tắt cách giữ VRAM ổn định trên GPU 4GB", "Giữ GPU 4GB ổn định:\n* Dùng chế độ **Auto** (`num_ctx=4096`) để backend đo VRAM **1 lần trước khi nạp**.\n* Đóng app render nặng không cần thiết và bấm **Dọn RAM** nếu có ffmpeg/worker mồ côi.\n* Bấm **Xả VRAM** trước khi render 3D hoặc FFmpeg nặng."),
        ("What model are you running?", "I am the built-in assistant for **PinePlay Studio v1.0.3**, running locally on Ollama on your PC."),
    ]
    out: list[dict[str, Any]] = []
    for i in range(count):
        u, a = pairs[i % len(pairs)]
        if i >= len(pairs):
            tag = rng.choice(["", " nhé", " giúp mình", " ngắn gọn", " đi"])
            u_var = f"{u}{tag}" if not u.isascii() or u in ("Hello",) else u
        else:
            u_var = u
        out.append(
            make_record(
                f"pc_chat_{i + 1:04d}",
                "chat_and_script",
                "pineplay_pc",
                [
                    {"role": "system", "content": PC_SYSTEM_PROMPT},
                    {"role": "user", "content": u_var},
                    {"role": "assistant", "content": a},
                ],
            )
        )
    return out


def validate_dataset(rows: list[dict[str, Any]]) -> None:
    if not rows:
        raise ValueError("Dataset is empty")
    for idx, row in enumerate(rows):
        raw_line = json.dumps(row, ensure_ascii=False)
        for pat in SECRET_PATTERNS:
            if pat.search(raw_line):
                raise ValueError(f"Secret/path pattern {pat.pattern!r} found in record {row.get('id')} (#{idx})")
        msgs = row.get("messages")
        if not isinstance(msgs, list) or len(msgs) < 2:
            raise ValueError(f"Invalid messages in record {row.get('id')}")
        seen_tool = False
        for m in msgs:
            role = m.get("role")
            content = str(m.get("content", ""))
            if role == "tool":
                seen_tool = True
                continue
            if role == "assistant":
                if "<tool_response>" in content.lower() or "</tool_response>" in content.lower():
                    raise ValueError(f"Forbidden <tool_response> in assistant turn of {row.get('id')}")
                # Before a real tool result exists, assistant must NOT claim an output mp4 path (outside <tool_call> JSON args)
                if not seen_tool and row.get("source") == "pineplay_pc":
                    outside_tc = re.sub(r"(?s)<tool_call>.*?</tool_call>", "", content)
                    if FAKE_MP4_RE.search(outside_tc):
                        raise ValueError(f"Fabricated .mp4 path in assistant turn before tool result: {row.get('id')}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="Validate existing train_pineplay_pc.jsonl only")
    args = parser.parse_args()

    if args.check:
        if not OUT_JSONL.is_file():
            print(f"ERROR: {OUT_JSONL} does not exist", file=sys.stderr)
            return 1
        rows = [json.loads(ln) for ln in OUT_JSONL.read_text(encoding="utf-8").splitlines() if ln.strip()]
        validate_dataset(rows)
        counts = Counter(r.get("group") for r in rows)
        print(f"CHECK OK: {len(rows)} records | groups={dict(counts)}")
        return 0

    rng = random.Random(42)
    base_rows = load_base_pinepocket()
    new_rows = (
        gen_app_identity(rng, TARGET_NEW_COUNTS["app_identity"])
        + gen_multi_turn_tool_call(rng, TARGET_NEW_COUNTS["multi_turn_tool_call"])
        + gen_honest_errors(rng, TARGET_NEW_COUNTS["honest_error_handling"])
        + gen_chat_and_script(rng, TARGET_NEW_COUNTS["chat_and_script"])
    )
    all_rows = base_rows + new_rows
    rng.shuffle(all_rows)
    validate_dataset(all_rows)

    OUT_JSONL.parent.mkdir(parents=True, exist_ok=True)
    with OUT_JSONL.open("w", encoding="utf-8") as f:
        for r in all_rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")

    counts = Counter(r["source"] for r in all_rows)
    new_counts = Counter(r["group"] for r in new_rows)
    print(f"WROTE {OUT_JSONL}: total={len(all_rows)} sources={dict(counts)} new_groups={dict(new_counts)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
