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

Run the following from `/var/lib/strata/src` inside the existing Nix shell, using a Python environment with the pinned checkout's `terminal/requirements.txt` (`numpy`, `jinja2`, `regex`, `pyyaml`, `tqdm`, `requests`, `pillow`, `psutil`, `zstandard`). Note: `nix-shell /root/saguaro/shell.nix`'s Python 3.11.15 does not have those packages installed (and has no `pip`/`uv`), so Task 2 will need to supply them (e.g. a venv or Nix python env). Keep temporary files, caches, prepared files, and logs under `/var/lib/strata`. The preparation reads the existing model and n-gram files in place. [Qwen4 §2, §3, §6 and §14](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/docs/QWEN4_35B.md)

```bash
export TMPDIR=/var/lib/strata/tmp XDG_CACHE_HOME=/var/lib/strata/cache
model=/var/lib/llama-cpp/models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS
shard1=$model-00001-of-00002.gguf
ple=$model-00002-of-00002.gguf
eval_dir=/var/lib/strata/eval
trunk=$eval_dir/trunk40-GSQ-RCO-IQ3_XXS.gguf
pack=$eval_dir/pack-GSQ-RCO-IQ3_XXS
profile=$eval_dir/expert-profile-40x256.bin
mtp=$eval_dir/mtp-rt-blk40
mkdir -p "$eval_dir"

python3 terminal/tools/qwen4_split_gguf.py --gguf "$shard1" --out "$trunk"
python3 terminal/tools/iq_pack.py --gguf "$trunk" --out "$pack" --compat-bf16
python3 terminal/tools/make_profile.py --no-base --n-layer 40 --n-expert 256 --out "$profile"
python3 terminal/tools/qwen4_mtp_rt.py --gguf "$shard1" --out "$mtp" --experts native
cp terminal/data/draft_vocab.bin "$mtp/"
```

Use these engine arguments in the API server's run config. Both `--native` and `--native-dense-gguf` take the prepared 40-layer trunk. The explicit dense argument keeps the separate PLE shard out of the dense tensor list. `--ple-gguf` takes the original second shard, which links to the Q8_0 n-gram table. The MTP runtime comes from `blk.40` in the original first shard.

```bash
--pack "$pack" --native "$trunk" --native-dense-gguf "$trunk" --ple-gguf "$ple" \
--expert-profile "$profile" --expert-cache auto --prefill 4096 --vram-reserve-mib 512 \
--mtp "$mtp" --spec 3 --spec-min-p 0.5 --layer-split auto --batch 2 \
--max-context 65536 --kv int8 --ple-io direct --resident-budget-gib 12
```

The engine accepts `--layer-split auto` or a comma-separated list giving the first layer on each later GPU. With `[0, 1]`, GPU 1 holds the last stage and draft layer. `--batch 2` enables two request slots. With stock MTP, drafting is available when one request is active. Drafting concurrently in both slots is a separate opt-in (`--batch-mtp`).

RAM-cap flags (all verified in `engine/src/program/generate.cpp`):
- `--resident-budget-gib N` (alias `--ram-experts-gb`): cap the resident RAM expert copy at `N` GiB (`0` = SSD-only). `12` matches the earlier Saguaro comparison.
- `--ram-keep-gib W` (env `STRATA_RAM_KEEP_GIB`): RAM in GiB to leave free; raises the headroom of `--resident-budget-gib`/`--resident-experts` to at least `W`.
- `--memory-limit-mib N` (env `STRATA_MEMORY_LIMIT_MIB`): total RAM limit seen by parking/session save/restore guards in `--serve`.

Direct PLE I/O (`--ple-io direct`, default) keeps the 21.76 GB n-gram table on disk. Confirm fit and coherent output on the first load. [Layer split guide](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/docs/MULTI_GPU.md)

In the JSON config, set `exe` to `/var/lib/strata/src/build-eval/strata`, `cwd` to `/var/lib/strata/src/terminal`, `tokenizer` to the pack's `tokenizer` directory, `model_name` to `qwen4-35b-a3b-gsq-rco-iq3_xxs`, `arch` to `qwen4exp_q4_lite` (`qwen4_family.ARCH`; do **not** use `qwen4exp`, which is Qwen3.8-Flash-Next and makes `qwen4_kind.is_qwen4()` return `False`), and `reasoning_effort` to `none` (canonical value; `http_api.clean_shared_defaults` also normalizes `"off"` to `"none"`). Use `gpu: [0, 1]`, `layer_split: "auto"`, and `parallel: 2`. The server adds `--serve` to the engine command and derives `--layer-split auto` and `--batch 2` from those config keys when omitted from `args`. Upstream setup writes `qwen4_mtp` with the runtime path and `qwen4_mtp_spec: 3` so the wrapper can construct the same MTP arguments (`--mtp <rt> --spec 3 --spec-min-p 0.5`). [API server](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/terminal/serve/server.py) · [Qwen4 config and launch arguments](https://github.com/Niko1221/Strata/blob/1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2/terminal/serve/qwen4_kind.py)

Stop `llama-cpp` before loading Strata on the GPUs. The Python API server (`terminal/serve/server.py`, run as a script or `python3 -m serve.server` from `terminal/`, help captured in `/var/lib/strata/server-help.log`) owns the HTTP listener (OpenAI `/v1/chat/completions`, Anthropic `/v1/messages`, `/v1/models`, `/props`, `/slots`, `/health`). Bind it to loopback for the SSH tunnel.

```bash
python3 terminal/serve/server.py --engine strata --config /var/lib/strata/eval/strata-gsq.json \
  --host 127.0.0.1 --port 8090
```

Relevant `server.py` flags (from `/var/lib/strata/server-help.log`): `--engine {mock,strata}`, `--config PATH`, `--host HOST`, `--port PORT`, `--parallel N`, `--gpu LIST`, `--tokenizer DIR`, `--ready-file PATH`, `--no-fit-max-tokens`, `--api-key KEY` / `--no-api-key`, `--lazy`, `--idle-unload SECONDS`.
