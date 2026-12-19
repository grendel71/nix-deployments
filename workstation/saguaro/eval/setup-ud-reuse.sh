#!/usr/bin/env bash
set -euo pipefail
export XDG_CACHE_HOME=/var/lib/saguaro/cache PYTHONUNBUFFERED=1
cd /var/lib/saguaro/src
PYTHONPATH=/var/lib/saguaro/src .venv/bin/python /var/lib/saguaro/eval/reuse-qfn.py --setup --model qwen4-35b-a3b --qwen4-quant UD-IQ3_XXS --gpus 0,1 \
    --models-dir /var/lib/saguaro/models --context 65536 --ram-budget-gib 16 \
    --drafting on --parallel 2 --no-vision --host 0.0.0.0 --port 8090 \
    --plain --yes --download-model --no-start
