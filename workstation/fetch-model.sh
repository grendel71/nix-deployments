#!/usr/bin/env bash
# Download Qwen4-35B-A3B GSQ-RCO (IQ3_XXS) for llama-cpp on the workstation.
# Usage: ./fetch-model.sh [dest_dir] [Q8_0|BF16]
# Run as root on the node (or via: ssh root@192.168.1.156 'bash -s' < fetch-model.sh)
# Resumable: rerun to continue an interrupted download.
set -euo pipefail

DEST="${1:-/var/lib/llama-cpp/models}"
NGRAM="${2:-Q8_0}"   # Q8_0 = 21.8 GB (untested by authors), BF16 = 41 GB (recommended)
BUILD="IQ3_XXS"
REPO="https://huggingface.co/ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF/resolve/main"
PREFIX="Qwen4-35B-A3B-GSQ-RCO-${BUILD}"

case "$NGRAM" in Q8_0|BF16) ;; *) echo "ngram must be Q8_0 or BF16" >&2; exit 1;; esac

mkdir -p "$DEST/ngram"
cd "$DEST"

fetch() { # url outfile
  echo ">> $2"
  curl -fL --retry 5 --retry-delay 5 -C - -o "$2" "$1"
}

fetch "$REPO/${PREFIX}-00001-of-00002.gguf" "${PREFIX}-00001-of-00002.gguf"
fetch "$REPO/ngram/Qwen4-35B-A3B-ngram-${NGRAM}.gguf" "ngram/Qwen4-35B-A3B-ngram-${NGRAM}.gguf"

# The n-gram table is the build's "second shard" for llama.cpp.
ln -sfn "ngram/Qwen4-35B-A3B-ngram-${NGRAM}.gguf" "${PREFIX}-00002-of-00002.gguf"

# llama-cpp runs with DynamicUser: files must be world-readable.
chmod -R a+rX "$DEST"

echo "Done. Model: $DEST/${PREFIX}-00001-of-00002.gguf"
ls -lh "$DEST" "$DEST/ngram"
