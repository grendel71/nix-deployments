#!/usr/bin/env bash
set -euo pipefail

src=/var/lib/saguaro/src
pin=d252157acece3dc63bfe47a89495773890747577
mkdir -p /var/lib/saguaro/tmp
export TMPDIR=/var/lib/saguaro/tmp
export CMAKE_BUILD_PARALLEL_LEVEL="${CMAKE_BUILD_PARALLEL_LEVEL:-4}"

if [[ ! -d "$src/.git" ]]; then
    git clone https://github.com/ksanislo/saguaro.git "$src"
fi
cd "$src"
# Refuse to build edited sources: checking out the pin keeps local changes, so
# HEAD alone would not say which code produced the engine.
if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "error: $src has local changes to tracked files; not building." >&2
    echo "Keep them with 'git -C $src stash', then rerun (restore with 'git stash pop')." >&2
    exit 1
fi
git fetch
git checkout --detach "$pin"

# src/build is reserved for ./saguaro.sh --setup's own engine and stamp, so this
# evaluation build goes to its own directory (tools/build.py's positional arg).
python3 - <<'PY'
import os
import runpy

main = runpy.run_path("tools/build.py")["main"]
build = main.__globals__["SG"]
# Resolving the nvcc symlink would send CMake to just the split compiler output.
build.toolkit_root_defs = lambda nvcc: [
    f"-DCUDAToolkit_ROOT={os.environ['CUDA_HOME']}"
]
# Upstream derives gcc from names such as g++-13. Nix uses unversioned names.
build.host_compiler_defs = lambda cxx: [
    f"-DCMAKE_CUDA_HOST_COMPILER={cxx}",
    f"-DCMAKE_CXX_COMPILER={cxx}",
    f"-DCMAKE_C_COMPILER={os.environ['CC']}",
]
raise SystemExit(main([
    "build-eval", "--arch", "61",
    "--nvcc", f"{os.environ['CUDA_HOME']}/bin/nvcc",
    "--host-compiler", os.environ["CXX"],
]))
PY
