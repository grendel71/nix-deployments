#!/usr/bin/env bash
set -euo pipefail
cd /var/lib/saguaro/src
exec .venv/bin/python - <<'PY'
import json
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import saguaro as s

root = Path("/var/lib/saguaro")
model_root = root / "models"
state = root / "eval" / "Qwen4-35B-A3B-GSQ-RCO"
files = sorted(Path("/var/lib/llama-cpp/models").glob("Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-*.gguf"))
assert len(files) == 2, files
assert all(p.is_file() for p in files)
engine = Path("/var/lib/saguaro/src/build-eval/qfn/saguaro-qfn")
pack = model_root / "Qwen4-35B-A3B" / "pack-gsq-rco-iq3_xxs"
assert (pack / "tokenizer" / "vocab.json").is_file()
config = root / "eval" / "saguaro-gsq-rco-iq3_xxs.json"
args = SimpleNamespace(port=8090, host="0.0.0.0", api_key=None, gpu=None, gpus="0,1",
                       parallel=2, vram_reserve_mib=None, session_saves=None, env=[],
                       qwen4_rb=(12, None, 16))
cards = [{"index": i, "vram_gb": 8, "arch": "6.1", "name": "NVIDIA GeForce GTX 1070"} for i in (0, 1)]
pc = {"backend": "cuda", "gpus": cards}
s.qwen4_engine_path("35b-a3b", files, exe=engine)
with patch.object(s.CN, "locate", return_value=config):
    s.write_config_qwen4(args, pc, {}, "35b-a3b", "ud-iq3_xxs", files, pack, 65536,
                         model_root, state, {}, exe=engine, drafter=files[0])
cfg = json.loads(config.read_text())
cfg["model_name"] = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS"
cfg["reasoning_effort"] = "off"
cfg["installer"].update(quant="GSQ-RCO-IQ3_XXS", qwen4_quant="gsq-rco-iq3_xxs")
cfg["args"] += ["--ple-io", "direct"]
config.write_text(json.dumps(cfg, indent=2) + "\n")
PY
