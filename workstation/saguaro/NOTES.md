# Saguaro QFN on workstation

The source at `/var/lib/saguaro/src` is Saguaro 1.3.10, pinned to `d252157acece3dc63bfe47a89495773890747577`. The build targets `sm_61` with CUDA 12.9.86 and GCC 13.4.0. It uses the Ryzen 7 2700X's default ISA floor. Upstream fetched its pinned llama.cpp source archive at `3cf03257f219afbe7334045ff7c6a06ac68c627d`.

## Build

From the deployment checkout, copy the shell and script to the workstation.

```bash
ssh root@192.168.1.156 'mkdir -p /root/saguaro /var/lib/saguaro/{tmp,cache,eval}'
scp workstation/saguaro/{shell.nix,build.sh} root@192.168.1.156:/root/saguaro/
scp workstation/saguaro/run.sh workstation/saguaro/eval/*.{sh,py} root@192.168.1.156:/var/lib/saguaro/eval/
```

On the workstation, run the build in a detached tmux session. Noninteractive SSH uses the installed tmux binary by its Nix store path.

```bash
export TMPDIR=/var/lib/saguaro/tmp XDG_CACHE_HOME=/var/lib/saguaro/cache
tmux_bin=/nix/store/ajvll7kw423j98gc0hry86bgic4lanl5-tmux-3.6a/bin/tmux
rm -f /var/lib/saguaro/build.exit
"$tmux_bin" -S /var/lib/saguaro/tmux.sock new -d -s saguaro-build \
    "bash -o pipefail -c 'nix-shell /root/saguaro/shell.nix --run \"bash /root/saguaro/build.sh\" 2>&1 | tee /var/lib/saguaro/build-eval.log; echo \$? > /var/lib/saguaro/build.exit'"
```

CMake and Ninja come from the node's nixpkgs. Python 3.11.15 provides `venv` and bundled pip 24.0 via `ensurepip`. Nixpkgs' separate Python 3.11 pip derivation failed evaluation because its documentation build required Sphinx 9.1.0.

The pinned `tools/build.py` reserves `src/build` for setup. `build.sh` calls its build entry point in Python and supplies the requested path, leaving the pinned sources intact. It also supplies the joined CUDA toolkit root so CMake finds the split CUDA headers and libraries, and passes explicit GCC and G++ paths because upstream guesses the C compiler from a versioned G++ name. With the Nix wrapper's unversioned `g++` name, that guess initially made CMake reject the C compiler. The nested build is capped at four jobs.

## Engine and smoke check

The evaluated executable is `/var/lib/saguaro/src/build-eval/qfn/saguaro-qfn`, beside `libsaguaro_kq.so` and `libsaguaro_kq_tab.so`. The CUDA compile rules contained only `compute_61` and `sm_61`. The historical `build.log` and `build-rerun.log` cover the earlier 8-minute 6-second build in `src/build` and its incremental repeat with existing objects. Both exited 0.

Run the smoke check inside `nix-shell /root/saguaro/shell.nix` on the workstation.

```bash
engine=/var/lib/saguaro/src/build-eval/qfn/saguaro-qfn
model=/var/lib/llama-cpp/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
CUDA_VISIBLE_DEVICES= "$engine" --print-path "$model"
CUDA_VISIBLE_DEVICES= "$engine" --help
```

`--print-path` exited 0 with this stdout line verbatim.

```json
{"path": "compiled", "row": "Qwen4-35B-A3B", "reason": "", "dims": "qwen4exp: hidden 2048, 40 layers (attention every 4), attention 16/2 x 256 (rope 64), GDN 16 K / 32 V x 128 (conv 4), indexer 4 x 128 (block 4, budget 2048), hc 4 (rank 256), MoE 256 experts top-8 FF 512 shared 512, PLE layers 1, vocab 248320"}
```

The geometry matches the compiled engine. GPU inference and weight loading remain for Task 3. Both checks ran with GPUs hidden while the llama.cpp endpoint continued to report `{"status":"ok"}`.

## Flags

