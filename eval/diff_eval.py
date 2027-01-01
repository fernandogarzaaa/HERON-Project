#!/usr/bin/env python3
"""Baseline-vs-candidate regression diff for Heron eval summaries or structured eval runs.

A regression is an item that passed in the baseline and failed in the candidate.

    python3 -I eval/diff_eval.py [--strict] baseline.json candidate.json

Exit 1 on a regression, 2 when an item has no verdict or, with --strict, when the candidate lacks one.
"""

import json
import sys


def items_of(doc):
    out = {}

    def rows(container, key):
        entries = container.get(key)
        if not isinstance(entries, list) or not all(isinstance(row, dict) for row in entries):
            raise SystemExit(f"{key} must be an array of objects")
        return entries

    def add(item_id, passed, error):
        if not isinstance(item_id, str) or not item_id.strip() or "[REDACTED]" in item_id or item_id in out:
            raise SystemExit("each eval item needs a unique, nonempty ID")
        if not isinstance(passed, bool):
            raise SystemExit("each eval verdict must be true or false")
        if error is not None and not isinstance(error, str):
            raise SystemExit("an eval error must be text or null")
        out[item_id] = None if error else passed

    if not isinstance(doc, dict):
        raise SystemExit("an eval document must be an object")
    if "results" in doc:
        for result in rows(doc, "results"):
            add(result.get("item_id"), result.get("passed"), result.get("error"))
    elif "tasks" in doc:
        for task in rows(doc, "tasks"):
            tid = task.get("id")
            if not isinstance(tid, str) or not tid.strip():
                raise SystemExit("each summary task needs a nonempty ID")
            for i, run in enumerate(rows(task, "runs")):
                number = run.get("run", i + 1)
                if type(number) is not int or number < 1:
                    raise SystemExit("each run number must be a positive integer")
                add(f"{tid}#{number - 1}", run.get("pass"), run.get("error"))
    else:
        raise SystemExit("file is neither an eval run nor a schema-1 summary")
    return out


def diff(baseline, candidate):
    regressions, improvements, unchanged = [], [], 0
    baseline_only, unscored = [], []
    candidate_only = [key for key in candidate if key not in baseline]
    for item_id, base_passed in baseline.items():
        if item_id not in candidate:
            baseline_only.append(item_id)
            continue
        cand_passed = candidate[item_id]
        if base_passed is None or cand_passed is None:
            unscored.append(item_id)
            continue
        row = {"item_id": item_id, "baseline_passed": base_passed, "candidate_passed": cand_passed}
        if base_passed and not cand_passed:
            regressions.append(row)
        elif not base_passed and cand_passed:
            improvements.append(row)
        else:
            unchanged += 1
    if not (regressions or improvements or unchanged):
        raise SystemExit("no shared eval items have a verdict in both runs")
    return {
        "regressions": regressions,
        "improvements": improvements,
        "unchanged": unchanged,
        "baseline_only": baseline_only,
        "candidate_only": candidate_only,
        "unscored": unscored,
    }


def main(argv):
    strict = "--strict" in argv
    argv = [arg for arg in argv if arg != "--strict"]
    if len(argv) != 3:
        print("usage: python3 -I eval/diff_eval.py [--strict] baseline.json candidate.json", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as f:
            baseline = items_of(json.load(f))
        with open(argv[2], encoding="utf-8") as f:
            candidate = items_of(json.load(f))
    except (OSError, ValueError):
        raise SystemExit("could not read both eval JSON files") from None
    report = diff(baseline, candidate)
    print(json.dumps(report, indent=2))
    if report["regressions"]:
        return 1
    return 2 if report["unscored"] or (strict and report["baseline_only"]) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
