# Saguaro QFN on workstation

The source at `/var/lib/saguaro/src` is Saguaro 1.3.10, pinned to `d252157acece3dc63bfe47a89495773890747577`. The build targets `sm_61` with CUDA 12.9.86 and GCC 13.4.0. It uses the Ryzen 7 2700X's default ISA floor. Upstream fetched its pinned llama.cpp source archive at `3cf03257f219afbe7334045ff7c6a06ac68c627d`.

## Build

From the deployment checkout, copy the shell and script to the workstation.

```bash
ssh root@192.168.1.156 'mkdir -p /root/saguaro /var/lib/saguaro/tmp /var/lib/saguaro/cache'
scp workstation/saguaro/{shell.nix,build.sh} root@192.168.1.156:/root/saguaro/
```

On the workstation, run the build in a detached tmux session. Noninteractive SSH uses the installed tmux binary by its Nix store path.

```bash
export TMPDIR=/var/lib/saguaro/tmp XDG_CACHE_HOME=/var/lib/saguaro/cache
tmux_bin=/nix/store/ajvll7kw423j98gc0hry86bgic4lanl5-tmux-3.6a/bin/tmux
rm -f /var/lib/saguaro/build.exit
"$tmux_bin" -S /var/lib/saguaro/tmux.sock new -d -s saguaro-build \
    "bash -o pipefail -c 'nix-shell /root/saguaro/shell.nix --run \"bash /root/saguaro/build.sh\" 2>&1 | tee /var/lib/saguaro/build.log; echo \$? > /var/lib/saguaro/build.exit'"
```

CMake and Ninja come from the node's nixpkgs. Python 3.11.15 provides `venv` and bundled pip 24.0 via `ensurepip`. Nixpkgs' separate Python 3.11 pip derivation failed evaluation because its documentation build required Sphinx 9.1.0.

The pinned `tools/build.py` reserves `src/build` for setup. `build.sh` calls its build entry point in Python and supplies the requested path, leaving the pinned sources intact. It also supplies the joined CUDA toolkit root so CMake finds the split CUDA headers and libraries, and passes explicit GCC and G++ paths because upstream guesses the C compiler from a versioned G++ name. With the Nix wrapper's unversioned `g++` name, that guess initially made CMake reject the C compiler. The nested build is capped at four jobs.

## Engine and smoke check

The build exited 0 after 8 minutes 6 seconds. The executable is `/var/lib/saguaro/src/build-eval/qfn/saguaro-qfn`, beside `libsaguaro_kq.so` and `libsaguaro_kq_tab.so`. The repeat build exited 0 with the existing objects. The CUDA compile rules contained only `compute_61` and `sm_61`.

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
- Rebuild: exit 0, 8:05 min, build stamp `7e308be2a17200a417095ef58ae813e3`. `--print-path` on the GSQ-RCO file still gives `compiled` / `Qwen4-35B-A3B`.
- Warning classes in `build-engine.log` (none fatal): nvcc 128-D "loop is not reachable" (213), 611-D overloaded virtual (4), 20199-D unrecognized pragma in device code (3), gcc -Wmisleading-indentation (3), -Wmissing-field-initializers (2), ccache not found (GGML_CCACHE=OFF), Pascal target deprecation notice from CUDA 12.
- The old `src/build` tree from the first build is left in place, untouched. Setup may replace it.
