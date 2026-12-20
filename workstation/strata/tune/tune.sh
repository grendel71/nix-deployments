#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "Usage: $0 NAME OVERRIDES.json [cold|warm] [-- BENCH_ARGS...]" >&2
    exit 2
}

(( $# >= 2 )) || usage
name=$1
overrides=$2
shift 2
mode=warm
if (( $# )) && [[ $1 != -- ]]; then
    mode=${1:-warm}
    shift
fi
if [[ ! $name =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ || $name == bin ||
      ( $mode != cold && $mode != warm ) ]]; then
    echo "Use a run name other than bin and a mode of cold or warm." >&2
    exit 2
fi
if (( $# )); then
    [[ $1 == -- ]] || usage
    shift
fi
bench_args=("$@")
hold=${TUNE_HOLD:-0}
if [[ $hold != 0 && $hold != 1 ]]; then
    echo "TUNE_HOLD must be 0 or 1." >&2
    exit 2
fi

root=/var/lib/strata/tune
run_dir=$root/$name
bin=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
terminal=/var/lib/strata/src/terminal
url=http://127.0.0.1:8090
model=qwen4-35b

mkdir -p "$root"
exec 9>"$root/runner.lock"
if ! flock -n 9; then
    echo "Another Strata tuning run is in progress." >&2
    exit 1
fi
mkdir -p "$run_dir"
out=$(mktemp -d "$run_dir/$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")
ln -s -- "${out##*/}" "$out/latest-link"
mv -Tf -- "$out/latest-link" "$run_dir/latest"
printf '%s\n' "$mode" > "$out/mode.txt"

for unit in strata-tune.service strata-tune-guard.service; do
    if [[ $(systemctl show -p LoadState --value "$unit") != not-found ]]; then
        echo "$unit already exists." >&2
        exit 1
    fi
done
listeners=$(ss -H -ltn 'sport = :8090')
if [[ -n $listeners ]]; then
    echo "Port 8090 already has a listener. Production was left running." >&2
    exit 1
fi

# The NixOS unit has one ExecStart with unquoted, space-free store paths.
exec_start=$(systemctl show -p ExecStart --value strata.service)
if [[ $exec_start =~ argv\[\]=([^[:space:]]+)[[:space:]].*[[:space:]]--config[[:space:]]([^[:space:]]+) ]]; then
    python=${BASH_REMATCH[1]}
    baseline=${BASH_REMATCH[2]}
else
    echo "Could not find the production Python and config in strata.service ExecStart." >&2
    exit 1
fi
test -x "$python" && test -r "$baseline" || exit 1
test -r "$bin/qwen_bench.py" && test -r "$bin/quality_gate.py" && test -r "$terminal/serve/server.py" || exit 1
test -r "$bin/tune_guard.py" && test -r "$bin/tune_results.py" || exit 1

bench_args+=(--url "$url" --model "$model" --label "$name" --out "$out/bench.raw.json")
"$python" -B "$bin/qwen_bench.py" preflight "${bench_args[@]}"

if [[ $overrides =~ ^[[:space:]]*\{ ]]; then
    printf '%s\n' "$overrides" > "$out/overrides.json"
    overrides=$out/overrides.json
fi
"$python" -B "$bin/make_variant.py" "$baseline" "$overrides" "$out/config.json"
# Strata only emits engine diagnostics when its config specifies a log file.
"$python" -B - "$out/config.json" "$out/server.log" <<'PY'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
config = json.loads(path.read_text())
config["log"] = sys.argv[2]
path.write_text(json.dumps(config, indent=2) + "\n")
PY
: > "$out/server.log"

verify_variant_listener() {
    local cgroup sockets row pid proc_group match
    cgroup=$(systemctl show -p ControlGroup --value strata-tune.service) || return 1
    sockets=$(ss -H -ltnp 'sport = :8090') || return 1
    [[ -n $cgroup && -n $sockets ]] || return 1
    while IFS= read -r row; do
        [[ $row =~ pid=([0-9]+) ]] || return 1
        while [[ $row =~ pid=([0-9]+) ]]; do
            match=${BASH_REMATCH[0]}
            pid=${BASH_REMATCH[1]}
            proc_group=$(<"/proc/$pid/cgroup") || return 1
            [[ $proc_group == "0::$cgroup" || $proc_group == "0::$cgroup/"* ]] || return 1
            printf '%s\n' "$pid"
            row=${row#*"$match"}
        done
    done <<< "$sockets"
}

wait_variant_health() {
    local deadline=$((SECONDS + 300)) remaining seconds response
    while (( (remaining = deadline - SECONDS) > 0 )); do
        if ! systemctl is-active --quiet strata-tune.service; then
            echo "strata-tune.service exited before it was healthy. See $out/server.log." >&2
            return 1
        fi
        seconds=$((remaining < 2 ? remaining : 2))
        if response=$(curl -fsS --max-time "$seconds" "$url/health" 2>/dev/null) &&
            "$python" -B -c 'import json, sys; sys.exit(json.load(sys.stdin).get("loaded") is not True)' \
                <<< "$response" 2>/dev/null; then
            if ! verify_variant_listener > "$out/listener-pids.txt"; then
                echo "Port 8090 does not belong to strata-tune.service." >&2
                return 1
            fi
            printf '%s\n' "$response"
            return 0
        fi
        sleep 1
    done
    echo "Port 8090 did not report loaded within 300 seconds." >&2
    return 1
}

client_pid=
summary=
stop_client() {
    local deadline=$((SECONDS + 20))
    if [[ -z $client_pid ]]; then
        return
    fi
    kill -TERM "$client_pid" 2>/dev/null || true
    while kill -0 "$client_pid" 2>/dev/null && (( SECONDS < deadline )); do
        sleep 0.2
    done
    if kill -0 "$client_pid" 2>/dev/null; then
        echo "Client PID $client_pid did not exit after SIGTERM. Sending SIGKILL." >&2
        kill -KILL "$client_pid" 2>/dev/null || true
    fi
}

cleanup() {
    local status=$? deadline
    trap - EXIT
    trap '' HUP INT TERM
    stop_client
    # The guard also restores on runner death and at its deadline.
    if [[ -e $out/guard-ready || -e $out/production-stop ]]; then
        touch "$out/recovery-requested"
        deadline=$((SECONDS + 520))
        while [[ ! -s $out/recovery-status ]] && (( SECONDS < deadline )); do
            sleep 1
        done
        if [[ ! -s $out/recovery-status || $(<"$out/recovery-status") != healthy ]]; then
            echo "Production recovery could not be confirmed. See $out/recovery.log." >&2
            status=1
        elif [[ -n $summary ]]; then
            printf '%s\n' "$summary"
        fi
    fi
    exit "$status"
}

run_client() {
    local status=0
    # A signal interrupts wait immediately, so cleanup can terminate the client.
    "$python" -B "$bin/tune_guard.py" client "$$" "$@" 9>&- &
    client_pid=$!
    wait "$client_pid" || status=$?
    client_pid=
    return "$status"
}

snapshot_swap() {
    local used_kib pswpout
    used_kib=$(awk '/^SwapTotal:/ { total=$2 } /^SwapFree:/ { print total - $2 }' /proc/meminfo)
    pswpout=$(awk '$1 == "pswpout" { print $2 }' /proc/vmstat)
    [[ $used_kib =~ ^[0-9]+$ && $pswpout =~ ^[0-9]+$ ]] || return 1
    printf '%s\t%s\t%s\n' "$1" "$used_kib" "$pswpout" >> "$out/swap.tsv"
}

printf 'phase\tused_KiB\tpswpout\n' > "$out/swap.tsv"
snapshot_swap before_stop
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

systemd-run --unit=strata-tune-guard --collect --service-type=notify \
    -p NotifyAccess=all -p TimeoutStartSec=15 -p TimeoutStopSec=450 -p RuntimeMaxSec=46min \
    -p OOMScoreAdjust=-900 -p "StandardOutput=append:$out/recovery.log" -p StandardError=inherit \
    -p "ExecStopPost=\"$python\" -B \"$bin/tune_guard.py\" restore \"$out\"" \
    -E PATH=/run/current-system/sw/bin:/run/wrappers/bin \
    "$python" -B "$bin/tune_guard.py" watch "$out" "$$" "$mode" >&2

startup_deadline=$((SECONDS + 120))
while [[ ! -s $out/variant-started ]]; do
    if ! systemctl is-active --quiet strata-tune-guard.service || (( SECONDS >= startup_deadline )); then
        echo "The guard could not start the variant. See $out/recovery.log." >&2
        exit 1
    fi
    sleep 1
done
wait_variant_health > "$out/health.json"
"$python" -B -c 'import sys, time; print(int(time.monotonic() - float(sys.argv[1])))' \
    "$(<"$out/variant-started")" > "$out/load-seconds.txt"
snapshot_swap after_load
free -g > "$out/free.txt"
nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv > "$out/nvidia-smi.csv"

bench_status=0
gate_status=0
run_client "$bin/qwen_bench.py" "${bench_args[@]}" || bench_status=$?
run_client "$bin/quality_gate.py" --url "$url" --model "$model" \
    --out "$out/quality.json" || gate_status=$?

if [[ $hold == 1 && $bench_status == 0 ]] && verify_variant_listener > /dev/null; then
    touch "$out/hold-ready"
    echo "Variant ready for external checks. Release it with: touch $out/hold-release" >&2
    while [[ ! -e $out/hold-release ]]; do
        if ! systemctl is-active --quiet strata-tune-guard.service ||
           ! systemctl is-active --quiet strata-tune.service; then
            echo "The guard or variant exited during the hold. See $out/recovery.log." >&2
            exit 1
        fi
        sleep 1
    done
fi
listener_ok=1
verify_variant_listener > /dev/null || listener_ok=0
snapshot_swap after_checks

summary=$("$python" -B "$bin/tune_results.py" "$out" "$name" "$bench_status" "$gate_status" "$listener_ok")
