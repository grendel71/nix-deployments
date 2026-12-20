# Strata Qwen4 on the workstation

The engine is `/var/lib/strata/src/build-eval/strata` on `root@192.168.1.156`. The build pins Strata at `1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2` and targets both GTX 1070s with `sm_61`, CUDA 12.9.86, and GCC 13.4.0.

## Build

The main `strata` target still needs `-DSTRATA_GEOMETRY=q4_lite` for the Qwen4 kernel dimensions. CMake otherwise uses Flash-Next dimensions. The shape package uses this same option and checks `strata --geometry`. That option selects the geometry of the main executable. [Qwen4 §0 and §1](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/docs/QWEN4_35B.md) · [CMake geometry](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/engine/cmake/strata_geometry.cmake) · [CUDA shape packaging](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/tools/packaging/shape_build.sh)

From the deployment checkout, upload the script.

```bash
ssh root@192.168.1.156 'mkdir -p /root/strata /var/lib/strata/{tmp,cache}'
scp workstation/strata/build.sh root@192.168.1.156:/root/strata/
```

On the workstation, start the build with the existing Saguaro Nix shell. Choose a fresh log and exit-file name if retaining output from an earlier run.

```bash
systemd-run --unit=strata-build-eval --collect \
  -E PATH=/run/current-system/sw/bin:/run/wrappers/bin -E NIX_PATH="$NIX_PATH" \
  -E TMPDIR=/var/lib/strata/tmp -E XDG_CACHE_HOME=/var/lib/strata/cache \
  /bin/sh -c '
    nix-shell /root/saguaro/shell.nix --run "bash /root/strata/build.sh" \
      > /var/lib/strata/build.log 2>&1
    result=$?
    printf "%s\n" "$result" > /var/lib/strata/build.exit
    exit "$result"
  '
```

The script uses the shell's joined CUDA toolkit and passes the C, C++, and CUDA host compilers explicitly. The first attempt failed before configure because CMake 4.1.2 required `CXXABI_1.3.15` and the shell's `LD_LIBRARY_PATH` selected GCC 13's `libstdc++.so.6` (`/var/lib/strata/build-cmake-abi.log`). The build script unsets that variable for its own process so Nix's tools can load their packaged runtimes. The Nix shell keeps `NIX_ENFORCE_NO_NATIVE=0`. This release configuration uses Strata's own CPU expert pool with ggml excluded.

Verified build state (`strata-build-eval`, `/var/lib/strata/build.exit` = `0`, 172/172 steps in `/var/lib/strata/build.log`):
- Binary: `/var/lib/strata/src/build-eval/strata` (106M; `strata --geometry` prints `q4_lite` with `CUDA_VISIBLE_DEVICES=`).
- `grep -c "Skipping impure flag -march=native" /var/lib/strata/build.log` = `0`.
- `CMakeCache.txt`: `CMAKE_BUILD_TYPE=Release`, `CMAKE_CUDA_ARCHITECTURES=61`, `STRATA_ENABLE_CUDA=ON`, `STRATA_NATIVE_EXPERTS=ON`, `STRATA_EXPERIMENTAL_SM60=ON`, `STRATA_BUILD_TESTS=OFF`, `STRATA_GEOMETRY=q4_lite`, `CMAKE_CUDA_COMPILER` = nvcc 12.9.86, `CMAKE_C_COMPILER`/`CMAKE_CXX_COMPILER`/`CMAKE_CUDA_HOST_COMPILER` = gcc-wrapper-13.4.0, `CUDAToolkit_ROOT` = `saguaro-cuda-12`.
- `/root/strata/build.sh` matches `workstation/strata/build.sh` byte-for-byte; `/var/lib/strata/src` is clean at detached HEAD `1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2`.
- Known upstream bug in `strata --help`: running with `CUDA_VISIBLE_DEVICES=` prints usage through `--deterministic` and then segfaults (exit 139) because `engine/src/program/generate.cpp:1695` has an unescaped `%` in `"Decode about 3% slower"` inside `std::fprintf(stderr, ...)`. The remaining usage flags (`--expert-profile`, `--expert-cache`, `--ram-keep-gib`, etc.) were read directly from `generate.cpp:1695-1800`. Do not patch `/var/lib/strata/src` (keep the checkout clean at the pin).

## Qwen4 GGUF preparation and serving

### Python venv

