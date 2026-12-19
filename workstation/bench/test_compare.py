import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from compare import main, verdict


class CompareTests(unittest.TestCase):
    def setUp(self):
        self.baseline = {
            "label": "baseline",
            "decode_tps_median": 50,
            "prompt_tps": 500,
            "parallel2_tps_total": 75,
            "prefix_cold_ttft_s": 4,
            "prefix_reuse_ttft_s": 0.5,
            "errors": [],
        }

    def test_verdicts(self):
        for decode, prompt, expected in [
            (60, 500, "improvement"),
            (52.5, 475, "no improvement"),
            (65, 300, "mixed"),
            (40, 525, "regression"),
        ]:
            with self.subTest(decode=decode, prompt=prompt):
                candidate = {"decode_tps_median": decode, "prompt_tps": prompt}
                self.assertEqual(verdict(self.baseline, candidate), expected)

    def test_verdict_boundaries(self):
        base = {"decode_tps_median": 37.4, "prompt_tps": 707.8}
        for decode, prompt, expected in [
            (41.14, 637.02, "improvement"),
            (33.66, 778.58, "improvement"),
            (41.139, 637.02, "no improvement"),
            (33.659, 778.58, "mixed"),
        ]:
            with self.subTest(decode=decode, prompt=prompt):
                candidate = {"decode_tps_median": decode, "prompt_tps": prompt}
                self.assertEqual(verdict(base, candidate), expected)

    def test_cli_table_and_verdicts(self):
        faster = dict(self.baseline, label="faster", decode_tps_median=60)
        partial = dict(self.baseline, label="partial", parallel2_tps_total=None,
                       prefix_reuse_ttft_s=1)
        output = io.StringIO()
        with tempfile.TemporaryDirectory() as directory, redirect_stdout(output):
            paths = []
            for result in (self.baseline, faster, partial):
                path = Path(directory) / (result["label"] + ".json")
                path.write_text(json.dumps(result), encoding="utf-8")
                paths.append(str(path))
            self.assertEqual(main(paths), 0)

        lines = output.getvalue().splitlines()
        self.assertTrue(any(line.startswith("| decode tok/s (median)") for line in lines))
        self.assertIn("+ TTFT = slower", lines[0])
        self.assertIn("| parallel 2 tok/s (total) | 75.00 | 75.00 | +0.0% | — | — |", lines)
        self.assertIn("| prefix reuse TTFT (s) | 0.50 | 0.50 | +0.0% | 1.00 | +100.0% |", lines)
        self.assertIn("- faster: improvement", lines)
        self.assertIn("- partial: no improvement", lines)


if __name__ == "__main__":
    unittest.main()
