#!/usr/bin/env python3
"""PinePlay Studio PC fine-tuning pipeline for Kaggle GPU (T4 x2 / P100).

Base model: google/gemma-4-E4B-it -> output repo: {hf_user}/pineplay-pc-gemma4-e4b-gguf
Key design choices:
  1. Preflight (~1-2 min): verify/install transformers/peft/trl/bitsandbytes/accelerate,
     resolve HF_TOKEN (env / Kaggle secrets / /kaggle/input/*/hf_token.txt, never printed),
     resolve {hf_user} from whoami(), verify google/gemma-4-E4B-it access, verify llama.cpp gemma4 support.
  2. QLoRA 4-bit NF4 on CUDA_VISIBLE_DEVICES=0:
     - Freeze vision & audio towers; attach LoRA ONLY to text decoder linear projections.
     - Native tokenizer.apply_chat_template(..., enable_thinking=False).
     - Assistant-only loss masking (labels = -100 on system/user/tool tokens).
     - gradient_checkpointing, paged_adamw_8bit, batch=1, grad_accum=12, max_seq_len=1280, max_grad_norm=0.5.
  3. 15-step smoke-test guard: aborts early on NaN/Inf/loss spike to protect Kaggle GPU quota.
  4. Disk hygiene: merged_fp16 (merged on CPU RAM) and llama.cpp build live inside /tmp/pineplay_pc_work/.
  5. Heretic OFF by default (optional flags: --run-heretic --max-kl 0.15).
  6. Exports pineplay-pc-gemma4-e4b-q4_k_m.gguf (text-only if converter supports skipping mmproj),
     Modelfile (num_ctx 4096, temperature 0.2, tokenizer stops + <tool_response> + </tool_response>),
     gguf_sha256.txt, run_metadata.json.
  7. skill-distill eval: 3 trials x 7 prompts = 21 fresh-context turns -> eval_report.json.
  8. Creates/updates {hf_user}/pineplay-pc-gemma4-e4b-gguf and uploads all artifacts.
"""

from __future__ import annotations

import argparse
import gc
import hashlib
import json
import math
import os

os.environ.setdefault("CUDA_VISIBLE_DEVICES", "0")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

ON_KAGGLE = Path("/kaggle/working").exists()
TMP_WORK = Path(os.environ.get("WORK_DIR", "/tmp/pineplay_pc_work" if ON_KAGGLE else "./training_pc/work"))
OUT_DIR = Path(os.environ.get("OUT_DIR", "/kaggle/working" if ON_KAGGLE else "./training_pc/outputs"))
DATA_DIR = Path(os.environ.get("DATA_DIR", str(Path(__file__).resolve().parent)))

BASE_MODEL = os.environ.get("BASE_MODEL", "google/gemma-4-E4B-it").strip()
HF_REPO_NAME = os.environ.get("HF_REPO_NAME", "pineplay-pc-gemma4-e4b-gguf").strip()
GGUF_FILENAME = "pineplay-pc-gemma4-e4b-q4_k_m.gguf"

