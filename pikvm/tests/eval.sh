#!/usr/bin/env bash
# Checks the safety-relevant settings of the pikvm config. Evaluation only.
# Usage (from the repo root): pikvm/tests/eval.sh
set -euo pipefail
cfg='.#nixosConfigurations.pikvm.config'
fail=0

# check <description> <option path under config> <jq filter that must output true>
check() {
  local json
  if json=$(nix eval --json "$cfg.$2" 2>/dev/null) && [ "$(jq -c "$3" <<<"$json")" = true ]; then
    echo "PASS $1"
  else
    echo "FAIL $1: $2 = ${json:-does not evaluate}"
    fail=1
  fi
}

check "standalone gadget is off" 'systemd.services.pikvm-hid.enable' '. == false'
check "kvmd-otg owns the gadget" 'systemd.services.kvmd-otg.enable' '. == true'
check "web on Wi-Fi" 'networking.firewall.interfaces.wlan0.allowedTCPPorts' '. == [80, 443]'
check "web on Ethernet" 'networking.firewall.interfaces.end0.allowedTCPPorts' '. == [80, 443]'
check "web not open everywhere" 'networking.firewall.allowedTCPPorts' 'index(80) == null and index(443) == null'
check "web is IPv4 only (Wi-Fi has a public IPv6 address)" 'services.nginx.virtualHosts.pikvm.listenAddresses' '. == ["0.0.0.0"]'
check "phone console has no API access of its own" 'services.nginx.virtualHosts.pikvm.locations' '[to_entries[] | select(.key | startswith("/m")) | .value.proxyPass] == [null]'
check "ssh stays open" 'networking.firewall.allowedTCPPorts' 'index(22) != null'
check "EDID is still loaded" 'services.udev.extraRules' 'contains("--set-edid")'
check "plaintext password is not deployed" 'sops.secrets' 'has("kvmd-admin-password") | not'
exit "$fail"
