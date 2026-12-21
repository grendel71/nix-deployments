#!/usr/bin/env bash
# Evaluates the workstation NixOS config and checks the Proxmox VE settings.
# Evaluation only: nothing is built or deployed.
# Usage (from the repo root): workstation/tests/proxmox-eval.sh
set -euo pipefail
cfg='.#nixosConfigurations.workstation.config'
fail=0

# check <description> <option path under config> <jq filter that must output true>
check() {
  local desc="$1" attr="$2" filter="$3" json
  if ! json=$(nix eval --accept-flake-config --json "$cfg.$attr" 2>/dev/null); then
    echo "FAIL $desc: $attr does not evaluate"
    fail=1
    return
  fi
  if [ "$(jq -c "$filter" <<<"$json")" = "true" ]; then
    echo "PASS $desc"
  else
    echo "FAIL $desc: $attr = $json"
    fail=1
  fi
}

check "proxmox cache substituter" nix.settings.substituters \
  'index("https://cache.saumon.network/proxmox-nixos") != null'
check "proxmox cache key" nix.settings.trusted-public-keys \
  'index("proxmox-nixos:D9RYSWpQQC/msZUWphOY2I5RLH5Dd6yQcaHIuug7dWM=") != null'

exit "$fail"