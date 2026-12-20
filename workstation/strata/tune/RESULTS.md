# Strata tuning results

## Baseline and profile

Measured on December 20, 2026, on the Ryzen 7 2700X workstation with two GTX 1070s, using Strata 0.1.85 and `qwen4-35b`. The runner read the baseline from `strata.service`. The variant used direct reads from the Q8_0 n-gram table, 4,096-token prefill chunks, two slots, MTP depth 3, 131,072 context per slot and a 32,768-token VRAM KV window. The automatic layer split placed layers 0–19 on CUDA0 and 20–39 on CUDA1.

### Baseline noise floor

The three warm runs started without dropping the Linux page cache. The cold run dropped it before model load. Each run restarted the engine, warmed up with a short request, measured three 256-token generations, read a fresh ~8K prompt, ran two concurrent requests, and tested a fresh ~4K prefix and its immediate reuse. The prefix TTFT columns refer to those requests. Model load is timed separately.

| Run | Decode tok/s | Prompt tok/s | Parallel-2 tok/s | Fresh prefix TTFT (s) | Reused prefix TTFT (s) | Load (s) | Used RAM (GiB) | Used swap (MiB) | Gate |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| [Baseline 1, warm](results/baseline-1.json) | 54.140 | 558.2 | 70.471 | 10.262 | 0.096 | 57 | 17 | 0 | [Pass](results/baseline-1-quality.json) |
| [Baseline 2, warm](results/baseline-2.json) | 54.164 | 556.8 | 70.955 | 10.279 | 0.096 | 57 | 16 | 0 | [Pass](results/baseline-2-quality.json) |
| [Baseline 3, warm](results/baseline-3.json) | 54.023 | 555.1 | 70.569 | 10.380 | 0.096 | 57 | 16 | 0 | [Pass](results/baseline-3-quality.json) |
| [Baseline, cold](results/baseline-cold.json) | 54.089 | 556.5 | 70.649 | 10.328 | 0.095 | 58 | 16 | 0 | [Pass](results/baseline-cold-quality.json) |

| Metric | Warm median (tok/s) | Warm min–max (tok/s) | Warm spread |
| --- | ---: | ---: | ---: |
| Decode | 54.140 | 54.023–54.164 | 0.260% |
| Prompt | 556.8 | 555.1–558.2 | 0.557% |
| Parallel-2 | 70.569 | 70.471–70.955 | 0.685% |

Spread is `100 × (max − min) / median`, calculated from the unrounded JSONs. Use the warm spread for like-for-like comparisons. The 5% minimum improvement in the adoption rule exceeds all three warm noise floors. The rule also requires a passing quality gate and at most a 5% regression on every other benchmark throughput metric.

Including the one cold run gives medians of 54.114, 556.65, and 70.609 tok/s, with spreads of 0.260%, 0.557%, and 0.685% in the same order. The cold run stayed inside all three warm ranges. Its fresh-prefix TTFT was 0.48% above the warm median of 10.279 s. The initial model load and benchmark warmup can refill caches after the drop. The kernel recorded `drop_caches: 3`, and the runner restored production and verified `loaded: true`. [Cold-run log excerpt](results/baseline-cold-log.txt)

### 8K prefill profile

The warm profile set `STRATA_PREFILL_TIMING=1`, `STRATA_DECODE_TIMING=1`, and `STRATA_SPLIT_TIMING=1`. It measured 54.221 decode, 547.2 prompt and 70.725 parallel-2 tok/s, with a passing quality gate and no swap activity. The instrumented prompt rate was 1.72% below the warm median. [Benchmark](results/profile.json) · [Quality gate](results/profile-quality.json)

The engine read 8,248 fresh tokens in 15.073 s. The four relevant GPU timing blocks cover 8,243 tokens on each device and total 18,367 ms across both devices. Their intervals overlap and include stream gaps attributed to the preceding phase. The shares below use this aggregate GPU timeline as the denominator. [Profile log excerpt, lines 229–241](results/profile-log.txt)

