#!/usr/bin/env bash
set -euo pipefail
export XDG_CACHE_HOME=/var/lib/saguaro/cache PYTHONUNBUFFERED=1
cd /var/lib/saguaro/src
./saguaro.sh --help >/var/lib/saguaro/eval/setup-help.txt
exec .venv/bin/python - <<'PY'
from pathlib import Path
from types import SimpleNamespace
import saguaro as s

root = Path("/var/lib/saguaro")
d = root / "models" / "Qwen4-35B-A3B"
files = sorted(Path("/var/lib/llama-cpp/models").glob("Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-*.gguf"))
assert len(files) == 2, files
a = SimpleNamespace(yes=True, llama_dir=None, repack=False)
llama = s.tools_step(a)
s.qwen4_pack_step(a, d, files, llama, False, "gsq-rco-iq3_xxs")
PY