`nix-shell /root/saguaro/shell.nix` provides Python 3.11.15 with `venv`/`ensurepip` and `LD_LIBRARY_PATH` containing GCC 13's `libstdc++.so.6`, but does not include `terminal/requirements.txt` or expose `zlib`'s `libz.so.1` on `LD_LIBRARY_PATH`. Inside the Nix shell, NumPy 2.4.6's bundled `libgfortran` fails to import unless `libz.so.1` is added to `LD_LIBRARY_PATH`.

Create the venv at `/var/lib/strata/venv` inside the Nix shell:

```bash
nix-shell /root/saguaro/shell.nix --run "
  python3 -m venv /var/lib/strata/venv &&
  /var/lib/strata/venv/bin/pip install -r /var/lib/strata/src/terminal/requirements.txt
"
```

Helper scripts (`eval/prepare-gsq.sh`, `run.sh`) resolve `zlib`'s store directory dynamically from Python's own `zlib` extension (`ldd "$(python3 -c 'import zlib; print(zlib.__file__)')"`) and prepend it to `LD_LIBRARY_PATH` before invoking `/var/lib/strata/venv/bin/python`.

### Model preparation

Outputs live under `/var/lib/strata/models/` (leaving `/var/lib/llama-cpp/models/` untouched). `eval/prepare-gsq.sh` ran via `systemd-run --unit=strata-prep --collect` inside `nix-shell /root/saguaro/shell.nix` and exited `0` (`/var/lib/strata/eval/prepare.exit`, `/var/lib/strata/eval/prepare.log`):

```bash
export TMPDIR=/var/lib/strata/tmp XDG_CACHE_HOME=/var/lib/strata/cache
py=/var/lib/strata/venv/bin/python
model=/var/lib/llama-cpp/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS
shard1="${model}-00001-of-00002.gguf"
models_dir=/var/lib/strata/models
trunk="${models_dir}/trunk40-GSQ-RCO-IQ3_XXS.gguf"
pack="${models_dir}/pack-GSQ-RCO-IQ3_XXS"
profile="${models_dir}/expert-profile-40x256.bin"
mtp="${models_dir}/mtp-rt-blk40"

mkdir -p "$models_dir"
cd /var/lib/strata/src
"$py" terminal/tools/qwen4_split_gguf.py --gguf "$shard1" --out "$trunk"
"$py" terminal/tools/iq_pack.py --gguf "$trunk" --out "$pack" --compat-bf16
"$py" terminal/tools/make_profile.py --no-base --n-layer 40 --n-expert 256 --out "$profile"
"$py" terminal/tools/qwen4_mtp_rt.py --gguf "$shard1" --out "$mtp" --experts native
cp terminal/data/draft_vocab.bin "$mtp/"
```

Recorded outputs:
- `trunk40-GSQ-RCO-IQ3_XXS.gguf`: 15 GiB (`1021 tensors, trunk 40 (+1 MTP left out), 320 splits`)
- `pack-GSQ-RCO-IQ3_XXS/`: 1.8 GiB (`index.txt: 901 tensors, 231 served natively, 0 in extra.bin, arena 1.74 GiB`; `compat-bf16: 241 tensors, 0.63 GiB`; `tokenizer/`: vocab 248320, merges 247587)
- `expert-profile-40x256.bin`: 81 KiB (`10240 ranked pairs (0 from the base, 0 from the traces, 10240 filled in)`, sha256 `2d2b771dcf90d3a9d56b0ebb4180717eade94adbf4392308dfe90782040a292c`)
- `mtp-rt-blk40/`: 497 MiB (`experts.bin 452984832 B [native Q4_K/Q4_K], dense.bin 67713024 B (26 tensors)` + `draft_vocab.bin`)

### Serving configuration and helpers

In the JSON configs (`workstation/strata/eval/strata-gsq-rco-iq3_xxs.json` and `strata-gsq-rco-iq3_xxs-nodraft.json`), `exe` is `/var/lib/strata/src/build-eval/strata`, `cwd` is `/var/lib/strata/src/terminal`, `tokenizer` is `/var/lib/strata/models/pack-GSQ-RCO-IQ3_XXS/tokenizer`, `model_name` is `qwen4-35b-a3b-gsq-rco-iq3_xxs`, `arch` is `qwen4exp_q4_lite`, `reasoning_effort` is `none`, `gpu` is `[0, 1]`, `layer_split` is `"auto"`, `parallel` is `2`, `host` is `127.0.0.1`, and `port` is `8090`. [API server](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/terminal/serve/server.py) · [Qwen4 config and launch arguments](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/terminal/serve/qwen4_kind.py)

