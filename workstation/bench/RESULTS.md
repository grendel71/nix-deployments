# Qwen4-35B-A3B on two GTX 1070s

**Keep Strata with MTP on for subagents that reuse a prefix or spend most of their time generating.** On the same GSQ-RCO IQ3_XXS model, Strata decoded 42.9% faster than llama.cpp, delivered 23.4% higher two-request throughput, and passed the tool-call check. Its 22.0% lower 8K prompt throughput gives it a `mixed` benchmark verdict.

## Hardware and software

All six runs used the NixOS workstation with a Ryzen 7 2700X (8 cores, 16 threads), 31 GiB of RAM, and two 8 GiB GTX 1070s (GPU 0 on PCIe x4, GPU 1 on x16). The recorded llama.cpp `agent` baseline was v1.2.0 (`v1.2.0` release tag, CUDA 12), with `-c 65536 -ub 256 -ctk q8_0 -ctv q8_0` and the common layer-split and cache settings. Saguaro QFN 1.3.10 was built at `d252157acece3dc63bfe47a89495773890747577` with CUDA 12.9.86, GCC 13.4.0, and `sm_61`. Its bundled llama.cpp source was pinned to `3cf03257f219afbe7334045ff7c6a06ac68c627d`. Saguaro used two slots, a 22-layer split, int8 KV, a 32,768-cell resident KV window, and a 16 GiB setup RAM budget (`--resident-budget-gib 12`). [Baseline configuration](../llama.nix) · [Saguaro setup and run notes](../saguaro/NOTES.md)

The baseline, Saguaro GSQ-RCO MTP run, and both Strata runs used the same GSQ-RCO IQ3_XXS GGUF source shards (15.5 GB model and 21.8 GB n-gram table). The two Saguaro UD arms used Unsloth UD-IQ3_XXS (revision `400b9113d44de8dfb8541a690aebbeaf8f597d3b`, 17.2 GB model and 11.5 GB table). UD-IQ3_XXS and GSQ-RCO IQ3_XXS are distinct quantizations with different file sizes and potential output-quality differences. The evaluation measured speed and checked smoke replies for coherence. [Model and pack notes](../saguaro/NOTES.md)

## API benchmark

All six runs used a 65,536-token context. The comparison uses the recorded llama.cpp and Saguaro baselines without rerunning them. Start times come from each JSON's `started` field.

| Run | Started (UTC) |
| --- | --- |
| `llama-cpp-agent` | `2026-12-19T22:03:18.685253+00:00` |
| `saguaro-gsq-rco-iq3_xxs` | `2026-12-19T22:56:27.525065+00:00` |
| `saguaro-ud-iq3_xxs` | `2026-12-19T22:54:12.193734+00:00` |
| `saguaro-ud-iq3_xxs-nodraft` | `2026-12-19T22:52:09.841911+00:00` |
| `strata-gsq-rco-iq3_xxs` | `2026-12-20T00:09:02.240598+00:00` |
| Strata, MTP off (suffix lookup at engine default) | `2026-12-20T00:12:46.917653+00:00` |

The harness took the median of three greedy 256-token decodes with thinking off. Its nonce-prefixed prompt read used 8,246 to 8,252 tokens across the six runs. To earn an improvement verdict, median decode or prompt throughput must rise by at least 10%, and neither may fall by more than 10%. Parallel throughput and cold and reused prefix time to first token (TTFT) are informational. Lower TTFT is better.

The original client could accept an interrupted stream or a short decode without final token counts. The llama.cpp journal and the three Saguaro compatibility logs confirm three serial and two parallel 256-token completions per run, the reported 8K prompt counts and rates, and both prefix turns. Each Saguaro 256-token request finished at the length limit without cancellation. All six saved records have empty error lists. The client now checks stream completion and rejects unverified early stops in measured decodes.

### Same GSQ-RCO IQ3_XXS model across all three engines

| Metric | `llama-cpp-agent` | `saguaro-gsq-rco-iq3_xxs` (MTP on) | % vs llama.cpp | `strata-gsq-rco-iq3_xxs` (MTP on) | % vs llama.cpp |
| --- | ---: | ---: | ---: | ---: | ---: |
| Decode tok/s (median) | 37.45 | 47.42 | +26.6% | 53.49 | +42.9% |
| 8K prompt tok/s | 707.83 | 519.30 | -26.6% | 552.30 | -22.0% |
| Two parallel requests, total tok/s | 56.93 | 68.21 | +19.8% | 70.27 | +23.4% |
| Cold prefix TTFT (s, lower = better) | 5.90 | 7.64 | +29.6% | 10.16 | +72.2% |
| Warm prefix TTFT (s, lower = better) | 0.15 | 0.91 | +516.5% | 0.10 | -34.1% |

### Secondary runs

