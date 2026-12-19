# Qwen4-35B-A3B on two GTX 1070s

**Keep the deployed llama.cpp `agent` profile.** Both Saguaro MTP configurations had mixed results, and Saguaro UD-IQ3_XXS with drafting off regressed. All four runs used a 65,536-token context, satisfying the minimum context in the improvement rule.

## Hardware and software

The December 19, 2026 runs used the NixOS workstation with a Ryzen 7 2700X (8 cores, 16 threads), 31 GiB of RAM, and two 8 GiB GTX 1070s (GPU 0 on PCIe x4, GPU 1 on x16). The deployed llama.cpp `agent` baseline was v1.2.0 (`v1.2.0` release tag, CUDA 12), with `-c 65536 -ub 256 -ctk q8_0 -ctv q8_0` and the common layer-split and cache settings. Saguaro QFN 1.3.10 was built at `d252157acece3dc63bfe47a89495773890747577` with CUDA 12.9.86, GCC 13.4.0, and `sm_61`. Its bundled llama.cpp source was pinned to `3cf03257f219afbe7334045ff7c6a06ac68c627d`. Saguaro used two slots, a 22-layer split, int8 KV, a 32,768-cell resident KV window, and a 16 GiB setup RAM budget (`--resident-budget-gib 12`). [Baseline configuration](../llama.nix) · [Saguaro setup and run notes](../saguaro/NOTES.md)

The baseline and the Saguaro GSQ-RCO MTP run used the same GSQ-RCO IQ3_XXS GGUF shards (15.5 GB model and 21.8 GB n-gram table). The two Saguaro UD arms used Unsloth UD-IQ3_XXS (revision `400b9113d44de8dfb8541a690aebbeaf8f597d3b`, 17.2 GB model and 11.5 GB table). UD-IQ3_XXS and GSQ-RCO IQ3_XXS are distinct quantizations with different file sizes and potential output-quality differences. The benchmark measured speed and checked smoke replies for coherence. It did not quantify model quality. [Model and pack notes](../saguaro/NOTES.md)

## API benchmark

The harness took the median of three greedy 256-token decodes with thinking off. Its nonce-prefixed prompt read used 8,246 to 8,251 tokens across the four runs. The verdict uses relative changes in median decode and prompt throughput. At least one must rise by 10% or more, and neither may fall by more than 10%. Parallel throughput and cold and reused prefix time to first token (TTFT) are informational. Lower TTFT is better.

**All four recorded results stand.** The original client could accept an interrupted stream or a short decode without final token counts. The llama.cpp journal and the three Saguaro compatibility logs confirm three serial and two parallel 256-token completions per run, the reported 8K prompt counts and rates, and both prefix turns. Each Saguaro 256-token request finished at the length limit without cancellation. The saved records have empty error lists. The client now checks stream completion and rejects unverified early stops in measured decodes.

```sh
python3 workstation/bench/compare.py workstation/bench/results/llama-cpp-agent.json \
  workstation/bench/results/saguaro-gsq-rco-iq3_xxs.json \
  workstation/bench/results/saguaro-ud-iq3_xxs.json \
  workstation/bench/results/saguaro-ud-iq3_xxs-nodraft.json
```

| Metric | llama-cpp-agent | saguaro-gsq-rco-iq3_xxs | % vs baseline (+ TTFT = slower) | saguaro-ud-iq3_xxs | % vs baseline (+ TTFT = slower) | saguaro-ud-iq3_xxs-nodraft | % vs baseline (+ TTFT = slower) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| decode tok/s (median) | 37.45 | 47.42 | +26.6% | 45.11 | +20.5% | 37.38 | -0.2% |
| 8K prompt tok/s | 707.83 | 519.30 | -26.6% | 470.20 | -33.6% | 491.10 | -30.6% |
| parallel 2 tok/s (total) | 56.93 | 68.21 | +19.8% | 59.22 | +4.0% | 48.86 | -14.2% |
| prefix cold TTFT (s) | 5.90 | 7.64 | +29.6% | 8.92 | +51.2% | 8.41 | +42.6% |
| prefix reuse TTFT (s) | 0.15 | 0.91 | +516.5% | 0.81 | +448.4% | 0.83 | +462.5% |

