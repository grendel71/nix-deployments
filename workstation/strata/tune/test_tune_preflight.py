import os
import shlex
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


HERE = Path(__file__).resolve().parent


class TunePreflightTests(unittest.TestCase):
    def test_runner_preflights_corpus_before_arming_guard(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            bin_dir = base / "bin"
            bin_dir.mkdir()
            shell = (HERE / "tune.sh").read_text()
            for setting, value in (("root=/var/lib/strata/tune", base / "attempts"),
                                   ("terminal=/var/lib/strata/src/terminal", base / "terminal")):
                shell = shell.replace(setting, f"{setting.split('=')[0]}={shlex.quote(str(value))}")
            runner = bin_dir / "tune.sh"
            runner.write_text(shell)
            for name in ("make_variant.py", "quality_gate.py", "tune_guard.py", "tune_results.py"):
                (bin_dir / name).symlink_to(HERE / name)
            (bin_dir / "qwen_bench.py").symlink_to(HERE.parents[1] / "bench" / "qwen_bench.py")
            (base / "terminal" / "serve").mkdir(parents=True)
            (base / "terminal" / "serve" / "server.py").touch()
            config = base / "config.json"
            config.write_text("{}\n")
            exec_start = shlex.quote(f"argv[]={sys.executable} server.py --config {config} --host 0.0.0.0")
            guard_marker = base / "guard-invoked"
            for name, script in {
                "ss": "exit 0\n",
                "systemctl": f'''case "$*" in
    "show -p LoadState --value "*) echo not-found ;;
    "show -p ExecStart --value strata.service") echo {exec_start} ;;
    *) exit 99 ;;
esac
''',
                "systemd-run": f"touch {shlex.quote(str(guard_marker))}\nexit 99\n",
            }.items():
                command = bin_dir / name
                command.write_text("#!/bin/sh\n" + script)
                command.chmod(0o755)
            env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}", TUNE_HOLD="0")
            corpus = base / "corpus"
            for text, message in ((None, "is not a directory"), ("too short", "32768"), ("text " * 7000, None)):
                with self.subTest(corpus=message or "valid"):
                    if text is not None:
                        corpus.mkdir(exist_ok=True)
                        (corpus / "prompt.txt").write_text(text)
                    run = subprocess.run(
                        ["bash", str(runner), "test", "{}", "warm", "--", f"--prompt-source={corpus}"],
                        env=env, capture_output=True, text=True, timeout=5,
                    )
                    if message is not None:
                        self.assertNotEqual(run.returncode, 0)
                        self.assertIn(message, run.stderr)
                        self.assertFalse(guard_marker.exists())
                    else:
                        self.assertEqual(run.returncode, 99, run.stderr)
                        self.assertTrue(guard_marker.exists())