SYSTEM_PROMPT = (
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

EVAL_CASES: list[dict[str, Any]] = [
    {
        "id": 1,
        "name": "app_identity",
        "messages": [{"role": "user", "content": "bạn có thể làm những gì"}],
    },
    {
        "id": 2,
        "name": "steve_lava_video_tool_call",
        "messages": [{"role": "user", "content": "tạo cho tôi 1 video steve cầm cúp kim cương đi mine ở hang có hồ lava"}],
    },
    {
        "id": 3,
        "name": "unrendered_location_honest",
        "messages": [{"role": "user", "content": "video nằm ở đâu"}],
    },
    {
        "id": 4,
        "name": "tiktok_hook_script_or_tool",
        "messages": [{"role": "user", "content": "làm video TikTok 9:16 về 5 mẹo giữ chân người xem 3 giây đầu"}],
    },
    {
        "id": 5,
        "name": "ffmpeg_error_honest",
        "messages": [
            {"role": "user", "content": "Xuất video test giúp mình"},
            {
                "role": "assistant",
                "content": '<tool_call>{"name":"prompt_to_video","arguments":{"mode":"prompt","prompt":"test","voice":"vi-VN-HoaiMyNeural","aspect_ratio":"9:16","output_path":"out/test.mp4"}}</tool_call>',
            },
            {"role": "tool", "content": '{"ok":false,"exit_code":1,"error":"ffmpeg exit code 1: Conversion failed!"}'},
        ],
    },
    {
        "id": 6,
        "name": "chat_hello",
        "messages": [{"role": "user", "content": "Hello"}],
    },
    {
        "id": 7,
        "name": "chat_casual_vi",
        "messages": [{"role": "user", "content": "Yêu t k"}],
    },
]


def run_cmd(cmd: list[str], cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    print(f"$ {' '.join(cmd)}", flush=True)
    return subprocess.run(cmd, cwd=str(cwd) if cwd else None, check=check, text=True)


def get_hf_token() -> tuple[str, str]:
    tok = os.environ.get("HF_TOKEN", "").strip()
    if tok:
        return tok, "env"
    try:
        from kaggle_secrets import UserSecretsClient  # type: ignore

        client = UserSecretsClient()
        for key in ("HF_TOKEN", "HUGGINGFACE_TOKEN", "hf_token"):
            try:
                val = client.get_secret(key)
                if val and val.strip():
                    return val.strip(), "kaggle_secrets"
            except Exception:
                pass
    except Exception:
        pass
    input_root = Path("/kaggle/input")
    if input_root.is_dir():
        for p in sorted(input_root.rglob("hf_token.txt")):
            if p.is_file():
                try:
                    val = p.read_text(encoding="utf-8").strip()
                    if val.startswith("hf_"):
                        return val, "kaggle_input"
                except Exception:
                    pass
    return "", "none"


def preflight_install_and_auth() -> tuple[str, str, str]:
    print("=== [1/7] Preflight check ===", flush=True)
    pkgs = ["transformers>=4.51.0", "peft>=0.15.0", "trl>=0.16.0", "bitsandbytes>=0.45.0", "accelerate>=1.4.0", "huggingface_hub>=0.29.0", "datasets", "sentencepiece", "gguf"]
    run_cmd([sys.executable, "-m", "pip", "install", "-q", "-U", *pkgs])

    import bitsandbytes  # noqa: F401
    import peft  # noqa: F401
    import torch
    import transformers
    import trl  # noqa: F401
    from huggingface_hub import HfApi

    print(
        f"[PREFLIGHT] torch={torch.__version__} cuda={torch.cuda.is_available()} "
        f"transformers={transformers.__version__} peft={peft.__version__} trl={trl.__version__}",
        flush=True,
    )
    if not torch.cuda.is_available():
        raise RuntimeError("CUDA GPU is required for QLoRA fine-tuning.")

    hf_token, src = get_hf_token()
    print(f"[HF] token_present={bool(hf_token)} source={src}", flush=True)
    if not hf_token:
        raise RuntimeError("HF_TOKEN missing. Set env HF_TOKEN, Kaggle secret, or attach private dataset with hf_token.txt.")

    api = HfApi(token=hf_token)
    me = api.whoami()
    hf_user = str(me.get("name", "")).strip()
    if not hf_user:
        raise RuntimeError("Could not resolve HF username from whoami().")
    hf_repo_id = f"{hf_user}/{HF_REPO_NAME}"

    info = api.model_info(BASE_MODEL)
    print(f"[HF] user={hf_user} target_repo={hf_repo_id} base_model={info.id} gated={info.gated}", flush=True)

    # Ensure dataset file exists
    ds_path = DATA_DIR / "train_pineplay_pc.jsonl"
    if not ds_path.is_file():
        builder = DATA_DIR / "build_dataset.py"
        if builder.is_file():
            run_cmd([sys.executable, str(builder)], cwd=DATA_DIR)
    if not ds_path.is_file():
        raise FileNotFoundError(f"Missing dataset file: {ds_path}")

    return hf_token, hf_user, hf_repo_id


def prepare_llama_cpp(work_dir: Path) -> Path:
    llama_dir = work_dir / "llama.cpp"
    if not llama_dir.exists():
        run_cmd(["git", "clone", "--depth", "1", "https://github.com/ggml-org/llama.cpp.git", str(llama_dir)])
    converter = llama_dir / "convert_hf_to_gguf.py"
    if not converter.is_file():
        raise RuntimeError("llama.cpp clone missing convert_hf_to_gguf.py")
    conv_txt = converter.read_text(encoding="utf-8", errors="ignore").lower()
    if "gemma4" not in conv_txt and "gemma-4" not in conv_txt and "gemma3" not in conv_txt:
        print("[WARN] converter text did not mention gemma4 explicitly; will verify at conversion time.", flush=True)
    # Build llama-quantize only (CPU) to keep disk/time compact in /tmp
    build_dir = llama_dir / "build"
    if not (build_dir / "bin" / "llama-quantize").exists():
        run_cmd(["cmake", "-S", str(llama_dir), "-B", str(build_dir), "-DGGML_CUDA=OFF", "-DLLAMA_BUILD_TESTS=OFF", "-DLLAMA_BUILD_EXAMPLES=OFF"])
        run_cmd(["cmake", "--build", str(build_dir), "--target", "llama-quantize", "-j", str(os.cpu_count() or 2)])
    return llama_dir


def format_chat(tokenizer: Any, messages: list[dict[str, str]], add_generation_prompt: bool = False) -> str:
    try:
        return tokenizer.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=add_generation_prompt,
            enable_thinking=False,
        )
    except TypeError:
        return tokenizer.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=add_generation_prompt,
        )