- saguaro-gsq-rco-iq3_xxs: mixed
- saguaro-ud-iq3_xxs: mixed
- saguaro-ud-iq3_xxs-nodraft: regression

## Compatibility and resources

Stock Saguaro Pascal settings produced degenerate output (`!!!!`, continuing for the full smoke reply) on both quantizations with MTP on and off. The stock harness attempts stopped at a short decode and yielded no usable throughput. Every reported Saguaro number used five compatibility overrides set together: `SAGUARO_SM61_DEFAULTS=0`, `SAGUARO_Q8_SM60=0`, `SAGUARO_MMQ_KQ=0`, `SAGUARO_STAGE_SERVE=0`, and `SAGUARO_P2P_HANDOFF=0`. The MTP arms also used `SAGUARO_MTP_Q8_SM60=0`. The evaluation did not isolate the cause among those settings. [Compatibility notes](../saguaro/NOTES.md)

| Saguaro compatibility run | GPU 0 used (MiB) | GPU 1 used (MiB) | Host RAM used (GiB) | Host RAM available (GiB) |
| --- | ---: | ---: | ---: | ---: |
| GSQ-RCO, MTP on | 6,881 | 6,639 | 15 | 15 |
| UD-IQ3_XXS, MTP on | 6,889 | 6,645 | 19 | 12 |
| UD-IQ3_XXS, MTP off | 6,851 | 6,601 | 18 | 13 |

These are post-load snapshots. The baseline benchmark record has no corresponding VRAM or RAM snapshot. Saguaro read the n-gram table (PLE) directly from the SATA SSD because RAM was insufficient to keep the full table resident alongside the other allocations. The GSQ-RCO config selected direct I/O explicitly for the 20.3 GiB table. Both UD arms selected it automatically for their 10.73 GiB table. [Memory and PLE notes](../saguaro/NOTES.md)

Saguaro warned about the SSH/tmux hard memlock limit of 8,192 KiB. The processes ran as root with `CAP_IPC_LOCK`, and pinning succeeded (8.49 GiB logged for GSQ-RCO and 9.00 GiB for UD MTP). Saguaro recorded zero swap use in all runs, and the kernel journal showed no OOM kills. The unauthenticated Saguaro listener bound to `0.0.0.0:8090`. The workstation firewall blocked LAN access to port 8090, and the harness reached it via an SSH tunnel to loopback. The run ended with Saguaro stopped and the restored llama.cpp endpoint reporting healthy. [Run conditions](../saguaro/NOTES.md)

## Drafting and native cross-check

With UD-IQ3_XXS, the MTP-on configuration measured 20.7% higher median decode and 21.2% higher two-request throughput than the MTP-off configuration. Its prompt throughput was 4.3% lower. These deltas compare two configurations and cannot isolate the effect of drafting. The MTP-on arm started with a fresh fill-only expert profile, while the MTP-off arm retained learned rankings. GPU 1 held 2,238 expert-cache slots with MTP on and 2,606 with MTP off. The automatic prefill chunks were 7,936 and 8,192 tokens, respectively. [Drafting run notes](../saguaro/NOTES.md)

Saguaro's stock `--bench` exited during warm-up because it still sent multi-token `GEN` requests, which the engine had removed. A rerun routed those requests through `BGEN` with an adapter that preserved the pinned engine and benchmark prompts. On UD-IQ3_XXS with MTP, it measured 47.5 tok/s median decode and 475 tok/s median 8K prompt read, near the API harness's 45.11 and 470.20 tok/s. The native two-request round reported 33.8 tok/s and included fresh 2K prompts and queueing. The API harness measured 59.22 tok/s aggregate using short prompts. [Native benchmark output](../saguaro/NOTES.md)

## Recommendation

Keep llama.cpp for this workstation. The same-quant Saguaro MTP run delivered 26.6% faster decode and 19.8% higher two-request throughput, but its prompt rate fell from 707.83 to 519.30 tok/s and its reused-prefix TTFT rose from 0.15 to 0.91 s. With the measured decode gain, the GSQ-RCO arm would need roughly 637 tok/s on the 8K prompt to pass the rule. More RAM to keep PLE resident or upstream fixes that restore the Pascal fast paths could improve the trade-off. Those are hypotheses to test using the same GSQ-RCO files and 65,536-token context.
