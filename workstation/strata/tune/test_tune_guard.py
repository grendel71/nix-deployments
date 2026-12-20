import contextlib
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import tune_guard


READ_TEXT = Path.read_text


class FakeSystem:
    cgroup = "/system.slice/strata-tune.service"

    def __init__(self, *, variant_stop=None, kill_results=(), start_results=()):
        self.now = 0
        self.variant_stop = variant_stop
        self.variant_state = "active" if variant_stop else "inactive"
        self.populated = bool(variant_stop)
        self.collection_time = None
        self.kill_results = iter(kill_results)
        self.kills = []
        self.start_results = iter(start_results)
        self.starts = []
        self.production_ready = float("inf")

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds

    def production_state(self):
        if self.now >= self.production_ready:
            return "active"
        return "activating" if self.production_ready < float("inf") else "inactive"

    def systemctl(self, action, *args, timeout=10, capture=False):
        unit = args[-1]
        variant = unit == tune_guard.VARIANT
        if self.collection_time is not None and self.now >= self.collection_time:
            self.variant_state = "inactive"
            self.populated = False
            self.variant_stop = None
        if action == "show":
            props = {
                "LoadState": "loaded" if self.variant_stop else "not-found",
                "ActiveState": self.variant_state if variant else self.production_state(),
                "ControlGroup": self.cgroup if self.variant_state == "active" else "",
            }
            keys = [args[i + 1] for i, arg in enumerate(args) if arg == "-p"]
            lines = [props[key] if "--value" in args else f"{key}={props[key]}" for key in keys]
            return SimpleNamespace(stdout="\n".join(lines) + "\n")
        if action == "stop" and variant:
            if self.variant_stop == "timeout" and "--no-block" not in args:
                self.sleep(timeout)
                raise subprocess.TimeoutExpired([action, *args], timeout)
            if self.variant_stop == "inactive":
                self.variant_state = "inactive"
            return
        if action == "kill" and variant:
            if "--signal=KILL" not in args and "--signal=SIGKILL" not in args:
                raise AssertionError(args)
            self.kills.append(self.now)
            result = next(self.kill_results, "rejected")
            if result == "rejected":
                raise subprocess.CalledProcessError(1, [action, *args])
            if result == "collected_during_kill":
                self.collection_time = self.now + 1
                raise subprocess.CalledProcessError(1, [action, *args])
            if result == "emptied":
                self.populated = False
            return
        if action == "start" and unit == tune_guard.PRODUCTION:
            self.starts.append((self.now, self.populated))
            result = next(self.start_results, "accepted")
            if result == "rejected":
                raise subprocess.CalledProcessError(1, [action, *args])
            self.production_ready = self.now + (60 if result == "timed_out" else 2)
            if result == "timed_out":
                self.sleep(timeout)
                raise subprocess.TimeoutExpired([action, *args], timeout)
            return
        if action == "is-active" and unit == tune_guard.PRODUCTION:
            if self.production_state() != "active":
                raise subprocess.CalledProcessError(3, [action, *args])
            return SimpleNamespace(stdout=None)
        raise AssertionError((action, args))

    def urlopen(self, url, timeout):
        return io.StringIO(json.dumps({"loaded": self.production_state() == "active"}))

    def read_text(self, path, *args, **kwargs):
        if path == Path(f"/sys/fs/cgroup{self.cgroup}/cgroup.events"):
            return f"populated {int(self.populated)}\nfrozen 0\n"
        return READ_TEXT(path, *args, **kwargs)


class RecoveryTests(unittest.TestCase):
    def recover(self, fake, *, expect_failure=False):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            (out / "production-stop").touch()
            if fake.variant_stop:
                (out / "variant-launch").touch()
            with patch.object(tune_guard, "systemctl", fake.systemctl), \
                    patch.object(tune_guard, "time", fake), \
                    patch.object(tune_guard.urllib.request, "urlopen", fake.urlopen), \
                    patch.object(Path, "read_text", autospec=True, side_effect=fake.read_text), \
                    contextlib.redirect_stdout(io.StringIO()):
                if expect_failure:
                    with self.assertRaises(RuntimeError):
                        tune_guard.restore(out)
                else:
                    tune_guard.restore(out)
            return (out / "recovery-status").read_text().strip()

    def test_waits_for_still_populated_inactive_variant(self):
        fake = FakeSystem(variant_stop="inactive", kill_results=("rejected", "emptied"))
        status = self.recover(fake)
        self.assertEqual(len(fake.kills), 2)
        self.assertEqual([populated for _, populated in fake.starts], [False])
        self.assertEqual(status, "healthy")

    def test_accepts_unit_disappearing_during_failed_escalation(self):
        fake = FakeSystem(variant_stop="timeout", kill_results=("collected_during_kill",))
        status = self.recover(fake)
        self.assertEqual(len(fake.kills), 1)
        self.assertGreaterEqual(fake.starts[0][0], fake.collection_time)
        self.assertEqual([populated for _, populated in fake.starts], [False])
        self.assertEqual(status, "healthy")

    def test_uses_last_resort_only_after_bounded_shutdown_attempts(self):
        fake = FakeSystem(variant_stop="timeout")
        status = self.recover(fake)
        self.assertEqual(status, "gpu_contention_risk")
        self.assertGreaterEqual(len(fake.kills), 2)
        self.assertEqual([populated for _, populated in fake.starts], [True])
        self.assertGreater(fake.starts[0][0], fake.kills[-1])
        self.assertLessEqual(fake.now, 125)

    def test_retries_rejected_production_start(self):
        fake = FakeSystem(start_results=("rejected", "accepted"))
        status = self.recover(fake)
        self.assertEqual(len(fake.starts), 2)
        self.assertGreater(fake.starts[1][0], fake.starts[0][0])
        self.assertEqual(status, "healthy")

    def test_waits_for_accepted_job_after_command_timeout(self):
        fake = FakeSystem(start_results=("timed_out",))
        status = self.recover(fake)
        self.assertEqual(len(fake.starts), 1)
        self.assertEqual(status, "healthy")

    def test_bounds_persistent_production_start_rejections(self):
        fake = FakeSystem(start_results=("rejected",) * 10)
        status = self.recover(fake, expect_failure=True)
        self.assertEqual(len(fake.starts), 5)
        self.assertGreater(fake.starts[-1][0], fake.starts[1][0])
        self.assertLessEqual(fake.now, 300)
        self.assertEqual(status, "failed")
