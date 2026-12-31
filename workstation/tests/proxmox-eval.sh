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

check "proxmox ve enabled" services.proxmox-ve.enable '. == true'
check "proxmox ip" services.proxmox-ve.ipAddress '. == "192.168.1.156"'
check "vmbr0 visible in proxmox" services.proxmox-ve.bridges '. == ["vmbr0"]'
check "networkmanager off" networking.networkmanager.enable '. == false'
check "vmbr0 enslaves enp34s0" networking.bridges.vmbr0.interfaces '. == ["enp34s0"]'
check "vmbr0 static address" networking.interfaces.vmbr0.ipv4.addresses \
  '. == [{"address":"192.168.1.156","prefixLength":24}]'
check "default gateway" networking.defaultGateway.address '. == "192.168.1.1"'
check "inference engine off" workstation.llama.engine '. == "none"'
check "8006 open, 8080 closed" networking.firewall.allowedTCPPorts 'index(8080) == null and index(8006) != null'

exit "$fail"