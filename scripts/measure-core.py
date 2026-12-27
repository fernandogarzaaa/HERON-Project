#!/usr/bin/env python3
"""Launch an isolated native daemon from each lib test executable, in alternating order."""
import argparse
import csv
import json
import os
from pathlib import Path
import re
import select
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
TARGET = ROOT / "target"
TEST = "server::tests::launch::native_startup"


def snapshot(helper, pid):
    return json.loads(subprocess.check_output([helper, str(pid)]))


def readiness(child, start):
    pending = b""
    elapsed = None
    while time.perf_counter() - start < 90 and select.select([child.stdout], [], [], max(0, start + 90 - time.perf_counter()))[0]:
        block = os.read(child.stdout.fileno(), 4096)
        if not block:
            break
        pending += block
        ready = re.search(rb"CORE_READY (\d+) (\d+) (\d+) (\d+)\n", pending)
        if ready and elapsed is None:
            elapsed = time.perf_counter() - start
        if ready and b"CORE_IDLE\n" in pending:
            return {"spawn_ms": elapsed * 1000, **dict(zip(
                ("config_us", "build_us", "bind_us", "state_us"), map(int, ready.groups())
            ))}
    raise RuntimeError("No checked /api/state response. Run the targeted lib test to check the build.")


def network_delta(child):
    start = time.monotonic()
    result = subprocess.run(
        ["/usr/bin/nettop", "-n", "-P", "-p", str(child.pid), "-x", "-L", "38", "-s", "1",
         "-J", "bytes_in,bytes_out"],
        capture_output=True, text=True, check=True, timeout=75,
    )
    elapsed = time.monotonic() - start
    if child.poll() is not None:
        raise RuntimeError("The test server exited during network sampling")
    columns = None
    counters = []
    for row in csv.reader(result.stdout.splitlines()):
        if "bytes_in" in row:
            columns = row.index("bytes_in"), row.index("bytes_out")
        elif columns and len(row) > max(columns) and any(field.endswith(f".{child.pid}") for field in row[:2]):
            counters.append(tuple(int(row[i]) for i in columns))
    if len(counters) != 38 or elapsed < 35 or min(counters[2]) <= 0:
        raise RuntimeError("Missing network samples or no initial loopback traffic")
    window = counters[2:]
    if any(x > y for a, b in zip(window, window[1:]) for x, y in zip(a, b)):
        raise RuntimeError("The network counters reset")
    return {
        "intervals": len(window) - 1,
        "bytes_in": window[-1][0] - window[0][0],
        "bytes_out": window[-1][1] - window[0][1],
    }


def trial(exe, root, mode, helper, idle, network=False):
    env = {
        "PATH": "/usr/bin:/bin",
        "HOME": str(root),
        "TMPDIR": str(root) + "/",
        "HERON_HOME": str(root / "data"),
        "HERON_TEST_ISOLATION": "1",
        "HERON_MEASURE_CORE": mode,
    }
    start = time.perf_counter()
    with subprocess.Popen([exe, "--exact", TEST, "--nocapture", "--test-threads=1"],
                          env=env, cwd=root, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        try:
            info = readiness(child, start)
            if helper:
                info["startup"] = snapshot(helper, child.pid)
            if network:
                info["network"] = network_delta(child)
            if idle:
                time.sleep(3)
                before = snapshot(helper, child.pid)
                time.sleep(idle)
                after = snapshot(helper, child.pid)
                delta = {k: after[k] - before[k] for k in before}
                wall = delta["time_ns"]
                if wall <= 0 or not 0 <= delta["cpu_ns"] <= wall * (os.cpu_count() or 1):
                    raise RuntimeError("Clock or CPU counter reset")
                info["idle"] = {
                    "seconds": wall / 1e9,
                    "cpu_percent": 100 * delta["cpu_ns"] / wall,
                    "mw": 1000 * delta["energy_nj"] / wall if after["energy_nj"] > 0 else None,
                    "interrupt_wakes": delta["interrupt_wakes"],
                    "package_wakes": delta["package_wakes"],
                    "writes": delta["writes"],
                    "read_bytes": delta["read_bytes"],
                    "write_bytes": delta["write_bytes"],
                    "footprint": after["footprint"],
                    "resident": after["resident"],
                }
            out = child.communicate(b"stop\n", timeout=30)[0]
            if child.returncode or b"1 passed; 0 failed" not in out:
                raise RuntimeError("Child did not pass the state and background checks")
            return info
        finally:
            if child.poll() is None:
                child.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executables", type=Path, nargs="+")
    parser.add_argument("--rounds", type=int, default=9)
    sample = parser.add_mutually_exclusive_group()
    sample.add_argument("--network", action="store_true", help="35 one-second intervals per mode with nettop on Mac")
    sample.add_argument("--idle", type=int, default=0, help="seconds each for active and paused on Mac")
    args = parser.parse_args()
    if os.environ.get("HERON_TEST_ISOLATION") != "1" or args.rounds < 1 or args.idle < 0:
        parser.error("Set HERON_TEST_ISOLATION=1. Use positive rounds and nonnegative idle seconds.")
    if (args.idle or args.network) and sys.platform != "darwin":
        parser.error("Idle process counters require macOS")
    files = [p.resolve(strict=True) for p in args.executables]
    if not all(TARGET in p.parents and p.is_file() for p in files):
        parser.error("Use lib test executables in this checkout's target directory")
    with tempfile.TemporaryDirectory(dir=TARGET) as work:
        helper = None
        if sys.platform == "darwin":
            helper = Path(work) / "usage"
            subprocess.run(["cc", "-Wall", "-Werror", ROOT / "scripts/core-usage.c", "-o", helper], check=True)
        for i in range(args.rounds):
            modes = ("first", "restart", "paused") if args.idle or args.network else ("first", "restart")
            indices = range(len(files))
            for j in (reversed(indices) if i % 2 else indices):
                with tempfile.TemporaryDirectory(prefix="core-bench-", dir=work) as folder:
                    root = Path(folder)
                    for mode in modes:
                        if mode == "paused":
                            root = root / "core-bench-paused"
                        (root / "data").mkdir(parents=True, exist_ok=True)
                        run = trial(files[j], root, mode, helper,
                                    0 if mode == "first" else args.idle, args.network and mode != "first")
                        print(json.dumps(dict(executable=j, round=i + 1, mode=mode, **run)), flush=True)


if __name__ == "__main__":
    main()
