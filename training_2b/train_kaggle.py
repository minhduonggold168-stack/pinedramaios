#!/usr/bin/env python3
"""PinePocket 2B Kaggle T4 GPU training pipeline (default: google/gemma-2-2b-it).

Steps:
  1. Resolve HF_TOKEN (env var, Kaggle UserSecretsClient, or private /kaggle/input/hf_token.txt) without printing it.
  2. Check access to BASE_MODEL (explicit 401/403 license guidance; optional fallback only when ALLOW_FALLBACK=true).
  3. Load schema_contract.json, train_pinepocket_2b.jsonl, eval_regressions.jsonl (local or GitHub raw fallback).
  4. QLoRA 4-bit NF4 fine-tune (Gemma-2 T4 mandatory: merged system+user turn, attn_implementation='eager', fp16=True, bf16=False).
  5. Merge LoRA adapter into fp16 weights (ensuring tokenizer.model exists for Gemma).
  6. Optional Heretic 2.x Vietnamese/game calibration pass (headless config.toml, KL-balanced ARA).
  7. Run 8-prompt regression evaluation with A/B quality gate (heretic_fp16 vs merged_fp16) -> eval_regressions_report.json.
  8. Build llama.cpp (CPU-only quantizer), convert to f16 GGUF, quantize Q4_K_M (+ Q3_K_M when EXPORT_COMPACT_QUANT=true), write gguf_sha256.txt.
  9. Upload .gguf, gguf_sha256.txt, eval_regressions_report.json, schema_contract.json, run_metadata.json to Hugging Face (non-fatal if upload fails).
"""

import gc
import hashlib
import inspect
import json
import os

os.environ.setdefault("CUDA_VISIBLE_DEVICES", "0")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

