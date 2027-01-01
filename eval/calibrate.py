#!/usr/bin/env python3
"""Judge calibration against golden human labels.

Reads a JSON array (or {"items": [...]}) of objects with human/expected and judge verdicts.
Prints agreement, precision, recall, true-negative rate and Cohen's kappa.

    python3 -I eval/calibrate.py labels.json
"""

import json
import sys


PASS = {"pass", "true", "yes", "ok", "1"}
FAIL = {"fail", "false", "no", "0"}


def verdict(value):
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        t = value.strip().lower()
        if t in PASS:
            return True
        if t in FAIL:
            return False
        return None
    if isinstance(value, dict) and isinstance(value.get("pass"), bool):
        return value["pass"]
    return None


def load_items(raw):
    items = raw["items"] if isinstance(raw, dict) and "items" in raw else raw
    if not isinstance(items, list):
        raise SystemExit("calibration needs an array of labelled items")
    out = []
    for i, item in enumerate(items, 1):
        if not isinstance(item, dict):
            raise SystemExit(f"item {i} must be an object")
        human = item.get("human")
        if human is None:
            human = verdict(item.get("expected"))
        else:
            human = verdict(human) if not isinstance(human, bool) else human
        judge = item.get("judge")
        if judge is None:
            judge = item.get("judge_pass")
        judge = verdict(judge) if not isinstance(judge, bool) else judge
        if human is None or judge is None:
            raise SystemExit(f"item {i} needs human and judge labels")
        out.append((bool(human), bool(judge)))
    return out


def calibrate(pairs):
    if not pairs:
        raise SystemExit("calibration needs at least one labelled item")
    tp = tn = fp = fn = 0
    for human, judge in pairs:
        if human and judge:
            tp += 1
        elif not human and not judge:
            tn += 1
        elif not human and judge:
            fp += 1
        else:
            fn += 1
    n = len(pairs)
    agreement = (tp + tn) / n
    precision = tp / (tp + fp) if tp + fp else None
    recall = tp / (tp + fn) if tp + fn else None
    tnr = tn / (tn + fp) if tn + fp else None
    p_human = (tp + fn) / n
    p_judge = (tp + fp) / n
    pe = p_human * p_judge + (1 - p_human) * (1 - p_judge)
    kappa = None if pe == 1 else (agreement - pe) / (1 - pe)
    return {
        "n": n,
        "agreement": agreement,
        "precision": precision,
        "recall": recall,
        "true_positive_rate": recall,
        "true_negative_rate": tnr,
        "kappa": kappa,
        "confusion": {"tp": tp, "tn": tn, "fp": fp, "fn": fn},
    }


def main(argv):
    if len(argv) != 2:
        print("usage: python3 -I eval/calibrate.py labels.json", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError):
        raise SystemExit("could not read the calibration JSON file") from None
    print(json.dumps(calibrate(load_items(raw)), indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
