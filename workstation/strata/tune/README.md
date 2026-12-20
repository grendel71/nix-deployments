# Strata tuning tools

Install `tune.sh`, `tune_guard.py`, `tune_results.py`, `make_variant.py`, `quality_gate.py`, and `workstation/bench/qwen_bench.py` together under `/var/lib/strata/tune/bin/` on the workstation. Run the runner as root during a maintenance window. It holds a lock and checks that port 8090 is free. A systemd guard stops production on port 8080 and starts the loopback-only variant on port 8090. The runner verifies that the listener belongs to the variant's cgroup before running the checks.

The guard stops the variant and restores production when the runner requests recovery, dies, or reaches the 45-minute limit. systemd also enforces a 46-minute limit on the guard's main process and runs the recovery action when it exits. To cancel a background run, send `SIGTERM` to the runner. It allows the active client up to 20 seconds to exit before sending `SIGKILL` and requesting recovery.

During recovery, the guard checks that the variant unit has been collected or is inactive with an empty cgroup. If a normal stop fails to clear it, the guard sends `SIGKILL` to the cgroup and keeps checking within a 120-second shutdown window. If shutdown remains unconfirmed, the guard attempts to restore production as a last resort and records `gpu_contention_risk` in `recovery-status`, even if production reports loaded. The runner fails the attempt. Check `recovery.log`, the variant unit and GPU processes before starting another tune. The guard allows up to 300 seconds for production readiness and backs off between at most five start requests while the unit is stopped or failed. A service that is activating or loading gets time to become healthy.

```bash
/var/lib/strata/tune/bin/tune.sh smoke '{}' warm
/var/lib/strata/tune/bin/tune.sh prefill-2048 '{"args":{"--prefill":2048}}' warm
/var/lib/strata/tune/bin/tune.sh profile /var/lib/strata/tune/profile-overrides.json cold
/var/lib/strata/tune/bin/tune.sh baseline-real '{}' warm -- --prompt-source /var/lib/strata/tune/corpus
```

The second argument accepts a JSON file or an inline JSON object. `warm` is the default. `cold` syncs writes and drops the workstation's Linux page cache before starting the variant. The mode describes the start of the run. The cold and warm TTFT columns report the benchmark's first request for a fresh prefix and its repeat of the same prefix.

Pass additional `qwen_bench.py` arguments after `--`. With `--prompt-source DIR`, the harness joins UTF-8 text files recursively in path order and uses the first 32,768 and 16,384 characters for the nominal 8K prompt-read and 4K prefix requests. The loader skips symlinked entries and confines reads to the resolved corpus directory. The runner checks that the corpus supplies at least 32,768 characters before arming the guard. The two prompts start with distinct nonce lines, and the reuse request repeats the prefix verbatim. Decode prompts and the quality gate use their usual workloads.

Set `TUNE_HOLD=1` to keep the verified variant serving on port 8090 after the benchmark exits successfully and the quality gate finishes. The runner creates `hold-ready` in the attempt directory and prints the full release path. Run external checks only after that marker appears, then `touch` the attempt's `hold-release` file to restore production. The runner checks listener ownership and samples swap again at release. The original 45-minute guard deadline includes the external checks, and terminating the runner still restores production. The benchmark and gate keep their usual pass criteria.

The runner reads the baseline and Python interpreter from `strata.service` and uses model ID `qwen4-35b`. Each attempt has a unique directory under `/var/lib/strata/tune/NAME/`. The `latest` symlink points to the newest attempt, including a failed configuration or preflight. `config.json` records the variant and `server.log` captures server and engine output. `mode.txt` and `load-seconds.txt` record cache mode and time to model readiness. `free.txt`, `nvidia-smi.csv`, and `swap.tsv` record memory after load. `swap.tsv` also samples used swap and the cumulative `pswpout` counter before the production stop and after the checks. `listener-pids.txt` identifies the verified listener. `health.json` and `production-health.json` record readiness of each service, and `recovery.log` contains the guard output. `bench.json` and `quality.json` contain the two check results.

After restoring production, a completed measurement prints one line in this order.

```text
NAME decode prompt par2 cold_ttft warm_ttft gate RAMused swap
```

Throughputs are tokens per second, TTFT is in seconds, `RAMused` is the whole GiB from `free -g`, and `swap` is used MiB after load. The gate column reports `pass`, `fail`, or `invalid`. Swap growth, an increase in `pswpout`, or a listener ownership failure invalidates the measurement. An invalid benchmark shows `NA` for its metrics and records `valid: false` and an error in `bench.json`. The runner exits nonzero for an invalid benchmark, a failed quality gate, or failed production recovery.

With `-- --skip-parallel`, the parallel-2 column is `NA`.

## Standalone CLIs

```bash
python make_variant.py BASE.json OVERRIDES.json OUT.json
python quality_gate.py --url http://127.0.0.1:8090 --model qwen4-35b --out quality.json
```

`make_variant.py` updates engine flags from the `args` object. A string or number sets a value, `true` sets a standalone switch, and `null` removes the flag and any attached value. The `config` object merges top-level settings and the `env` object merges engine environment variables. The variant listens on `127.0.0.1:8090`.

`quality_gate.py` checks a structured weather call for Paris, recall of `4417-ZETA` from the beginning of a roughly 40K-token prompt, and eight short answers. It writes `tool_call`, `needle`, `qa_correct`, `qa_total`, and `pass` to JSON, and exits 0 when both required checks pass and at least seven short answers are exact. It exits 1 for a failing gate.

From the checkout, run the loopback fake-server tests with `python3 -m unittest discover -s workstation/strata/tune -v`.