| Flag | Pinned engine behavior |
| --- | --- |
| `--layer-split K[,K2..]\|auto` | The parser accepts this with `--serve`. Help mentions layer splits under `--trim-stage-weights` and `--batch-groups`. |
| `--kv-resident N` | Help lists KV streaming with `N` cells per QSA layer in VRAM and the full K/V in pinned RAM. Minimum nonzero `N` is 20480. Default `0` keeps all K/V in VRAM. |
| `--mtp GGUF` or `--mtp DIR` | The parser accepts either the GGUF holding Qwen4's MTP block or a drafter directory. Help references `--mtp` under `--batch-mtp` and lists related options. |
| `--batch N` or `--slots N` | Help lists 1–8 normal concurrent decode slots with `--serve`. |
| `--ple-gguf PATH` | Help lists the PLE table argument. With `--native`, the engine can look for the shard holding `per_layer_token_embd.weight`. |

The relevant argument parsing is in `engines/qfn/src/program/generate.cpp` of the pin. Full help is in `/var/lib/saguaro/help.log`, and the smoke stdout is in `/var/lib/saguaro/print-path.jsonl`.

## Rebuild after review (build-eval)

- Moved to its own output directory, `/var/lib/saguaro/src/build-eval` (tools/build.py's positional build dir). `src/build` is reserved for `./saguaro.sh --setup`'s own engine and stamp, and `build.sh` no longer overrides that guard.
- `build.sh` now refuses to build when the checkout has staged or unstaged changes to tracked files. It prints how to stash them.
- `shell.nix` sets `NIX_ENFORCE_NO_NATIVE=0`. The first build had `-march=native` stripped by the Nix gcc wrapper ("Skipping impure flag -march=native"), so ggml's CPU backend was built without AVX2/FMA. The rebuild log has 0 such lines.
- The evaluated rebuild is in `build-eval.log`. It exited 0 after 8 minutes 5 seconds with build stamp `7e308be2a17200a417095ef58ae813e3`. `--print-path` on the GSQ-RCO file still gives `compiled` / `Qwen4-35B-A3B`.
- The final `src/build-engine.log` recorded nvcc 128-D (213), 177-D (54), 611-D (4), 20199-D (3), 20058-D (2), 550-D (2), and 63-D (1). GCC reported `-Wmisleading-indentation` (3), `-Wunused-variable` (3), and `-Wmissing-field-initializers` (2). The log also recorded unavailable ccache (`GGML_CCACHE=OFF`) and the CUDA 12 Pascal target deprecation notice.
- The 63-D warning is `shift count is too large` at `engines/qfn/src/kernels/cuda/qsa_select.cu:2741`. A link between this warning and the punctuation failure remains unverified.
- The old `src/build` tree from the first build is left in place, untouched. Setup may replace it.

## Setup

The workstation has 31 GiB of RAM and two 8 GiB GTX 1070s. The initial `systemctl stop llama-cpp` left GPU 0 at 3 MiB and GPU 1 at 11 MiB. All GPU runs used the pinned `build-eval/qfn/saguaro-qfn` build. The model context was 65,536 tokens with two request slots, a 22-layer split, int8 K/V, and a 32,768-cell resident K/V window.

The checkout's `eval/` directory contains the helpers installed by the copy command above and snapshots of the three measured compatibility configs. Generate the working copies and their state under `/var/lib/saguaro/eval` in the steps below. The snapshots record the original settings and paths for comparison.

### Existing GSQ-RCO-IQ3_XXS

The pin's import command matches catalog file sizes and hashes, so the existing GSQ-RCO quant used the Qwen4 pack builder on the two shards in place. Keep the original model shard and its n-gram symlink under `/var/lib/llama-cpp/models`. On the workstation, enter the Nix shell and run both helpers. `setup-gsq.sh` invokes upstream `./saguaro.sh --help` to bootstrap `src/.venv` using Python 3.11 and bundled pip. It then calls upstream `tools_step` with `yes=True` for the Python dependencies and pinned `gguf-py`, followed by the Qwen4 pack helper.

```bash
nix-shell /root/saguaro/shell.nix
eval_dir=/var/lib/saguaro/eval
bash "$eval_dir/setup-gsq.sh"
bash "$eval_dir/configure-gsq.sh"
```

The shell includes GCC 13's runtime so the NumPy wheel can load `libstdc++.so.6`. The pack helper runs `iq_pack.py --compat-bf16` on the first shard and writes `/var/lib/saguaro/models/Qwen4-35B-A3B/pack-gsq-rco-iq3_xxs`. The pack indexed 761 tensors and left 201 native. `configure-gsq.sh` uses upstream `write_config_qwen4` with UD-IQ3_XXS's layout settings and the evaluated executable. It writes `/var/lib/saguaro/eval/saguaro-gsq-rco-iq3_xxs.json` with the GSQ-RCO model name, the first shard as the MTP drafter, and direct reads for the 20.3 GiB n-gram table. The 16 GiB setup budget corresponds to `--resident-budget-gib 12` after the setup's 4 GiB allowance.

`/v1/models` reported `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS` at 65,536 tokens. For “Reply in one short sentence: what is a lighthouse for?” the reply was 48 exclamation marks with MTP on and again with MTP off. The stock harness exited 1 on the first MTP decode with `decode 1: short decode sample: 32 of 256 tokens (server stopped early)`, after Saguaro's loop guard ended the reply.

| GSQ-RCO load | GPU 0 MiB | GPU 1 MiB | RAM total / used / free / shared / buff/cache / available GiB | Swap |
| --- | ---: | ---: | --- | --- |
| Stock, MTP on | 6,881 | 6,639 | 31 / 15 / 0 / 2 / 18 / 15 | 0 GiB |
| Stock, MTP off, smoke only | 6,841 | 6,593 | 31 / 14 / 0 / 2 / 18 / 16 | 0 GiB |
| Compatibility, MTP on | 6,881 | 6,639 | 31 / 15 / 0 / 2 / 18 / 15 | 0 GiB |

The compatibility rerun used `/var/lib/saguaro/eval/saguaro-gsq-rco-iq3_xxs-compat-mtp.json` with the same GSQ-RCO model ID. The smoke reply described “a bright light that warns ships of danger and helps guide them safely along coastlines.” The harness completed without errors. Decode was 47.42 tok/s median, the 8,251-token read was 519.3 tok/s, and two concurrent decodes reached 68.21 tok/s total. Prefix TTFT was 7.64 s cold and 0.91 s warm. [GSQ-RCO run](../bench/results/saguaro-gsq-rco-iq3_xxs.json) · [llama.cpp agent baseline](../bench/results/llama-cpp-agent.json)

### Unsloth UD-IQ3_XXS

The stock invocation in `setup-ud.sh` stopped at step 4 with `the engine build stopped while looking for CMake 3.24+`. Use `setup-ud-reuse.sh` in the same Nix shell as the GSQ setup. It uses the same noninteractive arguments. Those select CUDA GPUs `0,1`, context `65536`, a `16` GiB RAM budget, drafting on, two slots, vision off, host `0.0.0.0`, port `8090`, and download with `--no-start`. The `reuse-qfn.py` shim verifies the existing engine's metadata against the requested CUDA arch, target and llama.cpp source, then continues upstream setup with that executable.

```bash
set -o pipefail
bash "$eval_dir/setup-ud-reuse.sh" 2>&1 | tee "$eval_dir/setup-ud-reuse.log"
cd /var/lib/saguaro/src
.venv/bin/python "$eval_dir/configure-ud.py"
```

The retry downloaded and checksum-verified both unsloth shards at revision `400b9113d44de8dfb8541a690aebbeaf8f597d3b` under `/var/lib/saguaro/models/Qwen4-35B-A3B/UD-IQ3_XXS`. It wrote `/var/lib/saguaro/models/Qwen4-35B-A3B/pack-ud-iq3_xxs` and `/var/lib/saguaro/src/saguaro-qwen4-35b-a3b-ud-iq3_xxs.json`. `configure-ud.py` reads the config path from the setup log, checks its engine and tuning, and writes the stock MTP and no-draft evaluation copies with thinking off. `make-nodraft.py` removes `--mtp`, copies the profile and assigns the no-draft config its own session and log paths. Upstream passed `--resident-budget-gib 12` and let the engine select n-gram I/O. It chose direct disk reads with a 1.10 GiB row cache on the first MTP-on load. Both stock UD arms repeated the GSQ-RCO punctuation failure.

### Compatibility settings

Coherent output returned with `SAGUARO_SM61_DEFAULTS=0`, `SAGUARO_Q8_SM60=0`, `SAGUARO_MMQ_KQ=0`, `SAGUARO_STAGE_SERVE=0` and `SAGUARO_P2P_HANDOFF=0`. The MTP arms additionally set `SAGUARO_MTP_Q8_SM60=0`. The individual setting responsible for the stock failure was not isolated. The configs are `/var/lib/saguaro/eval/saguaro-ud-iq3_xxs-compat-mtp.json` and `/var/lib/saguaro/eval/saguaro-ud-iq3_xxs-compat.json`. The latter leaves out `--mtp`. Context, batch slots, split and the RAM budget were held fixed. Each config used separate session and expert profile files.

The measured UD no-draft arm inherited learned rankings from the stock runs. First use the handoff below to launch `saguaro-ud-iq3_xxs`, send the lighthouse smoke request and run the API harness with a scratch output path. Stop the server so it saves the profile. The evaluation regenerated the no-draft config after the MTP server saved its profile, then ran the same smoke request and harness against `saguaro-ud-iq3_xxs-nodraft`. Both stock harness runs exited on their first measured decode at 32 of 256 tokens. Stop the no-draft server to save its profile before deriving the compatibility configs. The exact learned rankings are runtime data.

```bash
cd /var/lib/saguaro/src
.venv/bin/python "$eval_dir/make-nodraft.py" \
  "$eval_dir/saguaro-ud-iq3_xxs.json" "$eval_dir/saguaro-ud-iq3_xxs-nodraft.json"
```

Then generate the three compatibility configs in the Nix shell. `compat-config.py` copies the stock no-draft profile and assigns separate session, profile and log paths. `configure-compat-arms.sh` creates the two MTP configs from the stock MTP configs and reseeds their profiles with the upstream Qwen4 helper.

```bash
cd /var/lib/saguaro/src
.venv/bin/python "$eval_dir/compat-config.py" \
  "$eval_dir/saguaro-ud-iq3_xxs-nodraft.json" "$eval_dir/saguaro-ud-iq3_xxs-compat.json" \
  SAGUARO_SM61_DEFAULTS=0 SAGUARO_Q8_SM60=0 SAGUARO_MMQ_KQ=0 \
  SAGUARO_STAGE_SERVE=0 SAGUARO_P2P_HANDOFF=0
bash "$eval_dir/configure-compat-arms.sh"
```

### Launch and benchmark

`/var/lib/saguaro/eval/run.sh` uses the node's Nix shell and starts Saguaro in the foreground at `0.0.0.0:8090` with the specified config. It refuses to launch while `llama-cpp.service` is active. Use `start-eval.sh` to stop llama.cpp, wait for both GPUs to fall below 500 MiB and start `run.sh` in tmux; if the GPUs stay busy for 60 s it starts llama.cpp again and exits 1. Wait for `/v1/models` to return the expected model before benchmarking. The node firewall blocks 8090 on the LAN, so use an SSH tunnel to loopback.

```bash
# Workstation
/var/lib/saguaro/eval/start-eval.sh saguaro-ud-iq3_xxs-compat-mtp
curl -fsS http://127.0.0.1:8090/v1/models

# Dev machine
ssh -N -L 8090:127.0.0.1:8090 root@192.168.1.156
```

```bash
curl -fsS http://127.0.0.1:8090/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"Qwen4-35B-A3B-UD-IQ3_XXS","messages":[{"role":"user","content":"Reply in one short sentence: what is a lighthouse for?"}],"max_tokens":48,"temperature":0,"reasoning_effort":"off"}'

python3 workstation/bench/qwen_bench.py --url http://127.0.0.1:8090 \
  --model Qwen4-35B-A3B-UD-IQ3_XXS --label saguaro-ud-iq3_xxs \
  --out /tmp/saguaro-ud-iq3_xxs.json
```

Run each arm in a separate tmux session. After each arm, use `/var/lib/saguaro/eval/stop-saguaro.sh` to stop Saguaro and check GPU memory before changing configs or running the native check. Run `/var/lib/saguaro/eval/restore-llama.sh` after the final arm or a failed launch. It stops any remaining Saguaro session, warns if a GPU is still busy but starts llama.cpp anyway, and waits for `/health` on port 8080 to return `{"status":"ok"}`.

| `start-eval.sh` config stem | `qwen_bench.py --model` | `qwen_bench.py --label` |
| --- | --- | --- |
| `saguaro-ud-iq3_xxs-compat` | `Qwen4-35B-A3B-UD-IQ3_XXS` | `saguaro-ud-iq3_xxs-nodraft` |
| `saguaro-ud-iq3_xxs-compat-mtp` | `Qwen4-35B-A3B-UD-IQ3_XXS` | `saguaro-ud-iq3_xxs` |
| `saguaro-gsq-rco-iq3_xxs-compat-mtp` | `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS` | `saguaro-gsq-rco-iq3_xxs` |

### UD-IQ3_XXS results

`/v1/models` reported `Qwen4-35B-A3B-UD-IQ3_XXS` at 65,536 tokens in both compatibility arms. The MTP-on smoke reply included “a navigational aid to warn ships of dangerous coastlines, rocks, or shallow waters and guide them safely to shore.” The MTP-off reply used “reefs” in place of “rocks.” Both requested thinking off and greedy decoding.

| Config | GPU 0 MiB | GPU 1 MiB | RAM total / used / free / shared / buff/cache / available GiB | Swap |
| --- | ---: | ---: | --- | --- |
| Stock, MTP on | 6,885 | 6,643 | 31 / 18 / 0 / 1 / 14 / 12 | 0 GiB |
| Stock, MTP off | 6,847 | 6,599 | 31 / 17 / 0 / 1 / 15 / 13 | 0 GiB |
| Compatibility, MTP on | 6,889 | 6,645 | 31 / 19 / 0 / 1 / 13 / 12 | 0 GiB |
| Compatibility, MTP off | 6,851 | 6,601 | 31 / 18 / 0 / 1 / 14 / 13 | 0 GiB |

| Compatibility config | Decode median tok/s | 8K prompt tok/s | Parallel 2 total tok/s | Prefix cold / warm s |
| --- | ---: | ---: | ---: | --- |
| MTP on | 45.11 | 470.2 | 59.22 | 8.92 / 0.81 |
| MTP off | 37.38 | 491.1 | 48.86 | 8.41 / 0.83 |

Both stock harness attempts stopped with `decode 1: short decode sample: 32 of 256 tokens (server stopped early)`. Both compatibility reruns completed with empty error lists. The MTP-on arm measured 20.7% higher UD decode and 21.2% higher aggregate parallel throughput than the MTP-off arm. These deltas compare two measured configurations and are not the effect of drafting alone. The arms did not start from equal conditions:

- **Expert profiles:** `compat-config.py` copied the stock run's saved profile, which holds rankings learned during the stock runs. `configure-compat-arms.sh` replaced only the MTP-on profiles with fresh fill-only rankings, so the MTP-off arm started with learned rankings.
- **GPU1 expert cache:** 2,238 slots with MTP on and 2,606 with MTP off, because the drafter takes VRAM.
- **Prefill chunk:** the automatic chunk was 7,936 tokens with MTP on and 8,192 with MTP off (`saguaro-ud-iq3_xxs-compat-mtp.log:109,136-138`, `saguaro-ud-iq3_xxs-compat.log:97,124`).

A clean attribution would need byte-identical fresh profile seeds for both arms. The comparisons against the llama.cpp baseline don't depend on this A/B. UD with MTP was 20.5% faster in decode than the llama.cpp baseline and 33.6% slower on the 8K prompt. The model quant also differs from the baseline's GSQ-RCO file.

### Saguaro's native benchmark

`./saguaro.sh --bench --plain --config /var/lib/saguaro/eval/saguaro-ud-iq3_xxs-compat-mtp.json` loaded in 54 s, then exited 1. Its warm-up used the removed multi-token `GEN` protocol. The exact error was `GEN: the solo decode loop is gone: a request of more than one token decodes in a batch slot; GEN 1 is the old way's admission's own`.

The rerun used `native-bench-bgen.py` to route serial multi-token requests through `BGEN` and collect the engine's batch timings. It kept upstream's prompts, 256-token decode lengths, prompt timing requests and two-way parallel phase. With llama.cpp stopped and both GPUs below 500 MiB, run it in the workstation's Nix shell after stopping the last API arm.

```bash
cd /var/lib/saguaro/src
eval_dir=/var/lib/saguaro/eval
XDG_CACHE_HOME=/var/lib/saguaro/cache PYTHONUNBUFFERED=1 PYTHONPATH="$PWD" \
  .venv/bin/python "$eval_dir/native-bench-bgen.py" --bench --plain \
  --config "$eval_dir/saguaro-ud-iq3_xxs-compat-mtp.json" \
  --bench-tokens "$eval_dir/native-bgen-tokens.json"
```

The rerun exited 0 and printed these summary lines.

```text
Saguaro v1.3.10 benchmark, 2026-12-19 18:02
GPUs: 2x NVIDIA GeForce GTX 1070; RAM 31 GB; CPU AMD Ryzen 7 2700X Eight-Core Processor
setup: saguaro-ud-iq3_xxs-compat-mtp.json, context 65536, GPUs [0, 1], drafting: MTP (the model's own block), 87% of drafts accepted
decode (writing the answer): median 47.5 (45.9-55.2) tokens/s over 3 answers of 256 tokens (greedy, thinking off)
prompt reading: 2K tokens, median 395 (386-397) tokens/s
prompt reading: 8K tokens, median 475 (413-478) tokens/s
several at once (2K-token prompts sent together, 256 tokens each, greedy, thinking off; each answer's own time includes its prompt read and queueing):
  1 at once: total 22.2 tok/s (22.2)
  2 at once: total 33.8 tok/s (16.9, 17.1)
  (4 not measured: this engine runs 2 answers at once)
wall time: quiet check 1 s, load 43 s, warm-up 7 s, decode 18 s, prompts 73 s, several 27 s, stop 5 s (total 173 s); all 175 s
```

The native output is in `/var/lib/saguaro/src/saguaro-bench.txt`. Its parallel round includes reading a fresh 2K-token prompt for each answer. The API harness uses short prompts for parallel decode.

### Restore

The native benchmark released both GPUs. The final node check ran `systemctl start llama-cpp` and waited for `curl -s http://127.0.0.1:8080/health` to return `{"status":"ok"}`. Saguaro was stopped. No OOM kill appeared in the kernel journal during the evaluation.

## Run conditions and warnings

- **memlock:** the processes started from the tmux/ssh session had a hard `ulimit -l` of 8192 KiB, and the engine warned about it (`native-bench.log:1-3`, `serve-saguaro-gsq-rco-iq3_xxs-compat-mtp.log`). The engine ran as root, which has CAP_IPC_LOCK, so pinning still succeeded. The GSQ-RCO run logged `8.49 GiB page-locked`, and the UD MTP run logged `9.00 GiB page-locked … mlock`. The warning did not affect the measured runs. A systemd service would set `LimitMEMLOCK=infinity`.
- **Swap:** 0 GiB in every run (tables above).
- **Listener:** the server warns that it listens unauthenticated on 0.0.0.0:8090. The NixOS firewall allows only ports 22 and 8080, so 8090 was reachable only through the SSH tunnel used for the benchmark.
