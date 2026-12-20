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
| 3. N-gram placement | **Full.** The follow-up uses code and documentation prompts to exercise a wider range of rows than the repeating synthetic prompt in this profile. See the placement sweep below. |
| 4. Prompt compute | **Full.** Prioritize this for prompt throughput. MoE, dense projection and attention/recurrence phases account for 90.2% of the aggregate prompt GPU timelines. |
| 5. Decode and VRAM | **Full.** Verify dominates single-request decode and drafting takes 10.3%. Treat VRAM placement and layer-split changes as benchmark experiments because hand-off latency remains unresolved. |

The baseline and profile use repetitive prompts and one short decode workload. The measured PLE share applies to these prompt measurements. The placement sweep informs the prompt and decode sweeps that follow it.

## N-gram table placement

The realistic workload uses 32,768 and 16,384 characters of interleaved Strata C++, Strata documentation, and NixOS modules from a 2.1 MB corpus. Distinct UUID lines start the prompt read and the fresh prefix. The reuse request repeats the prefix. The realistic baseline measured 9,309–9,310 and 4,743–4,750 tokens on these requests. Results compare warm starts to the warm realistic median and cold starts to the cold realistic baseline. The kernel page cache is dropped before model load on cold starts. Earlier requests in each run can populate PLE caches before the fresh-prefix request. [Corpus manifest](results/ple-corpus-manifest.tsv)

Strata's GGUF reader identified `per_layer_token_embd.weight` with shape `[128, 160003584]` in both the 21.76 GB production Q8_0 shard and the 11.52 GB Unsloth IQ4_NL shard. The IQ4_NL file is installed at `/var/lib/strata/models/ngram-IQ4_NL.gguf`. [GGUF headers](results/ple-table-headers.json)

| Baseline | Decode tok/s | Prompt tok/s | Parallel-2 tok/s | Fresh prefix TTFT (s) | Reused prefix TTFT (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Realistic warm 1](results/baseline-real-1.json) | 54.208 | 491.3 | 70.768 | 12.102 | 0.103 |
| [Realistic warm 2](results/baseline-real-2.json) | 54.292 | 491.8 | 70.899 | 12.179 | 0.098 |
| Realistic warm median | 54.250 | 491.55 | 70.834 | 12.140 | 0.101 |
| [Realistic cold](results/baseline-real-cold.json) | 54.241 | 488.6 | 70.928 | 12.188 | 0.098 |
| Synthetic warm median, Task 2 | 54.140 | 556.8 | 70.569 | 10.279 | 0.096 |
| [Synthetic cold, Task 2](results/baseline-cold.json) | 54.089 | 556.5 | 70.649 | 10.328 | 0.095 |

The realistic warm spread was 0.155% for decode, 0.102% for prompt throughput, 0.185% for parallel-2 and 0.636% for fresh-prefix TTFT. All were below the 5% adoption threshold. The cold realistic prompt contained 12.8% more tokens and its prefix 14.3% more tokens than the cold synthetic sample. The raw workload comparison includes the cost of those additional tokens.

### Warm placement sweep

| Variant | Decode tok/s | Prompt tok/s | Parallel-2 tok/s | Fresh prefix TTFT (s) | Reused prefix TTFT (s) | Load (s) | Used / available RAM (GiB) | Gate |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| [Q8 mmap](results/ple-q8-mmap.json) | 52.795 | 490.9 | 70.816 | 12.278 | 0.099 | 56 | 15 / 15 | [Pass](results/ple-q8-mmap-quality.json) |
| [IQ4 direct](results/ple-iq4-direct.json) | 51.905 | 490.0 | 70.148 | 12.188 | 0.099 | 56 | 15 / 15 | [Pass](results/ple-iq4-direct-quality.json) |
| [IQ4 mmap](results/ple-iq4-mmap.json) | 50.346 | 490.8 | 70.594 | 12.180 | 0.098 | 56 | 16 / 15 | [Pass](results/ple-iq4-mmap-quality.json) |
| [IQ4 RAM](results/ple-iq4-ram.json) | 51.723 | 523.6 | 71.362 | 12.197 | 0.098 | 98 | 27 / 4 | [Pass](results/ple-iq4-ram-quality.json) |
| [IQ4 RAM, 10 GiB resident and 4 GiB conversation budgets](results/ple-iq4-ram-reduced.json) | 51.671 | 522.6 | 71.277 | 12.170 | 0.098 | 68 | 26 / 4 | [Pass](results/ple-iq4-ram-reduced-quality.json) |

