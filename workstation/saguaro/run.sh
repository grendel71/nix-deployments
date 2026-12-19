#!/usr/bin/env bash
set -euo pipefail

if (( $# > 1 )); then
    echo "Usage: $0 [config.json]" >&2
    exit 2
fi

config=${1:-/var/lib/saguaro/eval/saguaro-ud-iq3_xxs-compat-mtp.json}
if [[ $config != /* ]]; then
    config=$PWD/$config
fi
cd /var/lib/saguaro/src
export XDG_CACHE_HOME=/var/lib/saguaro/cache

# The upstream launcher raises the available memlock limit and runs the API
# in the foreground with --plain. Quote the config for nix-shell's command.
printf -v launch '%q ' ./saguaro.sh --config "$config" --plain --host 0.0.0.0 --port 8090
exec nix-shell /root/saguaro/shell.nix --run "exec $launch"
