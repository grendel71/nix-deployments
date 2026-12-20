#!/usr/bin/env bash
set -euo pipefail

if systemctl is-active --quiet strata-serve.service; then
    systemctl stop strata-serve.service
fi

for (( attempt=0; attempt<45; attempt++ )); do
    if ! systemctl is-active --quiet strata-serve.service &&
        nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits |
            awk '$1 >= 500 { bad=1 } END { exit bad }'; then
        exit 0
    fi
    sleep 2
done

echo "Strata is still running or a GPU still uses >= 500 MiB" >&2
nvidia-smi --query-gpu=index,memory.used --format=csv >&2 || true
exit 1