Both RAM runs confirmed the PLE table was locked. They improved long prompt throughput by 6.52% and 6.32% over Q8 direct and led the warm sweep by the mean of the two target metrics' percentage gains. Fresh-prefix TTFT moved by less than its warm baseline spread. IQ4 mmap regressed single-request decode by 7.20%. Used swap and `pswpout` stayed at zero on all five runs.

### Cold verification and adoption

| Cold variant | Decode tok/s | Prompt tok/s | Parallel-2 tok/s | Fresh prefix TTFT (s) | Reused prefix TTFT (s) | Load (s) | Used / available RAM (GiB) | Gate |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| [IQ4 RAM](results/ple-iq4-ram-cold.json) | 51.362 | 518.4 | 71.264 | 12.137 | 0.098 | 105 | 26 / 5 | [Pass](results/ple-iq4-ram-cold-quality.json) |
| [IQ4 RAM, reduced budgets](results/ple-iq4-ram-reduced-cold.json) | 51.187 | 519.0 | 70.967 | 12.126 | 0.097 | 105 | 26 / 4 | [Pass](results/ple-iq4-ram-reduced-cold-quality.json) |

**No setting met the adoption rule.** Against the cold realistic baseline, the two RAM variants gained 6.10% and 6.22% in prompt throughput, improved fresh-prefix TTFT by 0.42% and 0.51%, and lost 5.31% and 5.63% in decode. The TTFT changes are smaller than the baseline's warm spread, and both decode losses exceed the 5% ceiling. Both cold runs passed quality with zero swap use and swap-outs. Model readiness took 47 s longer than the cold baseline.

With the same IQ4 table, locking the table in RAM improved the warm prompt rate from 490.0 to 523.6 tok/s and shortened the long prompt's TTFT by 1.23 s. Shrinking the table with direct reads or switching either table to mmap gave little change in prefill throughput. The fresh prefix follows the long read, which exercises overlapping rows and can leave them cached. The throughput result identifies a cost under this long-prompt workload. The fresh-prefix result bounds the gain in the benchmark's later request.

The reduced-budget setting held the same 5.91 GiB pinned expert complement and uses a 4 GiB conversation-cache ceiling. Both warm RAM runs had 4 GiB available after load, and their parked snapshots reached about 1.2 GB during the checks. [Per-attempt diagnostics](results/ple-run-details.json)

The reduced-budget RAM setting led the cold prompt comparison and was rerun with the default synthetic prompt. On a warm start it delivered 558.4 prompt tok/s and 10.306 s fresh-prefix TTFT versus 556.8 tok/s and 10.279 s in Task 2's warm baseline. The 0.29% throughput gain is within Task 2's 0.557% warm spread. The run passed quality with zero swap activity. [Synthetic rerun](results/ple-iq4-ram-reduced-synthetic.json) · [Quality gate](results/ple-iq4-ram-reduced-synthetic-quality.json)

## Prompt compute path

Each variant started from the production 4,096-token prefill configuration and used Task 3's realistic corpus. The warm comparison uses Task 3's two-run warm median of 491.55 prompt, 54.250 decode and 70.834 parallel-2 tok/s, with 12.140 s fresh-prefix TTFT. A candidate needed at least 5% more prompt throughput, a gain larger than the warm spread, at most 5% regression on the other benchmark metrics, a passing quality gate, and zero increase in swap-outs.

The pinned engine accepts a numeric `--prefill-pipe` setting with two or more stages. The parser maps `auto` to zero, which disables planning. The sweep used a ratio of 2,048 to exercise the planner with the production chunk capacity. The build lacks llama.cpp's MMQ prompt kernels, and the pack's down-projection formats are outside the engine's INT8 expert kernel coverage. `STRATA_PREFILL_CPU_SHARE_BATCH=1` enables the CPU prompt-expert share on this two-card CUDA split when no slot is decoding and the host memory check passes.