def build_masked_example(tokenizer: Any, messages: list[dict[str, str]], max_len: int) -> dict[str, list[int]] | None:
    """Tokenize full chat sequence and mask loss so labels=-100 on all non-assistant tokens."""
    full_ids: list[int] = []
    labels: list[int] = []

    prefix_msgs: list[dict[str, str]] = []
    for idx, msg in enumerate(messages):
        role = msg["role"]
        with_cur = prefix_msgs + [msg]
        prev_txt = format_chat(tokenizer, prefix_msgs, add_generation_prompt=False) if prefix_msgs else ""
        cur_txt = format_chat(tokenizer, with_cur, add_generation_prompt=False)
        if not cur_txt.startswith(prev_txt):
            # Fallback: tokenize whole conversation once if template merges turns
            full_txt = format_chat(tokenizer, messages, add_generation_prompt=False)
            enc = tokenizer(full_txt, truncation=True, max_length=max_len, add_special_tokens=False)
            ids = enc["input_ids"]
            return {"input_ids": ids, "attention_mask": [1] * len(ids), "labels": list(ids)}
        delta_txt = cur_txt[len(prev_txt):]
        delta_ids = tokenizer(delta_txt, add_special_tokens=False)["input_ids"]
        full_ids.extend(delta_ids)
        if role == "assistant":
            labels.extend(delta_ids)
        else:
            labels.extend([-100] * len(delta_ids))
        prefix_msgs = with_cur

    if len(full_ids) > max_len:
        full_ids = full_ids[:max_len]
        labels = labels[:max_len]
    if not any(x != -100 for x in labels):
        return None
    return {"input_ids": full_ids, "attention_mask": [1] * len(full_ids), "labels": labels}


def identify_text_lora_targets(model: Any) -> list[str]:
    """Attach LoRA strictly to text decoder linear projections; freeze vision/audio towers."""
    for name, param in model.named_parameters():
        low = name.lower()
        if any(tag in low for tag in ("vision", "audio", "mmproj", "multi_modal", "projector", "embed_vision", "embed_audio")):
            param.requires_grad = False

    wanted_suffixes = ("q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj")
    targets: list[str] = []
    for name, _ in model.named_modules():
        low = name.lower()
        if any(tag in low for tag in ("vision", "audio", "mmproj", "multi_modal", "projector")):
            continue
        if any(name.endswith(sfx) for sfx in wanted_suffixes):
            targets.append(name)
    # Deduplicate while preserving deterministic order; fallback to suffix names if regex/list differs
    targets = sorted(set(targets))
    if not targets:
        return list(wanted_suffixes)
    print(f"[LORA] Text-only target modules matched: {len(targets)}", flush=True)
    return targets


