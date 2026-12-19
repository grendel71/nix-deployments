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
git fetch
git checkout --detach "$pin"

# The pinned tool reserves src/build for setup. This checkout is only used for
# this build. Keep its sources intact and call the same recipe with that path.
python3 - <<'PY'
import os
import runpy
from pathlib import Path

main = runpy.run_path("tools/build.py")["main"]
main.__globals__["build_dir_of"] = lambda args: Path(args.build_dir)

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
    "build", "--arch", "61",
    "--nvcc", f"{os.environ['CUDA_HOME']}/bin/nvcc",
    "--host-compiler", os.environ["CXX"],
]))
PY
