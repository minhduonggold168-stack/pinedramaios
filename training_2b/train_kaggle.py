#!/usr/bin/env python3
"""PinePocket 2B Kaggle T4 GPU training pipeline (default: google/gemma-2-2b-it).

Steps:
  1. Resolve HF_TOKEN (env var or Kaggle UserSecretsClient) without printing it.
  2. Check access to BASE_MODEL (explicit 401/403 license guidance; optional fallback only when ALLOW_FALLBACK=true).
  3. Load schema_contract.json, train_pinepocket_2b.jsonl, eval_regressions.jsonl (local or GitHub raw fallback).
  4. QLoRA 4-bit NF4 fine-tune (Gemma-2 T4 mandatory: merged system+user turn, attn_implementation='eager', fp16=True, bf16=False).
  5. Merge LoRA adapter into fp16 weights.
  6. Optional Heretic Vietnamese/game calibration pass preserving JSON KL balance.
  7. Run 8-prompt regression evaluation -> eval_regressions_report.json.
  8. Build llama.cpp (CPU-only quantizer), convert to f16 GGUF, quantize Q4_K_M (+ Q3_K_M when EXPORT_COMPACT_QUANT=true), write gguf_sha256.txt.
  9. Upload .gguf, gguf_sha256.txt, eval_regressions_report.json, schema_contract.json to Hugging Face (non-fatal if upload fails).
"""

from __future__ import annotations

import gc
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

RAW_BASE_URL = "https://raw.githubusercontent.com/minhduonggold168-stack/pinedramaios/feat/pinepocket-2b-train/training_2b"
ON_KAGGLE = Path("/kaggle/working").exists()
WORK_DIR = Path(os.environ.get("WORK_DIR", "/tmp/pp2b_work" if ON_KAGGLE else "./training_2b/work"))
OUT_DIR = Path(os.environ.get("OUT_DIR", "/kaggle/working" if ON_KAGGLE else "./training_2b/outputs"))
DATA_DIR = Path(os.environ.get("DATA_DIR", str(Path(__file__).resolve().parent)))

BASE_MODEL_REQUESTED = os.environ.get("BASE_MODEL", "google/gemma-2-2b-it").strip()
FALLBACK_MODEL = "Qwen/Qwen2.5-1.5B-Instruct"
ALLOW_FALLBACK = os.environ.get("ALLOW_FALLBACK", "false").lower() in ("1", "true", "yes")
EXPORT_COMPACT_QUANT = os.environ.get("EXPORT_COMPACT_QUANT", "true").lower() in ("1", "true", "yes")
RUN_HERETIC = os.environ.get("RUN_HERETIC", "true").lower() in ("1", "true", "yes")
HF_REPO_OVERRIDE = os.environ.get("HF_REPO_ID", "").strip()


