#!/usr/bin/env python3
"""Compare two release test binaries using HERON's deterministic memory benchmark."""
import argparse
import json
from pathlib import Path
import re
import statistics
import subprocess


def measure(binary):
    run = subprocess.run(
        [str(binary), "memory::tests::bench_embed_cache", "--exact", "--ignored", "--nocapture"],
        capture_output=True, text=True, timeout=120,
    )
    output = run.stdout + run.stderr
    if run.returncode or "1 passed; 0 failed" not in output:
        raise RuntimeError(output)
    metrics = {}
    for name, raw in re.findall(r"HERON_BENCH n=2000 (\w+)=\[([^]]+)\]", output):
        samples = []
        for item in raw.split(", "):
            match = re.fullmatch(r"([\d.]+)(ns|µs|ms|s)", item)
            if not match:
                raise ValueError(f"Unknown duration: {item}")
            samples.append(float(match[1]) * {"ns": 0.000001, "µs": 0.001, "ms": 1, "s": 1000}[match[2]])
        if len(samples) != 5:
            raise ValueError(f"Expected five {name} samples")
        metrics[name] = samples
    expected = {"vectors_cold", "vectors_warm", "search_cold", "search_warm", "hash_cold", "hash_warm"}
    if metrics.keys() != expected:
        raise ValueError(f"Missing benchmark output: {metrics.keys()}")
    return {"metrics_ms": metrics, "output": output}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    report = {"baseline": str(args.baseline.resolve()), "candidate": str(args.candidate.resolve()), "runs": []}
    args.out.parent.mkdir(parents=True, exist_ok=True)
    for _ in range(5):
        for label, binary in [("baseline", args.baseline), ("candidate", args.candidate)]:
            report["runs"].append({"side": label, **measure(binary.resolve())})
            args.out.write_text(json.dumps(report, indent=2) + "\n")
    summary = {}
    for name in report["runs"][0]["metrics_ms"]:
        row = {}
        for label in ["baseline", "candidate"]:
            medians = [statistics.median(run["metrics_ms"][name]) for run in report["runs"] if run["side"] == label]
            row[label] = {"median_ms": statistics.median(medians), "range_ms": [min(medians), max(medians)]}
        row["ratio"] = row["baseline"]["median_ms"] / row["candidate"]["median_ms"]
        summary[name] = row
    report["summary"] = summary
    args.out.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
