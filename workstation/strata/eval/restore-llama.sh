#!/usr/bin/env bash
set -euo pipefail

if systemctl is-active --quiet strata-serve.service; then
    systemctl stop strata-serve.service || true
fi

for (( attempt=0; attempt<30; attempt++ )); do
    if ! systemctl is-active --quiet strata-serve.service; then
        break
    fi
    sleep 2
done

if ! systemctl is-active --quiet llama-cpp &&
    ! nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits |
        awk '$1 >= 500 { bad=1 } END { exit bad }'; then
    echo "warning: a GPU still uses >= 500 MiB; starting llama-cpp anyway" >&2
    nvidia-smi --query-gpu=index,memory.used --format=csv >&2 || true
fi

systemctl start llama-cpp
for (( attempt=0; attempt<90; attempt++ )); do
    result=$(curl -s --max-time 3 http://127.0.0.1:8080/health || true)
    if [[ "$result" == '{"status":"ok"}' ]]; then
        printf '%s\n' "$result"
        exit 0
    fi
    sleep 2
done

echo "llama.cpp health never reached ok; last response: ${result:-<empty>}" >&2
exit 1