Engine `args` in `strata-gsq-rco-iq3_xxs.json`:

```bash
--pack /var/lib/strata/models/pack-GSQ-RCO-IQ3_XXS \
--native /var/lib/strata/models/trunk40-GSQ-RCO-IQ3_XXS.gguf \
--native-dense-gguf /var/lib/strata/models/trunk40-GSQ-RCO-IQ3_XXS.gguf \
--ple-gguf /var/lib/llama-cpp/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf \
--expert-profile /var/lib/strata/models/expert-profile-40x256.bin \
--expert-cache auto --prefill 4096 --vram-reserve-mib 512 \
--max-context 65536 --kv int8 --ple-io direct --resident-budget-gib 12
```

- With MTP on (`strata-gsq-rco-iq3_xxs.json`), `qwen4_mtp` (`"/var/lib/strata/models/mtp-rt-blk40"`), `qwen4_mtp_mode: "on"`, and `qwen4_mtp_spec: 3` are set in the config (not duplicated in `args`); `server.py` / `qwen4_kind.py` derives `--layer-split auto --batch 2 --mtp /var/lib/strata/models/mtp-rt-blk40 --spec 3 --spec-min-p 0.5`.
- With MTP off (`strata-gsq-rco-iq3_xxs-nodraft.json`), `mtp: false` and `qwen4_mtp_mode: "off"` omit `--mtp`, and `args` adds `--spec 2`. Attempting to omit `--spec 2` (leaving `o.spec == 0`) exited `2` because Strata rejects `o.spec < 2` for native IQ packs (`engine/src/program/generate.cpp:6648`: `is a native (IQ) pack: it needs --native SHARD1, --spec T (T >= 2) and --prefill CHUNK`). Note that with `--spec 2` and no `--mtp`, `draft_n` was `0` on smoke decode (the default suffix-lookup drafter found no context repeat in short/non-repetitive prompts). Neither config passes `--expert-profile-save`, so both runs started from the identical untouched uniform profile seed.

Node helpers (mirrored in `workstation/strata/` and `workstation/strata/eval/`):
- `run.sh`: refuses to launch while `llama-cpp.service` is active; starts `serve/server.py --engine strata --host 127.0.0.1 --port 8090` inside the Nix shell with the `zlib` runtime path.
- `eval/start-eval.sh <stem>`: stops `llama-cpp`, verifies both GPUs drop below 500 MiB (recorded `0: 3 MiB, 1: 11 MiB` before both runs), and starts `run.sh` in `systemd-run --unit=strata-serve --collect -p LimitMEMLOCK=infinity`.
- `eval/stop-strata.sh`: stops `strata-serve.service` and verifies both GPUs drop below 500 MiB.
- `eval/restore-llama.sh`: stops `strata-serve.service`, starts `llama-cpp`, and waits for `http://127.0.0.1:8080/health` to return `{"status":"ok"}`.

Relevant `server.py` flags (from `/var/lib/strata/server-help.log`): `--engine {mock,strata}`, `--config PATH`, `--host HOST`, `--port PORT`, `--parallel N`, `--gpu LIST`, `--tokenizer DIR`, `--ready-file PATH`, `--no-fit-max-tokens`, `--api-key KEY` / `--no-api-key`, `--lazy`, `--idle-unload SECONDS`.

## Evaluation results (2026-12-19 / 2026-12-20 UTC)

### Resource usage

| State / Run | GPU 0 MiB | GPU 1 MiB | RAM total / used / free / shared / buff/cache / available GiB | Swap |
| --- | ---: | ---: | --- | --- |
| Idle (llama-cpp stopped) | 3 | 11 | — | — |
| MTP on, after load | 7,405 | 7,307 | 31 / 13 / 0 / 8 / 26 / 18 | 0 GiB |
| MTP on, after bench | 7,577 | 7,435 | 31 / 13 / 0 / 8 / 25 / 17 | 0 GiB |
| MTP off (`--spec 2`), after load | 7,399 | 7,299 | 31 / 12 / 2 / 7 / 24 / 18 | 0 GiB |
| MTP off (`--spec 2`), after bench | 7,565 | 7,417 | 31 / 13 / 1 / 7 / 24 / 18 | 0 GiB |