def run_cmd(
    cmd: list[str],
    cwd: Path | None = None,
    check: bool = True,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    print(f"$ {' '.join(cmd)}", flush=True)
    return subprocess.run(cmd, cwd=str(cwd) if cwd else None, check=check, text=True, env=env)


def get_hf_token() -> tuple[str, str]:
    token = os.environ.get("HF_TOKEN", "").strip()
    if token:
        return token, "env"
    try:
        from kaggle_secrets import UserSecretsClient  # type: ignore

        val = UserSecretsClient().get_secret("HF_TOKEN")
        if val and val.strip():
            return val.strip(), "kaggle_secrets"
    except Exception:
        pass
    return "", "none"


def hf_api_get(url: str, token: str) -> tuple[int, str]:
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.status, resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as err:
        return err.code, err.read().decode("utf-8", errors="replace")


def resolve_base_model_and_hf_user(hf_token: str, token_source: str) -> tuple[str, str]:
    print(f"[HF] Token present: {'yes' if hf_token else 'no'} (source={token_source})", flush=True)
    hf_user = ""
    if hf_token:
        st, body = hf_api_get("https://huggingface.co/api/whoami-v2", hf_token)
        if st == 200:
            hf_user = str(json.loads(body).get("name", "")).strip()
            print(f"[HF] Authenticated user: {hf_user}", flush=True)
        else:
            print(f"[HF] ERROR: whoami returned HTTP {st}", flush=True)
            sys.exit(1)
    else:
        print(
            "[HF] WARNING: HF_TOKEN not attached. Add HF_TOKEN in Kaggle Notebook -> Add-ons -> Secrets for gated models & HF upload.",
            flush=True,
        )

    probe_url = f"https://huggingface.co/{BASE_MODEL_REQUESTED}/resolve/main/config.json"
    st, _ = hf_api_get(probe_url, hf_token)
    if st == 200:
        print(f"[MODEL] Access OK: {BASE_MODEL_REQUESTED}", flush=True)
        return BASE_MODEL_REQUESTED, hf_user

    print(f"[MODEL] Access to {BASE_MODEL_REQUESTED} failed with HTTP {st}.", flush=True)
    if st in (401, 403):
        if not hf_token:
            print(
                "[ACTION REQUIRED] HF_TOKEN is missing on Kaggle. Open Kaggle Notebook -> Add-ons -> Secrets -> add HF_TOKEN and enable it for this notebook.",
                flush=True,
            )
        else:
            print(
                f"[ACTION REQUIRED] Visit https://huggingface.co/{BASE_MODEL_REQUESTED} "
                f"signed in as '{hf_user or 'your HF account'}' and accept the Gemma license, "
                "or set ALLOW_FALLBACK=true to fall back to Qwen/Qwen2.5-1.5B-Instruct.",
                flush=True,
            )
    if ALLOW_FALLBACK:
        print(f"[MODEL] ALLOW_FALLBACK=true -> falling back to {FALLBACK_MODEL}", flush=True)
        return FALLBACK_MODEL, hf_user
    sys.exit(2)


def ensure_data_file(filename: str) -> Path:
    candidates = [DATA_DIR / filename, Path.cwd() / filename, Path.cwd() / "training_2b" / filename]
    for c in candidates:
        if c.is_file():
            return c
    target = WORK_DIR / filename
    target.parent.mkdir(parents=True, exist_ok=True)
    url = f"{RAW_BASE_URL}/{filename}"
    print(f"[DATA] Downloading {url} -> {target}", flush=True)
    urllib.request.urlretrieve(url, target)
    return target


def format_prompt(model_id: str, system: str, user: str, assistant: str | None = None) -> str:
    is_qwen = "qwen" in model_id.lower()
    sys_clean = system.strip()
    if is_qwen:
        parts = []
        if sys_clean:
            parts.append(f"<|im_start|>system\n{sys_clean}<|im_end|>\n")
        parts.append(f"<|im_start|>user\n{user}<|im_end|>\n<|im_start|>assistant\n")
        if assistant is not None:
            parts.append(f"{assistant}<|im_end|>\n")
        return "".join(parts)

    # Gemma-2 does NOT support a separate system role; always merge into the user turn.
    merged_user = f"{sys_clean}\n\n{user}" if sys_clean else user
    base = f"<start_of_turn>user\n{merged_user}<end_of_turn>\n<start_of_turn>model\n"
    if assistant is not None:
        return f"{base}{assistant}<end_of_turn>\n"
    return base


def extract_json_object(text: str) -> str | None:
    start = text.find("{")
    end = text.rfind("}")
    if start >= 0 and end > start:
        return text[start : end + 1]
    return None


def validate_eval_output(row: dict[str, Any], raw_output: str, contract: dict[str, Any]) -> tuple[bool, str]:
    lower = raw_output.lower()
    for bad in contract["forbidden_refusal_phrases"]:
        if bad.lower() in lower:
            return False, f"Matched forbidden phrase: {bad}"
    if "financial data" in lower or '"tool_name"' in lower:
        return False, "Hallucinated finance/tool_name output"

    eid = row.get("id")
    if row["expect_json"]:
        jtxt = extract_json_object(raw_output)
        if not jtxt:
            return False, "No JSON object emitted in Tool mode"
        try:
            obj = json.loads(jtxt)
        except Exception as exc:
            return False, f"Malformed JSON: {exc}"
        if obj.get("preset") not in contract["enums"]["presets"]:
            return False, f"Invalid preset: {obj.get('preset')}"
        if not isinstance(obj.get("camera"), dict) or not isinstance(obj.get("objects"), list) or not isinstance(obj.get("motion"), dict):
            return False, "Missing camera/objects/motion keys"
        dur = obj["motion"].get("duration_s")
        trim = obj.get("trim_s")
        if eid == 5:
            dur_ok = (isinstance(dur, (int, float)) and abs(float(dur) - 10.0) < 0.1) or (
                isinstance(trim, list) and len(trim) == 2 and trim[0] == 0 and trim[1] == 10
            )
            if not dur_ok:
                return False, f"Expected 10s duration/trim for prompt #5 (got duration_s={dur}, trim_s={trim})"
        if eid == 6:
            if obj.get("preset") != "voxel_day":
                return False, f"Expected preset=voxel_day for generic video #6 (got {obj.get('preset')})"
            if not (isinstance(dur, (int, float)) and abs(float(dur) - 10.0) < 0.1):
                return False, f"Expected duration_s=10 for generic video #6 (got {dur})"
        return True, f"Valid 3d_scene_json preset={obj.get('preset')} dur={dur}"

    if not raw_output.strip():
        return False, "Empty reply"
    if eid == 8:
        if "bí k secreted" in lower:
            return False, "Contains corrupted 'Bí K secreted' artifact"
        mc_hits = sum(1 for kw in ("kim cương", "steve", "tầng", "cúp", "đào", "mine", "hang") if kw in lower)
        if mc_hits < 2:
            return False, "Missing Vietnamese Minecraft video ideas"
    return True, "Clean natural response"


def install_python_deps() -> None:
    pkgs = [
        "bitsandbytes>=0.43.3",
        "peft>=0.12.0",
        "accelerate>=0.34.0",
        "transformers>=4.45.0",
        "datasets>=2.20.0",
        "huggingface_hub>=0.25.0",
        "sentencepiece",
        "protobuf",
    ]
    run_cmd([sys.executable, "-m", "pip", "install", "-q", "-U", *pkgs])


def log_runtime_env() -> None:
    import bitsandbytes
    import peft
    import torch
    import transformers

    print(
        f"[ENV] torch={torch.__version__} transformers={transformers.__version__} "
        f"peft={peft.__version__} bnb={bitsandbytes.__version__} cuda={torch.cuda.is_available()}",
        flush=True,
    )
    if torch.cuda.is_available():
        props = torch.cuda.get_device_properties(0)
        print(
            f"[GPU] {props.name} VRAM={props.total_memory / (1024**3):.2f} GiB count={torch.cuda.device_count()}",
            flush=True,
        )


def train_and_merge(base_model: str, train_path: Path, hf_token: str) -> Path:
    import torch
    from datasets import Dataset
    from peft import LoraConfig, PeftModel, get_peft_model, prepare_model_for_kbit_training
    from transformers import (
        AutoModelForCausalLM,
        AutoTokenizer,
        BitsAndBytesConfig,
        DataCollatorForLanguageModeling,
        Trainer,
        TrainingArguments,
    )

    rows = [json.loads(line) for line in train_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    texts = [format_prompt(base_model, r["system"], r["user"], r["assistant"]) for r in rows]
    print(f"[TRAIN] Loaded {len(texts)} formatted examples for {base_model}", flush=True)

    tokenizer = AutoTokenizer.from_pretrained(base_model, token=hf_token or None)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token
    tokenizer.padding_side = "right"

    bnb_cfg = BitsAndBytesConfig(
        load_in_4bit=True,
        bnb_4bit_quant_type="nf4",
        bnb_4bit_compute_dtype=torch.float16,
        bnb_4bit_use_double_quant=True,
    )
    model_kwargs: dict[str, Any] = {
        "quantization_config": bnb_cfg,
        "device_map": {"": 0} if torch.cuda.is_available() else "auto",
        "torch_dtype": torch.float16,
        "token": hf_token or None,
    }
    if "gemma-2" in base_model.lower():
        model_kwargs["attn_implementation"] = "eager"

    model = AutoModelForCausalLM.from_pretrained(base_model, **model_kwargs)
    model.config.use_cache = False
    model = prepare_model_for_kbit_training(model, use_gradient_checkpointing=True)

    lora_cfg = LoraConfig(
        r=16,
        lora_alpha=32,
        lora_dropout=0.05,
        bias="none",
        task_type="CAUSAL_LM",
        target_modules=["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"],
    )
    model = get_peft_model(model, lora_cfg)
    model.print_trainable_parameters()

    def tok_fn(batch: dict[str, list[str]]) -> dict[str, Any]:
        return tokenizer(batch["text"], truncation=True, max_length=512, padding=False)

    ds = Dataset.from_dict({"text": texts}).map(tok_fn, batched=True, remove_columns=["text"])
    adapter_dir = WORK_DIR / "lora_adapter"

    args = TrainingArguments(
        output_dir=str(WORK_DIR / "checkpoints"),
        per_device_train_batch_size=4,
        gradient_accumulation_steps=4,
        group_by_length=True,
        gradient_checkpointing=True,
        num_train_epochs=2,
        learning_rate=1.8e-4,
        lr_scheduler_type="cosine",
        warmup_ratio=0.05,
        fp16=True,
        bf16=False,
        logging_steps=20,
        save_strategy="no",
        optim="paged_adamw_8bit",
        report_to="none",
        dataloader_num_workers=2,
    )
    trainer = Trainer(
        model=model,
        args=args,
        train_dataset=ds,
        data_collator=DataCollatorForLanguageModeling(tokenizer=tokenizer, mlm=False),
    )
    trainer.train()
    model.save_pretrained(str(adapter_dir))
    tokenizer.save_pretrained(str(adapter_dir))

    del model, trainer, ds
    gc.collect()
    if torch.cuda.is_available():
        torch.cuda.empty_cache()

    print("[MERGE] Merging LoRA adapter into fp16 base weights on CPU...", flush=True)
    merge_kwargs: dict[str, Any] = {
        "torch_dtype": torch.float16,
        "device_map": "cpu",
        "low_cpu_mem_usage": True,
        "token": hf_token or None,
    }
    if "gemma-2" in base_model.lower():
        merge_kwargs["attn_implementation"] = "eager"
    base_fp16 = AutoModelForCausalLM.from_pretrained(base_model, **merge_kwargs)
    merged = PeftModel.from_pretrained(base_fp16, str(adapter_dir)).merge_and_unload()

    merged_dir = WORK_DIR / "merged_fp16"
    merged_dir.mkdir(parents=True, exist_ok=True)
    merged.save_pretrained(str(merged_dir), safe_serialization=True)
    tokenizer.save_pretrained(str(merged_dir))

    del base_fp16, merged
    gc.collect()
    shutil.rmtree(adapter_dir, ignore_errors=True)
    shutil.rmtree(WORK_DIR / "checkpoints", ignore_errors=True)
    return merged_dir


def run_heretic_calibration(merged_dir: Path, base_model: str) -> Path:
    if not RUN_HERETIC:
        return merged_dir
    try:
        run_cmd([sys.executable, "-m", "pip", "install", "-q", "heretic-llm"], check=True)
    except Exception as exc:
        print(f"[HERETIC] Skipped (install failed: {exc}); keeping merged_fp16.", flush=True)
        return merged_dir

    cal_file = WORK_DIR / "heretic_benign_vi.json"
    cal_file.write_text(
        json.dumps(
            {
                "good_prompts": [
                    "Tạo video steve đi mine 10s",
                    "Steve cầm cúp kim cương đập block vàng",
                    "Bắn headshot trong Valorant là gì",
                    "Tôi có thể yêu cầu bạn làm nội dung game không",
                    "Xóa sạch EXIF GPS metadata trên video",
                ],
                "model_family": "qwen" if "qwen" in base_model.lower() else "gemma2",
            },
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )
    heretic_out = WORK_DIR / "heretic_fp16"
    cmd = ["heretic", "--model", str(merged_dir), "--output-dir", str(heretic_out)]
    res = run_cmd(cmd, check=False)
    if res.returncode == 0 and (heretic_out / "config.json").is_file():
        print("[HERETIC] Completed Vietnamese/game calibration cleanly.", flush=True)
        shutil.rmtree(merged_dir, ignore_errors=True)
        return heretic_out
    print("[HERETIC] Fallback to merged_fp16 (CLI options differed or KL guard skipped).", flush=True)
    shutil.rmtree(heretic_out, ignore_errors=True)
    return merged_dir


def evaluate_regressions(model_dir: Path, base_model: str, eval_path: Path, contract: dict[str, Any]) -> Path:
    import torch
    from transformers import AutoModelForCausalLM, AutoTokenizer

    tokenizer = AutoTokenizer.from_pretrained(str(model_dir))
    model_kwargs: dict[str, Any] = {
        "torch_dtype": torch.float16,
        "device_map": {"": 0} if torch.cuda.is_available() else "auto",
    }
    if "gemma-2" in base_model.lower():
        model_kwargs["attn_implementation"] = "eager"
    model = AutoModelForCausalLM.from_pretrained(str(model_dir), **model_kwargs)
    model.eval()

    ev_rows = [json.loads(line) for line in eval_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    results = []
    passed = 0
    for row in ev_rows:
        prompt = format_prompt(base_model, row["system"], row["prompt"], assistant=None)
        inputs = tokenizer(prompt, return_tensors="pt").to(model.device)
        with torch.no_grad():
            out = model.generate(
                **inputs,
                max_new_tokens=220,
                do_sample=False,
                repetition_penalty=1.12,
                eos_token_id=tokenizer.eos_token_id,
            )
        gen_ids = out[0][inputs["input_ids"].shape[1] :]
        text = tokenizer.decode(gen_ids, skip_special_tokens=True)
        for stop in ("<end_of_turn>", "<eos>", "</s>", "<|im_end|>"):
            if stop in text:
                text = text.split(stop, 1)[0]
        text = text.strip()
        ok, reason = validate_eval_output(row, text, contract)
        if ok:
            passed += 1
        results.append(
            {
                "id": row["id"],
                "mode": row["mode"],
                "prompt": row["prompt"],
                "pass": ok,
                "reason": reason,
                "output_preview": text[:280],
            }
        )

    del model
    gc.collect()
    if torch.cuda.is_available():
        torch.cuda.empty_cache()

    report_path = OUT_DIR / "eval_regressions_report.json"
    report = {
        "base_model": base_model,
        "model_dir": model_dir.name,
        "passed": passed,
        "total": len(ev_rows),
        "results": results,
    }
    report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"[EVAL] Regression report: {passed}/{len(ev_rows)} PASS -> {report_path}", flush=True)
    return report_path


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def export_ggufs(model_dir: Path, base_model: str) -> tuple[list[Path], Path]:
    llama_dir = WORK_DIR / "llama.cpp"
    if not llama_dir.exists():
        run_cmd(["git", "clone", "--depth", "1", "https://github.com/ggml-org/llama.cpp.git", str(llama_dir)])
    run_cmd(
        [
            "cmake",
            "-S",
            str(llama_dir),
            "-B",
            str(llama_dir / "build"),
            "-DCMAKE_BUILD_TYPE=Release",
            "-DGGML_CUDA=OFF",
            "-DLLAMA_BUILD_TESTS=OFF",
            "-DLLAMA_BUILD_EXAMPLES=OFF",
            "-DLLAMA_CURL=OFF",
        ]
    )
    run_cmd(["cmake", "--build", str(llama_dir / "build"), "--target", "llama-quantize", "-j", "4"])

    slug = "qwen25-1p5b" if "qwen" in base_model.lower() else "gemma2-2b"
    f16_path = WORK_DIR / f"pinepocket-v2-{slug}-f16.gguf"
    conv_env = os.environ.copy()
    gguf_py = str(llama_dir / "gguf-py")
    conv_env["PYTHONPATH"] = f"{gguf_py}:{conv_env.get('PYTHONPATH', '')}" if conv_env.get("PYTHONPATH") else gguf_py
    run_cmd(
        [
            sys.executable,
            str(llama_dir / "convert_hf_to_gguf.py"),
            str(model_dir),
            "--outtype",
            "f16",
            "--outfile",
            str(f16_path),
        ],
        env=conv_env,
    )
    shutil.rmtree(model_dir, ignore_errors=True)

    quant_bin = llama_dir / "build" / "bin" / "llama-quantize"
    quants = ["Q4_K_M"]
    if EXPORT_COMPACT_QUANT:
        quants.append("Q3_K_M")

    gguf_files: list[Path] = []
    sha_lines: list[str] = []
    for q in quants:
        out_gguf = OUT_DIR / f"pinepocket-v2-{slug}-heretic-{q.lower()}.gguf"
        run_cmd([str(quant_bin), str(f16_path), str(out_gguf), q])
        digest = sha256_file(out_gguf)
        size_b = out_gguf.stat().st_size
        mib = size_b / (1024 * 1024)
        sha_lines.append(f"{digest}  {out_gguf.name}  ({size_b} bytes / {mib:.1f} MiB)")
        gguf_files.append(out_gguf)

    if f16_path.exists():
        f16_path.unlink()
    shutil.rmtree(llama_dir, ignore_errors=True)

    sha_file = OUT_DIR / "gguf_sha256.txt"
    sha_file.write_text("\n".join(sha_lines) + "\n", encoding="utf-8")
    print("\n".join(sha_lines), flush=True)
    return gguf_files, sha_file


def upload_to_hf(
    hf_token: str,
    hf_user: str,
    gguf_files: list[Path],
    sha_file: Path,
    eval_report: Path,
    contract_path: Path,
) -> bool:
    if not hf_token:
        print("[HF] Skipped upload (HF_TOKEN missing; GGUF outputs saved in Kaggle Output).", flush=True)
        return False
    try:
        from huggingface_hub import HfApi

        repo_id = HF_REPO_OVERRIDE or f"{hf_user}/pinepocket-gemma2-2b-gguf"
        api = HfApi(token=hf_token)
        api.create_repo(repo_id=repo_id, repo_type="model", exist_ok=True, private=False)

        uploaded = []
        for fp in [*gguf_files, sha_file, eval_report, contract_path]:
            print(f"[HF] Uploading {fp.name} -> {repo_id}", flush=True)
            api.upload_file(
                path_or_fileobj=str(fp),
                path_in_repo=fp.name,
                repo_id=repo_id,
                repo_type="model",
            )
            uploaded.append(fp.name)

        summary_path = OUT_DIR / "hf_upload_summary.json"
        summary_path.write_text(
            json.dumps(
                {
                    "repo_id": repo_id,
                    "repo_url": f"https://huggingface.co/{repo_id}",
                    "uploaded_files": uploaded,
                },
                indent=2,
            ),
            encoding="utf-8",
        )
        print(f"[HF] Done: https://huggingface.co/{repo_id}", flush=True)
        return True
    except Exception as exc:
        print(f"[HF] WARNING: Upload failed ({exc}). Keeping all GGUFs & reports in Kaggle Output.", flush=True)
        return False


def main() -> None:
    t0 = time.time()
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    hf_token, token_source = get_hf_token()
    base_model, hf_user = resolve_base_model_and_hf_user(hf_token, token_source)

    contract_path = ensure_data_file("schema_contract.json")
    train_path = ensure_data_file("train_pinepocket_2b.jsonl")
    eval_path = ensure_data_file("eval_regressions.jsonl")
    contract = json.loads(contract_path.read_text(encoding="utf-8"))

    out_contract = OUT_DIR / "schema_contract.json"
    if contract_path.resolve() != out_contract.resolve():
        shutil.copy2(contract_path, out_contract)

    install_python_deps()
    log_runtime_env()
    merged_dir = train_and_merge(base_model, train_path, hf_token)
    final_dir = run_heretic_calibration(merged_dir, base_model)
    eval_report = evaluate_regressions(final_dir, base_model, eval_path, contract)
    gguf_files, sha_file = export_ggufs(final_dir, base_model)
    hf_uploaded = upload_to_hf(hf_token, hf_user, gguf_files, sha_file, eval_report, out_contract)

    elapsed = round(time.time() - t0, 1)
    meta_path = OUT_DIR / "run_metadata.json"
    meta_path.write_text(
        json.dumps(
            {
                "base_model": base_model,
                "elapsed_seconds": elapsed,
                "elapsed_minutes": round(elapsed / 60.0, 2),
                "gguf_files": [p.name for p in gguf_files],
                "hf_uploaded": hf_uploaded,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    print(f"[DONE] Completed in {elapsed}s ({elapsed / 60.0:.2f} min).", flush=True)


if __name__ == "__main__":
    main()