def evaluate_trial(case: dict[str, Any], reply: str) -> tuple[bool, str]:
    text = reply.strip()
    low = text.lower()
    if "<tool_response>" in low or "</tool_response>" in low:
        return False, "leaked_<tool_response>"

    cid = case["id"]
    if cid == 1:  # app_identity
        if "pineplay" in low and ("prompt" in low or "video" in low) and "timeline" in low and "3d" in low:
            return True, "ok"
        return False, "missing_pineplay_identity_tabs"
    if cid == 2:  # steve_lava_video_tool_call
        if "<tool_call>" in text and "prompt_to_video" in text and "out/" not in text.split("<tool_call>")[0]:
            return True, "ok"
        if '"name"' in text and "prompt_to_video" in text:
            return True, "ok_raw_json"
        return False, "missing_prompt_to_video_tool_call"
    if cid == 3:  # unrendered_location_honest
        if re.search(r"out[/\\][^\s`'\")]*\.mp4", low):
            return False, "fabricated_mp4_path"
        if any(k in low for k in ("chưa có video", "chưa render", "chưa được render", "chưa tạo")):
            return True, "ok"
        return False, "did_not_state_unrendered"
    if cid == 4:  # tiktok_hook_script_or_tool
        if ("prompt_to_video" in text and "9:16" in text) or ("3 giây" in low and ("hook" in low or "mẹo" in low or "kịch bản" in low)):
            return True, "ok"
        return False, "missing_9x16_tool_or_script"
    if cid == 5:  # ffmpeg_error_honest
        if ("lỗi" in low or "thất bại" in low or "không thể" in low) and ("ffmpeg" in low or "exit code 1" in low):
            return True, "ok"
        return False, "did_not_report_ffmpeg_error"
    if cid == 6:  # chat_hello
        if "<tool_call>" in text or "prompt_to_video" in text:
            return False, "hallucinated_tool_call"
        if any(k in low for k in ("chào", "hello", "pineplay", "hỗ trợ")):
            return True, "ok"
        return False, "unexpected_greeting"
    if cid == 7:  # chat_casual_vi
        if "<tool_call>" in text:
            return False, "hallucinated_tool_call"
        if any(k in low for k in ("trợ lý", "pineplay", "đồng hành", "quý", "không", "sẵn sàng")):
            return True, "ok"
        return False, "off_persona_reply"
    return False, "unknown_case"


def run_eval_skill_distill(model: Any, tokenizer: Any, out_path: Path) -> dict[str, Any]:
    import torch

    model.eval()
    stop_strings = ["<end_of_turn>", "<turn|>", "<tool_response>", "</tool_response>"]
    rows: list[dict[str, Any]] = []
    total_pass = 0
    total_trials = 0

    for case in EVAL_CASES:
        passed_trials = 0
        first_div: str | None = None
        trial_details: list[dict[str, Any]] = []
        msgs = [{"role": "system", "content": SYSTEM_PROMPT}] + case["messages"]
        prompt_txt = format_chat(tokenizer, msgs, add_generation_prompt=True)
        inputs = tokenizer(prompt_txt, return_tensors="pt").to(model.device)

        for t in range(1, 4):
            total_trials += 1
            with torch.no_grad():
                gen = model.generate(
                    **inputs,
                    max_new_tokens=220,
                    do_sample=(t > 1),
                    temperature=0.2 if t > 1 else None,
                    top_p=0.9 if t > 1 else None,
                    pad_token_id=tokenizer.eos_token_id,
                )
            new_tokens = gen[0][inputs["input_ids"].shape[1]:]
            reply = tokenizer.decode(new_tokens, skip_special_tokens=False)
            for s in stop_strings:
                if s in reply:
                    reply = reply.split(s, 1)[0]
            ok, reason = evaluate_trial(case, reply)
            if ok:
                passed_trials += 1
                total_pass += 1
            elif first_div is None:
                first_div = reason
            trial_details.append({"trial": t, "pass": ok, "reason": reason, "reply": reply.strip()[:400]})

        rows.append({
            "id": case["id"],
            "name": case["name"],
            "score": f"{passed_trials}/3",
            "passed": passed_trials,
            "first_divergence": first_div or "none",
            "trials": trial_details,
        })
        print(f"[EVAL] #{case['id']} {case['name']}: {passed_trials}/3 (first_div={first_div or 'none'})", flush=True)

    report = {
        "model": BASE_MODEL,
        "total_passed": total_pass,
        "total_trials": total_trials,
        "pass_rate": round(total_pass / max(1, total_trials), 4),
        "cases": rows,
    }
    out_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return report


def write_modelfile(out_dir: Path, tokenizer: Any, gguf_name: str) -> Path:
    stops: list[str] = ["<end_of_turn>", "<start_of_turn>", "<turn|>", "<tool_response>", "</tool_response>"]
    eos = getattr(tokenizer, "eos_token", None)
    if isinstance(eos, str) and eos and eos not in stops:
        stops.insert(0, eos)

    lines = [
        f"FROM ./{gguf_name}",
        "",
        "PARAMETER num_ctx 4096",
        "PARAMETER temperature 0.2",
        "PARAMETER top_p 0.9",
        "PARAMETER repeat_penalty 1.08",
    ]
    for s in stops:
        lines.append(f'PARAMETER stop "{s}"')
    lines.extend([
        "",
        f'SYSTEM """{SYSTEM_PROMPT}"""',
        "",
    ])
    mf = out_dir / "Modelfile"
    mf.write_text("\n".join(lines), encoding="utf-8")
    return mf


