#!/usr/bin/env bash
set -euo pipefail
cd /var/lib/saguaro/src
eval_dir=/var/lib/saguaro/eval
features=(
    SAGUARO_SM61_DEFAULTS=0 SAGUARO_Q8_SM60=0 SAGUARO_MMQ_KQ=0
    SAGUARO_STAGE_SERVE=0 SAGUARO_P2P_HANDOFF=0 SAGUARO_MTP_Q8_SM60=0
)
for label in saguaro-ud-iq3_xxs saguaro-gsq-rco-iq3_xxs; do
    .venv/bin/python "$eval_dir/compat-config.py" "$eval_dir/$label.json" \
        "$eval_dir/$label-compat-mtp.json" "${features[@]}"
done
.venv/bin/python - <<'PY'
import saguaro as s
import json
from pathlib import Path

root = Path("/var/lib/saguaro/eval")
for path in root.glob("saguaro-*-compat-mtp.json"):
    args = json.loads(path.read_text())["args"]
    pack = Path(args[args.index("--pack") + 1])
    profile = Path(args[args.index("--expert-profile") + 1])
    # Regenerate the same fill-only seed as a new upstream setup.
    profile.unlink()
    s.qwen4_compiled_profile(pack, profile.parent)
PY
