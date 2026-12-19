#!/usr/bin/env bash
set -euo pipefail

tmux_bin=/nix/store/ajvll7kw423j98gc0hry86bgic4lanl5-tmux-3.6a/bin/tmux
tmux_socket=/var/lib/saguaro/tmux.sock

if "$tmux_bin" -S "$tmux_socket" has-session -t =saguaro 2>/dev/null; then
    "$tmux_bin" -S "$tmux_socket" send-keys -t saguaro:0 C-c
    for attempt in $(seq 1 75); do
        if ! "$tmux_bin" -S "$tmux_socket" has-session -t =saguaro 2>/dev/null; then
            break
        fi
        sleep 2
    done
fi
if "$tmux_bin" -S "$tmux_socket" has-session -t =saguaro 2>/dev/null; then
    echo "Saguaro tmux session is still running" >&2
    exit 1
fi
# Busy GPUs are reported, not fatal: restoring the production service matters
# more than a clean handoff (systemd restarts it if a leftover process blocks it).
if ! systemctl is-active --quiet llama-cpp &&
    ! nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits |
        awk '$1 >= 500 { bad=1 } END { exit bad }'; then
    echo "warning: a GPU still uses >= 500 MiB; starting llama-cpp anyway" >&2
    nvidia-smi --query-gpu=index,memory.used --format=csv >&2 || true
fi
systemctl start llama-cpp
for attempt in $(seq 1 90); do
    result=$(curl -s --max-time 3 http://127.0.0.1:8080/health || true)
    if [[ "$result" == '{"status":"ok"}' ]]; then
        printf '%s\n' "$result"
        exit 0
    fi
    sleep 2
done
echo "llama.cpp health never reached ok; last response: $result" >&2
exit 1