| Warm variant | Prompt tok/s (change) | Decode tok/s (change) | Parallel-2 tok/s | Fresh prefix TTFT (s) | Reused prefix TTFT (s) | Load (s) | Used / available RAM (GiB) | Gate |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| [Dense F32](results/dense-f32.json) | 491.4 (−0.03%) | 54.205 (−0.08%) | 70.718 | 12.117 | 0.097 | 57 | 16 / 14 | [Pass](results/dense-f32-quality.json) |
| [2,048-token chunks](results/prefill-2048.json) | 529.0 (+7.62%) | 54.036 (−0.39%) | 70.583 | 10.695 | 0.098 | 54 | 15 / 15 | [Pass](results/prefill-2048-quality.json) |
| [8,192-token chunks](results/prefill-8192.json) | 399.6 (−18.71%) | 54.395 (+0.27%) | 70.257 | 11.864 | 0.099 | 64 | 18 / 13 | [Pass](results/prefill-8192-quality.json) |
| [Pipeline ratio 2,048](results/prefill-pipe.json) | 519.6 (+5.71%) | 54.322 (+0.13%) | 70.825 | 10.548 | 0.098 | 57 | 17 / 14 | [Pass](results/prefill-pipe-quality.json) |
| [CPU prompt-expert share](results/prefill-moe-cpu-share.json) | 493.0 (+0.29%) | 54.337 (+0.16%) | 70.732 | 12.046 | 0.098 | 57 | 16 / 14 | [Pass](results/prefill-moe-cpu-share-quality.json) |

`STRATA_DENSE_F32=1` was present in the engine environment. The eight QA answers all matched the baseline under the gate's whitespace trimming. The build links cuBLAS 12.9.1.4, while Strata's bitwise measurements used cuBLAS 12.4.5.8. The engine emitted no FP32 SGEMM activation line. The source's eligible projection shapes use a dimension of 2,560, which is the Flash-Next hidden width. The deployed Qwen4 geometry uses width 2,048.

The pipeline planner split the long prompt into 3,328-token chunks and the fresh prefix into 2,560-token chunks. It gave the shortest warm fresh-prefix TTFT. Fixed 2,048-token chunks led long prompt throughput and used 970 fewer prefill loan slots than the baseline. The engine armed the CPU share for eligible chunks through 3,072 tokens.

### Verification and adoption

**Adopt `--prefill 2048` for subsequent tuning.** The warm winner met the adoption criteria on both realistic starts. From a cold start it reached 528.0 prompt tok/s (+8.06%), 54.263 decode tok/s (+0.04%) and 70.601 parallel-2 tok/s (−0.46%) against Task 3's cold realistic baseline. Fresh-prefix TTFT fell from 12.188 s to 10.683 s (−12.35%). The kernel recorded the page-cache drop before model load. Both runs passed the quality gate and recorded zero swap use and swap-outs. [Cold benchmark](results/prefill-2048-cold.json) · [Cold quality gate](results/prefill-2048-cold-quality.json)

On a warm start with the default synthetic prompt, the winner reached 625.4 prompt tok/s (+12.32%) and 8.369 s fresh-prefix TTFT (−18.59%) against Task 2's warm medians. Decode was 54.171 tok/s (+0.06%) and parallel-2 was 70.306 tok/s (−0.37%). This run also passed the quality gate with zero swap activity. [Synthetic benchmark](results/prefill-2048-synthetic.json) · [Synthetic quality gate](results/prefill-2048-synthetic-quality.json)

## Decode path and VRAM placement

The December 20, 2026 sweep used the production configuration with `--prefill 2048` and the realistic corpus. Each engine started warm. The first variant added `--prefill-pipe 2048`. Prompt throughput fell 0.55%, so the decode trials used the fixed 2,048-token baseline. The engine's automatic layer boundary was 20. The two explicit splits moved two and four layers from CUDA0 (PCIe x4) to CUDA1 (PCIe x16).

For the confidence trials, the pinned server's managed Qwen4 MTP route would append a threshold of 0.5. The trial configs cleared the managed MTP path and supplied the same MTP runtime and depth in the engine arguments along with `--spec-min-p 0.3` or `--spec-min-p 0.7`. The effective launch arguments changed only the requested confidence threshold.

### Warm benchmark

Throughput changes use the warm 2,048-token reference. The reserve setting had the highest decode rate among the non-drafting candidates that passed the quality and throughput guardrails. It was restarted for a second harness run and two Pi trials.