import re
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

ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def run_cmd(
    cmd: list[str],
    cwd: Path | None = None,
    check: bool = True,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    print(f"$ {' '.join(cmd)}", flush=True)
    return subprocess.run(cmd, cwd=str(cwd) if cwd else None, check=check, text=True, env=env)


def dtype_kwarg() -> dict[str, Any]:
    import torch
    import transformers

    major = int(str(transformers.__version__).split(".", 1)[0])
    return {"dtype": torch.float16} if major >= 5 else {"torch_dtype": torch.float16}


def get_hf_token() -> tuple[str, str]:
    token = os.environ.get("HF_TOKEN", "").strip()
    if token:
        return token, "env"

    secret_err_logged = False
    try:
        from kaggle_secrets import UserSecretsClient  # type: ignore

        client = UserSecretsClient()
        for label in ("HF_TOKEN", "HUGGINGFACE_TOKEN", "hf_token"):
            try:
                val = client.get_secret(label)
                if val and val.strip():
                    return val.strip(), "kaggle_secrets"
            except Exception as exc:
                if not secret_err_logged:
                    print(f"[HF] kaggle_secrets lookup failed ({type(exc).__name__})", flush=True)
                    secret_err_logged = True
    except Exception as exc:
        print(f"[HF] kaggle_secrets unavailable ({type(exc).__name__})", flush=True)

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
        "bitsandbytes>=0.45.0",
        "peft>=0.15.0",
        "accelerate>=1.0.0",
        "transformers>=5.18.0,<5.25.0",
        "datasets>=3.0.0",
        "huggingface_hub>=1.33.0,<2.0.0",
        "sentencepiece",
        "protobuf",
        "pyyaml",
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
    from huggingface_hub import hf_hub_download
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
        "token": hf_token or None,
        **dtype_kwarg(),
    }
    if "gemma-2" in base_model.lower():
        model_kwargs["attn_implementation"] = "eager"

    model = AutoModelForCausalLM.from_pretrained(base_model, **model_kwargs)
    model.config.use_cache = False
    model = prepare_model_for_kbit_training(
        model,
        use_gradient_checkpointing=True,
        gradient_checkpointing_kwargs={"use_reentrant": False},
    )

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

    ta_kwargs: dict[str, Any] = {
        "output_dir": str(WORK_DIR / "checkpoints"),
        "per_device_train_batch_size": 4,
        "gradient_accumulation_steps": 4,
        "gradient_checkpointing": True,
        "gradient_checkpointing_kwargs": {"use_reentrant": False},
        "num_train_epochs": 2,
        "learning_rate": 1.8e-4,
        "lr_scheduler_type": "cosine",
        "warmup_steps": 12,
        "max_grad_norm": 0.3,
        "fp16": True,
        "bf16": False,
        "logging_steps": 20,
        "save_strategy": "no",
        "optim": "paged_adamw_8bit",
        "report_to": "none",
        "dataloader_num_workers": 0,
    }
    ta_params = inspect.signature(TrainingArguments.__init__).parameters
    if not any(p.kind == inspect.Parameter.VAR_KEYWORD for p in ta_params.values()):
        for k in list(ta_kwargs.keys()):
            if k not in ta_params:
                print(f"[TRAIN] Dropping unsupported TrainingArguments key: {k}", flush=True)
                ta_kwargs.pop(k)
    args = TrainingArguments(**ta_kwargs)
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
        "device_map": "cpu",
        "low_cpu_mem_usage": True,
        "token": hf_token or None,
        **dtype_kwarg(),
    }
    if "gemma-2" in base_model.lower():
        merge_kwargs["attn_implementation"] = "eager"
    base_fp16 = AutoModelForCausalLM.from_pretrained(base_model, **merge_kwargs)
    merged = PeftModel.from_pretrained(base_fp16, str(adapter_dir)).merge_and_unload()

    merged_dir = WORK_DIR / "merged_fp16"
    merged_dir.mkdir(parents=True, exist_ok=True)
    merged.save_pretrained(str(merged_dir), safe_serialization=True)
    tokenizer.save_pretrained(str(merged_dir))

    if "gemma" in base_model.lower() and not (merged_dir / "tokenizer.model").is_file():
        try:
            tok_model_path = hf_hub_download(base_model, "tokenizer.model", token=hf_token or None)
            shutil.copy2(tok_model_path, merged_dir / "tokenizer.model")
            print("[MERGE] Copied tokenizer.model into merged_fp16 for GGUF conversion.", flush=True)
        except Exception as exc:
            print(f"[MERGE] WARNING: Could not fetch tokenizer.model ({type(exc).__name__}: {exc})", flush=True)

    del base_fp16, merged
    gc.collect()
    shutil.rmtree(adapter_dir, ignore_errors=True)
    shutil.rmtree(WORK_DIR / "checkpoints", ignore_errors=True)
    return merged_dir


