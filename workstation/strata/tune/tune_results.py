"""Validate the benchmark and print the runner's summary row."""

import csv
import json
import sys
from pathlib import Path


METRICS = (
    "decode_tps_median", "prompt_tps", "parallel2_tps_total",
    "prefix_cold_ttft_s", "prefix_reuse_ttft_s",
)


def publish(out, bench_status, listener_ok):
    raw = out / "bench.raw.json"
    bench = json.loads(raw.read_text()) if raw.is_file() else {"errors": ["Missing benchmark output"]}
    with (out / "swap.tsv").open() as snapshots:
        samples = {sample["phase"]: sample for sample in csv.DictReader(snapshots, delimiter="\t")}
    before = samples["before_stop"]
    loaded = samples["after_load"]
    after = samples["after_checks"]
    used_kib = int(loaded["used_KiB"])
    pswpout_after = int(after["pswpout"])
    pswpout_before = int(before["pswpout"])
    swap_grew = (used_kib > int(before["used_KiB"]) or
                 int(after["used_KiB"]) > int(before["used_KiB"]) or
                 pswpout_after > pswpout_before)
    bench["swap"] = {"pswpout_before": pswpout_before, "pswpout_after": pswpout_after,
                     "grew": swap_grew}
    if swap_grew:
        bench["errors"].append("Swap activity invalidated the run. See swap.tsv.")
    if not listener_ok:
        bench["errors"].append("Port 8090 was no longer owned by strata-tune after the checks.")
    if bench_status and not bench["errors"]:
        bench["errors"].append(f"Benchmark exited with status {bench_status}.")
    bench["valid"] = not bench["errors"]
    pending = out / "bench.pending.json"
    pending.write_text(json.dumps(bench, indent=2) + "\n")
    pending.rename(out / "bench.json")
    raw.unlink(missing_ok=True)
    return bench, used_kib


def main(out, name, bench_status, gate_status, listener_ok):
    bench, swap_kib = publish(out, bench_status, listener_ok)
    metrics = []
    for key in METRICS:
        value = bench[key] if bench["valid"] else None
        metrics.append(f"{value:.3f}" if value is not None else "NA")
    gate = "pass" if gate_status == 0 else "fail"
    if bench["swap"]["grew"] or not listener_ok:
        gate = "invalid"
    ram_used = (out / "free.txt").read_text().splitlines()[1].split()[2]
    print(name, *metrics, gate, ram_used, f"{swap_kib / 1024:.3f}")
    if bench["errors"]:
        print("; ".join(bench["errors"]), file=sys.stderr)
    return 0 if bench["valid"] and gate_status == 0 else 1


if __name__ == "__main__":
    out, name, bench_status, gate_status, listener_ok = sys.argv[1:]
    raise SystemExit(main(Path(out), name, int(bench_status), int(gate_status), listener_ok == "1"))
