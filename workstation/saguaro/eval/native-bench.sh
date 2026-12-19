#!/usr/bin/env bash
set -euo pipefail
label=$1
eval_dir=/var/lib/saguaro/eval
export XDG_CACHE_HOME=/var/lib/saguaro/cache PYTHONUNBUFFERED=1
if systemctl is-active --quiet llama-cpp; then
    echo "Stop llama-cpp before starting the native benchmark" >&2
    exit 1
fi
nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits |
    awk '$1 >= 500 { bad=1 } END { exit bad }'
cd /var/lib/saguaro/src
exec ./saguaro.sh --bench --plain --config "$eval_dir/$label.json" \
    --bench-tokens "$eval_dir/$label-native-tokens.json"
