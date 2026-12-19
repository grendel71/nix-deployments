#!/usr/bin/env bash
set -euo pipefail
eval_dir=/var/lib/saguaro/eval
config="$eval_dir/$1.json"
test -r "$config"
tmux_bin=/nix/store/ajvll7kw423j98gc0hry86bgic4lanl5-tmux-3.6a/bin/tmux
test ! "$("$tmux_bin" -S /var/lib/saguaro/tmux.sock list-sessions -F '#{session_name}' 2>/dev/null | awk '$0 == "saguaro"')"
systemctl stop llama-cpp
for (( attempt=0; attempt<30; attempt++ )); do
    if nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits |
        awk '$1 >= 500 { busy=1 } END { exit (NR != 2 || busy) }'; then
        nvidia-smi --query-gpu=index,memory.used --format=csv | tee "$eval_dir/vram-idle-$1.txt"
        printf -v launch 'exec %q %q > %q 2>&1' "$eval_dir/run.sh" "$config" "$eval_dir/serve-$1.log"
        exec "$tmux_bin" -S /var/lib/saguaro/tmux.sock new -d -s saguaro "$launch"
    fi
    sleep 2
done
echo "Both GPUs must fall below 500 MiB before Saguaro can start; restarting llama-cpp." >&2
nvidia-smi --query-gpu=index,memory.used --format=csv >&2 || true
systemctl start llama-cpp
exit 1
