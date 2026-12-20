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
VARIANT_STOP_SECONDS = 120
PRODUCTION_RECOVERY_SECONDS = 300
START_BACKOFF = (5, 10, 20, 40)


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


def recovery_command(deadline, *args, timeout=5, capture=False):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        return None
    try:
        return systemctl(*args, timeout=min(timeout, remaining), capture=capture)
    except (OSError, subprocess.SubprocessError) as error:
        print(f"Recovery command failed: {error}", flush=True)
        return None


def cgroup_empty(cgroup):
    if not cgroup:
        return True
    events = Path("/sys/fs/cgroup") / cgroup.lstrip("/") / "cgroup.events"
    try:
        return "populated 0" in events.read_text().splitlines()
    except FileNotFoundError:
        return not events.parent.exists()
    except OSError as error:
        print(f"Could not verify variant cgroup {cgroup}: {error}", flush=True)
        return False


def stop_variant():
    deadline = time.monotonic() + VARIANT_STOP_SECONDS
    cgroup = ""

    def stopped():
        nonlocal cgroup
        result = recovery_command(deadline, "show", "-p", "LoadState", "-p", "ActiveState",
                                  "-p", "ControlGroup", VARIANT, capture=True)
        if result is None:
            return False
        state = dict(line.split("=", 1) for line in result.stdout.splitlines() if "=" in line)
        # systemd can clear ControlGroup while the previously reported path still exists.
        cgroup = state.get("ControlGroup") or cgroup
        return state.get("LoadState") == "not-found" or (
            state.get("ActiveState") == "inactive" and "ControlGroup" in state and cgroup_empty(cgroup)
        )

    if stopped():
        return True
    recovery_command(deadline, "stop", VARIANT, timeout=70)
    next_kill = time.monotonic()
    while not stopped():
        now = time.monotonic()
        if now >= deadline:
            return False
        if now >= next_kill:
            print(f"Variant shutdown is unconfirmed. Sending SIGKILL to {VARIANT}.", flush=True)
            recovery_command(deadline, "kill", "--kill-whom=all", "--signal=KILL", VARIANT)
            recovery_command(deadline, "stop", "--no-block", VARIANT)
            next_kill = time.monotonic() + 5
        time.sleep(min(1, max(0, deadline - time.monotonic())))
    return True


def production_health(start):
    deadline = time.monotonic() + PRODUCTION_RECOVERY_SECONDS
    next_start = time.monotonic()
    backoff = iter((*START_BACKOFF, float("inf")))
    while time.monotonic() < deadline:
        result = recovery_command(deadline, "show", "-p", "ActiveState", "--value", PRODUCTION,
                                  capture=True)
        state = result.stdout.strip() if result is not None else ""
        if state in ("active", "reloading", "refreshing"):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            try:
                with urllib.request.urlopen("http://127.0.0.1:8080/health", timeout=min(2, remaining)) as response:
                    health = json.load(response)
                if health.get("loaded") is True and recovery_command(deadline, "is-active", "--quiet", PRODUCTION):
                    return health
            except (OSError, HTTPException, ValueError):
                pass
        elif start and state and state != "activating" and time.monotonic() >= next_start:
            recovery_command(deadline, "start", "--no-block", PRODUCTION, timeout=10)
            next_start = time.monotonic() + next(backoff)
        time.sleep(min(1, max(0, deadline - time.monotonic())))
    raise RuntimeError(f"Production did not report loaded within {PRODUCTION_RECOVERY_SECONDS} seconds.")


def restore(out):
    recovery = "failed"
    try:
        if (out / "variant-launch").exists() and not stop_variant():
            recovery = "gpu_contention_risk"
            print(f"Could not confirm shutdown of {VARIANT}. Attempting production recovery as a last resort. "
                  f"Inspect the variant unit, cgroup and GPU processes before running another variant.", flush=True)
        start = (out / "production-stop").exists()
        if start:
            print("Restoring strata.service.", flush=True)
        health = production_health(start)
        (out / "production-health.json").write_text(json.dumps(health) + "\n")
        if recovery != "gpu_contention_risk":
            recovery = "healthy"
    finally:
        status = out / "recovery-status.tmp"
        status.write_text(f"{recovery}\n")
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
