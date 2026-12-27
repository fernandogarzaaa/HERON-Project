#!/usr/bin/env python3
"""Baseline-vs-candidate regression diff for Heron eval summaries or structured eval runs.

A regression is an item that passed in the baseline and failed in the candidate.

    python3 -I eval/diff_eval.py baseline.json candidate.json
"""

import json
import sys


def items_of(doc):
    if "results" in doc:
        return {r["item_id"]: bool(r.get("passed")) for r in doc["results"]}
    if "tasks" in doc:
        out = {}
        for task in doc["tasks"]:
            tid = task.get("id", "task")
            for i, run in enumerate(task.get("runs", [])):
                out[f"{tid}#{i}"] = bool(run.get("pass"))
        return out
    raise SystemExit("file is neither an eval run nor a schema-1 summary")


def diff(baseline, candidate):
    regressions, improvements, unchanged = [], [], 0
    for item_id, base_passed in baseline.items():
        if item_id not in candidate:
            continue
        cand_passed = candidate[item_id]
        row = {"item_id": item_id, "baseline_passed": base_passed, "candidate_passed": cand_passed}
        if base_passed and not cand_passed:
            regressions.append(row)
        elif not base_passed and cand_passed:
            improvements.append(row)
        else:
            unchanged += 1
    return {"regressions": regressions, "improvements": improvements, "unchanged": unchanged}


def main(argv):
    if len(argv) != 3:
        print("usage: python3 -I eval/diff_eval.py baseline.json candidate.json", file=sys.stderr)
        return 2
    with open(argv[1], encoding="utf-8") as f:
        baseline = items_of(json.load(f))
    with open(argv[2], encoding="utf-8") as f:
        candidate = items_of(json.load(f))
    report = diff(baseline, candidate)
    print(json.dumps(report, indent=2))
    return 1 if report["regressions"] else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
