#!/usr/bin/env bash
set -euo pipefail
tmux_bin=/nix/store/ajvll7kw423j98gc0hry86bgic4lanl5-tmux-3.6a/bin/tmux
args=(-S /var/lib/saguaro/tmux.sock)
if "$tmux_bin" "${args[@]}" has-session -t =saguaro 2>/dev/null; then
    "$tmux_bin" "${args[@]}" send-keys -t saguaro:0 C-c
    for attempt in $(seq 1 75); do
        if ! "$tmux_bin" "${args[@]}" has-session -t =saguaro 2>/dev/null; then
            break
        fi
        sleep 2
    done
fi
if "$tmux_bin" "${args[@]}" has-session -t =saguaro 2>/dev/null; then
    echo "Saguaro is still running" >&2
    exit 1
fi
nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits |
    awk '$1 >= 500 { bad=1 } END { exit bad }'
