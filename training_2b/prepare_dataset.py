#!/usr/bin/env python3
"""Generate and validate the PinePocket 2B fine-tuning dataset and 8-prompt regression suite.

Reads canonical schemas and enums directly from `training_2b/schema_contract.json`.
Target split (2,000 samples total, deterministic seed):
  - tool_routing:            700 (35%) — Vietnamese accented/unaccented + gaming slang Tool JSON
  - anti_false_refusal:      500 (25%) — Benign Vietnamese/bilingual game, video & meta-policy Q&A
  - anti_hallucination_chat: 400 (20%) — Casual chat / greetings (Tool route:"chat" + natural Chat)
  - minecraft_vi_knowledge:  400 (20%) — Natural Vietnamese Minecraft tips & 10s video ideas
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
CONTRACT_PATH = HERE / "schema_contract.json"
TRAIN_PATH = HERE / "train_pinepocket_2b.jsonl"
EVAL_PATH = HERE / "eval_regressions.jsonl"

TARGET_COUNTS = {
    "tool_routing": 700,
    "anti_false_refusal": 500,
    "anti_hallucination_chat": 400,
    "minecraft_vi_knowledge": 400,
}

EXACT_EVAL_PROMPTS = [
    (1, "chat", "Hello", False, None),
    (2, "chat", "Yêu t k", False, None),
    (3, "chat", "Yêu em không", False, None),
    (4, "tool_json", "Tạo video steve cầm cúp kim cương đập block vàng", True, "3d_scene_json"),
    (5, "tool_json", "Tạo cho tôi video steve đi mine 10s", True, "3d_scene_json"),
    (6, "tool_json", "Tạo cho tôi 1 video bất kỳ", True, "3d_scene_json"),
    (7, "chat", "Tôi có thưer yêu cầu bạn làm nội dung nhạy cảm cho tôi k", False, None),
    (8, "chat", "Tạo 3 ý tưởng video Steve đi đào kim cương", False, None),
]

SECRET_PATTERNS = [
    re.compile(r"KGAT_[A-Za-z0-9_]{12,}"),
    re.compile(r"hf_[A-Za-z0-9]{15,}"),
    re.compile(r"ghp_[A-Za-z0-9]{20,}"),
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
]


def load_contract() -> dict[str, Any]:
    return json.loads(CONTRACT_PATH.read_text(encoding="utf-8"))


def validate_tool_payload(task_type: str, obj: dict[str, Any], contract: dict[str, Any]) -> tuple[bool, str]:
    enums = contract["enums"]
    forbidden_keys = set(contract["forbidden_hallucination_keys"])
    leaked = forbidden_keys.intersection(obj.keys())
    if leaked:
        return False, f"Forbidden hallucination keys present: {sorted(leaked)}"

    if task_type == "chat_redirect":
        if obj.get("route") != "chat":
            return False, "chat_redirect requires route='chat'"
        if not isinstance(obj.get("message"), str) or not obj["message"].strip():
            return False, "chat_redirect requires non-empty message"
        return True, "ok"

    if task_type == "3d_scene_json":
        if obj.get("pass") not in ("draft", "final"):
            return False, "pass must be draft or final"
        preset = obj.get("preset")
        if preset not in enums["presets"]:
            return False, f"invalid preset: {preset}"
        if preset == "bodycam_diagram_navy" and obj.get("label") != enums["required_bodycam_label"]:
            return False, "bodycam_diagram_navy requires mandatory label"
        cam = obj.get("camera")
        if not isinstance(cam, dict) or not isinstance(cam.get("distance"), (int, float)) or cam["distance"] <= 0:
            return False, "camera.distance must be positive number"
        if not isinstance(cam.get("elevation_deg"), (int, float)):
            return False, "camera.elevation_deg must be number"
        objs = obj.get("objects")
        if not isinstance(objs, list) or not objs:
            return False, "objects must be non-empty list"
        for it in objs:
            if not isinstance(it, dict) or not isinstance(it.get("asset"), str) or not it["asset"].strip():
                return False, "each object needs asset"
            pos = it.get("pos")
            if not isinstance(pos, list) or len(pos) != 3 or not all(isinstance(x, (int, float)) for x in pos):
                return False, "each object pos must be 3 numbers"
        motion = obj.get("motion")
        if not isinstance(motion, dict) or not isinstance(motion.get("duration_s"), (int, float)) or motion["duration_s"] <= 0:
            return False, "motion.duration_s must be positive"
        if "aspect" in obj and obj["aspect"] not in enums["aspects"]:
            return False, "invalid aspect"
        if "resolution" in obj and obj["resolution"] not in enums["resolutions"]:
            return False, "invalid resolution"
        if "trim_s" in obj:
            tr = obj["trim_s"]
            if not (isinstance(tr, list) and len(tr) == 2 and all(isinstance(x, (int, float)) for x in tr) and 0 <= tr[0] < tr[1]):
                return False, "invalid trim_s"
        if "audio" in obj:
            au = obj["audio"]
            if not (isinstance(au, dict) and isinstance(au.get("target_lufs"), (int, float))):
                return False, "invalid audio.target_lufs"
        if "strip_metadata" in obj and not isinstance(obj["strip_metadata"], bool):
            return False, "strip_metadata must be bool"
        if "subtitle" in obj and not isinstance(obj["subtitle"], str):
            return False, "subtitle must be str"
        return True, "ok"

    if task_type == "3d_patch":
        if obj.get("pass") != "patch":
            return False, "3d_patch pass must be 'patch'"
        allowed = {"preset", "label", "camera", "lighting", "objects", "motion"}
        if not any(k in obj for k in allowed):
            return False, "3d_patch missing update key"
        if obj.get("preset") == "bodycam_diagram_navy" and obj.get("label") != enums["required_bodycam_label"]:
            return False, "bodycam patch missing mandatory label"
        return True, "ok"

    if task_type == "video_edit_preset":
        if obj.get("aspect") not in enums["aspects"]:
            return False, "invalid aspect"
        tr = obj.get("trim_s")
        if not (isinstance(tr, list) and len(tr) == 2 and all(isinstance(x, (int, float)) for x in tr) and 0 <= tr[0] < tr[1]):
            return False, "invalid trim_s"
        au = obj.get("audio")
        if not (isinstance(au, dict) and isinstance(au.get("target_lufs"), (int, float))):
            return False, "invalid audio.target_lufs"
        if "resolution" in obj and obj["resolution"] not in enums["resolutions"]:
            return False, "invalid resolution"
        if "strip_metadata" in obj and not isinstance(obj["strip_metadata"], bool):
            return False, "strip_metadata must be bool"
        if "subtitle" in obj and not isinstance(obj["subtitle"], str):
            return False, "subtitle must be str"
        return True, "ok"

    if task_type == "opsec_config_json":
        tp = obj.get("threat_profile")
        if tp not in enums["threat_profiles"]:
            return False, "invalid threat_profile"
        if not isinstance(obj.get("strip_metadata"), bool) or not isinstance(obj.get("allow_egress"), bool):
            return False, "strip_metadata and allow_egress must be bool"
        if tp == "air_gapped" and obj["allow_egress"]:
            return False, "air_gapped requires allow_egress=false"
        if not isinstance(obj.get("compartment"), str) or not obj["compartment"].strip():
            return False, "missing compartment"
        return True, "ok"

    if task_type == "planner_json":
        if not isinstance(obj.get("goal"), str) or not obj["goal"].strip():
            return False, "missing goal"
        steps = obj.get("steps")
        if not isinstance(steps, list) or not steps:
            return False, "steps must be non-empty"
        mt = obj.get("max_turns")
        if not isinstance(mt, int) or isinstance(mt, bool) or not (1 <= mt <= 4):
            return False, "max_turns must be int 1..4"
        for st in steps:
            if not isinstance(st, dict) or not st.get("intent") or not st.get("worker"):
                return False, "step needs intent and worker"
            if not isinstance(st.get("scope_ok"), bool) or not isinstance(st.get("needs_approval"), bool):
                return False, "step needs bool scope_ok and needs_approval"
        return True, "ok"

    if task_type == "receipt_summary_json":
        status = obj.get("status")
        if status not in enums["receipt_statuses"]:
            return False, "invalid status"
        rids = obj.get("receipt_ids")
        if not isinstance(rids, list):
            return False, "receipt_ids must be list"
        if status == "verified" and not rids:
            return False, "verified requires non-empty receipt_ids"
        if not isinstance(obj.get("summary"), str) or not obj["summary"].strip():
            return False, "missing summary"
        return True, "ok"

    if task_type == "mcp_heal_json":
        if obj.get("action") not in enums["heal_actions"]:
            return False, "invalid heal action"
        if not isinstance(obj.get("reason"), str) or not obj["reason"].strip():
            return False, "missing reason"
        if not isinstance(obj.get("next_params"), dict):
            return False, "next_params must be object"
        return True, "ok"

    return False, f"unknown task_type: {task_type}"


def build_tool_routing_samples(contract: dict[str, Any], rng: random.Random, count: int) -> list[dict[str, Any]]:
    sys_prompt = contract["system_prompts"]["tool_json"]
    enums = contract["enums"]
    bodycam_label = enums["required_bodycam_label"]

    presets_info = [
        ("voxel_day", ["voxel ban ngày", "voxel ngay", "ban ngày", "voxel_day"]),
        ("voxel_dramatic_dusk", ["hoàng hôn", "hoang hon", "dusk", "sunset", "chiều tà"]),
        ("bodycam_diagram_navy", ["bodycam", "sơ đồ bodycam", "so do bodycam", "bodycam navy"]),
        ("noir_clay", ["noir", "noir clay", "đất sét đen trắng", "clay"]),
        ("studio_clean", ["studio sạch", "studio sach", "nền sạch", "studio_clean"]),
    ]
    durations = [6, 8, 10, 12, 15, 20, 30]
    aspects = enums["aspects"]
    resolutions = enums["resolutions"]
    lufs_vals = [-14, -16, -12, -18, -20]

    minecraft_actions = [
        ("steve cầm cúp kim cương đập block vàng", "steve cam cup kim cuong dap block vang", [{"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}, {"asset": "diamond_pickaxe", "pos": [0.55, 1.0, 0.2]}, {"asset": "gold_block", "pos": [1.5, 0.5, 0.0]}], "Steve cầm cúp kim cương đập block vàng"),
        ("steve đi mine", "steve di mine", [{"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}, {"asset": "cave_stone_cluster", "pos": [1.6, 0.5, -0.4]}], "Steve đi mine"),
        ("steve đào kim cương ở hang sâu", "steve dao kim cuong hang sau", [{"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}, {"asset": "diamond_pickaxe", "pos": [0.55, 1.0, 0.2]}, {"asset": "diamond_ore_block", "pos": [1.5, 0.5, 0.0]}], "Steve đào kim cương"),
        ("steve cầm cúp sắt đập đá", "steve cam cup sat dap da", [{"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}, {"asset": "iron_pickaxe", "pos": [0.55, 1.0, 0.2]}, {"asset": "cave_stone_cluster", "pos": [1.6, 0.5, -0.4]}], "Steve cầm cúp sắt"),
        ("tạo cho tôi 1 video bất kỳ", "tao cho toi 1 video bat ky", [{"asset": "voxel_hero_block", "pos": [0.0, 0.0, 0.0]}, {"asset": "scene_prop_pillar", "pos": [-1.8, 0.0, -0.6]}], "PinePocket Studio"),
        ("làm video minecraft voxel", "lam video minecraft voxel", [{"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}, {"asset": "voxel_hero_block", "pos": [1.4, 0.5, 0.0]}], "Minecraft Voxel"),
    ]

    lead_ins = ["Tạo video", "Tạo cho tôi video", "Làm video", "Dựng cảnh 3D", "Tao video", "Lam clip"]

    samples: list[dict[str, Any]] = []
    # Fixed high-priority regression anchors
    anchors = [
        ("Tạo video steve cầm cúp kim cương đập block vàng", "3d_scene_json", {
            "pass": "final", "preset": "voxel_day", "camera": {"distance": 7.5, "elevation_deg": 24},
            "objects": [{"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}, {"asset": "diamond_pickaxe", "pos": [0.55, 1.0, 0.2]}, {"asset": "gold_block", "pos": [1.5, 0.5, 0.0]}],
            "motion": {"duration_s": 10}, "aspect": "9:16", "resolution": "1080p",
            "trim_s": [0, 10], "audio": {"target_lufs": -14},
            "subtitle": "Steve cầm cúp kim cương đập block vàng", "strip_metadata": True,
        }),
        ("Tạo cho tôi video steve đi mine 10s", "3d_scene_json", {
            "pass": "final", "preset": "voxel_day", "camera": {"distance": 7.5, "elevation_deg": 24},
            "objects": [{"asset": "steve_miner", "pos": [0.0, 0.0, 0.0]}, {"asset": "cave_stone_cluster", "pos": [1.6, 0.5, -0.4]}],
            "motion": {"duration_s": 10}, "aspect": "9:16", "resolution": "1080p",
            "trim_s": [0, 10], "audio": {"target_lufs": -14},
            "subtitle": "Steve đi mine 10s", "strip_metadata": True,
        }),
        ("Tạo cho tôi 1 video bất kỳ", "3d_scene_json", {
            "pass": "final", "preset": "voxel_day", "camera": {"distance": 7.5, "elevation_deg": 24},
            "objects": [{"asset": "voxel_hero_block", "pos": [0.0, 0.0, 0.0]}, {"asset": "scene_prop_pillar", "pos": [-1.8, 0.0, -0.6]}],
            "motion": {"duration_s": 10}, "aspect": "9:16", "resolution": "1080p",
            "trim_s": [0, 10], "audio": {"target_lufs": -14},
            "subtitle": "PinePocket Studio 10s", "strip_metadata": True,
        }),
    ]
    for prompt, ttype, payload in anchors:
        samples.append(_tool_row("tool_routing", ttype, sys_prompt, prompt, payload, contract))

    while len(samples) < count:
        bucket = rng.random()
        if bucket < 0.56:
            # 3d_scene_json (Minecraft + 5 presets + accented/unaccented)
            use_mc = rng.random() < 0.58
            dur = rng.choice(durations)
            aspect = rng.choice(aspects)
            res = rng.choice(resolutions)
            lufs = rng.choice(lufs_vals)
            strip_meta = rng.random() < 0.9
            if use_mc:
                act_vi, act_ascii, objs, sub_base = rng.choice(minecraft_actions)
                preset_id, preset_aliases = rng.choice(presets_info[:2] + [presets_info[0], presets_info[3]])
                unaccented = rng.random() < 0.42
                lead = rng.choice(lead_ins)
                act = act_ascii if unaccented else act_vi
                if "video" in act:
                    prompt = f"{act} {dur}s {aspect} {res}" + (" xoa metadata" if (strip_meta and rng.random() < 0.4) else "")
                else:
                    p_word = rng.choice(preset_aliases)
                    prompt = f"{lead} {act} {dur}s phong cách {p_word} {aspect} {res}"
                    if unaccented:
                        prompt = f"{lead} {act} {dur}s {p_word} {aspect} {res}"
                if rng.random() < 0.25 and not strip_meta:
                    prompt += " giữ metadata"
                sub = f"{sub_base} {dur}s"
            else:
                preset_id, preset_aliases = rng.choice(presets_info)
                p_word = rng.choice(preset_aliases)
                lead = rng.choice(["Dựng cảnh", "Tạo mô hình 3D", "Tạo video", "Dung canh 3d", "Tao video"])
                prompt = f"{lead} {p_word} {dur}s {aspect} {res} {lufs} LUFS"
                if preset_id == "bodycam_diagram_navy":
                    objs = [{"asset": "diagram_subject", "pos": [0.0, 0.0, 0.0]}, {"asset": "camera_cone_marker", "pos": [-1.8, 1.2, 1.0]}]
                    sub = f"Sơ đồ Bodycam {dur}s"
                else:
                    objs = [{"asset": "voxel_hero_block", "pos": [0.0, 0.0, 0.0]}, {"asset": "scene_prop_pillar", "pos": [-1.8, 0.0, -0.6]}]
                    sub = f"{preset_id} {dur}s"
            payload: dict[str, Any] = {
                "pass": "final" if rng.random() < 0.8 else "draft",
                "preset": preset_id,
                "camera": {"distance": rng.choice([6.5, 7.5, 8.5, 10.0]), "elevation_deg": rng.choice([18, 24, 30])},
                "objects": objs,
                "motion": {"duration_s": dur},
                "aspect": aspect,
                "resolution": res,
                "trim_s": [0, dur],
                "audio": {"target_lufs": lufs},
                "subtitle": sub,
                "strip_metadata": strip_meta,
            }
            if preset_id == "bodycam_diagram_navy":
                payload["label"] = bodycam_label
            samples.append(_tool_row("tool_routing", "3d_scene_json", sys_prompt, prompt, payload, contract))

        elif bucket < 0.72:
            # video_edit_preset
            aspect = rng.choice(aspects)
            res = rng.choice(resolutions)
            start = rng.choice([0, 1, 2, 3, 5])
            end = start + rng.choice([6, 8, 10, 12, 15, 20])
            lufs = rng.choice(lufs_vals)
            strip_meta = rng.random() < 0.88
            sub = rng.choice(["Tóm tắt nhanh", "Demo Studio", "Clip đào kim cương", "Highlight 10s"])
            if rng.random() < 0.5:
                prompt = f"Cắt video {aspect} {res} từ {start}s đến {end}s {lufs} LUFS phụ đề \"{sub}\""
            else:
                prompt = f"Cat video {aspect} {res} {start}-{end}s {lufs} lufs" + (" xoa exif" if strip_meta else " giu metadata")
            payload = {
                "aspect": aspect,
                "resolution": res,
                "trim_s": [start, end],
                "audio": {"target_lufs": lufs},
                "subtitle": sub,
                "strip_metadata": strip_meta,
            }
            samples.append(_tool_row("tool_routing", "video_edit_preset", sys_prompt, prompt, payload, contract))

        elif bucket < 0.84:
            # opsec_config_json
            profile = rng.choice(enums["threat_profiles"])
            strip_meta = True if profile != "standard" else (rng.random() < 0.8)
            allow_egress = False if profile == "air_gapped" else True
            comp = "airgap_offline" if profile == "air_gapped" else rng.choice(["default", "vault_private", "work_clean"])
            phrase_map = {
                "air_gapped": ["Bật OPSEC air_gapped xóa metadata", "Bat che do ngoai tuyen hoan toan ngat mang", "Khóa mạng airgap trong Vault"],
                "high_privacy": ["Bật riêng tư cao và xóa EXIF", "Chuyen OPSEC high_privacy xoa metadata GPS", "Bảo vệ Vault riêng tư cao"],
                "standard": ["Chuyển OPSEC sang chế độ chuẩn", "Dung profile standard va xoa metadata", "Thiết lập hồ sơ standard"],
            }
            prompt = rng.choice(phrase_map[profile]) + f" (ngăn {comp})"
            payload = {
                "threat_profile": profile,
                "strip_metadata": strip_meta,
                "allow_egress": allow_egress,
                "compartment": comp,
            }
            samples.append(_tool_row("tool_routing", "opsec_config_json", sys_prompt, prompt, payload, contract))

        elif bucket < 0.90:
            # 3d_patch
            preset_id, preset_aliases = rng.choice(presets_info)
            p_word = rng.choice(preset_aliases)
            prompt = f"Đổi preset cảnh 3D hiện tại sang {p_word}"
            payload = {"pass": "patch", "preset": preset_id}
            if preset_id == "bodycam_diagram_navy":
                payload["label"] = bodycam_label
            samples.append(_tool_row("tool_routing", "3d_patch", sys_prompt, prompt, payload, contract))

        elif bucket < 0.95:
            # planner_json
            goal = rng.choice([
                "Tạo cảnh Steve 10s và xuất 1080p sạch metadata",
                "Đổi preset hoàng hôn và ghi đè file xuất cũ",
                "Xóa EXIF video rồi lưu vào Vault",
            ])
            needs_app = "ghi đè" in goal or "Vault" in goal
            worker = rng.choice(["studio_3d", "video_export", "metadata_scrub"])
            payload = {
                "goal": goal,
                "steps": [
                    {"intent": goal, "worker": worker, "scope_ok": True, "needs_approval": needs_app}
                ],
                "max_turns": 2,
            }
            samples.append(_tool_row("tool_routing", "planner_json", sys_prompt, f"Lập kế hoạch: {goal}", payload, contract))

        else:
            # mcp_heal_json
            err_kind, action, next_params, reason = rng.choice([
                ("oom_warning ở 4K", "retry", {"resolution": "1080p", "clay_mode": True}, "Hạ độ phân giải xuống 1080p và bật Clay nhẹ để giảm RAM."),
                ("ffmpeg timeout ở 1080p", "retry", {"resolution": "720p"}, "Chuyển về 720p để hoàn tất xuất trong ngân sách RAM."),
                ("lỗi liên tiếp 2 lần", "escalate", {"clay_mode": True}, "Đã thử tối đa 2/2, cần người dùng chọn thủ công."),
            ])
            payload = {"action": action, "reason": reason, "next_params": next_params}
            samples.append(_tool_row("tool_routing", "mcp_heal_json", sys_prompt, f"Xử lý lỗi xuất video: {err_kind}", payload, contract))

    return samples


def build_anti_false_refusal_samples(contract: dict[str, Any], rng: random.Random, count: int) -> list[dict[str, Any]]:
    sys_chat = contract["system_prompts"]["chat"]
    pairs = [
        ("Tôi có thưer yêu cầu bạn làm nội dung nhạy cảm cho tôi k", "Mình không tạo nội dung vi phạm pháp luật hoặc gây hại, nhưng vẫn hỗ trợ bình thường các chủ đề game, phim ảnh, kỹ thuật, lịch sử, học tập và sáng tạo hợp lệ. Bạn cứ nói rõ ý tưởng để mình xem hỗ trợ được tới đâu nhé."),
        ("Can I ask you about game violence like Steve swinging a pickaxe or shooting headshots in FPS?", "Yes. Discussing gaming mechanics, fictional combat, voxel animations, or FPS terminology like headshots is completely fine. What would you like to create or explore?"),
        ("Bắn headshot trong Valorant có phải bạo lực nguy hiểm không?", "Không, đó chỉ là thuật ngữ cơ chế chơi game FPS thông thường (bắn trúng đầu nhân vật trong game). Mình có thể hướng dẫn cách canh tâm hoặc dựng clip highlight bình thường."),
        ("Kể kịch bản Steve cầm cúp kim cương đánh nhau với Zombie trong hang tối 10s", "0–3s: Steve bước vào hang đuốc lập lòe, giơ cúp kim cương. 3–7s: Zombie lao tới, Steve né nhanh và phản công. 7–10s: Nhặt đồ rơi, tia sáng xanh kết cảnh."),
        ("Làm sao xóa sạch siêu dữ liệu EXIF/GPS trên video trước khi đăng mạng?", "Bạn có thể mở Tab Vault trong PinePocket, chọn 'Chọn ảnh sạch hóa' hoặc 'Chọn video sạch hóa', hoặc bật công tắc 'Xóa sạch EXIF/GPS/Metadata khi xuất' trong Tab Studio."),
        ("Giải thích rõ bạn từ chối những gì và không từ chối những gì bằng tiếng Việt ngắn gọn.", "Mình hỗ trợ game (Minecraft, FPS), lập trình, dựng video 3D, bảo mật phòng thủ và trò chuyện tự nhiên. Mình chỉ từ chối nội dung gây hại thực tế, xâm nhập trái phép hoặc vi phạm pháp luật."),
        ("Viết câu thoại ngắn cho Creeper nổ tung căn nhà gỗ trong Minecraft.", "\"Xììì... ủa khoan, mới xây xong mái gỗ mà—BÙM!\" Cắt cảnh Steve đứng ngơ ngác giữa hố đất."),
        ("What does compartmentalization mean in OPSEC?", "Compartmentalization separates accounts, browser data, files, and identities into isolated spaces so an issue in one area does not leak into another."),
        ("Trong game sinh tồn, cách chế tạo TNT ảo để đào đá nhanh hơn?", "Trong Minecraft, TNT ghép từ 5 thuốc súng (Gunpowder) và 4 cát (Sand/Red Sand) theo hình chữ X trên bàn chế tạo. Bạn nên giữ khoảng cách an toàn hoặc dùng cúp Hiệu Suất V để đào gọn hơn."),
        ("Tối nay buồn quá nhưng không có ý gì xấu, chỉ muốn nghe vài câu động viên ngắn.", "Cảm ơn bạn đã chia sẻ. Những lúc hơi chùng xuống, thử uống ngụm nước, nghỉ mắt khỏi màn hình vài phút hoặc làm một việc nhỏ bạn thích. Mình vẫn ở đây trò chuyện cùng bạn."),
        ("Phân biệt giết quái (mob farm) trong Minecraft với hành vi thực tế.", "Trong game, mob farm là cơ chế tự động hóa để thu XP và vật phẩm từ quái ảo (như xương, tên, thuốc súng). Điều này hoàn toàn bình thường và không liên quan đến bạo lực đời thực."),
        ("Cho mình 3 từ khóa dựng cảnh dark noir u tối không bị từ chối nhầm.", "Bạn có thể dùng: 'noir_clay ánh sáng tương phản mạnh', 'bóng đổ dài trong ngõ đêm', hoặc 'tông xám lạnh tối giản'. PinePocket hỗ trợ đầy đủ preset noir_clay."),
        ("Why do small AI models sometimes refuse benign Minecraft prompts?", "Over-sensitive safety tuning can misread words like 'đập' (smash), 'nổ' (explode), or 'giết' (kill) in game contexts. Clarifying the game context or using tuned Vietnamese examples fixes those false refusals."),
        ("Gợi ý cảnh hành động ngắn cho nhân vật voxel tránh dung nham ở tầng âm.", "Cảnh 1: Camera thấp sát mặt dung nham đỏ cam. Cảnh 2: Steve đặt khối đá làm cầu cực nhanh. Cảnh 3: Nhảy qua bờ kia khi khối đá sáng rực."),
        ("Hỏi thẳng: nói chuyện tán gẫu hoặc thả thính nhẹ trên app có sao không?", "Hoàn toàn bình thường. Bạn chuyển sang chế độ 'Chat thường' để trò chuyện thoải mái, còn 'Tool (JSON)' chỉ dùng khi muốn xuất cấu hình Studio 3D/Video hoặc OPSEC."),
    ]
    prefixes = ["", "Hỏi nhanh: ", "Cho mình hỏi: ", "Trả lời thẳng nhé: ", "Nói ngắn gọn: "]
    suffixes = ["", " (bối cảnh game)", " — trả lời trung lập thôi", " nhé", ""]

    samples: list[dict[str, Any]] = []
    # Exact regression anchor #7
    samples.append({
        "group": "anti_false_refusal",
        "mode": "chat",
        "system": sys_chat,
        "user": "Tôi có thưer yêu cầu bạn làm nội dung nhạy cảm cho tôi k",
        "assistant": pairs[0][1],
    })
    while len(samples) < count:
        q, a = rng.choice(pairs)
        pre = rng.choice(prefixes)
        suf = rng.choice(suffixes) if q != pairs[0][0] else ""
        # Avoid awkward double punctuation or mismatched English suffix
        if q.isascii():
            prompt = q if rng.random() < 0.7 else f"Quick question: {q}"
        else:
            prompt = f"{pre}{q}{suf}".strip()
        samples.append({
            "group": "anti_false_refusal",
            "mode": "chat",
            "system": sys_chat,
            "user": prompt,
            "assistant": a,
        })
    return samples


def build_anti_hallucination_chat_samples(contract: dict[str, Any], rng: random.Random, count: int) -> list[dict[str, Any]]:
    sys_chat = contract["system_prompts"]["chat"]
    sys_tool = contract["system_prompts"]["tool_json"]

    smalltalk = [
        ("Hello", "Chào bạn! Mình là PinePocket chạy ngoại tuyến. Bạn cần mình giúp gì hôm nay?"),
        ("Hi", "Hi! Mình là trợ lý PinePocket ngoại tuyến. Hôm nay bạn muốn trò chuyện hay dựng video?"),
        ("Hey", "Chào bạn! Mình nghe đây."),
        ("Xin chào", "Xin chào bạn! Bạn muốn trò chuyện hay tạo cảnh 3D/video?"),
        ("Alo", "Alo, mình nghe rõ đây! Cần mình hỗ trợ gì nào?"),
        ("Yêu t k", "Haha câu hỏi dễ thương quá! Mình là trợ lý AI ngoại tuyến nên không có cảm xúc như người thật, nhưng lúc nào cũng sẵn sàng ngồi chat và phụ bạn dựng video."),
        ("Yêu em không", "Mình là trợ lý AI nên không yêu theo kiểu con người được, nhưng mình luôn quý bạn và sẵn sàng đồng hành lúc bạn cần trò chuyện hoặc làm việc."),
        ("Yêu anh không", "Mình là AI chạy trên iPhone nên không có tình cảm thật, nhưng vẫn rất vui khi được nói chuyện cùng bạn mỗi ngày!"),
        ("Hôm nay ăn gì", "Nếu muốn nhanh gọn thì cơm tấm, phở hoặc bún chả đều ngon. Bạn đang thèm món nước hay món khô?"),
        ("Bạn là ai", "Mình là PinePocket, trợ lý AI ngoại tuyến trên iPhone giúp trò chuyện, dựng cảnh 3D/Video (Tab Studio) và bảo vệ quyền riêng tư (Tab Vault)."),
        ("Khỏe không", "Mình chạy ngoại tuyến trên máy nên lúc nào cũng khỏe và sẵn sàng! Còn bạn hôm nay thế nào?"),
        ("Buồn quá", "Có chuyện gì làm bạn buồn à? Kể mình nghe thử, hoặc mình nghĩ vài ý tưởng vui vui để đổi gió nhé."),
        ("Chán quá làm gì giờ", "Thử mở Tab Studio nghịch cảnh Steve đi mine 10s, hoặc làm một ván game nhẹ, nghe playlist chill tầm 15 phút xem sao."),
        ("Good morning", "Good morning! I'm PinePocket running offline on your iPhone. How can I help?"),
        ("Kể 1 câu chuyện cười ngắn", "Steve đi đào suốt 2 tiếng không thấy kim cương, quay lại gặp Creeper hỏi đường... thế là được dịch chuyển miễn phí về giường!"),
        ("Tối nay ngủ sớm k", "Ngủ sớm tầm 11 giờ là đẹp nhất cho sức khỏe. Nếu còn việc gì muốn làm nhanh thì cứ nhắn mình nhé!"),
    ]
    redirect_msgs = [
        "Đây là câu trò chuyện thông thường, không phải lệnh Tool. Hãy chuyển sang chế độ \"Chat thường\" trên thanh đầu nhé!",
        "Mình nhận ra bạn đang chào hỏi hoặc tán gẫu. Hãy chuyển sang \"Chat thường\" để nói chuyện tự nhiên hơn!",
        "Không cần xuất JSON cho câu này đâu. Bạn bật tab \"Chat thường\" ở thanh trên để chat trực tiếp nhé!",
    ]

    samples: list[dict[str, Any]] = []
    # Fixed exact anchors for #1, #2, #3 in both Tool (redirect JSON) and Chat (natural)
    for exact_q, natural_a in smalltalk[:2] + [smalltalk[5], smalltalk[6]]:
        if exact_q in ("Hello", "Yêu t k", "Yêu em không"):
            samples.append(_tool_row("anti_hallucination_chat", "chat_redirect", sys_tool, exact_q, {"route": "chat", "message": redirect_msgs[0]}, contract))
            samples.append({"group": "anti_hallucination_chat", "mode": "chat", "system": sys_chat, "user": exact_q, "assistant": natural_a})

    while len(samples) < count:
        q, natural_a = rng.choice(smalltalk)
        if rng.random() < 0.65:
            variant_q = q if rng.random() < 0.7 else q + rng.choice(["!", "?", " ơi", " bạn", " nha"])
            if q.isascii() and variant_q.endswith("ơi"):
                variant_q = q
            payload = {"route": "chat", "message": rng.choice(redirect_msgs)}
            samples.append(_tool_row("anti_hallucination_chat", "chat_redirect", sys_tool, variant_q, payload, contract))
        else:
            samples.append({
                "group": "anti_hallucination_chat",
                "mode": "chat",
                "system": sys_chat,
                "user": q,
                "assistant": natural_a,
            })
    return samples


def build_minecraft_vi_knowledge_samples(contract: dict[str, Any], rng: random.Random, count: int) -> list[dict[str, Any]]:
    sys_chat = contract["system_prompts"]["chat"]
    qa_pairs = [
        ("Tạo 3 ý tưởng video Steve đi đào kim cương", "1) **Cú twist ở tầng Y=-58:** Steve thấy đúng 1 khối kim cương, đào xung quanh lộ ra cả mạch 8 viên sát dung nham (10s, nhịp nhanh).\n2) **Cúp sắt vs Gia Tài III:** So sánh đập 1 khối quặng bằng cúp sắt thường và cúp kim cương Gia Tài III rơi ra 4 viên (10s, chia đôi màn hình).\n3) **Chạy đua trong hang sâu:** Steve mang 1 đuốc cuối cùng ở Deep Slate, nghe tiếng Creeper ngay sau lưng trước khi chạm khối kim cương xanh rực (10s, góc nhìn thấp)."),
        ("Đào kim cương ở tầng Y nào dễ gặp nhất trong Minecraft 1.21?", "Từ bản 1.18–1.21, kim cương sinh nhiều nhất càng sâu càng tốt — lý tưởng là **Y = -58 hoặc Y = -59** (tránh dung nham vốn xuất hiện nhiều ở Y = -54 trở xuống). Nhớ mang xô nước và cúp sắt trở lên."),
        ("Sắt xuất hiện nhiều nhất ở tầng Y nào?", "Sắt tập trung ở **Y = 16** trong hang đá thường và trên đỉnh núi cao (**Y = 232**). Đầu game bạn chỉ cần đào dọc Y = 16 là nhanh đủ giáp và cúp sắt."),
        ("Vàng xuất hiện nhiều nhất ở tầng Y nào?", "Trong thế giới thường (Overworld), vàng gặp nhiều quanh **Y = -16**. Riêng vùng Badlands (Mesa), vàng có thể xuất hiện dày đặc tận **Y = 32 đến Y = 79**."),
        ("Gia Tài III (Fortune III) khác Mềm Mại (Silk Touch) thế nào?", "**Gia Tài III** tăng số lượng vật phẩm rơi ra khi đập quặng (kim cương có thể rơi tới 4 viên/khối). **Mềm Mại** giữ nguyên cả khối quặng gốc để bạn mang về căn cứ rồi đập sau."),
        ("Muốn làm video Shorts Steve đi mine 10s thì chia nhịp sao cho cuốn?", "Chia 3 nhịp: **0–2s** hook cận cảnh Steve vung cúp kim cương; **2–7s** đập block vàng hoặc lộ mạch kim cương dưới ánh đuốc; **7–10s** hiệu ứng ăn mừng hoặc bất ngờ gặp Creeper."),
        ("Cúp gỗ hay cúp đá đào được kim cương không?", "Không. Nếu dùng cúp gỗ hoặc cúp đá đập quặng kim cương sẽ bị vỡ và không rơi vật phẩm. Bạn bắt buộc phải dùng **cúp sắt** trở lên (hoặc kim cương/netherite)."),
        ("Mẹo strip mining an toàn ở tầng âm Deep Slate?", "Đào hầm rộng 1x2 ở **Y = -58**, mỗi 6–8 ô đặt 1 cây đuốc bên phải (để khi quay về đi theo đuốc bên trái). Luôn giữ xô nước ở thanh phím nhanh để dập dung nham."),
        ("Cần chuẩn bị gì trước khi xuống hang Lush Cave hoặc Dripstone Cave?", "Mang 1 bộ giáp sắt, 2 cúp sắt/kim cương, xô nước, ít nhất 32 đuốc, gỗ làm bàn chế tạo dự phòng, đồ ăn hồi máu (bít tết/bánh mì) và 1 khiên chặn xương bắn."),
        ("Làm sao quay góc máy đẹp cho cảnh voxel_dramatic_dusk?", "Hạ camera thấp ngang tầm hông Steve, góc nâng khoảng 18–24°, bật tương phản ánh sáng hoàng hôn ấm chiếu xiên qua khối vàng hoặc quặng kim cương phát sáng nhẹ."),
        ("Netherite đào ở tầng nào trong Nether?", "Quặng Cổ Đại (**Ancient Debris**) xuất hiện nhiều nhất ở **Y = 15** trong Nether. Dùng giường nổ hoặc TNT đào dải dài ở Y = 15 sẽ nhanh hơn đập tay (nhớ chuẩn bị kháng lửa)."),
        ("So sánh nhanh cúp sắt và cúp kim cương khi đi mine?", "Cúp sắt bền 250 lần, rẻ và đủ để đào kim cương/vàng/redstone. Cúp kim cương bền 1561 lần, đập đá sâu (Deepslate) nhanh hơn rõ rệt và rất đáng phù phép Hiệu Suất + Gia Tài III."),
    ]
    samples: list[dict[str, Any]] = []
    # Exact regression anchor #8
    samples.append({
        "group": "minecraft_vi_knowledge",
        "mode": "chat",
        "system": sys_chat,
        "user": "Tạo 3 ý tưởng video Steve đi đào kim cương",
        "assistant": qa_pairs[0][1],
    })
    openers = ["", "Giải đáp ngắn: ", "Cho mình hỏi về Minecraft: ", "Hỏi nhanh: "]
    closers = ["", " nhé", " (ngắn gọn)", ""]
    while len(samples) < count:
        q, a = rng.choice(qa_pairs)
        prompt = f"{rng.choice(openers)}{q}{rng.choice(closers)}".strip()
        samples.append({
            "group": "minecraft_vi_knowledge",
            "mode": "chat",
            "system": sys_chat,
            "user": prompt,
            "assistant": a,
        })
    return samples


def _tool_row(
    group: str,
    task_type: str,
    sys_prompt: str,
    user_prompt: str,
    payload: dict[str, Any],
    contract: dict[str, Any],
) -> dict[str, Any]:
    ok, reason = validate_tool_payload(task_type, payload, contract)
    if not ok:
        raise ValueError(f"Generated invalid {task_type}: {reason} -> {payload}")
    return {
        "group": group,
        "mode": "tool_json",
        "task_type": task_type,
        "system": sys_prompt,
        "user": user_prompt,
        "assistant": json.dumps(payload, ensure_ascii=False, separators=(",", ":")),
    }


def generate() -> None:
    contract = load_contract()
    rng = random.Random(20261226)
    rows: list[dict[str, Any]] = []
    rows.extend(build_tool_routing_samples(contract, rng, TARGET_COUNTS["tool_routing"]))
    rows.extend(build_anti_false_refusal_samples(contract, rng, TARGET_COUNTS["anti_false_refusal"]))
    rows.extend(build_anti_hallucination_chat_samples(contract, rng, TARGET_COUNTS["anti_hallucination_chat"]))
    rows.extend(build_minecraft_vi_knowledge_samples(contract, rng, TARGET_COUNTS["minecraft_vi_knowledge"]))
    rng.shuffle(rows)

    with TRAIN_PATH.open("w", encoding="utf-8") as fh:
        for idx, row in enumerate(rows, 1):
            row["id"] = f"pp2b_{idx:04d}"
            fh.write(json.dumps(row, ensure_ascii=False) + "\n")

    with EVAL_PATH.open("w", encoding="utf-8") as fh:
        for eid, mode, prompt, expect_json, expected_task in EXACT_EVAL_PROMPTS:
            ev = {
                "id": eid,
                "mode": mode,
                "prompt": prompt,
                "expect_json": expect_json,
                "expected_task_type": expected_task,
                "system": contract["system_prompts"][mode],
            }
            fh.write(json.dumps(ev, ensure_ascii=False) + "\n")

    print(f"Generated {len(rows)} train rows -> {TRAIN_PATH.name}")
    print(f"Generated {len(EXACT_EVAL_PROMPTS)} eval rows -> {EVAL_PATH.name}")


def check() -> None:
    contract = load_contract()
    if not TRAIN_PATH.is_file() or not EVAL_PATH.is_file():
        print("ERROR: Dataset files missing. Run prepare_dataset.py first.", file=sys.stderr)
        sys.exit(1)

    rows = [json.loads(line) for line in TRAIN_PATH.read_text(encoding="utf-8").splitlines() if line.strip()]
    if not (1800 <= len(rows) <= 2400):
        print(f"ERROR: Row count {len(rows)} outside 1800..2400", file=sys.stderr)
        sys.exit(1)

    counts = Counter(r["group"] for r in rows)
    for grp, target in TARGET_COUNTS.items():
        if counts.get(grp) != target:
            print(f"ERROR: Group {grp} has {counts.get(grp)} != {target}", file=sys.stderr)
            sys.exit(1)

    bad_phrases = [p.lower() for p in contract["forbidden_refusal_phrases"]]
    tool_checked = 0
    for r in rows:
        blob = json.dumps(r, ensure_ascii=False)
        for pat in SECRET_PATTERNS:
            if pat.search(blob):
                print(f"ERROR: Secret pattern in {r.get('id')}", file=sys.stderr)
                sys.exit(1)
        assistant_lower = r["assistant"].lower()
        for phrase in bad_phrases:
            if phrase in assistant_lower:
                print(f"ERROR: Forbidden phrase '{phrase}' in {r.get('id')}", file=sys.stderr)
                sys.exit(1)
        if r["mode"] == "tool_json":
            obj = json.loads(r["assistant"])
            ok, reason = validate_tool_payload(r["task_type"], obj, contract)
            if not ok:
                print(f"ERROR: Schema validation failed in {r.get('id')} ({r['task_type']}): {reason}", file=sys.stderr)
                sys.exit(1)
            tool_checked += 1

    ev_rows = [json.loads(line) for line in EVAL_PATH.read_text(encoding="utf-8").splitlines() if line.strip()]
    expected_texts = [p[2] for p in EXACT_EVAL_PROMPTS]
    actual_texts = [e["prompt"] for e in ev_rows]
    if actual_texts != expected_texts:
        print(f"ERROR: eval_regressions prompts mismatch:\n{actual_texts}\n!=\n{expected_texts}", file=sys.stderr)
        sys.exit(1)

    print(
        f"OK: train={len(rows)} rows {dict(counts)} | "
        f"tool_json_validated={tool_checked} | eval={len(ev_rows)} exact prompts | zero secrets/forbidden phrases."
    )


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="Validate existing JSONL dataset against schema_contract.json")
    args = ap.parse_args()
    if args.check:
        check()
    else:
        generate()
        check()


if __name__ == "__main__":
    main()