| Attempt | Decode tok/s | Prompt tok/s | Parallel-2 tok/s | Long prompt TTFT (s) | Fresh prefix TTFT (s) | Reused prefix TTFT (s) | Gate |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| [baseline](results/t5-baseline.json) | 54.070 | 529.8 | 70.847 | 17.632 | 10.645 | 0.097 | [Pass](results/t5-baseline-quality.json) |
| [prefill2048-pipe](results/t5-prefill2048-pipe.json) | 54.183 (+0.21%) | 526.9 (−0.55%) | 70.661 (−0.26%) | 17.723 | 10.695 | 0.098 | [Pass](results/t5-prefill2048-pipe-quality.json) |
| [vram-reserve-256](results/t5-vram-reserve-256.json) | 54.262 (+0.36%) | 532.0 (+0.42%) | 70.241 (−0.86%) | 17.548 | 10.616 | 0.098 | [Pass](results/t5-vram-reserve-256-quality.json) |
| [layer-split-18](results/t5-layer-split-18.json) | 53.647 (−0.78%) | 507.8 (−4.15%) | 65.401 (−7.69%) | 18.386 | 10.859 | 0.097 | [Pass](results/t5-layer-split-18-quality.json) |
| [layer-split-16](results/t5-layer-split-16.json) | 52.900 (−2.16%) | 485.9 (−8.29%) | 61.390 (−13.35%) | 19.213 | 11.170 | 0.097 | [Pass](results/t5-layer-split-16-quality.json) |
| [vram-reserve-256-pi](results/t5-vram-reserve-256-pi.json) | 54.203 (+0.25%) | 534.3 (+0.85%) | 70.541 (−0.43%) | 17.479 | 10.591 | 0.097 | [Pass](results/t5-vram-reserve-256-pi-quality.json) |
| [spec-2](results/t5-spec-2.json) | 52.425 (−3.04%) | 529.5 (−0.06%) | 70.511 (−0.47%) | 17.638 | 10.666 | 0.098 | [Pass](results/t5-spec-2-quality.json) |
| [spec-4](results/t5-spec-4.json) | 47.480 (−12.19%) | 530.2 (+0.08%) | 71.078 (+0.33%) | 17.615 | 10.655 | 0.098 | [Pass](results/t5-spec-4-quality.json) |
| [spec-min-p-0.3](results/t5-spec-min-p-0.3.json) | 53.155 (−1.69%) | 528.1 (−0.32%) | 71.153 (+0.43%) | 17.681 | 10.676 | 0.114 | [Pass](results/t5-spec-min-p-0.3-quality.json) |
| [spec-min-p-0.7](results/t5-spec-min-p-0.7.json) | 52.254 (−3.36%) | 527.8 (−0.38%) | 69.796 (−1.48%) | 17.692 | 10.675 | 0.098 | [Pass](results/t5-spec-min-p-0.7-quality.json) |

The reference's expert-cache hits were 97.3%, 99.0% and 99.3% on the three timed single-request decodes. The 256 MiB reserve measured 97.9%, 98.8% and 99.3%. Boundary 18 measured 94.7%, 97.6% and 98.6%. Boundary 16 measured 94.4%, 97.8% and 97.7%. The manual splits lowered parallel-2 throughput by 7.69% and 13.35%. Every attempt passed the quality gate, with zero swap use and swap-outs. [Effective arguments, memory, draft counts and per-task checks](results/t5-run-details.json)

### Pi trials and adoption

Pi wall times sum the five serial task times per trial. Pass counts use the existing automated checker. The two reference trials had a 13.21% spread. The read-only task's checker accepted some answers with an incorrect line number because the expected number appeared elsewhere in the answer.

| Pi attempt | Trial 1 | Trial 2 | Median (s) | Wall reduction |
| --- | ---: | ---: | ---: | ---: |
| baseline | 132.035 s (5/5) | 150.717 s (4/5 by criterion, automated 5/5, cited line 78) | 141.376 | — |
| vram-reserve-256-pi | 151.429 s (5/5) | 151.437 s (5/5) | 151.433 | −7.11% |
| spec-2 | 144.959 s (4/5 by criterion, automated 5/5, cited line 79) | 141.542 s (5/5) | 143.251 | −1.33% |
| spec-4 | 149.513 s (5/5) | 227.005 s (5/5) | 188.259 | −33.16% |
| spec-min-p-0.3 | 151.557 s (5/5) | 123.517 s (5/5) | 137.537 | +2.72% |
| spec-min-p-0.7 | 179.134 s (5/5) | 135.542 s (5/5) | 157.338 | −11.29% |

