#!/usr/bin/env bash
set -euo pipefail

if (( $# != 1 )); then
    echo "Usage: $0 <config-stem>" >&2
    exit 2
fi

stem=$1
eval_dir=/var/lib/strata/eval
config="${eval_dir}/${stem}.json"
test -r "$config"

if systemctl is-active --quiet strata-serve.service; then
    echo "strata-serve.service is already active." >&2
    exit 1
fi

systemctl stop llama-cpp
for (( attempt=0; attempt<30; attempt++ )); do
    if nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits |
        awk '$1 >= 500 { busy=1 } END { exit (NR != 2 || busy) }'; then
        nvidia-smi --query-gpu=index,memory.used --format=csv | tee "${eval_dir}/vram-idle-${stem}.txt"
        rm -f "${eval_dir}/serve-${stem}.log"
        systemd-run --unit=strata-serve --collect \
            -p LimitMEMLOCK=infinity \
            -E PATH=/run/current-system/sw/bin:/run/wrappers/bin \
            -E NIX_PATH="${NIX_PATH:-}" \
            -E TMPDIR=/var/lib/strata/tmp \
            -E XDG_CACHE_HOME=/var/lib/strata/cache \
            /bin/sh -c "exec /var/lib/strata/eval/run.sh \"$config\" > \"${eval_dir}/serve-${stem}.log\" 2>&1"
        exit 0
    fi
    sleep 2
done

echo "Both GPUs must fall below 500 MiB before Strata can start; restarting llama-cpp." >&2
nvidia-smi --query-gpu=index,memory.used --format=csv >&2 || true
systemctl start llama-cpp
exit 1
