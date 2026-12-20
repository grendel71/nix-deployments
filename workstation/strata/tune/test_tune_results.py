import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


HERE = Path(__file__).resolve().parent


class TuneResultsTests(unittest.TestCase):
    def test_metrics_and_cumulative_swap_out(self):
        for final_pswpout, parallel_tps, expected_status, expected_metrics in (
            (84, 70, 0, "50.000 550.000 70.000 10.000 0.100 pass"),
            (84, None, 0, "50.000 550.000 NA 10.000 0.100 pass"),
            (85, 70, 1, "NA NA NA NA NA invalid"),
        ):
            with self.subTest(final_pswpout=final_pswpout, parallel_tps=parallel_tps), \
                    tempfile.TemporaryDirectory() as directory:
                out = Path(directory)
                (out / "swap.tsv").write_text(
                    "phase\tused_KiB\tpswpout\nbefore_stop\t0\t84\nafter_load\t0\t84\n"
                    f"after_checks\t0\t{final_pswpout}\n"
                )
                (out / "free.txt").write_text("total used free\nMem: 31 15 4\n")
                (out / "bench.raw.json").write_text(json.dumps({
                    "errors": [], "decode_tps_median": 50, "prompt_tps": 550,
                    "parallel2_tps_total": parallel_tps,
                    "prefix_cold_ttft_s": 10, "prefix_reuse_ttft_s": 0.1,
                }))
                run = subprocess.run(
                    [sys.executable, str(HERE / "tune_results.py"), directory, "smoke", "0", "0", "1"],
                    capture_output=True, text=True, timeout=5,
                )
                self.assertEqual(run.returncode, expected_status, run.stderr)
                self.assertEqual(run.stdout.strip(), f"smoke {expected_metrics} 15 0.000")
                final = json.loads((out / "bench.json").read_text())
                self.assertEqual(final["valid"], expected_status == 0)
                self.assertEqual(bool(final["errors"]), expected_status != 0)
                self.assertEqual(final["swap"], {
                    "pswpout_before": 84, "pswpout_after": final_pswpout, "grew": expected_status != 0,
                })