**No Task 5 setting met the adoption rule.** The 256 MiB reserve led the decode sweep at +0.36% and was 7.11% slower in median Pi wall time. The 0.3 confidence threshold led Pi at +2.72%, below both the 5% improvement floor and the observed reference spread. The reference for subsequent tuning remains fixed 2,048-token prefill with auto layer split, 512 MiB reserve, MTP depth 3 and confidence threshold 0.5.

## Final configuration

The December 20, 2026 confirmation compared production's 4,096-token prefill cap with a fixed 2,048-token cap. The final harness ran twice with a warm page cache and once after a cache drop using Task 3's realistic corpus, then once warm with the default synthetic prompt. The baseline is Task 3 for realistic prompts and Task 2 for synthetic prompts. Warm rows use medians where there are repeat runs. The fresh-prefix TTFT is the first request using a new prefix in each run. Reused-prefix TTFT is the immediate repeat.

| Workload | Metric | Baseline 4,096 | Final 2,048 | Change |
| --- | --- | ---: | ---: | ---: |
| Realistic warm | Prompt (tok/s) | 491.55 | 529.15 | +7.65% |
| Realistic warm | Decode median (tok/s) | 54.250 | 54.188 | -0.11% |
| Realistic warm | Parallel-2 (tok/s) | 70.834 | 70.520 | -0.44% |
| Realistic warm | Fresh-prefix TTFT (s) | 12.140 | 10.663 | -12.17% |
| Realistic warm | Reused-prefix TTFT (s) | 0.101 | 0.098 | -3.04% |
| Realistic cold | Prompt (tok/s) | 488.60 | 528.20 | +8.10% |
| Realistic cold | Decode median (tok/s) | 54.241 | 54.183 | -0.11% |
| Realistic cold | Parallel-2 (tok/s) | 70.928 | 70.315 | -0.86% |
| Realistic cold | Fresh-prefix TTFT (s) | 12.188 | 10.667 | -12.48% |
| Realistic cold | Reused-prefix TTFT (s) | 0.098 | 0.098 | +0.04% |
| Synthetic warm | Prompt (tok/s) | 556.80 | 621.00 | +11.53% |
| Synthetic warm | Decode median (tok/s) | 54.140 | 53.992 | -0.27% |
| Synthetic warm | Parallel-2 (tok/s) | 70.569 | 70.426 | -0.20% |
| Synthetic warm | Fresh-prefix TTFT (s) | 10.279 | 8.393 | -18.35% |
| Synthetic warm | Reused-prefix TTFT (s) | 0.096 | 0.096 | -0.05% |

| Workload | Metric | Baseline 4,096 | Final 2,048 |
| --- | --- | ---: | ---: |
| Realistic warm | RAM used / available (GiB) | 16 / 14 | 15 / 15 |
| Realistic warm | VRAM GPU0 / GPU1 (MiB) | 7405 / 7309 | 7401 / 7305 |
| Realistic warm | Used swap (MiB) / swap-outs | 0 / 0 | 0 / 0 |
| Realistic warm | Quality gate | Pass, all runs | Pass, all runs |
| Realistic cold | RAM used / available (GiB) | 16 / 15 | 14 / 17 |
| Realistic cold | VRAM GPU0 / GPU1 (MiB) | 7403 / 7307 | 7401 / 7305 |
| Realistic cold | Used swap (MiB) / swap-outs | 0 / 0 | 0 / 0 |
| Realistic cold | Quality gate | Pass, all runs | Pass, all runs |
| Synthetic warm | RAM used / available (GiB) | 16–17 / 14 | 15 / 15 |
| Synthetic warm | VRAM GPU0 / GPU1 (MiB) | 7405 / 7309 | 7401 / 7305 |
| Synthetic warm | Used swap (MiB) / swap-outs | 0 / 0 | 0 / 0 |
| Synthetic warm | Quality gate | Pass, all runs | Pass, all runs |
| Historical | Pi suite wall time and checks | 149.517 s (4/5), one trial | 141.376 s median, two trials (5/5 and 4/5 by criterion, automated 5/5 each) |

RAM and VRAM were sampled after model readiness. Swap use and cumulative swap-outs were zero before stopping production, after variant load and after the checks. The quality gate required the weather tool call, a roughly 40K-token needle recall and at least seven of eight exact answers. Every final run passed all eight exact-answer checks. [Four confirmation attempts with benchmark, gate and swap records](results/t6-confirmation.json)

