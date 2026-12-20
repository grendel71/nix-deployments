"""Own the variant lifecycle independently of the tuning runner."""

import ctypes
import json
import os
import select
import signal
import subprocess
import sys
import time
import urllib.request
from http.client import HTTPException
from pathlib import Path


VARIANT = "strata-tune.service"
PRODUCTION = "strata.service"
MAX_RUN_SECONDS = 45 * 60


def command(*args, timeout=10, capture=False):
    return subprocess.run(args, timeout=timeout, check=True, text=True, capture_output=capture)


def systemctl(*args, timeout=10, capture=False):
    return command("systemctl", *args, timeout=timeout, capture=capture)


def start_variant(out):
    command(
        "systemd-run", "--unit=strata-tune", "--collect", "--service-type=exec",
        "-p", "LimitMEMLOCK=infinity", "-p", "TimeoutStopSec=60",
        "-p", "WorkingDirectory=/var/lib/strata/src/terminal",
        "-p", f"StandardOutput=append:{out / 'server.log'}", "-p", "StandardError=inherit",
        "-E", "LD_LIBRARY_PATH=/run/opengl-driver/lib", "-E", "TMPDIR=/var/lib/strata/tmp",
        "-E", "XDG_CACHE_HOME=/var/lib/strata/cache", "-E", "PYTHONUNBUFFERED=1",
        "-E", "PYTHONDONTWRITEBYTECODE=1",
        sys.executable, "serve/server.py", "--engine", "strata", "--config", str(out / "config.json"),
        "--host", "127.0.0.1", "--port", "8090",
    )


def watch(out, runner, mode):
    with os.fdopen(os.pidfd_open(runner), "rb") as pid:
        poll = select.poll()
        poll.register(pid, select.POLLIN)

        def recovery_requested():
            return bool(poll.poll(0)) or (out / "recovery-requested").exists()

        deadline = time.monotonic() + MAX_RUN_SECONDS
        command("systemd-notify", "--ready", timeout=5)
        (out / "guard-ready").touch()
        if recovery_requested():
            return
        if command("ss", "-H", "-ltn", "sport = :8090", capture=True).stdout:
            raise RuntimeError("Port 8090 became occupied before the production stop.")
        if recovery_requested():
            return
        (out / "production-stop").touch()
        systemctl("stop", PRODUCTION, timeout=70)
        if recovery_requested():
            return
        if mode == "cold":
            command("sync", timeout=30)
            if recovery_requested():
                return
            Path("/proc/sys/vm/drop_caches").write_text("3\n")

        started = time.monotonic()
        (out / "variant-launch").touch()
        start_variant(out)
        (out / "variant-started").write_text(f"{started}\n")

        while not recovery_requested():
            if time.monotonic() >= deadline:
                print("Tuning deadline reached. Requesting runner shutdown.", flush=True)
                try:
                    signal.pidfd_send_signal(pid.fileno(), signal.SIGTERM)
                except ProcessLookupError:
                    pass
                return
            poll.poll(1000)


def stop_variant():
    try:
        systemctl("stop", VARIANT, timeout=70)
        return
    except (OSError, subprocess.SubprocessError) as error:
        state = systemctl("show", "-p", "LoadState", "--value", VARIANT, capture=True).stdout.strip()
        if state == "not-found":
            return
        print(f"Variant stop failed: {error}. Sending SIGKILL to its cgroup.", flush=True)
    systemctl("kill", "--kill-whom=all", "--signal=SIGKILL", VARIANT)
    systemctl("stop", VARIANT)


def production_health():
    deadline = time.monotonic() + 300
    while (remaining := deadline - time.monotonic()) > 0:
        try:
            with urllib.request.urlopen("http://127.0.0.1:8080/health", timeout=min(2, remaining)) as response:
                health = json.load(response)
            if health.get("loaded") is True:
                systemctl("is-active", "--quiet", PRODUCTION, timeout=5)
                return health
        except (OSError, HTTPException, ValueError, subprocess.SubprocessError):
            pass
        time.sleep(1)
    raise RuntimeError("Production did not report loaded within 300 seconds.")


def restore(out):
    success = False
    variant_stopped = True
    try:
        if (out / "variant-launch").exists():
            try:
                stop_variant()
            except (OSError, subprocess.SubprocessError) as error:
                print(f"Variant shutdown could not be confirmed: {error}", flush=True)
                variant_stopped = False
        if (out / "production-stop").exists():
            print("Restoring strata.service.", flush=True)
            try:
                systemctl("start", PRODUCTION, timeout=20)
            except (OSError, subprocess.SubprocessError) as error:
                print(f"Production start command: {error}", flush=True)
        health = production_health()
        (out / "production-health.json").write_text(json.dumps(health) + "\n")
        success = variant_stopped
    finally:
        status = out / "recovery-status.tmp"
        status.write_text("healthy\n" if success else "failed\n")
        status.rename(out / "recovery-status")


def run_client(runner, args):
    # Keep a stopped client from surviving an abrupt loss of its parent shell.
    libc = ctypes.CDLL(None, use_errno=True)
    pr_set_pdeathsig = 1
    if libc.prctl(pr_set_pdeathsig, signal.SIGKILL, 0, 0, 0) != 0:
        raise OSError(ctypes.get_errno(), "prctl(PR_SET_PDEATHSIG)")
    if os.getppid() != runner:
        raise SystemExit("Tuning runner exited before the client could start.")
    os.execv(sys.executable, [sys.executable, "-B", *args])


if __name__ == "__main__":
    action, directory, *args = sys.argv[1:]
    if action == "watch":
        watch(Path(directory), int(args[0]), args[1])
    elif action == "restore":
        restore(Path(directory))
    elif action == "client":
        run_client(int(directory), args)
    else:
        raise SystemExit(f"Unknown action: {action}")
