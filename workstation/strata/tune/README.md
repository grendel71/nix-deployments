# Strata tuning tools

Install `tune.sh`, `make_variant.py`, `quality_gate.py`, and `workstation/bench/qwen_bench.py` together under `/var/lib/strata/tune/bin/` on the workstation. Run the runner as root during a maintenance window. It holds a lock, stops production on port 8080, starts a loopback-only variant on port 8090, then stops the variant and waits for production health. The exit trap also restores production on `SIGINT`, `SIGTERM`, or `SIGHUP`. Use one of those signals when canceling a run. The trap depends on the runner remaining alive to handle the signal.

```bash
/var/lib/strata/tune/bin/tune.sh smoke '{}' warm
/var/lib/strata/tune/bin/tune.sh prefill-2048 '{"args":{"--prefill":2048}}' warm
/var/lib/strata/tune/bin/tune.sh profile /var/lib/strata/tune/profile-overrides.json cold
```

The second argument accepts a JSON file or an inline JSON object. `warm` is the default. `cold` syncs writes and drops the workstation's Linux page cache before starting the variant. The mode describes the start of the run. The cold and warm TTFT columns report the benchmark's first request for a fresh prefix and its repeat of the same prefix.

The runner reads the baseline and Python interpreter from `strata.service` and uses model ID `qwen4-35b`. Each run writes to `/var/lib/strata/tune/NAME/`. Reusing a name replaces its previous measurements. `config.json` records the variant, including the log path used to collect server and engine output in `server.log`. `mode.txt` and `load-seconds.txt` record cache mode and time to model readiness. `free.txt`, `nvidia-smi.csv`, and `swap.tsv` record memory after load, with swap also sampled before the stop and after the checks. `health.json` and `production-health.json` record readiness of each service. `bench.json` and `quality.json` contain the two check results.

After restoring production, a completed measurement prints one line in this order.

```text
NAME decode prompt par2 cold_ttft warm_ttft gate RAMused swap
```

Throughputs are tokens per second, TTFT is in seconds, `RAMused` is the whole GiB from `free -g`, and `swap` is used MiB after load. The gate column reports `pass` or `fail`. An invalid benchmark shows `NA` for its metrics. The runner exits nonzero if the benchmark exits nonzero or reports errors, the quality gate fails, sampled swap use grows, or production recovery fails.

## Standalone CLIs

```bash
python make_variant.py BASE.json OVERRIDES.json OUT.json
python quality_gate.py --url http://127.0.0.1:8090 --model qwen4-35b --out quality.json
```

`make_variant.py` updates engine flags from the `args` object. A string or number sets a value, `true` sets a standalone switch, and `null` removes the flag and any attached value. The `config` object merges top-level settings and the `env` object merges engine environment variables. The variant listens on `127.0.0.1:8090`.

`quality_gate.py` checks a structured weather call for Paris, recall of `4417-ZETA` from the beginning of a roughly 40K-token prompt, and eight short answers. It writes `tool_call`, `needle`, `qa_correct`, `qa_total`, and `pass` to JSON, and exits 0 when both required checks pass and at least seven short answers are exact. It exits 1 for a failing gate.

From the checkout, run the loopback fake-server tests with `python3 -m unittest discover -s workstation/strata/tune -v`.