No OOM events or GPU errors appeared in `journalctl -k` during either run (`0 GiB` swap throughout).

### Smoke tests (stock settings, no `sm_61` overrides)

Unlike Saguaro (which produced repeated exclamation marks on stock Pascal defaults), **Strata produced coherent output on stock settings (`env: {}`)**; no `STRATA_SM61_TABLE=0`, `STRATA_DEQUANT_WIDE=0`, or other `sm_61` compatibility overrides were needed.

- **Chat (MTP on, `reasoning_effort: "off"`, `temperature: 0`):**
  - Prompt: `"What is a lighthouse? Answer in one sentence."`
  - Response: `"A lighthouse is a tower or structure equipped with a bright, rotating light designed to warn ships of dangerous coastlines, shoals, and hazards and to guide them safely into harbors at night or in poor visibility."` (`42.8 tok/s`, `draft_n: 40`, `draft_n_accepted: 22`)
- **Chat (MTP off / `--spec 2`, `reasoning_effort: "off"`, `temperature: 0`):**
  - Response: `"A lighthouse is a tower equipped with a powerful light that serves as a navigational aid for ships at sea or along coastlines, warning them of dangerous hazards and helping them determine their position."` (`35.7 tok/s`, `draft_n: 0`, `draft_n_accepted: 0`)
- **Tool call (MTP on, `tools: [get_weather(city: string)]`, `tool_choice: "auto"`, `reasoning_effort: "off"`, `temperature: 0`):**
  - Prompt: `"What's the weather in Paris?"`
  - `finish_reason`: `"tool_calls"`
  - `choices[0].message.tool_calls`: `[{"id": "call_81544f4cbacd4ecdbdfa8bf2", "type": "function", "function": {"name": "get_weather", "arguments": "{\"city\":\"Paris\"}"}}]` (`61.7 tok/s`, `draft_n: 18`, `draft_n_accepted: 17`)
  - Valid `get_weather` call with valid JSON arguments containing `"city": "Paris"`.

### Benchmark (`workstation/bench/qwen_bench.py`)

Measured through `ssh -N -L 8090:127.0.0.1:8090 root@192.168.1.156` against model ID `qwen4-35b-a3b-gsq-rco-iq3_xxs` (`65,536` context, `parallel: 2`, `--kv int8`, `--resident-budget-gib 12`, thinking off). Both runs exited `0` with `"errors": []`.

| Label | Decode median tok/s | Decode samples tok/s | 8K prompt tok/s (tokens, TTFT) | Parallel 2 total tok/s | Prefix cold / reuse TTFT s | Result JSON |
| --- | ---: | --- | ---: | ---: | ---: | --- |
| `strata-gsq-rco-iq3_xxs` (MTP `--spec 3`) | 53.49 | 54.70, 53.49, 50.73 | 552.3 (8,252, 14.98 s) | 70.27 | 10.16 / 0.097 | [strata-gsq-rco-iq3_xxs.json](../bench/results/strata-gsq-rco-iq3_xxs.json) |
| `strata-gsq-rco-iq3_xxs-nodraft` (no MTP, `--spec 2`) | 43.79 | 42.87, 43.79, 43.83 | 580.1 (8,247, 14.25 s) | 71.27 | 9.87 / 0.096 | [strata-gsq-rco-iq3_xxs-nodraft.json](../bench/results/strata-gsq-rco-iq3_xxs-nodraft.json) |

### Restore

`/var/lib/strata/eval/restore-llama.sh` stopped `strata-serve.service`, started `llama-cpp.service`, and confirmed `http://127.0.0.1:8080/health` returned `{"status":"ok"}`. The local SSH tunnel was closed.

## Correction: what the "nodraft" run turned off

`strata-gsq-rco-iq3_xxs-nodraft` removed only the MTP drafter (`mtp: false`, no `--mtp`). The engine rejects `--spec 0`, so the run used `--spec 2` without `--suffix-draft 0`. That leaves the engine's suffix-lookup drafter at its default (3), which drafts from text already in the context (`terminal/serve/kqp_default.py:427,467`). So that run measures **MTP off, suffix lookup at its default**, not drafting fully off. Its 43.79 tok/s decode is not a no-speculation number. A run fully off would need `--suffix-draft 0` too, and that wasn't measured.
