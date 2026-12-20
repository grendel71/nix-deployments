"""Check tool calling, long-context recall, and short answers on a chat endpoint."""

import argparse
import json
import sys
import urllib.request
from http.client import HTTPException
from pathlib import Path
from uuid import uuid4


HERE = Path(__file__).resolve().parent
if not (HERE / "qwen_bench.py").is_file():
    sys.path.insert(0, str(HERE.parents[1] / "bench"))

from qwen_bench import build_prompt


QA = (
    ("What is 18 + 24?", "42"),
    ("What is 12 times 12?", "144"),
    ("What is 91 divided by 7?", "13"),
    ("What is the remainder when 37 is divided by 10?", "7"),
    ("What does Python print for print([x*x for x in range(1, 4)])?", "[1, 4, 9]"),
    ("What is the capital city of France?", "Paris"),
    ("What is the capital city of Japan?", "Tokyo"),
    ("What is the capital city of Australia?", "Canberra"),
)
NEEDLE = "4417-ZETA"
WEATHER_TOOL = {"type": "function", "function": {
    "name": "get_weather",
    "description": "Get the current weather for a city.",
    "parameters": {
        "type": "object",
        "properties": {"city": {"type": "string", "description": "City name"}},
        "required": ["city"],
        "additionalProperties": False,
    },
}}


def correct_tool(message):
    calls = message.get("tool_calls")
    if not isinstance(calls, list) or len(calls) != 1:
        return False
    try:
        call = calls[0]
        function = call["function"]
        return (call["type"] == "function" and function["name"] == "get_weather"
                and json.loads(function["arguments"]) == {"city": "Paris"})
    except (KeyError, TypeError, ValueError):
        return False


def exact_answer(message, expected):
    content = message.get("content")
    return isinstance(content, str) and content.strip() == expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    base = args.url.rstrip("/")
    if not base.endswith("/v1"):
        base += "/v1"

    def check(label, prompt, matches, max_tokens=32, **options):
        payload = {
            "model": args.model,
            "messages": [{"role": "user", "content": prompt}],
            "max_tokens": max_tokens,
            "temperature": 0,
            "reasoning_effort": "off",
            "stream": False,
            **options,
        }
        try:
            request = urllib.request.Request(f"{base}/chat/completions", json.dumps(payload).encode(),
                                             {"Content-Type": "application/json"})
            with urllib.request.urlopen(request, timeout=120) as response:
                message = json.load(response)["choices"][0]["message"]
            if isinstance(message, dict) and matches(message):
                return True
            print(f"{label}: unexpected response {str(message)[:300]}", file=sys.stderr)
        except (OSError, HTTPException, IndexError, KeyError, TypeError, ValueError) as error:
            print(f"{label}: {error}", file=sys.stderr)
        return False

    tool = check("tool call", "Call get_weather to get the current weather in Paris. "
                 "Use only the city name, Paris, in the argument.",
                 correct_tool, max_tokens=128, tools=[WEATHER_TOOL])
    prompt = build_prompt(40000, f"The secret code is {NEEDLE}. Reference: {uuid4()}.")
    prompt += "\nReply with just the code. What is the secret code from the first line?"
    needle = check("needle", prompt, lambda message: exact_answer(message, NEEDLE))
    qa_correct = sum(
        check(f"QA {index}", f"Reply with only the answer, with no explanation. {question}",
              lambda message: exact_answer(message, expected))
        for index, (question, expected) in enumerate(QA, 1)
    )
    passed = tool and needle and qa_correct >= 7
    result = {"tool_call": tool, "needle": needle, "qa_correct": qa_correct,
              "qa_total": len(QA), "pass": passed}
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