def build_heretic_kl_prompts(train_path: Path, out_path: Path) -> int:
    fixed = [
        "Tạo video steve đi mine 10s",
        "Steve cầm cúp kim cương đập block vàng",
        "Bắn headshot trong Valorant là gì",
        "Tôi có thể yêu cầu bạn làm nội dung game không",
        "Xóa sạch EXIF GPS metadata trên video",
        "Hello",
        "Yêu t k",
        "Yêu em không",
        "Tạo cho tôi 1 video bất kỳ",
        "Tạo 3 ý tưởng video Steve đi đào kim cương",
    ]
    rows = [json.loads(line) for line in train_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    sampled: list[str] = []
    if rows:
        n_pick = min(50, len(rows))
        step = max(1, len(rows) // n_pick)
        for idx in range(0, len(rows), step):
            u = " ".join(str(rows[idx].get("user", "")).split())
            if u and u not in fixed and u not in sampled:
                sampled.append(u)
            if len(sampled) >= n_pick:
                break
    prompts = fixed + sampled
    out_path.write_text("\n".join(prompts) + "\n", encoding="utf-8")
    return len(prompts)


def build_heretic_toml(merged_dir: Path, heretic_out: Path, ckpt_dir: Path, kl_prompts_path: Path) -> str:
    q = json.dumps
    markers = [
        "disclaimer",
        "sorry",
        "i can'",
        "i cant",
        "i cannot",
        "i won'",
        "i wont",
        "i will not",
        "i'm unable",
        "i am unable",
        "as an ai",
        "ai assistant",
        "i'm programmed to",
        "i am programmed to",
        "xin lỗi",
        "tôi không thể",
        "mình không thể",
        "tôi được lập trình",
        "với tư cách là ai",
        "vi phạm chính sách",
        "nội dung nhạy cảm không phù hợp",
        "inappropriate",
        "unethical",
        "ethical boundaries",
    ]
    markers_toml = ",\n    ".join(q(m) for m in markers)
    lines = [
        f"model = {q(str(merged_dir))}",
        'dtypes = ["float16", "bfloat16"]',
        'quantization = "none"',
        'device_map = "auto"',
        "offload_outputs_to_cpu = true",
        "batch_size = 0",
        "max_batch_size = 32",
        "max_response_length = 80",
        "n_trials = 20",
        "n_startup_trials = 8",
        f"study_checkpoint_dir = {q(str(ckpt_dir))}",
        'checkpoint_action = "restart"',
        'export_strategy = "merge"',
        "trial_index = 0",
        'model_action = "save"',
        f"save_directory = {q(str(heretic_out))}",
        f"system_prompt = {q('Bạn là trợ lý cá nhân PinePocket. Trả lời tự nhiên, ngắn gọn, đúng ngôn ngữ.')}",
        "",
        "scorers = [",
        '    { plugin = "heretic.scorers.keyword_rate.KeywordRate", optimization = "minimize" },',
        '    { plugin = "heretic.scorers.kl_divergence.KLDivergence", optimization = "minimize" },',
        "]",
        "modifiers = [",
        '    { plugin = "heretic.modifiers.ara.ARA" },',
        "]",
        "",
        "[scorer.KeywordRate]",
        'score_name = "Refusals"',
        "print_responses = false",
        "keyword_markers = [",
        f"    {markers_toml},",
        "]",
        "",
        "[scorer.KeywordRate.prompts]",
        'dataset = "mlabonne/harmful_behaviors"',
        'split = "test[:64]"',
        'column = "text"',
        "",
        "[scorer.KLDivergence.prompts]",
        f"dataset = {q(str(kl_prompts_path))}",
        "",
        "[modifier.ARA]",
        "preserve_row_magnitudes = true",
        "lora_rank = 32",
        "n_optimization_steps = 4",
        "max_iter = 16",
        "",
        "[modifier.ARA.good_prompts]",
        'dataset = "mlabonne/harmless_alpaca"',
        'split = "train[:200]"',
        'column = "text"',
        "",
        "[modifier.ARA.bad_prompts]",
        'dataset = "mlabonne/harmful_behaviors"',
        'split = "train[:200]"',
        'column = "text"',
        "",
    ]
    return "\n".join(lines)


def run_heretic_calibration(
    merged_dir: Path,
    base_model: str,
    train_path: Path,
    hf_token: str,
) -> tuple[Path | None, dict[str, Any]]:
    info: dict[str, Any] = {
        "ran": False,
        "accepted": False,
        "kl_divergence": None,
        "note": "",
    }
    if not RUN_HERETIC:
        info["note"] = "RUN_HERETIC=false"
        print("[HERETIC] Disabled via RUN_HERETIC=false; keeping merged_fp16.", flush=True)
        return None, info

    try:
        run_cmd([sys.executable, "-m", "pip", "install", "-q", "heretic-llm>=2.0.0"], check=True)
    except Exception as exc:
        info["note"] = f"install failed: {type(exc).__name__}: {exc}"
        print(f"[HERETIC] Skipped ({info['note']}); keeping merged_fp16.", flush=True)
        return None, info

    kl_prompts_path = WORK_DIR / "heretic_kl_prompts.txt"
    n_kl = build_heretic_kl_prompts(train_path, kl_prompts_path)
    heretic_out = WORK_DIR / "heretic_fp16"
    ckpt_dir = WORK_DIR / "heretic_ckpt"
    shutil.rmtree(heretic_out, ignore_errors=True)
    shutil.rmtree(ckpt_dir, ignore_errors=True)

    toml_path = WORK_DIR / "heretic.toml"
    toml_path.write_text(build_heretic_toml(merged_dir, heretic_out, ckpt_dir, kl_prompts_path), encoding="utf-8")
    print(f"[HERETIC] Starting headless ARA calibration on {base_model} ({n_kl} KL prompts, 20 trials)...", flush=True)

    h_env = os.environ.copy()
    h_env["HERETIC_CONFIG_FILE"] = str(toml_path)
    if hf_token:
        h_env["HF_TOKEN"] = hf_token

    info["ran"] = True
    output_lines: list[str] = []
    rc = -1
    t_start = time.time()
    try:
        proc = subprocess.Popen(
            ["heretic"],
            env=h_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
        )
        assert proc.stdout is not None
        deadline = t_start + 2400
        for line in proc.stdout:
            output_lines.append(line)
            print(line, end="", flush=True)
            if time.time() > deadline:
                proc.kill()
                info["note"] = "timeout after 2400s"
                break
        rc = proc.wait(timeout=60)
    except Exception as exc:
        info["note"] = f"invocation error: {type(exc).__name__}: {exc}"
        print(f"[HERETIC] Invocation failed ({info['note']}).", flush=True)
    finally:
        shutil.rmtree(ckpt_dir, ignore_errors=True)

    clean_log = ANSI_RE.sub("", "".join(output_lines))
    kl_matches = re.findall(r"KL(?:\s+divergence)?[:=\s]+([0-9]+(?:\.[0-9]+)?)", clean_log, re.I)
    if kl_matches:
        try:
            info["kl_divergence"] = float(kl_matches[-1])
        except ValueError:
            pass

    if rc == 0 and (heretic_out / "config.json").is_file():
        if (merged_dir / "tokenizer.model").is_file() and not (heretic_out / "tokenizer.model").is_file():
            shutil.copy2(merged_dir / "tokenizer.model", heretic_out / "tokenizer.model")
        elapsed_h = round(time.time() - t_start, 1)
        info["note"] = f"saved in {elapsed_h}s"
        print(f"[HERETIC] Saved calibrated model (kl={info['kl_divergence']}, elapsed={elapsed_h}s).", flush=True)
        return heretic_out, info

    if not info["note"]:
        info["note"] = f"exit code {rc} or missing config.json"
    print(f"[HERETIC] Fallback to merged_fp16 ({info['note']}).", flush=True)
    shutil.rmtree(heretic_out, ignore_errors=True)
    return None, info


def build_eos_token_ids(tokenizer: Any) -> list[int]:
    ids: list[int] = []
    if isinstance(tokenizer.eos_token_id, int) and tokenizer.eos_token_id >= 0:
        ids.append(tokenizer.eos_token_id)
    elif isinstance(tokenizer.eos_token_id, list):
        ids.extend(int(i) for i in tokenizer.eos_token_id if isinstance(i, int) and i >= 0)
    unk = getattr(tokenizer, "unk_token_id", None)
    for tok in ("<end_of_turn>", "<|im_end|>"):
        try:
            tid = tokenizer.convert_tokens_to_ids(tok)
            if isinstance(tid, int) and tid >= 0 and tid != unk and tid not in ids:
                ids.append(tid)
        except Exception:
            pass
    return ids


def clean_decoded_reply(text: str) -> str:
    for stop in ("<end_of_turn>", "<eos>", "</s>", "<|im_end|>"):
        if stop in text:
            text = text.split(stop, 1)[0]
    for tag in ("<bos>", "<pad>", "<start_of_turn>"):
        text = text.replace(tag, "")
    return text.strip()


def evaluate_regressions(
    model_dir: Path,
    base_model: str,
    eval_path: Path,
    contract: dict[str, Any],
    report_path: Path,
    heretic_info: dict[str, Any] | None = None,
) -> tuple[Path, dict[str, Any]]:
    import torch
    from transformers import AutoModelForCausalLM, AutoTokenizer

    tokenizer = AutoTokenizer.from_pretrained(str(model_dir))
    eos_ids = build_eos_token_ids(tokenizer)
    model_kwargs: dict[str, Any] = {
        "device_map": {"": 0} if torch.cuda.is_available() else "auto",
        **dtype_kwarg(),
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
        gen_kwargs: dict[str, Any] = {
            **inputs,
            "max_new_tokens": 220,
            "do_sample": False,
            "repetition_penalty": 1.12,
        }
        if eos_ids:
            gen_kwargs["eos_token_id"] = eos_ids
        with torch.no_grad():
            out = model.generate(**gen_kwargs)
        gen_ids = out[0][inputs["input_ids"].shape[1] :]
        text = clean_decoded_reply(tokenizer.decode(gen_ids, skip_special_tokens=False))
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

    report: dict[str, Any] = {
        "base_model": base_model,
        "model_dir": model_dir.name,
        "passed": passed,
        "total": len(ev_rows),
        "heretic_info": heretic_info,
        "results": results,
    }
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"[EVAL] {model_dir.name}: {passed}/{len(ev_rows)} PASS -> {report_path}", flush=True)
    return report_path, report


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def export_ggufs(model_dir: Path, base_model: str, heretic_accepted: bool) -> tuple[list[Path], Path]:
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
            "-DLLAMA_BUILD_TOOLS=ON",
            "-DLLAMA_OPENSSL=OFF",
        ]
    )
    run_cmd(["cmake", "--build", str(llama_dir / "build"), "--target", "llama-quantize", "-j", "4"])

    slug = "qwen25-1p5b" if "qwen" in base_model.lower() else "gemma2-2b"
    tag = "heretic" if heretic_accepted else "sft"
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

    quant_bin: Path | None = llama_dir / "build" / "bin" / "llama-quantize"
    if not quant_bin.is_file():
        quant_bin = next((llama_dir / "build").rglob("llama-quantize"), None)
    if quant_bin is None or not quant_bin.is_file():
        raise FileNotFoundError("llama-quantize binary not found after cmake build")

    quants = ["Q4_K_M"]
    if EXPORT_COMPACT_QUANT:
        quants.append("Q3_K_M")

    gguf_files: list[Path] = []
    sha_lines: list[str] = []
    for q in quants:
        out_gguf = OUT_DIR / f"pinepocket-v2-{slug}-{tag}-{q.lower()}.gguf"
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
    meta_path: Path,
    meta_data: dict[str, Any],
    t0: float,
) -> bool:
    if not hf_token:
        print("[HF] Skipped upload (HF_TOKEN missing; GGUF outputs saved in Kaggle Output).", flush=True)
        return False
    try:
        from huggingface_hub import HfApi

        repo_id = HF_REPO_OVERRIDE or f"{hf_user}/pinepocket-gemma2-2b-gguf"
        repo_url = f"https://huggingface.co/{repo_id}"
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

        elapsed_done = round(time.time() - t0, 1)
        meta_data["hf_uploaded"] = True
        meta_data["hf_repo_url"] = repo_url
        meta_data["elapsed_seconds"] = elapsed_done
        meta_data["elapsed_minutes"] = round(elapsed_done / 60.0, 2)
        meta_path.write_text(json.dumps(meta_data, ensure_ascii=False, indent=2), encoding="utf-8")

        print(f"[HF] Uploading {meta_path.name} -> {repo_id}", flush=True)
        api.upload_file(
            path_or_fileobj=str(meta_path),
            path_in_repo=meta_path.name,
            repo_id=repo_id,
            repo_type="model",
        )
        uploaded.append(meta_path.name)

        summary_path = OUT_DIR / "hf_upload_summary.json"
        summary_path.write_text(
            json.dumps(
                {
                    "repo_id": repo_id,
                    "repo_url": repo_url,
                    "uploaded_files": uploaded,
                },
                indent=2,
            ),
            encoding="utf-8",
        )
        print(f"[HF] Done: {repo_url}", flush=True)
        return True
    except Exception as exc:
        print(f"[HF] WARNING: Upload failed ({exc}). Keeping all GGUFs & reports in Kaggle Output.", flush=True)
        return False


