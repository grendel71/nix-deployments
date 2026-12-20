#!/usr/bin/env bash
set -euo pipefail

export TMPDIR=/var/lib/strata/tmp
export XDG_CACHE_HOME=/var/lib/strata/cache
export PYTHONUNBUFFERED=1

zlib_lib=$(dirname "$(ldd "$(python3 -c "import zlib; print(zlib.__file__)")" | awk '/libz\.so\.1 =>/ {print $3}')")
export LD_LIBRARY_PATH="${zlib_lib}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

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