| Metric | Saguaro UD-IQ3_XXS, MTP on | % vs llama.cpp | Saguaro UD-IQ3_XXS, MTP off | % vs llama.cpp | Strata, MTP off (suffix lookup at engine default) | % vs llama.cpp |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Decode tok/s (median) | 45.11 | +20.5% | 37.38 | -0.2% | 43.79 | +16.9% |
| 8K prompt tok/s | 470.20 | -33.6% | 491.10 | -30.6% | 580.10 | -18.0% |
| Two parallel requests, total tok/s | 59.22 | +4.0% | 48.86 | -14.2% | 71.27 | +25.2% |
| Cold prefix TTFT (s, lower = better) | 8.92 | +51.2% | 8.41 | +42.6% | 9.87 | +67.4% |
| Warm prefix TTFT (s, lower = better) | 0.81 | +448.4% | 0.83 | +462.5% | 0.10 | -34.9% |

Strata, MTP off (suffix lookup at engine default) omitted `--mtp` and used the native IQ pack's required `--spec 2` without `--suffix-draft 0`, leaving suffix lookup at the engine default of 3. [Strata notes correction](../strata/NOTES.md#correction-what-the-nodraft-run-turned-off)

### Exact comparator output

The raw output uses the JSON label `strata-gsq-rco-iq3_xxs-nodraft` for **Strata, MTP off (suffix lookup at engine default)**.

```sh
python3 workstation/bench/compare.py workstation/bench/results/llama-cpp-agent.json workstation/bench/results/saguaro-*.json workstation/bench/results/strata-*.json
```

```text
| Metric | llama-cpp-agent | saguaro-gsq-rco-iq3_xxs | % vs baseline (+ TTFT = slower) | saguaro-ud-iq3_xxs-nodraft | % vs baseline (+ TTFT = slower) | saguaro-ud-iq3_xxs | % vs baseline (+ TTFT = slower) | strata-gsq-rco-iq3_xxs-nodraft | % vs baseline (+ TTFT = slower) | strata-gsq-rco-iq3_xxs | % vs baseline (+ TTFT = slower) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| decode tok/s (median) | 37.45 | 47.42 | +26.6% | 37.38 | -0.2% | 45.11 | +20.5% | 43.79 | +16.9% | 53.49 | +42.9% |
| 8K prompt tok/s | 707.83 | 519.30 | -26.6% | 491.10 | -30.6% | 470.20 | -33.6% | 580.10 | -18.0% | 552.30 | -22.0% |
| parallel 2 tok/s (total) | 56.93 | 68.21 | +19.8% | 48.86 | -14.2% | 59.22 | +4.0% | 71.27 | +25.2% | 70.27 | +23.4% |
| prefix cold TTFT (s) | 5.90 | 7.64 | +29.6% | 8.41 | +42.6% | 8.92 | +51.2% | 9.87 | +67.4% | 10.16 | +72.2% |
| prefix reuse TTFT (s) | 0.15 | 0.91 | +516.5% | 0.83 | +462.5% | 0.81 | +448.4% | 0.10 | -34.9% | 0.10 | -34.1% |

- saguaro-gsq-rco-iq3_xxs: mixed
- saguaro-ud-iq3_xxs-nodraft: regression
- saguaro-ud-iq3_xxs: mixed
- strata-gsq-rco-iq3_xxs-nodraft: mixed
- strata-gsq-rco-iq3_xxs: mixed
```

## Compatibility and resources

Stock Saguaro Pascal settings produced degenerate output (`!!!!`, continuing for the full smoke reply) on both quantizations with MTP on and off. The stock harness attempts stopped at a short decode and yielded no usable throughput. Every reported Saguaro number used five compatibility overrides set together: `SAGUARO_SM61_DEFAULTS=0`, `SAGUARO_Q8_SM60=0`, `SAGUARO_MMQ_KQ=0`, `SAGUARO_STAGE_SERVE=0`, and `SAGUARO_P2P_HANDOFF=0`. The MTP arms also used `SAGUARO_MTP_Q8_SM60=0`. The evaluation did not isolate the cause among those settings. [Compatibility notes](../saguaro/NOTES.md)

| Run | Snapshot | GPU 0 used (MiB) | GPU 1 used (MiB) | Host RAM used (GiB) | Host RAM available (GiB) | Swap used (GiB) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| llama.cpp agent | Unrecorded | — | — | — | — | — |
| Saguaro GSQ-RCO, MTP on | After load | 6,881 | 6,639 | 15 | 15 | 0 |
| Saguaro UD-IQ3_XXS, MTP on | After load | 6,889 | 6,645 | 19 | 12 | 0 |
| Saguaro UD-IQ3_XXS, MTP off | After load | 6,851 | 6,601 | 18 | 13 | 0 |
| Strata, MTP on | After load | 7,405 | 7,307 | 13 | 18 | 0 |
| Strata, MTP on | After benchmark | 7,577 | 7,435 | 13 | 17 | 0 |
| Strata, MTP off (suffix lookup at engine default) | After load | 7,399 | 7,299 | 12 | 18 | 0 |
| Strata, MTP off (suffix lookup at engine default) | After benchmark | 7,565 | 7,417 | 13 | 18 | 0 |

