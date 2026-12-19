#!/usr/bin/env bash
set -euo pipefail

root=/var/lib/strata
src=$root/src
pin=1503ce9f3b2b175c7b1feb74c1f2dd5cf58656e2
export TMPDIR="$root/tmp" XDG_CACHE_HOME="$root/cache"
mkdir -p "$TMPDIR" "$XDG_CACHE_HOME"

if [[ ! -e "$src/.git" ]]; then
    git clone https://github.com/Niko1221/Strata.git "$src"
fi
cd "$src"
if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "error: $src has local changes to tracked files." >&2
    echo "Run 'git -C $src stash push', then rerun the build. Restore with 'git -C $src stash pop'." >&2
    exit 1
fi
git fetch
git checkout --detach "$pin"

# The shell adds GCC 13's runtime for Python wheels. Nix's CMake needs its own runtime.
unset LD_LIBRARY_PATH

# The main strata target uses a compile-time Qwen4 geometry named q4_lite.
cmake -S engine -B build-eval -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DSTRATA_ENABLE_CUDA=ON \
    -DSTRATA_NATIVE_EXPERTS=ON \
    -DSTRATA_EXPERIMENTAL_SM60=ON \
    -DCMAKE_CUDA_ARCHITECTURES=61 \
    -DSTRATA_BUILD_TESTS=OFF \
    -DSTRATA_GEOMETRY=q4_lite \
    -DCMAKE_C_COMPILER="$CC" \
    -DCMAKE_CXX_COMPILER="$CXX" \
    -DCMAKE_CUDA_HOST_COMPILER="$CXX" \
    -DCUDAToolkit_ROOT="$CUDA_HOME"
cmake --build build-eval --target strata -j 4
