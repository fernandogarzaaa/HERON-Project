#!/usr/bin/env python3
"""Run cargo test binaries in parallel shards balanced by measured run times.

Every test binary that cargo test would run is built once, then each binary is
run exactly once, in exactly one shard. Shards run concurrently on the same
runner, so no test is skipped and no test runs twice. Doc-tests run after the
shards when the selection includes the library, as cargo test does.

Measured times live in test_times.json (seconds per binary). A binary with no
measured time gets the largest measured time, so an unknown binary is never
assumed cheap. If discovery is unexpected, fall back to plain cargo test with
the same selection.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
TIMES_FILE = HERE / "test_times.json"


def load_times() -> dict:
    try:
        data = json.loads(TIMES_FILE.read_text(encoding="utf-8"))
        return {k: float(v) for k, v in data.get("seconds", {}).items()}
    except (OSError, ValueError, AttributeError):
        return {}


def target_name(kind: list, name: str) -> str:
    if "lib" in kind:
        return "lib"
    if "bin" in kind:
        return "bin:" + name
    return name


def discover(cargo_args: list):
    cmd = ["cargo", "test", "--locked", "--no-run", "--message-format=json", *cargo_args]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        return None
    bins = []
    seen = set()
    for line in proc.stdout.splitlines():
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("reason") != "compiler-artifact" or not msg.get("executable"):
            continue
        if not msg.get("profile", {}).get("test"):
            continue
        exe = msg["executable"]
        if exe in seen:
            continue
        seen.add(exe)
        target = msg["target"]
        bins.append((target_name(target.get("kind", []), target["name"]), exe))
    return bins


def plan_shards(bins: list, times: dict, shards: int) -> list:
    default = max(times.values()) if times else 1.0
    ordered = sorted(bins, key=lambda b: (-times.get(b[0], default), b[0]))
    n = max(1, shards)
    buckets = [[] for _ in range(n)]
    loads = [0.0] * n
    for b in ordered:
        i = min(range(n), key=lambda k: (loads[k], k))
        buckets[i].append(b)
        loads[i] += times.get(b[0], default)
    return [b for b in buckets if b], loads


def plain(cargo_args: list) -> int:
    return subprocess.run(["cargo", "test", "--locked", *cargo_args]).returncode


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--shards", type=int, default=int(os.environ.get("HERON_TEST_SHARDS", "2")))
    ap.add_argument("--plan-only", action="store_true")
    ap.add_argument("cargo_args", nargs="*")
    args = ap.parse_args()
    cargo_args = [a for a in args.cargo_args if a != "--"]

    bins = discover(cargo_args)
    if not bins:
        print("run_shards: could not list test binaries; running plain cargo test", file=sys.stderr)
        return 0 if args.plan_only else plain(cargo_args)

    times = load_times()
    shards, loads = plan_shards(bins, times, args.shards)
    assigned = [[b[0] for b in s] for s in shards]
    print("run_shards: %d test binaries in %d shards; projected loads %s" % (
        len(bins), len(shards), json.dumps([round(x, 1) for x in loads[:len(shards)]])), flush=True)
    print("run_shards: assignment " + json.dumps(assigned), flush=True)
    if args.plan_only:
        return 0

    log_dir = Path(os.environ.get("RUNNER_TEMP", "/tmp")) / "heron-shards"
    log_dir.mkdir(parents=True, exist_ok=True)
    script = 'rc=0; for b in "$@"; do echo "== $b"; "$b" || rc=1; done; exit $rc'
    procs = []
    t0 = time.time()
    for i, shard in enumerate(shards):
        log = open(log_dir / ("shard%d.log" % i), "w", encoding="utf-8")
        p = subprocess.Popen(["bash", "-c", script, "shard", *[b[1] for b in shard]],
                             stdout=log, stderr=subprocess.STDOUT)
        procs.append((i, log, p))
    failed = []
    for i, log, p in procs:
        rc = p.wait()
        log.close()
        sys.stdout.write((log_dir / ("shard%d.log" % i)).read_text(encoding="utf-8", errors="replace"))
        if rc != 0:
            failed.append(i)
    print("run_shards: shards finished in %.1fs" % (time.time() - t0), flush=True)
    if failed:
        print("run_shards: shard(s) failed: %s" % failed, file=sys.stderr)
        return 1
    if not cargo_args:
        return subprocess.run(["cargo", "test", "--locked", "--doc"]).returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