The Pi row compares the December 19 production 128K run with the Task 5 reference, which already used the exact final override. The earlier run used the production provider and one trial. Task 5 used a loopback variant via an SSH tunnel and two trials at 132.035 s and 150.717 s. The 13.21% spread in those trials, the different run setup and the line-number check limitation described above limit what this historical comparison can establish.

**Adopt `--prefill 2048`.** The warm realistic runs gained 7.90% and 7.39% in prompt throughput, with a median gain of 7.65%. The cold realistic run gained 8.10%. Each gain exceeded the 5% adoption floor and the measured warm baseline spreads of 0.557% in Task 2 and 0.102% for realistic prompts in Task 3. The largest regression in decode or parallel-2 across the four confirmation runs was under 1%. All four completed with empty benchmark error lists, passed quality and recorded zero swap use and swap-outs. The workstation system built successfully with `nix build .#nixosConfigurations.workstation.config.system.build.toplevel --no-link`. Production remains on 4,096-token chunks.

### Verdicts from Tasks 3–5

| Task | Variant | Verdict |
| --- | --- | --- |
| 3 | Q8 direct, realistic warm and cold | Production reference for placement and prompt compute. |
| 3 | Q8 mmap | Rejected. Prompt throughput remained flat. |
| 3 | IQ4 direct | Rejected. Prompt throughput remained flat. |
| 3 | IQ4 mmap | Rejected. Decode fell 7.20%. |
| 3 | IQ4 RAM, warm and cold | Rejected. Cold prompt throughput gained 6.10%, with a 5.31% decode loss. |
| 3 | IQ4 RAM with reduced budgets, warm and cold | Rejected. Cold prompt throughput gained 6.22%, with a 5.63% decode loss. |
| 3 | IQ4 RAM with reduced budgets, synthetic | Verification only. The 0.29% prompt gain was within the baseline spread. |
| 4 | Dense F32 | Rejected. Prompt throughput remained flat and the logs showed no FP32 dispatch. |
| 4 | Prefill 2,048, warm, cold and synthetic | Adopted. Warm and cold realistic prompt throughput gained 7.62% and 8.06% in Task 4. |
| 4 | Prefill 8,192 | Rejected. Prompt throughput fell 18.71%. |
| 4 | Pipeline ratio 2,048 with prefill 4,096 | Superseded by fixed 2,048-token chunks. Warm prompt throughput gained 5.71%. |
| 4 | CPU prompt-expert share | Rejected. Prompt throughput gained 0.29%. |
| 5 | Fixed prefill 2,048 | Reference for the decode and Pi sweeps. |
| 5 | Prefill 2,048 with pipeline ratio 2,048 | Rejected. Prompt throughput fell 0.55% versus fixed 2,048-token chunks. |
| 5 | VRAM reserve 256 MiB, including Pi rerun | Rejected. Decode gained at most 0.36% and median Pi wall time rose 7.11%. |
| 5 | Layer boundary 18 | Rejected. Parallel-2 throughput fell 7.69%. |
| 5 | Layer boundary 16 | Rejected. Parallel-2 throughput fell 13.35%. |
| 5 | MTP depth 2 | Rejected. Decode fell 3.04% and median Pi wall time rose 1.33%. |
| 5 | MTP depth 4 | Rejected. Decode fell 12.19% and median Pi wall time rose 33.16%. |
| 5 | MTP confidence 0.3 | Rejected. Decode fell 1.69% and the 2.72% median Pi speedup was within the 13.21% reference spread. |
| 5 | MTP confidence 0.7 | Rejected. Decode fell 3.36% and median Pi wall time rose 11.29%. |

The Task 2 profile puts 39.2% of aggregate prompt GPU timelines in the MoE expert path, 32.8% in dense projections and 18.2% in attention and recurrence. The largest individually marked phase was the expert gate/up GEMM at 17.2%. Host PLE took 0.59% of prompt wall time in that synthetic profile. Task 3's RAM placements gained up to 6.22% on cold realistic prompt throughput, establishing a measurable n-gram placement effect for that workload. Verify accounted for 85.6% of single-request decode wall time and drafting for 10.3%. These shares are from the 4,096-token reference. Task 4 counted 970 fewer prefill loan slots with smaller chunks. Reduced expert-cache pressure as a cause of the prompt gain remains a hypothesis. The extent of exposed SSD wait in realistic prompts and the contribution of the cross-GPU hand-off to verify latency remain unmeasured.

**Not done** — Strata code patches. The baseline profile resolved no individual kernel that dominated its workload.
