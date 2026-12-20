#!/usr/bin/env bash
set -euo pipefail

if (( $# > 1 )); then
    echo "Usage: $0 [config.json]" >&2
    exit 2
fi

if systemctl is-active --quiet llama-cpp.service; then
    echo "llama-cpp.service is active. Stop it and wait for both GPUs to fall below 500 MiB before launching Strata." >&2
    exit 1
fi

config=${1:-/var/lib/strata/eval/strata-gsq-rco-iq3_xxs.json}
if [[ $config != /* ]]; then
    config=$PWD/$config
fi

export TMPDIR=/var/lib/strata/tmp
export XDG_CACHE_HOME=/var/lib/strata/cache
export PYTHONUNBUFFERED=1

printf -v cfg_q '%q' "$config"
exec nix-shell /root/saguaro/shell.nix --run "
  set -euo pipefail
  zlib_lib=\$(dirname \"\$(ldd \"\$(python3 -c \"import zlib; print(zlib.__file__)\")\" | awk '/libz\\.so\\.1 =>/ {print \$3}')\")
  export LD_LIBRARY_PATH=\"\${zlib_lib}\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}\"
  cd /var/lib/strata/src/terminal
  exec /var/lib/strata/venv/bin/python serve/server.py --engine strata --config $cfg_q --host 127.0.0.1 --port 8090
"
