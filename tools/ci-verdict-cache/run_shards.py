#!/usr/bin/env python3
"""Run cargo test binaries in parallel shards balanced by measured run times.

Every test binary that cargo test would run is built once, then each binary is
run exactly once, in exactly one shard. Shards run concurrently on the same
runner using Python threads (portable across Linux, macOS, and Windows), so no
test is skipped and no test runs twice. Doc-tests run after the shards when the
selection includes the library, as cargo test does.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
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


def plan_shards(bins: list, times: dict, shards: int):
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


def _run_shard(idx: int, shard: list, test_args: list):
    out_parts = []
    rc = 0
    for name, exe in shard:
        out_parts.append(f"== {name} ({exe})\n")
        proc = subprocess.run([exe, *test_args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        out_parts.append(proc.stdout)
        if proc.returncode != 0:
            rc = proc.returncode
    return idx, rc, "".join(out_parts)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--shards", type=int, default=int(os.environ.get("HERON_TEST_SHARDS", "2")))
    ap.add_argument("--plan-only", action="store_true")
    ap.add_argument("cargo_args", nargs="*")
    args = ap.parse_args()
    raw = list(args.cargo_args)
    if "--" in raw:
        sep = raw.index("--")
        cargo_args = raw[:sep]
        test_args = raw[sep + 1:]
    else:
        cargo_args = raw
        test_args = []

    bins = discover(cargo_args)
    if not bins:
        print("run_shards: could not list test binaries; running plain cargo test", file=sys.stderr)
        return 0 if args.plan_only else plain(raw)

    times = load_times()
    shards, loads = plan_shards(bins, times, args.shards)
    assigned = [[b[0] for b in s] for s in shards]
    print("run_shards: %d test binaries in %d shards; projected loads %s" % (
        len(bins), len(shards), json.dumps([round(x, 1) for x in loads[:len(shards)]])), flush=True)
    print("run_shards: assignment " + json.dumps(assigned), flush=True)
    if args.plan_only:
        return 0

    t0 = time.time()
    failed = []
    with ThreadPoolExecutor(max_workers=len(shards)) as ex:
        futs = [ex.submit(_run_shard, i, shard, test_args) for i, shard in enumerate(shards)]
        for fut in futs:
            idx, rc, text = fut.result()
            sys.stdout.write(text)
            sys.stdout.flush()
            if rc != 0:
                failed.append(idx)
    print("run_shards: shards finished in %.1fs" % (time.time() - t0), flush=True)
    if failed:
        print("run_shards: shard(s) failed: %s" % failed, file=sys.stderr)
        return 1
    if not cargo_args and not test_args:
        return subprocess.run(["cargo", "test", "--locked", "--doc"]).returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