The llama.cpp baseline lacks recorded VRAM, RAM and swap usage. The other snapshots come from the run notes. [Saguaro resources](../saguaro/NOTES.md) · [Strata resources](../strata/NOTES.md#resource-usage)

Saguaro read the n-gram table (PLE) directly from the SATA SSD because RAM was insufficient to keep the full table resident alongside the other allocations. The GSQ-RCO config selected direct I/O explicitly for the 20.3 GiB table. Both UD arms selected it automatically for their 10.73 GiB table. [Memory and PLE notes](../saguaro/NOTES.md)

Saguaro warned about the SSH/tmux hard memlock limit of 8,192 KiB. The processes ran as root with `CAP_IPC_LOCK`, and pinning succeeded (8.49 GiB logged for GSQ-RCO and 9.00 GiB for UD MTP). The kernel journal showed no OOM kills during the Saguaro evaluation. The unauthenticated Saguaro listener bound to `0.0.0.0:8090`. The workstation firewall blocked LAN access to port 8090, and the harness reached it via an SSH tunnel to loopback. The run ended with Saguaro stopped and the restored llama.cpp endpoint reporting healthy. [Run conditions](../saguaro/NOTES.md)

## Saguaro drafting and native cross-check

With UD-IQ3_XXS, the MTP-on configuration measured 20.7% higher median decode and 21.2% higher two-request throughput than the MTP-off configuration. Its prompt throughput was 4.3% lower. These deltas compare two configurations and cannot isolate the effect of drafting. The MTP-on arm started with a fresh fill-only expert profile, while the MTP-off arm retained learned rankings. GPU 1 held 2,238 expert-cache slots with MTP on and 2,606 with MTP off. The automatic prefill chunks were 7,936 and 8,192 tokens, respectively. [Drafting run notes](../saguaro/NOTES.md)

Saguaro's stock `--bench` exited during warm-up because it still sent multi-token `GEN` requests, which the engine had removed. A rerun routed those requests through `BGEN` with an adapter that preserved the pinned engine and benchmark prompts. On UD-IQ3_XXS with MTP, it measured 47.5 tok/s median decode and 475 tok/s median 8K prompt read, near the API harness's 45.11 and 470.20 tok/s. The native two-request round reported 33.8 tok/s and included fresh 2K prompts and queueing. The API harness measured 59.22 tok/s aggregate using short prompts. [Native benchmark output](../saguaro/NOTES.md)

## Strata

The source build pins Strata at `1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2` with CUDA 12.9.86 and GCC 13.4.0. CMake used `-DSTRATA_ENABLE_CUDA=ON`, `-DSTRATA_EXPERIMENTAL_SM60=ON`, `-DCMAKE_CUDA_ARCHITECTURES=61`, and `-DSTRATA_GEOMETRY=q4_lite`. Both benchmark runs used two slots, automatic layer splitting, int8 KV, direct n-gram table I/O, and `--resident-budget-gib 12`. [Build and serving notes](../strata/NOTES.md)

Both runs answered the lighthouse prompt coherently on stock Pascal settings (`env: {}`). The MTP-on run passed the tool-call smoke test with thinking off and automatic tool choice. It returned `finish_reason: "tool_calls"` and a parseable `get_weather` call with `{"city":"Paris"}`. Tool-call results are unavailable for llama.cpp and Saguaro because neither was tested. [Strata smoke tests](../strata/NOTES.md#smoke-tests-stock-settings-no-sm_61-overrides)

## Deployed

- Strata is the default via `workstation.llama.engine` (commit `354c6d1`). It serves `qwen4-35b` on port 8080. [Service configuration](../strata.nix)
- Live verification measured 53.24 tok/s decode, 554.1 tok/s on the 8K prompt, and 68.15 tok/s across two requests. The tool call passed, and Pi passed 5/5 tasks in 190 s (llama.cpp took 208 s).
- The 128K context change in `d6264a7` uses `--max-context 131072 --kv-resident 32768`. It measured 54.19 tok/s decode, 558 tok/s on the 8K prompt, and 70.35 tok/s across two requests. The 40K-token recall check passed in 52.5 s cold and 0.29 s cached. [Context configuration](../strata.nix)
- The fallback is `workstation.llama.engine = "llama-cpp"` with `--cache-ram 8192`. [Fallback configuration](../llama.nix)

## Recommendation

Keep the deployed Strata MTP-on configuration for thinking-off subagent work that reuses prefixes or spends most of its time generating. Warm-prefix TTFT was 0.10 s on Strata versus 0.15 s on llama.cpp and 0.91 s on same-model Saguaro. The tool-call check and the five-task Pi run support that choice. For workloads dominated by fresh long prompts, the llama.cpp fallback measured 707.83 tok/s on the 8K input and 5.90 s cold-prefix TTFT versus Strata's 552.30 tok/s and 10.16 s.

**Hypotheses.** Thinking-on requests may change the throughput trade-off. Sustained multi-turn sessions may put more pressure on KV storage than the short API runs and single 40K recall check. The source-built experimental Pascal path may show stability issues under sustained service load. These hypotheses need workload-specific measurements.
