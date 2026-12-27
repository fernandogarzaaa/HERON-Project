import json
import os
import sys
import tempfile
import unittest

EVAL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, EVAL)

import calibrate  # noqa: E402
import diff_eval  # noqa: E402


class CalibrateTests(unittest.TestCase):
    def test_worked_table(self):
        pairs = [
            (True, True), (True, True), (True, True), (True, False),
            (False, False), (False, False), (False, False), (False, True),
        ]
        report = calibrate.calibrate(pairs)
        self.assertEqual(report["n"], 8)
        self.assertAlmostEqual(report["agreement"], 0.75)
        self.assertAlmostEqual(report["precision"], 0.75)
        self.assertAlmostEqual(report["recall"], 0.75)
        self.assertAlmostEqual(report["kappa"], 0.5)
        self.assertEqual(report["confusion"], {"tp": 3, "tn": 3, "fp": 1, "fn": 1})

    def test_cli_reads_pass_fail_words(self):
        labels = [
            {"id": "a", "expected": "pass", "judge": True},
            {"id": "b", "expected": {"pass": False}, "judge_pass": False},
        ]
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump(labels, f)
            path = f.name
        try:
            self.assertEqual(calibrate.main(["calibrate.py", path]), 0)
        finally:
            os.unlink(path)


class DiffTests(unittest.TestCase):
    def test_regression_and_improvement(self):
        baseline = {"results": [{"item_id": "a", "passed": True}, {"item_id": "b", "passed": False}]}
        candidate = {"results": [{"item_id": "a", "passed": False}, {"item_id": "b", "passed": True}]}
        report = diff_eval.diff(diff_eval.items_of(baseline), diff_eval.items_of(candidate))
        self.assertEqual([r["item_id"] for r in report["regressions"]], ["a"])
        self.assertEqual([r["item_id"] for r in report["improvements"]], ["b"])

    def test_schema1_summary(self):
        summary = {"tasks": [{"id": "t01", "runs": [{"pass": True}, {"pass": False}]}]}
        items = diff_eval.items_of(summary)
        self.assertEqual(items, {"t01#0": True, "t01#1": False})


if __name__ == "__main__":
    unittest.main()