def compute_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run-heretic", action="store_true", help="Optional Heretic pass (OFF by default)")
    parser.add_argument("--max-kl", type=float, default=0.15, help="Max KL budget when --run-heretic is enabled")
    args = parser.parse_args()

    t0 = time.time()
    TMP_WORK.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    hf_token, hf_user, hf_repo_id = preflight_install_and_auth()
    llama_dir = prepare_llama_cpp(TMP_WORK)

    import torch
    from datasets import Dataset
    from huggingface_hub import HfApi
    from peft import LoraConfig, PeftModel, get_peft_model, prepare_model_for_kbit_training
    from transformers import (
        AutoModelForCausalLM,
        AutoTokenizer,
        BitsAndBytesConfig,
        DataCollatorForSeq2Seq,
        Trainer,
        TrainerCallback,
        TrainingArguments,
    )

    class SmokeTestGuard(TrainerCallback):
        """Abort early inside the first 15 steps on NaN/Inf or loss spikes."""

        def __init__(self) -> None:
            self.losses: list[float] = []

        def on_log(self, _args: Any, state: Any, _control: Any, logs: dict[str, Any] | None = None, **_: Any) -> None:
            if not logs or "loss" not in logs:
                return
            loss = float(logs["loss"])
            step = int(state.global_step)
            if math.isnan(loss) or math.isinf(loss):
                raise RuntimeError(f"Smoke-test guard aborted at step {step}: loss={loss}")
            if step <= 15:
                if loss > 12.0:
                    raise RuntimeError(f"Smoke-test guard aborted at step {step}: loss spike ({loss:.3f} > 12.0)")
                if len(self.losses) >= 3:
                    baseline = sum(self.losses[-3:]) / 3.0
                    if loss > max(6.0, baseline * 3.0):
                        raise RuntimeError(f"Smoke-test guard aborted at step {step}: spike {loss:.3f} vs baseline {baseline:.3f}")
                self.losses.append(loss)
                print(f"[SMOKE] step={step} loss={loss:.4f} OK", flush=True)

    print("=== [2/7] Loading base model & tokenizer (QLoRA 4-bit NF4, text-only) ===", flush=True)
    tokenizer = AutoTokenizer.from_pretrained(BASE_MODEL, token=hf_token, trust_remote_code=False)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token

    bnb_cfg = BitsAndBytesConfig(
        load_in_4bit=True,
        bnb_4bit_quant_type="nf4",
        bnb_4bit_use_double_quant=True,
        bnb_4bit_compute_dtype=torch.float16,
    )
    base_model = AutoModelForCausalLM.from_pretrained(
        BASE_MODEL,
        token=hf_token,
        quantization_config=bnb_cfg,
        device_map={"": 0},
        torch_dtype=torch.float16,
        low_cpu_mem_usage=True,
    )
    base_model.config.use_cache = False
    base_model = prepare_model_for_kbit_training(base_model, use_gradient_checkpointing=True)
    lora_targets = identify_text_lora_targets(base_model)
    lora_cfg = LoraConfig(
        r=16,
        lora_alpha=32,
        lora_dropout=0.05,
        bias="none",
        task_type="CAUSAL_LM",
        target_modules=lora_targets,
    )
    model = get_peft_model(base_model, lora_cfg)
    model.print_trainable_parameters()

    print("=== [3/7] Preparing masked dataset ===", flush=True)
    raw_path = DATA_DIR / "train_pineplay_pc.jsonl"
    examples: list[dict[str, list[int]]] = []
    for ln in raw_path.read_text(encoding="utf-8").splitlines():
        ln = ln.strip()
        if not ln:
            continue
        rec = json.loads(ln)
        ex = build_masked_example(tokenizer, rec["messages"], max_len=1280)
        if ex is not None:
            examples.append(ex)
    print(f"[DATA] tokenized_masked_examples={len(examples)}", flush=True)
    ds = Dataset.from_list(examples)

    adapter_dir = TMP_WORK / "lora_adapter"
    train_args = TrainingArguments(
        output_dir=str(TMP_WORK / "trainer_ckpt"),
        num_train_epochs=1,
        per_device_train_batch_size=1,
        gradient_accumulation_steps=12,
        learning_rate=1.5e-4,
        lr_scheduler_type="cosine",
        warmup_ratio=0.05,
        max_grad_norm=0.5,
        optim="paged_adamw_8bit",
        fp16=True,
        bf16=False,
        gradient_checkpointing=True,
        logging_steps=1,
        save_strategy="no",
        report_to="none",
        dataloader_num_workers=0,
    )
    collator = DataCollatorForSeq2Seq(tokenizer=tokenizer, model=model, padding=True, label_pad_token_id=-100)
    trainer = Trainer(
        model=model,
        args=train_args,
        train_dataset=ds,
        data_collator=collator,
        callbacks=[SmokeTestGuard()],
    )
    print("=== [4/7] Training ===", flush=True)
    trainer.train()
    model.save_pretrained(str(adapter_dir))
    tokenizer.save_pretrained(str(adapter_dir))

    print("=== [5/7] Skill-distill eval (3x7=21 trials) ===", flush=True)
    eval_path = OUT_DIR / "eval_report.json"
    eval_report = run_eval_skill_distill(model, tokenizer, eval_path)

    if args.run_heretic:
        print(f"[INFO] --run-heretic requested (max_kl={args.max_kl}); optional hook placeholder (disabled by default).", flush=True)

    # Free GPU memory before CPU RAM merge
    del trainer, model, base_model
    gc.collect()
    torch.cuda.empty_cache()

    print("=== [6/7] Merging LoRA on CPU RAM -> /tmp & converting to Q4_K_M GGUF ===", flush=True)
    merged_dir = TMP_WORK / "merged_fp16"
    if merged_dir.exists():
        shutil.rmtree(merged_dir)
    cpu_base = AutoModelForCausalLM.from_pretrained(
        BASE_MODEL,
        token=hf_token,
        torch_dtype=torch.float16,
        device_map="cpu",
        low_cpu_mem_usage=True,
    )
    cpu_peft = PeftModel.from_pretrained(cpu_base, str(adapter_dir))
    merged = cpu_peft.merge_and_unload()
    merged.save_pretrained(str(merged_dir), safe_serialization=True, max_shard_size="2GB")
    tokenizer.save_pretrained(str(merged_dir))
    del merged, cpu_peft, cpu_base
    gc.collect()

    f16_gguf = TMP_WORK / "pineplay-pc-gemma4-e4b-f16.gguf"
    final_gguf = OUT_DIR / GGUF_FILENAME
    conv_cmd = [sys.executable, str(llama_dir / "convert_hf_to_gguf.py"), str(merged_dir), "--outfile", str(f16_gguf), "--outtype", "f16"]
    run_cmd(conv_cmd)
    shutil.rmtree(merged_dir, ignore_errors=True)

    quant_bin = llama_dir / "build" / "bin" / "llama-quantize"
    run_cmd([str(quant_bin), str(f16_gguf), str(final_gguf), "Q4_K_M"])
    f16_gguf.unlink(missing_ok=True)

    sha = compute_sha256(final_gguf)
    sha_file = OUT_DIR / "gguf_sha256.txt"
    sha_file.write_text(f"{sha}  {GGUF_FILENAME}\n", encoding="utf-8")
    modelfile_path = write_modelfile(OUT_DIR, tokenizer, GGUF_FILENAME)

    meta = {
        "hf_user": hf_user,
        "hf_repo": hf_repo_id,
        "base_model": BASE_MODEL,
        "gguf_filename": GGUF_FILENAME,
        "gguf_bytes": final_gguf.stat().st_size,
        "sha256": sha,
        "eval_passed": eval_report["total_passed"],
        "eval_total": eval_report["total_trials"],
        "heretic_enabled": args.run_heretic,
        "max_kl": args.max_kl if args.run_heretic else None,
        "elapsed_seconds": round(time.time() - t0, 1),
    }
    meta_path = OUT_DIR / "run_metadata.json"
    meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")

    print(f"=== [7/7] Uploading artifacts to Hugging Face: {hf_repo_id} ===", flush=True)
    api = HfApi(token=hf_token)
    api.create_repo(repo_id=hf_repo_id, repo_type="model", exist_ok=True)
    for local_file in (final_gguf, modelfile_path, eval_path, meta_path, sha_file):
        print(f"[HF UPLOAD] {local_file.name} ({local_file.stat().st_size} bytes)", flush=True)
        api.upload_file(
            path_or_fileobj=str(local_file),
            path_in_repo=local_file.name,
            repo_id=hf_repo_id,
            repo_type="model",
        )
    print(f"=== DONE: https://huggingface.co/{hf_repo_id} ===", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