| Rank | Phase | Logged ms | Share of GPU timelines |
| ---: | --- | ---: | ---: |
| 1 | MoE expert path, including router/shared, host grouping, expert gather, dequantization, gate/up and down GEMMs, and combine | 7,192 | 39.2% |
| 2 | Dense projection phases, including GDN in/out, QSA projections and indexer GEMMs, and hyper-connection down/SILU and up | 6,029 | 32.8% |
| 3 | Attention and recurrence phases, including QSA selection, preparation and attention, and GDN conv/gates and recurrence | 3,339 | 18.2% |
| | Expert copy wait | 104 | 0.6% |
| | PLE GPU phase | 134 | 0.7% |
| | Remaining marked phases and rounding | 1,569 | 8.5% |

The largest single marked phase was expert gate/up GEMM at 17.2%. The expert `gather` row is part of MoE. The n-gram gather lands in the host `PLE` counter, which spans the exposed wait and host staging and launch work. It was 89 ms (0.59% of prompt wall time), with some overlap with the GPU `ple` phase. The ~4K fresh-prefix request similarly logged 90 ms of host PLE in 10.556 s (0.85%). The individual SSD wait inside these counters and the separate cross-GPU hand-off time are unresolved. The 104 ms `wait copy` total tracks expert copies.

The load probe measured **29,271 rows/s** and reported `fine` (cold baseline 29,288 rows/s). At 16 rows per token, the probe implies about 2.24 s of random-row service for one 4,096-token chunk or 4.51 s for the 8,243 tokens in the primary prefill block, assuming independent random reads and no overlap. The benchmark repeats a short vocabulary after a nonce and the reader overlaps gathers with compute.

### Decode profile

The three timed single-request generations ran 450 verification windows for 768 output tokens. Window-weighted timings below come from the per-request lines and exclude warmup and the two-slot benchmark. [Profile log excerpt, lines 184–222](results/profile-log.txt)

| Rank | Phase | ms/window | Share of decode wall time |
| ---: | --- | ---: | ---: |
| 1 | Verify | 27.72 | 85.6% |
| 2 | Draft | 3.35 | 10.3% |
| 3 | Commit and emit | 0.72 | 2.2% |
| | Adaptive wait and join | 0.58 | 1.8% |
| | Total | 32.37 | 100% |

The per-request verify line includes 11.95 ms/window of GPU-reach wait (36.9% of decode wall time) and 0.097 ms/window of host staging (0.30%). The cumulative split lines at the end of the third sample show GPU waits of 12.019 and 11.029 ms/window on stages 0 and 1. Their host staging was 0.115 and 0.001 ms/window. These counters describe the host's view of the stages. Decode has one hand-off per window, with timing unresolved inside the verifier. The logs also leave dense, attention, MoE and PLE time within verify unresolved. They show expert-cache hits of 97.3%, 99.0% and 99.3% across the three runs, at most 0.2% of routed experts delivered via PCIe or a peer GPU, and zero timed file-tier expert read wait in those requests. The PCIe percentage counts routed experts. The parallel pair used the separate pipelined batch path, which logged 509 group steps in 6.688 s including admissions.

### Task 3–5 scope

| Task | Scope from this profile |
| --- | --- |
| 3. N-gram placement | **Reduced.** Run only `ple-iq4-mmap` warm and cold. The smaller table makes page-cache residency more plausible without locking the full table in RAM. The measured host PLE phase was under 1% for both target prompt sizes. |
| 4. Prompt compute | **Full.** Prioritize this for prompt throughput. MoE, dense projection and attention/recurrence phases account for 90.2% of the aggregate prompt GPU timelines. |
| 5. Decode and VRAM | **Full.** Verify dominates single-request decode and drafting takes 10.3%. Treat VRAM placement and layer-split changes as benchmark experiments because hand-off latency remains unresolved. |

The baseline and profile use repetitive prompts and one short decode workload. The under-5% finding for n-gram placement applies to these prompt measurements. Run the reduced placement check first so prompt variants inherit its outcome, then run the prompt and decode sweeps in the plan's dependency order.
