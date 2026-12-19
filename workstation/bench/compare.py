"""Compare qwen_bench.py results from runs at 65,536 context tokens or higher."""

import argparse
import json
from decimal import Decimal
from pathlib import Path


VERDICT_METRICS = ("decode_tps_median", "prompt_tps")
METRICS = (
    ("decode_tps_median", "decode tok/s (median)"),
    ("prompt_tps", "8K prompt tok/s"),
    ("parallel2_tps_total", "parallel 2 tok/s (total)"),
    ("prefix_cold_ttft_s", "prefix cold TTFT (s)"),
    ("prefix_reuse_ttft_s", "prefix reuse TTFT (s)"),
)


def percent_change(base, candidate):
    base = Decimal(str(base))
    candidate = Decimal(str(candidate))
    return (candidate - base) * 100 / base


def verdict(base: dict, cand: dict) -> str:
    changes = [percent_change(base[key], cand[key]) for key in VERDICT_METRICS]
    if max(changes) >= 10:
        return "mixed" if min(changes) < -10 else "improvement"
    return "regression" if min(changes) < -10 else "no improvement"


def table_row(cells):
    return "| " + " | ".join(cells) + " |"


def comparison_table(base, candidates):
    def measurement(value):
        return "—" if value is None else f"{value:.2f}"

    headings = ["Metric", base["label"]]
    for candidate in candidates:
        headings.extend([candidate["label"], "% vs baseline (+ TTFT = slower)"])
    rows = [table_row(headings), table_row(["---"] + ["---:"] * (len(headings) - 1))]
    for key, label in METRICS:
        baseline_value = base[key]
        cells = [label, measurement(baseline_value)]
        for candidate in candidates:
            value = candidate[key]
            change = "—"
            if baseline_value and value is not None:
                change = f"{percent_change(baseline_value, value):+.1f}%"
            cells.extend([measurement(value), change])
        rows.append(table_row(cells))
    return "\n".join(rows)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidates", type=Path, nargs="+", metavar="candidate")
    args = parser.parse_args(argv)

    results = []
    for path in [args.baseline, *args.candidates]:
        try:
            result = json.loads(path.read_text(encoding="utf-8"), parse_float=Decimal)
            if result["errors"]:
                raise ValueError(f"benchmark reported errors: {', '.join(result['errors'])}")
            if not isinstance(result["label"], str) or not result["label"].strip():
                raise ValueError("label must be a nonempty string")
            for key, _ in METRICS:
                value = result[key]
                if key == "parallel2_tps_total" and value is None:
                    continue
                if type(value) not in (int, Decimal) or not Decimal(value).is_finite():
                    raise ValueError(f"{key} must be a finite number")
                if key in VERDICT_METRICS and value <= 0:
                    raise ValueError(f"{key} must be positive")
        except (OSError, KeyError, TypeError, ValueError) as error:
            parser.error(f"{path}: {error}")
        results.append(result)

    base, *candidates = results
    print(comparison_table(base, candidates))
    print()
    for candidate in candidates:
        print(f"- {candidate['label']}: {verdict(base, candidate)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
