# Shared helper for the workstation eval tests. Source it; do not run it.
# Evaluation only: nothing is built or deployed.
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