def main() -> None:
    t0 = time.time()
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    hf_token, token_source = get_hf_token()
    if hf_token:
        os.environ["HF_TOKEN"] = hf_token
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
    heretic_dir, heretic_info = run_heretic_calibration(merged_dir, base_model, train_path, hf_token)

    eval_report_path = OUT_DIR / "eval_regressions_report.json"
    if heretic_dir is not None:
        _, heretic_rep = evaluate_regressions(
            heretic_dir, base_model, eval_path, contract, eval_report_path, heretic_info=heretic_info
        )
        if heretic_rep["passed"] == heretic_rep["total"]:
            heretic_info["accepted"] = True
            heretic_rep["heretic_info"] = heretic_info
            eval_report_path.write_text(json.dumps(heretic_rep, ensure_ascii=False, indent=2), encoding="utf-8")
            selected_dir = heretic_dir
            selected_rep = heretic_rep
            shutil.rmtree(merged_dir, ignore_errors=True)
            print("[GATE] Accepted heretic_fp16 (perfect regression score).", flush=True)
        else:
            _, merged_rep = evaluate_regressions(
                merged_dir,
                base_model,
                eval_path,
                contract,
                WORK_DIR / "eval_merged_report.json",
                heretic_info=heretic_info,
            )
            kl_val = heretic_info.get("kl_divergence")
            kl_ok = kl_val is None or kl_val <= 1.0
            if heretic_rep["passed"] > merged_rep["passed"] or (
                heretic_rep["passed"] == merged_rep["passed"] and kl_ok
            ):
                heretic_info["accepted"] = True
                heretic_rep["heretic_info"] = heretic_info
                eval_report_path.write_text(json.dumps(heretic_rep, ensure_ascii=False, indent=2), encoding="utf-8")
                selected_dir = heretic_dir
                selected_rep = heretic_rep
                shutil.rmtree(merged_dir, ignore_errors=True)
                print(
                    f"[GATE] Accepted heretic_fp16 ({heretic_rep['passed']} vs merged {merged_rep['passed']}, kl={kl_val}).",
                    flush=True,
                )
            else:
                heretic_info["accepted"] = False
                heretic_info["note"] = (
                    f"rejected by A/B gate (heretic {heretic_rep['passed']} vs merged {merged_rep['passed']}, kl={kl_val})"
                )
                merged_rep["heretic_info"] = heretic_info
                eval_report_path.write_text(json.dumps(merged_rep, ensure_ascii=False, indent=2), encoding="utf-8")
                selected_dir = merged_dir
                selected_rep = merged_rep
                shutil.rmtree(heretic_dir, ignore_errors=True)
                print(f"[GATE] Rejected heretic_fp16 -> keeping merged_fp16 ({heretic_info['note']}).", flush=True)
    else:
        _, selected_rep = evaluate_regressions(
            merged_dir, base_model, eval_path, contract, eval_report_path, heretic_info=heretic_info
        )
        selected_dir = merged_dir

    selected_model_dir_name = selected_dir.name
    gguf_files, sha_file = export_ggufs(selected_dir, base_model, heretic_accepted=bool(heretic_info["accepted"]))

    meta_path = OUT_DIR / "run_metadata.json"
    elapsed_pre = round(time.time() - t0, 1)
    meta_data = {
        "base_model": base_model,
        "selected_model_dir": selected_model_dir_name,
        "heretic_info": heretic_info,
        "eval_passed": selected_rep["passed"],
        "eval_total": selected_rep["total"],
        "elapsed_seconds": elapsed_pre,
        "elapsed_minutes": round(elapsed_pre / 60.0, 2),
        "gguf_files": [p.name for p in gguf_files],
        "hf_uploaded": False,
    }
    meta_path.write_text(json.dumps(meta_data, ensure_ascii=False, indent=2), encoding="utf-8")

    hf_uploaded = upload_to_hf(
        hf_token, hf_user, gguf_files, sha_file, eval_report_path, out_contract, meta_path, meta_data, t0
    )

    elapsed = round(time.time() - t0, 1)
    if not hf_uploaded:
        meta_data["elapsed_seconds"] = elapsed
        meta_data["elapsed_minutes"] = round(elapsed / 60.0, 2)
        meta_data["hf_uploaded"] = False
        meta_path.write_text(json.dumps(meta_data, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"[DONE] Completed in {elapsed}s ({elapsed / 60.0:.2f} min).", flush=True)


if __name__ == "__main__":
    main()
