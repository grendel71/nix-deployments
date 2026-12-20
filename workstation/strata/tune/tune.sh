#!/usr/bin/env bash
set -euo pipefail

if (( $# < 2 || $# > 3 )); then
    echo "Usage: $0 NAME OVERRIDES.json [cold|warm]" >&2
    exit 2
fi

name=$1
overrides=$2
mode=${3:-warm}
if [[ ! $name =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ || $name == bin ||
      ( $mode != cold && $mode != warm ) ]]; then
    echo "Use a run name other than bin and a mode of cold or warm." >&2
    exit 2
fi

root=/var/lib/strata/tune
out=$root/$name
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
if [[ $(systemctl show -p LoadState --value strata-tune.service) != not-found ]]; then
    echo "The strata-tune unit already exists." >&2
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

mkdir -p "$out"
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
rm -f -- "$out/"{bench.json,quality.json,health.json,production-health.json,nvidia-smi.csv,free.txt,swap.tsv,load-seconds.txt}
: > "$out/server.log"
printf '%s\n' "$mode" > "$out/mode.txt"

wait_health() {
    local port=$1 deadline=$((SECONDS + 300)) remaining seconds response
    while (( (remaining = deadline - SECONDS) > 0 )); do
        if [[ $port == 8090 ]] && ! systemctl is-active --quiet strata-tune.service; then
            echo "strata-tune.service exited before it was healthy. See $out/server.log." >&2
            return 1
        fi
        seconds=$((remaining < 2 ? remaining : 2))
        if response=$(curl -fsS --max-time "$seconds" "http://127.0.0.1:$port/health" 2>/dev/null) &&
            "$python" -B -c 'import json, sys; sys.exit(json.load(sys.stdin).get("loaded") is not True)' \
                <<< "$response" 2>/dev/null; then
            printf '%s\n' "$response"
            return 0
        fi
        sleep 1
    done
    echo "Port $port did not report loaded within 300 seconds." >&2
    return 1
}

client_pid=
variant_attempted=0
summary=
cleanup() {
    local status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [[ -n $client_pid ]]; then
        kill -TERM "$client_pid" 2>/dev/null || true
        wait "$client_pid" 2>/dev/null || true
    fi
    if (( variant_attempted )); then
        if ! systemctl stop strata-tune.service &&
            [[ $(systemctl show -p LoadState --value strata-tune.service) != not-found ]]; then
            echo "Could not stop strata-tune.service." >&2
            status=1
        fi
    fi
    echo "Restoring strata.service." >&2
    if ! systemctl start strata.service; then
        status=1
    fi
    if wait_health 8080 > "$out/production-health.json" && systemctl is-active --quiet strata.service; then
        if [[ -n $summary ]]; then
            printf '%s\n' "$summary"
        fi
    else
        echo "Production health could not be confirmed." >&2
        status=1
    fi
    exit "$status"
}

run_client() {
    local status=0
    # A signal interrupts wait immediately, so cleanup can terminate the client.
    "$python" -B "$@" 9>&- &
    client_pid=$!
    wait "$client_pid" || status=$?
    client_pid=
    return "$status"
}

swap_used_kib() {
    awk '/^SwapTotal:/ { total=$2 } /^SwapFree:/ { print total - $2 }' /proc/meminfo
}

swap_before=$(swap_used_kib)
printf 'phase\tused_KiB\nbefore_stop\t%s\n' "$swap_before" > "$out/swap.tsv"
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

systemctl stop strata.service
if [[ $mode == cold ]]; then
    sync
    printf '3\n' > /proc/sys/vm/drop_caches
fi

started=$SECONDS
variant_attempted=1
systemd-run --unit=strata-tune --collect --service-type=exec \
    -p LimitMEMLOCK=infinity -p TimeoutStopSec=60 \
    -p "WorkingDirectory=$terminal" \
    -p "StandardOutput=append:$out/server.log" -p StandardError=inherit \
    -E LD_LIBRARY_PATH=/run/opengl-driver/lib \
    -E TMPDIR=/var/lib/strata/tmp -E XDG_CACHE_HOME=/var/lib/strata/cache \
    -E PYTHONUNBUFFERED=1 -E PYTHONDONTWRITEBYTECODE=1 \
    "$python" serve/server.py --engine strata --config "$out/config.json" \
    --host 127.0.0.1 --port 8090 >&2
wait_health 8090 > "$out/health.json"
printf '%s\n' "$((SECONDS - started))" > "$out/load-seconds.txt"
swap_loaded=$(swap_used_kib)
printf 'after_load\t%s\n' "$swap_loaded" >> "$out/swap.tsv"
free -g > "$out/free.txt"
nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv > "$out/nvidia-smi.csv"

bench_status=0
gate_status=0
run_client "$bin/qwen_bench.py" --url "$url" --model "$model" --label "$name" \
    --out "$out/bench.json" || bench_status=$?
run_client "$bin/quality_gate.py" --url "$url" --model "$model" \
    --out "$out/quality.json" || gate_status=$?
swap_finished=$(swap_used_kib)
printf 'after_checks\t%s\n' "$swap_finished" >> "$out/swap.tsv"

summary=$("$python" -B - "$out" "$bench_status" "$gate_status" "$swap_loaded" <<'PY'
import json
import sys
from pathlib import Path

out = Path(sys.argv[1])
metrics = ["NA"] * 5
if sys.argv[2] == "0":
    bench = json.loads((out / "bench.json").read_text())
    if not bench["errors"]:
        metrics = [f"{bench[key]:.3f}" for key in (
            "decode_tps_median", "prompt_tps", "parallel2_tps_total",
            "prefix_cold_ttft_s", "prefix_reuse_ttft_s",
        )]
gate = "pass" if sys.argv[3] == "0" else "fail"
ram_used = (out / "free.txt").read_text().splitlines()[1].split()[2]
swap_mib = int(sys.argv[4]) / 1024
print(out.name, *metrics, gate, ram_used, f"{swap_mib:.3f}")
PY
)
if (( swap_loaded > swap_before || swap_finished > swap_before )); then
    echo "Swap usage grew during the run. See $out/swap.tsv." >&2
    exit 1
fi
[[ $bench_status == 0 && $gate_status == 0 && $summary != "$name NA "* ]]
