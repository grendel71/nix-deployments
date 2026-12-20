"""Benchmark an OpenAI-compatible chat completions endpoint."""

from __future__ import annotations

import argparse
import json
import statistics
import sys
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from http.client import HTTPException
from pathlib import Path
from time import perf_counter
from uuid import uuid4


DECODE_PROMPT = "Write a long story about a lighthouse keeper."
FILLER = (
    "red fox ran far and saw the old oak dog cat hen pig cow bat owl "
    "sun sky sea bay fog dew mud ice air ant bee fly dry wet hot low "
)
OPTIONAL_FIELDS = ("reasoning_effort", "stream_options")
PROMPT_READ_TOKENS = 8192
PREFIX_TOKENS = 4096


def build_prompt(n_tokens: int, nonce: str, corpus: str | None = None) -> str:
    size = n_tokens * 4
    if corpus is None:
        corpus = FILLER * ((size + len(FILLER) - 1) // len(FILLER))
    return f"{nonce}\n{corpus[:size]}"


def read_prompt_source(directory: Path, size: int) -> str:
    root = directory.resolve()
    if not root.is_dir():
        raise ValueError(f"{directory} is not a directory")
    parts = []
    remaining = size
    for path in sorted(root.rglob("*"), key=lambda path: path.as_posix()):
        if path.is_symlink():
            continue
        resolved = path.resolve()
        if not resolved.is_relative_to(root) or not resolved.is_file():
            continue
        try:
            with resolved.open(encoding="utf-8") as source:
                text = source.read(remaining)
        except UnicodeDecodeError:
            continue
        if not text or "\0" in text:
            continue
        part = f"\n{text}" if parts else text
        parts.append(part)
        remaining -= len(part)
        if remaining <= 0:
            return "".join(parts)[:size]
    raise ValueError(f"{directory} must provide at least {size} characters of UTF-8 text")


def _sse_data(response):
    data = []
    for line in response:
        line = line.rstrip(b"\r\n")
        if not line:
            if data:
                yield b"\n".join(data)
                data.clear()
        elif line.startswith(b"data:"):
            data.append(line[5:].removeprefix(b" "))


def _read_stream(request):
    started = perf_counter()
    first_content = None
    content_deltas = 0
    usage = {}
    timings = None
    done = False
    finish_reason = None
    with urllib.request.urlopen(request, timeout=120) as response:
        for data in _sse_data(response):
            if data == b"[DONE]":
                done = True
                break
            chunk = json.loads(data)
            if chunk.get("error"):
                raise ValueError(f"Server stream error: {chunk['error']}")
            for choice in chunk.get("choices", []):
                if choice.get("finish_reason") is not None:
                    finish_reason = choice["finish_reason"]
                delta = choice.get("delta") or {}
                if delta.get("reasoning_content") or delta.get("reasoning"):
                    raise ValueError("Server streamed reasoning despite the thinking-off benchmark")
                if delta.get("content"):
                    if first_content is None:
                        first_content = perf_counter()
                    content_deltas += 1
            if chunk.get("usage") is not None:
                usage = chunk["usage"]
            if chunk.get("timings") is not None:
                timings = chunk["timings"]
        total = perf_counter() - started
        if not done and response.length:
            raise ValueError("HTTP response ended before its Content-Length was received")
    if not done and finish_reason is None:
        raise ValueError("Server stream ended without a completion signal ([DONE] or finish_reason)")
    if first_content is None:
        raise ValueError("Server sent no content deltas")

    timing_counts = timings or {}
    completion_tokens = usage.get("completion_tokens")
    if completion_tokens is None:
        completion_tokens = timing_counts.get("predicted_n")
    exact = completion_tokens is not None
    return {
        "ttft_s": first_content - started,
        "total_s": total,
        "completion_tokens": completion_tokens if exact else content_deltas,
        "completion_tokens_exact": exact,
        "finish_reason": finish_reason,
        "prompt_tokens": usage.get("prompt_tokens", timing_counts.get("prompt_n", 0)),
        "timings": timings,
    }


def _stream_chat(url, model, messages, max_tokens, api_key, errors):
    base = url.rstrip("/")
    if not base.endswith("/v1"):
        base += "/v1"
    endpoint = f"{base}/chat/completions"
    headers = {"Content-Type": "application/json", "Accept": "text/event-stream"}
    if api_key is not None:
        headers["Authorization"] = f"Bearer {api_key}"
    payload = {
        "model": model,
        "messages": messages,
        "max_tokens": max_tokens,
        "stream": True,
        "stream_options": {"include_usage": True},
        "temperature": 0,
        "reasoning_effort": "off",
    }

    request = urllib.request.Request(endpoint, json.dumps(payload).encode(), headers)
    try:
        return _read_stream(request)
    except urllib.error.HTTPError as error:
        with error:
            detail = error.read().decode(errors="replace").strip()
        rejected = [field for field in OPTIONAL_FIELDS if field in detail.lower()]
        if error.code not in (400, 422) or not rejected:
            raise ValueError(f"{error}: {detail}") from error
        message = f"HTTP {error.code} rejected {', '.join(rejected)}."
        if errors is None:
            raise ValueError(message) from error
        for field in rejected:
            del payload[field]
        errors.append(f"{message} Retried without the rejected fields.")

    retry = urllib.request.Request(endpoint, json.dumps(payload).encode(), headers)
    return _read_stream(retry)


def stream_chat(url, model, messages, max_tokens, api_key=None) -> dict:
    """Stream a completion, raising if the server rejects benchmark options."""
    return _stream_chat(url, model, messages, max_tokens, api_key, errors=None)


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    preflight = bool(argv) and argv[0] == "preflight"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--label", required=True)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--api-key")
    parser.add_argument("--skip-parallel", action="store_true")
    parser.add_argument("--prompt-source", metavar="DIR", type=Path,
                        help="use UTF-8 corpus files for prompt-read and prefix requests")
    args = parser.parse_args(argv[1:] if preflight else argv)

    result = {
        "label": args.label,
        "url": args.url,
        "model": args.model,
        "started": datetime.now(timezone.utc).isoformat(),
        "decode_tps": [0.0, 0.0, 0.0],
        "decode_tps_median": 0.0,
        "prompt_tokens": 0,
        "prompt_tps": 0.0,
        "prompt_ttft_s": 0.0,
        "parallel2_tps_total": None,
        "prefix_reuse_ttft_s": 0.0,
        "prefix_cold_ttft_s": 0.0,
        "errors": [],
    }

    def decode(content, max_tokens):
        sample = chat(content, max_tokens)
        if sample["completion_tokens_exact"] and sample["completion_tokens"] < max_tokens:
            raise ValueError(f"short decode sample: {sample['completion_tokens']} of "
                             f"{max_tokens} tokens (server stopped early)")
        reason = sample["finish_reason"]
        if not sample["completion_tokens_exact"] and reason not in (None, "length"):
            raise ValueError(f"cannot confirm {max_tokens} decode tokens with "
                             f"finish_reason={reason!r} and no final token count")
        return sample

    def chat(content, max_tokens):
        messages = [{"role": "user", "content": content}]
        return _stream_chat(args.url, args.model, messages, max_tokens,
                            args.api_key, result["errors"])

    status = 0
    phase = "warmup"
    try:
        corpus = None
        if args.prompt_source is not None:
            phase = "prompt source"
            result["prompt_source"] = str(args.prompt_source)
            corpus = read_prompt_source(args.prompt_source, PROMPT_READ_TOKENS * 4)
            phase = "warmup"
        if preflight:
            return 0
        chat(DECODE_PROMPT, 32)
        for run in range(3):
            phase = f"decode {run + 1}"
            sample = decode(DECODE_PROMPT, 256)
            decode_s = sample["total_s"] - sample["ttft_s"]
            result["decode_tps"][run] = sample["completion_tokens"] / decode_s
        result["decode_tps_median"] = statistics.median(result["decode_tps"])

        phase = "prompt read"
        sample = chat(build_prompt(PROMPT_READ_TOKENS, str(uuid4()), corpus), 1)
        result["prompt_tokens"] = sample["prompt_tokens"]
        result["prompt_ttft_s"] = sample["ttft_s"]
        prompt_rate = (sample["timings"] or {}).get("prompt_per_second")
        if prompt_rate is None:
            if sample["prompt_tokens"] <= 0:
                raise ValueError("server reported neither prompt_per_second nor prompt_tokens")
            prompt_rate = sample["prompt_tokens"] / sample["ttft_s"]
        result["prompt_tps"] = prompt_rate

        if not args.skip_parallel:
            phase = "parallel decode"
            with ThreadPoolExecutor(max_workers=2) as pool:
                started = perf_counter()
                first = pool.submit(decode, DECODE_PROMPT, 256)
                second = pool.submit(decode, DECODE_PROMPT, 256)
                tokens = first.result()["completion_tokens"] + second.result()["completion_tokens"]
                result["parallel2_tps_total"] = tokens / (perf_counter() - started)

        prefix = build_prompt(PREFIX_TOKENS, str(uuid4()), corpus)
        phase = "cold prefix"
        result["prefix_cold_ttft_s"] = chat(prefix, 1)["ttft_s"]
        phase = "reused prefix"
        result["prefix_reuse_ttft_s"] = chat(prefix, 1)["ttft_s"]
    except (OSError, HTTPException, ValueError, ZeroDivisionError) as error:
        if preflight:
            parser.error(f"{phase}: {error}")
        result["errors"].append(f"{phase}: {error}")
        status = 1
    if result["errors"]:
        # Includes retries that dropped reasoning_effort/stream_options: the
        # numbers were not measured under the benchmark's conditions.
        status = 1

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    return status


if __name__ == "__main__":
    raise SystemExit(main())
